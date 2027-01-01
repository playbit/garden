#include "cell/binary_cache.h"
#include "cell/boot_selection.h"
#include "cell/kv_internal.h"
#include "cell/system_assets.h"

/* Check a committed block at a time, so an unreadable block returns
 * an error. Hash the very bytes copied to mem or dst. Only the managed
 * cache owner decides whether to retire a corrupt entry. */
int64_t cell_binary_read(
    const struct binary_entry* e, const uint8_t hash[SHA256_SIZE], int64_t mem, uint8_t* dst) {
    int64_t h = cell_space_open(cell_store_handle(), e->space);
    if (h < 0) {
        return h == SYS_E_INVALID ? KV_E_CORRUPT : h;
    }
    uint64_t      blocks = (e->size - 1) / SYS_BLOCK_SIZE + 1;
    struct sha256 sum;
    int64_t       r = 0;
    sha256_init(&sum);
    for (uint64_t b = 0; b < blocks && r == 0; b++) { /* Bound: INIT_BINARY_MAX */
        struct sys_space_info info;
        uint64_t              va = cell_space_reserve(h, 1);
        uint64_t              from = b * SYS_BLOCK_SIZE;
        uint64_t end = e->size - from < SYS_BLOCK_SIZE ? e->size : from + SYS_BLOCK_SIZE;
        r = va == 0 ? SYS_E_FULL : cell_space_snapshot_at(h, b, 1, va, &info);
        if (r == 0 && info.blocks != blocks) {
            r = KV_E_CORRUPT;
        }
        for (uint64_t at = from; r == 0 && at < end; at += SYS_MEM_COPY_MAX) {
            uint64_t n = end - at < SYS_MEM_COPY_MAX ? end - at : SYS_MEM_COPY_MAX;
            uint8_t* bytes = (uint8_t*)(uintptr_t)va + (at - from);
            sha256_update(&sum, bytes, n);
            if (mem)
                cell_assert(cell_mem_copy(mem, (int64_t)at, bytes, (int64_t)n, SYS_RIGHT_WRITE));
            if (dst)
                memcpy(dst + at, bytes, n);
        }
        cell_space_unmap(h);
    }
    cell_assert(cell_space_close(h) == 0);
    uint8_t got[SHA256_SIZE];
    sha256_final(&sum, got);
    if (r == SYS_E_IO || (r == 0 && memcmp(got, hash, SHA256_SIZE) != 0)) {
        r = KV_E_CORRUPT;
    }
    return r;
}

/* The private Space inherits the store's rights. Read only committed
 * snapshots, without a writable KV view, cache edits or build resolver. */
static int64_t cached_bytes(const uint8_t hash[SHA256_SIZE], uint64_t limit, int64_t* size) {
    uint8_t key[BINARY_KEY], row[sizeof(struct binary_entry)];
    cache_key(key, SAVED_ENTRY, hash);
    int64_t r = cell_kv_get_inline_snapshot(cell_store_handle(), key, sizeof key, row, sizeof row);
    if (r == KV_E_NOTFOUND) {
        binary_key(key, hash);
        r = cell_kv_get_inline_snapshot(cell_store_handle(), key, sizeof key, row, sizeof row);
    }
    if (r < 0)
        return r;
    struct binary_entry e;
    r = entry_read(row, sizeof row, &e);
    if (r < 0)
        return r;
    if (e.size > limit)
        return SYS_E_BOUNDS;
    uint64_t bytes = (e.size + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1);
    int64_t  writer = cell_mem_create(bytes);
    if (writer < 0)
        return writer;
    r = cell_binary_read(&e, hash, writer, NULL);
    int64_t frozen = r < 0 ? r : cell_cap_clone(writer, SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE);
    cell_assert(cell_cap_drop(writer) == 0);
    if (frozen > 0)
        *size = (int64_t)e.size;
    return frozen;
}

int64_t cell_cached_program(const uint8_t hash[SHA256_SIZE], int64_t* size) {
    return cached_bytes(hash, SYS_PROGRAM_SIZE_MAX, size);
}

