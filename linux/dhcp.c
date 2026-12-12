/* IPv4 by DHCP for eth0, on a boot whose line has dhcp=1. The Mac runner
 * puts the word there for its NAT NIC. A Linux task in the initial image
 * owns the interface until power off, including Bedrock execs.
 * RFC 2131 sections 3.1 and 4.4, RFC 2132 sections 3 and 9. */
#include "linux/dhcp.h"
#include "bedrock/linux.h"
#include "bedrock/mem.h"
#include "bedrock/bedrock.h"

#define SECOND      UINT64_C(1000000000)
#define BROADCAST   UINT32_MAX
#define SERVER_PORT 67
#define CLIENT_PORT 68
enum { DISCOVER = 1, OFFER = 2, REQUEST = 3, ACK = 5, NAK = 6 };

/* Linux arm64 UAPI: asm-generic/unistd.h and socket.h, linux/in.h, if.h,
 * sockios.h and route.h. Network fields are kept in wire order. */
struct ifreq {
    char name[16];
    union {
        int16_t                  flags;
        struct linux_sockaddr_in address;
        uint8_t                  data[24];
    };
};
struct route {
    uint64_t                 pad1;
    struct linux_sockaddr_in dst, gateway, mask;
    uint16_t                 flags;
    int16_t                  pad2;
    uint64_t                 pad3, pad4;
    int16_t                  metric;
    const char*              dev;
    uint64_t                 mtu, window;
    uint16_t                 irtt;
};
_Static_assert(
    sizeof(struct ifreq) == 40 && sizeof(struct route) == 120, "Linux netdevice ioctl ABI");

struct packet {
    uint8_t  op, htype, hlen, hops;
    uint32_t xid;
    uint16_t secs, flags;
    uint32_t ciaddr, yiaddr, siaddr, giaddr;
    uint8_t  chaddr[16], sname[64], file[128], cookie[4], options[336];
};
_Static_assert(offsetof(struct packet, options) == 240, "DHCP option offset");
static const uint8_t cookie[] = { 99, 130, 83, 99 };
struct lease {
    uint32_t ip, mask, router, server, resolver;
    uint32_t seconds, renew, rebind;
};
static int      fd;
static int64_t  alarm_fd;
static uint8_t  mac[6];
static uint32_t xid;
static int64_t  demand, acquired, resolver_file;

static struct linux_sockaddr_in addr(uint32_t ip, uint16_t port) {
    return (struct linux_sockaddr_in){
        .family = LINUX_AF_INET, .port = __builtin_bswap16(port), .ip = ip
    };
}

/* Ignore incomplete or unrelated broadcasts on the client port. Each option
 * consumes its tag, length and at most the remaining bytes of the datagram. */
static int reply(const struct packet* p, size_t len, struct lease* lease) {
    if (len <= offsetof(struct packet, options) || len > sizeof *p || p->op != 2 || p->htype != 1
        || p->hlen != sizeof mac || p->xid != xid || memcmp(p->chaddr, mac, sizeof mac)
        || memcmp(p->cookie, cookie, sizeof cookie))
        return 0;
    *lease = (struct lease){ .ip = p->yiaddr };
    int    kind = 0;
    size_t end = len - offsetof(struct packet, options);
    for (size_t i = 0; i < end;) {
        uint8_t tag = p->options[i++];
        if (tag == 255)
            return kind;
        if (!tag)
            continue;
        if (i == end)
            return 0;
        uint8_t n = p->options[i++];
        if (n > end - i)
            return 0;
        const uint8_t* data = p->options + i;
        i += n;
        if (tag == 53 && n == 1)
            kind = *data;
        if ((tag == 3 || tag == 6) ? (n < 4 || n % 4 != 0) : n != 4)
            continue;
        uint32_t word;
        memcpy(&word, data, sizeof word);
        switch (tag) {
            case 1:  lease->mask = word; break;
            case 3:  lease->router = word; break;
            case 6:  lease->resolver = word; break;
            case 51: lease->seconds = __builtin_bswap32(word); break;
            case 54: lease->server = word; break;
            case 58: lease->renew = __builtin_bswap32(word); break;
            case 59: lease->rebind = __builtin_bswap32(word); break;
        }
    }
    return 0;
}

