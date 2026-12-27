/* cell/kv.c: the key-value store in a cell (docs/kv.md 5): lib/kv.c's
 * embedder. A store's space is mapped whole at a run of KV_BLOCKS_MAX slots
 * reserved for it, so that the mapping is contiguous and grows block by
 * block in place: kv_host_grow grows the space by a block and maps it at
 * the end of the run. kv_host_fail is one line and a fault record. One
 * cell maps a store, with WRITE (docs/kv.md decision 8); a mapping without
 * WRITE opens the store for reading. */
#include "cell/cell.h"
#include "cell/kv_internal.h"

_Static_assert(KV_BLOCK_SIZE == SYS_BLOCK_SIZE, "a store's block is the space's");
_Static_assert(KV_BLOCKS_MAX <= SYS_SPACE_SLOTS, "a store's run of slots fits the slot region");
_Static_assert(KV_BLOCKS_MAX <= SYS_SPACE_BLOCKS_MAX, "a store fits a space");

/* Bedrock writes SPACE_MAP's report here: it has to be in the cell's RAM. */
static struct sys_space_info kv_info;

/* Each writable KV reserves KV_BLOCKS_MAX slots. Only writers need a
 * registration. Callers may release a read snapshot with cell_space_unmap. */
#define KV_VIEWS_MAX (SYS_SPACE_SLOTS / KV_BLOCKS_MAX)
static struct kv_view {
    struct kv* store;
    int64_t    handle;
    uint64_t   id[2];
    int        needs_reopen; /* a prior writer grew past this mapping */
} views[KV_VIEWS_MAX];

static struct kv_view* view_of(const struct kv* s) {
    for (size_t i = 0; i < KV_VIEWS_MAX; i++)
        if (views[i].store == s)
            return &views[i];
    return NULL;
}

static int has_other_writer(const struct kv_view* view) {
    for (size_t i = 0; i < KV_VIEWS_MAX; i++)
        if (views[i].store && &views[i] != view && views[i].store->writable
            && !memcmp(views[i].id, view->id, sizeof view->id))
            return 1;
    return 0;
}

/* The default store (cell/cell.h): its handle from the boot info at init,
 * the store itself opened at the first cell_store. */
static int64_t   store_handle;
static struct kv default_store;
static int       default_store_open;
static uint64_t  default_store_id[2]; /* the space's id, from the map's report */
static uint64_t  identity[2];         /* the store's (docs/store.md), from the boot info */

void cell_store_init(int64_t handle, const uint64_t store_identity[2]) {
    cell_assert(handle > 0 && store_handle == 0);
    cell_assert(store_identity[0] != 0 || store_identity[1] != 0); /* Bedrock draws a nonzero one */
    store_handle = handle;
    identity[0] = store_identity[0];
    identity[1] = store_identity[1];
}

static int64_t open_view(
    int64_t handle, struct kv* s, int snapshot, int prepare, struct sys_space_info* info);

static int64_t default_open(int prepare) {
    cell_assert(store_handle > 0);
    if (default_store_open)
        return 0;
    int64_t r = open_view(store_handle, &default_store, 0, prepare, NULL);
    if (r == 0) {
        memcpy(default_store_id, kv_info.id, sizeof default_store_id);
        default_store_open = 1;
    }
    return r;
}

int64_t cell_store_checked(struct kv** result) {
    int64_t r = default_open(1);
    if (r == 0)
        *result = &default_store;
    return r;
}

int64_t cell_store_prepared(struct kv** result) {
    struct kv* s;
    int64_t    r = cell_store_checked(&s);
    if (!r)
        r = cell_space_prepare(s->base);
    if (!r)
        *result = s;
    return r;
}

struct kv* cell_store(void) {
    int64_t r = default_open(0);
    if (r == KV_E_FORMAT)
        kv_host_fail(
            "the default store's meta page is not this runtime's (docs/store.md, "
            "version 2): a store from before K6, or a page that is no store's; delete "
            "the store image (_build/store.img, or an instance's _build/<name>.store.img), "
            "which wipes it");
    cell_assert(r == 0);
    return &default_store;
}

