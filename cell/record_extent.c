/* Checkpointed private edits. A fixed directory tracks the owner of each edit
 * until publication atomically clears the slot and installs its Blob ID. Retiring the manifest
 * retires its owned subtree. */
#include "cell/record_internal.h"

struct draft {
    struct record_entry     entry; /* size is the end of the highest successful write */
    int64_t                 parent;
    uint64_t                blocks;
    struct record_window    ids;
    struct extent_reader    reader;
    struct record_manifest* manifest;
    int64_t                 extent;
    int64_t                 index;
    uint8_t*                bytes;
    uint8_t                 prepared[RECORD_EXTENT_BLOCKS];
    int64_t                 error;
};

static struct draft drafts[RECORD_DRAFTS];
static int          recovered;

struct journal {
    uint8_t  magic[8];
    uint64_t slots[RECORD_BASE_DRAFTS][2];
    uint8_t  seal_magic[8];
    uint64_t seals[RECORD_SEAL_DRAFTS][2];
};
_Static_assert(__builtin_offsetof(struct journal, seal_magic) == 296, "private seal extension");
_Static_assert(sizeof(struct journal) <= SYS_BLOCK_SIZE, "directory fits one block");
static int64_t         journal_handle;
static struct journal* journal;
static const uint64_t  empty[2];

/* A development fork can inherit the locator but cannot open its original
 * owner's private directory. Install a local one on its first edit. */
static int64_t open_journal(int create) {
    if (journal_handle)
        return 0;
    uint64_t id[2];
    int64_t  r = record_journal_id(id);
    int64_t  h = r < 0 ? r : cell_space_open(record_owner(), id);
    int      fresh = r == KV_E_NOTFOUND || (r >= 0 && h == SYS_E_INVALID);
    if (fresh) {
        if (!create)
            return KV_E_NOTFOUND;
        h = cell_space_create(record_owner(), 1, SYS_SPACE_PRIVATE, id);
    }
    if (h < 0)
        return h;
    if (!fresh) {
        struct record_window w = { .handle = h };
        r = record_block(&w, 0, 1);
        if (r >= 0) {
            const struct journal* j = (const struct journal*)w.data;
            if (memcmp(j->magic, "GRDNJNL1", 8)
                || (memcmp(j->seal_magic, empty, 8) && memcmp(j->seal_magic, "GRDNSEL1", 8)))
                r = KV_E_FORMAT;
        }
        if (r < 0) {
            record_close(&w);
            return r;
        }
        cell_space_unmap(h);
    }
    struct journal* mapped = cell_space_map(h, 0, 1);
    r = mapped ? 0 : SYS_E_FULL;
    if (r >= 0 && fresh) {
        r = cell_space_prepare(mapped);
        if (r >= 0) {
            memcpy(mapped->magic, "GRDNJNL1", 8);
            r = record_install_journal(id, h);
        }
    }
    if (r < 0) {
        cell_assert(cell_space_close(h) == 0);
        return r;
    }
    journal_handle = h;
    journal = mapped;
    return 0;
}

/* The fixed directory, rather than the append-only KV frontier, absorbs
 * the lifetime of an unpublished edit. A refused commit must restore the
 * previous slot before a different writer can commit the directory. */
static uint64_t* slot_id(int slot) {
    return slot < RECORD_BASE_DRAFTS
             ? journal->slots[slot]
             : journal->seals[slot - RECORD_BASE_DRAFTS];
}

static int64_t set_slot(int slot, const uint64_t id[2]) {
    int64_t r = cell_space_prepare(journal);
    if (r >= 0) {
        if (slot >= RECORD_BASE_DRAFTS)
            memcpy(journal->seal_magic, "GRDNSEL1", 8);
        memcpy(slot_id(slot), id, sizeof empty);
    }
    return r;
}

static int64_t retire_slot(int slot, int64_t parent, uint32_t flags) {
    uint64_t id[2];
    memcpy(id, slot_id(slot), sizeof id);
    int64_t r = set_slot(slot, empty);
    if (r >= 0) {
        r = cell_commit_delete(&journal_handle, 1, &parent, 1, flags);
        if (r < 0)
            memcpy(slot_id(slot), id, sizeof id);
    }
    /* A full device may have room for a deletion but no new data page.
     * A later claimant can overwrite the stale ID once the owner is gone. */
    if (r == SYS_E_FULL)
        r = cell_commit_delete(NULL, 0, &parent, 1, flags);
    if (r < 0)
        cell_assert(cell_space_close(parent) == 0);
    return r;
}

