/* std.kvts: one session on a disposable inventory or a store. No
 * borrowed G bytes survive a call. Only a direct pull can take WRITE. */
#include "cell/cell.h"

static uint8_t    pages[KV_BLOCK_SIZE] __attribute__((aligned(KV_PAGE_SIZE)));
static struct kv  store;
static struct kvt tree;
static union {
    struct kvts_pull  pull;
    struct kvts_serve serve;
} session;
static enum { IDLE, BUILDING, WALKING, WAITING } phase;
static bool pulling;
static enum { INVENTORY, SNAPSHOT, DIRECT } source;

/* Only the selected account watches a handle between reads. */
static int64_t selected;

/* OWNER is a one-shot proof of identity. Leave no handle or mapping
 * behind to interfere with a subsequent direct pull or retirement. */
bool cell_replica_identify(int64_t grant, void* id) {
    struct sys_space_info info;
    uint64_t              va = cell_space_reserve(grant, 1);
    bool ok = va && !cell_space_snapshot_at(grant, 0, 1, va, &info)
           && !(info.flags & (SYS_SPACE_NEW | SYS_SPACE_DELETING | SYS_SPACE_PRIVATE));
    if (ok)
        memcpy(id, info.id, sizeof info.id);
    cell_assert(!cell_space_close(grant));
    return ok;
}

bool cell_replica_revision(int64_t handle) {
    return selected && handle == selected;
}

void cell_replica_unwatch(void) {
    if (selected) {
        cell_assert(!cell_space_close(selected));
        selected = 0;
    }
}

/* Consume h. Only a successful selected read keeps it, replacing the
 * previous watch after the new snapshot is pinned. */
static int64_t read_root(int64_t h, uint8_t* root, uint64_t* generation) {
    if (h < 0)
        return h;
    struct sys_space_info info;
    uint64_t              va = cell_space_reserve(h, 1);
    int64_t               r = va ? cell_space_snapshot_at(h, 0, 1, va, &info) : SYS_E_FULL;
    if (!r) {
        const uint64_t child = SYS_SPACE_PRIVATE | SYS_SPACE_DELETABLE;
        if ((info.flags & (SYS_SPACE_NEW | SYS_SPACE_DELETING))
            || (generation ? (info.flags & SYS_SPACE_PRIVATE) != 0
                           : (info.flags & child) != child || !info.generation))
            r = SYS_E_INVALID;
    }
    if (!r) {
        uint32_t flags;
        r = !kv_root_hash((const void*)(uintptr_t)va, 0, &flags, root) && (flags & KV_ROOT_TREE);
        if (generation)
            *generation = info.generation;
        else {
            cell_replica_unwatch();
            selected = h;
            return r;
        }
    }
    cell_assert(!cell_space_close(h));
    return r;
}

int64_t cell_replica_root(
    const uint8_t* id, size_t len, uint8_t* root, size_t cap, uint64_t* generation) {
    *generation = 0;
    if (len != 16 || cap != SHA256_SIZE)
        return SYS_E_INVALID;
    uint64_t words[2];
    memcpy(words, id, sizeof words);
    return read_root(cell_space_open(0, words), root, generation);
}

int64_t cell_replica_selected(int64_t grant, uint8_t* root, size_t cap) {
    if (grant <= 0 || cap != SHA256_SIZE)
        return SYS_E_INVALID;
    int64_t h = cell_cap_clone(grant, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DUPLICATE);
    int64_t r = read_root(h, root, NULL);
    if (r == SYS_E_INVALID)
        cell_replica_unwatch();
    return r;
}

static int64_t start(bool pull, uint64_t now, uint64_t replica) {
    pulling = pull;
    kvt_attach(&tree, &store);
    int64_t r;
    if (!pull)
        r = kvts_serve_begin(&session.serve, &tree, 0);
    else if (source == DIRECT)
        r = kvts_pull_begin(&session.pull, &tree, 0, now, replica);
    else
        r = kvts_pull_begin_collect(&session.pull, &tree, 0, now, replica);
    if (r >= 0)
        phase = WALKING;
    return r;
}