static int transmit(int kind, const struct lease* lease, int selecting, uint32_t dest) {
    struct packet p = { .op = 1, .htype = 1, .hlen = sizeof mac, .xid = xid };
    memcpy(p.chaddr, mac, sizeof mac);
    memcpy(p.cookie, cookie, sizeof cookie);
    uint8_t options[] = { 53, 1, (uint8_t)kind, 55, 4, 1, 3, 6, 51 };
    memcpy(p.options, options, sizeof options);
    uint8_t* o = p.options + sizeof options;
    if (selecting && kind == REQUEST) {
        *o++ = 50;
        *o++ = 4;
        memcpy(o, &lease->ip, 4);
        o += 4;
        *o++ = 54;
        *o++ = 4;
        memcpy(o, &lease->server, 4);
        o += 4;
    }
    *o = 255;
    if (selecting)
        p.flags = __builtin_bswap16(0x8000);
    else
        p.ciaddr = lease->ip;
    struct linux_sockaddr_in server = addr(dest, SERVER_PORT);
    /* 300 is the BOOTP minimum, including the END option and padding. */
    return linux_call6(LINUX_NR_sendto, fd, (intptr_t)&p, 300, 0, (intptr_t)&server, sizeof server)
        == 300;
}

/* Linux CLOCK_MONOTONIC does not count a suspend, and can stop while a
 * host pauses its VM. At each wall-clock correction, carry forward the
 * greater elapsed time on the two clocks: a pause counts toward the lease,
 * and setting the date back cannot extend it.
 *
 * The kernel has no clock device and starts the wall clock at 1970.
 * Bedrock sets it from the host (bedrock/time.c), and after a handoff that
 * is later than this task's wake. Setting a clock that had no date is no
 * elapsed time. */
#define WALL_SET_NS                                                               \
    UINT64_C(1767225600000000000) /* 2026-01-01: bedrock/time.c, TIME_WALL_MIN_NS \
                                   */
static struct {
    uint64_t elapsed, wall, mono;
} anchor;

static uint64_t lease_time(uint64_t wall, uint64_t mono) {
    uint64_t active = mono - anchor.mono;
    uint64_t real = anchor.wall >= WALL_SET_NS && wall > anchor.wall ? wall - anchor.wall : 0;
    return anchor.elapsed + (active > real ? active : real);
}

static void clock_anchor(void) {
    uint64_t wall = bedrock_wall_ns(), mono = bedrock_now_ns();
    anchor.elapsed = lease_time(wall, mono);
    anchor.wall = wall;
    anchor.mono = mono;
}

static uint64_t lease_now(void) {
    return lease_time(bedrock_wall_ns(), bedrock_now_ns());
}

static int wait_until(uint64_t deadline, int packets) {
    struct linux_pollfd fds[] = {
        { .fd = (int32_t)alarm_fd, .events = LINUX_POLLIN }, { .fd = fd, .events = LINUX_POLLIN }
    };
    for (;;) {
        /* The timer reports a set clock only once it has been armed
         * (timerfd_settime(2), TFD_TIMER_CANCEL_ON_SET). A first setting
         * before that is seen here, so that later pauses count. */
        if (anchor.wall < WALL_SET_NS && bedrock_wall_ns() >= WALL_SET_NS)
            clock_anchor();
        uint64_t wall = bedrock_wall_ns(), now = lease_time(wall, bedrock_now_ns());
        if (now >= deadline)
            return 0;
        uint64_t                wake = wall + (deadline - now);
        struct linux_itimerspec timer = {
            .value = { (int64_t)(wake / SECOND), (int64_t)(wake % SECOND) }
        };
        const int flags = 1 | 2; /* TFD_TIMER_ABSTIME | TFD_TIMER_CANCEL_ON_SET */
        int64_t   r = linux_call6(
            LINUX_NR_timerfd_settime, alarm_fd, flags, (intptr_t)&timer, 0, 0, 0);
        if (r == -LINUX_ECANCELED) {
            clock_anchor();
            continue;
        }
        if (r < 0)
            bedrock_die("could not arm the DHCP clock");
        do {
            r = linux_ppoll(fds, packets ? 2 : 1, NULL);
        } while (r == -LINUX_EINTR);
        if (r < 0)
            bedrock_die("DHCP poll failed");
        if (!(fds[0].revents & LINUX_POLLIN)) {
            if (!packets || !(fds[1].revents & LINUX_POLLIN))
                bedrock_die("unexpected DHCP poll events");
            return lease_now() < deadline;
        }
        uint64_t count;
        r = linux_read(alarm_fd, &count, sizeof count);
        if (r == sizeof count)
            continue;
        if (r != -LINUX_ECANCELED)
            bedrock_die("DHCP clock read failed");
        clock_anchor(); /* Linux timerfd(2): a discontinuous clock change. */
    }
}

