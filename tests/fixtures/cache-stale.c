/* Seed a full sweep batch of stale rows before any real binary hash
 * on the disposable disk in binary-cache.py. */
#include "cell/cell.h"

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    struct kv* s = cell_store();
    int64_t    w = kv_begin_write(s, 0);
    cell_assert(w >= 0);
    uint8_t key[33] = { 'i' };
    /* Version, flags, size and a Space id no longer held by this cache. */
    uint64_t entry[4] = { 3, 1, 0, 0 };
    for (uint32_t i = 1; i <= SYS_TX_DELETES_MAX; i++) {
        key[32] = (uint8_t)i;
        entry[2] = i;
        cell_assert(!kv_put(s, w, key, sizeof key, (const uint8_t*)entry, sizeof entry));
    }
    cell_assert(kv_commit(s, w) >= 0);
    int64_t h = cell_store_handle();
    cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
}
