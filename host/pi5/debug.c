/* Pi desktop debug image only. fd 3 is the gateway's agent stream.
 * Set the direct link's local address before giving up root, then let
 * the unprivileged bridge handle TLS. No route off this cable. */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <linux/watchdog.h>
#include <net/if.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

#include "cell/agent.h"
#include "review.h"
#include <openssl/err.h>
#include <openssl/ssl.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <sys/un.h>

static _Noreturn void fail(const char* what) {
    perror(what);
    exit(1);
}

static void link_up(void) {
    FILE* config = fopen("/debug.key", "r");
    char  ip[INET_ADDRSTRLEN];
    if (!config || fscanf(config, "%15s", ip) != 1 || fclose(config))
        fail("debug: local address");
    int                 fd = socket(AF_INET, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    struct ifreq        req = { .ifr_name = "eth0" };
    struct sockaddr_in* addr = (struct sockaddr_in*)&req.ifr_addr;
    addr->sin_family = AF_INET;
    if (fd < 0 || inet_pton(AF_INET, ip, &addr->sin_addr) != 1)
        fail("debug: IPv4");
    for (int i = 0; ioctl(fd, SIOCSIFADDR, &req) < 0; ++i) {
        if (errno != ENODEV || i >= 100 || usleep(100000))
            fail("debug: eth0");
    }
    addr->sin_addr.s_addr = htonl(0xffff0000);
    if (ioctl(fd, SIOCSIFNETMASK, &req) < 0 || ioctl(fd, SIOCGIFFLAGS, &req) < 0)
        fail("debug: link mask");
    req.ifr_flags |= IFF_UP;
    if (ioctl(fd, SIOCSIFFLAGS, &req) < 0 || close(fd))
        fail("debug: link up");
}

/* Check the boot mark before the renderer takes over. This reads
 * only the logo in fbdev, never a desktop or an imported GPU buffer. */
static int logo_matches(void) {
    int fb = open("/dev/fb0", O_RDONLY);
    int logo = open("/logo.xrgb", O_RDONLY);
    int ok = fb >= 0 && logo >= 0;
    enum { W = 720, H = 1280, SIDE = 160 };
    for (int y = 0; ok && y < SIDE; ++y) {
        unsigned char expected[SIDE * 4], actual[SIDE * 4];
        off_t         pos = (((H - SIDE) / 2 + y) * W + (W - SIDE) / 2) * 4;
        ok = read(logo, expected, sizeof expected) == sizeof expected
          && pread(fb, actual, sizeof actual, pos) == sizeof actual
          && !memcmp(expected, actual, sizeof actual);
    }
    if ((fb >= 0 && close(fb)) || (logo >= 0 && close(logo)))
        fail("debug: closing logo files");
    return ok;
}

enum { STATS = 0, AGENT = 3, MAX_REPLY = 12 << 20 };
static unsigned char secret[32], reply[MAX_REPLY];
static int           watchdog, logo;
static atomic_bool   confirmed;
// Only the serving thread advances this counter. Odd during an exchange.
static atomic_uint gateway_epoch;

static unsigned int paired(SSL* ssl, const char* id, unsigned char* out, unsigned int capacity) {
    (void)ssl;
    if (!id || strcmp(id, "garden-mac") || capacity < sizeof secret)
        return 0;
    memcpy(out, secret, sizeof secret);
    return sizeof secret;
}

/* A regular boot has no Mac to confirm it. Require an actual presentation
 * instead. Missing firmware information keeps the one-shot deadline. */
static int standalone_ready(void) {
    unsigned char trial[4];
    int           fd = open("/proc/device-tree/chosen/bootloader/tryboot", O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return 0;
    ssize_t n = read(fd, trial, sizeof trial);
    if (close(fd))
        fail("debug: close tryboot");
    return n == sizeof trial && !(trial[0] | trial[1] | trial[2] | trial[3])
        && access("/metrics/presented", F_OK) == 0;
}

// Continue feeding during a large transfer. Stop a stranded one-shot
// boot after three minutes, or a stalled gateway after thirty seconds.
static void* keep_alive(void* unused) {
    (void)unused;
    unsigned startup = 0, busy = 0, previous = 0;
    for (;;) {
        if (watchdog >= 0 && write(watchdog, "K", 1) != 1)
            fail("debug: watchdog");
        if (!confirmed && startup++ >= 90) {
            if (!standalone_ready())
                _Exit(1);
            fprintf(stderr, "debug: standalone display confirmed without a client\n");
            confirmed = 1;
        }
        unsigned epoch = atomic_load(&gateway_epoch);
        if (!(epoch & 1) || epoch != previous)
            busy = 0;
        else if (++busy >= 15)
            _Exit(1);
        previous = epoch;
        sleep(2);
    }
}

static int allowed(struct agent_header h) {
    switch (h.type) {
        case STATS:
        case AGENT_CELLS:
        case AGENT_TREE:
        case AGENT_SHOT:
        case AGENT_HALT:  return h.size == 0;
        case AGENT_PING:  return h.size == 8;
        case AGENT_LOG:   return h.size == sizeof(struct agent_target);
        case AGENT_INPUT:
            if (review_visible())
                return 0;
            return h.size && h.size <= SYS_INPUT_WRITE_MAX * sizeof(struct sys_input)
                && h.size % sizeof(struct sys_input) == 0;
        default: return 0;
    }
}

static int receive(SSL* ssl, void* data, size_t n) {
    unsigned char* p = data;
    while (n) {
        size_t got;
        if (!SSL_read_ex(ssl, p, n, &got) || !got)
            return 0;
        p += got;
        n -= got;
    }
    return 1;
}

static size_t panel(uint32_t type) {
    struct sockaddr_un a = { .sun_family = AF_UNIX, .sun_path = "/metrics/panel" };
    int                fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0)
        return 0;
    struct timeval      timeout = { 10, 0 };
    unsigned char       op = type == AGENT_SHOT;
    size_t              n = 0, max = op ? 1280 * 720 * 8 : 1024;
    struct agent_header h = { type, 0 };
    unsigned char*      data = reply + sizeof h;
    if (!setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout)
        && !connect(fd, (struct sockaddr*)&a, sizeof a) && write(fd, &op, 1) == 1)
    {
        while (n <= max) {
            ssize_t count = read(fd, data + n, max + 1 - n);
            if (count < 0) {
                n = 0;
                break;
            }
            if (!count)
                break;
            n += count;
        }
    }
    if (close(fd) || !n || n > max || (op && n != max))
        return 0;
    if (!op) {
        if (data[n - 1] != '}')
            return 0;
        int len = snprintf(
            (char*)data + n - 1,
            128,
            ",\"watchdog\":%s,\"bootLogoMatched\":%s}",
            watchdog >= 0 ? "true" : "false",
            logo ? "true" : "false");
        if (len <= 0 || len >= 128)
            return 0;
        n += len - 1;
    }
    h.size = n;
    memcpy(reply, &h, sizeof h);
    return sizeof h + n;
}