static int64_t recover_slot(int slot, uint32_t flags) {
    if (slot >= RECORD_BASE_DRAFTS && !memcmp(journal->seal_magic, empty, 8))
        return 0;
    const uint64_t* id = slot_id(slot);
    if (!id[0] && !id[1])
        return 0;
    int64_t h = cell_space_open(record_owner(), id);
    if (h == SYS_E_INVALID)
        return 0;
    /* The verified directory identifies this private edit. Retirement walks
     * the store's ownership metadata even when draft payload bytes are bad. */
    return h < 0 ? h : retire_slot(slot, h, flags);
}

void record_recover(void) {
    if (recovered)
        return;
    int64_t r = open_journal(0);
    if (r < 0) {
        recovered = r == KV_E_NOTFOUND;
        return;
    }
    /* Retry incomplete sweeps on later record operations. A writer may
     * have started in another slot between attempts. Its owner stays live. */
    recovered = 1;
    for (int slot = 0; slot < RECORD_DRAFTS; slot++) {
        if (!drafts[slot].parent && recover_slot(slot, 0) < 0)
            recovered = 0;
    }
}

static int64_t open_draft(struct draft* d, int slot) {
    record_recover();
    int64_t r = open_journal(1);
    if (r >= 0)
        r = recover_slot(slot, 0);
    if (r < 0)
        return r;
    int64_t h = cell_space_create(record_owner(), 1, SYS_SPACE_PRIVATE, d->entry.id);
    if (h < 0)
        return h;
    d->manifest = cell_space_map(h, 0, 1);
    r = d->manifest ? cell_space_prepare(d->manifest) : SYS_E_FULL;
    if (r >= 0) {
        memcpy(d->manifest->magic, "GRDNEXT1", 8);
        r = set_slot(slot, d->entry.id);
        if (r >= 0) {
            int64_t handles[] = { journal_handle, h };
            r = cell_commit(handles, 2, 0);
            if (r < 0)
                memcpy(slot_id(slot), empty, sizeof empty);
        }
    }
    if (r < 0) {
        cell_assert(cell_space_close(h) == 0);
        memset(d, 0, sizeof *d);
        return r;
    }
    d->parent = h;
    d->blocks = 1;
    return 0;
}

/* The terminal publication fences its ordered predecessors when requested.
 * A child is born in the same commit as its manifest slot. Release the
 * dirty mapping before opening the next extent. A disk-pressure retry
 * keeps the mapping until the checkpoint succeeds or the writer gives up. */
static int64_t checkpoint(struct draft* d) {
    if (!d->extent)
        return d->error;
    int64_t both[] = { d->parent, d->extent };
    int64_t r = d->error ? d->error : cell_commit(both, 2, 0);
    if (r == SYS_E_DISK_FULL)
        return r; /* keep the dirty extent for the caller to retry */
    cell_assert(cell_space_close(d->extent) == 0);
    d->extent = 0;
    d->bytes = NULL;
    memset(d->prepared, 0, sizeof d->prepared);
    if (r < 0)
        d->error = r;
    return d->error;
}

/* Beyond the first 2 MiB of IDs, the manifest is a sparse multi-block
 * Space. A second handle moves its window without unmapping the header. */
static int64_t grow_manifest(struct draft* d, uint64_t blocks) {
    if (blocks <= d->blocks)
        return 0;
    int64_t r = cell_space_grow(d->parent, blocks - d->blocks);
    if (r < 0)
        return r;
    cell_assert((uint64_t)r == blocks);
    d->blocks = blocks;
    return 0;
}

static int64_t draft_ids(struct draft* d, uint64_t block) {
    if (d->ids.data && d->ids.block == block)
        return 0;
    int64_t r = grow_manifest(d, block + 1);
    if (r < 0)
        return r;
    if (!d->ids.handle) {
        r = cell_space_open(record_owner(), d->entry.id);
        if (r < 0)
            return r;
        d->ids.handle = r;
    } else if (d->ids.data) {
        cell_space_unmap(d->ids.handle);
    }
    d->ids.data = cell_space_map(d->ids.handle, block, 1);
    d->ids.block = block;
    return d->ids.data ? 0 : SYS_E_FULL;
}

