/* tests/dirty: a first access that finds no unit of the block pool
 * (docs/project.md 10). A space of 600 blocks is mapped and a byte stored
 * in each, none committed: each store loads its block and makes it dirty,
 * the first ones taking a shadow too, until every huge unit of the pool
 * holds writes not yet committed and none can be evicted. The next store
 * has no unit to load its block into and no result to return, so sv ends
 * the cell there with a line that says why, and the run goes on for the
 * cells beside it. The writes stay with their blocks, uncommitted, for
 * the rest of the run. Run with incognito=1, beside a cell that goes on:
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
    int64_t  h = cell_space_create(BLOCKS, 0, id);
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
