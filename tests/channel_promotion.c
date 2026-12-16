/* Peer for tests.channel_promotion.main. The writer can move but the
 * recipient cannot clone its capability. */
#include "cell/cell.h"

void cell_main(const struct sys_boot_info* boot) {
    int64_t writer;
    int64_t reader = cell_channel_create(
        1, SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER, &writer);
    cell_assert(reader > 0 && writer > 0);
    static const struct sys_cap_slot grant = { .tag = 1 };
    cell_msg_recv(reader, 1);
    cell_assert(cell_msg_send((int64_t)boot->boot_cap, &grant, sizeof grant, &writer, 1, 0) >= 0);

    const struct sys_event* e;
    for (;;) {
        e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)reader)
            break;
        cell_event_done();
    }
    int64_t value;
    cell_assert(
        e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)reader && e->size == sizeof value
        && e->ncaps == 0);
    memcpy(&value, e->payload, sizeof value);
    cell_assert(value == 42);
    cell_event_done();
    static const char ok[] = "channel transfer peer: writer delivered 42\n";
    cell_write(ok, sizeof ok - 1);
}