/* Each Image takes a solely held frozen copy of its own bindings.
 * The union used for durable storage uses the same catalog encoding. */
int64_t cell_pack_blobs(const struct boot_blobs* set, uint64_t* prepared_size) {
    cell_assert(set->count && set->count <= SYS_ASSETS_MAX);
    uint64_t n = cell_asset_table_size(set->count);
    for (uint32_t i = 0; i < set->count; i++) {
        const struct cell_asset_entry* e = &set->entries[i];
        n += (e->length & CELL_ASSET_DESCRIPTOR) ? 64 : e->length;
        if (n > INIT_BINARY_MAX)
            return INIT_E_TOOBIG;
    }
    int64_t  writer = cell_mem_create(cell_asset_memory_size(n));
    uint8_t* out = writer < 0 ? NULL : cell_mem_map(writer, NULL);
    int64_t  r = writer < 0 ? writer : SYS_E_FULL;
    if (out) {
        uint64_t count = set->count;
        memcpy(out, CELL_ASSET_CATALOG_MAGIC, 8);
        memcpy(out + 8, &count, 8);
        memcpy(out + 16, set->entries, count * sizeof set->entries[0]);
        uint64_t at = cell_asset_table_size(set->count);
        for (uint32_t i = 0; i < set->count; i++) {
            uint64_t len = set->entries[i].length;
            if (len & CELL_ASSET_DESCRIPTOR)
                len = 64;
            if (len)
                memcpy(out + at, set->bodies[i], len);
            at += len;
        }
        cell_assert(at == n);
        if (prepared_size)
            *prepared_size = n;
        r = cell_cap_clone(writer, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    }
    if (writer > 0)
        cell_assert(cell_cap_drop(writer) == 0);
    return r;
}

int64_t cell_manifest_blobs(
    const struct cell_asset_catalog* source, const struct cell_asset_manifest* manifest) {
    if (!manifest->count)
        return 0;
    struct boot_blobs set = { 0 };
    int64_t           r = require_blobs(&set, manifest);
    if (r < 0)
        return r;
    for (uint32_t i = 0; i < set.count; i++) {
        set.bodies[i] = boot_blob(source, &set.entries[i]);
        if (!set.bodies[i])
            return INIT_E_ASSETS;
    }
    return cell_pack_blobs(&set, NULL);
}

/* Check a caller-supplied public catalog against the executable. */
int64_t cell_cached_assets(int64_t binary, int64_t size, int64_t assets, int64_t length) {
    struct sys_mem_info        info;
    const uint8_t*             image = cell_mem_frozen(binary, &info);
    struct cell_asset_manifest m;
    if (!image || size <= 0 || (uint64_t)size > info.size
        || !cell_assets(image, (uint64_t)size, &m))
        return SYS_E_INVALID;
    if (!m.count)
        return 0;
    struct cell_asset_catalog catalog;
    if (!assets || length <= 0 || !system_assets_open(&catalog, assets, (uint64_t)length)
        || !cell_public_assets(&catalog, &m, 1))
        return SYS_E_INVALID;
    return m.count;
}

/* The runtime artifact the binary in mem is linked against, or zero for
 * the one this cell runs on, which is Bedrock's own for init. */
static int64_t image_runtime(int64_t mem, int64_t size, int64_t* length) {
    const uint8_t* image = cell_mem_frozen(mem, NULL);
    if (!image || size < SYS_BINARY_RUNTIME + 32)
        return INIT_E_BUILD;
    const uint8_t* boot = (const uint8_t*)(uintptr_t)SYS_CELL_ENTRY_IPA;
    if (!memcmp(image + SYS_BINARY_RUNTIME, boot + SYS_BINARY_RUNTIME, 32))
        return 0;
    return cached_bytes(image + SYS_BINARY_RUNTIME, SYS_RUNTIME_MAX, length);
}

/* The lookup key is the approved P,B pair, never an ordinary build row.
 * Only a live Image for exactly those bytes and kind can bypass the read. */
static int64_t retained_image(
    int64_t instance, const struct prepared_entry* p, cell_image_assets bind, void* context) {
    struct sys_image_id id;
    memcpy(id.code, p->code, 32);
    memcpy(id.binary, p->binary, 32);
    bool content = p->kind == BUILD_CONTENT;
    if (p->kind != (memcmp(id.code, id.binary, 32) ? BUILD_CODE : BUILD_CONTENT)
        || (content && p->direct))
        return INIT_E_BUILD;
    int64_t r = hcall(SYS_OP_PROGRAM_IMAGE, instance, (uintptr_t)&id, 0, 0, 0, content);
    if (r)
        return r;
    /* A service drawn from a running root may only borrow live Images.
     * A missing entry cannot trigger a new asset decision or store read. */
    if (!bind)
        return INIT_E_NOBINARY;
    int64_t size, mem = cell_cached_program(id.binary, &size);
    if (mem < 0)
        return mem;
    int64_t length = 0, assets = 0;
    int64_t runtime = content ? 0 : image_runtime(mem, size, &length);
    r = runtime;
    if (!content && r >= 0)
        r = assets = bind(context, p, mem, size);
    if (r >= 0)
        r = hcall(
            SYS_OP_PROGRAM_IMAGE,
            instance,
            (uintptr_t)&id,
            mem,
            (uint64_t)size | (uint64_t)length << SYS_IMAGE_RUNTIME_SHIFT,
            assets,
            content ? SYS_IMAGE_CONTENT : (uint64_t)runtime);
    if (assets > 0)
        cell_assert(!cell_cap_drop(assets));
    if (runtime > 0)
        cell_assert(!cell_cap_drop(runtime));
    cell_assert(!cell_cap_drop(mem));
    return r;
}

int64_t cell_selection_open(
    int64_t                          instance,
    const struct prepared_selection* s,
    const struct sys_program_key*    key,
    cell_image_assets                bind,
    void*                            context) {
    if (!selection_complete(s))
        return INIT_E_BUILD;
    struct sys_program_row rows[SYS_SELECTION_MAX];
    uint32_t               n = 0;
    int64_t                r = 0;
    for (; n < s->count; n++) {
        r = retained_image(instance, &s->entries[n], bind, context);
        if (r < 0)
            break;
        rows[n].image = (uint64_t)r;
    }
    if (n == s->count)
        r = cell_selection_select(instance, s, key, rows);
    while (n)
        cell_assert(!cell_cap_drop(rows[--n].image));
    return r;
}

static int64_t retained_binding(
    void* context, const struct prepared_entry* p, int64_t mem, int64_t size) {
    (void)p;
    struct sys_mem_info        info;
    const uint8_t*             image = cell_mem_frozen(mem, &info);
    struct cell_asset_manifest m;
    if (!image || size <= 0 || (uint64_t)size > info.size
        || !cell_assets(image, (uint64_t)size, &m))
        return INIT_E_BUILD;
    return cell_manifest_blobs(context, &m);
}

/* The selected header binds the packed catalog's digest. Verify the
 * entire catalog before opening a single Image, even on a live hit. */
int64_t cell_cached_selection(
    int64_t instance, const void* header, uint64_t bytes, const uint8_t boot[32]) {
    struct sys_boot_slot      h;
    struct prepared_selection s;
    if (bytes != sizeof h)
        return SYS_E_INVALID;
    memcpy(&h, header, sizeof h);
    if (boot_selection(&h, &s) < 0)
        return SYS_E_INVALID;
    struct cell_asset_catalog assets = { 0 };
    int64_t                   held = 0;
    if (h.has_catalog) {
        int64_t length;
        held = cached_bytes(h.programs[s.count].binary, INIT_BINARY_MAX, &length);
        if (held < 0)
            return held;
        if (!system_assets_open(&assets, held, (uint64_t)length)) {
            cell_assert(cell_cap_drop(held) == 0);
            return INIT_E_ASSETS;
        }
    }
    struct sys_program_key key;
    memcpy(key.code, s.entries[0].code, 32);
    memcpy(key.boot, boot, 32);
    int64_t result = cell_selection_open(instance, &s, &key, retained_binding, &assets);
    if (held)
        cell_assert(cell_cap_drop(held) == 0);
    return result;
}
