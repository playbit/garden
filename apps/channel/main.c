/* apps/channel: the Channel test. One cell exercises Channels end to end:
 * create one, send a payload and a READ-only capability to a Memory object
 * over it, receive both as an event, map the received capability and read
 * the pattern through it, then the refusals (rights that would grow, a
 * RECV-only endpoint sending, a full endpoint), several events from one
 * WAIT in send order across endpoints, and CAP_DROP. With a boot Channel it
 * knocks on it last, so beside apps/wait it also shows a message waking
 * another cell. */
#include "cell/cell.h"

#define SAY(s)   cell_write(s, sizeof s - 1)
#define MEM_SIZE 65536
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static void fail(const char* what) {
    SAY("channel: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

static int same(const void* a, const void* b, uint64_t n) {
    const uint8_t* x = a;
    const uint8_t* y = b;
    for (uint64_t i = 0; i < n; i++) {
        if (x[i] != y[i]) {
            return 0;
        }
    }
    return 1;
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t b;
    int64_t a = cell_channel_create(&b);
    EXPECT(a > 0 && b > 0 && a != b, "CHANNEL_CREATE");

    /* A Memory object with a pattern, sent as a READ-only capability. */
    int64_t mem = cell_mem_create(MEM_SIZE);
    EXPECT(mem > 0, "MEM_CREATE");
    volatile uint64_t* p = cell_mem_map(mem, NULL);
    EXPECT(p != NULL, "MEM_MAP");
    for (uint64_t i = 0; i < MEM_SIZE / sizeof(uint64_t); i++) {
        p[i] = i ^ 0x5a5a5a5a5a5a5a5aull;
    }
    static const char text[] = "a message with a capability";
    EXPECT(
        cell_msg_send(a, text, sizeof text, mem, SYS_RIGHT_READ) == 0,
        "MSG_SEND with a capability");
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->size == sizeof text, "the event's kind or size");
    EXPECT(e->endpoint == (uint64_t)b, "the event names the wrong endpoint");
    EXPECT(e->cap != 0 && same(e->payload, text, sizeof text), "the event's payload or capability");
    int64_t rc = (int64_t)e->cap;
    cell_event_done();
    struct sys_mem_info info;
    volatile uint64_t*  q = cell_mem_map(rc, &info);
    EXPECT(q != NULL && q != p, "mapping the received capability");
    EXPECT(
        info.size == MEM_SIZE && info.rights == SYS_RIGHT_READ,
        "the received capability's size or rights");
    for (uint64_t i = 0; i < MEM_SIZE / sizeof(uint64_t); i++) {
        EXPECT(q[i] == p[i], "the received mapping shows other bytes");
    }
    SAY("channel: sent and received a payload and a read-only capability\n");

    /* Rights never grow: the READ-only copy cannot be sent on with WRITE.
     * An endpoint sent with RECV only cannot send. */
    EXPECT(cell_msg_send(a, text, sizeof text, rc, SYS_RIGHT_WRITE) == SYS_E_RIGHTS, "rights grew");
    EXPECT(cell_msg_send(a, NULL, 0, b, SYS_RIGHT_RECV) == 0, "sending an endpoint");
    e = cell_event_wait();
    EXPECT(e->size == 0 && e->cap != 0, "receiving the endpoint");
    int64_t rb = (int64_t)e->cap;
    cell_event_done();
    EXPECT(cell_msg_send(rb, NULL, 0, 0, 0) == SYS_E_RIGHTS, "a RECV-only endpoint sent");
    SAY("channel: rights are enforced\n");

    /* Full: the CQ takes SYS_CQ_ENTRIES signals and the endpoint's queue
     * SYS_CHANNEL_DEPTH more; one more does not fit. Then drain them all:
     * the queued ones move to the CQ as entries are released. */
    for (uint64_t i = 0; i < SYS_CQ_ENTRIES + SYS_CHANNEL_DEPTH; i++) {
        EXPECT(cell_msg_send(a, NULL, 0, 0, 0) == 0, "a signal did not fit");
    }
    EXPECT(cell_msg_send(a, NULL, 0, 0, 0) == SYS_E_FULL, "one message too many fit");
    EXPECT(cell_event_next() != NULL && cell_wait() == SYS_CQ_ENTRIES, "the CQ is not full");
    for (uint64_t i = 0; i < SYS_CQ_ENTRIES + SYS_CHANNEL_DEPTH; i++) {
        e = cell_event_wait();
        EXPECT(e->size == 0 && e->cap == 0, "draining a signal");
        cell_event_done();
    }
    EXPECT(cell_event_next() == NULL, "events left over");
    SAY("channel: a full endpoint refuses, then drains\n");

    /* Several events from one WAIT, in send order whichever endpoint. */
    EXPECT(cell_msg_send(a, "1", 1, 0, 0) == 0, "sending 1");
    EXPECT(cell_msg_send(b, "2", 1, 0, 0) == 0, "sending 2");
    EXPECT(cell_msg_send(a, "3", 1, 0, 0) == 0, "sending 3");
    EXPECT(cell_wait() == 3, "WAIT did not report three events");
    e = cell_event_next();
    EXPECT(
        e != NULL && e->size == 1 && e->payload[0] == '1' && e->endpoint == (uint64_t)b, "event 1");
    cell_event_done();
    e = cell_event_next();
    EXPECT(
        e != NULL && e->size == 1 && e->payload[0] == '2' && e->endpoint == (uint64_t)a, "event 2");
    cell_event_done();
    e = cell_event_next();
    EXPECT(
        e != NULL && e->size == 1 && e->payload[0] == '3' && e->endpoint == (uint64_t)b, "event 3");
    cell_event_done();
    EXPECT(cell_event_next() == NULL, "a fourth event");
    SAY("channel: one WAIT, three events, in send order\n");

    /* CAP_DROP retires the slot: the handle is dead for every later use. */
    EXPECT(cell_cap_drop(rb) == 0, "CAP_DROP");
    EXPECT(cell_cap_drop(rb) == SYS_E_INVALID, "a dropped handle dropped again");
    EXPECT(cell_msg_send(a, NULL, 0, rb, SYS_RIGHT_RECV) == SYS_E_INVALID, "a dropped handle sent");
    SAY("channel: CAP_DROP retires the handle\n");

    if (boot->boot_cap != 0) {
        EXPECT(
            cell_msg_send((int64_t)boot->boot_cap, "knock", 5, 0, 0) == 0,
            "knocking on the boot channel");
        SAY("channel: knocked on the boot channel\n");
    }
    SAY("channel: ok\n");
    cell_exit(0);
}
