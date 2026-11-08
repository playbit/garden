/* sv/agent.c: the agent port (docs/m6.md 2). The port is a character
 * device of the console driver, /dev/vport<n>p1, the second port of the
 * device whose first is the Mac's input (docs/vzrun.md 2); vzrun bridges
 * it to a Unix socket on the Mac. Reads are the main thread's: each read of
 * up to SYS_MSG_MAX bytes is one message on the gateway's endpoint, and a
 * full queue pauses the reading until the gateway drains it, so the port's
 * own buffer is the back-pressure. Writes come from the gateway's MSG_SEND
 * on a cell's thread: what the port does not take at once waits in a ring
 * of AGENT_OUT_MAX bytes, which the main thread writes out when the port is
 * writable again. */
#include "sv/agent.h"

#include "cell/sys.h"
#include "sv/cap.h"
#include "sv/cell.h"
#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/sv.h"

static int64_t  fd = -1;
static int      reading; /* EPOLLIN is armed: the gateway's queue has room */
static uint8_t  in[SYS_MSG_MAX];
static uint8_t  out[AGENT_OUT_MAX]; /* a ring: bytes waiting for the port */
static uint64_t out_head;           /* the oldest waiting byte */
static uint64_t out_len;
static uint64_t in_bytes;
static uint64_t out_bytes;
static uint64_t pauses;

/* What the main thread's wait watches the port for. */
static void interest(void) {
    uint32_t events = 0;
    if (reading) {
        events |= LINUX_EPOLLIN;
    }
    if (out_len != 0) {
        events |= LINUX_EPOLLOUT;
    }
    sv_watch_set(fd, events);
}

int agent_open(void) {
    for (uint32_t i = 0; i < 10; i++) { /* Bound: virtio devices 0 to 9, as sv/input.c looks */
        char path[] = "/dev/vport0p1";
        path[sizeof path - 4] = (char)('0' + i);
        int64_t r = linux_openat(
            LINUX_AT_FDCWD, path, LINUX_O_RDWR | LINUX_O_NONBLOCK | LINUX_O_CLOEXEC);
        if (r == -LINUX_ENOENT || r == -LINUX_ENXIO) {
            continue;
        }
        if (r < 0) {
            sv_die("agent: cannot open the console port");
        }
        fd = r;
        reading = 1;
        sv_watch(fd);
        print_str(SV_STDERR, "sv: agent: ");
        print_str(SV_STDERR, path + 5);
        print_str(SV_STDERR, ": the agent port\n");
        return 1;
    }
    return 0;
}

/* What waits goes out while the port takes it. */
static void flush_out(void) {
    while (out_len != 0) { /* Bound: a write takes bytes or ends the loop */
        uint64_t n = out_len;
        if (out_head + n > AGENT_OUT_MAX) {
            n = AGENT_OUT_MAX - out_head; /* up to the ring's end; the rest next time */
        }
        int64_t w = linux_write(fd, out + out_head, n);
        if (w == -LINUX_EAGAIN) {
            break;
        }
        if (w <= 0) {
            sv_die("agent: the port could not be written");
        }
        out_head = (out_head + (uint64_t)w) % AGENT_OUT_MAX;
        out_len -= (uint64_t)w;
        out_bytes += (uint64_t)w;
    }
    interest();
}

int64_t agent_send(const uint8_t* bytes, uint64_t n) {
    if (!sv_locked()) {
        sv_die("bug: a send to the port without the lock");
    }
    if (fd < 0) {
        return SYS_E_INVALID;
    }
    if (n > AGENT_OUT_MAX - out_len) {
        return SYS_E_FULL;
    }
    uint64_t at = (out_head + out_len) % AGENT_OUT_MAX;
    uint64_t first = n;
    if (at + first > AGENT_OUT_MAX) {
        first = AGENT_OUT_MAX - at;
    }
    memcpy(out + at, bytes, first);
    memcpy(out, bytes + first, n - first);
    out_len += n;
    flush_out();
    return 0;
}

/* The port's bytes, a read at a time, each a message for the gateway; a
 * full queue pauses the reading until the gateway drains it. */
static void read_in(void) {
    struct queue* q = object_queue(sv_agent_endpoint);
    uint32_t      pushed = 0;
    while (q->count < SYS_CHANNEL_DEPTH) { /* Bound: the queue's depth */
        int64_t n = linux_read(fd, in, sizeof in);
        if (n == -LINUX_EAGAIN || n == 0) {
            break;
        }
        if (n < 0) {
            sv_die("agent: the port could not be read");
        }
        if (queue_push(q, in, (uint64_t)n, 0, 0) < 0) {
            sv_die("bug: a push into a queue with room failed");
        }
        in_bytes += (uint64_t)n;
        pushed++;
    }
    if (pushed != 0) {
        cell_deliver(sv_agent_cell);
    }
    if (q->count == SYS_CHANNEL_DEPTH && reading) {
        reading = 0;
        pauses++;
        interest();
    }
}

int agent_readable(int64_t which, uint32_t events) {
    if (fd < 0 || which != fd) {
        return 0;
    }
    sv_lock();
    if ((events & LINUX_EPOLLOUT) != 0) {
        flush_out();
    }
    if ((events & LINUX_EPOLLIN) != 0 && reading) {
        read_in();
    }
    sv_unlock();
    return 1;
}

void agent_resume(void) {
    if (fd < 0 || reading) {
        return;
    }
    if (object_queue(sv_agent_endpoint)->count < SYS_CHANNEL_DEPTH) {
        reading = 1;
        interest();
    }
}

int agent_pending(void) {
    return fd >= 0;
}

void agent_report(void) {
    if (fd < 0) {
        return;
    }
    print_str(SV_STDERR, "sv: agent: ");
    print_u64(SV_STDERR, in_bytes);
    print_str(SV_STDERR, " bytes in, ");
    print_u64(SV_STDERR, out_bytes);
    print_str(SV_STDERR, " out, ");
    print_u64(SV_STDERR, pauses);
    print_str(SV_STDERR, " pauses\n");
}
