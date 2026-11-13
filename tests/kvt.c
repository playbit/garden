/* tests/kvt: the default store's root as a tree (docs/kvt.md 6, acceptance
 * 3). The first boot makes root 0 a tree with the key the cell derives,
 * forks it while empty, writes 1,000 entries into both roots in different
 * orders under one clock and prints the one root hash they share; then
 * edits both sides apart, lists their diff, merges both ways, prints the
 * one hash again and the host's time as a date, and commits the store with
 * SYNC. The next boot verifies the tree and finds the merged entries. */
#include "cell/cell.h"

#define ENTRIES 1000
#define SAY(s)  cell_write(s, sizeof s - 1)
#define STR(s)  (const uint8_t*)(s), (uint32_t)(sizeof(s) - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static struct kvt      tree;
static struct kvt_diff diff;
static uint8_t         vbuf[64];

static void fail(const char* what) {
    SAY("kvt: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    if (tree.reason != NULL) {
        SAY("kvt: kvt_verify: ");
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

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

static void put_u2(uint64_t v) {
    char two[2] = { (char)('0' + v / 10 % 10), (char)('0' + v % 10) };
    cell_write(two, 2);
}

static void put_hex(const uint8_t* b, uint32_t n) {
    static const char digits[] = "0123456789abcdef";
    for (uint32_t i = 0; i < n; i++) {
        char two[2] = { digits[b[i] >> 4], digits[b[i] & 15] };
        cell_write(two, 2);
    }
}

/* The wall clock as a date: days since 1970 to a civil date (Howard
 * Hinnant's algorithm), then the time of day. */
static void put_date(uint64_t unix_ns) {
    uint64_t s = unix_ns / 1000000000u;
    uint64_t days = s / 86400;
    uint64_t z = days + 719468;
    uint64_t era = z / 146097;
    uint64_t doe = z - era * 146097;
    uint64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    uint64_t y = yoe + era * 400;
    uint64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    uint64_t mp = (5 * doy + 2) / 153;
    uint64_t d = doy - (153 * mp + 2) / 5 + 1;
    uint64_t m = mp < 10 ? mp + 3 : mp - 9;
    put_u64(m <= 2 ? y + 1 : y);
    SAY("-");
    put_u2(m);
    SAY("-");
    put_u2(d);
    SAY(" ");
    put_u2(s / 3600 % 24);
    SAY(":");
    put_u2(s / 60 % 60);
    SAY(":");
    put_u2(s % 60);
    SAY(" UTC");
}

/* Entry i: "e" and four digits, a value of 32 bytes from i. */
static uint32_t key_of(uint32_t i, uint8_t key[8]) {
    key[0] = 'e';
    key[1] = (uint8_t)('0' + i / 1000 % 10);
    key[2] = (uint8_t)('0' + i / 100 % 10);
    key[3] = (uint8_t)('0' + i / 10 % 10);
    key[4] = (uint8_t)('0' + i % 10);
    return 5;
}

static void value_of(uint32_t i) {
    for (uint32_t j = 0; j < 32; j++) {
        vbuf[j] = (uint8_t)(i * 7 + j * 13 + 1);
    }
}

static uint64_t now_ms(void) {
    return kvt_now_ms(cell_time());
}

static void root_hash(uint32_t root, uint8_t out[32]) {
    int64_t r = kv_begin_read(tree.s, root);
    EXPECT(r >= 0 && kvt_root_hash(&tree, r, out) == 0, "a root hash");
    uint32_t flags = 0;
    uint8_t  entry[32];
    EXPECT(
        kv_root_hash(tree.s->base, root, &flags, entry) == 0 && flags == KV_ROOT_TREE
            && memcmp(entry, out, 32) == 0,
        "the meta page's entry has the root hash"); /* docs/snapshots.md 3 */
    EXPECT(kv_end_read(tree.s, r) == 0, "the hash's reader ends");
}

/* The entries into root, in order when stride is 1, else in the order
 * i * stride mod ENTRIES, a permutation; one clock for the transaction. */
static void write_all(uint32_t root, uint32_t stride, uint64_t clock_ms) {
    int64_t w = kvt_begin_write(&tree, root, clock_ms);
    EXPECT(w == KV_WRITER, "the writer for the entries");
    for (uint32_t n = 0; n < ENTRIES; n++) {
        uint32_t i = (uint32_t)((uint64_t)n * stride % ENTRIES);
        uint8_t  key[8];
        value_of(i);
        EXPECT(kvt_put(&tree, w, key, key_of(i, key), vbuf, 32) == 0, "a put of the entries");
    }
    EXPECT(kvt_commit(&tree, w) > 0, "the entries commit");
}

/* A few edits on one side. */
static void edit_side(uint32_t root, uint64_t clock_ms, const char* tag) {
    int64_t w = kvt_begin_write(&tree, root, clock_ms);
    uint8_t key[8];
    EXPECT(w == KV_WRITER, "a side's writer");
    uint32_t tl = 0;
    while (tag[tl] != 0) {
        tl++;
    }
    EXPECT(
        kvt_put(&tree, w, key, key_of(1, key), (const uint8_t*)tag, tl) == 0, "the conflict's put");
    EXPECT(kvt_del(&tree, w, key, key_of(2, key)) == 0, "a side's del");
    EXPECT(kvt_put(&tree, w, (const uint8_t*)tag, tl, STR("only here")) == 0, "a side's own entry");
    EXPECT(kvt_commit(&tree, w) > 0, "a side commits");
    EXPECT(kvt_verify(&tree, root) == 0, "a side verifies");
}

static void list_diff(uint32_t a, uint32_t b) {
    int64_t ra = kv_begin_read(tree.s, a);
    int64_t rb = kv_begin_read(tree.s, b);
    EXPECT(ra >= 0 && rb >= 0 && kvt_diff_begin(&tree, ra, rb, &diff) == 0, "the diff begins");
    uint32_t n = 0;
    while (kvt_diff_next(&tree, &diff) == 0) {
        SAY("kvt: differs: ");
        cell_write(diff.key, diff.key_len);
        put_str(
            diff.has_a && diff.has_b ? ", both sides"
            : diff.has_a             ? ", root 0 only"
                                     : ", the fork only");
        if (diff.has_a && diff.a.tombstone) {
            SAY(", deleted on root 0");
        }
        if (diff.has_b && diff.b.tombstone) {
            SAY(", deleted on the fork");
        }
        SAY("\n");
        n++;
    }
    EXPECT(n == 4, "four differences: the conflict, the deletion, one entry per side");
    SAY("kvt: the diff visited ");
    put_u64(diff.visited);
    SAY(" nodes of two trees of ");
    put_u64(ENTRIES + 1);
    SAY(" entries\n");
    EXPECT(kv_end_read(tree.s, ra) == 0 && kv_end_read(tree.s, rb) == 0, "the diff's readers end");
}

static void first_boot(void) {
    uint8_t  hash_key[32];
    uint64_t replica;
    uint8_t  h0[32];
    uint8_t  h1[32];
    cell_store_tree_key(hash_key, &replica);
    EXPECT(kvt_init(&tree, 0, hash_key, replica, KVT_BRANCH_FACTOR) == 0, "root 0 becomes a tree");
    int64_t f = kv_fork(tree.s, 0);
    EXPECT(f == 1, "a fork of the empty tree");
    uint64_t t0 = now_ms();
    write_all(0, 1, t0);
    write_all((uint32_t)f, 7919, t0); /* another order, the same clock */
    EXPECT(kvt_verify(&tree, 0) == 0 && kvt_verify(&tree, 1) == 0, "both trees verify");
    root_hash(0, h0);
    root_hash(1, h1);
    EXPECT(memcmp(h0, h1, 32) == 0, "two orders, one hash");
    SAY("kvt: 1,000 entries in two orders: one root hash, ");
    put_hex(h0, 8);
    SAY("\n");
    edit_side(0, t0 + 1, "root0");
    edit_side(1, t0 + 2, "fork"); /* later: the fork wins the conflict */
    root_hash(0, h0);
    root_hash(1, h1);
    EXPECT(memcmp(h0, h1, 32) != 0, "edited apart, two hashes");
    list_diff(0, 1);
    int64_t applied = kvt_merge(&tree, 0, 1, t0 + 3, &diff);
    int64_t back = kvt_merge(&tree, 1, 0, t0 + 4, &diff);
    EXPECT(
        applied == 3 && back == 1,
        "the merges: the fork's three win, root 0's own entry goes back");
    EXPECT(kvt_verify(&tree, 0) == 0 && kvt_verify(&tree, 1) == 0, "both verify after the merges");
    root_hash(0, h0);
    root_hash(1, h1);
    EXPECT(memcmp(h0, h1, 32) == 0, "merged both ways, one hash");
    SAY("kvt: merged both ways: one root hash, ");
    put_hex(h0, 8);
    SAY("\n");
    EXPECT(kv_root_drop(tree.s, 1) == 0, "the fork goes");
}

/* What the merge left: the fork's conflict value, the deletion, both
 * sides' own entries. */
static void check_merged(void) {
    int64_t          r = kv_begin_read(tree.s, 0);
    struct kvt_entry e;
    uint8_t          key[8];
    EXPECT(r >= 0, "a reader");
    EXPECT(
        kvt_get(&tree, r, key, key_of(1, key), &e) == 4 && memcmp(e.value, "fork", 4) == 0,
        "the fork won the conflict");
    EXPECT(
        kvt_get(&tree, r, key, key_of(2, key), &e) == KV_E_NOTFOUND && e.tombstone, "the deletion");
    EXPECT(kvt_get(&tree, r, STR("root0"), &e) == 9, "root 0's own entry");
    EXPECT(kvt_get(&tree, r, STR("fork"), &e) == 9, "the fork's own entry");
    for (uint32_t i = 3; i < ENTRIES; i++) {
        value_of(i);
        EXPECT(
            kvt_get(&tree, r, key, key_of(i, key), &e) == 32 && memcmp(e.value, vbuf, 32) == 0,
            "an entry");
    }
    struct kvt_cursor c;
    uint32_t          n = 0;
    for (int64_t ok = kvt_seek(&tree, r, &c, NULL, 0); ok == 0; ok = kvt_next(&tree, &c)) {
        n++;
    }
    EXPECT(n == ENTRIES - 1 + 2, "the live entries: 999 and both sides' own");
    EXPECT(kv_end_read(tree.s, r) == 0, "the reader ends");
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    kvt_attach(&tree, cell_store());
    SAY("kvt: the host's time: ");
    put_date(cell_time());
    SAY("\n");
    struct kvt_info info;
    int64_t         r = kv_begin_read(tree.s, 0);
    int64_t         is_tree = kvt_info(&tree, r, &info);
    EXPECT(r >= 0 && kv_end_read(tree.s, r) == 0, "the first reader");
    if (is_tree == KV_E_INVALID) {
        first_boot();
    } else {
        EXPECT(is_tree == 0, "the tree's info");
        SAY("kvt: the next boot: a tree of ");
        put_u64(info.levels);
        SAY(" levels, root hash ");
        put_hex(info.root_hash, 8);
        SAY("\n");
    }
    EXPECT(kvt_verify(&tree, 0) == 0, "the tree verifies");
    check_merged();
    int64_t handle = cell_store_handle();
    EXPECT(cell_commit(&handle, 1, SYS_COMMIT_SYNC) > 0, "the commit of the store");
    SAY("kvt: ok\n");
}
