/* A foreign first cell on a stopped disposable copy (tests/compiler/saved.py).
 * It changes one child of the first saved program's record, under a key that
 * still says what was saved, or finds that init's store has no record. */
#include "cell/cell.h"
#include "cell/init.h"
#include "lib/kv.h"

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    static uint8_t value[sizeof(struct sys_boot_slot)];
    uint8_t        kind = 'k', key[33]; /* SAVED_RECORD and S */
    struct kv*     db = cell_store();
    int64_t        t = kv_begin_write(db, 0);
    cell_assert(t >= 0);
    struct kv_cursor c;
    int64_t          r = kv_seek(db, t, &c, &kind, 1);
    if (r < 0 || c.key[0] != kind) {
        cell_assert(r == 0 || r == KV_E_NOTFOUND);
        cell_assert(kv_abort(db, t) >= 0);
        cell_write("no saved record\n", 16);
        return;
    }
    cell_assert(c.key_len == sizeof key && c.value_len == sizeof value);
    memcpy(key, c.key, sizeof key);
    memcpy(value, c.value, sizeof value);
    struct sys_boot_slot* h = (struct sys_boot_slot*)(void*)value;
    cell_assert(h->version == SYS_BOOT_SLOT_SELECTION && h->program_count > 1);
    for (uint32_t i = 0; i < sizeof h->approval; i++)
        cell_assert(!h->approval[i]); /* a save approves nothing */
    h->programs[1].binary[0] ^= 1;
    cell_assert(kv_put(db, t, key, sizeof key, value, sizeof value) == 0);
    cell_assert(kv_commit(db, t) >= 0);
    int64_t store = cell_store_handle();
    cell_assert(cell_commit(&store, 1, SYS_COMMIT_SYNC) > 0);
    cell_write("saved record changed\n", 21);
}
