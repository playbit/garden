/* tests/dirty: a program that stores and never commits (docs/project.md
 * 10, docs/m6.md decision 5). A space of 600 blocks, more than the huge
 * units of the pool of 2,048 MiB, is mapped and a byte stored in each,
 * none committed: each store loads its block and makes it dirty, the
 * first ones taking a shadow too, until its slot holds SYS_DIRTY_SHARE
 * huge units dirty, half that pool. The next store would hold one more
 * and has no result to return, so Bedrock ends the cell there with a line that
 * names the share, and the run goes on for the cells beside it, with the
 * other half of the pool. The writes go with the space, whose only capability went with the
 * cell. Run with incognito=1, beside a cell that goes on:
 *   ./run.sh incognito=1 _build/tests/dirty.bin _build/tests/hello.bin */
#include "cell/cell.h"

#define BLOCKS 600
#define SAY(s) cell_write(s, sizeof s - 1)

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    uint64_t id[2];
    int64_t  h = cell_space_create(cell_store_handle(), BLOCKS, 0, id);
    uint8_t* p = h > 0 ? cell_space_map(h, 0, BLOCKS) : NULL;
    if (p == NULL) {
        SAY("dirty: FAILED: a space of 600 blocks maps\n");
        cell_exit(1);
    }
    SAY("dirty: 600 blocks mapped; a byte stored in each, none committed\n");
    for (uint64_t b = 1; b < BLOCKS; b++) {
        p[b * SYS_BLOCK_SIZE] = 1;
        if (b % 128 == 0) {
            SAY("dirty: ");
            put_u64(b);
            SAY(" blocks dirty\n");
        }
    }
    SAY("dirty: FAILED: every store found a unit\n");
    cell_exit(1);
}
