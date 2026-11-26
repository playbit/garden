/* Run three times on one disposable store, with tests/stall alongside for
 * lock latency. A page, then one GiB of whole blocks, then the same GiB
 * written in half-block revisions so its blocks have page nodes. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof(s) - 1)

void cell_main(const struct sys_boot_info* boot) {
    uint64_t* pass = cell_root();
    if (!pass) {
        pass = cell_palloc(sizeof *pass);
        cell_set_root(pass);
        *pass = 0;
    }
    uint32_t mode = (uint32_t)(*pass % 3);
    uint32_t blocks = mode ? 512 : 1;
    uint64_t id[2];
    int64_t  h = cell_space_create(cell_store_handle(), blocks, 0, id);
    cell_assert(h > 0);
    for (uint32_t first = 0; first < blocks; first += 8) {
        uint32_t count = blocks == 1 ? 1 : 8;
        uint8_t* p = cell_space_map(h, first, count);
        cell_assert(p != NULL);
        for (uint32_t part = 0; part < (mode == 2 ? 2u : 1u); part++) {
            for (uint32_t i = 0; i < count; i++) {
                uint32_t pages = mode == 2 ? 256 : mode ? 512 : 1;
                for (uint32_t j = 0; j < pages; j++)
                    p[(uint64_t)i * SYS_BLOCK_SIZE + (part * pages + j) * SYS_PAGE_SIZE] = 42;
            }
            cell_assert(cell_commit(&h, 1, 0) > 0);
        }
        cell_space_unmap(h);
    }
    int64_t heap = (int64_t)boot->heap;
    (*pass)++;
    cell_assert(cell_commit_delete(&heap, 1, &h, 1, SYS_COMMIT_SYNC) > 0);
    SAY("reclaim: unlink durable\n");
    /* Allow the walk and its flushes to run before the guest powers off. */
    uint64_t end = cell_ticks() + 4 * cell_ticks_per_second();
    while (cell_ticks() < end)
        cell_assert(hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0) == 0);
    SAY("reclaim: ok\n");
}
