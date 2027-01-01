/* On a 2 GiB guest, let a large read fill the block pool until the machine
 * has no room for another frame. Block 0 then needs a unit of its own kind,
 * and every snapshot pin and edit a little memory, which clean frames must
 * give back. The boot tested this only if its report at the end says there
 * was no room for a unit of the block pool. */
#include "cell/cell.h"

#define BLOCKS    500u /* four views of them fit a cell's 2,048 windows */
#define EDITS     200u
#define SNAPSHOTS 3u /* each pins every block, about 6 MiB of records */

#define SAY(s) cell_write(s, sizeof(s) - 1)

/* The rest of this cell's share, half the machine: promised, never touched. */
static void hold(void) {
    for (uint64_t size = SYS_U64(256) << 20; size >= SYS_BLOCK_SIZE; size /= 2) {
        while (cell_mem_create(size) > 0) {}
    }
}

static void check(const volatile uint8_t* p, uint32_t revision) {
    for (uint32_t b = 0; b < BLOCKS; b++)
        cell_assert(p[b * SYS_BLOCK_SIZE] == (b < EDITS ? revision : 0));
}

void cell_main(const struct sys_boot_info* boot) {
    uint64_t id[2];
    int64_t  h = cell_space_create(boot->store, BLOCKS, 0, id);
    cell_assert(h > 0 && cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
    volatile uint8_t* live = cell_space_map(h, 0, BLOCKS);
    int64_t           reader[SNAPSHOTS];
    uint64_t          view[SNAPSHOTS];
    cell_assert(live != NULL);
    for (uint32_t i = 0; i < SNAPSHOTS; i++) {
        reader[i] = cell_cap_clone(h, SYS_RIGHT_READ);
        cell_assert(reader[i] > 0);
        view[i] = cell_space_reserve(reader[i], BLOCKS);
        cell_assert(view[i] != 0);
    }
    hold();
    for (uint32_t b = 1; b < BLOCKS; b++)
        cell_assert(live[b * SYS_BLOCK_SIZE] == 0);
    SAY("poolroom: the pool is full\n");
    /* Block 0 has units of its own, none in use yet. */
    if (cell_space_prepare((const void*)live) != 0) {
        SAY("poolroom: FAILED: block 0 was refused\n");
        cell_exit(1);
    }
    check(live, 0);

    for (uint32_t i = 0; i < SNAPSHOTS; i++) {
        if (cell_space_snapshot_at(reader[i], 0, BLOCKS, view[i], NULL) != 0) {
            SAY("poolroom: FAILED: a snapshot was refused\n");
            cell_exit(1);
        }
        for (uint32_t b = 0; b < EDITS; b++) {
            if (cell_space_prepare((const void*)(live + b * SYS_BLOCK_SIZE)) != 0) {
                SAY("poolroom: FAILED: a write was refused\n");
                cell_exit(1);
            }
            live[b * SYS_BLOCK_SIZE] = (uint8_t)(i + 1);
        }
        cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
        check(live, i + 1);
    }
    for (uint32_t i = 0; i < SNAPSHOTS; i++)
        check((const volatile uint8_t*)(uintptr_t)view[i], i);
    SAY("poolroom: ok\n");
}
