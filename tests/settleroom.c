/* Fill a disposable 256 MiB source/cache test store, and give back the
 * block the fill ended in and the one before it: between one block and two
 * are then free above the store's reserve, so a settlement of more than
 * two blocks is refused. */
#include "cell/cell.h"

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    int64_t  h = cell_store_handle();
    uint8_t* first = cell_space_map(h, 0, 1);
    cell_assert(first != NULL);
    if (first[0]) {
        /* Release two more blocks without restarting either service. */
        struct sys_block_range room = { 1, 2 };
        cell_assert(
            cell_space_discard(h, &room, 1) == 0 && cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
        return;
    }
    cell_space_unmap(h);
    cell_assert(cell_space_grow(h, 127) == 128);
    uint8_t* data = cell_space_map(h, 0, 128);
    cell_assert(data != NULL);
    for (uint32_t b = 0; b < 128; b++) {
        memset(data + (uint64_t)b * SYS_BLOCK_SIZE, b + 1, SYS_BLOCK_SIZE);
        int64_t r = cell_commit(&h, 1, SYS_COMMIT_SYNC);
        if (r == SYS_E_FULL) {
            cell_assert(b >= 1);
            struct sys_block_range tail = { b - 1, 2 };
            cell_assert(cell_space_discard(h, &tail, 1) == 0);
            cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
            cell_write("settleroom: ready\n", sizeof "settleroom: ready\n" - 1);
            return;
        }
        cell_assert(r > 0);
    }
    cell_assert(0); /* the named disk was too large */
}
