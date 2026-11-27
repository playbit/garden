/* On the 256 MiB kvreclaim disk, fill another object. Leave room for a two-block
 * commit. A refused seven-block write can roll back and retry there. */
#include "cell/cell.h"

#define INITIAL_BLOCKS 115
#define BLOCKS         118
#define LAST_PAGES     95

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    int64_t               h = cell_store_handle();
    struct sys_space_info info;
    uint64_t              va = cell_space_reserve(h, BLOCKS);
    cell_assert(va && cell_space_map_at(h, 0, 1, va, &info) == 0);
    int fresh = info.blocks == 1;
    if (fresh)
        cell_assert(cell_space_grow(h, BLOCKS - 1) == BLOCKS);
    cell_assert(fresh || info.blocks == BLOCKS);
    cell_assert(cell_space_map_at(h, 1, BLOCKS - 1, va + SYS_BLOCK_SIZE, NULL) == 0);
    uint8_t* data = (uint8_t*)(uintptr_t)va;
    if (fresh) {
        for (uint32_t b = 0; b < INITIAL_BLOCKS; b++) {
            memset(data + (uint64_t)b * SYS_BLOCK_SIZE, b + 1, SYS_BLOCK_SIZE);
            cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
        }
        for (uint32_t b = 0; b < 7; b++)
            data[(uint64_t)b * SYS_BLOCK_SIZE] = 0;
        cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) == SYS_E_FULL);
        for (uint32_t b = 1; b < 6; b++)
            data[(uint64_t)b * SYS_BLOCK_SIZE] = (uint8_t)(b + 1);
        int64_t gen = cell_commit(&h, 1, SYS_COMMIT_SYNC);
        cell_assert(gen > 0);
        /* The whole dirty set can also be equal. It still earns a generation. */
        for (uint32_t b = 0; b < 7; b++)
            data[(uint64_t)b * SYS_BLOCK_SIZE + 1] = (uint8_t)(b + 1);
        cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > gen);
        /* Leave room for the KV table's two nonzero block writes, with
         * one common parent. Charging an ancestor per clear does not fit. */
        for (uint32_t b = INITIAL_BLOCKS; b < BLOCKS; b++) {
            uint32_t bytes = b == BLOCKS - 1 ? LAST_PAGES * SYS_PAGE_SIZE : SYS_BLOCK_SIZE;
            memset(data + (uint64_t)b * SYS_BLOCK_SIZE, b + 1, bytes);
            cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
        }
    }
    for (uint32_t b = 0; b < BLOCKS; b++) {
        const uint8_t* block = data + (uint64_t)b * SYS_BLOCK_SIZE;
        cell_assert(block[0] == (b == 0 || b == 6 ? 0 : b + 1));
        cell_assert(block[1] == b + 1);
        cell_assert(block[SYS_BLOCK_SIZE - 1] == (b == BLOCKS - 1 ? 0 : b + 1));
    }
    cell_write("commitroom: ok\n", sizeof "commitroom: ok\n" - 1);
}
