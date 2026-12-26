/* bedrock/time.c: the time port (bedrock/time.h; docs/time.md). Bedrock writes 8 bytes to
 * ask, its monotonic clock, and the host answers with a struct time_record
 * that carries them back. Bedrock knows how long the answer took, so it knows
 * what its own clock said at the moment the host read the host's: some
 * value between the ask and the answer. Only when the host's time is
 * outside that range is the kernel's clock wrong for certain, and only
 * then is it stepped, to the host's time plus half the round trip. A
 * record nobody asked for is a notice: the host's clock may have moved
 * against ours, and Bedrock asks. Reads are the main thread's. */
#include "bedrock/time.h"

#include "cell/sys.h"
#include "bedrock/linux.h"
#include "bedrock/mem.h"
#include "bedrock/port.h"
#include "bedrock/print.h"
#include "bedrock/sim.h"
#include "bedrock/bedrock.h"

#define TIME_PORT    4                        /* /dev/vport<n>p4, "garden-time" in vzrun */
#define TIME_WAIT_NS 1000000000u              /* for the port and the first answer: both take */
                                              /* under a millisecond when the host is there   */
#define TIME_SAID_NS 10000000                 /* a later step this large gets a line: a sleep  */
                                              /* or a set clock, not a minute's drift          */
#define TIME_WALL_MIN_NS 1767225600000000000u /* 2026-01-01, lib/kvt.h's epoch: a host */
                                              /* that says earlier has no clock        */
#define TIME_WALL_MAX_NS ((uint64_t)INT64_MAX / 2) /* 2116: half a timespec's range, */
                                                   /* so adding a round trip fits    */
#define TIME_ANSWER_MAX_NS 10000000000u /* an ask out this long when a notice comes was  */
                                        /* lost: ten thousand times what an answer takes */
#define TIME_OFFSET_MAX_S 64800         /* 18 hours: every zone there has been   */
#define TIME_RECORDS_MAX  16            /* taken in one turn of the main thread  */

static int64_t         port_fd = -1;
static uint64_t        asked_ns; /* bedrock_now_ns of the ask that is out, 0 for none */
static int             again;    /* a notice came while an ask was out: ask after its answer */
static int             answered; /* the clock has been checked against the host once */
static uint64_t        host_origin_ns; /* host uptime at guest monotonic zero */
static uint8_t         in[sizeof(struct time_record)];
static uint64_t        in_len;      /* bytes of a record read so far */
static int             closed_said; /* the host's end was found closed, and that was said */
static struct sys_zone zone = { .utc_offset_s = 0, .reserved = 0, .name = "UTC" };

/* The ask: 1 when the port took it, 0 when it would block, which it does
 * until the host has connected its end. */
static int ask(void) {
    uint64_t now = bedrock_now_ns();
    if (now == 0 || asked_ns != 0) {
        bedrock_die("bug: time: an ask at time zero, or with one out");
    }
    int64_t w = linux_write(port_fd, &now, sizeof now);
    if (w == -LINUX_EAGAIN) {
        return 0;
    }
    if (w != (int64_t)sizeof now) {
        bedrock_die("time: the time port could not be written");
    }
    asked_ns = now;
    return 1;
}

/* The host is not at its end of the port: a read gave 0 bytes, which the
 * console driver does only while that end is not connected, or an ask
 * would block, which it does then and when the host has left a queue of
 * asks unread. Not the end of Bedrock: whether Virtualization.framework
 * disconnects a port for a moment, around a sleep of the Mac say, is not
 * known. Said once per time it happens; the next record that comes
 * clears it. */
static void host_closed(void) {
    if (!closed_said) {
        closed_said = 1;
        print_str(
            BEDROCK_STDERR,
            "bedrock: time: the host's end of the time port is closed or takes no ask\n");
    }
}

/* An ask once the first was answered. One the port does not take is not
 * made: the host sends a notice when it is back, and that one asks. */
static void ask_again(void) {
    if (!ask()) {
        host_closed();
    }
}

/* ns as milliseconds with three decimals and a sign. */
static void print_ms(int64_t ns) {
    uint64_t us = (uint64_t)(ns < 0 ? -ns : ns) / 1000;
    char     frac[5] = {
        '.', (char)('0' + us / 100 % 10), (char)('0' + us / 10 % 10), (char)('0' + us % 10), 0
    };
    print_str(BEDROCK_STDERR, ns < 0 ? "-" : "+");
    print_u64(BEDROCK_STDERR, us / 1000);
    print_str(BEDROCK_STDERR, frac);
    print_str(BEDROCK_STDERR, " ms");
}