static bool compatible(const uint8_t key[SHA256_SIZE]) {
    struct kvt_info info;
    kvt_attach(&tree, &store);
    int64_t reader = kv_begin_read(&store, 0);
    if (reader < 0)
        return false;
    bool valid = kvt_info(&tree, reader, &info) == 0 && info.meta.replica_id
              && info.meta.branch_factor == KVT_BRANCH_FACTOR
              && !memcmp(info.meta.hash_key, key, SHA256_SIZE);
    cell_assert(kv_end_read(&store, reader) == 0);
    return valid;
}

static int64_t open_store(const uint8_t* id, size_t len, bool write, bool collect, int64_t grant) {
    cell_assert(!grant || !write);
    if (phase != IDLE || len != 16)
        return KVTS_E_STATE;
    uint64_t words[2], replica;
    uint8_t  key[SHA256_SIZE];
    memcpy(words, id, sizeof words);
    cell_space_tree_key(words, key, &replica);
    /* A commit between snapshot maps requires an entirely fresh handle. */
    for (uint32_t attempt = 0; attempt < 8; attempt++) {
        int64_t h = grant ? cell_cap_clone(grant, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DUPLICATE)
                          : cell_space_open(0, words);
        if (h < 0)
            return h;
        int64_t r =
            write ? cell_kv_open_prepared(h, &store) : cell_kv_open_snapshot(h, &store, NULL);
        if (r < 0) {
            cell_assert(cell_space_close(h) == 0);
            if (!write && r == KV_E_BUSY)
                continue;
            return r;
        }
        if (grant && !compatible(key)) {
            cell_assert(cell_kv_close(&store) == 0);
            return KVTS_E_KEY;
        }
        source = write ? DIRECT : SNAPSHOT;
        r = start(write || collect, kvt_now_ms(cell_time()), replica);
        if (r < 0)
            cell_assert(cell_kv_close(&store) == 0);
        return r;
    }
    return KV_E_BUSY;
}

int64_t cell_kvts_snapshot(const uint8_t* id, size_t len, bool collect) {
    return open_store(id, len, false, collect, 0);
}

int64_t cell_kvts_pull(const uint8_t* id, size_t len) {
    int64_t prior = cell_record_retry(1);
    int64_t r = open_store(id, len, true, false, 0);
    cell_record_retry(prior);
    return r;
}

int64_t cell_kvts_selected(int64_t grant, const uint8_t* id, size_t len, bool collect) {
    if (grant <= 0)
        return SYS_E_INVALID;
    return open_store(id, len, false, collect, grant);
}

void cell_kvts_cancel(void) {
    if (phase == IDLE || source != SNAPSHOT)
        return;
    if (pulling)
        (void)kvts_pull_finish(&session.pull);
    else
        (void)kvts_serve_end(&session.serve);
    cell_assert(cell_kv_close(&store) == 0);
    phase = IDLE;
}

int64_t cell_kvts_reset(const uint8_t* key, size_t len) {
    if (len != SHA256_SIZE)
        return KV_E_INVALID;
    if (phase != IDLE && source != INVENTORY)
        return KVTS_E_STATE;
    source = INVENTORY;
    phase = IDLE;
    memset(pages, 0, sizeof pages);
    int64_t r = kv_open(&store, pages, 1, 1, 1, 0);
    if (r < 0)
        return r;
    kvt_attach(&tree, &store);
    r = kvt_init(&tree, 0, key, 1, KVT_BRANCH_FACTOR);
    if (r < 0)
        return r;
    r = kvt_begin_write(&tree, 0, 1);
    if (r < 0)
        return r;
    cell_assert(r == KV_WRITER);
    phase = BUILDING;
    return 0;
}

int64_t cell_kvts_insert(const uint8_t* key, size_t len) {
    if (phase != BUILDING || !len || len > KVT_KEY_MAX)
        return KV_E_INVALID;
    return kvt_put_clocked(&tree, KV_WRITER, key, (uint32_t)len, NULL, 0, 1, 0);
}

