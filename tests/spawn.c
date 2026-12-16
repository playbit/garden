/* tests/spawn: CELL_FORK and the Cell capability (docs/mailbox.md 6 and 11,
 * acceptance 4). Entry 0, the cell booted from the binary, makes a Channel
 * with a RECV-only endpoint for itself and a SEND-only one to hand out,
 * spawns two cells of entry 1 with a clone of the SEND end each, and
 * prints the line each sends back, with the time from the CELL_FORK to the
 * child's first instruction; then it spawns an entry 2 that holds the last
 * SEND clone and only waits, drops its own SEND end and, once the child is
 * in WAIT, the child's Cell handle, and hears CLOSED: Bedrock stopped the
 * child, whose clone went with it, the last SEND on the Channel once the
 * two of entry 1 had exited. Then it spawns an entry 2 whose Cell handle
 * it sends into a Channel whose last RECV it drops: the discard releases
 * the handle and ends the child, which the parent hears as CLOSED again.
 * Then what a Cell handle's holder hears (cell/sys.h, SYS_EVENT_READY):
 * an entry 3 that exits with the code its message names, heard as its
 * READY and its ENDED with the code; one whose handle the parent sends to
 * itself before the child ends, heard on the handle the message brought;
 * and one that ends while its handle waits in a message nobody has taken,
 * heard when the parent takes it. Last it spawns one more entry 2 and
 * exits holding its Cell handle: the
 * parent's end releases it, and Bedrock's lines show the child stopped after
 * the parent's exit, then every cell gone.
 *   ./run.sh _build/tests/spawn.bin */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static const char hello[] = "hello from entry 1";

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void fail(const char* what) {
    SAY("spawn: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

static uint64_t clock_ns(void) {
    return (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
}

/* About 50 ms of the counter: a spawned child's first doorbell comes about
 * 4 ms after its CELL_FORK, so by then it is in WAIT. */
static void settle(void) {
    uint64_t t0 = cell_ticks();
    uint64_t ticks = cell_ticks_per_second() / 20;
    while (cell_ticks() - t0 < ticks) { /* Bound: the counter runs */
    }
}

/* The next event that is not a child's READY or ENDED, which come on
 * the Cell handles the parent holds and are let go: the lines it checks
 * are what the children send and the Channels' CLOSED. */
static const struct sys_event* event_wait(void) {
    const struct sys_event* e = cell_event_wait();
    while (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
        cell_event_done();
        e = cell_event_wait();
    }
    return e;
}

/* Entry 1: the first message carries the parent's clock at the CELL_FORK and
 * the SEND end; back go the time since and the line. */
static void child(void) {
    uint64_t                now = clock_ns();
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == 0, "the first message");
    EXPECT(e->size == sizeof(uint64_t) && e->ncaps == 1, "its payload or capability");
    uint64_t at;
    memcpy(&at, e->payload, sizeof at);
    int64_t out = (int64_t)e->caps[0];
    cell_event_done();
    uint8_t  reply[sizeof(uint64_t) + sizeof hello];
    uint64_t since = now - at;
    memcpy(reply, &since, sizeof since);
    memcpy(reply + sizeof since, hello, sizeof hello);
    EXPECT(cell_msg_send(out, reply, sizeof reply, NULL, 0, 0) == 0, "the reply");
    cell_exit(0);
}

/* Entry 2: takes its first message, holding whatever came with it, and
 * waits for an event that cannot come; the parent's drop ends it. */
static void waiter(void) {
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == 0, "the first message");
    cell_event_done();
    (void)cell_wait();
    fail("entry 2 woke up");
}

/* Entry 3: the first message brings the RECV end of a Channel, and may
 * bring a SEND end it only holds, whose Channel closes when the cell is
 * gone; the cell exits with the byte that arrives on the first. */
static void exiter(void) {
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == 0, "the first message");
    EXPECT(e->ncaps == 1 || e->ncaps == 2, "its capabilities");
    int64_t in = (int64_t)e->caps[0];
    cell_event_done();
    cell_msg_recv(in, 1);
    e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)in && e->size == 1, "its code");
    uint8_t code = e->payload[0];
    cell_event_done();
    cell_exit(code);
}

/* An entry 3, and the SEND end of the Channel its code comes on at *go.
 * With watch, the RECV end of a Channel whose only SEND end the cell
 * holds, pulled on, at *watch: its CLOSED says the cell is gone. */
static int64_t spawn_exiter(int64_t* go, int64_t* watch) {
    int64_t caps[2];
    *go = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &caps[0]);
    EXPECT(*go > 0 && caps[0] > 0, "a Channel for an entry 3's code");
    if (watch != NULL) {
        *watch = cell_channel_create(
            1, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &caps[1]);
        EXPECT(*watch > 0 && caps[1] > 0, "a Channel that closes with entry 3");
        EXPECT(hcall(SYS_OP_MSG_RECV, (uint64_t)*watch, 1, 0, 0, 0, 0) == 1, "a credit for it");
    }
    int64_t cell = cell_fork(3, NULL, 0, caps, watch != NULL ? 2 : 1);
    EXPECT(cell > 0, "CELL_FORK of entry 3");
    return cell;
}

