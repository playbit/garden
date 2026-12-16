/* tests/handoff: the hand-off (docs/m3.md 2; bedrock/cell.c, "The hand-off"):
 * a cell that sends and waits in one doorbell lends its thread to the
 * cell it woke. One binary, its cells spawned from it; what a cell cannot
 * see, which thread runs it, Bedrock's "hand-offs" line at the end says.
 *
 *   ./run.sh incognito=1 _build/tests/handoff.bin
 * The numbers first, PASSES times, against a cell that answers the way it
 * was asked: an exit, a round trip of a MSG_SEND and a WAIT in two
 * doorbells a side, and one with both in one doorbell a side, which is
 * handed off. Then a doorbell that sends to two cells and waits, which is
 * not. Then a lender and a cell it lends to, eight times, the borrowed cell
 * saying when it has the lender's message and so its thread:
 *   - it computes for 100 ms, and a third cell's message reaches the
 *     lender meanwhile, whose thread has to come out of it;
 *   - the same with an event from Bedrock's flush thread, the COMMITTED of a
 *     commit the lender made without SYNC;
 *   - the same with the deadline of the lender's WAIT, 10 ms on, at which
 *     its thread comes out by itself and the WAIT ends with 0;
 *   - it waits without answering, and answers when told to;
 *   - it faults; the lender runs on;
 *   - the lender is stopped; it runs on and finds the Channel closed;
 *   - it is stopped; the lender runs on;
 *   - it stops itself in the doorbell whose WAIT parks it, and is ended.
 * Bedrock's line: 3008 taken, 2 recalled for an event, 1 ended by the lender's
 * stop, 2 by the borrowed cell's, none for the holder, 1 at the deadline
 * of the lender's WAIT.
 *
 *   ./run.sh incognito=1 compositor=0 _build/tests/handoff.bin
 * As the Display's holder, whose thread is on SCHED_FIFO and is neither
 * lent nor lent to: 100 round trips with both in one doorbell a side, 200
 * hand-offs refused. The holder cannot transfer init's loan to a cell
 * running on a borrowed thread. The pair finishes on that thread.
 * Bedrock's line: 1 taken, 0 ended by the Display's holder, 200 refused. */
#include "cell/cell.h"

#define SAY(s)      cell_write(s, sizeof s - 1)
#define ROUND_TRIPS 1000
#define PASSES      3
#define SPIN_MS     100
#define DEADLINE_MS 10
#define BOTH        (SYS_RIGHT_SEND | SYS_RIGHT_RECV)

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void say(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

static void fail(const char* what) {
    SAY("handoff: FAILED: ");
    say(what);
    SAY("\n");
    cell_exit(1);
}

/* ticks * 1e9 / freq without overflowing 64 bits. */
static uint64_t since_ns(uint64_t t0) {
    uint64_t ticks = cell_ticks() - t0;
    uint64_t freq = cell_ticks_per_second();
    return (ticks / freq) * 1000000000u + ((ticks % freq) * 1000000000u) / freq;
}

static void spin_ms(uint64_t ms) {
    uint64_t t0 = cell_ticks();
    uint64_t ticks = cell_ticks_per_second() / 1000 * ms;
    while (cell_ticks() - t0 < ticks) { /* Bound: the counter runs */
    }
}

/* A MSG_SEND and a WAIT in one doorbell (docs/mailbox.md 3): what a
 * hand-off takes. */
static void send_wait(int64_t ep, const void* payload, uint64_t size) {
    if (cell_msg_send_wait(ep, payload, size, NULL, 0, 0) < 0) {
        fail("a send and its WAIT");
    }
}

/* What the cells of the scenarios say to each other: a letter and a number. */
struct note {
    uint64_t code;
    uint64_t value;
};

static void tell(int64_t ep, char code, uint64_t value) {
    struct note n = { .code = (uint8_t)code, .value = value };
    if (cell_msg_send(ep, &n, sizeof n, NULL, 0, 0) < 0) {
        fail("a note could not be sent");
    }
}

/* A note and a WAIT in one doorbell: Bedrock serves a doorbell in one hold of
 * its lock, so the next doorbell of whoever reads the note finds this
 * cell waiting. The parent reads such a note without waiting for it
 * (next), so that the doorbell wakes nobody and hands nothing off. */
static void tell_and_wait(int64_t ep, char code) {
    struct note n = { .code = (uint8_t)code, .value = 0 };
    send_wait(ep, &n, sizeof n);
}

/* A spawned cell's first message: its mode and the handles it came with. */
static char first_message(int64_t* caps, uint32_t ncaps) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != 0 || e->size != 1 || e->ncaps != ncaps) {
        fail("a spawned cell's first message");
    }
    for (uint32_t i = 0; i < ncaps; i++) {
        caps[i] = (int64_t)e->caps[i];
    }
    char mode = (char)e->payload[0];
    cell_event_done();
    return mode;
}

