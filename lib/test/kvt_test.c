/* lib/test/kvt_test.c: the tree's model test (docs/kvt.md 6), built with the
 * host clang under ASan and UBSan and run by the Makefile on every build. A
 * sorted array of entries with clocks and tombstones is the model; random
 * operations in transactions, with a fake clock, go to both and must
 * agree; kvt_verify runs after every operation; after some transactions
 * the same entries are rebuilt in sorted order into an empty tree of the
 * same key, which must match the first byte for byte; the refusals and
 * corruption checks come last. */
#include "lib/kvt.h"

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CAPACITY  32 /* blocks: 64 MiB */
#define MODEL_MAX 4096
#define OPS       500 /* per seed */
#define SEEDS     6

struct entry {
    uint32_t klen;
    uint32_t vlen;
    uint32_t tombstone;
    uint64_t vseed;
    uint64_t clock;
    uint8_t  key[KVT_KEY_MAX];
};

struct model {
    uint32_t     n;
    uint64_t     clock; /* the tree's */
    struct entry e[MODEL_MAX];
};

static struct kv       store;
static struct kv       copy_store;
static struct kvt      tree;
static struct kvt      copy_tree;
static struct model    live;
static struct model    committed;
static struct model    forked; /* a fork's entries */
static struct model    merged; /* what last writer wins predicts */
static struct kvt_diff diff;
static uint8_t*        buf;
static uint8_t*        copy;
static uint8_t         vbuf[65536];
static uint8_t         vbuf2[65536];
static uint64_t        rng;
static uint64_t        seed_now;
static uint32_t        op_now;
static const char*     phase = "start";
static uint64_t        ops_total;
static uint64_t        txns_total;
static uint32_t        empty_root; /* an empty tree with the same key, to rebuild into */

#define TRACE_MAX 32
struct trace {
    char     what;
    uint32_t klen;
    uint8_t  key[KVT_KEY_MAX];
};
static struct trace trace[TRACE_MAX];
static uint32_t     trace_n;
static uint8_t      trace_bf;

static void trace_op(char what, const uint8_t* key, uint32_t klen) {
    struct trace* t = &trace[trace_n++ % TRACE_MAX];
    t->what = what;
    t->klen = klen;
    memcpy(t->key, key, klen);
}

static void dump_key(const uint8_t* key, uint32_t klen) {
    fprintf(stderr, "%u:", klen);
    for (uint32_t i = 0; i < klen && i < 6; i++) {
        fprintf(stderr, "%02x", key[i]);
    }
}

/* Every entry of root 0, raw: level, key, hash byte, head or not. */
static void dump_tree(void) {
    int64_t          r = kv_begin_read(&store, 0);
    struct kv_cursor c;
    for (int64_t ok = kv_seek(&store, r, &c, NULL, 0); ok == 0; ok = kv_next(&store, &c)) {
        if (c.key[0] == KVT_META_KEY) {
            continue;
        }
        fprintf(stderr, "  L%u ", c.key[0]);
        dump_key(c.key + 1, c.key_len - 1);
        fprintf(stderr, " h%02x%s\n", c.value[0], c.value[0] < 256 / trace_bf ? " head" : "");
    }
    kv_end_read(&store, r);
    for (uint32_t i = trace_n > TRACE_MAX ? trace_n - TRACE_MAX : 0; i < trace_n; i++) {
        const struct trace* t = &trace[i % TRACE_MAX];
        fprintf(stderr, "  %c ", t->what);
        dump_key(t->key, t->klen);
        fprintf(stderr, "\n");
    }
}

static void check(int ok, const char* what) {
    if (!ok) {
        fprintf(
            stderr,
            "kvttest: FAILED: %s (seed %" PRIu64 ", op %u, %s)\n",
            what,
            seed_now,
            op_now,
            phase);
        if (tree.reason != NULL) {
            fprintf(stderr, "kvttest: kvt_verify: %s\n", tree.reason);
            dump_tree();
        }
        if (store.reason != NULL) {
            fprintf(stderr, "kvttest: kv_verify: %s\n", store.reason);
        }
        exit(1);
    }
}

int64_t kv_host_grow(struct kv* s) {
    (void)s;
    return 0;
}

_Noreturn void kv_host_fail(const char* what) {
    fprintf(
        stderr,
        "kvttest: kv_host_fail: %s (seed %" PRIu64 ", op %u, %s)\n",
        what,
        seed_now,
        op_now,
        phase);
    abort();
}

