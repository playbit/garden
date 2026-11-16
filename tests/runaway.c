/* tests/runaway: a program whose data stack runs away, and the share of
 * RAM that ends it (cell/sys.h, SYS_CELL_RAM_SIZE; struct sys_cell_start,
 * ram_share). One stack, a word stored in every page of it for ever. sv
 * refuses the unit that would take the slot's RAM past its share, the
 * cell says the stack and the byte, and ends with its fault record; the
 * run goes on. The share is an eighth of the machine, 220 MiB of 2,048,
 * unless the start named one:
 *   _build/garden boot offscreen=1 incognito=1 gateway=0 _build/apps/gateway.bin
 *   _build/garden load _build/tests/runaway.bin
 *   _build/garden load _build/tests/runaway.bin ram=512
 *   _build/garden console
 *   _build/garden halt
 * The first ends 222 MiB into its stack, `past its slot's share of
 * 220 MiB`, the second 513 MiB in, `of 512 MiB`: the first 4 MiB of a
 * cell's RAM, which hold the first megabytes of its pool, are outside a
 * share. Alone on a line, ./run.sh incognito=1 _build/tests/runaway.bin,
 * it ends where the first does, at the same byte. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

const uint32_t cell_stack_count = 1;

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    SAY("runaway: storing a word in every page of stack 0, for ever\n");
    volatile uint64_t* s = cell_stack_base(0);
    for (uint64_t page = 0;; page++) {
        s[page * (SYS_PAGE_SIZE / 8)] = page + 1;
    }
}
