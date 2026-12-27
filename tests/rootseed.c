/* tests/rootseed: put persistent roots of the G program that shares this
 * binary's path into forms that no current program writes
 * (tests/compiler/discard.py). Of the roots present, "first" gets an entry
 * of version 1, "aged" an object of version 1, "gone" the id of an object
 * that is not on this machine, and "hurt" a schema hash that is wrong. */
#include "cell/cell.h"

enum { ENTRY_HEAD = 40, ENTRY_MAX = 4096 };

static struct kvt tree;
static uint8_t    value[ENTRY_MAX];

static void seed(const char* key, uint32_t len, int64_t w, int64_t* spaces, uint64_t* count) {
    struct kvt_entry e;
    int64_t          got = kvt_get(&tree, w, (const uint8_t*)key, len, &e);
    if (got == KV_E_NOTFOUND)
        return;
    cell_assert(got >= 0 && e.value_len >= ENTRY_HEAD && e.value_len <= ENTRY_MAX);
    uint32_t n = e.value_len;
    memcpy(value, e.value, n);
    if (key[0] == 'f') {
        value[0] = 1;
    } else if (key[0] == 'h') {
        value[8] ^= 1;
    } else if (key[0] == 'g') {
        value[n - 1] ^= 1;
    } else {
        uint64_t id[2];
        memcpy(id, value + n - sizeof id, sizeof id);
        int64_t h = cell_space_open(cell_store_handle(), id);
        cell_assert(h > 0);
        struct sys_space_info info;
        uint64_t              va = cell_space_reserve(h, 1);
        cell_assert(va && cell_space_map_at(h, 0, 1, va, &info) >= 0);
        *(uint8_t*)(uintptr_t)va = 1;
        spaces[(*count)++] = h;
    }
    cell_assert(kvt_put(&tree, w, (const uint8_t*)key, len, value, n) == 0);
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    kvt_attach(&tree, cell_store());
    int64_t w = kvt_begin_write(&tree, 0, kvt_now_ms(cell_time()));
    cell_assert(w == KV_WRITER);
    int64_t  spaces[2] = { cell_store_handle() };
    uint64_t count = 1;
    seed("first", 5, w, spaces, &count);
    seed("aged", 4, w, spaces, &count);
    seed("gone", 4, w, spaces, &count);
    seed("hurt", 4, w, spaces, &count);
    cell_assert(kvt_commit(&tree, w) > 0);
    cell_assert(cell_commit(spaces, count, SYS_COMMIT_SYNC) > 0);
}