int64_t cell_store_handle(void) {
    cell_assert(store_handle > 0);
    return store_handle;
}

/* ---- The sync Channel (docs/kvr.md 5) ---------------------------------- */

/* The endpoint owns the pending APPLY and its HELLO Memory handle. The store is
 * borrowed until close. For the boot endpoint it opens on the first APPLY. */
static struct {
    int64_t             endpoint;
    int                 boot; /* init keeps its owner Channel until the cell exits */
    struct kv*          store;
    int64_t             space; /* handle at bind, including its reuse generation */
    int64_t             memory;
    int64_t             scratch; /* private stable bytes, allocated on first APPLY */
    uint8_t*            batch;
    uint64_t            seen; /* seq of the last message handled */
    struct sync_message pending;
    cell_sync_admit     admit;
    uint32_t            full;
} sync;
static struct kvt sync_tree;

void cell_sync_init(int64_t handle) {
    cell_assert(handle >= 0 && sync.endpoint == 0);
    sync.endpoint = handle;
    sync.boot = handle != 0;
    if (handle)
        cell_msg_recv(handle, 1);
    sync.store = &default_store;
    sync.space = store_handle;
}

/* The boot binding reserves its default Space even before the KV opens.
 * Obtain the id without formatting the store or disturbing its mappings. */
static int64_t default_alias(const uint64_t id[2]) {
    if (!(default_store_id[0] | default_store_id[1])) {
        int64_t h = cell_cap_clone(store_handle, SYS_RIGHT_READ);
        if (h < 0)
            return h;
        uint64_t              va = cell_space_reserve(h, 1);
        struct sys_space_info info;
        int64_t               r = va ? cell_space_map_at(h, 0, 1, va, &info) : SYS_E_FULL;
        cell_assert(cell_space_close(h) == 0);
        if (r < 0)
            return r;
        memcpy(default_store_id, info.id, sizeof default_store_id);
    }
    return !memcmp(id, default_store_id, sizeof default_store_id) ? SYS_E_BUSY : 0;
}

int64_t cell_sync_bind(struct kv* store) {
    if (sync.endpoint != 0)
        return SYS_E_BUSY;
    if (!store || !store->base || store->host <= 0 || !store->writable)
        return SYS_E_INVALID;
    struct kv_view* view = view_of(store);
    if (!view || view->handle != store->host)
        return SYS_E_INVALID;
    if ((store != &default_store && store->host == store_handle) || view->needs_reopen
        || has_other_writer(view))
        return SYS_E_BUSY;
    /* One APPLY outstanding: one buffered ACK must fit even when the cell
     * has exhausted its pending sends and the peer has no receive credit. */
    uint32_t rights = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
    int64_t  peer;
    int64_t  endpoint = cell_channel_create(1, rights, rights | SYS_RIGHT_TRANSFER, &peer);
    if (endpoint < 0)
        return endpoint;
    sync.endpoint = endpoint;
    cell_msg_recv(endpoint, 1);
    sync.store = store;
    sync.space = store->host;
    return peer;
}

void cell_sync_set_admit(cell_sync_admit admit) {
    cell_assert(sync.endpoint && !sync.boot);
    sync.admit = admit;
}

