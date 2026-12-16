/* tests/pause: CELL_PAUSE (cell/sys.h, "Pausing a cell"). Entry 0, the
 * parent, spawns its children from its own binary and holds their Cell
 * handles, and shows each case a line: a cell that counts in a loop with
 * no exit makes no progress while paused and counts on once resumed, and
 * a second pause or resume is 1; the cell that a cell paused in WAIT
 * spawned counts on (a pause is of one cell; the same of a cell paused
 * while it runs is not shown here); the refusals a Cell handle's holder
 * meets, the cell itself among them and an ended cell (the Instance's
 * holder's, by index and incarnation, are tests/incarnation's); three
 * messages sent to a cell paused in WAIT wait and come in order once it is
 * resumed; a cell paused while it runs on a borrowed thread (the hand-off,
 * docs/m3.md 2), which Bedrock's line says, "paused while running on cell
 * <the lender>'s thread", answers once resumed; a paused cell that lent
 * its thread, "paused in WAIT, lent to cell <the worker>", lends on, and
 * the answer it gets meanwhile waits for its resume;
 * a paused cell, running or in WAIT, is ended by the drop of its handle.
 * Then "pause: ok", and the last case, which ends the run: the parent
 * pauses a cell and waits for its answer, which cannot come, and Bedrock
 * reports the deadlock with that cell "paused".
 *   ./run.sh incognito=1 _build/tests/pause.bin */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

/* What a child tells the parent on the report Channel. */
struct report {
    uint64_t who; /* 'B', 'L' or 'S' */
    int64_t  value;
};

/* A request to the worker: spin that long, then send the tag back on the
 * message's one capability. */
struct request {
    uint64_t spin_ms;
    uint64_t tag;
};

static void fail(const char* what) {
    SAY("pause: FAILED: ");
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

/* ms of the counter, with no exit. */
static void spin(uint64_t ms) {
    uint64_t t0 = cell_ticks();
    uint64_t ticks = cell_ticks_per_second() * ms / 1000;
    while (cell_ticks() - t0 < ticks) {}
}

static void report(int64_t out, uint64_t who, int64_t value) {
    struct report r = { who, value };
    EXPECT(cell_msg_send(out, &r, sizeof r, NULL, 0, 0) == 0, "a report");
}

/* The first message, event 0, with n capabilities into caps. */
static void first_message(int64_t* caps, uint32_t n) {
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == 0 && e->ncaps == n, "the first message");
    for (uint32_t i = 0; i < n; i++) {
        caps[i] = (int64_t)e->caps[i];
    }
    cell_event_done();
}

/* Entry 1, the middle: spawns the counter with the SEND end it was given,
 * sends the counter's Cell handle to the parent, and waits for ever. */
static void middle(void) {
    int64_t caps[2]; /* the counter's Channel, the report Channel */
    first_message(caps, 2);
    int64_t counter = cell_fork(2, NULL, 0, &caps[0], 1);
    EXPECT(counter > 0, "CELL_FORK of the counter");
    EXPECT(cell_msg_send(caps[1], NULL, 0, &counter, 1, 0) == 0, "the counter's handle sent");
    for (;;) {
        (void)cell_event_wait();
        cell_event_done();
    }
}

/* Entry 2, the counter: a page of its own, a READ clone of it to the
 * parent, then a word in it counted up for ever, never an exit. */
