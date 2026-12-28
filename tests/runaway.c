/* tests/runaway: a program whose data stack runs away, and the share of
 * RAM that ends it (cell/sys.h, SYS_CELL_RAM_SIZE; struct sys_cell_spawn,
 * ram_share). One stack, a word stored in every page of it for ever. Bedrock
 * refuses backing RAM or a stack alias when its charge exceeds the share. The
 * cell says the stack and the byte, and ends with its fault record; the
 * run goes on. The share is init's half of the machine, about 880 MiB of
 * 2,048, unless the start named one:
 *   _build/garden boot offscreen=1 incognito=1 gateway=0 _build/apps/gateway.g.bin
 *   _build/garden load _build/tests/runaway.bin
 *   _build/garden load _build/tests/runaway.bin ram=1536
 *   _build/garden console
 *   _build/garden halt
 * Every MiB mapped costs about 130 KiB of the share for its mapping, plus
 * the RAM it uses past the initial 2 MiB. The second start gets farther before
 * its cell ends. */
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