static int receive_until(uint64_t deadline, struct lease* lease, int want, uint32_t server) {
    while (wait_until(deadline, 1)) {
        struct packet            p;
        struct linux_sockaddr_in src;
        uint32_t                 len = sizeof src;
        int64_t                  r = linux_call6(
            LINUX_NR_recvfrom,
            fd,
            (intptr_t)&p,
            sizeof p,
            LINUX_MSG_TRUNC,
            (intptr_t)&src,
            (intptr_t)&len);
        if (r < 0 || len != sizeof src || src.family != LINUX_AF_INET
            || src.port != __builtin_bswap16(SERVER_PORT))
            continue;
        int kind = reply(&p, (size_t)r, lease);
        if (!lease->server || (server && lease->server != server))
            continue;
        if (kind == NAK && want == ACK)
            return NAK;
        if (kind == want && lease->ip && (want == OFFER || lease->seconds))
            return kind;
    }
    return 0;
}

static int set_address(uint64_t cmd, uint32_t ip) {
    struct ifreq req = { .name = "eth0", .address = addr(ip, 0) };
    return linux_ioctl(fd, cmd, &req) == 0;
}

static int configure(const struct lease* lease) {
    struct route route = {
        .dst = addr(0, 0),
        .mask = addr(0, 0),
        .gateway = addr(lease->router, 0),
        .flags = 3 /* RTF_UP | RTF_GATEWAY */,
        .dev = "eth0"
    };
    return lease->mask && lease->router && set_address(0x8916 /* SIOCSIFADDR */, lease->ip)
        && set_address(0x891c /* SIOCSIFNETMASK */, lease->mask)
        && linux_ioctl(fd, 0x890b /* SIOCADDRT */, &route) == 0;
}

static int open_client(void) {
    fd = (int)linux_call6(
        LINUX_NR_socket,
        LINUX_AF_INET,
        LINUX_SOCK_DGRAM | LINUX_O_CLOEXEC | LINUX_O_NONBLOCK,
        0,
        0,
        0,
        0);
    if (fd < 0)
        return 0;
    struct ifreq             req = { .name = "eth0" };
    int                      yes = 1;
    struct linux_sockaddr_in local = addr(0, CLIENT_PORT);
    if (linux_ioctl(fd, 0x8913 /* SIOCGIFFLAGS */, &req) < 0)
        return 0;
    req.flags |= 1; /* IFF_UP */
    if (linux_ioctl(fd, 0x8914 /* SIOCSIFFLAGS */, &req) < 0
        || linux_ioctl(fd, 0x8927 /* SIOCGIFHWADDR */, &req) < 0
        || linux_call6(
               LINUX_NR_setsockopt, fd, 1, 6 /* SO_BROADCAST */, (intptr_t)&yes, sizeof yes, 0)
               < 0
        || linux_call6(LINUX_NR_setsockopt, fd, 1, 25 /* SO_BINDTODEVICE */, (intptr_t)"eth0", 5, 0)
               < 0
        || linux_call6(LINUX_NR_bind, fd, (intptr_t)&local, sizeof local, 0, 0, 0) < 0)
        return 0;
    if (req.address.family != 1 /* ARPHRD_ETHER */)
        return 0;
    memcpy(mac, req.data + 2, sizeof mac);
    /* A frame sent before the link reports carrier can be lost. On the Mac
     * NAT IFF_RUNNING was clear right after IFF_UP in 4 of 4 boots, 8 of 10
     * first DISCOVERs sent then went unanswered, and the next is a second
     * later. Linux's own client waits for carrier before it sends
     * (net/ipv4/ipconfig.c, ic_open_devs). Bounded by a second: with no
     * link the DISCOVERs go out and back off as usual. */
    for (uint32_t i = 0; i < 1000; i++) {
        struct ifreq link = { .name = "eth0" };
        if (linux_ioctl(fd, 0x8913 /* SIOCGIFFLAGS */, &link) < 0)
            return 0;
        if (link.flags & 0x40) /* IFF_RUNNING */
            break;
        wait_until(lease_now() + SECOND / 1000, 0);
    }
    return 1;
}