static void counter(void) {
    int64_t out;
    first_message(&out, 1);
    int64_t mem = cell_mem_create(SYS_PAGE_SIZE);
    EXPECT(mem > 0, "the counter's page");
    struct sys_mem_info info;
    volatile uint64_t*  count = cell_mem_map(mem, &info);
    EXPECT(count != NULL, "its map");
    int64_t clone = cell_cap_clone(mem, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    EXPECT(clone > 0, "a READ clone of it");
    EXPECT(cell_msg_send(out, NULL, 0, &clone, 1, 0) == 0, "the clone sent");
    for (;;) {
        *count = *count + 1;
    }
}

/* Entry 3, the worker: each request on its endpoint spun, its tag sent
 * back, and a report to the parent. */
static void worker(void) {
    int64_t caps[2]; /* its endpoint, the report Channel */
    first_message(caps, 2);
    cell_msg_recv(caps[0], 1);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind != SYS_EVENT_MESSAGE) {
            cell_event_done();
            continue;
        }
        struct request q;
        EXPECT(
            e->endpoint == (uint64_t)caps[0] && e->size == sizeof q && e->ncaps == 1, "a request");
        memcpy(&q, e->payload, sizeof q);
        int64_t back = (int64_t)e->caps[0];
        cell_event_done();
        spin(q.spin_ms);
        EXPECT(cell_msg_send(back, &q.tag, sizeof q.tag, NULL, 0, 0) == 0, "the tag back");
        EXPECT(cell_cap_drop(back) == 0, "the reply's end dropped");
        cell_msg_recv(caps[0], 1);
        report(caps[1], 'B', (int64_t)q.tag);
    }
}

/* Entry 4, the lender: each request on its endpoint passed to the worker
 * with a send and a WAIT in one doorbell, which lends the worker its
 * thread, then the answer reported. */
static void lender(void) {
    int64_t caps[3]; /* its endpoint, the worker's, the report Channel */
    first_message(caps, 3);
    cell_msg_recv(caps[0], 1);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind != SYS_EVENT_MESSAGE) {
            cell_event_done();
            continue;
        }
        struct request q;
        EXPECT(e->endpoint == (uint64_t)caps[0] && e->size == sizeof q, "a request to pass on");
        memcpy(&q, e->payload, sizeof q);
        cell_event_done();
        int64_t rs;
        int64_t rr = cell_channel_create(
            1, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &rs);
        EXPECT(rr > 0, "a Channel for the answer");
        cell_msg_recv(rr, 1);
        EXPECT(cell_msg_send_wait(caps[1], &q, sizeof q, &rs, 1, 0) == 0, "the request passed on");
        e = cell_event_wait();
        EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)rr, "the answer");
        uint64_t tag;
        memcpy(&tag, e->payload, sizeof tag);
        cell_event_done();
        EXPECT(tag == q.tag && cell_cap_drop(rr) == 0, "the answer's tag");
        cell_msg_recv(caps[0], 1);
        report(caps[2], 'L', (int64_t)tag);
    }
}

/* Entry 5: its own Cell handle comes in a message; its pause of itself is
 * reported, and it exits. */
static void self(void) {
    int64_t caps[2]; /* the report Channel, its endpoint */
    first_message(caps, 2);
    cell_msg_recv(caps[1], 1);
    const struct sys_event* e = cell_event_wait();
    while (e->kind != SYS_EVENT_MESSAGE) { /* its own READY may come with its handle */
        cell_event_done();
        e = cell_event_wait();
    }
    EXPECT(e->endpoint == (uint64_t)caps[1] && e->ncaps == 1, "its own handle");
    int64_t me = (int64_t)e->caps[0];
    cell_event_done();
    report(caps[0], 'S', cell_pause(me, 0, SYS_PAUSE));
    cell_exit(0);
}

/* The next event that is not a READY or an ENDED of a cell whose
 * handle the parent holds. */
static const struct sys_event* event_wait(void) {
    const struct sys_event* e = cell_event_wait();
    while (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
        cell_event_done();
        e = cell_event_wait();
    }
    return e;
}

/* The next report, which must be who's with value. */
static void expect_report(int64_t from, uint64_t who, int64_t value) {
    const struct sys_event* e = event_wait();
    struct report           r;
    EXPECT(
        e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)from && e->size == sizeof r,
        "a report");
    memcpy(&r, e->payload, sizeof r);
    cell_event_done();
    EXPECT(r.who == who && r.value == value, "the report expected");
}

/* The next two reports, the worker's and the lender's of tag, in either
 * order. */
