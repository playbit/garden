/* Linked only into the headless test init. Before the first ordinary start,
 * exercise the CQ state a released Cell can leave behind. The production
 * dispatcher sees real notices for a benign child whose handle is now gone. */
#include "cell/cell.h"

void    __real_cell_main(const struct sys_boot_info* boot);
int64_t __real_hcall(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f);

void __wrap_cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 0) {
        __real_cell_main(boot);
        return;
    }
    const struct sys_event* first = cell_event_wait();
    if (first->kind != SYS_EVENT_MESSAGE || first->ncaps != 1)
        cell_exit(1);
    int64_t gate = (int64_t)first->caps[0];
    cell_event_done();
    cell_msg_recv(gate, 1);
    const struct sys_event* go = cell_event_wait();
    cell_exit(go->kind == SYS_EVENT_MESSAGE && go->endpoint == (uint64_t)gate ? 0 : 1);
}

static void queued(int64_t child, uint32_t kind) {
    uint64_t until = cell_ticks() + 2 * cell_ticks_per_second();
    while (cell_ticks() < until) {
        for (uint32_t k = 0; k < SYS_CQ_ENTRIES; k++) {
            const struct sys_event* e = cell_event_peek(k);
            if (!e)
                break;
            if (e->kind == kind && e->endpoint == (uint64_t)child)
                return;
        }
    }
    cell_exit(1);
}

int64_t __wrap_hcall(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    if (op == SYS_OP_CELL_SPAWN) {
        int64_t gate;
        int64_t go = cell_channel_create(
            1, SYS_RIGHT_SEND, SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER, &gate);
        if (go < 0)
            cell_exit(1);
        int64_t child = cell_fork(1, NULL, 0, &gate, 1);
        if (child < 0)
            cell_exit(1);
        queued(child, SYS_EVENT_READY);
        if (cell_msg_send(go, NULL, 0, NULL, 0, 0) < 0)
            cell_exit(1);
        queued(child, SYS_EVENT_ENDED);
        if (cell_cap_drop(child) != 0 || cell_cap_drop(go) != 0)
            cell_exit(1);
        static const char ok[] = "test: released Cell with READY and ENDED on init's CQ\n";
        cell_write(ok, sizeof ok - 1);
    }
    return __real_hcall(op, a, b, c, d, e, f);
}