/* ---- Entry 1: answers each byte the way the byte says ------------------ */

static void echo(void) {
    int64_t ep;
    (void)first_message(&ep, 1);
    cell_msg_recv(ep, 1);
    tell_and_wait(ep, 'r');
    const struct sys_event* e = cell_event_next();
    for (;;) { /* Bound: the parent's rounds, then its empty message */
        if (e == NULL || e->kind != SYS_EVENT_MESSAGE) {
            fail("echo: an event that is not a message");
        }
        uint32_t size = e->size;
        uint8_t  how = size == 0 ? 0 : e->payload[0];
        cell_event_done();
        if (size == 0) {
            cell_exit(0);
        }
        cell_msg_recv(ep, 1);
        if (how == 'b') {
            send_wait(ep, "p", 1);
            e = cell_event_next();
            continue;
        }
        if (cell_msg_send(ep, "p", 1, NULL, 0, 0) != 0) {
            fail("echo: the reply");
        }
        e = cell_event_wait();
    }
}

/* ---- Entry 2: the lender ----------------------------------------------- */

/* A commit of the heap without SYNC: its COMMITTED comes with the flush,
 * which begins SYS_FLUSH_NS away, from Bedrock's flush thread. */
static void commit_later(int64_t heap) {
    volatile uint64_t* p = cell_root();
    if (p == NULL) {
        p = cell_set_root(cell_palloc(16));
    }
    *p = *p + 1;
    if (cell_commit(&heap, 1, 0) < 0) {
        fail("lender: the commit");
    }
}

/* Sends to the borrowed cell and waits in one doorbell, and from there
 * says what reaches it, and when: the borrowed cell's answer 'A', its own
 * COMMITTED 'C', an 'e' from the parent 'E'. 'q' ends it. In mode 'd' the
 * WAIT has a deadline DEADLINE_MS on, and the lender says 'T' when the
 * WAIT ends with 0 at it, which it may not before. */
