/* Peer for lang/test/build_mailbox.g. A plain byte receiver would
 * discard the offer's attachment before the test could inspect it. */
#include "cell/cell.h"

static const struct sys_event* receive(int64_t port) {
    cell_msg_recv(port, 1);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)port)
            return e;
        cell_assert(e->kind != SYS_EVENT_CLOSED || e->endpoint != (uint64_t)port);
        cell_event_done();
    }
}

void cell_main(const struct sys_boot_info* boot) {
    const struct sys_event* e = receive((int64_t)boot->boot_cap);
    cell_assert(e->ncaps == 1 && e->size == 6 && !memcmp(e->payload, "header", 6));
    int64_t port = (int64_t)e->caps[0];
    cell_event_done();
    e = receive(port);
    cell_assert(!e->ncaps && e->size == 4 && !memcmp(e->payload, "data", 4));
    cell_event_done();
    cell_assert(cell_cap_drop(port) == 0);
    cell_write("offer: header and data\n", 23);
}
