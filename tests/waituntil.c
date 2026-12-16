/* tests/waituntil: a WAIT with a deadline (cell/sys.h, SYS_OP_WAIT;
 * docs/m3.md 2), the one timer a cell has. Entry 0, the parent, spawns its
 * children from its own binary and shows each case a line:
 *   - a deadline already reached is 0 at once;
 *   - alone in the run it sleeps 20 ms, which is no deadlock, and wakes
 *     with 0 no earlier than the deadline; how late it woke is printed;
 *   - 100 sleeps of 1 ms, the worst and the mean of how late;
 *   - an event that comes before the deadline completes the WAIT with the
 *     count of events, as it does a WAIT with none: a child sleeps 5 ms
 *     and sends, while the parent waits a second at most;
 *   - a cell paused in a WAIT with a deadline does not reach it: resumed
 *     after the deadline, it wakes at the resume;
 *   - a send and a WAIT with a deadline in one doorbell, 100 round trips
 *     with a child that answers: the answer ends the WAIT. Such a doorbell
 *     hands the thread off as one whose WAIT has no deadline (docs/m3.md
 *     2), which a cell cannot see and the run's end here does not report:
 *     bedrock/test/ring_test.c and tests/handoff check it.
 * Then "waituntil: ok", and the last case, which ends the run: the parent
 * pauses a child that sleeps and waits for its report, which cannot come,
 * and Bedrock reports the deadlock with that cell "paused": a paused cell does
 * not reach its deadline, so its WAIT is nothing the run can wait for.
 * How late a sleep ends is the host's to say: in a VM on a Mac, waking an
 * idle vCPU takes a millisecond on average (docs/measurements).
 *   ./run.sh incognito=1 _build/tests/waituntil.bin */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

#define MS           UINT64_C(1000000)
#define ROUND_TRIPS  100
#define SHORT_SLEEPS 100
/* How late a sleep may end before the test says so: a bound a loaded host
 * meets, far above what is printed on an idle one. */
#define LATE_MAX (500 * MS)

static void fail(const char* what) {
    SAY("waituntil: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static uint64_t now(void) {
    return (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
}

/* Sleeps until deadline with no event expected: how late it woke, in ns. */
static uint64_t sleep_until(uint64_t deadline) {
    EXPECT(cell_wait_until(deadline) == 0, "a WAIT's deadline with no event is 0");
    uint64_t woke = now();
    EXPECT(woke >= deadline, "a WAIT woke before its deadline");
    EXPECT(woke - deadline < LATE_MAX, "a WAIT woke far past its deadline");
    return woke - deadline;
}

/* The first message, event 0, with n capabilities into caps: its payload,
 * a number, or 0 with none. */
static uint64_t first_message(int64_t* caps, uint32_t n) {
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == 0 && e->ncaps == n, "the first message");
    for (uint32_t i = 0; i < n; i++) {
        caps[i] = (int64_t)e->caps[i];
    }
    uint64_t v = 0;
    EXPECT(e->size == 0 || e->size == sizeof v, "the first message's payload");
    memcpy(&v, e->payload, e->size);
    cell_event_done();
    return v;
}

/* Entry 1, the sleeper: sleeps the ms its first message says, then
 * reports the clock it woke at on the Channel it was given, and ends. */
static void sleeper(void) {
    int64_t  out;
    uint64_t ms = first_message(&out, 1);
    uint64_t deadline = now() + ms * MS;
    (void)sleep_until(deadline);
    uint64_t woke = now();
    EXPECT(cell_msg_send(out, &woke, sizeof woke, NULL, 0, 0) == 0, "the sleeper's report");
    cell_exit(0);
}

/* Entry 2, the echo: every message on its endpoint sent back. */
static void echo(void) {
    int64_t caps[2]; /* its endpoint, the way back */
    (void)first_message(caps, 2);
    cell_msg_recv(caps[0], 1);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind != SYS_EVENT_MESSAGE) {
            cell_event_done();
            continue;
        }
        uint64_t tag;
        cell_msg_recv(caps[0], 1);
        EXPECT(e->endpoint == (uint64_t)caps[0] && e->size == sizeof tag, "a message to echo");
        memcpy(&tag, e->payload, sizeof tag);
        cell_event_done();
        EXPECT(cell_msg_send(caps[1], &tag, sizeof tag, NULL, 0, 0) == 0, "the echo");
    }
}

