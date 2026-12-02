/* Run as a bare cell on the acceptance test's stopped, disposable disk.
 * Use the normal store writer so storage integrity remains valid while the
 * compiled entry has a damaged payload or a misplaced authenticated binding. */
#include "cell/cell.h"
#include "lib/kv.h"

static uint8_t row[KV_VALUE_MAX];

static void damage(struct kv* db, int payload) {
    int64_t w = kv_begin_write(db, 0);
    cell_assert(w >= 0);
    static const uint8_t pin[] = "pg2-corrupt-bytes";
    const uint8_t*       hash;
    cell_assert(kv_get(db, w, pin, sizeof pin - 1, &hash) == 32);
    uint8_t key[65] = { 'i' };
    memcpy(key + 1, hash, 32);
    struct kv_cursor c;
    cell_assert(!kv_seek(db, w, &c, key, 33) && c.key_len == sizeof key);
    cell_assert(!memcmp(key, c.key, 33) && c.value_len > 108 && c.value_len <= sizeof row);
    memcpy(key, c.key, sizeof key);
    memcpy(row, c.value, c.value_len);
    uint32_t size = c.value_len;
    if (payload)
        row[size - 1] ^= 1;
    else
        memset(key + 1, 0xda, 32); /* valid value, another lookup key */
    cell_assert(!kv_put(db, w, key, sizeof key, row, size));
    cell_assert(kv_commit(db, w) >= 0);
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    struct kv* db = cell_store();
    damage(db, 0);
    damage(db, 1);
    int64_t store = cell_store_handle();
    cell_assert(cell_commit(&store, 1, SYS_COMMIT_SYNC) > 0);
    cell_write("g2: damaged disposable rows\n", sizeof "g2: damaged disposable rows\n" - 1);
}