static void sync_release(void) {
    cell_assert(cell_cap_drop(sync.endpoint) == 0);
    /* Dropping the endpoint stops delivery. A HELLO already in the CQ owns a
     * received Memory handle even if the runtime has yet to see it. Leave an
     * APPLY notice already returned to the program for its cell_event_done. */
    for (uint32_t k = 0, n = 0; n < SYS_CQ_ENTRIES; n++) {
        const struct sys_event* e = cell_event_peek(k);
        if (!e)
            break;
        if ((int64_t)e->endpoint != sync.endpoint
            || (e->kind != SYS_EVENT_CLOSED
                && (e->kind != SYS_EVENT_MESSAGE || e->seq == sync.seen)))
        {
            k++;
            continue;
        }
        cell_assert(e->ncaps <= SYS_MSG_CAPS);
        for (uint32_t i = 0; i < e->ncaps; i++)
            cell_assert(cell_cap_drop((int64_t)e->caps[i]) == 0);
        cell_event_remove(k);
    }
    if (sync.memory)
        cell_assert(cell_cap_drop(sync.memory) == 0);
    if (sync.scratch)
        cell_assert(cell_cap_drop(sync.scratch) == 0);
    memset(&sync, 0, sizeof sync);
}

int64_t cell_sync_close(void) {
    if (!sync.endpoint)
        return SYS_E_INVALID;
    if (sync.boot)
        return SYS_E_BUSY;
    sync_release();
    return 0;
}

int64_t cell_sync_endpoint(void) {
    return sync.endpoint;
}

static int sync_ack(int64_t applied, uint64_t generation) {
    struct sync_message ack = {
        .kind = SYNC_ACK, .count = sync.full, .applied = applied, .generation = generation
    };
    int64_t r = cell_msg_send(sync.endpoint, &ack, sizeof ack, NULL, 0, 0);
    if (r < 0 && r != SYS_E_CLOSED) {
        sync_release(); /* the Channel can no longer carry the result */
        return 2;
    }
    return 1;
}

/* Decode the next entry from the private batch copy. Advance by its padded size. */
static int64_t sync_entry(
    uint64_t*         at,
    uint64_t          bytes,
    const uint8_t     hash_key[SHA256_SIZE],
    const uint8_t**   key,
    uint32_t*         key_len,
    struct kvt_entry* e) {
    struct sync_entry h;
    if (*at + sizeof h > bytes)
        return KV_E_CORRUPT;
    memcpy(&h, sync.batch + *at, sizeof h);
    uint64_t n = sizeof h + h.key_len + h.entry_len;
    if (h.key_len > KVT_KEY_MAX || h.entry_len > KVTS_FRAME_MAX || *at + n > bytes)
        return KV_E_CORRUPT;
    *key = sync.batch + *at + sizeof h;
    *key_len = h.key_len;
    if (!kvt_leaf_check(&sync_tree, hash_key, *key, h.key_len, *key + h.key_len, h.entry_len, e))
        return KV_E_CORRUPT;
    *at += (n + 7) & ~(uint64_t)7;
    return 0;
}

/* Return one for a winner, zero for a leaf already superseded. */
static int64_t merge_leaf(
    int64_t w, const uint8_t* key, uint32_t klen, const struct kvt_entry* remote) {
    struct kvt_entry local;
    int64_t          r = kvt_get(&sync_tree, w, key, klen, &local);
    if (r < 0 && r != KV_E_NOTFOUND)
        return r;
    if (local.hash
        && (remote->clock < local.clock
            || (remote->clock == local.clock
                && memcmp(remote->hash, local.hash, SHA256_SIZE) <= 0)))
        return 0;
    if (sync.admit) {
        r = sync.admit(&sync_tree, w, key, klen, &local, remote);
        if (r == KV_E_FULL) {
            sync.full = 1;
            return 0;
        }
        if (r < 0)
            return r;
    }
    r = kvt_put_clocked(
        &sync_tree,
        w,
        key,
        klen,
        remote->value,
        remote->value_len,
        remote->clock,
        remote->tombstone);
    return r < 0 ? r : 1;
}

/* The batch by the owner's rule in one merge transaction, the store then
 * committed alone: the entries applied, or an error. Every entry is checked before the
 * transaction begins, so nothing is half applied. */