static void lender(const struct sys_boot_info* boot) {
    int64_t caps[3];
    char    mode = first_message(caps, 3);
    int64_t out = caps[0];
    int64_t lk = caps[1];
    if (mode == 'c') {
        commit_later((int64_t)boot->heap);
    }
    uint64_t t0 = cell_ticks();
    cell_msg_recv(lk, 1);
    cell_msg_recv(caps[2], 1);
    if (mode == 'd') {
        uint64_t until = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0) + DEADLINE_MS * 1000000u;
        hcall_push(SYS_OP_MSG_SEND, (uint64_t)lk, (uint64_t)(uintptr_t)"x", 1, 0, 0, 0);
        if (hcall(SYS_OP_WAIT, until, 0, 0, 0, 0, 0) != 0
            || (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0) < until)
        {
            fail("lender: its WAIT did not end at its deadline");
        }
        tell(out, 'T', since_ns(t0));
    } else {
        send_wait(lk, "x", 1);
    }
    for (;;) { /* Bound: the parent's 'q' */
        const struct sys_event* e = cell_event_next();
        if (e == NULL) {
            e = cell_event_wait();
        }
        if (e->kind == SYS_EVENT_CLOSED && e->endpoint == (uint64_t)lk) {
            cell_event_done(); /* borrowed cell stopped or faulted before answering */
            continue;
        }
        if (e->kind == SYS_EVENT_COMMITTED) {
            cell_event_done();
            tell(out, 'C', since_ns(t0));
            continue;
        }
        if (e->kind != SYS_EVENT_MESSAGE || e->size == 0) {
            fail("lender: an event it does not know");
        }
        uint64_t from = e->endpoint;
        uint8_t  code = e->payload[0];
        cell_event_done();
        if (from == (uint64_t)lk) {
            tell(out, 'A', since_ns(t0));
        } else if (code == 'e') {
            cell_msg_recv(caps[2], 1);
            tell(out, 'E', 0);
        } else if (code == 'q') {
            cell_exit(0);
        } else {
            fail("lender: a note it does not know");
        }
    }
}

/* ---- Entry 3: the cell lent to ----------------------------------------- */

/* Says 'R' and waits for the lender's message, in one doorbell; with it,
 * on the lender's thread, says 'G' and does what its mode says: 's'
 * computes SPIN_MS between a slot's push and its doorbell, 'p' waits for the parent's 'a', in the
 * 'G''s doorbell, 'f' loads from address 0. Then the answer to the lender, and 'D' with whether the
 * Channel was closed. Then the parent's 'q' ends it. */
static void borrowed(void) {
    int64_t caps[3];
    char    mode = first_message(caps, 3);
    int64_t out = caps[0];
    int64_t lk = caps[1];
    cell_msg_recv(lk, 1);
    if (mode == 'x')
        cell_msg_recv(caps[2], 1);
    tell_and_wait(out, 'R');
    const struct sys_event* e = cell_event_next();
    int64_t                 self = 0;
    if (mode == 'x') { /* first its own Cell handle, from the parent */
        if (e == NULL || e->kind != SYS_EVENT_MESSAGE || e->ncaps != 1) {
            fail("borrowed: its own Cell handle");
        }
        self = (int64_t)e->caps[0];
        cell_event_done();
        tell_and_wait(out, 'R');
        e = cell_event_next();
    }
    if (e == NULL || e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)lk) {
        fail("borrowed: the lender's message");
    }
    cell_event_done();
    if (mode == 'x') {
        /* The drop of its own Cell handle stops this cell, and the WAIT of
         * the same doorbell parks it, on the lender's thread: no event
         * will come, and its own thread has to be woken to end it. */
        tell(out, 'G', 0);
        hcall_push(SYS_OP_CAP_DROP, (uint64_t)self, 0, 0, 0, 0, 0);
        (void)cell_wait();
        fail("borrowed: ran on after its own stop");
    }
    if (mode == 'p') {
        cell_msg_recv(caps[2], 1);
        tell_and_wait(out, 'G');
        e = cell_event_next();
        if (e == NULL || e->kind != SYS_EVENT_MESSAGE || e->size == 0 || e->payload[0] != 'a') {
            fail("borrowed: the word to answer");
        }
        cell_event_done();
    } else {
        tell(out, 'G', 0);
    }
    if (mode == 'f') {
        volatile uint64_t* p = (volatile uint64_t*)0;
        tell(out, 'F', *p);
    } else if (mode == 's') {
        /* What every hcall does, slowly: a slot and head, then, SPIN_MS
         * later, the doorbell, whatever became of the slot meanwhile. A
         * kick that takes this cell's vCPU from the lender's thread in
         * between must not have the slot served: the doorbell would find
         * nothing pending, and Bedrock would end the run. */
        hcall_push(SYS_OP_NOP, 0, 0, 0, 0, 0, 0);
        spin_ms(SPIN_MS);
        cell_ring_doorbell();
    }
    int64_t r = cell_msg_send(lk, "a", 1, NULL, 0, 0);
    if (r != 0 && r != SYS_E_CLOSED) {
        fail("borrowed: the answer");
    }
    cell_msg_recv(caps[2], 1);
    tell(out, 'D', r == SYS_E_CLOSED);
    e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->size == 0 || e->payload[0] != 'q') {
        fail("borrowed: expected the parent's quit");
    }
    cell_event_done();
    cell_exit(0);
}

