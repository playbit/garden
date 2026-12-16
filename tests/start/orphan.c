/* The replicator can open the backlog's born owner by id. The abandoned
 * NEW child is gone even if the recovery walk has yet to unlink it. */
#include "cell/cell.h"

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    const uint64_t backlog[2] = { 23, 74 };
    const uint64_t child[2] = { 0xa4, 0xb1 };
    cell_assert(cell_space_open(0, backlog) > 0);
    cell_assert(cell_space_open(0, child) == SYS_E_INVALID);
    static const char ok[] = "start: replicator cannot reopen an abandoned NEW child\n";
    cell_write(ok, sizeof ok - 1);
}
