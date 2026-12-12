#include "bedrock/udp.h"

#include "cell/sys.h"
#include "bedrock/cap.h"
#include "bedrock/cell.h"
#include "linux/dhcp.h"
#include "bedrock/linux.h"
#include "bedrock/mem.h"
#include "bedrock/bedrock.h"

/* Linux arm64 UAPI: asm-generic/unistd.h, linux/in.h, asm-generic/socket.h,
 * linux/time_types.h. MSG_TRUNC returns the original length via recvfrom(2)
 * even when the caller's buffer is smaller.
 *
 * Linux fds are nonnegative signed ints. These epoll data keys cannot
 * coincide with a descriptor, including after the kernel reuses one. The
 * clipboard, build and browser blob ports reserve +2, +3 and +5
 * (bedrock/clipboard.c, bedrock/port.c). The main loop offers them events first. */
#define UDP_INPUT_KEY (UINT64_C(1) << 32)
#define UDP_TIMER_KEY (UDP_INPUT_KEY + 1)
#define UDP_LEASE_KEY (UDP_INPUT_KEY + 4)
#define EMSGSIZE      90                  /* Linux asm-generic/errno.h */
#define ENETUNREACH   101                 /* Linux asm-generic/errno.h */
#define EPOLLET       (UINT32_C(1) << 31) /* Linux eventpoll.h */
static int64_t  sock = -1, timer = -1;
static int64_t  resolver = -1; /* optional: boot roots share the booting image's DHCP worker */
static int64_t  lease = -1;    /* the DHCP task's FIFO, readable while it holds a lease */
static uint32_t endpoint = UINT32_MAX, peer = UINT32_MAX;
static uint64_t deadline;
static int      paused;
static int      bound;    /* the socket has a local port after the first datagram send */
static int      deferred; /* the DHCP task configures the address and route after boot */
static int      asked;    /* a SYS_UDP_ROUTE question waits for the lease */
static int      owed;     /* the lease came while the Channel had no room for the answer */

void udp_open(uint32_t ep, uint32_t other, int dhcp) {
    if (sock != -1 || timer != -1 || ep == other) {
        bedrock_die("bug: UDP Channel opened twice or with one endpoint");
    }
    sock = linux_call6(
        LINUX_NR_socket,
        LINUX_AF_INET,
        LINUX_SOCK_DGRAM | LINUX_O_NONBLOCK | LINUX_O_CLOEXEC,
        0,
        0,
        0,
        0);
    timer = linux_timerfd_create(LINUX_CLOCK_MONOTONIC, LINUX_O_NONBLOCK | LINUX_TFD_CLOEXEC);
    if (sock < 0 || timer < 0) {
        bedrock_die("quic=: could not open the UDP socket or monotonic timer");
    }
    /* linux/in.h: IP_MTU_DISCOVER = 10, IP_PMTUDISC_DO = 2. RFC 9000
     * section 14 prohibits IPv4 fragmentation of QUIC datagrams. */
    const int discover = 2;
    if (linux_call6(LINUX_NR_setsockopt, sock, 0, 10, (intptr_t)&discover, sizeof discover, 0) < 0)
        bedrock_die("could not require unfragmented UDP");
    deferred = dhcp;
    if (deferred) {
        lease = linux_openat(
            LINUX_AT_FDCWD, DHCP_ACQUIRED, LINUX_O_RDONLY | LINUX_O_NONBLOCK | LINUX_O_CLOEXEC);
        resolver = linux_openat(LINUX_AT_FDCWD, DHCP_RESOLVER, LINUX_O_RDONLY | LINUX_O_CLOEXEC);
        if (lease < 0 || (resolver < 0 && resolver != -LINUX_ENOENT))
            bedrock_die("could not open the DHCP lease or resolver");
        bedrock_watch_event(lease, LINUX_EPOLL_CTL_ADD, LINUX_EPOLLIN | EPOLLET, UDP_LEASE_KEY);
        dhcp_request();
    }
    endpoint = ep;
    peer = other;
    bedrock_watch_event(sock, LINUX_EPOLL_CTL_ADD, LINUX_EPOLLIN, UDP_INPUT_KEY);
    bedrock_watch_event(timer, LINUX_EPOLL_CTL_ADD, LINUX_EPOLLIN, UDP_TIMER_KEY);
}