/* The next event, which must be a READY on cell. */
static void expect_started(int64_t cell) {
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_READY && e->endpoint == (uint64_t)cell, "its READY");
    cell_event_done();
}

/* The next event, which must be an ENDED on cell with code, after its
 * READY. */
static void expect_ended(int64_t cell, int64_t code) {
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_ENDED && e->endpoint == (uint64_t)cell, "its ENDED");
    struct sys_ended end;
    EXPECT(e->size == sizeof end, "ENDED's size");
    memcpy(&end, e->payload, sizeof end);
    EXPECT(end.code == code && end.flags == SYS_ENDED_READY, "ENDED's code and flags");
    cell_event_done();
}

/* The Cell handle's events, after the cases above have let go of every
 * handle they held. */
static void events(void) {
    int64_t go;
    int64_t cell = spawn_exiter(&go, NULL);
    expect_started(cell);
    EXPECT(cell_msg_send(go, "\x07", 1, NULL, 0, 0) == 0, "the code 7");
    expect_ended(cell, 7);
    EXPECT(cell_cap_drop(cell) == 0 && cell_cap_drop(go) == 0, "an ended cell's handle goes");
    SAY("spawn: an entry 3's READY, then its ENDED with code 7\n");
    /* The handle sent to this cell's own endpoint: the message comes back
     * in the send, the new handle in its table before the old one leaves. */
    cell = spawn_exiter(&go, NULL);
    expect_started(cell);
    int64_t self_in;
    int64_t self = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &self_in);
    EXPECT(self > 0 && self_in > 0, "a Channel to itself");
    cell_msg_recv(self_in, 1);
    EXPECT(cell_msg_send(self, NULL, 0, &cell, 1, 0) == 0, "the Cell handle to itself");
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)self_in, "it comes back");
    EXPECT(e->ncaps == 1 && e->caps[0] != (uint64_t)cell, "as a new handle");
    int64_t moved = (int64_t)e->caps[0];
    cell_event_done();
    EXPECT(cell_cap_drop(cell) == SYS_E_INVALID, "the old handle is gone");
    EXPECT(cell_msg_send(go, "\x08", 1, NULL, 0, 0) == 0, "the code 8");
    expect_ended(moved, 8);
    EXPECT(cell_cap_drop(moved) == 0 && cell_cap_drop(go) == 0, "its handle goes");
    EXPECT(cell_cap_drop(self) == 0 && cell_cap_drop(self_in) == 0, "the Channel goes");
    SAY("spawn: a handle sent to itself hears its cell's ENDED, code 8\n");
    /* The handle in a message nobody takes yet when its cell ends: the
     * ENDED comes with it into the table that takes the message. */
    int64_t watch;
    cell = spawn_exiter(&go, &watch);
    expect_started(cell);
    int64_t q1;
    int64_t q0 = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &q1);
    EXPECT(q0 > 0, "a Channel to hold the Cell handle");
    EXPECT(
        hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)q1, 0, 0, 0, 0, 0) == 0,
        "no credit");
    EXPECT(cell_msg_send(q0, NULL, 0, &cell, 1, 0) == 0, "the Cell handle into the buffer");
    EXPECT(cell_msg_send(go, "\x09", 1, NULL, 0, 0) == 0, "the code 9");
    e = cell_event_wait(); /* teardown closes the writer while the Cell is in transit */
    EXPECT(e->kind == SYS_EVENT_CLOSED && e->endpoint == (uint64_t)watch, "its Channel closes");
    cell_event_done();
    EXPECT(cell_cap_drop(watch) == 0, "that Channel goes");
    EXPECT(hcall(SYS_OP_MSG_RECV, (uint64_t)q1, 1, 0, 0, 0, 0) >= 0, "a credit for it");
    e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)q1 && e->ncaps == 1, "it");
    int64_t taken = (int64_t)e->caps[0];
    cell_event_done();
    EXPECT(
        hcall(SYS_OP_CELL_TAKE, (uint64_t)taken, 0, 0, 0, 0, 0) == 9 - SYS_EXIT_FAULTED,
        "the handle carries the result before reading ENDED");
    expect_ended(taken, 9);
    EXPECT(
        hcall(SYS_OP_CELL_TAKE, (uint64_t)taken, 0, 0, 0, 0, 0) == SYS_E_CLOSED,
        "reading ENDED does not renew the result");
    EXPECT(cell_cap_drop(taken) == 0 && cell_cap_drop(go) == 0, "its handle goes");
    EXPECT(cell_cap_drop(q0) == 0 && cell_cap_drop(q1) == 0, "the Channel goes");
    SAY("spawn: a handle taken from a message hears the ENDED it missed, code 9\n");
}

