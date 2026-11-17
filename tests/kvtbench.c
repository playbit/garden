/* tests/kvtbench: the tree's numbers (docs/kvt.md 7, acceptance 4), each
 * as the cell sees it with CNTVCT_EL0, one per line for
 * docs/measurements/. Two stores: a plain root and a tree, 10,000 small
 * entries each, in one transaction and as transactions of their own; a
 * get; kvt_verify and the root hash; two forks 10 and 1,000 entries
 * apart, their diff in time and nodes visited, and the merge. Every run
 * adds two stores to the image; deleting _build/store.img wipes it. */
#include "cell/cell.h"

#define SMALL  10000
#define SAY(s) cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static struct kv       plain;
static struct kv       treed;
static struct kvt      tree;
static struct kvt_diff diff;
static uint8_t         vbuf[32];

static void fail(const char* what) {
    SAY("kvtbench: FAILED: ");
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

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

static void report(const char* what, uint64_t ticks, const char* unit) {
    uint64_t per_s = cell_ticks_per_second();
    uint64_t v =
        unit[0] == 'n' ? ticks * 1000000000 / per_s
        : unit[0] == 'u'
            ? ticks * 1000000 / per_s
            : ticks * 1000 / per_s;
    SAY("kvtbench: ");
    put_str(what);
    SAY(": ");
    put_u64(v);
    SAY(" ");
    put_str(unit);
    SAY("\n");
}

static void report_n(const char* what, uint64_t n, const char* unit) {
    SAY("kvtbench: ");
    put_str(what);
    SAY(": ");
    put_u64(n);
    SAY(" ");
    put_str(unit);
    SAY("\n");
}

static void small_key(uint64_t i, uint8_t key[16]) {
    memcpy(key, "small-", 6);
    for (uint32_t d = 0; d < 10; d++) {
        key[15 - d] = (uint8_t)('0' + i % 10);
        i /= 10;
    }
}

static uint64_t rnd_state = 88172645463325252ull;
static uint64_t rnd(void) {
    rnd_state ^= rnd_state << 13;
    rnd_state ^= rnd_state >> 7;
    rnd_state ^= rnd_state << 17;
    return rnd_state;
}

static uint64_t now_ms(void) {
    return kvt_now_ms(cell_time());
}

/* A store of its own, open: its handle. */
static int64_t fresh_store(struct kv* s) {
    uint64_t id[2];
    int64_t  handle = cell_space_create(cell_store_handle(), 1, 0, id);
    EXPECT(handle > 0 && cell_kv_open(handle, s) == 0, "a store");
    return handle;
}

/* A fork of the tree's root 0 with n entries of its own written: its root. */
static uint32_t fork_apart(uint32_t n, const char* tag) {
    int64_t f = kv_fork(&treed, 0);
    EXPECT(f > 0, "a fork");
    int64_t w = kvt_begin_write(&tree, (uint32_t)f, now_ms());
    EXPECT(w == KV_WRITER, "the fork's writer");
    for (uint32_t i = 0; i < n; i++) {
        uint8_t key[16];
        small_key(i, key);
        memcpy(key, tag, 6);
        EXPECT(kvt_put(&tree, w, key, 16, vbuf, 32) == 0, "a fork's put");
    }
    EXPECT(kvt_commit(&tree, w) > 0, "the fork commits");
    return (uint32_t)f;
}

/* The diff of root 0 and f timed and counted, then the merge of f into 0. */
static void diff_and_merge(uint32_t f, const char* what_diff, const char* what_merge) {
    int64_t  r0 = kv_begin_read(&treed, 0);
    int64_t  rf = kv_begin_read(&treed, f);
    uint64_t t0 = cell_ticks();
    EXPECT(kvt_diff_begin(&tree, r0, rf, &diff) == 0, "the diff begins");
    uint64_t n = 0;
    while (kvt_diff_next(&tree, &diff) == 0) {
        n++;
    }
    uint64_t t1 = cell_ticks();
    report(what_diff, t1 - t0, "us");
    report_n("  differences", n, "entries");
    report_n("  nodes visited", diff.visited, "nodes");
    EXPECT(kv_end_read(&treed, r0) == 0 && kv_end_read(&treed, rf) == 0, "the diff's readers end");
    t0 = cell_ticks();
    int64_t applied = kvt_merge(&tree, 0, f, now_ms(), &diff);
    t1 = cell_ticks();
    EXPECT(applied == (int64_t)n, "the merge applies every difference");
    report(what_merge, t1 - t0, "us");
    EXPECT(kv_root_drop(&treed, f) == 0, "the fork goes");
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    uint8_t  hash_key[32];
    uint8_t  key[16];
    uint64_t t0;
    uint64_t t1;
    int64_t  plain_handle = fresh_store(&plain);
    int64_t  tree_handle = fresh_store(&treed);
    kvt_attach(&tree, &treed);
    memset(hash_key, 0x5a, sizeof hash_key);
    EXPECT(kvt_init(&tree, 0, hash_key, 1, KVT_BRANCH_FACTOR) == 0, "the tree");
    for (uint32_t j = 0; j < 32; j++) {
        vbuf[j] = (uint8_t)(j * 3 + 1);
    }

    /* 10,000 small entries, one transaction, into the map and the tree. */
    t0 = cell_ticks();
    int64_t w = kv_begin_write(&plain, 0);
    for (uint64_t i = 0; i < SMALL; i++) {
        small_key(i, key);
        EXPECT(kv_put(&plain, w, key, 16, vbuf, 32) == 0, "a plain put");
    }
    EXPECT(kv_commit(&plain, w) > 0, "the plain load commits");
    t1 = cell_ticks();
    report("10,000 entries into the map, one transaction", t1 - t0, "us");
    t0 = cell_ticks();
    w = kvt_begin_write(&tree, 0, now_ms());
    for (uint64_t i = 0; i < SMALL; i++) {
        small_key(i, key);
        EXPECT(kvt_put(&tree, w, key, 16, vbuf, 32) == 0, "a tree put");
    }
    EXPECT(kvt_commit(&tree, w) > 0, "the tree load commits");
    t1 = cell_ticks();
    report("10,000 entries into the tree, one transaction", t1 - t0, "us");
    report("  per put", (t1 - t0) / SMALL, "ns");
    t0 = cell_ticks();
    EXPECT(cell_commit(&tree_handle, 1, SYS_COMMIT_SYNC) > 0, "the tree store's commit");
    report("the tree store's cell_commit with SYNC", cell_ticks() - t0, "ms");

    /* 1,000 transactions of one put each, into each. */
    t0 = cell_ticks();
    for (uint64_t i = 0; i < 1000; i++) {
        small_key(SMALL + i, key);
        w = kv_begin_write(&plain, 0);
        EXPECT(
            kv_put(&plain, w, key, 16, vbuf, 32) == 0 && kv_commit(&plain, w) > 0,
            "a plain transaction");
    }
    t1 = cell_ticks();
    report("1,000 transactions of one put into the map", t1 - t0, "us");
    t0 = cell_ticks();
    for (uint64_t i = 0; i < 1000; i++) {
        small_key(SMALL + i, key);
        w = kvt_begin_write(&tree, 0, now_ms());
        EXPECT(
            kvt_put(&tree, w, key, 16, vbuf, 32) == 0 && kvt_commit(&tree, w) > 0,
            "a tree transaction");
    }
    t1 = cell_ticks();
    report("1,000 transactions of one put into the tree", t1 - t0, "us");
    report("  each", (t1 - t0) / 1000, "us");

    /* Gets. */
    int64_t          rp = kv_begin_read(&plain, 0);
    int64_t          rt = kv_begin_read(&treed, 0);
    const uint8_t*   v;
    struct kvt_entry e;
    t0 = cell_ticks();
    for (uint64_t i = 0; i < 100000; i++) {
        small_key(rnd() % SMALL, key);
        EXPECT(kv_get(&plain, rp, key, 16, &v) == 32, "a plain get");
    }
    t1 = cell_ticks();
    report("kv_get of a present key, over 100,000", (t1 - t0) / 100000, "ns");
    t0 = cell_ticks();
    for (uint64_t i = 0; i < 100000; i++) {
        small_key(rnd() % SMALL, key);
        EXPECT(kvt_get(&tree, rt, key, 16, &e) == 32, "a tree get");
    }
    t1 = cell_ticks();
    report("kvt_get of a present key, over 100,000", (t1 - t0) / 100000, "ns");
    uint8_t hash[32];
    t0 = cell_ticks();
    EXPECT(kvt_root_hash(&tree, rt, hash) == 0, "the root hash");
    report("kvt_root_hash", cell_ticks() - t0, "us");
    struct kvt_info info;
    EXPECT(kvt_info(&tree, rt, &info) == 0, "the tree's info");
    report_n("the tree's levels", info.levels, "levels");
    EXPECT(kv_end_read(&plain, rp) == 0 && kv_end_read(&treed, rt) == 0, "the readers end");
    t0 = cell_ticks();
    EXPECT(kvt_verify(&tree, 0) == 0, "the tree verifies");
    report("kvt_verify of 11,000 entries", cell_ticks() - t0, "ms");

    /* Forks 10 and 1,000 entries apart: the diff and the merge. */
    uint32_t f = fork_apart(10, "fork10");
    diff_and_merge(f, "a diff of two forks 10 entries apart", "the merge of the 10");
    f = fork_apart(1000, "fork1k");
    diff_and_merge(f, "a diff of two forks 1,000 entries apart", "the merge of the 1,000");
    EXPECT(kvt_verify(&tree, 0) == 0, "the tree verifies after the merges");
    EXPECT(cell_commit(&tree_handle, 1, SYS_COMMIT_SYNC) > 0, "the final commit");
    EXPECT(cell_commit(&plain_handle, 1, SYS_COMMIT_SYNC) > 0, "the plain store's commit");
    struct kv_stat st;
    kv_stat(&treed, &st);
    report_n("the tree's store at the end", st.blocks, "blocks");
}