/* The next event that is not a READY or an ENDED of a child, waited
 * for until deadline at most: NULL at the deadline. */
static const struct sys_event* event_until(uint64_t deadline) {
    for (;;) { /* Bound: the events of the children, then the deadline */
        const struct sys_event* e = cell_event_next();
        if (e == NULL) {
            if (cell_wait_until(deadline) == 0) {
                return NULL;
            }
            continue;
        }
        if (e->kind != SYS_EVENT_READY && e->kind != SYS_EVENT_ENDED) {
            return e;
        }
        cell_event_done();
    }
}

/* Sleeps until deadline with children about: their READY and ENDED are
 * taken, and no other event may come. */
static void quiet_until(uint64_t deadline, const char* what) {
    EXPECT(event_until(deadline) == NULL, what);
    EXPECT(now() >= deadline, "a WAIT woke before its deadline");
}

static int64_t channel(uint64_t depth, int64_t* send) {
    int64_t recv = cell_channel_create(
        depth, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, send);
    EXPECT(recv > 0, "a Channel");
    return recv;
}

static void say_late(const char* what, uint64_t ns) {
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    put_u64(ns / 1000);
    SAY(" us late\n");
}

/* A sleeper of ms, and the Channel its report comes on. */
static int64_t sleeper_start(uint64_t ms, int64_t* report) {
    int64_t send;
    *report = channel(1, &send);
    cell_msg_recv(*report, 1);
    int64_t cell = cell_fork(1, &ms, sizeof ms, &send, 1);
    EXPECT(cell > 0, "CELL_FORK of a sleeper");
    return cell;
}

static void timed_round_trips(void) {
    int64_t to_s, back_s;
    int64_t to_r = channel(1, &to_s);
    int64_t back_r = channel(1, &back_s);
    int64_t caps[2] = { to_r, back_s };
    int64_t e = cell_fork(2, NULL, 0, caps, 2);
    EXPECT(e > 0, "CELL_FORK of the echo");
    for (uint64_t i = 1; i <= ROUND_TRIPS; i++) {
        /* The send and the WAIT in one doorbell, as cell_msg_send_wait
         * pushes them, the WAIT with a deadline it does not reach. */
        uint64_t deadline = now() + 1000 * MS;
        cell_msg_recv(back_r, 1);
        hcall_push(SYS_OP_MSG_SEND, (uint64_t)to_s, (uint64_t)(uintptr_t)&i, sizeof i, 0, 0, 0);
        int64_t n = hcall(SYS_OP_WAIT, deadline, 0, 0, 0, 0, 0);
        EXPECT(n > 0, "a timed WAIT behind a send, with the answer to come");
        const struct sys_event* ev = event_until(now() + 1000 * MS);
        while (ev != NULL && ev->kind != SYS_EVENT_MESSAGE) { /* the send's TAKEN */
            cell_event_done();
            ev = event_until(now() + 1000 * MS);
        }
        uint64_t tag = 0;
        EXPECT(
            ev != NULL && ev->endpoint == (uint64_t)back_r && ev->size == sizeof tag, "the echo");
        memcpy(&tag, ev->payload, sizeof tag);
        cell_event_done();
        EXPECT(tag == i, "the echo's tag");
    }
    EXPECT(cell_cap_drop(e) == 0, "the echo's handle dropped");
    SAY("waituntil: 100 round trips of a send and a timed WAIT in one doorbell\n");
}

