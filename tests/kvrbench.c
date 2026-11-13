/* tests/kvrbench: the replicator's numbers (docs/kvr.md 8, acceptance 6).
 * Each boot writes entries into its default store's tree, 1,000 on an
 * odd boot and 10 on an even one, commits heap and store, and prints the
 * host's time at the commit; on boots 1 and 2 it exits, so that the
 * replicator pulls the store straight, and from boot 3 it stays, so that
 * the pull goes through its runtime, printing the host's time at every
 * notice: the time from a commit on one Garden to the notice on the other
 * is the difference of the two consoles' lines. The replicator prints
 * each pull's frames, bytes and time. */
#include "cell/cell.h"

#define MANY   1000
#define FEW    10
#define SAY(s) cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

struct record {
    uint64_t boots;
};

static struct kvt tree;
static uint8_t    vbuf[32];

static void fail(const char* what) {
    SAY("kvrbench: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static uint64_t count_entries(void) {
    int64_t r = kv_begin_read(tree.s, 0);
    EXPECT(r >= 0, "a reader of the tree");
    struct kvt_cursor c;
    uint64_t          n = 0;
    for (int64_t ok = kvt_seek(&tree, r, &c, NULL, 0); ok == 0; ok = kvt_next(&tree, &c)) {
        n++;
    }
    EXPECT(kv_end_read(tree.s, r) == 0, "the reader ends");
    return n;
}

/* "<identity>-<boot>-<i>": the entries of this boot, in one transaction. */
static void write_entries(const struct sys_boot_info* boot, uint64_t boots, uint32_t count) {
    int64_t w = kvt_begin_write(&tree, 0, kvt_now_ms(cell_time()));
    EXPECT(w == KV_WRITER, "the writer for this boot's entries");
    for (uint32_t i = 0; i < count; i++) {
        uint8_t  key[32];
        uint32_t n = 0;
        for (uint32_t j = 0; j < 8; j++) {
            key[n++] = "0123456789abcdef"[(boot->identity[0] >> (60 - 4 * j)) & 15];
        }
        key[n++] = '-';
        key[n++] = (uint8_t)('0' + boots % 10);
        key[n++] = '-';
        key[n++] = (uint8_t)('0' + i / 1000 % 10);
        key[n++] = (uint8_t)('0' + i / 100 % 10);
        key[n++] = (uint8_t)('0' + i / 10 % 10);
        key[n++] = (uint8_t)('0' + i % 10);
        for (uint32_t j = 0; j < 32; j++) {
            vbuf[j] = (uint8_t)(i * 7 + j * 13 + boots);
        }
        EXPECT(kvt_put(&tree, w, key, n, vbuf, 32) == 0, "a put of this boot's entries");
    }
    EXPECT(kvt_commit(&tree, w) > 0, "this boot's entries commit");
}

void cell_main(const struct sys_boot_info* boot) {
    uint8_t  hash_key[32];
    uint64_t replica;
    kvt_attach(&tree, cell_store());
    cell_store_tree_key(hash_key, &replica);
    struct record* rec = cell_root();
    if (rec == NULL) {
        rec = cell_palloc(sizeof *rec);
        cell_set_root(rec);
    }
    rec->boots++;
    struct kvt_info info;
    int64_t         r = kv_begin_read(tree.s, 0);
    int64_t         is_tree = kvt_info(&tree, r, &info);
    EXPECT(r >= 0 && kv_end_read(tree.s, r) == 0, "the first reader");
    if (is_tree == KV_E_INVALID) {
        EXPECT(
            kvt_init(&tree, 0, hash_key, replica, KVT_BRANCH_FACTOR) == 0, "root 0 becomes a tree");
    } else {
        EXPECT(is_tree == 0, "the tree's info");
    }
    uint32_t count = rec->boots % 2 == 1 ? MANY : FEW;
    write_entries(boot, rec->boots, count);
    int64_t both[2] = { (int64_t)boot->heap, cell_store_handle() };
    EXPECT(cell_commit(both, 2, 0) > 0, "the commit of heap and store");
    SAY("kvrbench: boot ");
    put_u64(rec->boots);
    SAY(": ");
    put_u64(count);
    SAY(" entries written, ");
    put_u64(count_entries());
    SAY(" in the tree, committed at ");
    put_u64(cell_time() / 1000); /* the host's clock, us since 1970 */
    SAY(" us\n");
    if (rec->boots <= 2 || cell_sync_endpoint() == 0) {
        SAY("kvrbench: exiting: the replicator pulls the store straight\n");
        return;
    }
    SAY("kvrbench: staying: the pulls come through the runtime\n");
    for (;;) { /* Bound: garden stop or the halt */
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && (int64_t)e->endpoint == cell_sync_endpoint()) {
            SAY("kvrbench: a notice at ");
            put_u64(cell_time() / 1000);
            SAY(" us: ");
            put_u64(count_entries());
            SAY(" in the tree\n");
        }
        cell_event_done();
    }
}
