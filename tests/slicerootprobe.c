/* Companion to tests/sliceroots.py. Inspect slice_object's committed header,
 * then exercise malformed entry and object extents on the disposable store. */
#include "cell/cell.h"

static struct kvt tree;

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    kvt_attach(&tree, cell_store());
    int64_t          r = kv_begin_read(tree.s, 0);
    struct kvt_entry e;
    cell_assert(r >= 0 && kvt_get(&tree, r, (const uint8_t*)"rows", 4, &e) >= 0);
    cell_assert(e.value_len >= 56 && e.value[1] == 1);
    uint64_t id[2];
    memcpy(id, e.value + e.value_len - sizeof id, sizeof id);
    int64_t h = cell_space_open(cell_store_handle(), id);
    cell_assert(h >= 0);
    uint8_t* header = cell_space_map(h, 0, 1);
    cell_assert(header && header[1] == 2);
    uint64_t dead;
    memcpy(&dead, header + 56, sizeof dead);
    if (dead == 0) {
        /* The upgraded row has two long strings. Point its note into its
         * name while preserving both lengths and the stored dead count. */
        uint32_t off;
        memcpy(&off, header + 4, sizeof off);
        cell_assert(off <= SYS_BLOCK_SIZE - 8 - 48);
        uint8_t* row = header + off + 8;
        cell_assert(row[15] == 0x40 && row[47] == 0x40);
        uint64_t name;
        memcpy(&name, row, sizeof name);
        cell_assert(name >= 32);
        uint64_t note = name - 32;
        memcpy(row + 32, &note, sizeof note);
        cell_assert(kv_end_read(tree.s, r) == 0);
        cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
        cell_assert(cell_space_close(h) == 0);
        cell_write("overlapping string extents\n", sizeof "overlapping string extents\n" - 1);
        return;
    }
    cell_assert(dead == 40);
    cell_write("40 dead element bytes\n", sizeof "40 dead element bytes\n" - 1);
    cell_assert(cell_space_close(h) == 0);

    cell_assert(kvt_get(&tree, r, (const uint8_t*)"user", 4, &e) >= 0);
    uint8_t  entry[256];
    uint32_t n = e.value_len;
    cell_assert(n >= 40 && n <= sizeof entry && e.value[1] == 0);
    memcpy(entry, e.value, n);
    cell_assert(kv_end_read(tree.s, r) == 0);
    uint32_t s = entry[2] | (uint32_t)entry[3] << 8;
    uint32_t at = 40 + ((s + 7) & ~7u);
    cell_assert(at + 16 <= n && entry[at + 15] == 0x40);
    memset(entry + at, 0, 8); /* long slice now points to its own header */
    int64_t w = kvt_begin_write(&tree, 0, kvt_now_ms(cell_time()));
    cell_assert(w == KV_WRITER);
    cell_assert(kvt_put(&tree, w, (const uint8_t*)"user", 4, entry, n) == 0);
    cell_assert(kvt_commit(&tree, w) > 0);
    h = cell_store_handle();
    cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
}