static uint64_t rnd(void) {
    rng ^= rng << 13;
    rng ^= rng >> 7;
    rng ^= rng << 17;
    return rng;
}

static uint32_t rnd_below(uint32_t n) {
    return (uint32_t)(rnd() % n);
}

static void gen_value(uint8_t* dst, uint32_t len, uint64_t seed) {
    uint64_t x = seed | 1;
    for (uint32_t i = 0; i < len; i++) {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        dst[i] = (uint8_t)x;
    }
}

static int key_cmp(const uint8_t* a, uint32_t alen, const uint8_t* b, uint32_t blen) {
    uint32_t n = alen < blen ? alen : blen;
    int      c = n == 0 ? 0 : memcmp(a, b, n);
    if (c != 0) {
        return c;
    }
    return alen < blen ? -1 : alen > blen ? 1 : 0;
}

/* ---- The model -------------------------------------------------------------- */

static int model_find(const struct model* m, const uint8_t* key, uint32_t klen, uint32_t* pos) {
    uint32_t lo = 0;
    uint32_t hi = m->n;
    while (lo < hi) {
        uint32_t mid = (lo + hi) / 2;
        if (key_cmp(m->e[mid].key, m->e[mid].klen, key, klen) < 0) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    *pos = lo;
    return lo < m->n && key_cmp(m->e[lo].key, m->e[lo].klen, key, klen) == 0;
}

/* An entry, live or a tombstone, at the model's clock. */
static void model_put(
    struct model* m, const uint8_t* key, uint32_t klen, uint32_t vlen, uint64_t vseed, int tomb) {
    uint32_t pos;
    if (!model_find(m, key, klen, &pos)) {
        check(m->n < MODEL_MAX, "the model is full");
        memmove(&m->e[pos + 1], &m->e[pos], (m->n - pos) * sizeof m->e[0]);
        m->n++;
        m->e[pos].klen = klen;
        memcpy(m->e[pos].key, key, klen);
    }
    m->e[pos].vlen = tomb ? 0 : vlen;
    m->e[pos].vseed = vseed;
    m->e[pos].tombstone = (uint32_t)tomb;
    m->e[pos].clock = m->clock;
}

/* The write rule, as the model expects it. 0 or KVT_E_CLOCK. */
static int64_t model_advance(struct model* m, uint64_t now_ms) {
    uint64_t l = m->clock >> 16;
    uint64_t c = m->clock & 0xFFFF;
    if (now_ms > l) {
        m->clock = now_ms << 16;
        return 0;
    }
    if (c == 0xFFFF) {
        return KVT_E_CLOCK;
    }
    m->clock = (l << 16) | (c + 1);
    return 0;
}

/* ---- Random keys and values ----------------------------------------------- */

static uint32_t rnd_key(uint8_t* key) {
    uint32_t r = rnd_below(100);
    uint32_t len =
        r < 70   ? 1 + rnd_below(5)
        : r < 97 ? 20 + rnd_below(60)
                 : 1 + rnd_below(KVT_KEY_MAX);
    for (uint32_t i = 0; i < len; i++) {
        key[i] = len <= 5 ? (uint8_t)('a' + rnd_below(3)) : (uint8_t)rnd();
    }
    return len;
}

static uint32_t rnd_vlen(void) {
    uint32_t r = rnd_below(100);
    if (r < 70) {
        return rnd_below(64);
    }
    if (r < 95) {
        return 64 + rnd_below(3000); /* past the leaf's inline size: a run in the store */
    }
    return 3000 + rnd_below(60000);
}

/* ---- Checks ------------------------------------------------------------------- */

static void expect_entry(struct kvt* t, int64_t txn, const struct entry* e) {
    struct kvt_entry got;
    int64_t          r = kvt_get(t, txn, e->key, e->klen, &got);
    if (e->tombstone) {
        check(
            r == KV_E_NOTFOUND && got.tombstone && got.clock == e->clock,
            "a tombstone as the model has it");
        return;
    }
    check(
        r == (int64_t)e->vlen && !got.tombstone && got.clock == e->clock,
        "an entry's length and clock");
    gen_value(vbuf, e->vlen, e->vseed);
    check(e->vlen == 0 || memcmp(got.value, vbuf, e->vlen) == 0, "an entry's bytes");
}

static void expect_absent(struct kvt* t, int64_t txn, const uint8_t* key, uint32_t klen) {
    struct kvt_entry got;
    check(kvt_get(t, txn, key, klen, &got) == KV_E_NOTFOUND && !got.tombstone, "an absent key");
}

static void expect_cursor(const struct kvt_cursor* c, const struct entry* e) {
    check(
        !c->at_end && c->key_len == e->klen && memcmp(c->key, e->key, e->klen) == 0,
        "the cursor's key");
    check(c->e.value_len == e->vlen && c->e.clock == e->clock, "the cursor's entry");
    gen_value(vbuf, e->vlen, e->vseed);
    check(e->vlen == 0 || memcmp(c->e.value, vbuf, e->vlen) == 0, "the cursor's value");
}

/* Every live entry of the model, forward and back. */
static void expect_scan(struct kvt* t, int64_t txn, const struct model* m) {
    struct kvt_cursor c;
    int64_t           r = kvt_seek(t, txn, &c, NULL, 0);
    for (uint32_t i = 0; i < m->n; i++) {
        if (m->e[i].tombstone) {
            continue;
        }
        check(r == 0, "a scan reaches every live entry");
        expect_cursor(&c, &m->e[i]);
        r = kvt_next(t, &c);
    }
    check(r == KV_E_NOTFOUND && c.at_end, "a scan ends after the last live entry");
    r = kvt_prev(t, &c);
    for (uint32_t i = m->n; i > 0; i--) {
        if (m->e[i - 1].tombstone) {
            continue;
        }
        check(r == 0, "a scan back reaches every live entry");
        expect_cursor(&c, &m->e[i - 1]);
        r = kvt_prev(t, &c);
    }
    check(r == KV_E_NOTFOUND, "a scan back ends at the first live entry");
}

/* The root hash of root in a reader of t. */
static void root_hash_of(struct kvt* t, uint32_t root, uint8_t out[32]) {
    int64_t r = kv_begin_read(t->s, root);
    check(r >= 0 && kvt_root_hash(t, r, out) == 0, "a root hash");
    check(kv_end_read(t->s, r) == 0, "the hash's reader ends");
    uint32_t flags = 0;
    uint8_t  entry[32];
    check(
        kv_root_hash(t->s->base, root, &flags, entry) == 0 && flags == KV_ROOT_TREE
            && memcmp(entry, out, 32) == 0,
        "the meta page's root entry has the tree's root hash");
}

/* Every map entry of two roots but the meta entry, equal byte for byte. */
static void expect_identical(struct kv* s, uint32_t a, uint32_t b) {
    int64_t          ra = kv_begin_read(s, a);
    int64_t          rb = kv_begin_read(s, b);
    struct kv_cursor ca;
    struct kv_cursor cb;
    int64_t          oka = kv_seek(s, ra, &ca, NULL, 0);
    int64_t          okb = kv_seek(s, rb, &cb, NULL, 0);
    while (oka == 0 || okb == 0) {
        if (oka == 0 && ca.key_len == 1 && ca.key[0] == KVT_META_KEY) {
            oka = kv_next(s, &ca);
            continue;
        }
        if (okb == 0 && cb.key_len == 1 && cb.key[0] == KVT_META_KEY) {
            okb = kv_next(s, &cb);
            continue;
        }
        check(oka == 0 && okb == 0, "two trees with the same entries have the same nodes");
        check(
            ca.key_len == cb.key_len && memcmp(ca.key, cb.key, ca.key_len) == 0
                && ca.value_len == cb.value_len && memcmp(ca.value, cb.value, ca.value_len) == 0,
            "a node equal in both trees");
        oka = kv_next(s, &ca);
        okb = kv_next(s, &cb);
    }
    check(kv_end_read(s, ra) == 0 && kv_end_read(s, rb) == 0, "the comparison's readers end");
}

/* The committed model rebuilt into a fork of the empty tree, in the given
 * order, with the entries' own clocks: the same hash and the same nodes. */
static void expect_rebuild(const struct model* m, int shuffled) {
    phase = shuffled ? "rebuild, shuffled" : "rebuild, sorted";
    int64_t f = kv_fork(&store, empty_root);
    check(f > 0, "a fork of the empty tree");
    int64_t w = kvt_begin_write(&tree, (uint32_t)f, 1);
    check(w == KV_WRITER, "the rebuild's writer");
    static uint32_t order[MODEL_MAX];
    for (uint32_t i = 0; i < m->n; i++) {
        order[i] = i;
    }
    if (shuffled) {
        for (uint32_t i = m->n; i > 1; i--) {
            uint32_t j = rnd_below(i);
            uint32_t k = order[i - 1];
            order[i - 1] = order[j];
            order[j] = k;
        }
    }
    for (uint32_t i = 0; i < m->n; i++) {
        const struct entry* e = &m->e[order[i]];
        gen_value(vbuf2, e->vlen, e->vseed);
        check(
            kvt_put_clocked(&tree, w, e->key, e->klen, vbuf2, e->vlen, e->clock, e->tombstone) == 0,
            "a rebuild's put");
    }
    check(kvt_commit(&tree, w) > 0, "the rebuild commits");
    check(kvt_verify(&tree, (uint32_t)f) == 0, "the rebuilt tree verifies");
    uint8_t ha[32];
    uint8_t hb[32];
    root_hash_of(&tree, 0, ha);
    root_hash_of(&tree, (uint32_t)f, hb);
    check(memcmp(ha, hb, 32) == 0, "the rebuilt tree has the same root hash");
    expect_identical(&store, 0, (uint32_t)f);
    check(kv_root_drop(&store, (uint32_t)f) == 0, "the rebuilt tree goes");
}

/* A copy of the buffer, reopened: the committed state. */
static void expect_crash_copy(void) {
    memcpy(copy, buf, (uint64_t)store.blocks * KV_BLOCK_SIZE);
    check(kv_open(&copy_store, copy, store.blocks, CAPACITY, 1, 0) == 0, "a copy opens");
    kvt_attach(&copy_tree, &copy_store);
    check(kv_verify(&copy_store) == 0 && kvt_verify(&copy_tree, 0) == 0, "a copy verifies");
    int64_t r = kv_begin_read(&copy_store, 0);
    expect_scan(&copy_tree, r, &committed);
    check(kv_end_read(&copy_store, r) == 0, "the copy's reader ends");
}

/* ---- Diff and merge ------------------------------------------------------------ */

/* The differences between two models, in key order, each checked against
 * the iterator's next; then the iterator must end. Entries equal in clock,
 * tombstone and bytes are not differences. */
static void expect_diff(int64_t ra, int64_t rb, const struct model* a, const struct model* b) {
    check(kvt_diff_begin(&tree, ra, rb, &diff) == 0, "a diff begins");
    uint32_t i = 0;
    uint32_t j = 0;
    while (i < a->n || j < b->n) {
        int c = i < a->n && j < b->n ? key_cmp(a->e[i].key, a->e[i].klen, b->e[j].key, b->e[j].klen)
              : i < a->n             ? -1
                                     : 1;
        const struct entry* ea = c <= 0 ? &a->e[i] : NULL;
        const struct entry* eb = c >= 0 ? &b->e[j] : NULL;
        if (c <= 0) {
            i++;
        }
        if (c >= 0) {
            j++;
        }
        if (ea != NULL && eb != NULL && ea->clock == eb->clock && ea->tombstone == eb->tombstone
            && ea->vlen == eb->vlen && ea->vseed == eb->vseed)
        {
            continue;
        }
        check(kvt_diff_next(&tree, &diff) == 0, "a difference the models have");
        const struct entry* e = ea != NULL ? ea : eb;
        check(
            diff.key_len == e->klen && memcmp(diff.key, e->key, e->klen) == 0,
            "the difference's key");
        check(
            (diff.has_a != 0) == (ea != NULL) && (diff.has_b != 0) == (eb != NULL),
            "which sides have it");
        if (ea != NULL) {
            check(
                diff.a.clock == ea->clock && diff.a.tombstone == ea->tombstone
                    && diff.a.value_len == ea->vlen,
                "A's entry");
        }
        if (eb != NULL) {
            check(
                diff.b.clock == eb->clock && diff.b.tombstone == eb->tombstone
                    && diff.b.value_len == eb->vlen,
                "B's entry");
        }
    }
    check(
        kvt_diff_next(&tree, &diff) == KV_E_NOTFOUND, "the diff ends with the models' differences");
    check(kvt_diff_next(&tree, &diff) == KV_E_NOTFOUND, "the diff stays ended");
}

/* The model of a merge: for each key the entry with the higher clock. The
 * test keeps the two sides' clocks apart, so no tie needs the hash. */
static void model_merge(const struct model* a, const struct model* b, struct model* out) {
    out->n = 0;
    uint32_t i = 0;
    uint32_t j = 0;
    while (i < a->n || j < b->n) {
        int c = i < a->n && j < b->n ? key_cmp(a->e[i].key, a->e[i].klen, b->e[j].key, b->e[j].klen)
              : i < a->n             ? -1
                                     : 1;
        if (c < 0) {
            out->e[out->n++] = a->e[i++];
        } else if (c > 0) {
            out->e[out->n++] = b->e[j++];
        } else {
            check(
                a->e[i].clock != b->e[j].clock
                    || (a->e[i].tombstone == b->e[j].tombstone && a->e[i].vseed == b->e[j].vseed),
                "no clock tie between the sides");
            out->e[out->n++] = a->e[i].clock >= b->e[j].clock ? a->e[i] : b->e[j];
            i++;
            j++;
        }
    }
    out->clock = a->clock > b->clock ? a->clock : b->clock;
}

/* Every entry of a model, tombstones included, through a reader. */
static void expect_all(struct kvt* t, int64_t txn, const struct model* m) {
    for (uint32_t i = 0; i < m->n; i++) {
        expect_entry(t, txn, &m->e[i]);
    }
}

/* A fork of root 0 edited apart from it, on odd milliseconds against root
 * 0's even ones: the diff as the models say, the merge both ways to one
 * hash and the entries last writer wins predicts, then no difference. */
static void forks(uint64_t* now_ms) {
    phase = "forks";
    int64_t f = kv_fork(&store, 0);
    check(f > 0, "a fork of the tree");
    forked = committed;
    for (uint32_t t = 0; t < 8; t++) {
        uint32_t      root = t % 2 == 0 ? (uint32_t)f : 0;
        struct model* m = root == 0 ? &live : &forked;
        *now_ms += 2 + rnd_below(50);
        uint64_t now =
            root == 0 ? *now_ms & ~1ull : *now_ms | 1ull; /* even for root 0, odd for the fork */
        check(model_advance(m, now) == 0, "the side's clock advances");
        int64_t w = kvt_begin_write(&tree, root, now);
        check(w == KV_WRITER, "a side's writer");
        uint32_t len = 1 + rnd_below(8);
        for (uint32_t i = 0; i < len; i++) {
            uint8_t  key[KVT_KEY_MAX];
            uint32_t klen;
            if (rnd_below(2) == 0 && committed.n > 0) { /* a key both sides have: a conflict */
                const struct entry* e = &committed.e[rnd_below(committed.n)];
                klen = e->klen;
                memcpy(key, e->key, klen);
            } else {
                klen = rnd_key(key);
            }
            if (rnd_below(4) == 0) {
                check(kvt_del(&tree, w, key, klen) == 0, "a side's del");
                model_put(m, key, klen, 0, 0, 1);
            } else {
                uint32_t vlen = rnd_vlen();
                uint64_t vseed = rnd();
                gen_value(vbuf2, vlen, vseed);
                check(kvt_put(&tree, w, key, klen, vbuf2, vlen) == 0, "a side's put");
                model_put(m, key, klen, vlen, vseed, 0);
            }
        }
        check(kvt_commit(&tree, w) > 0, "a side commits");
        if (root == 0) {
            committed = live;
        }
        check(kvt_verify(&tree, root) == 0, "the side verifies");
    }
    int64_t r0 = kv_begin_read(&store, 0);
    int64_t rf = kv_begin_read(&store, (uint32_t)f);
    expect_diff(r0, rf, &committed, &forked);
    expect_diff(rf, r0, &forked, &committed);
    expect_diff(r0, r0, &committed, &committed);
    check(kv_end_read(&store, r0) == 0 && kv_end_read(&store, rf) == 0, "the diff's readers end");
    model_merge(&committed, &forked, &merged);
    *now_ms += 10;
    int64_t applied = kvt_merge(&tree, 0, (uint32_t)f, *now_ms & ~1ull, &diff);
    check(applied >= 0, "the merge into root 0");
    check(kvt_verify(&tree, 0) == 0, "root 0 verifies after the merge");
    int64_t back = kvt_merge(&tree, (uint32_t)f, 0, *now_ms | 1ull, &diff);
    check(back >= 0, "the merge back into the fork");
    check(kvt_verify(&tree, (uint32_t)f) == 0, "the fork verifies after the merge back");
    uint8_t ha[32];
    uint8_t hb[32];
    root_hash_of(&tree, 0, ha);
    root_hash_of(&tree, (uint32_t)f, hb);
    check(memcmp(ha, hb, 32) == 0, "both sides have one root hash after merging both ways");
    expect_identical(&store, 0, (uint32_t)f);
    r0 = kv_begin_read(&store, 0);
    rf = kv_begin_read(&store, (uint32_t)f);
    expect_all(&tree, r0, &merged);
    expect_scan(&tree, rf, &merged);
    check(
        kvt_diff_begin(&tree, r0, rf, &diff) == 0 && kvt_diff_next(&tree, &diff) == KV_E_NOTFOUND,
        "no difference left");
    struct kvt_info info;
    check(
        kvt_info(&tree, r0, &info) == 0 && info.meta.clock > merged.clock,
        "the merged clock is past both sides'");
    check(kv_end_read(&store, r0) == 0 && kv_end_read(&store, rf) == 0, "the merged readers end");
    committed = merged;
    live = merged;
    live.clock = info.meta.clock;
    committed.clock = info.meta.clock;
    /* Against an empty tree: every entry, tombstones included, is a difference. */
    int64_t re = kv_begin_read(&store, empty_root);
    r0 = kv_begin_read(&store, 0);
    struct model none;
    none.n = 0;
    expect_diff(r0, re, &committed, &none);
    check(
        kv_end_read(&store, r0) == 0 && kv_end_read(&store, re) == 0,
        "the empty diff's readers end");
    check(kv_root_drop(&store, (uint32_t)f) == 0, "the fork goes");
}

/* ---- One seed ------------------------------------------------------------------ */

static void do_put(int64_t w) {
    uint8_t  key[KVT_KEY_MAX];
    uint32_t klen = rnd_key(key);
    uint32_t vlen = rnd_vlen();
    uint64_t vseed = rnd();
    gen_value(vbuf2, vlen, vseed);
    trace_op('P', key, klen);
    check(kvt_put(&tree, w, key, klen, vbuf2, vlen) == 0, "kvt_put");
    model_put(&live, key, klen, vlen, vseed, 0);
    uint32_t pos;
    check(model_find(&live, key, klen, &pos), "the model has the key");
    expect_entry(&tree, w, &live.e[pos]);
}

static void do_del(int64_t w) {
    uint8_t  key[KVT_KEY_MAX];
    uint32_t klen;
    if (live.n > 0 && rnd_below(3) != 0) {
        const struct entry* e = &live.e[rnd_below(live.n)];
        klen = e->klen;
        memcpy(key, e->key, klen);
    } else {
        klen = rnd_key(key);
    }
    trace_op('D', key, klen);
    check(kvt_del(&tree, w, key, klen) == 0, "kvt_del");
    model_put(&live, key, klen, 0, 0, 1);
    uint32_t pos;
    check(model_find(&live, key, klen, &pos), "the model has the tombstone");
    expect_entry(&tree, w, &live.e[pos]);
}

static void run_seed(uint64_t seed, uint8_t branch_factor) {
    uint8_t hash_key[32];
    seed_now = seed;
    rng = seed * 0x9E3779B97F4A7C15ull + 7;
    phase = "setup";
    memset(buf, 0, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    for (uint32_t i = 0; i < 32; i++) {
        hash_key[i] = (uint8_t)rnd();
    }
    live.n = 0;
    live.clock = 0;
    committed = live;
    check(kv_open(&store, buf, 1, CAPACITY, 1, 0) == 0, "the store opens");
    kvt_attach(&tree, &store);
    check(kvt_begin_write(&tree, 0, 5) == KV_E_INVALID, "a writer on a root that is no tree");
    check(kvt_init(&tree, 0, hash_key, seed, branch_factor) == 0, "the tree");
    trace_bf = branch_factor;
    int64_t f = kv_fork(&store, 0);
    check(f > 0, "the empty tree kept aside");
    empty_root = (uint32_t)f;
    check(kvt_verify(&tree, 0) == 0, "an empty tree verifies");
    uint64_t now_ms = 1000;
    for (op_now = 0; op_now < OPS;) {
        phase = "transaction";
        if (rnd_below(3) != 0) {
            now_ms += 1 + rnd_below(100);
        }
        struct model before = live;
        trace_op('B', NULL, 0);
        int64_t expect = model_advance(&live, now_ms);
        int64_t w = kvt_begin_write(&tree, 0, now_ms);
        check(expect == 0 && w == KV_WRITER, "the writer, with the clock advanced");
        uint32_t len = 1 + rnd_below(12);
        for (uint32_t i = 0; i < len && op_now < OPS; i++, op_now++, ops_total++) {
            phase = "operation";
            if (rnd_below(4) == 0) {
                do_del(w);
            } else {
                do_put(w);
            }
            uint8_t  key[KVT_KEY_MAX];
            uint32_t klen = rnd_key(key);
            uint32_t pos;
            if (!model_find(&live, key, klen, &pos)) {
                expect_absent(&tree, w, key, klen);
            }
        }
        if (rnd_below(10) == 0) {
            check(kvt_abort(&tree, w) == 0, "kvt_abort");
            live = before;
        } else {
            check(kvt_commit(&tree, w) > 0, "kvt_commit");
            uint8_t committed_hash[32];
            root_hash_of(&tree, 0, committed_hash); /* and the meta page's entry with it */
            committed = live;
        }
        phase = "after the transaction";
        check(kvt_verify(&tree, 0) == 0, "the tree verifies after a transaction");
        struct kvt_info info;
        int64_t         r = kv_begin_read(&store, 0);
        check(r >= 0 && kvt_info(&tree, r, &info) == 0, "the tree's info");
        check(
            info.meta.clock == committed.clock && info.meta.branch_factor == branch_factor,
            "the tree's clock");
        expect_scan(&tree, r, &committed);
        for (uint32_t i = 0; i < 8 && committed.n > 0; i++) {
            expect_entry(&tree, r, &committed.e[rnd_below(committed.n)]);
        }
        check(kv_end_read(&store, r) == 0, "the reader ends");
        txns_total++;
        if (txns_total % 5 == 0) {
            expect_rebuild(&committed, txns_total % 10 == 0);
        }
        if (txns_total % 9 == 0) {
            expect_crash_copy();
        }
    }
    forks(&now_ms);
    struct kvt_info info;
    int64_t         r = kv_begin_read(&store, 0);
    check(r >= 0 && kvt_info(&tree, r, &info) == 0, "the final info");
    check(kv_end_read(&store, r) == 0, "the final reader ends");
    struct kv_stat st;
    kv_stat(&store, &st);
    printf(
        "kvttest: seed %" PRIu64 " at branch factor %u: %u entries, %u levels, %u blocks\n",
        seed,
        branch_factor,
        committed.n,
        info.levels,
        st.blocks);
}

/* ---- The refusals, the clock's end, and the corruption checks ----------------- */

static void refusals(void) {
    uint8_t hash_key[32];
    uint8_t key[KVT_KEY_MAX + 1];
    phase = "refusals";
    seed_now = 0;
    op_now = 0;
    rng = 99;
    memset(hash_key, 7, sizeof hash_key);
    memset(key, 'k', sizeof key);
    memset(buf, 0, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    check(kv_open(&store, buf, 1, CAPACITY, 1, 0) == 0, "the store opens");
    kvt_attach(&tree, &store);
    check(kvt_init(&tree, 0, hash_key, 1, 1) == KV_E_INVALID, "a branch factor of 1");
    check(kvt_init(&tree, 0, hash_key, 1, 129) == KV_E_INVALID, "a branch factor of 129");
    check(kvt_init(&tree, 0, hash_key, 1, 4) == 0, "a tree at branch factor 4");
    check(kvt_init(&tree, 0, hash_key, 1, 4) == KV_E_INVALID, "a tree over a tree");
    int64_t w = kvt_begin_write(&tree, 0, 10);
    check(w == KV_WRITER, "the writer");
    check(kvt_begin_write(&tree, 0, 10) == KV_E_BUSY, "a second writer");
    check(kvt_put(&tree, w, key, 0, vbuf, 1) == KV_E_INVALID, "a key of 0 bytes");
    check(kvt_put(&tree, w, key, KVT_KEY_MAX + 1, vbuf, 1) == KV_E_INVALID, "a key of 511 bytes");
    check(kvt_put(&tree, w, key, 1, vbuf, KVT_VALUE_MAX + 1) == KV_E_INVALID, "a value too long");
    check(kvt_put(&tree, w, key, KVT_KEY_MAX, vbuf, 100) == 0, "the largest key");
    struct kvt_entry e;
    check(kvt_get(&tree, w, key, 0, &e) == KV_E_INVALID, "a get of a key of 0 bytes");
    check(kvt_commit(&tree, w) > 0, "the commit");
    check(kvt_commit(&tree, w) == KV_E_INVALID, "a commit without a writer");

    /* The clock: 65,535 transactions in one millisecond, then none. */
    phase = "the clock";
    for (uint32_t i = 0; i < 65535; i++) {
        w = kvt_begin_write(&tree, 0, 10);
        check(w == KV_WRITER, "a transaction within the millisecond");
        check(kvt_commit(&tree, w) > 0, "its commit");
        if (i % 2000 == 1999) { /* each commit copies the meta entry's path: garbage */
            check(kv_compact(&store) > 0, "a compaction between the transactions");
        }
    }
    check(
        kvt_begin_write(&tree, 0, 10) == KVT_E_CLOCK,
        "the 65,536th transaction in one millisecond");
    check(kvt_begin_write(&tree, 0, 11) == KV_WRITER, "the next millisecond");
    check(kvt_abort(&tree, KV_WRITER) == 0, "its abort");
    struct kvt_info info;
    int64_t         r = kv_begin_read(&store, 0);
    check(
        kvt_info(&tree, r, &info) == 0 && info.meta.clock == ((10ull << 16) | 0xFFFF),
        "the clock at its end");
    check(kv_end_read(&store, r) == 0, "the clock's reader ends");

    /* Corruption, on a copy: a leaf's hash, a branch node gone, a branch
     * node added. */
    phase = "corruption";
    w = kvt_begin_write(&tree, 0, 20);
    for (uint32_t i = 0; i < 200; i++) {
        key[0] = (uint8_t)i;
        key[1] = (uint8_t)(i >> 8);
        check(kvt_put(&tree, w, key, 8, vbuf, 16) == 0, "an entry for the corruption checks");
    }
    check(kvt_commit(&tree, w) > 0, "the entries commit");
    memcpy(copy, buf, (uint64_t)store.blocks * KV_BLOCK_SIZE);
    check(kv_open(&copy_store, copy, store.blocks, CAPACITY, 1, 0) == 0, "the copy opens");
    kvt_attach(&copy_tree, &copy_store);
    check(kvt_verify(&copy_tree, 0) == 0, "the copy verifies");
    int64_t          rd = kv_begin_read(&copy_store, 0);
    struct kv_cursor c;
    check(kv_seek(&copy_store, rd, &c, NULL, 0) == 0 && c.key[0] == 0, "the first leaf");
    uint8_t* leaf = (uint8_t*)c.value; /* into the mapping, which the test may corrupt */
    check(kv_end_read(&copy_store, rd) == 0, "the leaf's reader ends");
    leaf[0] ^= 1;
    check(kvt_verify(&copy_tree, 0) == KV_E_CORRUPT, "a leaf's hash changed");
    leaf[0] ^= 1;
    check(kvt_verify(&copy_tree, 0) == 0, "the leaf restored");
    int64_t cw = kv_begin_write(&copy_store, 0);
    uint8_t one = 1;
    check(
        kv_del(&copy_store, cw, &one, 1) == 0 && kv_commit(&copy_store, cw) > 0,
        "level 1's anchor deleted");
    check(kvt_verify(&copy_tree, 0) == KV_E_CORRUPT, "a chunk without its parent");
    memcpy(copy, buf, (uint64_t)store.blocks * KV_BLOCK_SIZE);
    check(kv_open(&copy_store, copy, store.blocks, CAPACITY, 1, 0) == 0, "the copy opens again");
    cw = kv_begin_write(&copy_store, 0);
    uint8_t stray[3] = { 1, 'z', 'z' };
    check(
        kv_put(&copy_store, cw, stray, 3, vbuf, 32) == 0 && kv_commit(&copy_store, cw) > 0,
        "a stray branch node");
    check(kvt_verify(&copy_tree, 0) == KV_E_CORRUPT, "a parent without a chunk");
    printf("kvttest: the refusals, the clock's end and the corruption checks pass\n");
}

int main(void) {
    buf = aligned_alloc(KV_PAGE_SIZE, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    copy = aligned_alloc(KV_PAGE_SIZE, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    check(buf != NULL && copy != NULL, "the buffers");
    static const uint8_t factors[3] = { 2, 4, 32 };
    for (uint64_t seed = 1; seed <= SEEDS; seed++) {
        run_seed(seed, factors[seed % 3]);
    }
    refusals();
    printf(
        "kvttest: %d seeds, %" PRIu64 " operations, %" PRIu64 " transactions: ok\n",
        SEEDS,
        ops_total,
        txns_total);
    free(buf);
    free(copy);
    return 0;
}