int udp_pending(void) {
    return endpoint != UINT32_MAX && !paused && (bound || deadline != 0);
}
int udp_peer(uint32_t obj) {
    return peer != UINT32_MAX && obj == peer;
}

void udp_closed(uint32_t ep) {
    if (ep != endpoint) {
        return;
    }
    /* No cell or queued message can hold Bedrock's end. Release the only SEND
     * on it; the ordinary discard pass frees the pair when the cell end
     * loses its last holder. This also holds for a receive cap in a cycle. */
    if (object_release(peer, SYS_RIGHT_SEND) != ENDPOINT_NO_SENDERS) {
        bedrock_die("bug: UDP device endpoint has another sender");
    }
    endpoint = peer = UINT32_MAX;
    if (linux_close(sock) < 0 || linux_close(timer) < 0) {
        bedrock_die("could not close the UDP socket or timer");
    }
    if (lease >= 0 && linux_close(lease) < 0)
        bedrock_die("could not close the lease watch");
    if (resolver >= 0 && linux_close(resolver) < 0)
        bedrock_die("could not close the DHCP resolver");
    resolver = lease = sock = timer = -1;
    paused = bound = deferred = asked = owed = 0;
    deadline = 0;
}

static int64_t arm_timer(const uint8_t* bytes, uint64_t size) {
    struct sys_udp_timer msg;
    if (size != sizeof msg) {
        return SYS_E_INVALID;
    }
    memcpy(&msg, bytes, sizeof msg);
    if (msg.reserved != 0 || msg.zero != 0 || msg.deadline_ns > INT64_MAX) {
        return SYS_E_INVALID;
    }
    struct linux_itimerspec spec = {
        .value = { (int64_t)(msg.deadline_ns / 1000000000),
                   (int64_t)(msg.deadline_ns % 1000000000) }
    };
    /* <linux/timerfd.h>: TFD_TIMER_ABSTIME = 1. Both timespecs zero cancel. */
    if (linux_call6(LINUX_NR_timerfd_settime, timer, 1, (intptr_t)&spec, 0, 0, 0) < 0) {
        return SYS_E_IO;
    }
    deadline = msg.deadline_ns;
    return 0;
}

static void push(struct queue* q, const void* bytes, uint64_t size) {
    if (queue_push(q, bytes, size, NULL, 0, UINT32_MAX, 0, 0) == NULL) {
        bedrock_die("bug: UDP push to a queue with no room");
    }
}

/* Whether the DHCP task holds a lease: its byte is in the FIFO. */
static int lease_held(void) {
    struct linux_timespec zero = { 0 };
    struct linux_pollfd   p = { .fd = (int32_t)lease, .events = LINUX_POLLIN };
    int64_t               n;
    do { /* Bound: a zero timeout is not interrupted twice */
        n = linux_ppoll(&p, 1, &zero);
    } while (n == -LINUX_EINTR);
    if (n < 0)
        bedrock_die("could not poll the DHCP lease");
    return n == 1 && (p.revents & LINUX_POLLIN) != 0;
}

static void route_answer(struct queue* q) {
    struct sys_udp_route m = { .kind = SYS_UDP_ROUTE };
    if (resolver >= 0
        && linux_pread64(resolver, &m.resolver, sizeof m.resolver, 0) != sizeof m.resolver)
        bedrock_die("could not read the DHCP resolver");
    push(q, &m, sizeof m);
    asked = 0;
    cell_offer(endpoint);
}

/* Without a lease to wait for, the address and route are whatever the boot
 * gave, so the answer is at once. A full Channel refuses the question: it
 * is asked again. */