/* ---- Entry 0: the parent ----------------------------------------------- */

static int64_t  in;       /* where every spawned cell's notes arrive */
static int64_t  out;      /* its SEND end, cloned for each */
static uint64_t got[128]; /* the value of the last note of each letter */

/* The next note on in: its letter. Waiting for it, or, polled, looking
 * until it is there: this cell stays runnable, so a cell that says its
 * note and waits in one doorbell wakes nobody (tell_and_wait). */
static char next(int polled) {
    cell_msg_recv(in, 1);
    if (polled)
        hcall_flush();
    for (;;) { /* Bound: a note comes, or Bedrock reports the deadlock */
        const struct sys_event* e = polled ? cell_event_next() : cell_event_wait();
        if (e == NULL) {
            continue;
        }
        if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)in) {
            cell_event_done(); /* init's word to the holder, or a spawned cell's READY or ENDED */
            continue;
        }
        struct note n;
        if (e->size != sizeof n) {
            fail("a note's size");
        }
        memcpy(&n, e->payload, sizeof n);
        cell_event_done();
        got[n.code & 127] = n.value;
        return (char)n.code;
    }
}

/* The notes named, each once, in any order. */
static void expect(const char* codes) {
    uint32_t seen = 0;
    uint32_t n = 0;
    while (codes[n] != 0) {
        n++;
    }
    for (uint32_t i = 0; i < n; i++) {
        char     c = next(0);
        uint32_t j = 0;
        while (j < n && (codes[j] != c || (seen & (1u << j)) != 0)) {
            j++;
        }
        if (j == n) {
            SAY("handoff: FAILED: got '");
            cell_write(&c, 1);
            SAY("' while waiting for ");
            say(codes);
            SAY("\n");
            cell_exit(1);
        }
        seen |= 1u << j;
    }
}

static int64_t out_clone(void) {
    int64_t c = cell_cap_clone(out, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    if (c <= 0) {
        fail("a clone of the notes' SEND end");
    }
    return c;
}

struct pair {
    int64_t lender; /* Cell handles */
    int64_t borrowed;
    int64_t to_lender; /* SEND ends */
    int64_t to_borrowed;
};

/* A lender and a cell for it to lend to, with a Channel between them and
 * one from the parent to each. The borrowed cell first, the lender when
 * it waits, since a cell that is not waiting is not handed to; back when
 * it has the lender's message, and in the lender's mode 'd' when the
 * lender's WAIT has ended too, in whichever order the two notes come. */
static struct pair start(char lender_mode, char borrowed_mode) {
    struct pair p;
    int64_t     lk1, cl_r, ck_r;
    int64_t     lk0 = cell_channel_create(
        SYS_CHANNEL_DEPTH, BOTH | SYS_RIGHT_DELEGATE, BOTH | SYS_RIGHT_DELEGATE, &lk1);
    p.to_lender = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        &cl_r);
    p.to_borrowed = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        &ck_r);
    if (lk0 <= 0 || p.to_lender <= 0 || p.to_borrowed <= 0) {
        fail("the Channels of a pair");
    }
    int64_t k_caps[3] = { out_clone(), lk1, ck_r };
    p.borrowed = cell_fork(3, &borrowed_mode, 1, k_caps, 3);
    if (p.borrowed <= 0) {
        fail("CELL_FORK of the borrowed cell");
    }
    if (next(1) != 'R') {
        fail("the borrowed cell's first note");
    }
    if (borrowed_mode == 'x') { /* its own Cell handle, and its word that it waits again */
        struct note n = { .code = 'c', .value = 0 };
        if (cell_msg_send(p.to_borrowed, &n, sizeof n, &p.borrowed, 1, 0) < 0 || next(1) != 'R') {
            fail("giving the borrowed cell its own Cell handle");
        }
    }
    int64_t l_caps[3] = { out_clone(), lk0, cl_r };
    p.lender = cell_fork(2, &lender_mode, 1, l_caps, 3);
    if (p.lender <= 0) {
        fail("CELL_FORK of the lender");
    }
    expect(lender_mode == 'd' ? "GT" : "G");
    return p;
}