static void transaction(void) {
    if (linux_getrandom(&xid, sizeof xid) != sizeof xid)
        bedrock_die("DHCP transaction ID failed");
}

/* Renew with the granting server at T1 and broadcast to any server at T2.
 * The return time for an ACK is the send time of the matching request. */
static uint64_t renew_lease(struct lease* lease, uint64_t began) {
    if (lease->seconds == UINT32_MAX) {
        for (;;)
            wait_until(lease_now() + 86400 * SECOND, 0);
    }
    uint64_t duration = lease->seconds * SECOND;
    uint64_t t1 = lease->renew * SECOND, t2 = lease->rebind * SECOND;
    if (!t1)
        t1 = duration / 2;
    if (!t2)
        t2 = duration / 8 * 7;
    if (t1 >= t2 || t2 >= duration) {
        t1 = duration / 2;
        t2 = duration / 8 * 7;
    }
    wait_until(began + t1, 0);
    transaction();
    for (;;) { /* Bounded by expiry. */
        uint64_t now = lease_now(), expire = began + duration;
        if (now >= expire)
            return 0;
        int      unicast = now < began + t2;
        uint64_t end = unicast ? began + t2 : expire;
        uint64_t retry = (end - now) / 2;
        if (retry < 60 * SECOND)
            retry = 60 * SECOND;
        uint64_t     deadline = retry < end - now ? now + retry : end;
        uint32_t     dest = unicast ? lease->server : BROADCAST;
        struct lease ack = { 0 };
        if (transmit(REQUEST, lease, 0, dest)) {
            int kind = receive_until(deadline, &ack, ACK, unicast ? dest : 0);
            if (kind == NAK)
                return 0;
            if (kind == ACK && ack.ip == lease->ip && (!ack.mask || ack.mask == lease->mask)
                && (!ack.router || ack.router == lease->router))
            {
                if (!ack.resolver)
                    ack.resolver = lease->resolver;
                ack.mask = lease->mask;
                ack.router = lease->router;
                *lease = ack;
                return now;
            }
            if (kind == ACK)
                return 0; /* Reacquire changed routing parameters. */
        }
        wait_until(deadline, 0);
    }
}

/* Removing the address also removes the old routes before reacquisition. */
static void run_client(void) {
    if (!set_address(0x8916, 0))
        return;
    for (uint32_t backoff = 1;;) {
        struct lease offer = { 0 }, ack = { 0 };
        uint64_t     deadline = lease_now() + backoff * SECOND;
        transaction();
        if (transmit(DISCOVER, &offer, 1, BROADCAST)
            && receive_until(deadline, &offer, OFFER, 0) == OFFER)
        {
            uint64_t began = lease_now();
            deadline = began + backoff * SECOND;
            if (transmit(REQUEST, &offer, 1, BROADCAST)
                && receive_until(deadline, &ack, ACK, offer.server) == ACK && ack.ip == offer.ip
                && configure(&ack))
            {
                uint8_t signal = 1;
                if (linux_pwrite64(resolver_file, &ack.resolver, 4, 0) != 4)
                    bedrock_die("could not publish the DHCP resolver");
                if (linux_write(acquired, &signal, 1) != 1)
                    bedrock_die("could not signal the DHCP lease");
                print_str(BEDROCK_STDERR, "bedrock: DHCP: eth0 address and route ready\n");
                do {
                    uint32_t previous = ack.resolver;
                    began = renew_lease(&ack, began);
                    if (began && previous != ack.resolver
                        && linux_pwrite64(resolver_file, &ack.resolver, 4, 0) != 4)
                        bedrock_die("could not renew the DHCP resolver");
                } while (began);
                if (linux_read(acquired, &signal, 1) != 1)
                    bedrock_die("could not withdraw the DHCP lease");
                backoff = 1;
                deadline = lease_now();
            }
            if (!set_address(0x8916, 0))
                return;
        }
        wait_until(deadline, 0);
        if (backoff < 32)
            backoff *= 2;
    }
}

