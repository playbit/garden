/* A cell whose first start ends at once, before init could send it anything.
 * As the display's owner it is started again, and the next start needs the
 * grants that the first one never took. See tests/start/check.py. */
#include "cell/cell.h"

void cell_main(const struct sys_boot_info* boot) {
    if (!cell_root()) {
        cell_set_root(cell_palloc(1));
        cell_assert(cell_commit(&cell_heap, 1, SYS_COMMIT_SYNC) >= 0);
        cell_exit(1);
    }
    cell_msg_recv((int64_t)boot->boot_cap, 2);
    for (uint32_t i = 0; i < 2; i++) {
        const struct sys_event* e = cell_event_wait();
        struct sys_boot_message m;
        cell_assert(e->kind == SYS_EVENT_MESSAGE && e->size == sizeof m && e->ncaps == 1);
        memcpy(&m, e->payload, sizeof m);
        cell_assert(m.kind == (i ? SYS_BOOT_INPUT : SYS_BOOT_DISPLAY));
        struct sys_display_info info;
        if (!i)
            cell_assert(hcall(SYS_OP_DISPLAY_INFO, e->caps[0], (uintptr_t)&info, 0, 0, 0, 0) == 0);
        cell_event_done();
    }
    static const char ok[] = "quitter: the second start holds the Display and the Input\n";
    cell_write(ok, sizeof ok - 1);
    cell_exit(1);
}
