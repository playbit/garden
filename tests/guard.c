/* tests/guard: the deliberate touch of a stack's guard (docs/stacks.md 1, 4).
 * One stack declared; the cell writes its first byte and its last, 2 GiB
 * up, in the second of its two level-2 tables, which pages each in, then
 * writes the byte after that, in the guard that no table maps: a
 * translation fault at level 1, which the page-in refuses, so the cell
 * ends with a fault record whose FAR is the guard address, and the run
 * ends. A fault test like tests/fault. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

const uint32_t cell_stack_count = 1;

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    volatile uint8_t* s = cell_stack_base(0);
    s[0] = 1;
    s[SYS_DATA_STACK_SIZE - 1] = 3;
    if (s[0] != 1 || s[SYS_DATA_STACK_SIZE - 1] != 3) {
        SAY("guard: FAILED: the stack's first and last bytes do not read back\n");
        cell_exit(1);
    }
    SAY("guard: stack 0's first byte and its last, 2 GiB up; now writing to the guard above it\n");
    s[SYS_DATA_STACK_SIZE] = 2;
    SAY("guard: not reached\n");
    cell_exit(1);
}
