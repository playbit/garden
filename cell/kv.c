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
static uint64_t  identity[2];         /* the store's (docs/store.md), from the boot info */

void cell_store_init(int64_t handle, const uint64_t store_identity[2]) {
    cell_assert(handle > 0 && store_handle == 0);
    cell_assert(store_identity[0] != 0 || store_identity[1] != 0); /* sv draws a nonzero one */
    store_handle = handle;
    identity[0] = store_identity[0];
    identity[1] = store_identity[1];
}

static int64_t open_live(int64_t handle, struct kv* s, int prepare);

static int64_t default_open(int prepare) {
    cell_assert(store_handle > 0);
    if (default_store_open)
        return prepare ? cell_space_prepare(default_store.base) : 0;
    int64_t r = open_live(store_handle, &default_store, prepare);
    if (r == 0) {
        memcpy(default_store_id, kv_info.id, sizeof default_store_id);
        default_store_open = 1;
    }
    return r;
}

int64_t cell_store_prepared(struct kv** result) {
    int64_t r = default_open(1);
    if (r == 0)
        *result = &default_store;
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

/* The endpoint owns the pending APPLY and its HELLO mapping. The store is
 * borrowed until close. For the boot endpoint it opens on the first APPLY. */
static struct {
    int64_t             endpoint;
    int                 boot; /* init keeps its owner Channel until the cell exits */
    struct kv*          store;
    int64_t             space; /* handle at bind, including its reuse generation */
    int64_t             memory;
    const uint8_t*      batch;
    uint64_t            size;
    uint64_t            seen; /* seq of the last message handled */
    struct sync_message pending;
} sync;
static struct kvt sync_tree;

void cell_sync_init(int64_t handle) {
    cell_assert(handle >= 0 && sync.endpoint == 0);
    sync.endpoint = handle;
    sync.boot = handle != 0;
    sync.store = &default_store;
    sync.space = store_handle;
}

int64_t cell_sync_bind(struct kv* store) {
    if (sync.endpoint != 0)
        return SYS_E_BUSY;
    if (!store || !store->base || store->host <= 0 || !store->writable)
        return SYS_E_INVALID;
    /* One APPLY outstanding: one buffered ACK must fit even when the cell
     * has exhausted its pending sends and the peer has no receive credit. */
    uint32_t rights = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
    int64_t  peer;
    int64_t  endpoint = cell_channel_create(1, rights, rights | SYS_RIGHT_TRANSFER, &peer);
    if (endpoint < 0)
        return endpoint;
    sync.endpoint = endpoint;
    sync.store = store;
    sync.space = store->host;
    return peer;
}

int64_t cell_sync_close(void) {
    if (!sync.endpoint)
        return SYS_E_INVALID;
    if (sync.boot)
        return SYS_E_BUSY;
    cell_assert(cell_cap_drop(sync.endpoint) == 0);
    /* Dropping the endpoint stops delivery. A HELLO already in the CQ owns a
     * received Memory handle even if the runtime has yet to see it. Leave an
     * APPLY notice already returned to the program for its cell_event_done. */
    for (uint32_t k = 0, n = 0; n < SYS_CQ_ENTRIES; n++) {
        const struct sys_event* e = cell_event_peek(k);
        if (!e)
            break;
        if (e->kind != SYS_EVENT_MESSAGE || (int64_t)e->endpoint != sync.endpoint
            || e->seq == sync.seen)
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
    memset(&sync, 0, sizeof sync);
    return 0;
}

int64_t cell_sync_endpoint(void) {
    return sync.endpoint;
}

static void sync_ack(int64_t applied, uint64_t generation) {
    struct sync_message ack = { .kind = SYNC_ACK, .applied = applied, .generation = generation };
    int64_t             r = cell_msg_send(sync.endpoint, &ack, sizeof ack, NULL, 0, 0);
    cell_assert(r >= 0 || r == SYS_E_CLOSED); /* the peer may have exited during a deferred APPLY */
}

/* Entry i of the batch at *at: its key and entry bytes checked against
 * the tree's key, parsed into e; *at moves on. 0, or KV_E_CORRUPT. */
static int64_t sync_entry(
    uint64_t*         at,
    uint64_t          bytes,
    const uint8_t     hash_key[SHA256_SIZE],
    const uint8_t**   key,
    uint32_t*         key_len,
    const uint8_t**   entry,
    uint32_t*         entry_len,
    struct kvt_entry* e) {
    struct sync_entry h;
    if (*at + sizeof h > bytes) {
        return KV_E_CORRUPT;
    }
    memcpy(&h, sync.batch + *at, sizeof h);
    uint64_t n = sizeof h + h.key_len + h.entry_len;
    if (h.key_len > KVT_KEY_MAX || h.entry_len > KVTS_FRAME_MAX || *at + n > bytes) {
        return KV_E_CORRUPT;
    }
    *key = sync.batch + *at + sizeof h;
    *key_len = h.key_len;
    *entry = *key + h.key_len;
    *entry_len = h.entry_len;
    if (!kvt_leaf_check(&sync_tree, hash_key, *key, *key_len, *entry, *entry_len, e)) {
        return KV_E_CORRUPT;
    }
    *at += (n + 7) & ~(uint64_t)7;
    return 0;
}

/* The batch by the owner's rule in one merge transaction, the store then
 * committed alone: the entries applied, or an error; KV_E_BUSY when the
 * program holds the writer. Every entry is checked before the
 * transaction begins, so nothing is half applied. */
static int64_t sync_apply(struct kv* s, const struct sync_message* m, uint64_t* generation) {
    if (s->host != sync.space || sync.batch == NULL || m->bytes > sync.size) {
        return KV_E_INVALID;
    }
    if (s->writer.open) {
        return KV_E_BUSY;
    }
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
        const uint8_t*   entry;
        uint32_t         klen;
        uint32_t         elen;
        struct kvt_entry e;
        r = sync_entry(&at, m->bytes, info.meta.hash_key, &key, &klen, &entry, &elen, &e);
        if (r < 0) {
            return r;
        }
        if (e.clock > clock) {
            clock = e.clock;
        }
    }
    int64_t w = kvt_begin_merge(&sync_tree, 0, kvt_now_ms(cell_time()), clock);
    if (w < 0) {
        return w;
    }
    at = 0;
    int64_t applied = 0;
    for (uint32_t i = 0; i < m->count; i++) { /* pass 2: last writer wins */
        const uint8_t*   key;
        const uint8_t*   entry;
        uint32_t         klen;
        uint32_t         elen;
        struct kvt_entry remote;
        struct kvt_entry local;
        cell_assert(
            sync_entry(&at, m->bytes, info.meta.hash_key, &key, &klen, &entry, &elen, &remote)
            == 0);
        r = kvt_get(&sync_tree, w, key, klen, &local);
        cell_assert(r >= 0 || r == KV_E_NOTFOUND);
        if (r >= 0 || local.hash != NULL) {
            int wins = remote.clock != local.clock
                         ? remote.clock > local.clock
                         : memcmp(remote.hash, local.hash, 32) > 0;
            if (!wins) {
                continue;
            }
        }
        r = kvt_put_clocked(
            &sync_tree,
            w,
            key,
            klen,
            remote.value,
            remote.value_len,
            remote.clock,
            remote.tombstone);
        if (r < 0) {
            if (sync_tree.w.open)
                cell_assert(kvt_abort(&sync_tree, w) == 0);
            return r;
        }
        applied++;
    }
    r = kvt_commit(&sync_tree, w);
    if (r < 0) {
        return r;
    }
    int64_t g = cell_commit(&sync.space, 1, 0);
    if (g < 0) {
        return g;
    }
    *generation = (uint64_t)g;
    return applied;
}

/* An APPLY now, or kept for cell_sync_idle while the writer is open. */
static int sync_take(const struct sync_message* m) {
    uint64_t generation = 0;
    int64_t  applied = sync_apply(sync.store, m, &generation);
    if (applied == KV_E_BUSY) {
        sync.pending = *m;
        return 2; /* no notice: it was not applied yet */
    }
    sync.pending.kind = 0;
    sync_ack(applied, generation);
    return 1;
}

int cell_sync_event(const struct sys_event* e) {
    if (sync.endpoint == 0 || e->kind != SYS_EVENT_MESSAGE || (int64_t)e->endpoint != sync.endpoint)
    {
        return 0;
    }
    if (sync.seen == e->seq) {
        return 1; /* handled when it was first seen: the program's notice */
    }
    sync.seen = e->seq; /* not its place: cell_event_remove may move it */
    struct sync_message m;
    cell_assert(e->size == sizeof m); /* the replicator's: a bug on one side otherwise */
    memcpy(&m, e->payload, sizeof m);
    if (m.kind == SYNC_HELLO) {
        struct sys_mem_info info;
        cell_assert(e->ncaps != 0 && sync.batch == NULL);
        sync.memory = (int64_t)e->caps[0];
        sync.batch = cell_mem_map(sync.memory, &info);
        cell_assert(sync.batch != NULL);
        sync.size = info.size;
        return 2;
    }
    cell_assert(m.kind == SYNC_APPLY && !sync.pending.kind);
    if (sync.store == &default_store && !default_store_open)
        (void)cell_store();
    return sync_take(&m);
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
 * key is SHA-256 of the store's space id, which sv made random and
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
    return open_live(handle, s, 1);
}

int64_t cell_kv_open(int64_t handle, struct kv* s) {
    return open_live(handle, s, 0);
}

static int64_t open_live(int64_t handle, struct kv* s, int prepare) {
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
    if (r == 0 && prepare)
        r = cell_space_prepare((void*)(uintptr_t)va);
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

int64_t cell_kv_open_snapshot(int64_t handle, struct kv* s, struct sys_space_info* info) {
    uint64_t va = cell_space_reserve(handle, KV_BLOCKS_MAX);
    if (va == 0) {
        return SYS_E_FULL;
    }
    struct sys_space_info rest;
    int64_t r = cell_space_snapshot_at(handle, 0, 1, va, &kv_info); /* block 0's report: the size */
    if (r == 0 && kv_info.blocks > KV_BLOCKS_MAX) {
        r = SYS_E_INVALID;
    }
    if (r == 0 && kv_info.blocks > 1) {
        r = cell_space_snapshot_at(handle, 1, kv_info.blocks - 1, va + SYS_BLOCK_SIZE, &rest);
        if (r == 0 && rest.generation != kv_info.generation) {
            r = KV_E_BUSY; /* a commit between the two maps: two revisions, not one */
        }
    }
    if (r == 0) {
        if (info != NULL)
            *info = kv_info;
        r = kv_open(s, (void*)(uintptr_t)va, (uint32_t)kv_info.blocks, KV_BLOCKS_MAX, 0, handle);
    }
    if (r < 0) {
        cell_space_unmap(handle);
    }
    return r;
}

int64_t cell_kv_close(struct kv* s) {
    cell_assert(s->host > 0 && !s->writer.open && s->readers_open == 0);
    if (sync.endpoint && sync.store == s) {
        int64_t r = cell_sync_close();
        if (r < 0)
            return r;
    }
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
