/* apps/channel: the M1 step 6 test. One cell exercises Channels end to end:
 * create one, send a payload and a READ-only capability to a Memory object
 * over it, receive both with WAIT, map the received capability and read the
 * pattern through it, then the refusals (rights that would grow, a RECV-only
 * endpoint sending, a full endpoint), arrival order across endpoints for an
 * any-endpoint WAIT, and CAP_DROP. With a boot Channel it knocks on it
 * last, so beside apps/wait it also shows a message waking another cell. */
#include "cell/cell.h"

#define SAY(s)   cell_write(s, sizeof s - 1)
#define MEM_SIZE 65536
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static struct sys_event event;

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
    int64_t n = cell_wait(b, &event);
    EXPECT(n == (int64_t)sizeof text, "WAIT returned the wrong size");
    EXPECT(event.endpoint == (uint64_t)b, "the event names the wrong endpoint");
    EXPECT(
        event.cap != 0 && same(event.payload, text, sizeof text),
        "the event's payload or capability");
    struct sys_mem_info info;
    volatile uint64_t*  q = cell_mem_map((int64_t)event.cap, &info);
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
    int64_t rc = (int64_t)event.cap;
    EXPECT(cell_msg_send(a, text, sizeof text, rc, SYS_RIGHT_WRITE) == SYS_E_RIGHTS, "rights grew");
    EXPECT(cell_msg_send(a, NULL, 0, b, SYS_RIGHT_RECV) == 0, "sending an endpoint");
    EXPECT(cell_wait(b, &event) == 0 && event.cap != 0, "receiving the endpoint");
    int64_t rb = (int64_t)event.cap;
    EXPECT(cell_msg_send(rb, NULL, 0, 0, 0) == SYS_E_RIGHTS, "a RECV-only endpoint sent");
    SAY("channel: rights are enforced\n");

    /* Full: SYS_CHANNEL_DEPTH signals fit, one more does not; then drain. */
    for (uint64_t i = 0; i < SYS_CHANNEL_DEPTH; i++) {
        EXPECT(cell_msg_send(a, NULL, 0, 0, 0) == 0, "a signal did not fit");
    }
    EXPECT(cell_msg_send(a, NULL, 0, 0, 0) == SYS_E_FULL, "one message too many fit");
    for (uint64_t i = 0; i < SYS_CHANNEL_DEPTH; i++) {
        EXPECT(cell_wait(b, &event) == 0 && event.cap == 0, "draining a signal");
    }
    SAY("channel: a full endpoint refuses, then drains\n");

    /* Arrival order for "any": the oldest message first, whichever endpoint. */
    EXPECT(cell_msg_send(a, "1", 1, 0, 0) == 0, "sending 1");
    EXPECT(cell_msg_send(b, "2", 1, 0, 0) == 0, "sending 2");
    EXPECT(cell_msg_send(a, "3", 1, 0, 0) == 0, "sending 3");
    EXPECT(
        cell_wait(0, &event) == 1 && event.payload[0] == '1' && event.endpoint == (uint64_t)b,
        "message 1");
    EXPECT(
        cell_wait(0, &event) == 1 && event.payload[0] == '2' && event.endpoint == (uint64_t)a,
        "message 2");
    EXPECT(
        cell_wait(0, &event) == 1 && event.payload[0] == '3' && event.endpoint == (uint64_t)b,
        "message 3");
    SAY("channel: an any-endpoint WAIT delivers in arrival order\n");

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
