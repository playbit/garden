/* Immutable private records. A positive index length names a flat child.
 * A negative length names the manifest of a checkpointed extent tree. */
#include "cell/record_internal.h"
#include <stdbool.h>

static struct {
    int64_t             handle;
    uint8_t*            base;
    struct record_entry entry;
    uint8_t             prepared[KV_BLOCKS_MAX];
} stage;

static int     active_draft = -1;
static int64_t active_size;

/* One payload block and, for a compound record, its manifest. Opening
 * another key releases both snapshots. No mapped address escapes. */
static struct {
    struct record_window          root;
    struct extent_reader          extent;
    struct record_entry           entry;
    uint8_t                       key[32];
    const struct record_manifest* manifest;
} reader;

/* Mount a granted archive before its first use. Other users of private
 * records use their one-writer default store. The mount owns its handle. */
static int64_t   mounted;
static struct kv mounted_index;
static int       used;

int64_t record_owner(void) {
    used = 1;
    return mounted ? mounted : cell_store_handle();
}

int64_t cell_record_mount(int64_t handle) {
    if (handle < 0)
        return handle; /* Bedrock refused it the cell: SYS_E_FULL in its place, nothing to close */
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

/* Keep the full 32-byte keyspace available. One ordinary record row may
 * carry the archive's directory locator after its usual record binding. */
static const uint8_t journal_key[32] = "GRDNDRF1";
struct directory_entry {
    struct record_entry record;
    uint64_t            id[2];
};
_Static_assert(sizeof(struct directory_entry) == 40, "extended index entry");

static int64_t lookup(const uint8_t key[32], void* value, uint32_t size) {
    uint8_t index[33] = { 0 };
    memcpy(index + 1, key, 32);
    int64_t h = cell_cap_clone(record_owner(), SYS_RIGHT_READ);
    if (h < 0)
        return h;
    struct index_reader reader = { .handle = h };
    int64_t r = kv_get_inline_snapshot(index_block, &reader, index, sizeof index, value, size);
    cell_assert(cell_space_close(h) == 0);
    return r;
}

/* Old archives can hold an ordinary 24-byte record at this exact key. */
static int64_t directory_entry(struct directory_entry* entry) {
    memset(entry, 0, sizeof *entry);
    int64_t r = lookup(journal_key, entry, sizeof *entry);
    if (r == KV_E_FORMAT)
        r = lookup(journal_key, &entry->record, sizeof entry->record);
    return r == KV_E_NOTFOUND ? 0 : r;
}

int64_t record_journal_id(uint64_t id[2]) {
    struct directory_entry entry;
    int64_t                r = directory_entry(&entry);
    if (r >= 0) {
        memcpy(id, entry.id, sizeof entry.id);
        if (!id[0] && !id[1])
            return KV_E_NOTFOUND;
    }
    return r;
}

static int64_t lookup_record(const uint8_t key[32], struct record_entry* record) {
    if (memcmp(key, journal_key, 32))
        return lookup(key, record, sizeof *record);
    struct directory_entry entry;
    int64_t                r = directory_entry(&entry);
    if (r >= 0) {
        *record = entry.record;
        if (!record->size && !record->id[0] && !record->id[1])
            return KV_E_NOTFOUND;
    }
    return r;
}

int64_t cell_record_stage(int64_t size) {
    if (stage.handle || active_draft >= 0)
        return KV_E_BUSY;
    if (size <= 0 || size > RECORD_MAX)
        return SYS_E_BOUNDS;
    record_recover();
    uint64_t blocks = ((uint64_t)size - 1) / SYS_BLOCK_SIZE + 1;
    int64_t  h = cell_space_create(record_owner(), blocks, SYS_SPACE_PRIVATE, stage.entry.id);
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

/* Independent growable edits. Adopting freezes the logical range for
 * the ordinary read/hash/finish API. A zero size abandons the edit. */
int64_t cell_record_edit(int64_t slot, int64_t off, const uint8_t* bytes, int64_t n) {
    if (slot < 0 || slot >= RECORD_DRAFTS || !fits(RECORD_LIMIT, off, n))
        return SYS_E_BOUNDS;
    if (slot == active_draft)
        return KV_E_BUSY;
    return record_draft_write((int)slot, off, bytes, n);
}

int64_t cell_record_edit_read(int64_t slot, int64_t off, uint8_t* dst, int64_t n) {
    if (slot < 0 || slot >= RECORD_DRAFTS)
        return SYS_E_BOUNDS;
    if (slot == active_draft)
        return KV_E_BUSY;
    int64_t extent = record_draft_size((int)slot);
    if (extent < 0)
        return extent;
    if (!fits(extent, off, n))
        return SYS_E_BOUNDS;
    return record_draft_read((int)slot, off, n, dst, NULL);
}

int64_t cell_record_adopt(int64_t slot, int64_t size) {
    if (slot < 0 || slot >= RECORD_DRAFTS || size < 0 || size > RECORD_LIMIT)
        return SYS_E_BOUNDS;
    if (slot == active_draft)
        return KV_E_BUSY;
    if (!size)
        return record_draft_drop((int)slot, 0);
    if (stage.handle || active_draft >= 0)
        return KV_E_BUSY;
    int64_t r = record_draft_adopt((int)slot, size);
    if (r >= 0) {
        active_draft = (int)slot;
        active_size = size;
    }
    return r;
}

int64_t cell_record_write(int64_t offset, const uint8_t* src, int64_t size) {
    if (active_draft >= 0) {
        if (!fits(active_size, offset, size))
            return SYS_E_BOUNDS;
        return record_draft_write(active_draft, offset, src, size);
    }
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

void record_close(struct record_window* w) {
    if (w->handle)
        cell_assert(cell_space_close(w->handle) == 0);
    memset(w, 0, sizeof *w);
}

int64_t record_block(struct record_window* w, uint64_t block, uint64_t expected_blocks) {
    if (w->data && w->block == block)
        return 0;
    if (w->data)
        cell_space_unmap(w->handle);
    w->data = NULL;
    uint64_t va = cell_space_reserve(w->handle, 1);
    if (!va)
        return SYS_E_FULL;
    struct sys_space_info info;
    int64_t               r = cell_space_snapshot_at(w->handle, block, 1, va, &info);
    if (r < 0 || info.blocks != expected_blocks) {
        cell_space_unmap(w->handle);
        return r < 0 ? r : KV_E_FORMAT;
    }
    w->block = block;
    w->data = (uint8_t*)(uintptr_t)va;
    return 0;
}

static int64_t open_reader(const uint8_t key[32]) {
    if (reader.root.handle && !memcmp(key, reader.key, 32))
        return 0;
    record_close(&reader.extent.window);
    record_close(&reader.extent.ids);
    record_close(&reader.root);
    reader.manifest = NULL;
    int64_t r = lookup_record(key, &reader.entry);
    if (r < 0)
        return r;
    int64_t size = reader.entry.size;
    if (size == 0)
        return KV_E_FORMAT;
    if (size > RECORD_MAX || size < -RECORD_LIMIT)
        return KV_E_FORMAT;
    r = cell_space_open(record_owner(), reader.entry.id);
    if (r == SYS_E_INVALID)
        return KV_E_NOTFOUND;
    if (r < 0)
        return r;
    reader.root.handle = r;
    if (size < 0) {
        uint64_t blocks = record_manifest_blocks(-size);
        r = record_block(&reader.root, 0, blocks);
        const struct record_manifest* m = (const void*)reader.root.data;
        if (r < 0 || memcmp(m->magic, blocks == 1 ? "GRDNEXT1" : "GRDNEXT2", 8) || m->size != -size)
        {
            record_close(&reader.root);
            return r < 0 ? r : KV_E_FORMAT;
        }
        reader.manifest = m;
        reader.entry.size = -size;
    }
    memcpy(reader.key, key, 32);
    return 0;
}

static int64_t read_bytes(
    const uint8_t* key,
    int64_t        key_size,
    int64_t        offset,
    int64_t        size,
    uint8_t*       dst,
    struct sha256* hash) {
    record_recover();
    if (key_size == 0 && active_draft >= 0) {
        if (!fits(active_size, offset, size))
            return SYS_E_BOUNDS;
        int64_t r = record_draft_read(active_draft, offset, size, dst, hash);
        return r < 0 ? r : active_size;
    }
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
    if (reader.manifest) {
        r = record_extent_read(
            reader.root.handle,
            reader.entry.id,
            record_manifest_blocks(reader.entry.size),
            reader.manifest,
            &reader.extent,
            offset,
            size,
            dst,
            hash);
        return r < 0 ? r : reader.entry.size;
    }
    while (size > 0) { /* at most KV_BLOCKS_MAX blocks */
        uint64_t index = (uint64_t)offset / SYS_BLOCK_SIZE;
        uint64_t at = (uint64_t)offset % SYS_BLOCK_SIZE;
        int64_t  n = (int64_t)(SYS_BLOCK_SIZE - at);
        if (n > size)
            n = size;
        r = record_block(
            &reader.root, index, ((uint64_t)reader.entry.size - 1) / SYS_BLOCK_SIZE + 1);
        if (r < 0)
            return r;
        if (hash)
            sha256_update(hash, reader.root.data + at, (uint64_t)n);
        else {
            memcpy(dst, reader.root.data + at, (uint64_t)n);
            dst += n;
        }
        offset += n;
        size -= n;
    }
    return reader.entry.size;
}

/* The index is an address, not a presence bit. A retired child no longer
 * opens, including after a crash. record_index replaces its stale address
 * on the next seal. A delete alone can use the store's deletion reserve. */
int64_t cell_record_drop(const uint8_t* key, int64_t size) {
    if (size != 32)
        return SYS_E_INVALID;
    if (reader.root.handle && !memcmp(reader.key, key, 32)) {
        record_close(&reader.extent.window);
        record_close(&reader.extent.ids);
        record_close(&reader.root);
        reader.manifest = NULL;
    }
    struct record_entry entry;
    int64_t             r = lookup_record(key, &entry);
    if (r < 0)
        return r;
    int64_t h = cell_space_open(record_owner(), entry.id);
    if (h < 0)
        return h == SYS_E_INVALID ? KV_E_NOTFOUND : h;
    r = cell_commit_delete(NULL, 0, &h, 1, SYS_COMMIT_SYNC | SYS_COMMIT_UNHELD);
    if (r < 0)
        cell_assert(cell_space_close(h) == 0);
    return r;
}

int64_t cell_record_grant(const uint8_t* key, int64_t key_size, int64_t* size) {
    if (key_size != 32)
        return SYS_E_INVALID;
    record_recover();
    struct record_entry entry;
    int64_t             r = lookup_record(key, &entry);
    if (r < 0)
        return r;
    int64_t h = cell_space_open(record_owner(), entry.id);
    if (h < 0)
        return h == SYS_E_INVALID ? KV_E_NOTFOUND : h;
    /* The archive's own rights stay here: the receiver can map and send. */
    r = cell_cap_clone(h, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
    cell_assert(cell_space_close(h) == 0);
    if (r > 0)
        *size = entry.size;
    return r;
}

static int64_t map_flat(int64_t space, int64_t size, const uint8_t** bytes) {
    uint64_t blocks = ((uint64_t)size - 1) / SYS_BLOCK_SIZE + 1;
    uint64_t va = cell_space_reserve(space, blocks);
    if (!va)
        return SYS_E_FULL;
    struct sys_space_info info;
    int64_t               r = cell_space_map_at(space, 0, blocks, va, &info);
    if (r < 0)
        return r;
    if (info.blocks != blocks)
        return KV_E_FORMAT;
    *bytes = (const uint8_t*)(uintptr_t)va + RECORD_PREFIX;
    return 0;
}

/* The extents' ids, two words each, where a fault may read them
 * (cell_space_extents): at *ids, in a Memory object of the cell's own,
 * mapped, which lasts as the mapping does. Its handle, or Bedrock's error. */
static int64_t ids_kept(const struct record_manifest* m, uint64_t extents, const uint64_t** ids) {
    uint64_t bytes = extents * sizeof m->ids[0];
    uint64_t size = (bytes + SYS_PAGE_SIZE - 1) & ~(uint64_t)(SYS_PAGE_SIZE - 1);
    int64_t  held = cell_mem_create(size);
    /* A slot full of open extents, as a cell has that maps a blob after
     * reading others (cell/assets.c, cell_blob_map): the oldest closed for
     * it, as for one more extent, and opened again at its next touch. */
    while (held == SYS_E_FULL && cell_space_extent_shed()) /* Bound: CELL_EXTENTS_OPEN_MAX */
        held = cell_mem_create(size);
    if (held < 0)
        return held;
    uint64_t* copy = cell_mem_map(held, NULL);
    if (!copy) {
        cell_assert(cell_cap_drop(held) == 0);
        return SYS_E_FULL;
    }
    memcpy(copy, m->ids, bytes);
    *ids = copy;
    return held;
}

/* The manifest is read through a snapshot of its block, which says
 * SYS_E_IO where a live map would end the cell, and is let go of once the
 * run has the ids. No extent is opened here: each is at its first touch
 * (cell_space_extents). size is the record's, positive. */
static int64_t map_extents(int64_t space, int64_t size, const uint8_t** bytes) {
    uint64_t body = (uint64_t)size - RECORD_PREFIX;
    uint64_t blocks = (body - 1) / SYS_BLOCK_SIZE + 1;
    uint64_t extents = (body - 1) / RECORD_EXTENT_SIZE + 1;
    if (record_manifest_blocks(size) != 1)
        return SYS_E_FULL; /* past the extent range too (cell/sys.h) */
    struct record_window root = { .handle = space };
    int64_t              r = record_block(&root, 0, 1);
    if (r < 0)
        return r;
    const struct record_manifest* m = (const void*)root.data;
    if (memcmp(m->magic, "GRDNEXT1", 8) || m->size != size)
        return KV_E_FORMAT;
    for (uint64_t i = 0; i < extents; i++) /* Bound: one block's ids */
        if (!m->ids[i][0] && !m->ids[i][1])
            return KV_E_NOTFOUND; /* a hole has no space to map */
    const uint64_t* ids = m->ids[0];
    int64_t         held = 0;
    if (extents > 1) {
        held = ids_kept(m, extents, &ids);
        if (held < 0)
            return held;
    }
    uint64_t va;
    r = cell_space_extents(space, ids, extents, RECORD_EXTENT_BLOCKS, blocks, &va);
    if (r < 0) {
        if (held)
            cell_assert(cell_cap_drop(held) == 0);
        return r;
    }
    cell_space_unmap(space); /* the manifest's block */
    *bytes = (const uint8_t*)(uintptr_t)va;
    return 0;
}

int64_t cell_record_map(int64_t space, int64_t size, const uint8_t** bytes) {
    if (space < 0)
        return space; /* Bedrock refused it the cell: SYS_E_FULL in its place, nothing to close */
    if (space == 0)
        return SYS_E_INVALID;
    int64_t r = SYS_E_BOUNDS;
    if (size > RECORD_PREFIX && size <= RECORD_MAX)
        r = map_flat(space, size, bytes);
    else if (size < -RECORD_PREFIX && size >= -RECORD_LIMIT)
        r = map_extents(space, -size, bytes);
    if (r < 0) {
        cell_assert(cell_space_close(space) == 0); /* and every slot still its own */
        return r;
    }
    return (size < 0 ? -size : size) - RECORD_PREFIX;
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

/* Between calls the caller holds only SHA-256's chaining words and the byte
 * count. Each unfinished step ends at a compression-block boundary. */
int64_t cell_record_hash_step(
    int64_t        slot,
    const uint8_t* key,
    int64_t        k,
    int64_t        off,
    int64_t        size,
    uint8_t*       state,
    int64_t        state_size) {
    if (state_size != 40 || !fits(RECORD_LIMIT, off, size))
        return SYS_E_BOUNDS;
    if (slot == -1 ? k != 32 : (slot < 0 || slot >= RECORD_DRAFTS || k != 0))
        return SYS_E_INVALID;
    int64_t done;
    memcpy(&done, state + 32, sizeof done);
    if (done < 0 || done > size || (done && (done % SYS_BLOCK_SIZE || done == size)))
        return SYS_E_BOUNDS;
    struct sha256 hash;
    sha256_init(&hash);
    if (done) {
        memcpy(hash.state, state, sizeof hash.state);
        hash.length = (uint64_t)done;
    }
    int64_t n = size - done;
    if (n > (int64_t)SYS_BLOCK_SIZE)
        n = SYS_BLOCK_SIZE;
    int64_t r;
    if (slot == -1) {
        r = read_bytes(key, k, off + done, n, NULL, &hash);
    } else {
        r = record_draft_size((int)slot);
        if (r >= 0 && !fits(r, off, size))
            return SYS_E_BOUNDS;
        if (r >= 0)
            r = record_draft_read((int)slot, off + done, n, NULL, &hash);
    }
    if (r < 0)
        return r;
    done += n;
    if (done == size)
        sha256_final(&hash, state);
    else
        memcpy(state, hash.state, sizeof hash.state);
    memcpy(state + 32, &done, sizeof done);
    return done;
}

static int64_t put_index(
    const uint8_t key[32],
    const void*   value,
    uint32_t      size,
    int64_t       child,
    int64_t       journal,
    uint32_t      flags) {
    uint8_t index[33] = { 0 };
    memcpy(index + 1, key, 32);
    struct kv* s = &mounted_index;
    int64_t    r = mounted ? 0 : cell_store_prepared(&s);
    if (r < 0)
        return r;
    int64_t w = kv_begin_write(s, 0);
    if (w < 0)
        return w;
    int64_t (*prepare)(const void*) = s->prepare;
    s->prepare = cell_space_prepare;
    r = kv_put(s, w, index, sizeof index, value, size);
    s->prepare = prepare;
    if (r < 0) {
        if (r == KV_E_FULL && cell_space_grow_refused())
            r = SYS_E_DISK_FULL;
    } else {
        /* Only the meta page publishes the COW edits. Restore it on a
         * refused multi-Space commit before accounting for any growth. */
        uint8_t before[KV_PAGE_SIZE];
        memcpy(before, s->base, sizeof before);
        cell_assert(kv_commit(s, w) >= 0);
        int64_t handles[] = { record_owner(), child, journal };
        r = cell_commit(handles, journal ? 3 : 2, flags);
        if (r >= 0)
            return r;
        memcpy(s->base, before, sizeof before);
        w = kv_begin_write(s, 0);
        cell_assert(w >= 0);
    }
    cell_assert(kv_abort(s, w) == 0);
    /* The dedicated archive stays open. Release its grants without
     * publishing the default store's unrelated pending edits. */
    if (mounted) {
        int64_t g = cell_commit(&mounted, 1, 0);
        if (g < 0)
            return g;
    }
    return r;
}

int64_t record_install_journal(const uint64_t id[2], int64_t handle) {
    struct directory_entry entry;
    int64_t                r = directory_entry(&entry);
    if (r < 0)
        return r;
    memcpy(entry.id, id, sizeof entry.id);
    return put_index(journal_key, &entry, sizeof entry, handle, 0, 0);
}

int64_t record_index(
    const uint8_t              key[32],
    const struct record_entry* record,
    int64_t                    child,
    int64_t                    journal,
    uint32_t                   flags) {
    if (!memcmp(key, journal_key, 32)) {
        struct directory_entry entry;
        int64_t                r = directory_entry(&entry);
        if (r < 0)
            return r;
        if (entry.id[0] || entry.id[1]) {
            entry.record = *record;
            return put_index(key, &entry, sizeof entry, child, journal, flags);
        }
    }
    return put_index(key, record, sizeof *record, child, journal, flags);
}

int64_t cell_record_finish(const uint8_t* key, int64_t size, uint32_t flags) {
    if ((!stage.handle && active_draft < 0) || (size != 0 && size != 32)
        || (flags & ~SYS_COMMIT_SYNC))
        return SYS_E_INVALID;
    int64_t r = 0;
    if (size) {
        r = open_reader(key);
        r = r == KV_E_NOTFOUND ? 0 : r < 0 ? r : KV_E_BUSY;
    }
    if (active_draft >= 0) {
        int slot = active_draft;
        active_draft = -1;
        if (r < 0 || !size) {
            int64_t discarded = record_draft_drop(slot, flags);
            return r < 0 ? r : discarded;
        }
        r = record_draft_finish(slot, key, active_size, flags);
        if (r == SYS_E_DISK_FULL)
            active_draft = slot;
        return r;
    }
    if (size && r >= 0)
        r = record_index(key, &stage.entry, stage.handle, 0, flags);
    if (r == SYS_E_DISK_FULL)
        return r;
    cell_assert(cell_space_close(stage.handle) == 0);
    memset(&stage, 0, sizeof stage);
    return r;
}
