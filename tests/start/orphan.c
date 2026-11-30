/* The backlog fixture's child is still indexed under an abandoned NEW store. */
#include "cell/cell.h"

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    const uint64_t id[2] = { 0xa4, 0xb1 };
    int64_t        child = cell_space_open(0, id);
    cell_assert(child > 0);
    cell_assert(cell_commit(&child, 1, SYS_COMMIT_SYNC) == SYS_E_INVALID);
    static const char ok[] = "start: refused birth under an abandoned owner\n";
    cell_write(ok, sizeof ok - 1);
}