static int64_t ask_route(const uint8_t* bytes, uint64_t size) {
    struct sys_udp_route msg;
    if (size != sizeof msg) {
        return SYS_E_INVALID;
    }
    memcpy(&msg, bytes, sizeof msg);
    if (msg.reserved != 0 || msg.resolver != 0) {
        return SYS_E_INVALID;
    }
    struct queue* q = object_queue(endpoint);
    if (q->count == SYS_CHANNEL_DEPTH) {
        return SYS_E_FULL;
    }
    asked = 1;
    if (lease < 0 || lease_held()) {
        route_answer(q);
    }
    return 0;
}

/* The lease arrived, or the Channel has room after it did. */
static void lease_edge(void) {
    struct queue* q = object_queue(endpoint);
    if (!asked || !lease_held()) {
        return;
    }
    if (q->count == SYS_CHANNEL_DEPTH) {
        owed = 1; /* udp_resume raises this edge again */
        return;
    }
    route_answer(q);
}

int64_t udp_send(const uint8_t* bytes, uint64_t size) {
    const uint64_t header = offsetof(struct sys_udp_datagram, data);
    if (!bedrock_locked() || endpoint == UINT32_MAX) {
        bedrock_die("bug: UDP send outside a live Channel");
    }
    uint16_t kind;
    if (size < sizeof kind) {
        return SYS_E_INVALID;
    }
    memcpy(&kind, bytes, sizeof kind);
    if (kind == SYS_UDP_TIMER) {
        return arm_timer(bytes, size);
    }
    if (kind == SYS_UDP_ROUTE) {
        return ask_route(bytes, size);
    }
    if (kind != SYS_UDP_DATAGRAM || size < header || size > header + SYS_UDP_MAX) {
        return SYS_E_INVALID;
    }
    struct sys_udp_datagram msg;
    memcpy(&msg, bytes, header);
    if (msg.port == 0) {
        return SYS_E_INVALID;
    }
    if (msg.address[0] == 255 && msg.address[1] == 255 && msg.address[2] == 255
        && msg.address[3] == 255)
        return SYS_E_IO; /* The cell socket has no SO_BROADCAST, even before a route exists. */
    struct linux_sockaddr_in addr = {
        .family = LINUX_AF_INET, .port = __builtin_bswap16(msg.port)
    };
    memcpy(&addr.ip, msg.address, sizeof addr.ip);
    if (!bound) {
        /* Bind an ephemeral port before sending, so even a failed sendto
         * leaves an unambiguous answer to the scheduler's wakeup check. */
        struct linux_sockaddr_in local = { .family = LINUX_AF_INET };
        if (linux_call6(LINUX_NR_bind, sock, (intptr_t)&local, sizeof local, 0, 0, 0) < 0) {
            return SYS_E_IO;
        }
        bound = 1;
    }
    /* Reserve room for a path error before the synchronous send. This lock
     * is held through sendto, so another event cannot consume that room. */
    struct queue* q = object_queue(endpoint);
    if (q->count == SYS_CHANNEL_DEPTH)
        return SYS_E_FULL;
    int64_t n = linux_call6(
        LINUX_NR_sendto,
        sock,
        (intptr_t)(bytes + header),
        (int64_t)(size - header),
        0,
        (intptr_t)&addr,
        sizeof addr);
    /* The DHCP task has no route yet, or lost its lease. The datagram is
     * lost as on the wire and the transport retransmits it. Delivering it
     * late instead would give the transport the wait as its round trip. */
    if (n == -EMSGSIZE && size - header <= 1200) {
        msg.kind = SYS_UDP_PATH_TOO_SMALL;
        push(q, &msg, header);
        cell_offer(endpoint);
        return SYS_E_IO;
    }
    if (deferred && n == -ENETUNREACH)
        return 0;
    if (n == -LINUX_EAGAIN || n == -LINUX_ENOBUFS) {
        return SYS_E_FULL;
    }
    return n == (int64_t)(size - header) ? 0 : SYS_E_IO;
}

/* At most one queue's worth per wake, including datagrams lost to length
 * checks, so a busy peer cannot keep the Bedrock lock. */