int64_t cell_kvts_begin(bool pull) {
    if (phase != BUILDING)
        return KVTS_E_STATE;
    phase = IDLE;
    int64_t r = kvt_commit(&tree, KV_WRITER);
    if (r < 0)
        return r;
    return start(pull, 1, 1);
}

int64_t cell_kvts_feed(const uint8_t* frame, size_t len) {
    if (phase != WAITING)
        return KVTS_E_STATE;
    uint32_t size;
    if (len < KVTS_HEADER || len > KVTS_FRAME_MAX)
        return KVTS_E_FRAME;
    memcpy(&size, frame, sizeof size);
    if (size != len)
        return KVTS_E_FRAME;
    phase = WALKING;
    /* Drain any ERROR or REFUSED frame before reporting the engine error. */
    if (source == DIRECT) {
        int64_t prior = cell_record_retry(1);
        (void)kvts_pull_in(&session.pull, frame, size);
        cell_record_retry(prior);
    } else if (pulling)
        (void)kvts_pull_in(&session.pull, frame, size);
    else
        (void)kvts_serve_in(&session.serve, frame, size);
    return 0;
}

/* Result tags match std.kvts. Output is copied before resuming a leaf:
 * the engine owns its bytes only until the next step. */
enum { DONE, INPUT, OUTPUT, KEY, LEAF };

static int64_t finish(uint8_t* dst, int64_t* count) {
    phase = IDLE;
    int64_t r = pulling ? kvts_pull_finish(&session.pull) : kvts_serve_end(&session.serve);
    if (r >= 0 && source == DIRECT) {
        int64_t generation = cell_commit(&store.host, 1, 0);
        if (generation < 0) {
            r = generation;
        } else {
            int64_t reader = kv_begin_read(&store, 0);
            cell_assert(reader >= 0 && kvt_root_hash(&tree, reader, dst) == 0);
            cell_assert(kv_end_read(&store, reader) == 0);
        }
    }
    if (source != INVENTORY)
        cell_assert(cell_kv_close(&store) == 0);
    if (r < 0)
        return r;
    *count = r;
    return DONE;
}

int64_t cell_kvts_next(uint8_t* dst, size_t cap, int64_t* count) {
    *count = 0;
    if (phase != WALKING || cap < KVTS_FRAME_MAX)
        return KVTS_E_STATE;
    struct kvts_pull*  p = &session.pull;
    struct kvts_serve* s = &session.serve;
    *count =
        pulling ? kvts_pull_out(p, dst, KVTS_FRAME_MAX) : kvts_serve_out(s, dst, KVTS_FRAME_MAX);
    if (*count)
        return OUTPUT;
    int64_t status = pulling ? kvts_pull_status(p) : kvts_serve_status(s);
    if (status == KVTS_WORKING) {
        phase = WAITING;
        return INPUT;
    }
    if (pulling && status == KVTS_LEAF) {
        const struct kvts_leaf* leaf = &p->leaf;
        if (source == SNAPSHOT) {
            struct sync_entry h = { leaf->key_len, leaf->entry_len };
            size_t            n = sizeof h + leaf->key_len + leaf->entry_len;
            size_t            bytes = (n + 7) & ~(size_t)7;
            cell_assert(bytes <= KVTS_FRAME_MAX);
            memcpy(dst, &h, sizeof h);
            memcpy(dst + sizeof h, leaf->key, leaf->key_len);
            memcpy(dst + sizeof h + leaf->key_len, leaf->entry, leaf->entry_len);
            memset(dst + n, 0, bytes - n);
            *count = (int64_t)bytes;
            (void)kvts_pull_resume(p);
            return LEAF;
        }
        if (!leaf->key_len || leaf->key_len > KVT_KEY_MAX || leaf->value_len || leaf->tombstone
            || leaf->clock != 1)
            return KVTS_E_FRAME;
        memcpy(dst, leaf->key, leaf->key_len);
        *count = leaf->key_len;
        (void)kvts_pull_resume(p);
        return KEY;
    }
    if (source != DIRECT)
        return finish(dst, count);
    int64_t prior = cell_record_retry(1);
    int64_t r = finish(dst, count);
    cell_record_retry(prior);
    return r;
}