static void expect_reports(int64_t from, int64_t tag) {
    uint64_t seen = 0;
    for (uint32_t i = 0; i < 2; i++) {
        const struct sys_event* e = event_wait();
        struct report           r;
        EXPECT(
            e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)from && e->size == sizeof r,
            "a report");
        memcpy(&r, e->payload, sizeof r);
        cell_event_done();
        EXPECT((r.who == 'B' || r.who == 'L') && r.value == tag, "a report of the tag");
        seen |= r.who == 'B' ? 1u : 2u;
    }
    EXPECT(seen == 3, "the worker's report and the lender's");
}

/* No message among the unread events. */
static int no_message(void) {
    for (uint32_t k = 0;; k++) {
        const struct sys_event* e = cell_event_peek(k);
        if (e == NULL) {
            return 1;
        }
        if (e->kind == SYS_EVENT_MESSAGE) {
            return 0;
        }
    }
}

static int64_t send_clone(int64_t end) {
    int64_t clone = cell_cap_clone(end, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    EXPECT(clone > 0, "a SEND clone");
    return clone;
}

static void refusals(int64_t cell, int64_t rep_r, int64_t rep_s) {
    EXPECT(cell_pause(cell, 0, 0) == SYS_E_INVALID, "no how");
    EXPECT(cell_pause(cell, 0, 3) == SYS_E_INVALID, "a how that is none");
    EXPECT(cell_pause(cell, 1, SYS_PAUSE) == SYS_E_INVALID, "an index with a Cell handle");
    EXPECT(cell_pause(rep_r, 0, SYS_PAUSE) == SYS_E_INVALID, "a Channel");
    EXPECT(cell_pause(0, 0, SYS_PAUSE) == SYS_E_INVALID, "no handle");
    EXPECT(hcall(SYS_OP_CELL_PAUSE, (uint64_t)cell, 0, SYS_PAUSE, 1, 0, 0) == SYS_E_INVALID, "d");
    /* The cell itself, through its own Cell handle. */
    int64_t ss;
    int64_t sr = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &ss);
    EXPECT(sr > 0, "a Channel to the cell that pauses itself");
    int64_t caps[2] = { send_clone(rep_s), ss };
    int64_t s = cell_fork(5, NULL, 0, caps, 2);
    EXPECT(s > 0, "CELL_FORK of entry 5");
    cell_msg_recv(rep_r, 1);
    EXPECT(cell_msg_send(sr, NULL, 0, &s, 1, 0) == 0, "its own handle sent to it");
    expect_report(rep_r, 'S', SYS_E_INVALID);
    EXPECT(cell_cap_drop(sr) == 0, "its Channel dropped");
    /* An ended cell, whose handle is inert. */
    int64_t ended = cell_fork(6, NULL, 0, NULL, 0);
    EXPECT(ended > 0, "CELL_FORK of entry 6");
    const struct sys_event* e = cell_event_wait();
    while (!(e->kind == SYS_EVENT_ENDED && e->endpoint == (uint64_t)ended)) {
        EXPECT(e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED, "its ENDED");
        cell_event_done();
        e = cell_event_wait();
    }
    cell_event_done();
    EXPECT(cell_pause(ended, 0, SYS_PAUSE) == SYS_E_INVALID, "an ended cell");
    EXPECT(cell_pause(ended, 0, SYS_RESUME) == SYS_E_INVALID, "an ended cell resumed");
    EXPECT(cell_cap_drop(ended) == 0, "its handle dropped");
    SAY("pause: refused: no how, an index with a Cell handle, a Channel, no handle, a nonzero d, "
        "the cell itself, an ended cell\n");
}