static void receive(struct queue* q) {
    for (uint32_t i = 0; i < SYS_CHANNEL_DEPTH && q->count < SYS_CHANNEL_DEPTH; i++) {
        struct linux_sockaddr_in addr;
        uint32_t                 len = sizeof addr;
        struct sys_udp_datagram  d;
        int64_t                  n = linux_call6(
            LINUX_NR_recvfrom,
            sock,
            (intptr_t)d.data,
            SYS_UDP_MAX,
            LINUX_MSG_TRUNC,
            (intptr_t)&addr,
            (intptr_t)&len);
        if (n < 0) {
            /* EAGAIN ends the ready batch. An asynchronous UDP error (for
             * instance ICMP port unreachable) also consumes this readiness;
             * loss or an unreachable peer is the transport's to time out. */
            break;
        }
        if (n > SYS_UDP_MAX || len != sizeof addr || addr.family != LINUX_AF_INET) {
            continue;
        }
        d.kind = SYS_UDP_DATAGRAM;
        d.port = __builtin_bswap16(addr.port);
        memcpy(d.address, &addr.ip, sizeof d.address);
        push(q, &d, offsetof(struct sys_udp_datagram, data) + (uint64_t)n);
    }
}

void udp_resume(void) {
    if (endpoint != UINT32_MAX && owed && object_queue(endpoint)->count < SYS_CHANNEL_DEPTH) {
        /* EPOLL_CTL_MOD polls the descriptor and queues its event when it
         * is ready, edge-triggered or not (Linux fs/eventpoll.c, ep_modify):
         * the main loop answers, as it does when the lease arrives. Before
         * the socket's watch, so that the answer is not behind its backlog. */
        owed = 0;
        bedrock_watch_event(lease, LINUX_EPOLL_CTL_MOD, LINUX_EPOLLIN | EPOLLET, UDP_LEASE_KEY);
    }
    if (endpoint != UINT32_MAX && paused && object_queue(endpoint)->count < SYS_CHANNEL_DEPTH) {
        paused = 0;
        bedrock_watch_event(sock, LINUX_EPOLL_CTL_ADD, LINUX_EPOLLIN, UDP_INPUT_KEY);
        bedrock_watch_event(timer, LINUX_EPOLL_CTL_ADD, LINUX_EPOLLIN, UDP_TIMER_KEY);
    }
}

int udp_readable(uint64_t key) {
    if (key == UDP_LEASE_KEY) {
        bedrock_lock();
        if (endpoint != UINT32_MAX) {
            lease_edge();
        }
        bedrock_unlock();
        return 1;
    }
    if (key != UDP_INPUT_KEY && key != UDP_TIMER_KEY) {
        return 0;
    }
    bedrock_lock();
    if (endpoint != UINT32_MAX && !paused) {
        struct queue* q = object_queue(endpoint);
        if (q->count < SYS_CHANNEL_DEPTH && key == UDP_TIMER_KEY) {
            uint64_t n;
            int64_t  r = linux_read(timer, &n, sizeof n);
            if (r == sizeof n) {
                struct sys_udp_timer m = { .kind = SYS_UDP_TIMER, .deadline_ns = deadline };
                push(q, &m, sizeof m);
                deadline = 0;
            } else if (r != -LINUX_EAGAIN && r != -LINUX_EINTR) {
                bedrock_die("UDP timer read failed");
            }
        } else if (key == UDP_INPUT_KEY) {
            receive(q);
        }
        if (q->count != 0) {
            cell_offer(endpoint);
        }
        if (endpoint != UINT32_MAX && q->count == SYS_CHANNEL_DEPTH) {
            paused = 1;
            /* DEL also suspends EPOLLERR, which ignores an empty mask. */
            bedrock_watch_event(sock, LINUX_EPOLL_CTL_DEL, 0, UDP_INPUT_KEY);
            bedrock_watch_event(timer, LINUX_EPOLL_CTL_DEL, 0, UDP_TIMER_KEY);
        }
        /* A timer can be the last possible wakeup. Its message may have
         * no waiting taker, and a full queue can suspend both watches. */
        if (!udp_pending()) {
            bedrock_cell_stopped();
        }
    }
    bedrock_unlock();
    return 1;
}
