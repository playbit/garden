/* A private record containing the exact bytes of an owned, replicable KV
 * tree. tests/blobs.py reboots and links this Garden to another journal. */
#include "cell/cell.h"

static struct kv  db;
static struct kvt tree;

static void print_id(const uint8_t id[16]) {
    char hex[33];
    for (uint32_t i = 0; i < 16; i++) {
        hex[2 * i] = "0123456789abcdef"[id[i] >> 4];
        hex[2 * i + 1] = "0123456789abcdef"[id[i] & 15];
    }
    hex[32] = '\n';
    cell_write(hex, sizeof hex);
}

static void make_tree(int64_t space, const uint64_t id[2], uint8_t key[32]) {
    uint64_t replica;
    cell_assert(space > 0 && cell_kv_open(space, &db) == 0);
    cell_space_tree_key(id, key, &replica);
    kvt_attach(&tree, &db);
    cell_assert(kvt_init(&tree, 0, key, replica, KVT_BRANCH_FACTOR) == 0);
    int64_t w = kvt_begin_write(&tree, 0, kvt_now_ms(cell_time()));
    cell_assert(
        w >= 0 && kvt_put(&tree, w, (const uint8_t*)"key", 3, (const uint8_t*)"value", 5) == 0);
    cell_assert(kvt_commit(&tree, w) >= 0 && cell_commit(&space, 1, SYS_COMMIT_SYNC) >= 0);
}

void cell_main(const struct sys_boot_info* boot) {
    uint8_t   key[32];
    uint64_t* changing = cell_root();
    if (changing) {
        /* Let the boot-time replicator take its first snapshot, then
         * change the ordinary raw bytes to a real tree under its watch. */
        uint64_t end = cell_time() + 1000000000;
        while (cell_time() < end) {}
        int64_t  handle = cell_space_open(cell_store_handle(), changing);
        uint8_t* p = cell_space_map(handle, 0, 1);
        cell_assert(p != NULL);
        memset(p, 0, 8);
        cell_space_unmap(handle);
        make_tree(handle, changing, key);
        for (;;)
            (void)cell_event_wait();
    }
    uint64_t mutable_id[2];
    changing = cell_palloc(sizeof mutable_id);
    cell_set_root(changing);
    int64_t pair[2] = {
        (int64_t)boot->heap, cell_space_create(cell_store_handle(), 1, 0, mutable_id)
    };
    cell_assert(pair[1] > 0);
    memcpy(changing, mutable_id, sizeof mutable_id);
    uint8_t* data = cell_space_map(pair[1], 0, 1);
    cell_assert(data != NULL);
    memcpy(data, "GRDNREC1", 8);
    cell_assert(cell_commit(pair, 2, SYS_COMMIT_SYNC) >= 0);
    cell_write("mutable child ", 14);
    print_id((const uint8_t*)changing);

    uint64_t owned[2];
    int64_t  space = cell_space_create(cell_store_handle(), 1, 0, owned);
    make_tree(space, owned, key);
    cell_assert(cell_record_stage(SYS_BLOCK_SIZE) == 0);
    cell_assert(cell_record_write(0, db.base, SYS_BLOCK_SIZE) == 0);
    cell_assert(cell_record_finish(key, sizeof key, SYS_COMMIT_SYNC) >= 0);
    struct kv*     index = cell_store();
    int64_t        r = kv_begin_read(index, 0);
    uint8_t        index_key[33] = { 0 };
    const uint8_t* entry;
    memcpy(index_key + 1, key, sizeof key);
    cell_assert(r >= 0);
    cell_assert(kv_get(index, r, index_key, sizeof index_key, &entry) == 24);
    cell_write("private child ", 14);
    print_id(entry);
    cell_assert(kv_end_read(index, r) == 0);
    cell_write("owned tree ", 11);
    print_id((const uint8_t*)owned);
}