static void parent(void) {
    int64_t rep_s;
    int64_t rep_r = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &rep_s);
    EXPECT(rep_r > 0, "the report Channel");

    /* The middle and its counter. */
    int64_t kc_s;
    int64_t kc_r = cell_channel_create(
        1, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &kc_s);
    EXPECT(kc_r > 0, "the counter's Channel");
    int64_t mcaps[2] = { kc_s, send_clone(rep_s) };
    cell_msg_recv(rep_r, 1);
    cell_msg_recv(kc_r, 1);
    int64_t mid = cell_fork(1, NULL, 0, mcaps, 2);
    EXPECT(mid > 0, "CELL_FORK of the middle");
    int64_t k = 0;
    int64_t mem = 0;
    while (k == 0 || mem == 0) {
        const struct sys_event* e = event_wait();
        EXPECT(e->kind == SYS_EVENT_MESSAGE && e->ncaps == 1, "the counter's handle or page");
        if (e->endpoint == (uint64_t)rep_r) {
            k = (int64_t)e->caps[0];
        } else {
            EXPECT(e->endpoint == (uint64_t)kc_r, "a message from the middle or the counter");
            mem = (int64_t)e->caps[0];
        }
        cell_event_done();
    }
    struct sys_mem_info      info;
    volatile const uint64_t* count = cell_mem_map(mem, &info);
    EXPECT(count != NULL, "the counter's page mapped");
    while (*count == 0) {}

    EXPECT(cell_pause(k, 0, SYS_PAUSE) == 0, "the counter paused");
    spin(20); /* its kick lands */
    uint64_t c1 = *count;
    spin(100);
    uint64_t c2 = *count;
    EXPECT(c1 == c2, "the paused counter counted");
    EXPECT(cell_pause(k, 0, SYS_PAUSE) == 1, "a second pause is 1");
    EXPECT(cell_pause(k, 0, SYS_RESUME) == 0, "the counter resumed");
    spin(20);
    uint64_t c3 = *count;
    EXPECT(c3 > c2, "the resumed counter did not count");
    EXPECT(cell_pause(k, 0, SYS_RESUME) == 1, "a second resume is 1");
    SAY("pause: a counting cell paused stayed at ");
    put_u64(c2);
    SAY(" for 100 ms and counted on resumed, ");
    put_u64(c3 - c2);
    SAY(" in 20 ms; a second pause and a second resume are 1\n");

    EXPECT(cell_pause(mid, 0, SYS_PAUSE) == 0, "the middle paused");
    c1 = *count;
    spin(20);
    c2 = *count;
    EXPECT(c2 > c1, "the counter stopped with the cell that spawned it");
    EXPECT(cell_pause(mid, 0, SYS_RESUME) == 0, "the middle resumed");
    SAY("pause: the cell a cell paused in WAIT spawned counts on, ");
    put_u64(c2 - c1);
    SAY(" in 20 ms\n");

    refusals(k, rep_r, rep_s);

    /* The worker, paused in WAIT, and three requests. */
    int64_t in_r;
    int64_t in_s = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        &in_r);
    EXPECT(in_s > 0, "the worker's Channel");
    int64_t bcaps[2] = { in_r, send_clone(rep_s) };
    int64_t b = cell_fork(3, NULL, 0, bcaps, 2);
    EXPECT(b > 0, "CELL_FORK of the worker");
    int64_t rs;
    int64_t rr = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &rs);
    EXPECT(rr > 0, "the answers' Channel");
    cell_msg_recv(rr, 3);
    cell_msg_recv(rep_r, 3);
    spin(50); /* the worker is in WAIT */
    EXPECT(cell_pause(b, 0, SYS_PAUSE) == 0, "the worker paused");
    for (uint64_t tag = 1; tag <= 3; tag++) {
        struct request q = { 0, tag };
        int64_t        back = send_clone(rs);
        EXPECT(cell_msg_send(in_s, &q, sizeof q, &back, 1, 0) == 0, "a request to a paused cell");
    }
    spin(100);
    EXPECT(no_message(), "a paused cell answered");
    EXPECT(cell_pause(b, 0, SYS_RESUME) == 0, "the worker resumed");
    uint64_t next = 1;
    for (uint32_t i = 0; i < 6; i++) { /* three answers and three reports */
        const struct sys_event* e = event_wait();
        EXPECT(e->kind == SYS_EVENT_MESSAGE, "an answer or a report");
        if (e->endpoint == (uint64_t)rr) {
            uint64_t tag;
            memcpy(&tag, e->payload, sizeof tag);
            EXPECT(tag == next, "the answers in the order sent");
            next++;
        } else {
            EXPECT(e->endpoint == (uint64_t)rep_r, "a report");
        }
        cell_event_done();
    }
    EXPECT(next == 4, "three answers");
    SAY("pause: three requests to a cell paused in WAIT waited and were answered in order once "
        "it was resumed\n");

    /* The lender, whose doorbell lends the worker its thread. */
    int64_t go_r;
    int64_t go_s = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        &go_r);
    EXPECT(go_s > 0, "the lender's Channel");
    int64_t lcaps[3] = { go_r, send_clone(in_s), send_clone(rep_s) };
    int64_t l = cell_fork(4, NULL, 0, lcaps, 3);
    EXPECT(l > 0, "CELL_FORK of the lender");
    spin(50);
    struct request q = { 300, 10 };
    cell_msg_recv(rep_r, 2);
    EXPECT(cell_msg_send(go_s, &q, sizeof q, NULL, 0, 0) == 0, "a request to the lender");
    spin(50); /* the worker spins on the lender's thread */
    EXPECT(cell_pause(b, 0, SYS_PAUSE) == 0, "the worker paused on a borrowed thread");
    spin(100);
    EXPECT(cell_pause(b, 0, SYS_RESUME) == 0, "the worker resumed");
    expect_reports(rep_r, 10); /* the worker's and the lender's, in either order */
    SAY("pause: a cell paused on a borrowed thread answered once resumed\n");

    q.tag = 11;
    cell_msg_recv(rep_r, 2);
    EXPECT(cell_msg_send(go_s, &q, sizeof q, NULL, 0, 0) == 0, "a request to the lender");
    spin(50);
    EXPECT(cell_pause(l, 0, SYS_PAUSE) == 0, "the lender paused while it lends");
    expect_report(rep_r, 'B', 11); /* the worker answered the lender */
    spin(50);
    EXPECT(no_message(), "a paused lender took its answer");
    EXPECT(cell_pause(l, 0, SYS_RESUME) == 0, "the lender resumed");
    expect_report(rep_r, 'L', 11);
    SAY("pause: a paused cell that lent its thread lent on, and its answer waited for its "
        "resume\n");

    /* Ended while paused: the counter running, the lender in WAIT. */
    EXPECT(cell_pause(k, 0, SYS_PAUSE) == 0, "the counter paused again");
    EXPECT(hcall(SYS_OP_MSG_RECV, (uint64_t)kc_r, 1, 0, 0, 0, 0) == 1, "a credit for its CLOSED");
    EXPECT(cell_cap_drop(k) == 0, "the paused counter's handle dropped");
    const struct sys_event* e = event_wait();
    EXPECT(e->kind == SYS_EVENT_CLOSED && e->endpoint == (uint64_t)kc_r, "the counter's end");
    cell_event_done();
    EXPECT(cell_pause(l, 0, SYS_PAUSE) == 0, "the lender paused again");
    EXPECT(cell_cap_drop(l) == 0, "the paused lender's handle dropped");
    spin(50);
    EXPECT(cell_msg_send(go_s, &q, sizeof q, NULL, 0, 0) == SYS_E_CLOSED, "the lender's end");
    SAY("pause: a paused cell, running or in WAIT, ended by the drop of its handle\n");
    SAY("pause: ok; now a deadlock: a request to a paused cell, waited for\n");

    EXPECT(cell_pause(b, 0, SYS_PAUSE) == 0, "the worker paused for the last time");
    q.spin_ms = 0;
    q.tag = 12;
    int64_t back = send_clone(rs);
    cell_msg_recv(rr, 1);
    cell_msg_recv(rep_r, 1);
    EXPECT(cell_msg_send(in_s, &q, sizeof q, &back, 1, 0) == 0, "the last request");
    (void)event_wait();
    fail("the paused worker answered");
}

void cell_main(const struct sys_boot_info* boot) {
    switch (boot->entry) {
        case 0:  parent(); break;
        case 1:  middle(); break;
        case 2:  counter(); break;
        case 3:  worker(); break;
        case 4:  lender(); break;
        case 5:  self(); break;
        case 6:  cell_exit(0);
        default: fail("an entry the binary does not have");
    }
}
