/* Only on a stopped disposable copy. Remove the previous root executable
 * from the index without touching the receipt, pins or any slot. */
#include "cell/binary_cache.h"
#include "lib/kv.h"

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    struct kv* db = cell_store();
    int64_t    w = kv_begin_write(db, 0);
    cell_assert(w >= 0);
    struct kv_cursor c;
    uint8_t          prefix = 'r';
    cell_assert(!kv_seek(db, w, &c, &prefix, 1) && c.key[0] == prefix);
    struct sys_boot_slot previous;
    cell_assert(c.value_len == sizeof previous);
    memcpy(&previous, c.value, sizeof previous);
    uint8_t key[BINARY_KEY];
    binary_key(key, previous.programs[0].binary);
    cell_assert(!kv_del(db, w, key, sizeof key));
    cell_assert(kv_commit(db, w) >= 0);
    int64_t store = cell_store_handle();
    cell_assert(cell_commit(&store, 1, SYS_COMMIT_SYNC) > 0);
    cell_write("removed executable\n", sizeof "removed executable\n" - 1);
}
