/* Working and committed views of range discard, including an overwrite and
 * abandonment on last close. Run on a disposable Garden store. */
#include "cell/cell.h"

#include <stdbool.h>

static uint8_t* snapshot(int64_t h, uint32_t count) {
    uint64_t va = cell_space_reserve(h, count);
    cell_assert(va && cell_space_snapshot_at(h, 0, count, va, NULL) == 0);
    return (void*)(uintptr_t)va;
}

/* Dirty in descending order across a word boundary and the last bit.
 * Both commits have to find the replacements after unmap. */
static void sparse_commit(int64_t store) {
    uint64_t id[2];
    int64_t  h = cell_space_create(store, SYS_SPACE_BLOCKS_MAX, 0, id);
    uint32_t last = SYS_SPACE_BLOCKS_MAX - 1;
    uint8_t* pair = cell_space_map(h, 63, 2);
    uint8_t* end = cell_space_map(h, last, 1);
    cell_assert(pair && end);
    end[0] = 3;
    pair[SYS_BLOCK_SIZE] = 2;
    pair[0] = 1;
    cell_space_unmap(h);
    cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
    pair = cell_space_map(h, 63, 2);
    end = cell_space_map(h, last, 1);
    cell_assert(pair && end && pair[0] == 1 && pair[SYS_BLOCK_SIZE] == 2 && end[0] == 3);
    struct sys_block_range ranges[] = { { 63, 2 }, { last, 1 } };
    cell_assert(cell_space_discard(h, ranges, 2) == 0);
    pair[SYS_BLOCK_SIZE + SYS_PAGE_SIZE] = 4;
    cell_space_unmap(h);
    cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0 && cell_space_close(h) == 0);
    h = cell_space_open(store, id);
    pair = cell_space_map(h, 63, 2);
    end = cell_space_map(h, last, 1);
    cell_assert(pair && end && !pair[0] && !pair[SYS_BLOCK_SIZE] && !end[0]);
    cell_assert(pair[SYS_BLOCK_SIZE + SYS_PAGE_SIZE] == 4 && cell_space_close(h) == 0);
}

void cell_main(const struct sys_boot_info* boot) {
    uint64_t id[2];
    int64_t  h = cell_space_create(boot->store, 4, 0, id);
    uint8_t* live = cell_space_map(h, 0, 4);
    cell_assert(live != NULL);
    for (uint32_t b = 0; b < 4; b++)
        live[b * SYS_BLOCK_SIZE + SYS_PAGE_SIZE] = (uint8_t)(b + 1);
    cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
    int64_t by_id = cell_space_open(0, id); /* only the replicator can open by id alone */
    if (by_id > 0) {
        cell_assert(cell_space_close(by_id) == 0);
        struct sys_block_range range = { 0, 1 };
        cell_assert(cell_space_discard(h, &range, 1) == SYS_E_RIGHTS && live[SYS_PAGE_SIZE] == 1);
        cell_write(
            "spacediscard: replicator refused\n", sizeof "spacediscard: replicator refused\n" - 1);
        return;
    }
    int64_t  before = cell_cap_clone(h, SYS_RIGHT_READ);
    uint8_t* old = snapshot(before, 4);
    live[SYS_BLOCK_SIZE + SYS_PAGE_SIZE] = 42;
    struct sys_block_range ranges[] = { { 0, 2 }, { 4, 1 } };
    cell_assert(cell_space_discard(h, ranges, 2) == SYS_E_INVALID);
    cell_assert(live[SYS_PAGE_SIZE] == 1 && live[SYS_BLOCK_SIZE + SYS_PAGE_SIZE] == 42);
    ranges[1].first = 3;
    cell_assert(cell_space_discard(before, ranges, 2) == SYS_E_RIGHTS);
    cell_assert(cell_space_discard(h, ranges, 2) == 0);
    cell_assert(cell_space_discard(h, ranges, 2) == 0);
    cell_assert(!live[SYS_PAGE_SIZE] && !live[SYS_BLOCK_SIZE + SYS_PAGE_SIZE]);
    int64_t extra = cell_cap_clone(h, SYS_RIGHT_READ);
    cell_assert(extra > 0 && cell_cap_drop(extra) == 0);
    cell_assert(!live[SYS_PAGE_SIZE]);
    int64_t  during = cell_cap_clone(h, SYS_RIGHT_READ);
    uint8_t* pinned = snapshot(during, 4);
    /* Overwrite block zero from its working zeros. Block three is still
     * mapped only by snapshots when COMMIT publishes its discard. */
    live[0] = 9;
    cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
    for (uint32_t b = 0; b < 4; b++) {
        uint64_t off = b * SYS_BLOCK_SIZE + SYS_PAGE_SIZE;
        cell_assert(old[off] == b + 1 && pinned[off] == b + 1);
        cell_assert(live[off] == (b == 2 ? 3 : 0));
    }
    cell_assert(cell_space_close(before) == 0 && cell_space_close(during) == 0);
    cell_assert(cell_space_close(h) == 0);
    h = cell_space_open(boot->store, id);
    live = cell_space_map(h, 0, 4);
    cell_assert(
        live && live[0] == 9 && !live[SYS_PAGE_SIZE] && !live[3 * SYS_BLOCK_SIZE + SYS_PAGE_SIZE]);
    ranges[0] = (struct sys_block_range){ 2, 1 };
    cell_assert(cell_space_discard(h, ranges, 1) == 0 && !live[2 * SYS_BLOCK_SIZE + SYS_PAGE_SIZE]);
    cell_assert(cell_space_close(h) == 0);
    h = cell_space_open(boot->store, id);
    live = cell_space_map(h, 2, 1);
    cell_assert(live && live[SYS_PAGE_SIZE] == 3);
    /* An unmapped discard also survives a read clone's drop. */
    cell_space_unmap(h);
    extra = cell_cap_clone(h, SYS_RIGHT_READ);
    cell_assert(extra > 0 && cell_space_discard(h, ranges, 1) == 0 && cell_cap_drop(extra) == 0);
    cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0 && cell_space_close(h) == 0);
    h = cell_space_open(boot->store, id);
    live = cell_space_map(h, 2, 1);
    cell_assert(live && !live[SYS_PAGE_SIZE]);
    cell_assert(cell_space_close(h) == 0);
    sparse_commit(boot->store);
    cell_write("spacediscard: ok\n", 17);
}