static void parent(void) {
    /* Already reached. */
    EXPECT(cell_wait_until(1) == 0, "a deadline long past");
    EXPECT(cell_wait_until(now()) == 0, "a deadline of now");
    EXPECT(
        hcall(SYS_OP_WAIT, now() + MS, UINT64_C(0x100000001), 0, 0, 0, 0) == SYS_E_INVALID,
        "a CQ head argument out of range");
    SAY("waituntil: a deadline already reached is 0 at once\n");

    /* Alone, asleep: no deadlock. */
    say_late("waituntil: slept 20 ms alone, ", sleep_until(now() + 20 * MS));

    uint64_t worst = 0, sum = 0;
    for (uint32_t i = 0; i < SHORT_SLEEPS; i++) {
        uint64_t late = sleep_until(now() + MS);
        worst = late > worst ? late : worst;
        sum += late;
    }
    SAY("waituntil: 100 sleeps of 1 ms: mean ");
    put_u64(sum / SHORT_SLEEPS / 1000);
    SAY(" us late, worst ");
    put_u64(worst / 1000);
    SAY(" us\n");

    /* An event before the deadline. */
    int64_t                 report;
    uint64_t                t0 = now();
    int64_t                 s = sleeper_start(5, &report);
    const struct sys_event* e = event_until(t0 + 1000 * MS);
    EXPECT(e != NULL, "the sleeper's report did not end the WAIT");
    uint64_t woke = 0;
    EXPECT(e->endpoint == (uint64_t)report && e->size == sizeof woke, "the sleeper's report");
    memcpy(&woke, e->payload, sizeof woke);
    cell_event_done();
    uint64_t t1 = now();
    EXPECT(woke >= t0 + 5 * MS && t1 >= woke, "the sleeper slept its 5 ms");
    EXPECT(t1 - t0 < LATE_MAX, "the event waited for the deadline");
    EXPECT(cell_cap_drop(s) == 0 && cell_cap_drop(report) == 0, "the sleeper's handles dropped");
    SAY("waituntil: an event ended a WAIT of 1 s after ");
    put_u64((t1 - t0) / 1000);
    SAY(" us\n");

    /* Paused over its deadline. */
    s = sleeper_start(50, &report);
    quiet_until(now() + 10 * MS, "a sleeper of 50 ms reported within 10"); /* it is in its WAIT */
    EXPECT(cell_pause(s, 0, SYS_PAUSE) == 0, "the sleeper paused");
    quiet_until(now() + 150 * MS, "a paused sleeper reached its deadline");
    uint64_t resumed = now();
    EXPECT(cell_pause(s, 0, SYS_RESUME) == 0, "the sleeper resumed");
    e = event_until(resumed + 1000 * MS);
    EXPECT(e != NULL && e->endpoint == (uint64_t)report && e->size == sizeof woke, "its report");
    memcpy(&woke, e->payload, sizeof woke);
    cell_event_done();
    EXPECT(woke >= resumed, "the sleeper woke while paused");
    EXPECT(cell_cap_drop(s) == 0 && cell_cap_drop(report) == 0, "the sleeper's handles dropped");
    say_late("waituntil: a sleeper paused over its deadline woke at its resume, ", woke - resumed);

    timed_round_trips();

    SAY("waituntil: ok; now a deadlock: a paused sleeper's report, waited for\n");
    s = sleeper_start(20, &report);
    quiet_until(now() + 5 * MS, "a sleeper of 20 ms reported within 5");
    EXPECT(cell_pause(s, 0, SYS_PAUSE) == 0, "the last sleeper paused");
    for (;;) { /* Bound: the sleeper's READY, then the deadlock */
        const struct sys_event* e = cell_event_wait();
        EXPECT(
            e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED,
            "the paused sleeper reported");
        cell_event_done();
    }
}

void cell_main(const struct sys_boot_info* boot) {
    switch (boot->entry) {
        case 0:  parent(); break;
        case 1:  sleeper(); break;
        case 2:  echo(); break;
        default: fail("an entry the binary does not have");
    }
}
