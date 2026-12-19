/* Exercise completion on both sides of READY and a failed wiring. */
#include "cell/cell.h"

const uint32_t cell_starts_itself = 1;

void cell_main(const struct sys_boot_info* boot) {
    if (boot->boot_cap && (boot->flags & SYS_CELL_DISCARD)) {
        cell_ready();
        cell_exit(0);
    }
    if (boot->boot_cap)
        for (;;)
            cell_event_wait(); /* init must stop this unwired start */
    if (boot->flags & SYS_CELL_DISCARD)
        cell_exit(7);
    cell_ready();
    cell_exit(9);
}
