/* tests/kvsync: two trees synced over a Channel (docs/kvts.md 5,
 * acceptance 2 and 3). Beside a second tests/kvsync in one Garden, with
 * fork=1 so that the second runs on forks of the heap and the store, the
 * two cells share the boot Channel; with peer= the cell holds the peer
 * Channel to another Garden. Each side says HELLO with its replica id;
 * the lower id makes its root a tree when it is none, writes a few
 * entries and serves the higher's pull, which adopts the tree, writes its
 * own entries and serves the lower's pull back; then both exchange their
 * root hashes, which must be one, and commit. The next boot does it
 * again on top. */
#include "cell/cell.h"

#define ENTRIES 3 /* a boot's own, per side */
#define SAY(s)  cell_write(s, sizeof s - 1)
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
    SAY("kvsync: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    if (tree.reason != NULL) {
        SAY("kvsync: kvt_verify: ");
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

static void put_hex(const uint8_t* b, uint32_t n) {
    static const char digits[] = "0123456789abcdef";
    for (uint32_t i = 0; i < n; i++) {
        char two[2] = { digits[b[i] >> 4], digits[b[i] & 15] };
        cell_write(two, 2);
    }
}

static void put_hex64(uint64_t v) {
    uint8_t b[8];
    for (uint32_t i = 0; i < 8; i++) {
        b[i] = (uint8_t)(v >> (56 - 8 * i));
    }
    put_hex(b, 8);
}

#include "tests/kvsync.h"

/* A session as the puller: the frames out in pieces, the peer's in. */
static uint32_t pull_session(bool join_hash) {
    uint64_t now = kvt_now_ms(cell_time());
    EXPECT(kvts_pull_begin(&pull, &tree, 0, now, replica) == 0, "the pull begins");
    uint32_t prefix = run_pull(join_hash);
    uint64_t frames = pull.io.frames_in;
    uint64_t bytes = pull.io.bytes_in;
    int64_t  applied = kvts_pull_finish(&pull);
    EXPECT(applied >= 0, "the pull ends well");
    SAY("kvsync: pulled ");
    put_u64((uint64_t)applied);
    SAY(" entries in ");
    put_u64(frames);
    SAY(" frames, ");
    put_u64(bytes);
    SAY(" bytes\n");
    return prefix;
}

/* A session as the server. */
static void serve_session(void) {
    EXPECT(kvts_serve_begin(&serve, &tree, 0) == 0, "the server begins");
    run_serve();
    uint64_t frames = serve.io.frames_out;
    uint64_t bytes = serve.io.bytes_out;
    EXPECT(kvts_serve_end(&serve) == 0, "the server ends well");
    SAY("kvsync: served ");
    put_u64(frames);
    SAY(" frames, ");
    put_u64(bytes);
    SAY(" bytes\n");
}

/* This boot's entries: "<replica>-<boot>-<i>", a line each. */
static void write_entries(uint64_t boot) {
    int64_t w = kvt_begin_write(&tree, 0, kvt_now_ms(cell_time()));
    EXPECT(w == KV_WRITER, "the writer for this boot's entries");
    for (uint32_t i = 0; i < ENTRIES; i++) {
        uint8_t  key[32];
        uint32_t n = 0;
        for (uint32_t j = 0; j < 8; j++) {
            key[n++] = "0123456789abcdef"[(replica >> (60 - 4 * j)) & 15];
        }
        key[n++] = '-';
        key[n++] = (uint8_t)('0' + boot % 10);
        key[n++] = '-';
        key[n++] = (uint8_t)('0' + i);
        EXPECT(
            kvt_put(&tree, w, key, n, (const uint8_t*)"written here", 12) == 0,
            "an entry of this boot");
    }
    EXPECT(kvt_commit(&tree, w) > 0, "this boot's entries commit");
}

void cell_main(const struct sys_boot_info* boot) {
    uint8_t hash_key[32];
    uint8_t root[32];
    peer = (int64_t)boot->boot_cap;
    EXPECT(peer > 0, "a Channel to the peer: a second cell, or peer=");
    kvt_attach(&tree, cell_store());
    cell_store_tree_key(hash_key, &replica);
    struct record* rec = cell_root();
    if (rec == NULL) {
        rec = cell_palloc(sizeof *rec);
        cell_set_root(rec);
    }
    rec->boots++;
    SAY("kvsync: replica ");
    put_hex64(replica);
    SAY(", boot ");
    put_u64(rec->boots);
    SAY("\n");
    hello();
    struct kvt_info info;
    int64_t         r = kv_begin_read(tree.s, 0);
    int64_t         is_tree = kvt_info(&tree, r, &info);
    EXPECT(kv_end_read(tree.s, r) == 0, "the first reader ends");
    uint32_t prefix = 0;
    if (replica < peer_replica) { /* the lower id: a tree of its own key, then the other pulls */
        SAY("kvsync: the lower id: serving first\n");
        if (is_tree == KV_E_INVALID) {
            EXPECT(
                kvt_init(&tree, 0, hash_key, replica, KVT_BRANCH_FACTOR) == 0,
                "root 0 becomes a tree");
        }
        write_entries(rec->boots);
        serve_session();
        prefix = pull_session(true);
    } else {
        SAY("kvsync: the higher id: pulling first\n");
        pull_session(false); /* adopts the lower's tree when this root has none */
        write_entries(rec->boots);
        serve_session();
    }
    EXPECT(kvt_verify(&tree, 0) == 0, "the tree verifies");
    r = kv_begin_read(tree.s, 0);
    EXPECT(kvt_info(&tree, r, &info) == 0 && kvt_root_hash(&tree, r, root) == 0, "the tree's info");
    struct kvt_cursor c;
    uint32_t          live = 0;
    for (int64_t ok = kvt_seek(&tree, r, &c, NULL, 0); ok == 0; ok = kvt_next(&tree, &c)) {
        live++;
    }
    EXPECT(kv_end_read(tree.s, r) == 0, "the reader ends");
    exchange_hash(root, prefix);
    SAY("kvsync: one root hash ");
    put_hex(root, 8);
    SAY(" over ");
    put_u64(live);
    SAY(" entries, ");
    put_u64(info.levels);
    SAY(" levels\n");
    int64_t both[2] = {
        (int64_t)boot->heap, cell_store_handle()
    }; /* the count and the tree together */
    EXPECT(cell_commit(both, 2, SYS_COMMIT_SYNC) > 0, "the commit of heap and store");
    SAY("kvsync: ok\n");
}
