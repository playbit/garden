/* bedrock/port.c: the console ports (docs/m6.md 2, docs/kvts.md 5). A port is a
 * character device of the console driver, /dev/vport<n>p<k>, on the device
 * whose port 0 is the Mac's input (docs/vzrun.md 1): port 1 is the
 * agent's, port 2 the peer's, which vzrun bridges each to a Unix socket on
 * the Mac, and port 3 the GPU's, which vzrun serves itself (docs/m7.md 3). Reads are the main
 * thread's: each read of up to SYS_MSG_MAX bytes is one message queued at the port's cell-side
 * endpoint, for its takers wherever the endpoint went (docs/mailbox.md 4), and a full queue pauses
 * the reading until a taker drains it, so the port's own buffer is the
 * back-pressure. Writes come from a MSG_SEND on the endpoint, on a cell's
 * thread: what the port does not take at once waits in a byte ring, which
 * the main thread drains when the port is writable again. The port is
 * bound while a capability with RECV on its endpoint exists, in a table
 * or in transit (Decision 18 of docs/mailbox.md 13): the last one's
 * release unbinds it. */
#include "bedrock/port.h"

#include "cell/sys.h"
#include "lib/kvts.h"
#include "bedrock/cap.h"
#include "bedrock/cell.h"
#include "bedrock/linux.h"
#include "bedrock/gpu.h"
#include "bedrock/mem.h"
#include "bedrock/print.h"
#include "bedrock/bedrock.h"

struct port {
    int      open;
    int64_t  fd;
    int64_t  writer;        /* same fd for a console, separate pipe for the guest worker */
    int      reading;       /* EPOLLIN is armed: the endpoint's queue has room */
    uint64_t close_key;     /* nonzero for ports that report a host disconnect as EOF */
    int      eof;           /* one empty message after buffered input, once the queue has room */
    int      bound;         /* the endpoints are set: a capability with RECV on endpoint exists */
    uint32_t endpoint;      /* the cell side of the Channel: the port's bytes queue here */
    uint32_t port_endpoint; /* the port's end: what is sent there goes out */
    uint8_t  in[SYS_MSG_MAX];
    uint8_t* out;      /* a ring of out_max bytes: bytes waiting for the port */
    uint64_t out_max;  /* set when the port opens (open_node) */
    uint64_t out_head; /* the oldest waiting byte */
    uint64_t out_len;
    uint64_t in_bytes;
    uint64_t out_bytes;
    uint64_t pauses;
};

static struct port ports[PORT_COUNT];

/* One whole send fits even on an idle port with a blocked writer. The raw
 * peer must also accept ROOT and the first LEAVES before the follower
 * reads: it may be sending CHANGED and need the leader to read (docs/kvr.md
 * 3). Allow a leader turn of hints too, one per bit of the revision mask,
 * each a header, a 16-byte store id and a 32-byte root. NEXT gates the rest. */
