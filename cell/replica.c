/* One owner-selected KVT in a private child Space. The caller persists the
 * new child's ID before its first flush and fences selection before retirement.
 */
#include "cell/kv_internal.h"
#include "cell/kvr.h"

static struct kv  replica;
static struct kvt tree;

#define VAULT_LIMITS 5 /* default plus the four live client slots */
struct vault_limit {
    uint8_t  owner[16];
    uint32_t items, bytes; /* remaining budget after counting local-only rows */
};
static struct vault_limit limits[VAULT_LIMITS];
static uint32_t           limit_count;
static int                quota_refused;

static const struct vault_limit* budget(
    const struct vault_limit* table, uint32_t count, const uint8_t owner[16]) {
    for (uint32_t i = 1; i < count; i++)
        if (!memcmp(table[i].owner, owner, 16))
            return &table[i];
    return table;
}

static int increased(const struct vault_limit* before, const struct vault_limit* after) {
    return after->items > before->items || after->bytes > before->bytes;
}

int64_t cell_replica_limits(const uint8_t* data, size_t size) {
    if (!size || size > sizeof limits || size % sizeof limits[0])
        return SYS_E_INVALID;
    struct vault_limit next[VAULT_LIMITS];
    uint32_t           count = (uint32_t)(size / sizeof *next);
    memcpy(next, data, size);
    int retry = 0;
    if (quota_refused) {
        retry = increased(limits, next);
        for (uint32_t i = 1; i < count; i++)
            retry |= increased(budget(limits, limit_count, next[i].owner), &next[i]);
        for (uint32_t i = 1; i < limit_count; i++)
            retry |= increased(&limits[i], budget(next, count, limits[i].owner));
    }
    memcpy(limits, next, size);
    limit_count = count;
    if (retry)
        quota_refused = 0;
    return retry;
}

/* Count a single compartment in the supplied reader or merge writer. */
static int64_t usage(struct kvt* t, int64_t rd, const uint8_t* prefix, size_t len, int64_t* bytes) {
    struct kvt_cursor cursor;
    int64_t           count = 0;
    *bytes = 0;
    int64_t r = kvt_seek(t, rd, &cursor, prefix, (uint32_t)len);
    /* At least one physical byte for every leaf in a bounded KV. */
    for (uint64_t steps = 0; steps < (uint64_t)KV_PAGES_MAX * KV_PAGE_SIZE; steps++) {
        if (r != 0)
            return r == KV_E_NOTFOUND ? count : r;
        if (cursor.key_len < len || memcmp(cursor.key, prefix, len))
            return count;
        count++;
        *bytes += cursor.e.value_len;
        r = kvt_next(t, &cursor);
    }
    return KV_E_CORRUPT;
}

static int64_t admit(
    struct kvt*             t,
    int64_t                 w,
    const uint8_t*          key,
    uint32_t                kn,
    const struct kvt_entry* old,
    const struct kvt_entry* row) {
    if (kn != 48 || !limit_count)
        return KV_E_FORMAT;
    if (row->tombstone)
        return 0;
    const uint32_t overhead = 50; /* authenticated kind/use, 32-byte salt and 16-byte tag */
    if (row->value_len < overhead || row->value_len > overhead + 1024)
        return KV_E_FORMAT;
    if (old->value && old->value_len >= row->value_len)
        return 0;
    const struct vault_limit* limit = budget(limits, limit_count, key);
    int64_t                   bytes;
    int64_t                   n = usage(t, w, key, 16, &bytes);
    if (n < 0)
        return n;
    int64_t added = old->value ? 0 : 1;
    bytes += (int64_t)row->value_len - (int64_t)old->value_len - (n + added) * overhead;
    if (n + added > limit->items || bytes > limit->bytes) {
        quota_refused = 1;
        return KV_E_FULL;
    }
    return 0;
}