/* Entry 0: the parent. */
static void parent(void) {
    int64_t s;
    int64_t r = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &s);
    EXPECT(r > 0 && s > 0, "CHANNEL_CREATE");
    EXPECT(hcall(SYS_OP_MSG_RECV, (uint64_t)r, 3, 0, 0, 0, 0) == 3, "three credits");
    int64_t cells[2];
    for (uint32_t i = 0; i < 2; i++) {
        int64_t clone = cell_cap_clone(s, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
        EXPECT(clone > 0, "a SEND clone");
        uint64_t at = clock_ns();
        cells[i] = cell_fork(1, &at, sizeof at, &clone, 1);
        EXPECT(cells[i] > 0, "CELL_FORK of entry 1");
        EXPECT(cell_cap_drop(clone) == SYS_E_INVALID, "the clone is still here after the spawn");
    }
    int64_t last = cell_cap_clone(s, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    EXPECT(last > 0 && cell_cap_drop(s) == 0, "the last clone, and the parent's SEND dropped");
    for (uint32_t i = 0; i < 2; i++) {
        const struct sys_event* e = event_wait();
        EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)r, "a child's message");
        EXPECT(e->size == sizeof(uint64_t) + sizeof hello && e->ncaps == 0, "its shape");
        uint64_t since;
        memcpy(&since, e->payload, sizeof since);
        SAY("spawn: entry 1 ran ");
        put_u64(since / 1000);
        SAY(" us after its CELL_FORK\n");
        SAY("spawn: ");
        cell_write(e->payload + sizeof since, sizeof hello - 1);
        SAY("\n");
        cell_event_done();
    }
    int64_t waiting = cell_fork(2, NULL, 0, &last, 1);
    EXPECT(waiting > 0, "CELL_FORK of entry 2");
    settle(); /* the child is in WAIT: the drop reaches a sleeping cell */
    EXPECT(cell_cap_drop(waiting) == 0, "dropping the Cell handle");
    const struct sys_event* e = event_wait();
    EXPECT(e->kind == SYS_EVENT_CLOSED && e->endpoint == (uint64_t)r, "CLOSED after the drop");
    cell_event_done();
    SAY("spawn: the waiting child is gone, and so is the last SEND: closed\n");
    EXPECT(cell_cap_drop(cells[0]) == 0 && cell_cap_drop(cells[1]) == 0, "inert Cell handles");
    /* A Cell handle inside a message nobody can take: the message's
     * discard releases it and ends the child (docs/mailbox.md 2, 6). The
     * child holds a SEND clone of a fresh Channel the parent pulls on,
     * so that its end closes the Channel: the parent hears CLOSED. */
    int64_t x1;
    int64_t x0 = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &x1);
    int64_t c1 = cell_cap_clone(x1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    EXPECT(x0 > 0 && c1 > 0 && cell_cap_drop(x1) == 0, "a Channel for the discarded child");
    int64_t discarded = cell_fork(2, NULL, 0, &c1, 1);
    EXPECT(discarded > 0, "CELL_FORK of an entry 2 to discard");
    EXPECT(hcall(SYS_OP_MSG_RECV, (uint64_t)x0, 1, 0, 0, 0, 0) == 1, "a credit for its CLOSED");
    int64_t q1;
    int64_t q0 = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &q1);
    EXPECT(q0 > 0, "a Channel to park the Cell handle in");
    EXPECT(
        hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)q1, 0, 0, 0, 0, 0) == 0,
        "no credit");
    EXPECT(cell_msg_send(q0, NULL, 0, &discarded, 1, 0) == 0, "the Cell handle into the buffer");
    settle();
    EXPECT(cell_cap_drop(q1) == 0, "the last RECV dropped: the message is discarded");
    e = event_wait();
    EXPECT(e->kind == SYS_EVENT_CLOSED && e->endpoint == (uint64_t)x0, "CLOSED after the discard");
    cell_event_done();
    EXPECT(cell_cap_drop(q0) == 0 && cell_cap_drop(x0) == 0, "the Channels go");
    SAY("spawn: a child whose Cell handle a discarded message held is gone: closed\n");
    events();
    /* One more, held to the end: the parent's exit releases the Cell
     * capability and ends the child (docs/mailbox.md 6). */
    EXPECT(cell_fork(2, NULL, 0, NULL, 0) > 0, "CELL_FORK of another entry 2");
    settle();
    SAY("spawn: ok; exiting with a waiting child's handle held\n");
    cell_exit(0);
}

void cell_main(const struct sys_boot_info* boot) {
    switch (boot->entry) {
        case 0:  parent(); break;
        case 1:  child(); break;
        case 2:  waiter(); break;
        case 3:  exiter(); break;
        default: fail("an entry the binary does not have");
    }
}
