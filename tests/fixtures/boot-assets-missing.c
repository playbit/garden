/* Remove just the retained catalog on a stopped disposable copy.
 * C has a previous receipt. The G fixture has only its confirmed slot. */
#define cell_main normal_init
#include "apps/init.c"
#undef cell_main

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = (int64_t)boot->boot_cap;
    cell_msg_recv(boot_cap, SYS_CQ_ENTRIES);
    read_boot();
    cell_assert(slots_map() != NULL);
    struct sys_boot_slot previous;
    int64_t              r = previous_read(bank, &previous);
    cell_assert(r == 0 || r == KV_E_NOTFOUND);
    const struct sys_boot_slot* target = r ? slot_at(SYS_BOOT_SLOT_GOOD) : &previous;
    cell_assert(target->program_count == 3 && target->has_catalog);
    const struct sys_boot_program* leaf = &target->programs[2];
    cell_assert(!memcmp(leaf->code, leaf->binary, 32));
    struct kv* db = cell_store();
    int64_t    w = kv_begin_write(db, 0);
    cell_assert(w >= 0);
    uint8_t key[BINARY_KEY];
    binary_key(key, leaf->binary);
    cell_assert(!kv_del(db, w, key, sizeof key));
    cell_assert(kv_commit(db, w) >= 0);
    int64_t store = cell_store_handle();
    cell_assert(cell_commit(&store, 1, SYS_COMMIT_SYNC) > 0);
    cell_write("removed catalog\n", sizeof "removed catalog\n" - 1);
}