int64_t cell_replica_open(const uint8_t* logical, size_t ln, uint8_t* id, size_t size, int create) {
    if (ln != 16 || size != 16)
        return SYS_E_INVALID;
    if (replica.host)
        return SYS_E_BUSY;
    uint64_t physical[2], logical_id[2], ignored, replica_id;
    uint8_t  hash[SHA256_SIZE];
    memcpy(logical_id, logical, 16);
    memcpy(physical, id, 16);
    cell_space_tree_key(logical_id, hash, &ignored);
    int64_t h = create ? cell_space_create(cell_store_handle(), 1, SYS_SPACE_PRIVATE, physical)
                       : cell_space_open(cell_store_handle(), physical);
    if (h < 0)
        return h;
    int64_t r = cell_kv_open_prepared(h, &replica);
    if (r < 0) {
        /* kv_open can reject the metadata after recording the mapping. The
         * runtime already unmapped it and registered no writable view. */
        replica.base = NULL;
        replica.host = 0;
        cell_assert(!cell_space_close(h));
        return r;
    }
    kvt_attach(&tree, &replica);
    if (create) {
        r = hcall(SYS_OP_RANDOM, (uintptr_t)&replica_id, sizeof replica_id, 0, 0, 0, 0);
        if (r == 0 && replica_id)
            r = kvt_init(&tree, 0, hash, replica_id, KVT_BRANCH_FACTOR);
        else if (r == 0)
            r = SYS_E_BUSY;
    } else {
        struct kvt_info info;
        int64_t         reader = kv_begin_read(&replica, 0);
        r = reader;
        if (reader >= 0) {
            r = kvt_info(&tree, reader, &info);
            cell_assert(!kv_end_read(&replica, reader));
            if (r >= 0
                && (memcmp(info.meta.hash_key, hash, sizeof hash)
                    || info.meta.branch_factor != KVT_BRANCH_FACTOR))
                r = KV_E_FORMAT;
        }
    }
    if (r < 0) {
        cell_assert(!cell_kv_close(&replica));
        return r;
    }
    quota_refused = 0;
    if (create)
        memcpy(id, physical, 16);
    return 0;
}

int64_t cell_replica_publish(
    int64_t port, uint64_t generation, const uint8_t* logical, size_t size) {
    if (!port || !replica.host || !generation || size != 16)
        return SYS_E_INVALID;
    if (cell_sync_endpoint() && cell_sync_close() < 0)
        return SYS_E_BUSY;
    int64_t apply = cell_sync_bind(&replica);
    if (apply < 0)
        return apply;
    cell_sync_set_admit(admit);
    int64_t snapshot = cell_cap_clone(replica.host, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DELEGATE);
    int64_t r = snapshot;
    if (snapshot >= 0) {
        struct kvr_select msg = { .header = { KVR_SELECT, 0, generation } };
        memcpy(msg.id, logical, sizeof msg.id);
        struct sys_attachment caps[] = {
            { (uint64_t)snapshot, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DUPLICATE, SYS_CAP_MOVE },
            { (uint64_t)apply, SYS_RIGHT_SEND | SYS_RIGHT_RECV, SYS_CAP_MOVE }
        };
        r = cell_msg_send_attached(port, &msg, sizeof msg, caps, 2, 0);
        if (r < 0)
            cell_assert(!cell_cap_drop(snapshot));
    }
    if (r < 0) {
        cell_assert(!cell_cap_drop(apply));
        cell_assert(!cell_sync_close());
    }
    return r;
}

int64_t cell_replica_flush(void) {
    return replica.host ? cell_commit(&replica.host, 1, SYS_COMMIT_SYNC) : SYS_E_INVALID;
}

int64_t cell_replica_retire(const uint8_t* id, size_t size) {
    if (size != 16)
        return SYS_E_INVALID;
    uint64_t physical[2];
    memcpy(physical, id, sizeof physical);
    if (replica.host)
        cell_assert(!cell_kv_close(&replica)); /* withdraw APPLY, close the live mapping */
    int64_t h = cell_space_open(cell_store_handle(), physical);
    if (h == SYS_E_INVALID)
        return 0; /* restart after the delete, before the caller cleared its intent
                   */
    if (h < 0)
        return h;
    int64_t r = cell_commit_delete(NULL, 0, &h, 1, SYS_COMMIT_SYNC);
    if (r < 0)
        cell_assert(!cell_space_close(h));
    return r;
}