// One gateway exchange at a time. Drain it before writing any reply to
// TLS, even if the client has disconnected. Broken framing ends the trial.
static void read_agent(unsigned char* data, size_t size) {
    while (size) {
        ssize_t n = read(AGENT, data, size);
        if (n <= 0)
            fail("debug: gateway read");
        data += n;
        size -= n;
    }
}

static size_t exchange(uint32_t type, unsigned char* request, size_t size) {
    atomic_fetch_add(&gateway_epoch, 1);
    while (size) {
        ssize_t n = write(AGENT, request, size);
        if (n <= 0)
            fail("debug: gateway write");
        request += n;
        size -= n;
    }
    size_t used = 0;
    for (;;) {
        struct agent_header h;
        if (sizeof reply - used < sizeof h)
            _Exit(1);
        read_agent(reply + used, sizeof h);
        memcpy(&h, reply + used, sizeof h);
        used += sizeof h;
        if (h.size > AGENT_RECORD_MAX || h.size > sizeof reply - used)
            _Exit(1);
        read_agent(reply + used, h.size);
        used += h.size;
        if (h.type == AGENT_PONG && type == AGENT_PING && h.size == 8)
            confirmed = 1;
        else if (h.type != AGENT_DONE && h.type != AGENT_ERROR)
            continue;
        atomic_fetch_add(&gateway_epoch, 1);
        return used;
    }
}

