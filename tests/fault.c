/* tests/fault: the deliberate fault test (docs/project.md section 4, acceptance 3).
 * Loads from address 0, which the cell runtime leaves unmapped, so the
 * cell's own exception vectors must produce a fault record with ELR at the
 * load and Bedrock must print it and exit non-zero. */
#include "cell/cell.h"

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    cell_write("fault: loading from address 0\n", 30);
    volatile uint64_t* p = (volatile uint64_t*)0;
    uint64_t           v = *p;
    cell_write("not reached\n", 12);
    cell_exit((int64_t)v);
}