static int64_t select_extent(struct draft* d, int64_t i) {
    if (d->extent && d->index == i)
        return 0;
    int64_t r = checkpoint(d);
    if (r < 0)
        return r;
    uint64_t slot = (uint64_t)i + RECORD_HEADER_IDS;
    uint64_t block = slot / RECORD_PAGE_IDS;
    void*    page = d->manifest;
    if (block) {
        r = draft_ids(d, block);
        if (r < 0)
            return r;
        page = d->ids.data;
    }
    uint64_t* id = (uint64_t*)page + 2 * (slot % RECORD_PAGE_IDS);
    if (id[0] || id[1]) {
        r = cell_space_open(d->parent, id);
    } else {
        r = cell_space_prepare(page);
        if (r >= 0) {
            uint64_t child[2];
            r = cell_space_create(d->parent, RECORD_EXTENT_BLOCKS, SYS_SPACE_PRIVATE, child);
            if (r >= 0)
                memcpy(id, child, sizeof child);
        }
    }
    if (r < 0)
        return r;
    d->extent = r;
    d->index = i;
    d->bytes = cell_space_map(r, 0, RECORD_EXTENT_BLOCKS);
    return d->bytes ? 0 : SYS_E_FULL;
}

/* Keep the source block mapped between adjacent small reads. Any write or
 * handoff closes this cursor before changing the draft's contents. */
static void close_draft_reader(struct draft* d) {
    record_close(&d->reader.window);
    record_close(&d->reader.ids);
}

int64_t record_draft_adopt(int slot, int64_t size) {
    struct draft* d = &drafts[slot];
    close_draft_reader(d);
    if (d->error)
        return d->error;
    if (size < d->entry.size)
        return SYS_E_BOUNDS;
    int64_t r = d->parent ? 0 : open_draft(d, slot);
    return r < 0 ? r : grow_manifest(d, record_manifest_blocks(size));
}

/* The caller can retire a cached record and retry this very write.
 * Keep its draft usable until the final, non-reporting attempt. */
static int64_t draft_refused(struct draft* d, int64_t r) {
    if (r != SYS_E_DISK_FULL)
        d->error = r;
    return r;
}

int64_t record_draft_write(int slot, int64_t offset, const uint8_t* bytes, int64_t size) {
    struct draft* d = &drafts[slot];
    close_draft_reader(d);
    if (!d->parent) {
        int64_t r = open_draft(d, slot);
        if (r < 0)
            return r;
    }
    if (d->error || !size)
        return d->error;
    if (offset < RECORD_PREFIX && size) {
        int64_t n = RECORD_PREFIX - offset;
        if (n > size)
            n = size;
        int64_t r = cell_space_prepare(d->manifest);
        if (r < 0)
            return draft_refused(d, r);
        memcpy(d->manifest->prefix + offset, bytes, (size_t)n);
        offset += n;
        bytes += n;
        size -= n;
    }
    /* Callers checked offset + size against RECORD_LIMIT. */
    while (size) {
        int64_t pos = offset - RECORD_PREFIX, at = pos % RECORD_EXTENT_SIZE;
        int64_t r = select_extent(d, pos / RECORD_EXTENT_SIZE);
        if (r < 0)
            return draft_refused(d, r);
        int64_t n = RECORD_EXTENT_SIZE - at;
        if (n > size)
            n = size;
        for (uint64_t b = (uint64_t)at / SYS_BLOCK_SIZE;
             b <= (uint64_t)(at + n - 1) / SYS_BLOCK_SIZE;
             b++)
        {
            if (!d->prepared[b]) {
                r = cell_space_prepare(d->bytes + b * SYS_BLOCK_SIZE);
                if (r < 0)
                    return draft_refused(d, r);
                d->prepared[b] = 1;
            }
        }
        memcpy(d->bytes + at, bytes, (size_t)n);
        if (at + n == RECORD_EXTENT_SIZE && (r = checkpoint(d)) < 0)
            return r;
        offset += n;
        bytes += n;
        size -= n;
    }
    if (offset > d->entry.size)
        d->entry.size = offset;
    return 0;
}

static const uint8_t zeros[4096];

