/* Fill a disposable 256 MiB source/cache test store. On the first
 * refused grant, release the previous block so that the source owner
 * can start a large edit but cannot finish it. */
#include "cell/cell.h"

void cell_main(const struct sys_boot_info* boot) {
    int64_t  h = cell_store_handle();
    uint8_t* first = cell_space_map(h, 0, 1);
    cell_assert(first != NULL);
    if (first[0]) {
        /* The refused Source edit must have returned the grant before
         * we free any more storage, even with Source still running. */
        cell_assert(cell_space_prepare(first) == 0);
        cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
        /* Release two more blocks without restarting either service. */
        struct sys_block_range room = { 1, 2 };
        cell_assert(
            cell_space_discard(h, &room, 1) == 0 && cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
        return;
    }
    /* The second start releases storage. Persist its heap header now
     * so that it needs no new writable grant to reach DISCARD. */
    cell_assert(cell_commit(&cell_heap, 1, SYS_COMMIT_SYNC) > 0);
    cell_space_unmap(h);
    cell_assert(cell_space_grow(h, 127) == 128);
    uint8_t* data = cell_space_map(h, 0, 128);
    cell_assert(data != NULL);
    for (uint32_t b = 0; b < 128; b++) {
        uint8_t* block = data + (uint64_t)b * SYS_BLOCK_SIZE;
        int64_t  r = cell_space_prepare(block);
        if (r == SYS_E_FULL) {
            cell_assert(b >= 1);
            /* The boot pair runs before init's first cache lookup.
             * Leave the disk full until the next boot. */
            if (boot->boot_cap) {
                cell_write("settleroom: full\n", sizeof "settleroom: full\n" - 1);
                return;
            }
            struct sys_block_range tail = { b - 1, 1 };
            cell_assert(cell_space_discard(h, &tail, 1) == 0);
            cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
            cell_write("settleroom: ready\n", sizeof "settleroom: ready\n" - 1);
            return;
        }
        cell_assert(r == 0);
        memset(block, b + 1, SYS_BLOCK_SIZE);
        cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
    }
    cell_assert(0); /* the named disk was too large */
}
