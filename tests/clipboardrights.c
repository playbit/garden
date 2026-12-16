/* Run as the root of a windowed test instance on a private named board.
 * The test sends no valid publish or import. It exercises Bedrock's rights
 * checks ahead of the Mac adapter's offer and gesture checks. */
#include "cell/cell.h"
#include "cell/clipboard.h"

#define REQUIRE(e)                                                                            \
    do {                                                                                      \
        if (!(e)) {                                                                           \
            cell_write("clipboardrights: " #e "\n", sizeof("clipboardrights: " #e "\n") - 1); \
            cell_exit(1);                                                                     \
        }                                                                                     \
    } while (0)

static int64_t session(int64_t device, int64_t* recv) {
    return hcall(SYS_OP_CLIPBOARD_OPEN, (uint64_t)device, (uint64_t)(uintptr_t)recv, 0, 0, 0, 0);
}

static int64_t packet(int64_t channel, uint8_t op) {
    uint8_t bytes[CLIPBOARD_HEADER] = { op, 1 };
    return cell_msg_send(channel, bytes, sizeof bytes, NULL, 0, 0);
}

/* Fill the output ring and its pending queue, then retire the grant in
 * that same doorbell. The port cannot drain between these ordered ops. */
static void close_full(int64_t grant, int64_t tx) {
    enum { sends = 2 * SYS_CHANNEL_DEPTH + 1 };
    /* A response for an unknown native request: no AppKit operation. */
    static const uint8_t      frame[CLIPBOARD_PACKET_MAX] = { CLIPBOARD_DONE, 1, 0, 0, 0x80 };
    volatile struct sys_ring* ring = (volatile struct sys_ring*)SYS_RING_IPA;
    uint32_t                  first = ring->head;
    for (uint32_t i = 0; i < sends; i++) {
        hcall_push(
            SYS_OP_MSG_SEND, (uint64_t)tx, (uint64_t)(uintptr_t)frame, sizeof frame, 0, 0, 0);
    }
    uint32_t now = ring->head;
    hcall_push(SYS_OP_MSG_SEND, (uint64_t)tx, (uint64_t)(uintptr_t)frame, sizeof frame, 0, 0, 0);
    ring->slots[now].flags = SYS_MSG_NOW;
    uint32_t retire = ring->head;
    hcall_push(SYS_OP_CAP_DROP, (uint64_t)grant, 0, 0, 0, 0, 0);
    hcall_flush();
    REQUIRE(ring->slots[now].result == SYS_E_FULL && ring->slots[retire].result == 0);

    uint64_t seq[SYS_CHANNEL_DEPTH];
    uint32_t pending = 0, refused = 0;
    for (uint32_t i = 0; i < sends; i++) {
        int64_t result = ring->slots[(first + i) % SYS_RING_SLOT_COUNT].result;
        if (result > 0) {
            REQUIRE(pending < SYS_CHANNEL_DEPTH);
            seq[pending++] = (uint64_t)result;
        } else if (result == SYS_E_FULL) {
            refused++;
        } else {
            REQUIRE(result == 0);
        }
    }
    REQUIRE(pending == SYS_CHANNEL_DEPTH && refused > 0);
    for (uint32_t i = 0; i < pending;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_CLOSED && e->endpoint == (uint64_t)tx) {
            uint64_t completed = 0;
            REQUIRE(e->size == sizeof completed);
            memcpy(&completed, e->payload, sizeof completed);
            REQUIRE(completed == seq[i++]);
        } else {
            REQUIRE(e->kind == SYS_EVENT_MESSAGE || e->kind == SYS_EVENT_INPUT);
        }
        cell_event_done();
    }
}

void cell_main(const struct sys_boot_info* boot) {
    REQUIRE(boot->boot_cap != 0);
    int64_t device = 0;
    while (device == 0) {
        cell_msg_recv((int64_t)boot->boot_cap, 1);
        const struct sys_event* e = cell_event_wait();
        REQUIRE(e->kind == SYS_EVENT_MESSAGE && e->size == sizeof(struct sys_boot_message));
        struct sys_boot_message m;
        memcpy(&m, e->payload, sizeof m);
        if (m.kind == SYS_BOOT_CLIPBOARD && e->ncaps == 1)
            device = (int64_t)e->caps[0];
        REQUIRE(m.kind != SYS_BOOT_WORDS);
        cell_event_done();
    }

    int64_t read = cell_cap_clone(device, SYS_RIGHT_READ);
    int64_t write = cell_cap_clone(device, SYS_RIGHT_WRITE);
    int64_t both = cell_cap_clone(device, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    REQUIRE(read > 0 && write > 0 && both > 0);
    int64_t read_in, write_in, unused;
    REQUIRE(session(read, NULL) == SYS_E_BOUNDS);
    int64_t reader = session(read, &read_in);
    int64_t writer = session(write, &write_in);
    REQUIRE(reader > 0 && writer > 0);
    REQUIRE(session(read, &unused) == SYS_E_BUSY);
    REQUIRE(packet(reader, CLIPBOARD_PUBLISH) == SYS_E_RIGHTS);
    REQUIRE(packet(writer, CLIPBOARD_IMPORT) == SYS_E_RIGHTS);
    REQUIRE(packet(writer, CLIPBOARD_READ) == SYS_E_RIGHTS);
    REQUIRE(packet(writer, CLIPBOARD_DONE) == 0);
    REQUIRE(cell_cap_clone(writer, SYS_RIGHT_SEND) == SYS_E_RIGHTS);
    close_full(write, writer);
    REQUIRE(packet(writer, CLIPBOARD_DONE) == SYS_E_CLOSED);
    REQUIRE(cell_cap_drop(writer) == 0 && cell_cap_drop(write_in) == 0);
    REQUIRE(cell_cap_drop(reader) == 0 && cell_cap_drop(read_in) == 0 && cell_cap_drop(read) == 0);
    REQUIRE(cell_cap_drop(both) == 0);
    cell_write("clipboardrights: passed\n", sizeof("clipboardrights: passed\n") - 1);
}
