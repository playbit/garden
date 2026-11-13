/* tests/spawn: SPAWN and the Cell capability (docs/mailbox.md 6 and 11,
 * acceptance 4). Entry 0, the cell booted from the image, makes a Channel
 * with a RECV-only endpoint for itself and a SEND-only one to hand out,
 * spawns two cells of entry 1 with a clone of the SEND end each, and
 * prints the line each sends back, with the time from the SPAWN to the
 * child's first instruction; then it spawns an entry 2 that holds the last
 * SEND clone and only waits, drops its own SEND end and, once the child is
 * in WAIT, the child's Cell handle, and hears CLOSED: sv stopped the
 * child, whose clone went with it, the last SEND on the Channel once the
 * two of entry 1 had exited. Then it spawns an entry 2 whose Cell handle
 * it sends into a Channel whose last RECV it drops: the discard releases
 * the handle and ends the child, which the parent hears as CLOSED again.
 * Last it spawns one more entry 2 and exits holding its Cell handle: the
 * parent's end releases it, and sv's lines show the child stopped after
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
 * 4 ms after its SPAWN, so by then it is in WAIT. */
static void settle(void) {
    uint64_t t0 = cell_ticks();
    uint64_t ticks = cell_ticks_per_second() / 20;
    while (cell_ticks() - t0 < ticks) { /* Bound: the counter runs */
    }
}

/* Entry 1: the first message carries the parent's clock at the SPAWN and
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

/* Entry 0: the parent. */
static void parent(void) {
    int64_t s;
    int64_t r = cell_channel_create(SYS_CHANNEL_DEPTH, SYS_RIGHT_RECV, SYS_RIGHT_SEND, &s);
    EXPECT(r > 0 && s > 0, "CHANNEL_CREATE");
    int64_t cells[2];
    for (uint32_t i = 0; i < 2; i++) {
        int64_t clone = cell_cap_clone(s, SYS_RIGHT_SEND);
        EXPECT(clone > 0, "a SEND clone");
        uint64_t at = clock_ns();
        cells[i] = cell_spawn(1, &at, sizeof at, &clone, 1);
        EXPECT(cells[i] > 0, "SPAWN of entry 1");
        EXPECT(cell_cap_drop(clone) == SYS_E_INVALID, "the clone is still here after the spawn");
    }
    int64_t last = cell_cap_clone(s, SYS_RIGHT_SEND);
    EXPECT(last > 0 && cell_cap_drop(s) == 0, "the last clone, and the parent's SEND dropped");
    EXPECT(hcall(SYS_OP_MSG_RECV, (uint64_t)r, 3, 0, 0, 0, 0) == 3, "three credits");
    for (uint32_t i = 0; i < 2; i++) {
        const struct sys_event* e = cell_event_wait();
        EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)r, "a child's message");
        EXPECT(e->size == sizeof(uint64_t) + sizeof hello && e->ncaps == 0, "its shape");
        uint64_t since;
        memcpy(&since, e->payload, sizeof since);
        SAY("spawn: entry 1 ran ");
        put_u64(since / 1000);
        SAY(" us after its SPAWN\n");
        SAY("spawn: ");
        cell_write(e->payload + sizeof since, sizeof hello - 1);
        SAY("\n");
        cell_event_done();
    }
    int64_t waiting = cell_spawn(2, NULL, 0, &last, 1);
    EXPECT(waiting > 0, "SPAWN of entry 2");
    settle(); /* the child is in WAIT: the drop reaches a sleeping cell */
    EXPECT(cell_cap_drop(waiting) == 0, "dropping the Cell handle");
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_CLOSED && e->endpoint == (uint64_t)r, "CLOSED after the drop");
    cell_event_done();
    SAY("spawn: the waiting child is gone, and so is the last SEND: closed\n");
    EXPECT(cell_cap_drop(cells[0]) == 0 && cell_cap_drop(cells[1]) == 0, "inert Cell handles");
    /* A Cell handle inside a message nobody can take: the message's
     * discard releases it and ends the child (docs/mailbox.md 2, 6). The
     * child holds a SEND clone of a fresh Channel the parent pulls on,
     * so that its end closes the Channel: the parent hears CLOSED. */
    int64_t x1;
    int64_t x0 = cell_channel_create(SYS_CHANNEL_DEPTH, SYS_RIGHT_RECV, SYS_RIGHT_SEND, &x1);
    int64_t c1 = cell_cap_clone(x1, SYS_RIGHT_SEND);
    EXPECT(x0 > 0 && c1 > 0 && cell_cap_drop(x1) == 0, "a Channel for the discarded child");
    int64_t discarded = cell_spawn(2, NULL, 0, &c1, 1);
    EXPECT(discarded > 0, "SPAWN of an entry 2 to discard");
    EXPECT(hcall(SYS_OP_MSG_RECV, (uint64_t)x0, 1, 0, 0, 0, 0) == 1, "a credit for its CLOSED");
    int64_t q1;
    int64_t q0 = cell_channel_create(1, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &q1);
    EXPECT(q0 > 0, "a Channel to park the Cell handle in");
    EXPECT(
        hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)q1, 0, 0, 0, 0, 0) == 0,
        "no credit");
    EXPECT(cell_msg_send(q0, NULL, 0, &discarded, 1, 0) == 0, "the Cell handle into the buffer");
    settle();
    EXPECT(cell_cap_drop(q1) == 0, "the last RECV dropped: the message is discarded");
    e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_CLOSED && e->endpoint == (uint64_t)x0, "CLOSED after the discard");
    cell_event_done();
    EXPECT(cell_cap_drop(q0) == 0 && cell_cap_drop(x0) == 0, "the Channels go");
    SAY("spawn: a child whose Cell handle a discarded message held is gone: closed\n");
    /* One more, held to the end: the parent's exit releases the Cell
     * capability and ends the child (docs/mailbox.md 6). */
    EXPECT(cell_spawn(2, NULL, 0, NULL, 0) > 0, "SPAWN of another entry 2");
    settle();
    SAY("spawn: ok; exiting with a waiting child's handle held\n");
    cell_exit(0);
}

void cell_main(const struct sys_boot_info* boot) {
    switch (boot->entry) {
        case 0:  parent(); break;
        case 1:  child(); break;
        case 2:  waiter(); break;
        default: fail("an entry the image does not have");
    }
}
