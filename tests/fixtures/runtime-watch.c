/* A positive memcmp need only be positive. The test links the same
 * caller against two implementations that return 1 and 7 respectively. */
#include "cell/cell.h"

static int compare(void) {
    return memcmp("b", "a", 1);
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1)
        cell_exit(compare());
    int64_t child = cell_fork(1, NULL, 0, NULL, 0);
    cell_assert(child > 0);
    const struct sys_event* e = cell_event_wait();
    cell_assert(e->kind == SYS_EVENT_READY && e->endpoint == (uint64_t)child);
    cell_event_done();
    e = cell_event_wait();
    struct sys_ended end;
    cell_assert(e->kind == SYS_EVENT_ENDED && e->endpoint == (uint64_t)child);
    cell_assert(e->size == sizeof end);
    memcpy(&end, e->payload, sizeof end);
    cell_event_done();
    cell_assert(end.code == compare() && end.code > 0 && end.code < 10);
    cell_assert(cell_cap_drop(child) == 0);
    /* Only the witness is started with discard, so we can tell which
     * comparison came from the uninterrupted cell even after rollback. */
    char line[] = "runtime watch 0\n";
    if (boot->flags & SYS_CELL_DISCARD)
        memcpy(line + 8, "fixed", 5);
    for (;;) {
        line[sizeof line - 3] = (char)('0' + compare());
        cell_write(line, sizeof line - 1);
        uint64_t now = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
        cell_wait_until(now + 100000000);
    }
}