static int64_t sync_merge(struct kv* s, const struct sync_message* m, uint64_t* generation) {
    kvt_attach(&sync_tree, s);
    int64_t         r = kv_begin_read(s, 0);
    struct kvt_info info;
    if (r < 0) {
        return r;
    }
    int64_t tree = kvt_info(&sync_tree, r, &info);
    cell_assert(kv_end_read(s, r) == 0);
    if (tree < 0) {
        return tree; /* no tree here: the replicator should not have sent */
    }
    uint64_t at = 0;
    uint64_t clock = 0;
    for (uint32_t i = 0; i < m->count; i++) { /* pass 1: whole, well formed, the highest clock */
        const uint8_t*   key;
        uint32_t         klen;
        struct kvt_entry e;
        r = sync_entry(&at, m->bytes, info.meta.hash_key, &key, &klen, &e);
        if (r < 0) {
            return r;
        }
        if (e.clock > clock) {
            clock = e.clock;
        }
    }
    if (at != m->bytes)
        return KV_E_CORRUPT;
    if (sync.admit) {
        r = cell_replica_reclaim(s);
        if (r < 0)
            return r;
    }
    int64_t w = kvt_begin_merge(&sync_tree, 0, kvt_now_ms(cell_time()), clock);
    if (w < 0) {
        return w;
    }
    at = 0;
    int64_t applied = 0;
    for (uint32_t i = 0; i < m->count; i++) { /* pass 2: last writer wins */
        const uint8_t*   key;
        uint32_t         klen;
        struct kvt_entry remote;
        cell_assert(sync_entry(&at, m->bytes, info.meta.hash_key, &key, &klen, &remote) == 0);
        r = merge_leaf(w, key, klen, &remote);
        if (r < 0) {
            if (sync_tree.w.open)
                cell_assert(kvt_abort(&sync_tree, w) == 0);
            return r;
        }
        applied += r;
    }
    uint8_t before[KV_PAGE_SIZE];
    memcpy(before, s->base, sizeof before);
    r = kvt_commit(&sync_tree, w);
    if (r < 0) {
        return r;
    }
    int64_t g = cell_commit(&sync.space, 1, sync.admit ? SYS_COMMIT_SYNC : 0);
    if (g < 0) {
        memcpy(s->base, before, sizeof before);
        w = kv_begin_write(s, 0); /* return any newly grown blocks to the free set */
        cell_assert(w >= 0 && kv_abort(s, w) == 0);
        return g;
    }
    *generation = (uint64_t)g;
    return applied;
}

/* An APPLY now, or kept for cell_sync_idle while the writer is open. */
static int sync_take(const struct sync_message* m) {
    struct kv* s = sync.store;
    if (s->writer.open) {
        sync.pending = *m;
        return 2;
    }
    int64_t prior = sync.boot ? cell_record_retry(1) : 0;
    sync.full = 0;
    uint64_t generation = 0;
    int64_t  applied = s->host == sync.space ? cell_space_prepare(s->base) : SYS_E_INVALID;
    if (applied == 0) {
        int64_t (*prepare)(const void*) = s->prepare;
        s->prepare = cell_space_prepare;
        applied = sync_merge(s, m, &generation);
        s->prepare = prepare;
        applied = cell_replica_settle(s, applied);
    }
    if (sync.boot)
        cell_record_retry(prior);
    sync.pending.kind = 0;
    return sync_ack(applied, generation);
}

/* Read the peer's Memory without mapping it. Both validation passes and
 * deferred retry see only this private copy. A quota refusal is retryable. */
static int64_t copy_batch(uint64_t bytes) {
    if (!sync.scratch) {
        int64_t h = cell_mem_create(SYNC_BATCH_SIZE);
        if (h < 0)
            return h;
        sync.batch = cell_mem_map(h, NULL);
        if (!sync.batch) {
            cell_assert(cell_cap_drop(h) == 0);
            return SYS_E_FULL;
        }
        sync.scratch = h;
    }
    for (uint64_t off = 0; off < bytes; off += SYS_MEM_COPY_MAX) {
        uint64_t n = bytes - off;
        if (n > SYS_MEM_COPY_MAX)
            n = SYS_MEM_COPY_MAX;
        if (!cell_mem_copy(sync.memory, (int64_t)off, sync.batch + off, (int64_t)n, SYS_RIGHT_READ))
            return SYS_E_RIGHTS;
    }
    return 0;
}

