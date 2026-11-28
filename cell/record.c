/* Private immutable records. The cell's plain KV holds an owned space id
 * and a logical byte length per key. A fresh stage is born only alongside
 * its index entry. A refusal drops the entire uncommitted child. */
#include "cell/cell.h"
#include <stdbool.h>

struct entry {
    uint64_t id[2];
    int64_t  size;
};
_Static_assert(sizeof(struct entry) == 24, "local record index entry");

static struct {
    int64_t      handle;
    uint8_t*     base;
    struct entry entry;
    uint8_t      prepared[KV_BLOCKS_MAX];
} stage;

/* The latest reader holds one committed block. Opening another key or
 * moving to a different block releases it. No mapped address escapes. */
static struct {
    int64_t      handle;
    struct entry entry;
    uint8_t      key[32];
    uint64_t     block;
    uint8_t*     data;
} reader;

/* Mount a granted archive before its first use. Other users of private
 * records use their one-writer default store. The mount owns its handle. */
static int64_t   mounted;
static struct kv mounted_index;
static int       used;

static int64_t owner(void) {
    used = 1;
    return mounted ? mounted : cell_store_handle();
}

int64_t cell_record_mount(int64_t handle) {
    /* Lookup clones a read snapshot of the index. Check that grant before
     * opening or formatting the archive, so a refused mount can be retried. */
    int64_t r = used || mounted ? KV_E_BUSY : cell_cap_clone(handle, SYS_RIGHT_READ);
    if (r >= 0) {
        cell_assert(cell_space_close(r) == 0);
        r = cell_kv_open_prepared(handle, &mounted_index);
    }
    if (r < 0 || !mounted_index.writable) {
        cell_assert(cell_space_close(handle) == 0);
        return r < 0 ? r : SYS_E_RIGHTS;
    }
    mounted = handle;
    return 0;
}

struct index_reader {
    int64_t  handle;
    uint64_t va, generation, blocks;
    uint32_t block;
    int      mapped;
};

static int64_t index_block(void* ctx, uint32_t block, uint8_t** bytes) {
    struct index_reader* r = ctx;
    if (!r->mapped || block != r->block) {
        if (r->mapped)
            cell_space_unmap(r->handle);
        r->va = cell_space_reserve(r->handle, 1);
        if (!r->va)
            return SYS_E_FULL;
        struct sys_space_info info;
        int64_t               result = cell_space_snapshot_at(r->handle, block, 1, r->va, &info);
        if (result < 0)
            return result;
        if (r->mapped && r->generation != info.generation)
            return KV_E_BUSY;
        r->mapped = 1;
        r->block = block;
        r->generation = info.generation;
        r->blocks = info.blocks;
    }
    *bytes = (uint8_t*)(uintptr_t)r->va;
    return (int64_t)r->blocks;
}

#define RECORD_MAX ((int64_t)KV_BLOCKS_MAX * (int64_t)SYS_BLOCK_SIZE)

static int64_t lookup(const uint8_t key[32], struct entry* result) {
    uint8_t index[33] = { 0 }; /* key prefix zero belongs to immutable records */
    memcpy(index + 1, key, 32);
    int64_t h = cell_cap_clone(owner(), SYS_RIGHT_READ);
    if (h < 0)
        return h;
    struct index_reader reader = { .handle = h };
    int64_t             r = kv_get_inline_snapshot(
        index_block, &reader, index, sizeof index, result, sizeof *result);
    if (r == 0 && (result->size <= 0 || result->size > RECORD_MAX))
        r = KV_E_FORMAT;
    cell_assert(cell_space_close(h) == 0);
    return r;
}

int64_t cell_record_stage(int64_t size) {
    if (stage.handle)
        return KV_E_BUSY;
    if (size <= 0 || size > RECORD_MAX)
        return SYS_E_BOUNDS;
    uint64_t blocks = ((uint64_t)size - 1) / SYS_BLOCK_SIZE + 1;
    int64_t  h = cell_space_create(owner(), blocks, SYS_SPACE_PRIVATE, stage.entry.id);
    if (h < 0)
        return h;
    stage.base = cell_space_map(h, 0, blocks);
    if (!stage.base) {
        cell_assert(cell_space_close(h) == 0);
        return SYS_E_FULL;
    }
    stage.handle = h;
    stage.entry.size = size;
    return 0;
}

static bool fits(int64_t extent, int64_t offset, int64_t size) {
    return offset >= 0 && offset <= extent && size >= 0 && size <= extent - offset;
}

int64_t cell_record_write(int64_t offset, const uint8_t* src, int64_t size) {
    if (!stage.handle || !fits(stage.entry.size, offset, size))
        return SYS_E_BOUNDS;
    for (uint64_t b = (uint64_t)offset / SYS_BLOCK_SIZE;
         size && b <= (uint64_t)(offset + size - 1) / SYS_BLOCK_SIZE;
         b++)
    {
        if (stage.prepared[b])
            continue;
        int64_t r = cell_space_prepare(stage.base + b * SYS_BLOCK_SIZE);
        if (r < 0)
            return r;
        stage.prepared[b] = 1;
    }
    memcpy(stage.base + offset, src, (uint64_t)size);
    return 0;
}