/* An 'e' to the lender and its 'E' back: the microseconds it took. */
static uint64_t lender_hears(const struct pair* p) {
    uint64_t t0 = cell_ticks();
    tell(p->to_lender, 'e', 0);
    expect("E");
    return since_ns(t0) / 1000;
}

static void quit(int64_t to) {
    tell(to, 'q', 0);
    if (cell_cap_drop(to) != 0) {
        fail("dropping a SEND end");
    }
}

static void by_third_cell(void) {
    struct pair p = start('-', 's');
    uint64_t    us = lender_hears(&p);
    if (us >= SPIN_MS * 1000 / 2) {
        fail("the lender heard a third cell only after the borrowed cell's work");
    }
    expect("AD");
    quit(p.to_lender);
    quit(p.to_borrowed);
    SAY("handoff: a third cell's message reached the lender in ");
    put_u64(us);
    SAY(" us of the borrowed cell's 100 ms\n");
}

static void by_main_thread(void) {
    struct pair p = start('c', 's');
    expect("C");
    uint64_t ms = got['C'] / 1000000u;
    if (ms >= SPIN_MS / 2) {
        fail("the lender's COMMITTED came only after the borrowed cell's work");
    }
    expect("AD");
    quit(p.to_lender);
    quit(p.to_borrowed);
    SAY("handoff: the lender's COMMITTED came ");
    put_u64(ms);
    SAY(" ms into the borrowed cell's 100 ms\n");
}

static void by_deadline(void) {
    struct pair p = start('d', 's');
    uint64_t    ms = got['T'] / 1000000u;
    if (ms >= SPIN_MS / 2) {
        fail("the lender's deadline came only after the borrowed cell's work");
    }
    expect("AD");
    quit(p.to_lender);
    quit(p.to_borrowed);
    SAY("handoff: the lender's WAIT ended at its deadline, ");
    put_u64(ms);
    SAY(" ms into the borrowed cell's 100 ms\n");
}

static void parked(void) {
    struct pair p = start('-', 'p'); /* the borrowed cell is in WAIT, the lender asleep */
    (void)lender_hears(&p);
    tell(p.to_borrowed, 'a', 0);
    expect("AD");
    quit(p.to_lender);
    quit(p.to_borrowed);
    SAY("handoff: the borrowed cell waited without answering, and answered when told to\n");
}

/* The borrowed cell has ended, by its fault or its stop: its end closes
 * the Channel to it, and until then a note to it is taken. The lend ended
 * before it, with the fault or when the lender's thread gave a stopped
 * cell back to its own to be ended, so the lender lends no more. Bound: a
 * second. */
static void gone(const struct pair* p) {
    struct note n = { .code = 'q', .value = 0 };
    uint32_t    tries = 0;
    while (cell_msg_send(p->to_borrowed, &n, sizeof n, NULL, 0, 0) != SYS_E_CLOSED) {
        if (++tries == 1000) {
            fail("the borrowed cell did not end");
        }
        spin_ms(1);
    }
}

static void faulted(void) {
    struct pair p = start('-', 'f');
    gone(&p);
    (void)lender_hears(&p);
    quit(p.to_lender);
    SAY("handoff: the borrowed cell faulted; the lender runs on\n");
}