static void print_zone(void) {
    print_str(BEDROCK_STDERR, zone.name);
    print_str(BEDROCK_STDERR, zone.utc_offset_s < 0 ? " -" : " +");
    print_u64(
        BEDROCK_STDERR, (uint64_t)(zone.utc_offset_s < 0 ? -zone.utc_offset_s : zone.utc_offset_s));
    print_str(BEDROCK_STDERR, " s");
}

/* The record's zone becomes the zone; a change after the first gets a line. */
static void zone_take(const struct time_record* r) {
    if (r->utc_offset_s == zone.utc_offset_s && memcmp(r->zone, zone.name, sizeof zone.name) == 0) {
        return;
    }
    zone.utc_offset_s = r->utc_offset_s;
    memcpy(zone.name, r->zone, sizeof zone.name);
    if (answered) {
        print_str(BEDROCK_STDERR, "bedrock: time: zone ");
        print_zone();
        print_str(BEDROCK_STDERR, "\n");
    }
}

/* The answer to the ask that is out. The host read its clock, r->wall_ns,
 * at some moment between the ask and now, rt apart; ours then said a
 * value in [now - rt, now]. Inside that range our clock may be right and
 * stays; outside it the clock steps to the middle of what it may be. */
static void answer_take(const struct time_record* r) {
    uint64_t received = bedrock_now_ns();
    uint64_t rt = received - asked_ns;
    /* Keep exact sample intervals across normal time checks. Recalibrate
     * after a pause or drift puts the old translation outside the round trip. */
    if (r->uptime_ns < asked_ns + rt / 2)
        bedrock_die("time: host uptime before guest boot");
    if (!answered || r->uptime_ns - asked_ns < host_origin_ns
        || r->uptime_ns - host_origin_ns > received)
    {
        host_origin_ns = r->uptime_ns - asked_ns - rt / 2;
    }
    uint64_t now = bedrock_wall_ns();
    int64_t  step = 0;
    asked_ns = 0;
    if (r->wall_ns > now || r->wall_ns + rt < now) {
        uint64_t              to = r->wall_ns + rt / 2;
        struct linux_timespec ts = {
            .sec = (int64_t)(to / 1000000000u), .nsec = (int64_t)(to % 1000000000u)
        };
        if (linux_clock_settime(LINUX_CLOCK_REALTIME, &ts) < 0) {
            bedrock_die("time: clock_settime failed");
        }
        step = (int64_t)(to - now);
    }
    if (!answered) {
        print_str(BEDROCK_STDERR, "bedrock: time: the host's, ");
        print_u64(BEDROCK_STDERR, bedrock_wall_ns() / 1000000u);
        print_str(BEDROCK_STDERR, " ms since 1970, zone ");
        print_zone();
        print_str(BEDROCK_STDERR, ", round trip ");
        print_u64(BEDROCK_STDERR, rt / 1000);
        print_str(BEDROCK_STDERR, " us\n");
    } else if (step >= TIME_SAID_NS || step <= -TIME_SAID_NS) {
        print_str(BEDROCK_STDERR, "bedrock: time: stepped ");
        print_ms(step);
        print_str(BEDROCK_STDERR, ", round trip ");
        print_u64(BEDROCK_STDERR, rt / 1000);
        print_str(BEDROCK_STDERR, " us\n");
    }
    answered = 1;
    if (again) {
        again = 0;
        ask_again();
    }
}

uint64_t time_from_host(uint64_t uptime_ns) {
    /* A burst buffered during a VM pause can straddle the first time
     * reply after resume. The old offset includes time the guest clock
     * stood still, and the new one puts those samples before the pause.
     * Keep this stream between its last timestamp and receipt. */
    static uint64_t last;
    uint64_t        sample = uptime_ns > host_origin_ns ? uptime_ns - host_origin_ns : 0;
    uint64_t        now = bedrock_now_ns();
    if (sample > last)
        last = sample < now ? sample : now;
    return last;
}