static int64_t open_reader(const uint8_t key[32]) {
    if (reader.handle && !memcmp(key, reader.key, 32))
        return 0;
    if (reader.handle) {
        cell_assert(cell_space_close(reader.handle) == 0);
        reader.handle = 0;
        reader.data = NULL;
    }
    int64_t r = lookup(key, &reader.entry);
    if (r < 0)
        return r;
    r = cell_space_open(owner(), reader.entry.id);
    if (r == SYS_E_INVALID)
        return KV_E_NOTFOUND; /* a development fork cannot open the original store's children */
    if (r < 0)
        return r;
    reader.handle = r;
    memcpy(reader.key, key, 32);
    return 0;
}

static int64_t read_block(uint64_t index) {
    if (reader.data && reader.block == index)
        return 0;
    if (reader.data)
        cell_space_unmap(reader.handle);
    reader.data = NULL;
    uint64_t va = cell_space_reserve(reader.handle, 1);
    if (!va)
        return SYS_E_FULL;
    int64_t r = cell_space_snapshot_at(reader.handle, index, 1, va, NULL);
    if (r < 0) {
        cell_space_unmap(reader.handle);
        return r;
    }
    reader.data = (uint8_t*)(uintptr_t)va;
    reader.block = index;
    return 0;
}

static int64_t read_bytes(
    const uint8_t* key,
    int64_t        key_size,
    int64_t        offset,
    int64_t        size,
    uint8_t*       dst,
    struct sha256* hash) {
    if (key_size == 0) {
        if (!stage.handle || !fits(stage.entry.size, offset, size))
            return SYS_E_BOUNDS;
        if (hash)
            sha256_update(hash, stage.base + offset, (uint64_t)size);
        else
            memcpy(dst, stage.base + offset, (uint64_t)size);
        return stage.entry.size;
    }
    if (key_size != 32)
        return SYS_E_INVALID;
    int64_t r = open_reader(key);
    if (r < 0)
        return r;
    if (!fits(reader.entry.size, offset, size))
        return SYS_E_BOUNDS;
    while (size > 0) { /* at most KV_BLOCKS_MAX blocks */
        uint64_t index = (uint64_t)offset / SYS_BLOCK_SIZE;
        uint64_t at = (uint64_t)offset % SYS_BLOCK_SIZE;
        int64_t  n = (int64_t)(SYS_BLOCK_SIZE - at);
        if (n > size)
            n = size;
        r = read_block(index);
        if (r < 0)
            return r;
        if (hash)
            sha256_update(hash, reader.data + at, (uint64_t)n);
        else {
            memcpy(dst, reader.data + at, (uint64_t)n);
            dst += n;
        }
        offset += n;
        size -= n;
    }
    return reader.entry.size;
}

int64_t cell_record_read(const uint8_t* key, int64_t k, int64_t off, uint8_t* dst, int64_t n) {
    return read_bytes(key, k, off, n, dst, NULL);
}
int64_t cell_record_hash(const uint8_t* key, int64_t k, int64_t off, int64_t n, uint8_t out[32]) {
    struct sha256 hash;
    sha256_init(&hash);
    int64_t r = read_bytes(key, k, off, n, NULL, &hash);
    if (r >= 0)
        sha256_final(&hash, out);
    else
        memset(out, 0, 32);
    return r;
}

static int64_t publish(const uint8_t key[32], uint32_t flags) {
    /* Only a reachable record precludes publication. A fork inherits
     * the parent's index entries, but may bind its own verified bytes. */
    int64_t r = open_reader(key);
    if (r != KV_E_NOTFOUND)
        return r < 0 ? r : KV_E_BUSY;
    struct kv* s = &mounted_index;
    r = mounted ? cell_space_prepare(s->base) : cell_store_prepared(&s);
    if (r < 0)
        return r;
    int64_t w = kv_begin_write(s, 0);
    if (w < 0)
        return w;
    uint8_t index[33] = { 0 };
    memcpy(index + 1, key, 32);
    s->prepare = cell_space_prepare;
    r = kv_put(s, w, index, sizeof index, (const uint8_t*)&stage.entry, sizeof stage.entry);
    s->prepare = NULL;
    if (r < 0) {
        cell_assert(kv_abort(s, w) == 0);
        return r;
    }
    /* KV COW only changes the meta page at commit. Restore it upon a
     * refused multi-space commit and return any grown pages to the allocator. */
    uint8_t before[KV_PAGE_SIZE];
    memcpy(before, s->base, sizeof before);
    cell_assert(kv_commit(s, w) >= 0);
    int64_t both[2] = { owner(), stage.handle };
    r = cell_commit(both, 2, flags);
    if (r < 0) {
        memcpy(s->base, before, sizeof before);
        w = kv_begin_write(s, 0);
        cell_assert(w >= 0 && kv_abort(s, w) == 0);
    }
    return r;
}

int64_t cell_record_finish(const uint8_t* key, int64_t size, uint32_t flags) {
    if (!stage.handle || (size != 0 && size != 32) || (flags & ~SYS_COMMIT_SYNC))
        return SYS_E_INVALID;
    int64_t r = size ? publish(key, flags) : 0;
    cell_assert(cell_space_close(stage.handle) == 0);
    memset(&stage, 0, sizeof stage);
    return r;
}
