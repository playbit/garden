/* A snapshot larger than the 2 GiB guest's huge pool. Keep committed
 * zeros and the first revision across two more synchronous commits. */
#include "cell/cell.h"

#define BLOCKS (SYS_BLOCK_POOL_LEAST / SYS_BLOCK_SIZE + 2)

static const volatile uint8_t* snapshot(int64_t handle) {
    uint64_t va = cell_space_reserve(handle, BLOCKS);
    cell_assert(va && cell_space_snapshot_at(handle, 0, BLOCKS, va, NULL) == 0);
    return (const volatile uint8_t*)(uintptr_t)va;
}

static void check(const volatile uint8_t* p, uint8_t revision) {
    for (uint64_t b = 0; b < BLOCKS; b++) {
        uint64_t i = b * SYS_BLOCK_SIZE;
        cell_assert(p[i] == revision && p[i + 1] == (revision ? (uint8_t)b : 0));
        cell_assert(!p[i + SYS_PAGE_SIZE]);
    }
}

void cell_main(const struct sys_boot_info* boot) {
    uint64_t id[2];
    int64_t  h = cell_space_create(boot->store, BLOCKS, 0, id);
    cell_assert(h > 0);
    volatile uint8_t* live = cell_space_map(h, 0, BLOCKS);
    cell_assert(live != NULL);
    int64_t before = cell_cap_clone(h, SYS_RIGHT_READ);
    int64_t after = cell_cap_clone(h, SYS_RIGHT_READ);
    cell_assert(before > 0 && after > 0);
    const volatile uint8_t* zero = snapshot(before);
    check(zero, 0);
    const volatile uint8_t* first = NULL;
    for (uint8_t revision = 1; revision <= 3; revision++) {
        for (uint64_t b = 0; b < BLOCKS; b++) {
            live[b * SYS_BLOCK_SIZE] = revision;
            live[b * SYS_BLOCK_SIZE + 1] = (uint8_t)b;
        }
        if (revision == 2)
            first = snapshot(after); /* still 1, with live edits already spilled */
        cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
    }
    check(first, 1);
    check(live, 3);
    check(zero, 0);
    cell_assert(cell_space_close(before) == 0 && cell_space_close(h) == 0);
    check(first, 1);
    cell_assert(cell_space_close(after) == 0);
    h = cell_space_open(boot->store, id);
    cell_assert(h > 0);
    check(snapshot(h), 3);
    cell_assert(cell_space_close(h) == 0);
    static const char ok[] = "pressure: ok, three commits and two snapshots larger than the pool\n";
    cell_write(ok, sizeof ok - 1);
}