static void record_take(const struct time_record* r) {
    if (r->reserved != 0 || r->zone[0] == 0 || r->zone[sizeof r->zone - 1] != 0
        || r->utc_offset_s < -TIME_OFFSET_MAX_S || r->utc_offset_s > TIME_OFFSET_MAX_S
        || r->wall_ns < TIME_WALL_MIN_NS || r->wall_ns > TIME_WALL_MAX_NS)
    {
        bedrock_die("time: a record from the host that is not one");
    }
    if (r->asked != 0 && r->asked != asked_ns) {
        return; /* to an ask that is not the one out: of Bedrock's life before a restart, or given
                   up */
    }
    zone_take(r);
    if (r->asked != 0) {
        answer_take(r);
    } else if (asked_ns != 0 && bedrock_now_ns() - asked_ns <= TIME_ANSWER_MAX_NS) {
        again = 1; /* the answer on its way may have been read before what the notice is about */
    } else {
        if (asked_ns != 0) {
            /* Lost, with the host's end closed in between perhaps: a new
             * ask replaces it, and its answer, should it come after all,
             * is dropped as any that is not to the ask that is out. */
            print_str(
                BEDROCK_STDERR,
                "bedrock: time: an ask got no answer in ten seconds: asking again\n");
            asked_ns = 0;
        }
        ask_again();
    }
}

/* The port's bytes, a record at a time as each is whole. */
static void records_read(void) {
    for (uint32_t i = 0; i < TIME_RECORDS_MAX; i++) { /* the rest at the next turn */
        int64_t n = linux_read(port_fd, in + in_len, sizeof in - in_len);
        if (n == -LINUX_EAGAIN) {
            return;
        }
        if (n == 0) {
            /* The console driver calls the port readable at every wait
             * until the host's end is connected again, so the main thread
             * turns here meanwhile, at its priority and through the lock,
             * as it does for a port of bedrock/port.c. A record read in part
             * stays: the stream is taken to go on where it stopped. */
            host_closed();
            return;
        }
        if (n < 0) {
            bedrock_die("time: the time port could not be read");
        }
        closed_said = 0;
        in_len += (uint64_t)n;
        if (in_len == sizeof in) {
            struct time_record r;
            memcpy(&r, in, sizeof r);
            in_len = 0;
            record_take(&r);
        }
    }
}

/* Sleeps a millisecond; 0 once deadline, on the monotonic clock, has passed. */
static int wait_until(uint64_t deadline_ns) {
    struct linux_timespec ms = { .sec = 0, .nsec = 1000000 };
    if (bedrock_host_ns() >= deadline_ns) {
        return 0;
    }
    int64_t r = linux_ppoll(NULL, 0, &ms);
    if (r < 0 && r != -LINUX_EINTR) {
        bedrock_die("time: ppoll failed");
    }
    return 1;
}

void time_open(void) {
    if (port_fd >= 0 || !bedrock_locked()) {
        bedrock_die("bug: the time port opened twice, or without the lock");
    }
    /* The port's node is made when the host announces the port, after the
     * console driver's probe, so possibly after init started. */
    char     path[PORT_NODE_SIZE];
    uint64_t deadline = bedrock_host_ns() + TIME_WAIT_NS;
    while (
        (port_fd = port_node_open(TIME_PORT, LINUX_O_RDWR, path)) < 0) { /* Bound: the deadline */
        if (!wait_until(deadline)) {
            bedrock_die("time=host: no time port: vzrun attaches it");
        }
    }
    while (!ask()) { /* Bound: the deadline */
        if (!wait_until(deadline)) {
            bedrock_die("time=host: the host has not connected the time port");
        }
    }
    if (bedrock_sim) {
        return; /* vzrun ends a VM that never asks. The answer is not read. */
    }
    while (!answered) { /* Bound: the deadline */
        struct linux_pollfd   p = { .fd = (int32_t)port_fd, .events = LINUX_POLLIN, .revents = 0 };
        struct linux_timespec ms = { .sec = 0, .nsec = 1000000 };
        int64_t               r = linux_ppoll(&p, 1, &ms);
        if (r < 0 && r != -LINUX_EINTR) {
            bedrock_die("time: ppoll failed");
        }
        records_read();
        if (!answered && bedrock_host_ns() >= deadline) {
            bedrock_die("time=host: no answer from the host within a second");
        }
    }
    bedrock_watch(port_fd);
}

int time_readable(int64_t fd) {
    if (port_fd < 0 || fd != port_fd) {
        return 0;
    }
    bedrock_lock();
    records_read();
    bedrock_unlock();
    return 1;
}

void time_zone(struct sys_zone* out) {
    if (!bedrock_locked()) {
        bedrock_die("bug: the zone read without the lock");
    }
    memcpy(out, &zone, sizeof zone);
}
