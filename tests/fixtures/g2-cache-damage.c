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

/* A byte flipped in the Space of the binary the row names, under the key
 * that every init reads and under a saved program's: the Space's id is at
 * byte 16 of the binary's entry (docs/store.md, "The binary cache"). The
 * handles of the Spaces, to commit, and how many. */
static uint32_t damage(struct kv* db, int64_t* spaces) {
    int64_t w = kv_begin_write(db, 0);
    cell_assert(w >= 0);
    uint8_t key[65];
    (void)compiled_row(db, w, key);
    struct build_metadata m;
    memcpy(&m, row + TAG, sizeof m);
    uint8_t  binary[33];
    uint64_t ids[2][2];
    uint32_t n = 0;
    memcpy(binary + 1, m.binary, 32);
    for (binary[0] = 'i'; binary[0] <= 'j'; binary[0]++) {
        const uint8_t* entry;
        if (kv_get(db, w, binary, sizeof binary, &entry) == 32)
            memcpy(ids[n++], entry + 16, sizeof *ids);
    }
    cell_assert(n > 0 && kv_abort(db, w) >= 0);
    for (uint32_t i = 0; i < n; i++) {
        spaces[i] = cell_space_open(cell_store_handle(), ids[i]);
        cell_assert(spaces[i] > 0);
        uint8_t* bytes = cell_space_map(spaces[i], 0, 1);
        cell_assert(bytes != NULL);
        bytes[0] ^= 1;
    }
    return n;
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    struct kv* db = cell_store();
    misplace(db);
    int64_t  handles[3] = { cell_store_handle() };
    uint32_t n = damage(db, handles + 1);
    cell_assert(cell_commit(handles, 1 + n, SYS_COMMIT_SYNC) > 0);
    cell_write("g2: damaged disposable rows\n", sizeof "g2: damaged disposable rows\n" - 1);
}