static void lender_stopped(void) {
    struct pair p = start('-', 's');
    if (cell_cap_drop(p.lender) != 0) {
        fail("dropping the lender's Cell handle");
    }
    expect("D");
    if (got['D'] != 1) {
        fail("the borrowed cell's answer to a stopped lender was not refused closed");
    }
    quit(p.to_borrowed);
    SAY("handoff: the lender was stopped; the borrowed cell ran on and found the Channel closed\n");
}

static void borrowed_stopped(void) {
    struct pair p = start('-', 's');
    if (cell_cap_drop(p.borrowed) != 0) {
        fail("dropping the borrowed cell's Cell handle");
    }
    gone(&p);
    (void)lender_hears(&p);
    quit(p.to_lender);
    SAY("handoff: the borrowed cell was stopped; the lender runs on\n");
}

/* The borrowed cell stops itself, by the drop of its own Cell handle, in
 * the doorbell whose WAIT parks it. */
static void stopped_and_parked(void) {
    struct pair p = start('-', 'x');
    gone(&p);
    (void)lender_hears(&p);
    quit(p.to_lender);
    SAY("handoff: the borrowed cell stopped itself in the doorbell of its WAIT, and ended\n");
}

static void report(const char* how, uint64_t ns) {
    SAY("handoff: ");
    put_u64(ROUND_TRIPS);
    SAY(" ");
    say(how);
    SAY(": ");
    put_u64(ns / ROUND_TRIPS);
    SAY(" ns each\n");
}

static void reply_done(void) {
    const struct sys_event* e = cell_event_next();
    while (e != NULL && (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED)) {
        cell_event_done(); /* an echo's, on its Cell handle */
        e = cell_event_wait();
    }
    if (e == NULL || e->kind != SYS_EVENT_MESSAGE || e->size != 1) {
        fail("the echo's reply");
    }
    cell_event_done();
}

/* rounds round trips with the echo cell, the send and the WAIT in one
 * doorbell on both sides when batched: the ns they took. */
static uint64_t round_trips(int64_t ep, int batched, uint64_t rounds) {
    char     b = batched ? 'b' : 's';
    uint64_t t0 = cell_ticks();
    for (uint64_t i = 0; i < rounds; i++) {
        cell_msg_recv(ep, 1);
        if (batched) {
            send_wait(ep, &b, 1);
        } else {
            if (cell_msg_send(ep, &b, 1, NULL, 0, 0) != 0) {
                fail("a send to the echo");
            }
            (void)cell_event_wait();
        }
        reply_done();
    }
    return since_ns(t0);
}

static int64_t echo_start(void) {
    int64_t far;
    int64_t ep = cell_channel_create(
        SYS_CHANNEL_DEPTH, BOTH | SYS_RIGHT_DELEGATE, BOTH | SYS_RIGHT_DELEGATE, &far);
    if (ep <= 0)
        fail("creating the reply Channel");
    cell_msg_recv(ep, 1);
    if (cell_fork(1, "-", 1, &far, 1) <= 0) {
        fail("CELL_FORK of the echo");
    }
    /* Bound: the echo's 'r', said in the doorbell of its WAIT, after its
     * READY and an earlier echo's ENDED, which are let go. */
    const struct sys_event* e = cell_event_next();
    while (e == NULL || e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
        if (e != NULL) {
            cell_event_done();
        }
        e = cell_event_next();
    }
    if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)ep
        || e->size != sizeof(struct note))
    {
        fail("the echo's first note");
    }
    cell_event_done();
    return ep;
}

static void numbers(void) {
    int64_t ep = echo_start();
    for (uint32_t pass = 0; pass < PASSES; pass++) {
        uint64_t t0 = cell_ticks();
        for (uint64_t i = 0; i < ROUND_TRIPS; i++) {
            if (hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0) != 0) {
                fail("NOP");
            }
        }
        report("exits", since_ns(t0));
        report("round trips, two doorbells a side", round_trips(ep, 0, ROUND_TRIPS));
        report("round trips, one doorbell a side", round_trips(ep, 1, ROUND_TRIPS));
    }
    if (cell_msg_send(ep, NULL, 0, NULL, 0, 0) != 0) {
        fail("telling the echo to exit");
    }
}

