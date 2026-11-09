/* cell/kv.c: the key-value store in a cell (docs/kv.md 5): lib/kv.c's
 * embedder. A store's space is mapped whole at a run of KV_BLOCKS_MAX slots
 * reserved for it, so that the mapping is contiguous and grows block by
 * block in place: kv_host_grow grows the space by a block and maps it at
 * the end of the run. kv_host_fail is one line and a fault record. One
 * cell maps a store, with WRITE (docs/kv.md decision 8); a mapping without
 * WRITE opens the store for reading. */
#include "cell/cell.h"

_Static_assert(KV_BLOCK_SIZE == SYS_BLOCK_SIZE, "a store's block is the space's");
_Static_assert(KV_BLOCKS_MAX <= SYS_SPACE_SLOTS, "a store's run of slots fits the slot region");
_Static_assert(KV_BLOCKS_MAX <= SYS_SPACE_BLOCKS_MAX, "a store fits a space");

/* sv writes SPACE_MAP's report here: it has to be in the cell's RAM. */
static struct sys_space_info kv_info;

/* The default store (cell/cell.h): its handle from the boot info at init,
 * the store itself opened at the first cell_store. */
static int64_t   store_handle;
static struct kv default_store;
static int       default_store_open;
static uint64_t  default_store_id[2]; /* the space's id, from the map's report */

void cell_store_init(int64_t handle) {
    cell_assert(handle > 0 && store_handle == 0);
    store_handle = handle;
}

struct kv* cell_store(void) {
    if (!default_store_open) {
        cell_assert(store_handle > 0); /* sv gives every cell one */
        cell_assert(
            cell_kv_open(store_handle, &default_store) == 0); /* refused: a bug on one side */
        default_store_id[0] = kv_info.id[0];                  /* block 0's report, of this open */
        default_store_id[1] = kv_info.id[1];
        default_store_open = 1;
    }
    return &default_store;
}

int64_t cell_store_handle(void) {
    cell_assert(store_handle > 0);
    return store_handle;
}

/* The tree's hash key and replica id from the store's space id, which sv
 * made random and unguessable (docs/kvt.md decision 12): SHA-256 of the
 * id under a salt for each, the replica id the hash's first word. */
void cell_store_tree_key(uint8_t hash_key[SHA256_SIZE], uint64_t* replica_id) {
    (void)cell_store(); /* the id comes with the open */
    uint8_t in[16 + 24];
    uint8_t out[SHA256_SIZE];
    memcpy(in, default_store_id, 16);
    memcpy(in + 16, "garden tree key", 15);
    sha256(in, 31, hash_key);
    memcpy(in + 16, "garden tree replica id", 22);
    sha256(in, 38, out);
    memcpy(replica_id, out, 8);
}

int64_t cell_kv_open(int64_t handle, struct kv* s) {
    uint64_t va = cell_space_reserve(handle, KV_BLOCKS_MAX);
    if (va == 0) {
        return SYS_E_FULL;
    }
    int64_t r = cell_space_map_at(handle, 0, 1, va, &kv_info); /* block 0's report: the size */
    if (r == 0 && kv_info.blocks > KV_BLOCKS_MAX) {
        r = SYS_E_INVALID; /* a space larger than a store may be */
    }
    if (r == 0 && kv_info.blocks > 1) {
        r = cell_space_map_at(handle, 1, kv_info.blocks - 1, va + SYS_BLOCK_SIZE, NULL);
    }
    if (r == 0) {
        uint32_t writable = (kv_info.rights & SYS_RIGHT_WRITE) != 0;
        r = kv_open(
            s, (void*)(uintptr_t)va, (uint32_t)kv_info.blocks, KV_BLOCKS_MAX, writable, handle);
    }
    if (r < 0) {
        cell_space_unmap(handle); /* the handle stays the caller's */
    }
    return r;
}

int64_t cell_kv_close(struct kv* s) {
    cell_assert(s->host > 0 && !s->writer.open && s->readers_open == 0);
    int64_t handle = s->host;
    s->base = NULL;
    s->blocks = 0;
    s->host = 0;
    return cell_space_close(handle);
}

int64_t kv_host_grow(struct kv* s) {
    int64_t n = cell_space_grow(s->host, 1);
    if (n < 0) {
        return n;
    }
    cell_assert((uint64_t)n == (uint64_t)s->blocks + 1); /* one cell maps a store */
    uint64_t va = (uint64_t)(uintptr_t)s->base + (uint64_t)s->blocks * SYS_BLOCK_SIZE;
    return cell_space_map_at(s->host, s->blocks, 1, va, NULL);
}

_Noreturn void kv_host_fail(const char* what) {
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write("kv: ", 4);
    cell_write(what, n);
    cell_write("\n", 1);
    cell_assert(0); /* the fault record names this site */
    for (;;) {
        __asm__ volatile("wfi");
    }
}