static int sync_invalid(const struct sys_event* e) {
    for (uint32_t i = 0; i < e->ncaps; i++)
        cell_assert(cell_cap_drop((int64_t)e->caps[i]) == 0);
    sync_release();
    return 2;
}

int cell_sync_event(const struct sys_event* e) {
    if (!sync.endpoint || (int64_t)e->endpoint != sync.endpoint)
        return 0;
    if (e->kind == SYS_EVENT_CLOSED)
        return 2;
    if (e->kind != SYS_EVENT_MESSAGE)
        return 0;
    if (sync.seen == e->seq)
        return 1;
    sync.seen = e->seq;
    cell_msg_recv(sync.endpoint, 1);
    struct sync_message m;
    if (e->size != sizeof m)
        return sync_invalid(e);
    memcpy(&m, e->payload, sizeof m);
    if (m.applied || m.generation)
        return sync_invalid(e);
    if (m.kind == SYNC_HELLO) {
        if (e->ncaps != 1 || sync.memory || m.count || m.bytes)
            return sync_invalid(e);
        int64_t h = (int64_t)e->caps[0];
        uint8_t byte;
        if (hcall(SYS_OP_MEM_MAP, h, 0, 0, 0, 0, 0) != SYNC_BATCH_SIZE
            || !cell_mem_copy(h, 0, &byte, 1, SYS_RIGHT_READ))
            return sync_invalid(e);
        sync.memory = h;
        return 2;
    }
    if (m.kind != SYNC_APPLY || e->ncaps || !sync.memory || sync.pending.kind)
        return sync_invalid(e);
    if (!m.count || m.bytes > SYNC_BATCH_SIZE || m.bytes % 8
        || m.count > m.bytes / (sizeof(struct sync_entry) + 1 + KVT_HEADER))
        return sync_ack(KV_E_CORRUPT, 0);
    if (sync.boot) {
        int64_t prior = cell_record_retry(1);
        int64_t r = default_store_open ? 0 : default_open(1);
        cell_record_retry(prior);
        if (r < 0)
            return sync_ack(r, 0);
        if (!sync.store->writable)
            return sync_ack(KV_E_READONLY, 0);
    }
    int64_t r = copy_batch(m.bytes);
    return r < 0 ? sync_ack(r, 0) : sync_take(&m);
}

void cell_sync_idle(void) {
    if (sync.pending.kind && !sync.store->writer.open)
        (void)sync_take(&sync.pending);
}

void cell_store_id(uint64_t id[2]) {
    (void)cell_store(); /* the id comes with the open */
    id[0] = default_store_id[0];
    id[1] = default_store_id[1];
}

/* The tree's hash key and replica id (docs/kvt.md 5, decision 12): the
 * key is SHA-256 of the store's space id, which Bedrock made random and
 * unguessable, under a salt, so that the same binary's store is one tree
 * in every Garden; the replica id is the first word of SHA-256 of the id,
 * another salt and the store's identity, so that two Gardens holding that
 * tree are two replicas of it. */
void cell_space_tree_key(
    const uint64_t id[2], uint8_t hash_key[SHA256_SIZE], uint64_t* replica_id) {
    cell_assert(identity[0] != 0 || identity[1] != 0); /* set before cell_main */
    uint8_t in[16 + 24 + 16];
    uint8_t out[SHA256_SIZE];
    memcpy(in, id, 16);
    memcpy(in + 16, "garden tree key", 15);
    sha256(in, 31, hash_key);
    memcpy(in + 16, "garden tree replica id", 22);
    memcpy(in + 38, identity, 16);
    sha256(in, 54, out);
    memcpy(replica_id, out, 8);
}

void cell_store_tree_key(uint8_t hash_key[SHA256_SIZE], uint64_t* replica_id) {
    (void)cell_store(); /* the id comes with the open */
    cell_space_tree_key(default_store_id, hash_key, replica_id);
}

