/* On a 256 MiB disk, exhaust reservations before an append and a seal.
 * Release the other Space and retry the same stage after each refusal. */
#include "tests/store_pressure.h"

static uint8_t value[800000];

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    int64_t first = cell_record_stage(1);
    if (first == SYS_E_BUSY) {
        cell_write("old boot fallback kept\n", sizeof "old boot fallback kept\n" - 1);
        return;
    }
    cell_assert(first == 0 && cell_record_finish(NULL, 0, 0) == 0);
    uint8_t byte = 123, key[32] = { 7 };
    cell_assert(!cell_record_stage(1));
    int64_t pressure = store_pressure(128, NULL);
    cell_assert(cell_record_write(0, &byte, 1) == SYS_E_DISK_FULL);
    cell_assert(!cell_space_close(pressure));
    cell_assert(!cell_record_write(0, &byte, 1));
    cell_assert(!cell_record_finish(NULL, 0, 0) && cell_record_retry(0) == 1);

    struct kv* db = cell_store();
    for (uint8_t i = 0; i < 4; i++) {
        int64_t w = kv_begin_write(db, 0);
        cell_assert(w >= 0 && kv_put(db, w, &i, 1, value, sizeof value) == 0);
        cell_assert(kv_commit(db, w) >= 0);
    }
    int64_t store = cell_store_handle();
    cell_assert(cell_commit(&store, 1, SYS_COMMIT_SYNC) >= 0 && db->blocks > 1);
    cell_assert(cell_record_stage(1) == 0 && cell_record_write(0, &byte, 1) == 0);
    pressure = store_pressure(128, NULL);
    cell_assert(cell_record_finish(key, sizeof key, SYS_COMMIT_SYNC) == SYS_E_DISK_FULL);
    cell_assert(!cell_space_close(pressure) && cell_record_retry(0) == 1);
    cell_assert(cell_record_finish(key, sizeof key, SYS_COMMIT_SYNC) >= 0);
    byte = 0;
    cell_assert(cell_record_read(key, sizeof key, 0, &byte, 1) == 1 && byte == 123);
    /* A queued record of this cell's own store waits like a mounted one's. */
    key[0] = 8;
    cell_assert(cell_record_stage(1) == 0 && cell_record_write(0, &byte, 1) == 0);
    int64_t queued = cell_record_finish(key, sizeof key, 0);
    cell_assert(queued > 0 && cell_record_finish(NULL, 0, SYS_COMMIT_SYNC) >= queued);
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
        "disk full at append and seal, retries verified\n",
        sizeof "disk full at append and seal, retries verified\n" - 1);
}
