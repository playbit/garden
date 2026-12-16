/* Two linked live owners each have one large row in a one-block store.
 * Each raises its local limit after refusing the first batch. The
 * peer root is unchanged when the owner makes room for the missing row. */
#include "cell/cell.h"
#include "cell/sync.h"

static struct kvt tree;
static uint8_t    value[KVT_VALUE_MAX];

void cell_main(const struct sys_boot_info* boot) {
    cell_assert(boot->sync);
    struct kv* db = cell_store();
    uint8_t    key[SHA256_SIZE];
    uint64_t   mine;
    cell_store_tree_key(key, &mine);
    kvt_attach(&tree, db);
    cell_assert(kvt_init(&tree, 0, key, mine, KVT_BRANCH_FACTOR) == 0);
    db->capacity = 1;
    int64_t w = kvt_begin_write(&tree, 0, kvt_now_ms(cell_time()));
    memcpy(value, &mine, sizeof mine);
    cell_assert(w == KV_WRITER);
    cell_assert(kvt_put(&tree, w, (const uint8_t*)&mine, sizeof mine, value, sizeof value) == 0);
    cell_assert(kvt_commit(&tree, w) > 0 && cell_commit(&db->host, 1, 0) > 0);
    int refused = 0;
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        int apply = e->kind == SYS_EVENT_MESSAGE && (int64_t)e->endpoint == cell_sync_endpoint();
        cell_event_done();
        if (!apply)
            continue;
        int64_t           r = kv_begin_read(db, 0);
        struct kvt_cursor c;
        uint32_t          count = 0;
        cell_assert(r >= 0);
        for (int64_t ok = kvt_seek(&tree, r, &c, NULL, 0); ok == 0; ok = kvt_next(&tree, &c)) {
            cell_assert(c.key_len == sizeof mine && c.e.value_len == sizeof value);
            cell_assert(!memcmp(c.key, c.e.value, sizeof mine));
            count++;
        }
        if (refused) {
            /* An exact merge sends no hint. Report each owner's hash directly. */
            uint8_t root[SHA256_SIZE];
            cell_assert(count == 2 && !kvt_root_hash(&tree, r, root));
            cell_assert(kv_end_read(db, r) == 0);
            static const char prefix[] = "kvrretry: recovered both rows ";
            char              line[sizeof prefix + 2 * sizeof root];
            memcpy(line, prefix, sizeof prefix - 1);
            for (unsigned i = 0; i < sizeof root; i++) {
                line[sizeof prefix - 1 + 2 * i] = "0123456789abcdef"[root[i] >> 4];
                line[sizeof prefix + 2 * i] = "0123456789abcdef"[root[i] & 15];
            }
            line[sizeof line - 1] = '\n';
            cell_write(line, sizeof line);
            /* Keep the binding live. An exit would trigger another round. */
            for (;;) {
                const struct sys_event* next = cell_event_wait();
                cell_assert(
                    next->kind != SYS_EVENT_MESSAGE
                    || (int64_t)next->endpoint != cell_sync_endpoint());
                cell_event_done();
            }
        }
        cell_assert(kv_end_read(db, r) == 0);
        cell_assert(count == 1);
        refused = 1;
        cell_write("kvrretry: refused first batch\n", sizeof "kvrretry: refused first batch\n" - 1);
        db->capacity = KV_BLOCKS_MAX;
        struct sync_message retry = { .kind = SYNC_RETRY };
        cell_assert(cell_msg_send(cell_sync_endpoint(), &retry, sizeof retry, NULL, 0, 0) >= 0);
    }
}