/* One of init's words to the compositor: its kind, its capability at *cap. */
static uint32_t boot_word(int64_t boot_ep, int64_t* cap) {
    const struct sys_event* e = cell_event_wait();
    struct sys_boot_message m;
    if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)boot_ep || e->size != sizeof m
        || e->ncaps != 1)
    {
        fail("a word of init's");
    }
    memcpy(&m, e->payload, sizeof m);
    *cap = (int64_t)e->caps[0];
    cell_event_done();
    return m.kind;
}

/* A doorbell that wakes two cells and waits is a fan-out: nothing is
 * handed off, which Bedrock's count shows by not moving. */
static void fan_out(void) {
    int64_t a = echo_start();
    int64_t b = echo_start();
    cell_msg_recv(a, 1);
    cell_msg_recv(b, 1);
    hcall_push(SYS_OP_MSG_SEND, (uint64_t)a, (uint64_t)(uintptr_t)"s", 1, 0, 0, 0);
    hcall_push(SYS_OP_MSG_SEND, (uint64_t)b, (uint64_t)(uintptr_t)"s", 1, 0, 0, 0);
    (void)cell_wait();
    reply_done();
    (void)cell_event_wait();
    reply_done();
    if (cell_msg_send(a, NULL, 0, NULL, 0, 0) != 0 || cell_msg_send(b, NULL, 0, NULL, 0, 0) != 0) {
        fail("telling the two echoes to exit");
    }
    SAY("handoff: two cells woken by one doorbell answered\n");
}

/* With compositor=0: this cell holds the Display, the capability of
 * init's first word; the Input, its second, is taken and not used. */
static void as_holder(int64_t boot_ep) {
    int64_t display;
    int64_t input;
    cell_msg_recv(boot_ep, 2);
    if (boot_word(boot_ep, &display) != SYS_BOOT_DISPLAY
        || boot_word(boot_ep, &input) != SYS_BOOT_INPUT)
    {
        fail("init's words are not the Display and the Input");
    }
    int64_t ep = echo_start();
    (void)round_trips(ep, 1, 100);
    if (cell_msg_send(ep, NULL, 0, NULL, 0, 0) != 0) {
        fail("telling the echo to exit");
    }
    SAY("handoff: 100 round trips, one doorbell a side, as the Display's holder\n");
    struct pair p = start('-', 's');
    struct note n = { .code = 'd', .value = 0 };
    if (cell_msg_send(p.to_borrowed, &n, sizeof n, &display, 1, 0) != SYS_E_RIGHTS) {
        fail("expected refusal to transfer init's Display loan");
    }
    expect("AD");
    struct sys_display_info info;
    if (cell_display_info(display, &info) != 0) {
        fail("lost the Display after the refused transfer");
    }
    quit(p.to_lender);
    quit(p.to_borrowed);
    SAY("handoff: the holder kept the Display after the refused transfer\n");
}

static void parent(const struct sys_boot_info* boot) {
    in = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &out);
    if (in <= 0) {
        fail("the Channel for notes");
    }
    if (boot->boot_cap != 0) {
        as_holder((int64_t)boot->boot_cap);
    } else {
        numbers();
        fan_out();
        by_third_cell();
        by_main_thread();
        by_deadline();
        parked();
        faulted();
        lender_stopped();
        borrowed_stopped();
        stopped_and_parked();
    }
    SAY("handoff: ok\n");
    cell_exit(0);
}

void cell_main(const struct sys_boot_info* boot) {
    switch (boot->entry) {
        case 0:  parent(boot); break;
        case 1:  echo(); break;
        case 2:  lender(boot); break;
        case 3:  borrowed(); break;
        default: fail("an entry the binary does not have");
    }
}
