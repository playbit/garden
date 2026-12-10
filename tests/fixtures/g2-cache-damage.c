/* Run as a bare cell on the acceptance test's stopped, disposable disk.
 * Use the normal store writer so storage integrity remains valid while a
 * compiled row has a misplaced authenticated binding and the binary it
 * names has a damaged byte. */
#include "cell/cell.h"
#include "cell/build_cache.h"
#include "lib/kv.h"

/* A compiled row: a tag of 32 bytes, the metadata and the counted edges
 * (apps/init_build.h). */
#define TAG 32
static uint8_t row[TAG + sizeof(struct build_metadata) + sizeof(((struct build_result*)0)->edges)];

/* The compiled row of the program pinned as g2-corrupt-bytes into row, in
 * write transaction w: its key into key, and its length. */
static uint32_t compiled_row(struct kv* db, int64_t w, uint8_t key[65]) {
    static const uint8_t pin[] = "pg2-corrupt-bytes";
    const uint8_t*       hash;
    cell_assert(kv_get(db, w, pin, sizeof pin - 1, &hash) == 32);
    key[0] = 'i';
    memcpy(key + 1, hash, 32);
    struct kv_cursor c;
    cell_assert(!kv_seek(db, w, &c, key, 33) && c.key_len == 65);
    cell_assert(!memcmp(key, c.key, 33));
    cell_assert(c.value_len >= TAG + sizeof(struct build_metadata) && c.value_len <= sizeof row);
    memcpy(key, c.key, 65);
    memcpy(row, c.value, c.value_len);
    return c.value_len;
}

/* The row, valid, under another program's key. */
static void misplace(struct kv* db) {
    int64_t w = kv_begin_write(db, 0);
    cell_assert(w >= 0);
    uint8_t  key[65];
    uint32_t size = compiled_row(db, w, key);
    memset(key + 1, 0xda, 32);
    cell_assert(!kv_put(db, w, key, sizeof key, row, size));
    cell_assert(kv_commit(db, w) >= 0);
}

/* A byte flipped in the Space of the binary the row names: the Space's id
 * is at byte 16 of the binary's entry (docs/store.md, "The binary cache").
 * The handle of the Space, to commit. */
static int64_t damage(struct kv* db) {
    int64_t w = kv_begin_write(db, 0);
    cell_assert(w >= 0);
    uint8_t key[65];
    (void)compiled_row(db, w, key);
    struct build_metadata m;
    memcpy(&m, row + TAG, sizeof m);
    uint8_t binary[33] = { 'i' };
    memcpy(binary + 1, m.binary, 32);
    const uint8_t* entry;
    cell_assert(kv_get(db, w, binary, sizeof binary, &entry) == 32);
    uint64_t id[2];
    memcpy(id, entry + 16, sizeof id);
    cell_assert(kv_abort(db, w) >= 0);
    int64_t space = cell_space_open(cell_store_handle(), id);
    cell_assert(space > 0);
    uint8_t* bytes = cell_space_map(space, 0, 1);
    cell_assert(bytes != NULL);
    bytes[0] ^= 1;
    return space;
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    struct kv* db = cell_store();
    misplace(db);
    int64_t handles[2] = { cell_store_handle(), damage(db) };
    cell_assert(cell_commit(handles, 2, SYS_COMMIT_SYNC) > 0);
    cell_write("g2: damaged disposable rows\n", sizeof "g2: damaged disposable rows\n" - 1);
}