_Static_assert(SYS_MSG_MAX <= SYS_PAGE_SIZE, "a port must accept a whole message");
#define PEER_BURST (KVTS_HEADER + KVTS_ROOT_SIZE + KVTS_FRAME_MAX + 64 * (KVTS_HEADER + 16 + 32))
_Alignas(SYS_PAGE_SIZE) static uint8_t
    peer_ring[(PEER_BURST + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE * SYS_PAGE_SIZE];
_Alignas(SYS_PAGE_SIZE) static uint8_t out_rings[PORT_COUNT - 1][SYS_PAGE_SIZE];

#define BUILD_KEY        ((UINT64_C(1) << 32) + 3) /* independent of fd reuse after a close */
#define WORKER_WRITE_KEY ((UINT64_C(1) << 32) + 6)
#define BLOB_KEY ((UINT64_C(1) << 32) + 5) /* the browser may close independently of Bedrock */

static const char* const port_names[PORT_COUNT] = { "agent", "peer", "GPU", "build", "vault" };

static struct port* port_at(uint32_t which) {
    if (which >= PORT_COUNT) {
        bedrock_die("bug: no such port");
    }
    return &ports[which];
}

/* What the main thread's wait watches the port for. */
static void interest(struct port* p) {
    uint32_t events = 0;
    if (p->reading) {
        events |= LINUX_EPOLLIN;
    }
    uint32_t writable = p->out_len ? LINUX_EPOLLOUT : 0;
    if (p->writer != p->fd)
        bedrock_watch_event(p->writer, LINUX_EPOLL_CTL_MOD, writable, WORKER_WRITE_KEY);
    else
        events |= writable;
    if (p->close_key)
        bedrock_watch_event(p->fd, LINUX_EPOLL_CTL_MOD, events, p->close_key);
    else
        bedrock_watch_set(p->fd, events);
}

/* Linux UAPI asm-generic/unistd.h, linux/socket.h and linux/vm_sockets.h.
 * A host without the console device serves the ports as vsock streams:
 * port k is its port PORT_VSOCK + k (host/web, on unkernel in a browser).
 * Garden's own kernel has no vsock, and the socket is refused there. */
#define NR_SOCKET        198
#define NR_CONNECT       203
#define NR_SHUTDOWN      210
#define NR_FCNTL         25
#define AF_VSOCK         40
#define SOCK_STREAM      1
#define VMADDR_CID_HOST  2
#define PORT_VSOCK       7000
#define BOOT_REPORT_NODE 11 /* native Bedrock report and final ack; survives exec of a slot */
#define WEB_BLOB_VSOCK   10 /* browser-only listener, outside the native console ports 0..9 */
struct sockaddr_vm {
    uint16_t family;
    uint16_t reserved;
    uint32_t port;
    uint32_t cid;
    uint8_t  flags;
    uint8_t  zero[3];
};
_Static_assert(sizeof(struct sockaddr_vm) == 16, "Linux sockaddr_vm");

/* Port k as a stream to the host: the descriptor, nonblocking as a node's
 * is, or -1 when the kernel has no vsock or the host does not listen. A
 * port opened to read only is a stream whose sending side is shut. */
static int64_t vsock_open(uint32_t k, int64_t access, char path[PORT_NODE_SIZE]) {
    int64_t fd = linux_call6(NR_SOCKET, AF_VSOCK, SOCK_STREAM | LINUX_O_CLOEXEC, 0, 0, 0, 0);
    if (fd < 0) {
        return -1;
    }
    const struct sockaddr_vm to = {
        .family = AF_VSOCK, .port = PORT_VSOCK + k, .cid = VMADDR_CID_HOST
    };
    if (linux_call6(NR_CONNECT, fd, (intptr_t)&to, sizeof to, 0, 0, 0) < 0
        || linux_call6(NR_FCNTL, fd, 4 /* F_SETFL */, LINUX_O_NONBLOCK, 0, 0, 0) < 0
        || (access == LINUX_O_RDONLY
            && linux_call6(NR_SHUTDOWN, fd, 1 /* SHUT_WR */, 0, 0, 0, 0) < 0))
    {
        if (linux_close(fd) < 0) {
            bedrock_die("port: cannot close a vsock socket");
        }
        return -1;
    }
    if (k == WEB_BLOB_VSOCK) {
        memcpy(path, "/dev/blobread", sizeof "/dev/blobread");
    } else {
        memcpy(path, "/dev/vsock0p0", sizeof "/dev/vsock0p0");
        path[sizeof "/dev/vsock0p" - 1] = (char)('0' + k);
    }
    return fd;
}

int64_t port_node_open(uint32_t k, int64_t access, char path[PORT_NODE_SIZE]) {
    if (k == BOOT_REPORT_NODE) {
        memcpy(path, "/dev/vport0p11", sizeof "/dev/vport0p11");
    } else {
        if (k > 9)
            bedrock_die("bug: no such console port");
        memcpy(path, "/dev/vport0p0", sizeof "/dev/vport0p0");
        path[sizeof "/dev/vport0p" - 1] = (char)('0' + k);
    }
    for (uint32_t i = 0; i < 10; i++) { /* Bound: virtio devices 0 to 9 */
        path[sizeof "/dev/vport" - 1] = (char)('0' + i);
        int64_t r = linux_openat(LINUX_AT_FDCWD, path, access | LINUX_O_NONBLOCK | LINUX_O_CLOEXEC);
        if (r == -LINUX_ENOENT || r == -LINUX_ENXIO) {
            continue; /* no such device, or the serial console's own port, which is hvc0's */
        }
        if (r < 0) {
            bedrock_die("port: cannot open a console port");
        }
        return r;
    }
    return k == BOOT_REPORT_NODE ? -1 : vsock_open(k, access, path);
}

/* The runner declared this device. Linux announces its node and connects the
 * host asynchronously. virtio_console.c port_fops_poll reports HUP until that
 * connection arrives; wait for a writable port before arming epoll for HUP. */
static int64_t wait_writable(uint32_t node, char path[PORT_NODE_SIZE]) {
    uint64_t deadline = bedrock_host_ns() + UINT64_C(1000000000);
    int64_t  fd = -1;
    do {
        if (fd < 0)
            fd = port_node_open(node, LINUX_O_RDWR, path);
        if (fd >= 0) {
            struct linux_pollfd   p = { .fd = (int32_t)fd, .events = LINUX_POLLOUT };
            struct linux_timespec zero = { 0 };
            int64_t               r = linux_ppoll(&p, 1, &zero);
            if (r < 0 && r != -LINUX_EINTR)
                bedrock_die("console port: ppoll failed");
            if (r == 1 && p.revents == LINUX_POLLOUT)
                return fd;
        }
        struct linux_timespec ms = { .nsec = 1000000 };
        int64_t               r = linux_ppoll(NULL, 0, &ms);
        if (r < 0 && r != -LINUX_EINTR)
            bedrock_die("console port: startup wait failed");
    } while (bedrock_host_ns() < deadline);
    if (fd >= 0 && linux_close(fd) < 0)
        bedrock_die("console port: close after startup wait failed");
    return -1;
}

int64_t port_host_open(uint32_t node) {
    char path[PORT_NODE_SIZE];
    return wait_writable(node, path);
}

void port_boot_report(void) {
    char    path[PORT_NODE_SIZE];
    int64_t fd = wait_writable(BOOT_REPORT_NODE, path);
    /* No cell gets this device. Like the original console, writes block
     * for the reader and the descriptor stays open when a slot execs. */
    if (fd < 0 || linux_call6(NR_FCNTL, fd, 4 /* F_SETFL */, 0, 0, 0, 0) < 0
        || linux_dup3(fd, BEDROCK_STDERR, 0) != BEDROCK_STDERR || linux_close(fd) < 0)
        bedrock_die("cannot open the boot report port");
}

/* Start helpers under the lock. VFORK keeps the stack and launch
 * arguments live until exec. Each installed Pi helper leads a group
 * so its children (including the Dawn renderer) stop with it. */
struct service_start {
    void (*exec)(void*);
    void* arg;
};
static int64_t service_groups[PORT_COUNT];

static void service_child(void* arg) {
    struct service_start* start = arg;
    if (port_review && linux_call6(154 /* setpgid */, 0, 0, 0, 0, 0, 0) < 0)
        linux_exit_thread(1);
    start->exec(start->arg);
    linux_exit_thread(1);
}

bool port_start_service(uint32_t which, void (*exec)(void*), void* arg) {
    static _Alignas(16) uint8_t stack[8192];
    if (which >= PORT_COUNT || service_groups[which])
        bedrock_die("bug: invalid local service");
    struct service_start start = { exec, arg };
    int64_t              pid = linux_clone_thread(
        LINUX_CLONE_VM | 0x4000 /* VFORK */ | 17 /* SIGCHLD */,
        stack + sizeof stack,
        0,
        service_child,
        &start);
    if (pid <= 1)
        return false;
    if (port_review)
        service_groups[which] = pid;
    return true;
}

/* Children stay unreaped until vm_reap_previous, so their group
 * IDs cannot be reused. A new cell pages file backs the next ring. */
void port_stop_services(void) {
    for (uint32_t i = 0; i < PORT_COUNT; i++) {
        if (service_groups[i] > 1) {
            int64_t r = linux_call6(
                129 /* kill */, -service_groups[i], 9 /* SIGKILL */, 0, 0, 0, 0);
            if (r < 0 && r != -3 /* ESRCH */)
                bedrock_die("operator: cannot stop local service");
        }
    }
}

// Private pipes have no name to open. exec leaves the worker with stdin,
// stdout and the console only. The parent keeps its two ends nonblocking.
struct worker_pipes {
    int request[2], reply[2];
};

static void exec_worker(void* arg) {
    struct worker_pipes* pipes = arg;
    const char* const    argv[] = { "/cc-service", NULL };
    const char* const    env[] = { NULL };
    if (linux_dup3(pipes->request[0], 0, 0) == 0 && linux_dup3(pipes->reply[1], 1, 0) == 1
        && linux_call6(436 /* close_range */, 3, UINT32_MAX, 0, 0, 0, 0) == 0)
        (void)linux_execve(argv[0], argv, env);
    linux_exit_thread(1);
}

static int64_t open_worker(int64_t* writer) {
    struct worker_pipes p;
    if (linux_call6(59 /* pipe2 */, (intptr_t)p.request, LINUX_O_CLOEXEC, 0, 0, 0, 0) < 0
        || linux_call6(59, (intptr_t)p.reply, LINUX_O_CLOEXEC, 0, 0, 0, 0) < 0
        || !port_start_service(PORT_BUILD, exec_worker, &p) || linux_close(p.request[0]) < 0
        || linux_close(p.reply[1]) < 0
        || linux_call6(NR_FCNTL, p.request[1], 4 /* F_SETFL */, LINUX_O_NONBLOCK, 0, 0, 0) < 0
        || linux_call6(NR_FCNTL, p.reply[0], 4, LINUX_O_NONBLOCK, 0, 0, 0) < 0)
        bedrock_die("cannot start guest build worker");
    *writer = p.request[1];
    return p.reply[0];
}

int            port_debug;
int            port_review;
static int32_t review_keys[2];

/* Only physical keys and panel actions reach the Pi operator. Never wait behind
 * a build or replay a dropped press. Timestamp before the review begins. */
bool port_review_key(uint16_t key, uint64_t now) {
    uint64_t packet[2] = { now, key };
    int64_t  n = linux_write(review_keys[1], packet, sizeof packet);
    if (n != sizeof packet && n != -LINUX_EAGAIN)
        bedrock_die("operator: key socket failed");
    return n == sizeof packet;
}

/* Wait for the presenter to restore Home before passing input to it. */
uint64_t port_review_closed(void) {
    uint64_t stamp;
    int64_t  n = linux_read(review_keys[1], &stamp, sizeof stamp);
    if (n == -LINUX_EAGAIN)
        return 0;
    if (n != sizeof stamp)
        bedrock_die("operator: close acknowledgement failed");
    return stamp;
}

/* The debug helper gets an anonymous byte stream and the console.
 * It sets up Ethernet and drops privilege before serving any client.
 * No network descriptor or network parser in Bedrock. */
static void exec_debug(void* arg) {
    const char* const argv[] = {
        port_debug ? "/debug" : "/operator", port_review ? "review" : NULL, NULL
    };
    const char* const env[] = { "LD_LIBRARY_PATH=/lib", NULL };
    int64_t           fd = (intptr_t)arg;
    if ((!port_review || linux_dup3(review_keys[0], 0, 0) == 0) && fd > 3
        && linux_dup3(fd, 3, 0) == 3
        && linux_call6(436 /* close_range */, 4, UINT32_MAX, 0, 0, 0, 0) == 0)
        (void)linux_execve(argv[0], argv, env);
    linux_exit_thread(1);
}

static int64_t open_debug(void) {
    int32_t pair[2];
    if (port_review
        && linux_call6(
               199 /* socketpair */,
               1 /* AF_UNIX */,
               5 /* SOCK_SEQPACKET */ | LINUX_O_NONBLOCK | LINUX_O_CLOEXEC,
               0,
               (intptr_t)review_keys,
               0,
               0)
               < 0)
        bedrock_die("operator: cannot create key socket");
    if (linux_call6(
            199 /* socketpair */,
            1 /* AF_UNIX */,
            SOCK_STREAM | LINUX_O_CLOEXEC,
            0,
            (intptr_t)pair,
            0,
            0)
            < 0
        || linux_call6(NR_FCNTL, pair[0], 4 /* F_SETFL */, LINUX_O_NONBLOCK, 0, 0, 0) < 0
        || !port_start_service(PORT_AGENT, exec_debug, (void*)(intptr_t)pair[1])
        || linux_close(pair[1]) < 0 || (port_review && linux_close(review_keys[0]) < 0))
        bedrock_die("cannot start the Pi debug helper");
    return pair[0];
}

static int open_node(uint32_t which, uint32_t node) {
    struct port* p = port_at(which);
    if (p->open) {
        bedrock_die("bug: a port opened twice");
    }
    char    path[PORT_NODE_SIZE];
    int64_t r;
    int     local = which == PORT_BUILD;
    if (local) {
        r = open_worker(&p->writer);
    } else if (which == PORT_AGENT && (port_review || port_debug)) {
        r = open_debug();
        memcpy(path, "/dev/debug", sizeof "/dev/debug");
    } else if (which == PORT_GPU && gpu_local) {
        r = gpu_local_port();
        memcpy(path, "/dev/local", sizeof "/dev/local");
    } else if (node == WEB_BLOB_VSOCK)
        r = vsock_open(node, LINUX_O_RDWR, path);
    else
        r = port_node_open(node, LINUX_O_RDWR, path);
    if (r < 0) {
        return 0;
    }
    p->open = 1;
    p->fd = r;
    if (local)
        bedrock_watch_event(p->writer, LINUX_EPOLL_CTL_ADD, 0, WORKER_WRITE_KEY);
    else
        p->writer = r;
    if (which == PORT_PEER) {
        p->out = peer_ring;
        p->out_max = sizeof peer_ring;
    } else {
        p->out = out_rings[which < PORT_PEER ? which : which - 1];
        p->out_max = sizeof out_rings[0];
    }
    p->endpoint = UINT32_MAX;
    p->port_endpoint = UINT32_MAX;
    p->close_key = node == WEB_BLOB_VSOCK ? BLOB_KEY : which == PORT_BUILD ? BUILD_KEY : 0;
    if (p->close_key)
        bedrock_watch_event(p->fd, LINUX_EPOLL_CTL_ADD, 0, p->close_key);
    else
        bedrock_watch(p->fd);
    print_str(BEDROCK_STDERR, "bedrock: port: ");
    print_str(BEDROCK_STDERR, local ? "/cc-service" : path + 5);
    print_str(BEDROCK_STDERR, ": the ");
    print_str(BEDROCK_STDERR, node == WEB_BLOB_VSOCK ? "blob read" : port_names[which]);
    print_str(BEDROCK_STDERR, " port\n");
    return 1;
}

int port_open(uint32_t which) {
    return open_node(which, which == PORT_VAULT ? 9 : 1 + which);
}

int port_open_blob_read(void) {
    return open_node(PORT_PEER, WEB_BLOB_VSOCK);
}

void port_bind(uint32_t which, uint32_t endpoint, uint32_t port_endpoint) {
    struct port* p = port_at(which);
    if (!p->open || p->bound) {
        bedrock_die("bug: a port bound while closed or bound already");
    }
    if (object_at(endpoint)->receivers == 0) {
        bedrock_die("bug: a port bound to an endpoint nobody holds RECV on");
    }
    p->bound = 1;
    p->endpoint = endpoint;
    p->port_endpoint = port_endpoint;
    p->reading = 1;
    interest(p);
}

static void close_port(struct port* p) {
    if (!p->close_key || !p->open || linux_close(p->fd) < 0
        || (p->writer != p->fd && linux_close(p->writer) < 0))
        bedrock_die("port: close failed");
    p->open = 0;
    p->out_len = 0;
    p->eof = p->bound;
    if (p->bound)
        cell_tell_room(p->port_endpoint); /* retry sees CLOSED, even if EOF cannot queue yet */
}

static uint32_t queue_eof(struct port* p) {
    if (p->eof && object_queue(p->endpoint)->count < SYS_CHANNEL_DEPTH) {
        p->eof = 0;
        if (!queue_push(object_queue(p->endpoint), NULL, 0, NULL, 0, UINT32_MAX, 0, 0))
            bedrock_die("port: close notification did not fit");
        return p->endpoint;
    }
    return UINT32_MAX;
}

static void notify_eof(struct port* p) {
    uint32_t endpoint = queue_eof(p);
    if (endpoint != UINT32_MAX)
        cell_offer(endpoint);
}

void port_closed(uint32_t endpoint) {
    for (uint32_t i = 0; i < PORT_COUNT; i++) {
        struct port* p = &ports[i];
        if (!p->bound || p->endpoint != endpoint) {
            continue;
        }
        p->bound = 0;
        p->eof = 0;
        cell_tell_room(p->port_endpoint); /* SEND-only holders can still be waiting */
        p->endpoint = UINT32_MAX;
        p->port_endpoint = UINT32_MAX;
        p->reading = 0;
        if (p->close_key) {
            if (p->open)
                close_port(p);
            return;
        }
        interest(p);
        print_str(BEDROCK_STDERR, "bedrock: port: the ");
        print_str(BEDROCK_STDERR, port_names[i]);
        print_str(
            BEDROCK_STDERR, " port's endpoint has no holder left: its bytes stay in the port\n");
    }
}

/* What waits goes out while the port takes it. */
static void flush_out(struct port* p) {
    uint64_t before = p->out_len;
    while (p->out_len != 0) { /* Bound: a write takes bytes or ends the loop */
        uint64_t n = p->out_len;
        if (p->out_head + n > p->out_max) {
            n = p->out_max - p->out_head; /* up to the ring's end; the rest next time */
        }
        int64_t w = linux_write(p->writer, p->out + p->out_head, n);
        if (w == -LINUX_EAGAIN) {
            break;
        }
        if (w <= 0 && p->close_key) {
            close_port(p);
            notify_eof(p);
            return;
        }
        if (w <= 0) {
            bedrock_die("port: the console port could not be written");
        }
        p->out_head = (p->out_head + (uint64_t)w) % p->out_max;
        p->out_len -= (uint64_t)w;
        p->out_bytes += (uint64_t)w;
    }
    interest(p);
    /* Only a ring with less than a message free could have waiters.
     * Even a partial write can make a smaller send fit. */
    if (p->bound && p->out_len < before && p->out_max - before < SYS_MSG_MAX)
        cell_tell_room(p->port_endpoint);
}

uint32_t port_of_endpoint(uint32_t endpoint) {
    for (uint32_t i = 0; i < PORT_COUNT; i++) {
        if (ports[i].bound && ports[i].port_endpoint == endpoint) {
            return i;
        }
    }
    return PORT_COUNT;
}

int64_t port_send(uint32_t which, const uint8_t* bytes, uint64_t n) {
    struct port* p = port_at(which);
    if (!bedrock_locked()) {
        bedrock_die("bug: a send to a port without the lock");
    }
    if (p->close_key && p->bound && !p->open)
        return SYS_E_CLOSED;
    if (!p->open || !p->bound) {
        bedrock_die("bug: a send to a port that is not bound"); /* port_of_endpoint names bound
                                                              ports only */
    }
    if (n > p->out_max - p->out_len) {
        return SYS_E_FULL;
    }
    if (!p->out_len)
        p->out_head = 0; /* reuse the first page when each send drains immediately */
    uint64_t at = (p->out_head + p->out_len) % p->out_max;
    uint64_t first = n;
    if (at + first > p->out_max) {
        first = p->out_max - at;
    }
    memcpy(p->out + at, bytes, first);
    memcpy(p->out, bytes + first, n - first);
    p->out_len += n;
    flush_out(p);
    return p->open ? 0 : SYS_E_CLOSED;
}

/* The port's bytes, a read at a time, each a message at the endpoint for
 * its takers; a full queue pauses the reading until one drains it. */
static void read_in(struct port* p) {
    if (!p->bound) {
        bedrock_die("bug: a port read while unbound");
    }
    struct queue* q = object_queue(p->endpoint);
    uint32_t      pushed = 0;
    while (q->count < SYS_CHANNEL_DEPTH) { /* Bound: the queue's depth */
        int64_t n = linux_read(p->fd, p->in, sizeof p->in);
        /* virtio_console fill_readbuf can consume an empty input buffer.
         * Only EPOLLHUP denotes a disconnected host (port_fops_poll). */
        if (n == -LINUX_EAGAIN || (n == 0 && p->writer == p->fd && p->close_key != BLOB_KEY)) {
            break;
        }
        if (n <= 0 && p->close_key) {
            close_port(p);
            break;
        }
        if (n < 0) {
            bedrock_die("port: the console port could not be read");
        }
        if (queue_push(q, p->in, (uint64_t)n, NULL, 0, UINT32_MAX, 0, 0) == NULL) {
            bedrock_die("bug: a push into a queue with room failed");
        }
        p->in_bytes += (uint64_t)n;
        pushed++;
    }
    if (pushed != 0) {
        cell_offer(p->endpoint); /* to its takers, wherever the endpoint went (docs/mailbox.md 4) */
    }
    if (p->open && q->count == SYS_CHANNEL_DEPTH && p->reading) {
        p->reading = 0;
        p->pauses++;
        interest(p);
    }
}

int port_readable(int64_t which, uint32_t events) {
    if ((uint64_t)which == BUILD_KEY || (uint64_t)which == BLOB_KEY
        || (uint64_t)which == WORKER_WRITE_KEY)
    {
        bedrock_lock();
        struct port* p = which == BLOB_KEY ? &ports[PORT_PEER] : &ports[PORT_BUILD];
        if (p->open && p->reading && (events & LINUX_EPOLLIN))
            read_in(p);
        if (p->open && (events & ~(LINUX_EPOLLIN | LINUX_EPOLLOUT)))
            close_port(p);
        if (p->open && (events & LINUX_EPOLLOUT))
            flush_out(p);
        notify_eof(p);
        bedrock_unlock();
        return 1;
    }
    for (uint32_t i = 0; i < PORT_COUNT; i++) {
        struct port* p = &ports[i];
        if (p->close_key || !p->open || p->fd != which) {
            continue;
        }
        bedrock_lock();
        if (i == PORT_GPU && gpu_local && (events & ~(LINUX_EPOLLIN | LINUX_EPOLLOUT)))
            bedrock_die("gpu: local service disconnected");
        if (i == PORT_AGENT && (port_review || port_debug)
            && (events & ~(LINUX_EPOLLIN | LINUX_EPOLLOUT)))
            bedrock_die("agent: Pi debug helper exited");
        if ((events & LINUX_EPOLLOUT) != 0) {
            flush_out(p);
        }
        if ((events & LINUX_EPOLLIN) != 0 && p->reading) {
            read_in(p);
        }
        bedrock_unlock();
        return 1;
    }
    return 0;
}

uint32_t port_resume(void) {
    for (uint32_t i = 0; i < PORT_COUNT; i++) {
        struct port* p = &ports[i];
        uint32_t     endpoint = queue_eof(p);
        if (endpoint != UINT32_MAX)
            return endpoint;
        if (!p->open || !p->bound || p->reading) {
            continue;
        }
        if (object_queue(p->endpoint)->count < SYS_CHANNEL_DEPTH) {
            p->reading = 1;
            interest(p);
        }
    }
    return UINT32_MAX;
}

int port_pending(void) {
    for (uint32_t i = 0; i < PORT_COUNT; i++) {
        if (ports[i].open && ports[i].bound) {
            return 1; /* a capability with RECV on its endpoint exists: bytes may come and go */
        }
    }
    return 0;
}

void port_report(void) {
    for (uint32_t i = 0; i < PORT_COUNT; i++) {
        struct port* p = &ports[i];
        if (!p->open) {
            continue;
        }
        print_str(BEDROCK_STDERR, "bedrock: port: ");
        print_str(BEDROCK_STDERR, port_names[i]);
        print_str(BEDROCK_STDERR, ": ");
        print_u64(BEDROCK_STDERR, p->in_bytes);
        print_str(BEDROCK_STDERR, " bytes in, ");
        print_u64(BEDROCK_STDERR, p->out_bytes);
        print_str(BEDROCK_STDERR, " out, ");
        print_u64(BEDROCK_STDERR, p->pauses);
        print_str(BEDROCK_STDERR, " pauses\n");
    }
}