int64_t record_extent_read(
    int64_t                       parent,
    const uint64_t                parent_id[2],
    uint64_t                      blocks,
    const struct record_manifest* m,
    struct extent_reader*         cursor,
    int64_t                       offset,
    int64_t                       size,
    uint8_t*                      dst,
    struct sha256*                hash) {
    while (size > 0) {
        const uint8_t* src;
        int64_t        n;
        if (offset < RECORD_PREFIX) {
            src = m->prefix + offset;
            n = RECORD_PREFIX - offset;
        } else {
            int64_t     pos = offset - RECORD_PREFIX, i = pos / RECORD_EXTENT_SIZE;
            uint64_t    slot = (uint64_t)i + RECORD_HEADER_IDS;
            uint64_t    block = slot / RECORD_PAGE_IDS;
            const void* page = m;
            if (block) {
                if (!cursor->ids.handle) {
                    int64_t h = cell_space_open(record_owner(), parent_id);
                    if (h < 0)
                        return h;
                    cursor->ids.handle = h;
                }
                int64_t r = record_block(&cursor->ids, block, blocks);
                if (r < 0)
                    return r;
                page = cursor->ids.data;
            }
            const uint64_t* id = (const uint64_t*)page + 2 * (slot % RECORD_PAGE_IDS);
            if (!id[0] && !id[1]) {
                src = zeros;
                n = RECORD_EXTENT_SIZE - pos % RECORD_EXTENT_SIZE;
                if (n > (int64_t)sizeof zeros)
                    n = sizeof zeros;
            } else {
                struct record_window* w = &cursor->window;
                if (!w->handle || cursor->index != i) {
                    record_close(w);
                    int64_t h = cell_space_open(parent, id);
                    if (h < 0)
                        return h == SYS_E_INVALID ? KV_E_FORMAT : h;
                    w->handle = h;
                    cursor->index = i;
                }
                uint64_t block = (uint64_t)(pos % RECORD_EXTENT_SIZE) / SYS_BLOCK_SIZE;
                int64_t  r = record_block(w, block, RECORD_EXTENT_BLOCKS);
                if (r < 0)
                    return r;
                uint64_t at = (uint64_t)pos % SYS_BLOCK_SIZE;
                src = w->data + at;
                n = (int64_t)(SYS_BLOCK_SIZE - at);
            }
        }
        if (n > size)
            n = size;
        if (hash)
            sha256_update(hash, src, (uint64_t)n);
        else {
            memcpy(dst, src, (size_t)n);
            dst += n;
        }
        offset += n;
        size -= n;
    }
    return 0;
}

int64_t record_draft_size(int slot) {
    return drafts[slot].parent ? drafts[slot].entry.size : KV_E_NOTFOUND;
}

int64_t record_draft_read(int slot, int64_t off, int64_t size, uint8_t* dst, struct sha256* hash) {
    struct draft* d = &drafts[slot];
    int64_t       r = checkpoint(d);
    if (r < 0)
        return r;
    r = record_extent_read(
        d->parent, d->entry.id, d->blocks, d->manifest, &d->reader, off, size, dst, hash);
    if (r < 0 || off + size == d->entry.size)
        close_draft_reader(d);
    return r;
}

int64_t record_draft_drop(int slot, uint32_t flags) {
    struct draft* d = &drafts[slot];
    close_draft_reader(d);
    int64_t r;
    if (!d->parent) {
        /* A refused retirement released the live handle. Retry from the
         * durable slot before reporting that the caller's edit is gone. */
        r = open_journal(0);
        if (r == KV_E_NOTFOUND)
            return 0;
        if (r >= 0)
            r = recover_slot(slot, flags);
    } else {
        if (d->extent)
            cell_assert(cell_space_close(d->extent) == 0);
        record_close(&d->ids);
        r = retire_slot(slot, d->parent, flags);
        memset(d, 0, sizeof *d);
    }
    if (r < 0)
        recovered = 0;
    return r < 0 ? r : 0;
}

int64_t record_draft_finish(int slot, const uint8_t* key, int64_t size, uint32_t flags) {
    struct draft* d = &drafts[slot];
    close_draft_reader(d);
    int64_t r = checkpoint(d);
    if (r >= 0)
        r = cell_space_prepare(d->manifest);
    if (r >= 0) {
        struct record_entry entry = d->entry;
        cell_assert(d->blocks == record_manifest_blocks(size));
        if (d->blocks > 1)
            memcpy(d->manifest->magic, "GRDNEXT2", 8);
        d->manifest->size = size;
        entry.size = -size;
        r = set_slot(slot, empty);
        if (r >= 0) {
            r = record_index(key, &entry, d->parent, journal_handle, flags);
            if (r < 0)
                memcpy(slot_id(slot), d->entry.id, sizeof d->entry.id);
        }
    }
    if (r == SYS_E_DISK_FULL)
        return r;
    if (r < 0) {
        record_draft_drop(slot, flags);
        return r;
    }
    record_close(&d->ids);
    cell_assert(cell_space_close(d->parent) == 0);
    memset(d, 0, sizeof *d);
    return r;
}