int64_t cell_replica_read(const uint8_t* key, size_t kn, uint8_t* dst, size_t capacity) {
    if (!replica.host || !kn || kn > KVT_KEY_MAX)
        return SYS_E_INVALID;
    int64_t rd = kv_begin_read(&replica, 0);
    if (rd < 0)
        return rd;
    struct kvt_entry entry;
    int64_t          n = kvt_get(&tree, rd, key, (uint32_t)kn, &entry);
    if (n >= 0) {
        if ((size_t)n <= capacity)
            memcpy(dst, entry.value, (size_t)n);
        else
            n = SYS_E_FULL;
    }
    cell_assert(!kv_end_read(&replica, rd));
    return n;
}

/* Leave room to copy live roots before edits exhaust the COW frontier. The
 * next owner commit includes the relocation and its discards in the same
 * Space. A refused edit leaves the same logical rows in both revisions. */
int64_t cell_replica_reclaim(struct kv* s) {
    struct kv_stat st;
    kv_stat(s, &st);
    if (st.blocks < 4 || st.free_blocks)
        return 0;
    int64_t r = kv_compact(s);
    return r < 0 ? r : 0;
}

static int64_t replica_edit(const uint8_t* key, size_t kn, const uint8_t* value, size_t vn) {
    int64_t r = cell_replica_reclaim(&replica);
    if (r < 0)
        return r;
    int64_t w = kvt_begin_write(&tree, 0, kvt_now_ms(cell_time()));
    if (w < 0)
        return w;
    r = vn ? kvt_put(&tree, w, key, (uint32_t)kn, value, (uint32_t)vn)
           : kvt_del(&tree, w, key, (uint32_t)kn);
    if (r < 0) {
        if (tree.w.open)
            cell_assert(!kvt_abort(&tree, w));
        return r;
    }
    uint8_t before[KV_PAGE_SIZE];
    memcpy(before, replica.base, sizeof before);
    r = kvt_commit(&tree, w);
    if (r < 0)
        return r;
    r = cell_replica_flush();
    if (r < 0) {
        memcpy(replica.base, before, sizeof before);
        w = kv_begin_write(&replica, 0);
        cell_assert(w >= 0 && !kv_abort(&replica, w));
    }
    return r;
}

int64_t cell_replica_write(const uint8_t* key, size_t kn, const uint8_t* value, size_t vn) {
    if (!replica.host || !kn || kn > KVT_KEY_MAX || vn > KVT_VALUE_MAX)
        return SYS_E_INVALID;
    int64_t r = cell_space_prepare(replica.base);
    if (r < 0)
        return r;
    return cell_replica_settle(&replica, replica_edit(key, kn, value, vn));
}

int64_t cell_replica_settle(struct kv* s, int64_t r) {
    if (s != &replica || r >= 0)
        return r;
    /* The KVT writer has restored the logical rows. This private
     * owner stays open, so settle its grants before reporting refusal. */
    cell_assert(!replica.writer.open);
    int64_t g = cell_commit(&replica.host, 1, 0);
    return g < 0 ? g : r;
}

/* Sum the live leaves with this prefix. Node and tombstone bytes are
 * bookkeeping and never count toward the caller's item quota. */
int64_t cell_replica_usage(const uint8_t* prefix, size_t len, int64_t* bytes) {
    *bytes = 0;
    if (!replica.host || len > KVT_KEY_MAX)
        return SYS_E_INVALID;
    int64_t rd = kv_begin_read(&replica, 0);
    if (rd < 0)
        return rd;
    int64_t count = usage(&tree, rd, prefix, len, bytes);
    cell_assert(!kv_end_read(&replica, rd));
    return count;
}
