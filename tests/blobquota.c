/* Share the same dirty-unit budget between a stage and ordinary owned
 * spaces. Both a refused append and a refused publication leave this cell
 * able to make another verified record. */
#include "cell/cell.h"

static uint8_t value[800000];

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    int64_t first = cell_record_stage(1);
    if (first == SYS_E_BUSY) {
        cell_write("old boot fallback kept\n", sizeof "old boot fallback kept\n" - 1);
        return;
    }
    cell_assert(first == 0 && cell_record_finish(NULL, 0, 0) == 0);
    uint64_t id[2];
    uint8_t  byte = 123, key[32] = { 7 };
    int64_t  pressure = cell_space_create(cell_store_handle(), 3, 0, id);
    uint8_t* raw = cell_space_map(pressure, 0, 3);
    cell_assert(raw != NULL);
    raw[SYS_BLOCK_SIZE] = raw[2 * SYS_BLOCK_SIZE] = 1;
    int64_t bytes = KV_BLOCKS_MAX * SYS_BLOCK_SIZE;
    cell_assert(cell_record_stage(bytes) == 0);
    int64_t r = 0;
    for (uint32_t i = 1; i < KV_BLOCKS_MAX && !r; i++)
        r = cell_record_write((int64_t)(i * SYS_BLOCK_SIZE), &byte, 1);
    cell_assert(r == SYS_E_FULL);
    cell_assert(cell_record_finish(NULL, 0, 0) == 0 && cell_space_close(pressure) == 0);

    /* Move the index's COW allocator past block zero, then hold every
     * huge dirty unit before inserting another small inline index entry. */
    struct kv* db = cell_store();
    for (uint8_t i = 0; i < 4; i++) {
        int64_t w = kv_begin_write(db, 0);
        cell_assert(w >= 0 && kv_put(db, w, &i, 1, value, sizeof value) == 0);
        cell_assert(kv_commit(db, w) >= 0);
    }
    int64_t store = cell_store_handle();
    cell_assert(cell_commit(&store, 1, SYS_COMMIT_SYNC) >= 0 && db->blocks > 1);
    cell_assert(cell_record_stage(1) == 0 && cell_record_write(0, &byte, 1) == 0);
    /* Each individual space is capped at KV_BLOCKS_MAX dirty blocks. */
    pressure = cell_space_create(store, SYS_DIRTY_SHARE + 1, 0, id);
    raw = cell_space_map(pressure, 0, SYS_DIRTY_SHARE + 1);
    cell_assert(raw != NULL);
    for (uint32_t i = 1; i <= SYS_DIRTY_SHARE; i++)
        cell_assert(cell_space_prepare(raw + i * SYS_BLOCK_SIZE) == 0);
    cell_assert(cell_record_finish(key, sizeof key, SYS_COMMIT_SYNC) == SYS_E_FULL);
    cell_assert(cell_space_close(pressure) == 0);
    cell_assert(cell_record_stage(1) == 0 && cell_record_write(0, &byte, 1) == 0);
    cell_assert(cell_record_finish(key, sizeof key, SYS_COMMIT_SYNC) >= 0);
    byte = 0;
    cell_assert(cell_record_read(key, sizeof key, 0, &byte, 1) == 1 && byte == 123);
    /* An ordinary flat record can already occupy the journal locator key.
     * Initializing its directory preserves that record. Aborting later
     * edits does not consume any more archive KV pages or transactions. */
    uint8_t locator[32] = "GRDNDRF1";
    cell_assert(cell_record_stage(1) == 0 && cell_record_write(0, &byte, 1) == 0);
    cell_assert(cell_record_finish(locator, sizeof locator, SYS_COMMIT_SYNC) >= 0);
    cell_assert(cell_record_edit(0, 64, &byte, 1) == 0 && cell_record_adopt(0, 0) == 0);
    struct kv_stat before, after;
    kv_stat(db, &before);
    for (int i = 0; i < 24; i++) {
        cell_assert(cell_record_edit(i % 2, 64, &byte, 1) == 0);
        cell_assert(cell_record_adopt(i % 2, 0) == 0);
    }
    kv_stat(db, &after);
    cell_assert(before.txn == after.txn && before.frontier == after.frontier);
    byte = 0;
    cell_assert(cell_record_read(locator, sizeof locator, 0, &byte, 1) == 1 && byte == 123);
    cell_write(
        "dirty quota refused append and seal, owner recovered\n",
        sizeof "dirty quota refused append and seal, owner recovered\n" - 1);
}
