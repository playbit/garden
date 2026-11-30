/* Checkpointed private edits. A fixed directory tracks the owner of each edit
 * until publication atomically clears the slot and installs its Blob ID. Retiring the manifest
 * retires its owned subtree. */
#include "cell/record_internal.h"

struct draft {
    struct record_entry     entry; /* size is the end of the highest successful write */
    int64_t                 parent;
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
    uint64_t slots[RECORD_DRAFTS][2];
};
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
        if (r >= 0 && memcmp(w.data, "GRDNJNL1", 8))
            r = KV_E_FORMAT;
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
static int64_t set_slot(int slot, const uint64_t id[2]) {
    int64_t r = cell_space_prepare(journal);
    if (r >= 0)
        memcpy(journal->slots[slot], id, sizeof journal->slots[slot]);
    return r;
}

static int64_t retire_slot(int slot, int64_t parent) {
    uint64_t id[2];
    memcpy(id, journal->slots[slot], sizeof id);
    int64_t r = set_slot(slot, empty);
    if (r >= 0) {
        r = cell_commit_delete(&journal_handle, 1, &parent, 1, SYS_COMMIT_SYNC);
        if (r < 0)
            memcpy(journal->slots[slot], id, sizeof id);
    }
    /* A full device may have room for a deletion but no new data page.
     * A later claimant can overwrite the stale ID once the owner is gone. */
    if (r == SYS_E_FULL)
        r = cell_commit_delete(NULL, 0, &parent, 1, SYS_COMMIT_SYNC);
    if (r < 0)
        cell_assert(cell_space_close(parent) == 0);
    return r;
}

static int64_t recover_slot(int slot) {
    const uint64_t* id = journal->slots[slot];
    if (!id[0] && !id[1])
        return 0;
    int64_t h = cell_space_open(record_owner(), id);
    if (h == SYS_E_INVALID)
        return 0;
    /* The verified directory identifies this private edit. Retirement walks
     * the store's ownership metadata even when draft payload bytes are bad. */
    return h < 0 ? h : retire_slot(slot, h);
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
        if (!drafts[slot].parent && recover_slot(slot) < 0)
            recovered = 0;
    }
}

static int64_t open_draft(struct draft* d, int slot) {
    record_recover();
    int64_t r = open_journal(1);
    if (r >= 0)
        r = recover_slot(slot);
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
            r = cell_commit(handles, 2, SYS_COMMIT_SYNC);
            if (r < 0)
                memcpy(journal->slots[slot], empty, sizeof empty);
        }
    }
    if (r < 0) {
        cell_assert(cell_space_close(h) == 0);
        memset(d, 0, sizeof *d);
        return r;
    }
    d->parent = h;
    return 0;
}

/* A child is born in the same commit as its manifest slot. Release the
 * dirty mapping before opening the next extent, including on refusal. */
static int64_t checkpoint(struct draft* d) {
    if (!d->extent)
        return d->error;
    int64_t both[] = { d->parent, d->extent };
    int64_t r = d->error ? d->error : cell_commit(both, 2, SYS_COMMIT_SYNC);
    cell_assert(cell_space_close(d->extent) == 0);
    d->extent = 0;
    d->bytes = NULL;
    memset(d->prepared, 0, sizeof d->prepared);
    if (r < 0)
        d->error = r;
    return d->error;
}

static int64_t select_extent(struct draft* d, int64_t i) {
    if (d->extent && d->index == i)
        return 0;
    int64_t r = checkpoint(d);
    if (r < 0)
        return r;
    uint64_t* id = d->manifest->ids[i];
    if (id[0] || id[1]) {
        r = cell_space_open(d->parent, id);
    } else {
        r = cell_space_prepare(d->manifest);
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

int64_t record_draft_adopt(int slot, int64_t size) {
    struct draft* d = &drafts[slot];
    if (d->error)
        return d->error;
    if (size < d->entry.size)
        return SYS_E_BOUNDS;
    return d->parent ? 0 : open_draft(d, slot);
}

int64_t record_draft_write(int slot, int64_t offset, const uint8_t* bytes, int64_t size) {
    struct draft* d = &drafts[slot];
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
            return d->error = r;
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
            return d->error = r;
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
                    return d->error = r;
                d->prepared[b] = 1;
            }
        }
        memcpy(d->bytes + at, bytes, (size_t)n);
        if (at + n == RECORD_EXTENT_SIZE && checkpoint(d) < 0)
            return d->error;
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
            int64_t         pos = offset - RECORD_PREFIX, i = pos / RECORD_EXTENT_SIZE;
            const uint64_t* id = m->ids[i];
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

int64_t record_draft_read(int slot, int64_t off, int64_t size, uint8_t* dst, struct sha256* hash) {
    struct draft* d = &drafts[slot];
    int64_t       r = checkpoint(d);
    if (r < 0)
        return r;
    struct extent_reader cursor = { 0 };
    r = record_extent_read(d->parent, d->manifest, &cursor, off, size, dst, hash);
    record_close(&cursor.window);
    return r;
}

int64_t record_draft_drop(int slot) {
    struct draft* d = &drafts[slot];
    int64_t       r;
    if (!d->parent) {
        /* A refused retirement released the live handle. Retry from the
         * durable slot before reporting that the caller's edit is gone. */
        r = open_journal(0);
        if (r == KV_E_NOTFOUND)
            return 0;
        if (r >= 0)
            r = recover_slot(slot);
    } else {
        if (d->extent)
            cell_assert(cell_space_close(d->extent) == 0);
        r = retire_slot(slot, d->parent);
        memset(d, 0, sizeof *d);
    }
    if (r < 0)
        recovered = 0;
    return r < 0 ? r : 0;
}

int64_t record_draft_finish(int slot, const uint8_t* key, int64_t size, uint32_t flags) {
    struct draft* d = &drafts[slot];
    int64_t       r = checkpoint(d);
    if (r >= 0)
        r = cell_space_prepare(d->manifest);
    if (r >= 0) {
        struct record_entry entry = d->entry;
        d->manifest->size = size;
        entry.size = -size;
        r = set_slot(slot, empty);
        if (r >= 0) {
            r = record_index(key, &entry, d->parent, journal_handle, flags);
            if (r < 0)
                memcpy(journal->slots[slot], d->entry.id, sizeof d->entry.id);
        }
    }
    if (r < 0) {
        record_draft_drop(slot);
        return r;
    }
    cell_assert(cell_space_close(d->parent) == 0);
    memset(d, 0, sizeof *d);
    return r;
}