static void serve(SSL* ssl) {
    struct agent_header h;
    unsigned char       request[sizeof h + SYS_INPUT_WRITE_MAX * sizeof(struct sys_input)];
    if (SSL_accept(ssl) != 1 || !receive(ssl, &h, sizeof h) || !allowed(h)
        || h.size > sizeof request - sizeof h || !receive(ssl, request + sizeof h, h.size))
        return;
    memcpy(request, &h, sizeof h);
    size_t n = h.type == STATS || h.type == AGENT_SHOT
                 ? panel(h.type)
                 : exchange(h.type, request, sizeof h + h.size);
    if (n && SSL_write(ssl, reply, (int)n) == (int)n)
        (void)SSL_shutdown(ssl);
}

int main(int argc, char** argv) {
    int review = argc == 2 && !strcmp(argv[1], "review");
    logo = logo_matches();
    link_up();
    watchdog = open("/dev/watchdog0", O_WRONLY);
    int seconds = 15;
    if (watchdog < 0 && errno != ENOENT)
        fail("debug: watchdog");
    if (watchdog >= 0
        && (watchdog != 4 || ioctl(watchdog, WDIOC_SETTIMEOUT, &seconds) < 0 || seconds < 10))
        fail("debug: watchdog timeout");
    if (setgroups(0, NULL) || setgid(65533) || setuid(65533))
        fail("debug: drop privilege");
    char               pi[16], hex[65];
    struct sockaddr_in local = { .sin_family = AF_INET, .sin_port = htons(47155) };
    FILE*              config = fopen("/debug.key", "r");
    char               extra;
    if (!config || fscanf(config, "%15s %64[0-9a-f] %c", pi, hex, &extra) != 2 || fclose(config)
        || strlen(hex) != 64 || inet_pton(AF_INET, pi, &local.sin_addr) != 1
        || (ntohl(local.sin_addr.s_addr) >> 16) != 0xa9fe)
        fail("debug: pairing");
    for (size_t i = 0; i < sizeof secret; i++)
        if (sscanf(hex + 2 * i, "%2hhx", &secret[i]) != 1)
            fail("debug: key");
    SSL_CTX* ctx = SSL_CTX_new(TLS_server_method());
    if (!ctx || !SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION)
        || !SSL_CTX_set_max_proto_version(ctx, TLS1_2_VERSION)
        || !SSL_CTX_set_cipher_list(ctx, "PSK-AES256-GCM-SHA384"))
        fail("debug: TLS");
    SSL_CTX_set_psk_server_callback(ctx, paired);
    SSL_CTX_set_session_cache_mode(ctx, SSL_SESS_CACHE_OFF);
    SSL_CTX_set_options(ctx, SSL_OP_NO_TICKET);
    int       fd = socket(AF_INET, SOCK_STREAM, 0);
    pthread_t worker;
    int       reuse = 1;
    if (fd < 0 || setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof reuse)
        || setsockopt(fd, SOL_SOCKET, SO_BINDTODEVICE, "eth0", sizeof "eth0")
        || bind(fd, (struct sockaddr*)&local, sizeof local) || listen(fd, 4)
        || signal(SIGPIPE, SIG_IGN) == SIG_ERR || pthread_create(&worker, NULL, keep_alive, NULL))
        fail("debug: start");
    fprintf(stderr, "debug: paired link ready\n");
    for (;;) {
        if (review) {
            struct pollfd inputs[] = { { fd, POLLIN, 0 }, { 0, POLLIN, 0 } };
            if (poll(inputs, 2, -1) < 0)
                fail("debug: poll");
            if (inputs[1].revents) {
                review_key();
                continue;
            }
        }
        struct sockaddr_in remote;
        socklen_t          len = sizeof remote;
        int                client = accept(fd, (struct sockaddr*)&remote, &len);
        if (client < 0) {
            if (errno == EINTR || errno == ECONNABORTED)
                continue;
            fail("debug: accept");
        }
        struct timeval timeout = { 4, 0 };
        /* The direct cable can come back with a different host address.
         * Only the paired TLS client can send a gateway request. */
        if ((ntohl(remote.sin_addr.s_addr) >> 16) == 0xa9fe
            && remote.sin_addr.s_addr != local.sin_addr.s_addr
            && !setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout)
            && !setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof timeout))
        {
            ERR_clear_error();
            SSL* ssl = SSL_new(ctx);
            if (ssl && SSL_set_fd(ssl, client))
                serve(ssl);
            SSL_free(ssl);
        }
        if (close(client))
            fail("debug: close");
    }
}