static void worker(void* unused) {
    (void)unused;
    struct linux_pollfd wake = { .fd = (int32_t)demand, .events = LINUX_POLLIN };
    int64_t             n;
    do {
        n = linux_ppoll(&wake, 1, NULL);
    } while (n == -LINUX_EINTR);
    if (n != 1 || !(wake.revents & LINUX_POLLIN))
        bedrock_die("DHCP request pipe failed");
    anchor.wall = bedrock_wall_ns();
    anchor.mono = bedrock_now_ns();
    alarm_fd = linux_timerfd_create(LINUX_CLOCK_REALTIME, LINUX_TFD_CLOEXEC);
    if (alarm_fd < 0)
        bedrock_die("could not open the DHCP clock");
    for (;;) { /* Device discovery, loss and reacquisition are independent of boot. */
        if (open_client())
            run_client();
        if (fd >= 0 && linux_close(fd) < 0)
            bedrock_die("could not close the DHCP socket");
        wait_until(lease_now() + SECOND, 0);
    }
}

/* Both FIFOs live on the initramfs. Keeping both ends open in the worker
 * lets Bedrock processes come and go. Only the worker takes the acquired byte
 * back: that pipe is readable exactly while the lease is held, which is
 * how the UDP device answers a SYS_UDP_ROUTE question (bedrock/udp.c).
 * Linux fifo(7), mknodat(2), and wait(2), __WCLONE: a clone with exit
 * signal zero is outside the wait4(-1, 0) set of init's cell processes.
 * Fork before opening the store, mapping cells or starting any threads. */
void dhcp_boot(void) {
    const int64_t mode = 0010000 | 0600; /* S_IFIFO, owner-only */
    if (linux_call6(33 /* mknodat */, LINUX_AT_FDCWD, (intptr_t)DHCP_DEMAND, mode, 0, 0, 0) < 0
        || linux_call6(33, LINUX_AT_FDCWD, (intptr_t)DHCP_ACQUIRED, mode, 0, 0, 0) < 0)
        bedrock_die("could not create the DHCP pipes");
    demand = linux_openat(
        LINUX_AT_FDCWD, DHCP_DEMAND, LINUX_O_RDWR | LINUX_O_NONBLOCK | LINUX_O_CLOEXEC);
    acquired = linux_openat(
        LINUX_AT_FDCWD, DHCP_ACQUIRED, LINUX_O_RDWR | LINUX_O_NONBLOCK | LINUX_O_CLOEXEC);
    resolver_file = linux_openat_create(DHCP_RESOLVER, 0600);
    static uint8_t stack[16384] __attribute__((aligned(16)));
    if (demand < 0 || acquired < 0 || resolver_file < 0
        || linux_clone_thread(0, stack + sizeof stack, 0, worker, NULL) < 0)
        bedrock_die("could not start the DHCP task");
    if (linux_close(demand) < 0 || linux_close(acquired) < 0 || linux_close(resolver_file) < 0)
        bedrock_die("could not release the DHCP pipes");
}

/* Linux fifo(7) and pipe(7): with no process holding the FIFO open for
 * reading, a nonblocking open for writing fails with ENXIO, and a write
 * after the last reader went fails with EPIPE. kill(2): PID 1 gets no
 * signal it installed no handler for, SIGPIPE included. The task keeps
 * its read end for life, so it has ended, and said why. Bedrock
 * goes on without an address. */
void dhcp_request(void) {
    int64_t out = linux_openat(
        LINUX_AT_FDCWD, DHCP_DEMAND, LINUX_O_WRONLY | LINUX_O_NONBLOCK | LINUX_O_CLOEXEC);
    uint8_t signal = 1;
    int64_t n = out < 0 ? out : linux_write(out, &signal, 1);
    if (out >= 0 && linux_close(out) < 0)
        bedrock_die("could not close the DHCP pipe");
    if (n == -LINUX_ENXIO || n == -LINUX_EPIPE) {
        print_str(
            BEDROCK_STDERR, "bedrock: DHCP: the task has ended: no address will be acquired\n");
        return;
    }
    if (n != 1 && n != -LINUX_EAGAIN)
        bedrock_die("could not wake the DHCP task");
}
