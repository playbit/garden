/* tests/journal: a program whose store the replicator syncs (docs/kvr.md
 * 7). Every boot writes one entry, the Garden's identity and the boot
 * count, into its default store's tree, making the root a tree when it is
 * none, commits heap and store together, and prints every entry in key
 * order: its own boots and, once the replicator has pulled, the other
 * Garden's. Without a sync Channel it then exits; with one it stays, and
 * prints the entries again at every notice that the replicator filled
 * its store, until garden stop. */
#include "cell/cell.h"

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

static void fail(const char* what) {
    SAY("journal: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    if (tree.reason != NULL) {
        SAY("journal: kvt_verify: ");
        n = 0;
        while (tree.reason[n] != 0) {
            n++;
        }
        cell_write(tree.reason, n);
        SAY("\n");
    }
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

/* The entries in key order, one a line. */
static void list(void) {
    int64_t r = kv_begin_read(tree.s, 0);
    EXPECT(r >= 0, "a reader of the tree");
    struct kvt_cursor c;
    uint32_t          n = 0;
    for (int64_t ok = kvt_seek(&tree, r, &c, NULL, 0); ok == 0; ok = kvt_next(&tree, &c)) {
        n++;
    }
    SAY("journal: ");
    put_u64(n);
    SAY(" entries\n");
    for (int64_t ok = kvt_seek(&tree, r, &c, NULL, 0); ok == 0; ok = kvt_next(&tree, &c)) {
        SAY("journal:   ");
        cell_write(c.key, c.key_len);
        SAY(" = ");
        cell_write(c.e.value, c.e.value_len);
        SAY("\n");
    }
    EXPECT(kv_end_read(tree.s, r) == 0, "the reader ends");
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
    /* "<identity>-<boot>": the Garden's identity as 16 hex digits. */
    uint8_t  key[24];
    uint32_t n = 0;
    for (uint32_t i = 0; i < 8; i++) {
        key[n++] = "0123456789abcdef"[(boot->identity[0] >> (60 - 4 * i)) & 15];
    }
    key[n++] = '-';
    char     digits[20];
    uint64_t d = sizeof digits;
    uint64_t v = rec->boots;
    do {
        digits[--d] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    for (; d < sizeof digits; d++) {
        key[n++] = (uint8_t)digits[d];
    }
    int64_t w = kvt_begin_write(&tree, 0, kvt_now_ms(cell_time()));
    EXPECT(w == KV_WRITER, "the writer for this boot's entry");
    EXPECT(kvt_put(&tree, w, key, n, (const uint8_t*)"written here", 12) == 0, "the entry's put");
    EXPECT(kvt_commit(&tree, w) > 0, "the entry commits");
    EXPECT(kvt_verify(&tree, 0) == 0, "the tree verifies");
    int64_t both[2] = { (int64_t)boot->heap, cell_store_handle() };
    EXPECT(cell_commit(both, 2, 0) > 0, "the commit of heap and store");
    SAY("journal: boot ");
    put_u64(rec->boots);
    SAY(", wrote ");
    cell_write(key, n);
    SAY("\n");
    list();
    if (cell_sync_endpoint() == 0) {
        return;
    }
    for (;;) { /* Bound: garden stop or the halt */
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && (int64_t)e->endpoint == cell_sync_endpoint()) {
            SAY("journal: the replicator filled the store:\n");
            list();
        }
        cell_event_done();
    }
}
