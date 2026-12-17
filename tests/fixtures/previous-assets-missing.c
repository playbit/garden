/* Fault injection on a disposable disk. Remove only the previous build's
 * retained public catalog, keeping every executable and header intact. */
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
    cell_assert(previous.program_count == 3);
    struct sys_boot_program* catalog = &previous.programs[2];
    cell_assert(!memcmp(catalog->code, catalog->binary, 32));
    uint8_t key[BINARY_KEY];
    binary_key(key, catalog->binary);
    cell_assert(!kv_del(db, w, key, sizeof key));
    cell_assert(kv_commit(db, w) >= 0);
    int64_t store = cell_store_handle();
    cell_assert(cell_commit(&store, 1, SYS_COMMIT_SYNC) > 0);
    cell_write("removed catalog\n", sizeof "removed catalog\n" - 1);
}