int64_t cell_kv_open_prepared(int64_t handle, struct kv* s) {
    int64_t r = open_view(handle, s, 0, 1, NULL);
    if (!r)
        s->prepare = cell_space_prepare;
    return r;
}

int64_t cell_kv_open(int64_t handle, struct kv* s) {
    return open_view(handle, s, 0, 0, NULL);
}

static int64_t open_view(
    int64_t handle, struct kv* s, int snapshot, int prepare, struct sys_space_info* info) {
    /* Failed opens unmap the whole handle. Reject reuse before reserving
     * any slots, so that a failed second open cannot unmap the first. */
    if (!s)
        return SYS_E_INVALID;
    if (sync.boot && s != &default_store && handle == store_handle)
        return SYS_E_BUSY;
    for (size_t i = 0; i < KV_VIEWS_MAX; i++)
        if (views[i].store == s || (views[i].store && views[i].handle == handle))
            return SYS_E_BUSY;
    uint64_t va = cell_space_reserve(handle, KV_BLOCKS_MAX);
    if (!va)
        return SYS_E_FULL;
    int64_t (*map)(int64_t, uint64_t, uint64_t, uint64_t, struct sys_space_info*) =
        snapshot ? cell_space_snapshot_at : cell_space_map_at;
    int64_t r = map(handle, 0, 1, va, &kv_info);
    if (r == 0 && kv_info.blocks > KV_BLOCKS_MAX)
        r = SYS_E_INVALID;
    int             writable = r == 0 && !snapshot && (kv_info.rights & SYS_RIGHT_WRITE);
    struct kv_view* bound = sync.endpoint ? view_of(sync.store) : NULL;
    if (writable && bound && !memcmp(bound->id, kv_info.id, sizeof bound->id)) {
        r = SYS_E_BUSY;
    } else if (writable && s != &default_store && handle != store_handle) {
        /* The permanent default KV cannot be reopened to catch up with an
         * alias that grew past its mapping. Keep its writable view unique. */
        r = default_alias(kv_info.id);
    }
    if (r == 0 && kv_info.blocks > 1) {
        struct sys_space_info rest;
        r = map(handle, 1, kv_info.blocks - 1, va + SYS_BLOCK_SIZE, &rest);
        if (r == 0 && snapshot && rest.generation != kv_info.generation)
            r = KV_E_BUSY;
    }
    /* MAP is lazy. Check the load before even testing for a blank
     * header. An existing index opens without a write reservation. */
    if (r == 0 && prepare) {
        static const uint8_t zero[KV_PAGE_SIZE];
        r = hcall(SYS_OP_SPACE_PREPARE, va, SYS_RIGHT_READ, 0, 0, 0, 0);
        if (!r && writable && !memcmp((void*)(uintptr_t)va, zero, sizeof zero))
            r = cell_space_prepare((void*)(uintptr_t)va);
    }
    if (r == 0) {
        if (info)
            *info = kv_info;
        r = kv_open(
            s,
            (void*)(uintptr_t)va,
            (uint32_t)kv_info.blocks,
            KV_BLOCKS_MAX,
            (uint32_t)writable,
            handle);
    }
    if (r < 0) {
        cell_space_unmap(handle);
    } else if (writable) {
        struct kv_view* view = view_of(NULL);
        cell_assert(view != NULL); /* each writer reserved a full slot run */
        view->store = s;
        view->handle = handle;
        memcpy(view->id, kv_info.id, sizeof view->id);
    }
    return r;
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

int64_t cell_kv_get_inline_snapshot(
    int64_t owner, const uint8_t* key, uint32_t key_size, void* value, uint32_t size) {
    int64_t h = cell_cap_clone(owner, SYS_RIGHT_READ);
    if (h < 0)
        return h;
    struct index_reader reader = { .handle = h };
    int64_t r = kv_get_inline_snapshot(index_block, &reader, key, key_size, value, size);
    cell_assert(cell_space_close(h) == 0);
    return r;
}

/* A load through a fault would end the cell on a block that cannot be
 * read. Ask for each block first, which gives the error back. It costs one
 * call when the block is resident. */
static int64_t mapped_block(void* ctx, uint32_t block, uint8_t** bytes) {
    struct kv* s = ctx;
    cell_assert(block < s->blocks); /* the caller checks a page against the meta page's count */
    uint8_t* at = s->base + (uint64_t)block * KV_BLOCK_SIZE;
    int64_t  r = hcall(SYS_OP_SPACE_PREPARE, (uint64_t)(uintptr_t)at, SYS_RIGHT_READ, 0, 0, 0, 0);
    if (r < 0)
        return r;
    *bytes = at;
    return s->blocks;
}

int64_t cell_kv_get_inline(
    struct kv* s, const uint8_t* key, uint32_t key_size, void* value, uint32_t size) {
    return kv_get_inline_snapshot(mapped_block, s, key, key_size, value, size);
}

int64_t cell_kv_open_snapshot(int64_t handle, struct kv* s, struct sys_space_info* info) {
    return open_view(handle, s, 1, 0, info);
}

int64_t cell_kv_close(struct kv* s) {
    if (s == &default_store)
        return SYS_E_BUSY;
    if (!s || !s->base || s->host <= 0)
        return SYS_E_INVALID;
    cell_assert(!s->writer.open && s->readers_open == 0);
    if (sync.endpoint && sync.store == s)
        sync_release();
    int64_t handle = s->host;
    if (s->writable) {
        struct kv_view* view = view_of(s);
        cell_assert(view && view->handle == handle);
        for (size_t i = 0; i < KV_VIEWS_MAX; i++)
            if (views[i].store && views[i].store->writable && views[i].store->blocks < s->blocks
                && !memcmp(views[i].id, view->id, sizeof view->id))
                views[i].needs_reopen = 1;
        memset(view, 0, sizeof *view);
    }
    s->base = NULL;
    s->blocks = 0;
    s->host = 0;
    if (handle == store_handle) {
        cell_space_unmap(handle);
        return 0; /* a caller that opened the boot handle borrowed it */
    }
    return cell_space_close(handle);
}

int64_t kv_host_grow(struct kv* s) {
    uint64_t va = (uint64_t)(uintptr_t)s->base + (uint64_t)s->blocks * SYS_BLOCK_SIZE;
    /* GROW can succeed while MAP has no free window. Map that existing
     * block on retry. An out-of-range block gives INVALID before Bedrock checks
     * its window quota (SYS_OP_SPACE_MAP). */
    int64_t r = cell_space_map_at(s->host, s->blocks, 1, va, NULL);
    if (r == SYS_E_INVALID) {
        int64_t n = cell_space_grow(s->host, 1);
        if (n < 0)
            return n == SYS_E_DISK_FULL ? n : KV_E_FULL;
        cell_assert((uint64_t)n == (uint64_t)s->blocks + 1);
        r = cell_space_map_at(s->host, s->blocks, 1, va, NULL);
    }
    return r < 0 ? KV_E_FULL : r;
}

int64_t kv_host_discard(struct kv* s, const uint64_t free_blocks[KV_BLOCKS_MAX / 64]) {
    struct sys_block_range ranges[KV_BLOCKS_MAX / 2];
    uint32_t               count = 0;
    for (uint32_t b = 1; b < s->blocks; b++) {
        if (!(free_blocks[b / 64] & (SYS_U64(1) << (b % 64))))
            continue;
        if (count && b == ranges[count - 1].first + ranges[count - 1].count)
            ranges[count - 1].count++;
        else
            ranges[count++] = (struct sys_block_range){ b, 1 };
    }
    int64_t r = count ? cell_space_discard(s->host, ranges, count) : 0;
    return r == SYS_E_FULL ? KV_E_FULL : r;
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
    __builtin_trap();
}
