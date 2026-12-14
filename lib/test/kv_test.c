/* lib/test/kv_test.c: the store's model test (docs/kv.md 6), built with the
 * host clang under ASan and UBSan and run by the Makefile on every build. A
 * buffer stands for the space; a sorted array of entries is the model;
 * random operations from a seed go to both and must agree, kv_verify runs
 * after every one, and a copy of the buffer taken between any two calls
 * reopens to the state of the last operation that wrote the meta page.
 * The refusals and the corruption checks come last, on a small store. */
#include "lib/kv.h"

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CAPACITY  64 /* blocks: 128 MiB per store */
#define SMALL     8  /* blocks of the small store: the limits are reachable */
#define MODEL_MAX 8192
#define OPS       2000 /* per seed */
#define SEEDS     8

struct entry {
    uint32_t klen;
    uint32_t vlen;
    uint64_t vseed;
    uint8_t  key[KV_KEY_MAX];
};

struct model {
    uint32_t     n;
    struct entry e[MODEL_MAX];
};

static struct kv     store;
static struct kv     copy_store;
static struct model  live;      /* what the writer sees */
static struct model  committed; /* what a reader and a reopened copy see */
static struct model  saved;     /* at a savepoint */
static struct model  forked;    /* a fork's tree */
static uint8_t*      buf;
static uint8_t*      copy;
static uint8_t       vbuf[KV_VALUE_MAX];
static uint8_t       vbuf2[KV_VALUE_MAX];
static uint64_t      rng;
static uint64_t      seed_now;
static uint32_t      op_now;
static uint64_t      ops_total;
static uint64_t      commits_total;
static const uint8_t key_none[1];
static const char*   phase = "start";

#define TRACE_MAX 48
struct trace {
    char     what;
    uint32_t klen;
    uint32_t vlen;
    uint8_t  key[KV_KEY_MAX];
};
static struct trace trace[TRACE_MAX];
static uint32_t     trace_n;

static void trace_op(char what, const uint8_t* key, uint32_t klen, uint32_t vlen) {
    struct trace* t = &trace[trace_n++ % TRACE_MAX];
    t->what = what;
    t->klen = klen;
    t->vlen = vlen;
    memcpy(t->key, key, klen);
}

static void dump_key(const uint8_t* key, uint32_t klen) {
    fprintf(stderr, "%u:", klen);
    for (uint32_t i = 0; i < klen && i < 8; i++) {
        fprintf(stderr, "%02x", key[i]);
    }
}

/* The committed tree of root 0, raw: every page with its first and last key. */
static void dump_tree(const struct kv* s, uint32_t page, uint32_t depth) {
    const uint8_t* p = s->base + (uint64_t)page * KV_PAGE_SIZE;
    uint16_t       count;
    memcpy(&count, p + 2, 2);
    fprintf(stderr, "%*spage %u kind %u count %u:", (int)depth * 2, "", page, p[0], count);
    for (uint32_t i = 0; i < count; i++) {
        uint16_t slot;
        uint16_t klen;
        memcpy(&slot, p + 16 + 2 * i, 2);
        memcpy(&klen, p + slot, 2);
        if (i < 3 || i + 3 >= count) {
            fprintf(stderr, " ");
            dump_key(p + slot + 8, klen);
        } else if (i == 3) {
            fprintf(stderr, " ...");
        }
    }
    fprintf(stderr, "\n");
    if (p[0] == 1 && depth < KV_DEPTH_MAX) {
        for (uint32_t i = 0; i < count; i++) {
            uint16_t slot;
            uint32_t child;
            memcpy(&slot, p + 16 + 2 * i, 2);
            memcpy(&child, p + slot + 4, 4);
            dump_tree(s, child, depth + 1);
        }
    }
}

static void check(int ok, const char* what) {
    if (!ok) {
        fprintf(
            stderr,
            "kvtest: FAILED: %s (seed %" PRIu64 ", op %u, %s)\n",
            what,
            seed_now,
            op_now,
            phase);
        if (store.reason != NULL) {
            fprintf(stderr, "kvtest: kv_verify: %s\n", store.reason);
            uint32_t root;
            memcpy(&root, store.base + 64, 4);
            if (root != 0) {
                dump_tree(&store, root, 0);
            }
            for (uint32_t i = trace_n > TRACE_MAX ? trace_n - TRACE_MAX : 0; i < trace_n; i++) {
                const struct trace* t = &trace[i % TRACE_MAX];
                fprintf(stderr, "  %c ", t->what);
                dump_key(t->key, t->klen);
                fprintf(stderr, " vlen %u\n", t->vlen);
            }
        }
        exit(1);
    }
}

int64_t kv_host_grow(struct kv* s) {
    (void)s; /* the buffer is at its capacity already */
    return 0;
}

_Noreturn void kv_host_fail(const char* what) {
    fprintf(stderr, "kvtest: kv_host_fail: %s (seed %" PRIu64 ", op %u)\n", what, seed_now, op_now);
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

/* The bytes of a value: a function of its seed, so the model keeps no bytes. */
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

/* ---- The model ------------------------------------------------------------- */

/* The first entry whose key is at least key; whether it is equal. */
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

static void model_put(
    struct model* m, const uint8_t* key, uint32_t klen, uint32_t vlen, uint64_t vseed) {
    uint32_t pos;
    if (!model_find(m, key, klen, &pos)) {
        check(m->n < MODEL_MAX, "the model is full");
        memmove(&m->e[pos + 1], &m->e[pos], (m->n - pos) * sizeof m->e[0]);
        m->n++;
        m->e[pos].klen = klen;
        memcpy(m->e[pos].key, key, klen);
    }
    m->e[pos].vlen = vlen;
    m->e[pos].vseed = vseed;
}

static int model_del(struct model* m, const uint8_t* key, uint32_t klen) {
    uint32_t pos;
    if (!model_find(m, key, klen, &pos)) {
        return 0;
    }
    memmove(&m->e[pos], &m->e[pos + 1], (m->n - pos - 1) * sizeof m->e[0]);
    m->n--;
    return 1;
}

/* ---- Random keys and values ------------------------------------------------ */

/* Short keys over three letters, so that keys repeat; keys of a few hundred
 * random bytes, so that pages hold few nodes and the tree gets deep; a key
 * of any length now and then. */
static uint32_t rnd_key(uint8_t* key) {
    uint32_t r = rnd_below(100);
    uint32_t len =
        r < 60   ? 1 + rnd_below(6)
        : r < 95 ? 150 + rnd_below(100)
                 : 1 + rnd_below(KV_KEY_MAX);
    for (uint32_t i = 0; i < len; i++) {
        key[i] = len <= 6 ? (uint8_t)('a' + rnd_below(3)) : (uint8_t)rnd();
    }
    return len;
}

static uint32_t rnd_vlen(void) {
    uint32_t r = rnd_below(1000);
    if (r < 600) {
        return rnd_below(31);
    }
    if (r < 900) {
        return 31 + rnd_below(KV_INLINE_MAX - 30);
    }
    if (r < 990) {
        return KV_INLINE_MAX + 1 + rnd_below(16384);
    }
    return KV_INLINE_MAX + 1 + rnd_below(KV_VALUE_MAX - KV_INLINE_MAX);
}

/* ---- Checks against the model ----------------------------------------------- */

static void expect_value(struct kv* s, int64_t txn, const struct entry* e) {
    const uint8_t* v = NULL;
    int64_t        n = kv_get(s, txn, e->key, e->klen, &v);
    check(n == (int64_t)e->vlen, "kv_get's length matches the model");
    gen_value(vbuf, e->vlen, e->vseed);
    check(e->vlen == 0 || memcmp(v, vbuf, e->vlen) == 0, "kv_get's bytes match the model");
}

static void expect_absent(struct kv* s, int64_t txn, const uint8_t* key, uint32_t klen) {
    const uint8_t* v = NULL;
    check(kv_get(s, txn, key, klen, &v) == KV_E_NOTFOUND, "kv_get of an absent key");
}

static void expect_cursor(const struct kv_cursor* c, const struct entry* e) {
    if (c->at_end || c->key_len != e->klen || memcmp(c->key, e->key, e->klen) != 0) {
        fprintf(stderr, "kvtest: cursor at ");
        if (c->at_end) {
            fprintf(stderr, "the end");
        } else {
            dump_key(c->key, c->key_len);
        }
        fprintf(stderr, ", the model at ");
        dump_key(e->key, e->klen);
        fprintf(stderr, "\n");
    }
    check(
        !c->at_end && c->key_len == e->klen && memcmp(c->key, e->key, e->klen) == 0,
        "the cursor's key");
    check(c->value_len == e->vlen, "the cursor's value length");
    gen_value(vbuf, e->vlen, e->vseed);
    check(e->vlen == 0 || memcmp(c->value, vbuf, e->vlen) == 0, "the cursor's value");
}

/* Every entry of the model in order, forward and back. */
static void expect_scan(struct kv* s, int64_t txn, const struct model* m) {
    struct kv_cursor c;
    int64_t          r = kv_seek(s, txn, &c, NULL, 0);
    for (uint32_t i = 0; i < m->n; i++) {
        check(r == 0, "a scan reaches every entry");
        expect_cursor(&c, &m->e[i]);
        r = kv_next(s, &c);
    }
    check(r == KV_E_NOTFOUND && c.at_end, "a scan ends after the last entry");
    check(kv_next(s, &c) == KV_E_NOTFOUND, "kv_next past the end stays there");
    r = kv_prev(s, &c);
    for (uint32_t i = m->n; i > 0; i--) {
        check(r == 0, "a scan back reaches every entry");
        expect_cursor(&c, &m->e[i - 1]);
        r = kv_prev(s, &c);
    }
    check(r == KV_E_NOTFOUND, "a scan back ends at the first entry");
    if (m->n > 0) {
        expect_cursor(&c, &m->e[0]);
    }
}

/* A seek to a random key and a few steps each way, against the model. */
static void expect_seek(struct kv* s, int64_t txn, const struct model* m) {
    uint8_t          key[KV_KEY_MAX];
    uint32_t         klen = rnd_key(key);
    uint32_t         pos;
    struct kv_cursor c;
    model_find(m, key, klen, &pos);
    int64_t r = kv_seek(s, txn, &c, key, klen);
    check(
        (r == 0) == (pos < m->n),
        "a seek finds an entry when the model has one at or after the key");
    uint32_t at = pos;
    for (uint32_t i = 0; i < 10 && r == 0; i++) {
        expect_cursor(&c, &m->e[at]);
        r = kv_next(s, &c);
        at++;
        check((r == 0) == (at < m->n), "kv_next agrees with the model");
    }
    if (m->n == 0) {
        return;
    }
    r = kv_seek(s, txn, &c, key, klen);
    at = pos;
    for (uint32_t i = 0; i < 10; i++) {
        r = kv_prev(s, &c);
        check((r == 0) == (at > 0), "kv_prev agrees with the model");
        if (r != 0) {
            break;
        }
        at--;
        expect_cursor(&c, &m->e[at]);
    }
}

/* A copy of the buffer, reopened: the committed state, verified. */
static void expect_crash_copy(void) {
    uint64_t bytes = (uint64_t)store.blocks * KV_BLOCK_SIZE;
    memcpy(copy, buf, bytes);
    check(kv_open(&copy_store, copy, store.blocks, CAPACITY, 1, 0) == 0, "a copy opens");
    check(kv_verify(&copy_store) == 0, "a copy verifies");
    int64_t r = kv_begin_read(&copy_store, 0);
    check(r >= 0, "a reader on the copy");
    expect_scan(&copy_store, r, &committed);
    check(kv_end_read(&copy_store, r) == 0, "the copy's reader ends");
}

/* ---- One seed ------------------------------------------------------------------ */

static void do_put(struct model* m, int64_t w) {
    uint8_t  key[KV_KEY_MAX];
    uint32_t klen = rnd_key(key);
    uint32_t vlen = rnd_vlen();
    uint64_t vseed = rnd();
    gen_value(vbuf2, vlen, vseed);
    trace_op('P', key, klen, vlen);
    if (rnd_below(2) == 0) { /* the same bytes as two parts, split anywhere */
        uint32_t at = vlen == 0 ? 0 : rnd_below(vlen + 1);
        check(kv_put2(&store, w, key, klen, vbuf2, at, vbuf2 + at, vlen - at) == 0, "kv_put2");
    } else {
        check(kv_put(&store, w, key, klen, vbuf2, vlen) == 0, "kv_put");
    }
    model_put(m, key, klen, vlen, vseed);
    uint32_t pos;
    check(model_find(m, key, klen, &pos), "the model has the key");
    expect_value(&store, w, &m->e[pos]);
}

static void do_del(struct model* m, int64_t w) {
    uint8_t  key[KV_KEY_MAX];
    uint32_t klen;
    if (m->n > 0 && rnd_below(4) != 0) { /* mostly a key that exists */
        const struct entry* e = &m->e[rnd_below(m->n)];
        klen = e->klen;
        memcpy(key, e->key, klen);
    } else {
        klen = rnd_key(key);
    }
    int had = model_del(m, key, klen);
    trace_op('D', key, klen, 0);
    int64_t r = kv_del(&store, w, key, klen);
    check(had ? r == 0 : r == KV_E_NOTFOUND, "kv_del agrees with the model");
    expect_absent(&store, w, key, klen);
}

/* A few random entries of m through txn. */
static void expect_some(int64_t txn, const struct model* m) {
    for (uint32_t i = 0; i < 4 && m->n > 0; i++) {
        expect_value(&store, txn, &m->e[rnd_below(m->n)]);
    }
}

/* One transaction of len operations on root with model m: committed, or
 * aborted and the model restored from before. Whether it committed. */
static int do_txn(uint32_t root, struct model* m, const struct model* before, uint32_t len) {
    int64_t w = kv_begin_write(&store, root);
    check(w == KV_WRITER, "the writer");
    trace_op('B', key_none, 0, 0);
    for (uint32_t i = 0; i < len; i++) {
        if (rnd_below(3) == 0) {
            do_del(m, w);
        } else {
            do_put(m, w);
        }
    }
    if (rnd_below(100) < 15) {
        check(kv_abort(&store, w) == 0, "kv_abort");
        *m = *before;
        return 0;
    }
    check(kv_commit(&store, w) > 0, "kv_commit");
    return 1;
}

/* Root 0 and a fork of it diverge over a few transactions each, both
 * trees right throughout and after a compaction; then the fork lands on
 * root 0 and goes. */
/* The root entry's flag and hash (docs/snapshots.md 3): set by the writer,
 * copied by a fork and a root set, kept by a plain transaction and a
 * compaction, cleared by a drop, read from the page's bytes. */
static void root_entries(void) {
    phase = "root entries";
    uint8_t  h1[32];
    uint8_t  h2[32];
    uint8_t  got[32];
    uint32_t flags = 0;
    memset(h1, 0x11, sizeof h1);
    memset(h2, 0x22, sizeof h2);
    check(kv_root_hash(buf, 0, &flags, got) == 0 && flags == 0, "root 0 is no tree yet");
    int64_t w = kv_begin_write(&store, 0);
    check(w == KV_WRITER && kv_set_root_hash(&store, w, h1) == 0, "the writer sets a hash");
    check(kv_commit(&store, w) > 0, "the hash commits");
    check(
        kv_root_hash(buf, 0, &flags, got) == 0 && flags == KV_ROOT_TREE && memcmp(got, h1, 32) == 0,
        "the entry has the flag and the hash");
    int64_t f = kv_fork(&store, 0);
    check(f > 0, "a fork");
    check(
        kv_root_hash(buf, (uint32_t)f, &flags, got) == 0 && flags == KV_ROOT_TREE
            && memcmp(got, h1, 32) == 0,
        "the fork copies them");
    w = kv_begin_write(&store, (uint32_t)f);
    check(w == KV_WRITER && kv_put(&store, w, (const uint8_t*)"k", 1, h2, 4) == 0, "a plain put");
    check(kv_commit(&store, w) > 0, "a plain transaction commits");
    check(
        kv_root_hash(buf, (uint32_t)f, &flags, got) == 0 && flags == KV_ROOT_TREE
            && memcmp(got, h1, 32) == 0,
        "a plain transaction leaves them as they were");
    w = kv_begin_write(&store, 0);
    check(w == KV_WRITER && kv_set_root_hash(&store, w, h2) == 0 && kv_commit(&store, w) > 0, "h2");
    check(kv_root_set(&store, (uint32_t)f, 0) == 0, "the fork set from root 0");
    check(
        kv_root_hash(buf, (uint32_t)f, &flags, got) == 0 && memcmp(got, h2, 32) == 0,
        "a root set copies them");
    check(kv_root_drop(&store, (uint32_t)f) == 0, "the fork dropped");
    check(kv_root_hash(buf, (uint32_t)f, &flags, got) == KV_E_INVALID, "a dropped root has none");
    check(kv_compact(&store) > 0 && kv_verify(&store) == 0, "a compaction");
    check(
        kv_root_hash(buf, 0, &flags, got) == 0 && flags == KV_ROOT_TREE && memcmp(got, h2, 32) == 0,
        "a compaction keeps them");
    check(kv_root_hash(buf, KV_ROOTS_MAX, &flags, got) == KV_E_INVALID, "a root out of range");
    check(kv_root_hash(vbuf, 0, &flags, got) == KV_E_FORMAT, "a page that is no store's");
}

static void forks(void) {
    phase = "forks";
    struct kv_stat before;
    struct kv_stat after;
    kv_stat(&store, &before);
    int64_t f = kv_fork(&store, 0);
    check(f > 0 && f < KV_ROOTS_MAX, "a fork");
    kv_stat(&store, &after);
    check(
        after.frontier == before.frontier && after.roots == before.roots + 1,
        "a fork costs no page");
    forked = committed;
    for (uint32_t t = 0; t < 12; t++) {
        uint32_t len = 1 + rnd_below(12);
        if (t % 3 == 2) {
            if (do_txn(0, &live, &committed, len)) {
                committed = live;
            }
        } else {
            saved = forked;
            do_txn((uint32_t)f, &forked, &saved, len);
        }
        check(kv_verify(&store) == 0, "the store verifies with two roots");
        int64_t r0 = kv_begin_read(&store, 0);
        int64_t rf = kv_begin_read(&store, (uint32_t)f);
        check(r0 >= 0 && rf >= 0, "readers on both roots");
        expect_some(r0, &committed);
        expect_some(rf, &forked);
        check(kv_end_read(&store, r0) == 0 && kv_end_read(&store, rf) == 0, "both readers end");
    }
    check(kv_compact(&store) > 0, "a compaction with two roots");
    check(kv_verify(&store) == 0, "the store verifies after compacting two roots");
    int64_t r0 = kv_begin_read(&store, 0);
    int64_t rf = kv_begin_read(&store, (uint32_t)f);
    expect_scan(&store, r0, &committed);
    expect_scan(&store, rf, &forked);
    check(kv_end_read(&store, r0) == 0 && kv_end_read(&store, rf) == 0, "the scans' readers end");
    check(kv_root_set(&store, 0, (uint32_t)f) == 0, "the fork lands on root 0");
    committed = forked;
    live = forked;
    r0 = kv_begin_read(&store, 0);
    expect_scan(&store, r0, &committed);
    check(kv_end_read(&store, r0) == 0, "root 0's reader ends");
    check(kv_root_drop(&store, (uint32_t)f) == 0, "the fork goes");
    check(kv_begin_read(&store, (uint32_t)f) == KV_E_INVALID, "no reader on a dropped root");
    check(kv_verify(&store) == 0, "the store verifies after the drop");
    expect_crash_copy();
}

/* Every entry but keep deleted in key order and committed: a compaction
 * after it is of a nearly empty store, or of an empty one, where the copy
 * writes nothing and the frontier stays in its block (docs/kv.md 4). */
static uint32_t drains, drains_empty;

static void drain(uint32_t keep) {
    phase = "drain";
    int64_t w = kv_begin_write(&store, 0);
    check(w == KV_WRITER, "the drain's writer");
    while (live.n > keep) {
        struct entry e = live.e[0];
        trace_op('D', e.key, e.klen, 0);
        check(kv_del(&store, w, e.key, e.klen) == 0, "a drain's delete");
        model_del(&live, e.key, e.klen);
    }
    check(kv_commit(&store, w) > 0, "the drain commits");
    committed = live;
    check(kv_verify(&store) == 0, "the store verifies after a drain");
    drains++;
    drains_empty += live.n == 0;
}

/* A compaction in a seed's run, checked against the model. */
static void seed_compact(void) {
    struct kv_stat before;
    struct kv_stat after;
    kv_stat(&store, &before);
    phase = "compaction";
    check(kv_compact(&store) > 0, "a compaction");
    kv_stat(&store, &after);
    check(
        (after.frontier != before.frontier || committed.n == 0) && after.txn == before.txn + 1,
        "a compaction moved the frontier, unless it had nothing to copy");
    check(kv_verify(&store) == 0, "the store verifies after a compaction");
    int64_t rd = kv_begin_read(&store, 0);
    expect_scan(&store, rd, &committed);
    check(kv_end_read(&store, rd) == 0, "the compaction's reader ends");
    expect_crash_copy();
}

/* A detour from a seed's run: the store's blocks and its struct kv, the
 * models and the generator set aside; every entry but zero to two drained,
 * a compaction of the nearly empty or empty store, and a few transactions
 * on it; then all of it put back, so that the run goes on as if the detour
 * had not been, and its own compactions see the trees they would have. The
 * struct kv is put back and not opened again: an open starts from a fresh
 * one, and what the run has accumulated in it, the reader slots above all,
 * is part of what the run tests. */
static uint8_t*     aside;
static struct kv    aside_store;
static struct model aside_live;
static struct model aside_committed;

static void drain_detour(void) {
    uint32_t blocks = store.blocks;
    uint64_t rng_at = rng;
    memcpy(aside, buf, (uint64_t)blocks * KV_BLOCK_SIZE);
    aside_store = store;
    aside_live = live;
    aside_committed = committed;
    drain(rnd_below(3));
    seed_compact();
    for (uint32_t t = 0; t < 8; t++) {
        phase = "after a drain and a compaction";
        if (do_txn(0, &live, &committed, 1 + rnd_below(8))) {
            committed = live;
        }
        check(kv_verify(&store) == 0, "the store verifies after a drain's compaction");
    }
    int64_t rd = kv_begin_read(&store, 0);
    expect_scan(&store, rd, &committed);
    check(kv_end_read(&store, rd) == 0, "the detour's reader ends");
    memcpy(buf, aside, (uint64_t)blocks * KV_BLOCK_SIZE);
    memset(
        buf + (uint64_t)blocks * KV_BLOCK_SIZE,
        0,
        (uint64_t)(store.blocks - blocks) * KV_BLOCK_SIZE);
    live = aside_live;
    committed = aside_committed;
    rng = rng_at;
    store = aside_store;
    check(kv_verify(&store) == 0, "the store set aside verifies");
}

static void run_seed(uint64_t seed) {
    seed_now = seed;
    rng = seed * 0x9E3779B97F4A7C15ull + 1;
    memset(buf, 0, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    live.n = 0;
    committed.n = 0;
    check(kv_open(&store, buf, 1, CAPACITY, 1, 0) == 0, "a new store opens");
    check(kv_verify(&store) == 0, "a new store verifies");
    uint32_t txns = 0;
    for (op_now = 0; op_now < OPS;) {
        uint32_t len = 1 + rnd_below(16);
        int64_t  reader = -1;
        if (rnd_below(3) == 0) {
            reader = kv_begin_read(&store, 0);
            check(reader >= 0, "a reader before the writes");
        }
        int64_t w = kv_begin_write(&store, 0);
        check(w == KV_WRITER, "the writer");
        trace_op('B', key_none, 0, 0);
        int64_t sp = -1;
        for (uint32_t i = 0; i < len && op_now < OPS; i++, op_now++, ops_total++) {
            phase = "operation";
            uint32_t r = rnd_below(10);
            if (r < 6) {
                do_put(&live, w);
            } else if (r < 9) {
                do_del(&live, w);
            } else {
                expect_seek(&store, w, &live);
            }
            check(kv_verify(&store) == 0, "the store verifies after an operation");
            if (rnd_below(64) == 0) {
                expect_crash_copy();
            }
            if (sp < 0 && i + 1 == len / 2 && rnd_below(2) == 0) {
                sp = kv_savepoint(&store, w);
                check(sp == 0, "a savepoint");
                saved = live;
            }
        }
        if (sp >= 0 && rnd_below(3) != 0) { /* back to the savepoint, and on from there */
            phase = "rollback";
            check(kv_rollback(&store, w, sp) == 0, "a rollback");
            live = saved;
            expect_some(w, &live);
            expect_seek(&store, w, &live);
            do_put(&live, w);
            check(kv_rollback(&store, w, sp) == 0, "a second rollback to the same savepoint");
            live = saved;
            expect_some(w, &live);
        }
        phase = "end of transaction";
        if (reader >= 0) { /* pinned before the writes: still the committed state */
            expect_some(reader, &committed);
        }
        if (rnd_below(100) < 15) {
            check(kv_abort(&store, w) == 0, "kv_abort");
            live = committed;
        } else {
            check(kv_commit(&store, w) > 0, "kv_commit");
            committed = live;
            commits_total++;
        }
        if (reader >= 0) {
            check(kv_end_read(&store, reader) == 0, "the reader ends");
        }
        check(kv_verify(&store) == 0, "the store verifies after a transaction");
        txns++;
        if (txns % 10 == 0) {
            phase = "scan";
            int64_t rd = kv_begin_read(&store, 0);
            check(rd >= 0, "a reader for the scan");
            expect_scan(&store, rd, &committed);
            check(kv_end_read(&store, rd) == 0, "the scan's reader ends");
        }
        if (txns % 7 == 0) {
            expect_crash_copy();
        }
        if (txns % 60 == 0) {
            seed_compact();
        }
        if (txns % 60 == 30) {
            drain_detour();
        }
    }
    forks();
    root_entries();
    struct kv_stat st;
    kv_stat(&store, &st);
    struct kv_cursor c;
    uint32_t         depth = 0;
    int64_t          rd = kv_begin_read(&store, 0);
    check(
        rd >= 0 && kv_seek(&store, rd, &c, NULL, 0) == (committed.n ? 0 : KV_E_NOTFOUND),
        "a last seek");
    depth = c.depth;
    check(kv_end_read(&store, rd) == 0, "the last reader ends");
    printf(
        "kvtest: seed %" PRIu64 ": %u transactions, %u entries, depth %u, %u blocks, frontier %u\n",
        seed,
        txns,
        committed.n,
        depth,
        st.blocks,
        st.frontier);
}

/* ---- Long runs of deletes from the edge of a deep tree ------------------------- */

/* The bytes of page pg of the writer's tree and its header's fields. */
static const uint8_t* raw_page(uint32_t pg) {
    return store.base + (uint64_t)pg * KV_PAGE_SIZE;
}

/* Root 0's committed page, from the meta page. */
static uint32_t meta_root(void) {
    uint32_t root;
    memcpy(&root, store.base + 64, 4);
    return root;
}

static uint32_t raw_u16(const uint8_t* p, uint32_t at) {
    uint16_t v;
    memcpy(&v, p + at, 2);
    return v;
}

static uint32_t raw_child(const uint8_t* p, uint32_t i) {
    uint32_t child;
    memcpy(&child, p + raw_u16(p, 16 + 2 * i) + 4, 4);
    return child;
}

/* The writer's tree, from its pages: its depth along the first children,
 * the root's children, and whether the root's first (last) child cannot
 * take one more branch node of a key of klen bytes, so that no neighbor
 * merges into it (lib/kv.c, pages_fit_together). */
static uint32_t writer_depth(void) {
    uint32_t pg = store.writer.page;
    uint32_t depth = 0;
    for (; pg != 0 && depth < KV_DEPTH_MAX; depth++) {
        const uint8_t* p = raw_page(pg);
        if (p[0] != 1) {
            return depth + 1;
        }
        pg = raw_child(p, 0);
    }
    return depth;
}

static int writer_edge_full(int last, uint32_t klen) {
    const uint8_t* root = raw_page(store.writer.page);
    if (store.writer.page == 0 || root[0] != 1 || raw_u16(root, 2) != 2) {
        return 0;
    }
    const uint8_t* edge = raw_page(raw_child(root, last ? 1 : 0));
    uint32_t       room = raw_u16(edge, 6) - raw_u16(edge, 4);
    return edge[0] == 1 && room < 2 + ((8 + klen + 7) & ~7u);
}

/* Key i of the deep tree: a byte, i big-endian, then filler to klen. */
static void deep_key(uint8_t* key, uint32_t klen, uint32_t i) {
    memset(key, 0, klen);
    key[0] = 'd';
    key[1] = (uint8_t)(i >> 24);
    key[2] = (uint8_t)(i >> 16);
    key[3] = (uint8_t)(i >> 8);
    key[4] = (uint8_t)i;
    for (uint32_t b = 5; b < klen; b++) {
        key[b] = (uint8_t)(i * 31 + b);
    }
}

static void deep_put(int64_t w, uint32_t klen, uint32_t vlen, uint32_t i) {
    uint8_t key[KV_KEY_MAX];
    deep_key(key, klen, i);
    gen_value(vbuf2, vlen, i);
    check(kv_put(&store, w, key, klen, vbuf2, vlen) == 0, "a put into the deep tree");
    model_put(&live, key, klen, vlen, i);
}

/* The store against the model, verified and scanned: through the writer,
 * or with a reader on root 0 for -1. */
static void deep_expect(int64_t txn, const struct model* m) {
    check(kv_verify(&store) == 0, "the deep tree verifies");
    int64_t t = txn < 0 ? kv_begin_read(&store, 0) : txn;
    check(t >= 0, "a reader on the deep tree");
    expect_scan(&store, t, m);
    if (txn < 0) {
        check(kv_end_read(&store, t) == 0, "the deep tree's reader ends");
    }
}

/* n entries of the model deleted from its first (last) one on, each found
 * by a seek again after the delete before, which reads the writer's tree
 * (kv_verify after each sees the committed roots, untouched; the scan
 * after the run walks the writer's); the model loses them at the end, in
 * one move. */
static void deep_deletes(int64_t w, int last, uint32_t n) {
    struct kv_cursor c;
    check(n <= live.n, "deletes the model has");
    for (uint32_t i = 0; i < n; i++, op_now++) {
        const struct entry* e = &live.e[last ? live.n - 1 - i : i];
        int64_t             r = kv_seek(&store, w, &c, NULL, 0);
        if (last) { /* past every key, then back one */
            r = kv_seek(&store, w, &c, (const uint8_t*)"e", 1);
            check(r == KV_E_NOTFOUND, "a seek past the deep tree's keys");
            r = kv_prev(&store, &c);
        }
        check(r == 0, "a seek finds the edge entry");
        expect_cursor(&c, e);
        trace_op('D', e->key, e->klen, 0);
        check(kv_del(&store, w, e->key, e->klen) == 0, "a delete from the edge");
        check(kv_verify(&store) == 0, "the store verifies after a delete from the edge");
        expect_absent(&store, w, e->key, e->klen);
    }
    if (!last) {
        memmove(&live.e[0], &live.e[n], (live.n - n) * sizeof live.e[0]);
    }
    live.n -= n;
}

/* A tree of depth levels whose root has two children, the one at the far
 * end from the deletes full, so that the near one cannot merge into it:
 * the near one is left with one child, and that child's subtree empties
 * with no neighbor under the same parent (docs/kv.md 2, deletes). Built by
 * puts in order toward the full side; then three quarters deleted from
 * the near edge, a compaction, half of them put back, and everything
 * deleted, the model checked and the store verified throughout. */
static void deep_tree(uint32_t klen, uint32_t vlen, int last, uint32_t depth) {
    seed_now = 100 + depth * 2 + (uint32_t)last;
    op_now = 0;
    phase = "deep tree: puts";
    memset(buf, 0, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    live.n = 0;
    check(kv_open(&store, buf, 1, CAPACITY, 1, 0) == 0, "the deep tree's store opens");
    int64_t  w = kv_begin_write(&store, 0);
    uint32_t n = 0;
    while (!(writer_depth() == depth && writer_edge_full(!last, klen))) {
        check(n < MODEL_MAX / 2 && writer_depth() <= depth, "the deep tree's shape is reached");
        deep_put(w, klen, vlen, last ? MODEL_MAX - n : n);
        n++;
    }
    check(kv_commit(&store, w) > 0, "the deep tree commits");
    committed = live;
    deep_expect(-1, &committed);

    phase = "deep tree: deletes from the edge";
    uint32_t gone = n * 3 / 4;
    w = kv_begin_write(&store, 0);
    deep_deletes(w, last, gone);
    check(writer_depth() < depth, "the tree is shallower after its edge emptied");
    deep_expect(w, &live);
    check(kv_commit(&store, w) > 0, "the deletes commit");
    committed = live;
    check(kv_compact(&store) > 0, "the compaction after the deletes");
    deep_expect(-1, &committed);

    phase = "deep tree: puts back and every delete";
    w = kv_begin_write(&store, 0);
    for (uint32_t i = 0; i < gone / 2; i++) {
        deep_put(w, klen, vlen, last ? MODEL_MAX - i : i);
    }
    deep_expect(w, &live);
    deep_deletes(w, !last, live.n);
    check(store.writer.page == 0, "every delete leaves an empty tree");
    deep_expect(w, &live);
    check(kv_commit(&store, w) > 0, "the empty tree commits");
    committed = live;
    deep_expect(-1, &committed);
    printf(
        "kvtest: deep tree of depth %u, keys of %u bytes, %u entries, deleted from the %s on\n",
        depth,
        klen,
        n,
        last ? "last" : "first");
}

/* ---- Compactions of empty and nearly empty stores ------------------------------ */

/* A fresh store of root 0 alone, its models empty. */
static void small_fresh(const char* what) {
    phase = what;
    seed_now = 0;
    op_now = 0;
    memset(buf, 0, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    live.n = 0;
    committed.n = 0;
    check(kv_open(&store, buf, 1, CAPACITY, 1, 0) == 0, "a fresh store for the compactions");
}

/* The committed store against the model: verified, scanned through a
 * reader, and a copy of its bytes opened, verified and scanned. */
static void expect_committed(void) {
    check(kv_verify(&store) == 0, "the store verifies");
    int64_t rd = kv_begin_read(&store, 0);
    check(rd >= 0, "a reader on the store");
    expect_scan(&store, rd, &committed);
    check(kv_end_read(&store, rd) == 0, "the reader ends");
    expect_crash_copy();
}

static void put_one(int64_t w, const char* key, uint32_t vlen, uint64_t vseed) {
    uint32_t klen = (uint32_t)strlen(key);
    gen_value(vbuf2, vlen, vseed);
    check(kv_put(&store, w, (const uint8_t*)key, klen, vbuf2, vlen) == 0, "a put");
    model_put(&live, (const uint8_t*)key, klen, vlen, vseed);
}

static void compact_and_expect(void) {
    check(kv_compact(&store) > 0, "a compaction");
    expect_committed();
}

/* kv_compact copies what the roots reach and marks every other block free,
 * except the frontier's own, which the next pages go into. One put, its
 * delete, a compaction and a put: the put's pages are in that block. */
static void compact_empty_then_put(void) {
    small_fresh("compactions: one put, its delete, a compaction, a put");
    int64_t w = kv_begin_write(&store, 0);
    put_one(w, "one", 1, 1);
    check(kv_commit(&store, w) > 0, "the put commits");
    w = kv_begin_write(&store, 0);
    check(kv_del(&store, w, (const uint8_t*)"one", 3) == 0, "its delete");
    model_del(&live, (const uint8_t*)"one", 3);
    check(kv_commit(&store, w) > 0, "the delete commits");
    committed = live;
    compact_and_expect();
    w = kv_begin_write(&store, 0);
    put_one(w, "two", 1, 2);
    check(kv_commit(&store, w) > 0, "the put after the compaction commits");
    committed = live;
    expect_committed();
}

/* A fresh store compacted, then puts past block 0's end in one
 * transaction: the frontier then takes the lowest free block, which must
 * not be block 0 again. */
static void compact_fresh_then_puts(void) {
    small_fresh("compactions: a fresh store compacted, then 2,000 puts");
    int64_t w;
    compact_and_expect();
    w = kv_begin_write(&store, 0);
    for (uint32_t i = 0; i < 2000; i++) {
        char key[16];
        snprintf(key, sizeof key, "k%05u", i);
        put_one(w, key, 1000, i);
    }
    expect_scan(&store, w, &live);
    check(kv_commit(&store, w) > 0, "the 2,000 puts commit");
    committed = live;
    expect_committed();
}

/* The neighbours: one entry; two compactions in a row, of one entry and of
 * none; an abort and a rollback after them; a copy that ends at a block's
 * last page. */
static void compact_neighbours(void) {
    small_fresh("compactions: one entry, twice in a row, then a put");
    int64_t w;
    w = kv_begin_write(&store, 0);
    put_one(w, "only", 40, 3);
    check(kv_commit(&store, w) > 0, "the one entry commits");
    committed = live;
    compact_and_expect();
    compact_and_expect();
    w = kv_begin_write(&store, 0);
    put_one(w, "next", 40, 4);
    check(kv_commit(&store, w) > 0, "a put after two compactions");
    committed = live;
    expect_committed();

    small_fresh("compactions: empty twice in a row, an abort, a rollback");
    compact_and_expect();
    compact_and_expect();
    w = kv_begin_write(&store, 0);
    for (uint32_t i = 0; i < 600; i++) { /* past block 0, then thrown away */
        char key[16];
        snprintf(key, sizeof key, "a%05u", i);
        put_one(w, key, 1000, i);
    }
    check(kv_abort(&store, w) == 0, "the abort after the compactions");
    live = committed;
    w = kv_begin_write(&store, 0);
    put_one(w, "kept", 8, 5);
    int64_t sp = kv_savepoint(&store, w);
    check(sp == 0, "a savepoint after the compactions");
    saved = live;
    for (uint32_t i = 0; i < 600; i++) {
        char key[16];
        snprintf(key, sizeof key, "r%05u", i);
        put_one(w, key, 1000, i);
    }
    check(kv_rollback(&store, w, sp) == 0, "the rollback");
    live = saved;
    for (uint32_t i = 0; i < 1200; i++) {
        char key[16];
        snprintf(key, sizeof key, "p%05u", i);
        put_one(w, key, 1000, i);
    }
    check(kv_commit(&store, w) > 0, "the puts after the rollback commit");
    committed = live;
    expect_committed();

    /* One entry with a run of 254 pages after a rewrite of a small one: the
     * frontier is at page 257, and the copy, the leaf and then the run, ends
     * at page 511, block 0's last. */
    small_fresh("compactions: a copy to a block's last page");
    w = kv_begin_write(&store, 0);
    put_one(w, "x", 254 * KV_PAGE_SIZE - 16, 6);
    check(kv_commit(&store, w) > 0, "the run commits");
    w = kv_begin_write(&store, 0);
    put_one(w, "a", 8, 7);
    check(kv_commit(&store, w) > 0, "the small put commits");
    committed = live;
    compact_and_expect();
    struct kv_stat st;
    kv_stat(&store, &st);
    check(st.frontier == KV_PAGES_PER_BLOCK, "the copy ended at block 0's last page");
    w = kv_begin_write(&store, 0);
    put_one(w, "b", 8, 8);
    check(kv_commit(&store, w) > 0, "a put after it");
    committed = live;
    expect_committed();
    printf("kvtest: the compactions of empty and nearly empty stores pass\n");
}

/* ---- A first child dropped from a branch that stays ----------------------------- */

/* The keys of the leaf at raw page pg, deleted through the writer: each
 * entry of 1,208 bytes keeps its leaf above the underfull mark, so the leaf
 * goes only when it empties, and branch_drop takes it out of its parent. */
static void delete_leaf(int64_t w, uint32_t pg) {
    const uint8_t* p = raw_page(pg);
    uint32_t       count = raw_u16(p, 2);
    uint8_t        keys[8][KV_KEY_MAX];
    uint32_t       lens[8];
    check(p[0] == 2 && count >= 1 && count <= 8, "a leaf of a few entries");
    for (uint32_t i = 0; i < count; i++) {
        uint32_t at = raw_u16(p, 16 + 2 * i);
        lens[i] = raw_u16(p, at);
        memcpy(keys[i], p + at + 8, lens[i]);
    }
    for (uint32_t i = 0; i < count; i++) {
        trace_op('D', keys[i], lens[i], 0);
        check(kv_del(&store, w, keys[i], lens[i]) == 0, "a delete of the leaf's entry");
        model_del(&live, keys[i], lens[i]);
    }
}

/* A tree of three levels of entries that never leave a leaf underfull; the
 * first leaf of the root's second child and then of its first emptied,
 * each in a transaction that commits. Both branches keep their other
 * children, and their first node keeps the empty key (docs/kv.md 2). */
static void first_child_drops(void) {
    small_fresh("first child drops: puts");
    int64_t w = kv_begin_write(&store, 0);
    for (uint32_t i = 0; i < 400 && writer_depth() < 3; i++) {
        deep_put(w, 200, 1000, i);
    }
    for (uint32_t i = 400; i < 440; i++) {
        deep_put(w, 200, 1000, i);
    }
    check(writer_depth() == 3, "a tree of three levels");
    check(kv_commit(&store, w) > 0, "the tree commits");
    committed = live;
    expect_committed();
    for (uint32_t side = 2; side > 0; side--) {
        phase = side == 2 ? "first child drops: the second branch" : "first child drops: the first";
        w = kv_begin_write(&store, 0);
        const uint8_t* root = raw_page(store.writer.page);
        check(root[0] == 1 && raw_u16(root, 2) >= 2, "a root of branches");
        uint32_t       bpg = raw_child(root, side - 1);
        const uint8_t* branch = raw_page(bpg);
        uint32_t       children = raw_u16(branch, 2);
        check(branch[0] == 1 && children >= 3, "a branch of several children");
        delete_leaf(w, raw_child(branch, 0));
        check(kv_commit(&store, w) > 0, "the drop commits");
        committed = live;
        root = raw_page(meta_root());
        branch = raw_page(raw_child(root, side - 1));
        check(raw_u16(branch, 2) == children - 1, "the branch stays, one child fewer");
        check(raw_u16(branch, raw_u16(branch, 16)) == 0, "its first node has the empty key");
        expect_committed();
    }
    printf("kvtest: first children dropped from branches that stay\n");
}

/* ---- The refusals and the corruption checks, on a small store ----------------- */

/* The leftmost leaf of root 0, read from the pages themselves: the root's
 * page from the meta page, then the first child of every branch. 0 when the
 * leaf has fewer than two entries. */
static uint32_t find_leaf(const struct kv* s) {
    uint32_t page;
    memcpy(&page, s->base + 64, 4);
    for (uint32_t level = 0; page != 0 && level < KV_DEPTH_MAX; level++) {
        const uint8_t* p = s->base + (uint64_t)page * KV_PAGE_SIZE;
        uint16_t       count;
        uint16_t       slot0;
        memcpy(&count, p + 2, 2);
        memcpy(&slot0, p + 16, 2);
        if (p[0] == 2) {
            return count >= 2 ? page : 0;
        }
        memcpy(&page, p + slot0 + 4, 4); /* the first node's child */
    }
    return 0;
}

/* A delete of a key that is not there asks the allocator for nothing
 * (docs/kv.md 3): with the frontier within a delete's need of its block's
 * end and no block free, the walk finds the key absent before any room is
 * made, so the store does not grow. Puts of varied sizes move the frontier
 * until it is there; the count of keys is varied until a run gets there
 * with one block. */
static int absent_delete_at(uint32_t variant) {
    static uint8_t value[400];
    uint8_t        key[8] = { 'k', 0, 0, 0, 0, 0, 0, 0 };
    memset(buf, 0, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    check(kv_open(&store, buf, 1, CAPACITY, 1, 0) == 0, "a fresh store for the absent delete");
    for (uint32_t t = 0; t < 100000 && store.blocks == 1; t++) { /* Bound: the turns */
        struct kv_stat st;
        kv_stat(&store, &st);
        uint32_t in = st.frontier % KV_PAGES_PER_BLOCK;
        uint32_t left = in == 0 ? 0 : KV_PAGES_PER_BLOCK - in;
        int64_t  w = kv_begin_write(&store, 0);
        check(w > 0, "the absent delete's writer");
        if (left < 2 * KV_DEPTH_MAX && st.free_blocks == 0) {
            check(
                kv_del(&store, w, (const uint8_t*)"zzzz-absent", 11) == KV_E_NOTFOUND,
                "a delete of an absent key");
            check(store.blocks == 1, "a delete of an absent key grew the store");
            check(kv_abort(&store, w) == 0, "the absent delete's writer aborts");
            return 1;
        }
        uint32_t k = t % (50 + variant * 37);
        memcpy(key + 1, &k, sizeof k);
        check(kv_put(&store, w, key, sizeof key, value, 100 + t % 300) == 0, "a put on the way");
        check(kv_commit(&store, w) > 0, "its commit");
    }
    return 0;
}

static void absent_delete(void) {
    phase = "an absent delete";
    seed_now = 0;
    op_now = 0;
    int found = 0;
    for (uint32_t v = 0; v < 200 && !found; v++) { /* Bound: the variants */
        found = absent_delete_at(v);
    }
    check(found, "a frontier within a delete's need of its block's end, no block free");
    printf("kvtest: a delete of an absent key grows nothing\n");
}

static int64_t refuse_meta(const void* block) {
    check(block == buf, "the metadata block is prepared first");
    return -5; /* an embedder's capacity refusal */
}

static void refusals(void) {
    phase = "refusals";
    seed_now = 0;
    op_now = 0;
    rng = 12345;
    uint8_t key[KV_KEY_MAX + 1];
    memset(key, 'k', sizeof key);
    memset(buf, 0, (uint64_t)SMALL * KV_BLOCK_SIZE);

    check(kv_open(&store, buf, 1, SMALL, 0, 0) == KV_E_READONLY, "a new store without WRITE");
    check(kv_open(&store, buf, 1, SMALL, 1, 0) == 0, "the small store opens");
    memcpy(vbuf, buf, KV_PAGE_SIZE);
    store.prepare = refuse_meta;
    check(kv_begin_write(&store, 0) == -5 && !store.writer.open, "refused writer");
    check(kv_compact(&store) == -5 && !memcmp(vbuf, buf, KV_PAGE_SIZE), "refused empty compaction");
    check(kv_fork(&store, 0) == -5 && !memcmp(vbuf, buf, KV_PAGE_SIZE), "refused fork");
    store.prepare = NULL;
    int64_t w = kv_begin_write(&store, 0);
    check(w == KV_WRITER, "the small store's writer");
    check(kv_begin_write(&store, 0) == KV_E_BUSY, "a second writer");
    check(kv_put(&store, w, key, 0, key, 1) == KV_E_INVALID, "a key of 0 bytes");
    check(kv_put(&store, w, key, KV_KEY_MAX + 1, key, 1) == KV_E_INVALID, "a key of 512 bytes");
    check(
        kv_put(&store, w, key, 1, vbuf, KV_VALUE_MAX + 1) == KV_E_INVALID,
        "a value one byte too long");
    check(
        kv_put2(&store, w, key, 1, vbuf, 41, vbuf, KV_VALUE_MAX - 40) == KV_E_INVALID,
        "two parts one byte too long together");
    check(kv_put(&store, w, key, KV_KEY_MAX, vbuf, KV_VALUE_MAX) == 0, "the largest key and value");
    check(kv_del(&store, w, key, 0) == KV_E_INVALID, "a del of a key of 0 bytes");
    check(kv_begin_read(&store, 1) == KV_E_INVALID, "a reader on a root not in use");
    check(kv_begin_read(&store, KV_ROOTS_MAX) == KV_E_INVALID, "a reader on a root out of range");
    int64_t readers[KV_READERS_MAX];
    for (uint32_t i = 0; i < KV_READERS_MAX; i++) {
        readers[i] = kv_begin_read(&store, 0);
        check(readers[i] == (int64_t)i, "readers up to the limit");
    }
    check(kv_begin_read(&store, 0) == KV_E_FULL, "the 65th reader");
    for (uint32_t i = 0; i < KV_READERS_MAX; i++) {
        check(kv_end_read(&store, readers[i]) == 0, "readers end");
    }
    check(kv_end_read(&store, 0) == KV_E_INVALID, "ending a reader twice");
    struct kv_cursor c;
    check(kv_seek(&store, w, &c, NULL, 0) == 0, "a seek on the writer");
    check(kv_put(&store, w, key, 2, key, 2) == 0, "a put after the seek");
    check(kv_next(&store, &c) == KV_E_INVALID, "a stale cursor");
    check(kv_commit(&store, w) == 2, "the small store's first commit");
    check(kv_commit(&store, w) == KV_E_INVALID, "a commit without a writer");
    check(kv_abort(&store, w) == KV_E_INVALID, "an abort without a writer");

    /* Full: values of a megabyte until the 8 blocks are gone; the failed put
     * changed nothing and everything before it reads. */
    w = kv_begin_write(&store, 0);
    uint32_t n = 0;
    for (; n < 64; n++) {
        key[0] = (uint8_t)n;
        int64_t r = kv_put(&store, w, key, 4, vbuf, KV_VALUE_MAX);
        if (r == KV_E_FULL) {
            break;
        }
        check(r == 0, "a put before the store is full");
    }
    check(n > 0 && n < 64, "the store fills");
    check(kv_commit(&store, w) == 3, "the commit after the store filled");
    check(kv_verify(&store) == 0, "the full store verifies");
    struct kv_stat st;
    kv_stat(&store, &st);
    check(st.blocks == SMALL && st.free_blocks == 0, "a full store has every block and none free");
    check(kv_compact(&store) == KV_E_FULL, "a compaction with no room");
    check(kv_verify(&store) == 0, "the store is as it was after the refused compaction");
    for (uint32_t i = 0; i < n; i++) {
        const uint8_t* v;
        key[0] = (uint8_t)i;
        check(
            kv_get(&store, kv_begin_read(&store, 0), key, 4, &v) == KV_VALUE_MAX
                && memcmp(v, vbuf, KV_VALUE_MAX) == 0,
            "every value survives the refused compaction");
        check(kv_end_read(&store, 0) == 0, "its reader ends");
    }

    /* Savepoints: their limit, a rollback past the stack, the stack after a
     * rollback; the roots' refusals; a compaction refused while a
     * transaction is open. */
    w = kv_begin_write(&store, 0);
    for (uint32_t i = 0; i < KV_SAVEPOINTS_MAX; i++) {
        check(kv_savepoint(&store, w) == (int64_t)i, "savepoints up to the limit");
    }
    check(kv_savepoint(&store, w) == KV_E_FULL, "the ninth savepoint");
    check(kv_rollback(&store, w, 3) == 0, "a rollback to the fourth");
    check(kv_rollback(&store, w, 5) == KV_E_INVALID, "a rollback to one that is gone");
    check(kv_rollback(&store, w, 3) == 0, "a rollback to the fourth again");
    check(kv_savepoint(&store, w) == 4, "the stack continues after the fourth");
    check(kv_compact(&store) == KV_E_BUSY, "a compaction with the writer open");
    check(kv_root_set(&store, 1, 0) == KV_E_INVALID, "a root set on a root not in use");
    int64_t f = kv_fork(&store, 0);
    check(f == 1, "a fork of root 0");
    memcpy(vbuf, buf, KV_PAGE_SIZE);
    store.prepare = refuse_meta;
    check(kv_root_set(&store, 1, 0) == -5 && !memcmp(vbuf, buf, KV_PAGE_SIZE), "refused set");
    check(kv_root_drop(&store, 1) == -5 && !memcmp(vbuf, buf, KV_PAGE_SIZE), "refused drop");
    store.prepare = NULL;
    check(kv_root_set(&store, 0, (uint32_t)f) == KV_E_BUSY, "a root set onto the writer's root");
    check(kv_root_set(&store, (uint32_t)f, (uint32_t)f) == KV_E_INVALID, "a root set onto itself");
    check(kv_root_drop(&store, 0) == KV_E_INVALID, "dropping root 0");
    check(kv_abort(&store, w) == 0, "the savepoints' writer aborts");
    w = kv_begin_write(&store, (uint32_t)f);
    check(kv_root_drop(&store, (uint32_t)f) == KV_E_BUSY, "dropping the writer's root");
    check(kv_abort(&store, w) == 0, "the fork's writer aborts");
    for (uint32_t i = 2; i < KV_ROOTS_MAX; i++) {
        check(kv_fork(&store, 0) == (int64_t)i, "forks up to the limit");
    }
    check(kv_fork(&store, 0) == KV_E_FULL, "the 17th root");
    for (uint32_t i = 1; i < KV_ROOTS_MAX; i++) {
        check(kv_root_drop(&store, i) == 0, "the forks go");
    }
    check(kv_fork(&store, KV_ROOTS_MAX) == KV_E_INVALID, "a fork of a root out of range");
    int64_t rd = kv_begin_read(&store, 0);
    check(kv_compact(&store) == KV_E_BUSY, "a compaction with a reader open");
    check(kv_end_read(&store, rd) == 0, "the reader ends");

    /* A fresh small store with room: five values of a megabyte, three
     * deleted, a compaction that frees their blocks, then five more. */
    memset(buf, 0, (uint64_t)SMALL * KV_BLOCK_SIZE);
    check(kv_open(&store, buf, 1, SMALL, 1, 0) == 0, "the second small store opens");
    w = kv_begin_write(&store, 0);
    for (uint32_t i = 0; i < 5; i++) {
        key[0] = (uint8_t)i;
        check(kv_put(&store, w, key, 4, vbuf, KV_VALUE_MAX) == 0, "five values of a megabyte");
    }
    check(kv_commit(&store, w) == 2, "the five values commit");
    w = kv_begin_write(&store, 0);
    for (uint32_t i = 0; i < 3; i++) {
        key[0] = (uint8_t)i;
        check(kv_del(&store, w, key, 4) == 0, "three values deleted");
    }
    check(kv_commit(&store, w) == 3, "the deletions commit");
    kv_stat(&store, &st);
    check(st.blocks == 5 && st.free_blocks == 0, "five blocks, none free, before the compaction");
    check(kv_compact(&store) == 4, "a compaction with room to grow");
    kv_stat(&store, &st);
    /* The leaf's copy lands in the frontier's block, the two runs in two grown
     * blocks; the four blocks before the frontier's are free. */
    check(st.blocks == 7 && st.free_blocks == 4, "two blocks grown into, four freed");
    check(kv_verify(&store) == 0, "the compacted store verifies");
    memset(copy, 0, 4 * KV_BLOCK_SIZE);
    check(
        memcmp(buf + KV_PAGE_SIZE, copy, 4 * KV_BLOCK_SIZE - KV_PAGE_SIZE) == 0,
        "every freed page is zero, including the data pages of block zero");
    /* An older compactor left nonzero bytes even in blocks already free.
     * The second copy needs at most the first two of those four blocks. */
    buf[4 * KV_BLOCK_SIZE - 1] = 0xab;
    check(kv_open(&store, buf, st.blocks, SMALL, 1, 0) == 0, "reopen with stale free data");
    check(
        kv_compact(&store) == 5 && buf[4 * KV_BLOCK_SIZE - 1] == 0,
        "a block that stays free is cleared too");
    w = kv_begin_write(&store, 0);
    for (uint32_t i = 5; i < 10; i++) {
        key[0] = (uint8_t)i;
        check(
            kv_put(&store, w, key, 4, vbuf, KV_VALUE_MAX) == 0,
            "five more values into the freed blocks");
    }
    check(kv_commit(&store, w) == 6, "the five more commit");
    check(kv_verify(&store) == 0, "the refilled store verifies");
    for (uint32_t i = 3; i < 10; i++) {
        const uint8_t* v;
        key[0] = (uint8_t)i;
        rd = kv_begin_read(&store, 0);
        check(
            kv_get(&store, rd, key, 4, &v) == KV_VALUE_MAX && memcmp(v, vbuf, KV_VALUE_MAX) == 0,
            "every value after the refill");
        check(kv_end_read(&store, rd) == 0, "the refill's reader ends");
    }

    /* A small store with a few entries for the format and corruption checks. */
    memset(buf, 0, (uint64_t)SMALL * KV_BLOCK_SIZE);
    check(kv_open(&store, buf, 1, SMALL, 1, 0) == 0, "the small store opens for the format checks");
    w = kv_begin_write(&store, 0);
    for (uint32_t i = 0; i < 3; i++) {
        key[0] = (uint8_t)i;
        check(kv_put(&store, w, key, 4, vbuf, 16) == 0, "three small values");
    }
    check(kv_commit(&store, w) == 2, "the three commit");

    /* A mapping without WRITE of the same bytes. */
    check(kv_open(&copy_store, buf, SMALL, SMALL, 0, 0) == 0, "a read-only open");
    check(kv_begin_write(&copy_store, 0) == KV_E_READONLY, "a writer on a read-only mapping");
    check(kv_compact(&copy_store) == KV_E_READONLY, "a read-only compaction");
    check(kv_verify(&copy_store) == 0, "a read-only mapping verifies");

    /* Growth can be durable while block zero still describes one block. */
    memcpy(copy, buf, KV_PAGE_SIZE);
    check(kv_open(&copy_store, buf, SMALL, SMALL, 1, 0) == 0, "reopen after abandoned growth");
    kv_stat(&copy_store, &st);
    check(st.free_blocks == SMALL - 1 && !memcmp(copy, buf, KV_PAGE_SIZE), "read without adoption");
    copy_store.prepare = refuse_meta;
    check(
        kv_begin_write(&copy_store, 0) == -5 && !memcmp(copy, buf, KV_PAGE_SIZE),
        "refused adoption");
    copy_store.prepare = NULL;
    w = kv_begin_write(&copy_store, 0);
    check(w >= 0 && kv_abort(&copy_store, w) == 0, "retry after abandoned growth");
    check(memcmp(copy, buf, KV_PAGE_SIZE) && kv_verify(&copy_store) == 0, "adopt extra blocks");

    /* The meta page: a wrong magic, a wrong version, a frontier out of range. */
    memcpy(copy, buf, (uint64_t)SMALL * KV_BLOCK_SIZE);
    copy[0] ^= 1;
    check(kv_open(&copy_store, copy, SMALL, SMALL, 1, 0) == KV_E_FORMAT, "a wrong magic");
    copy[0] ^= 1;
    copy[8] = 1;
    check(kv_open(&copy_store, copy, SMALL, SMALL, 1, 0) == KV_E_FORMAT, "a version 1 page");
    copy[8] = 2;
    check(kv_open(&copy_store, copy, SMALL, SMALL, 1, 0) == 0, "the copy restored");
    uint32_t bad = SMALL * KV_PAGES_PER_BLOCK + 1;
    memcpy(copy + 24, &bad, 4);
    check(kv_verify(&copy_store) == KV_E_CORRUPT, "a frontier past the store");
    memcpy(copy + 24, buf + 24, 4);
    check(kv_verify(&copy_store) == 0, "the frontier restored");

    /* A leaf's kind, and two of its slots swapped. */
    uint32_t leaf = find_leaf(&copy_store);
    check(leaf != 0, "a leaf with two entries to corrupt");
    uint8_t* page = copy + (uint64_t)leaf * KV_PAGE_SIZE;
    page[0] = 7;
    check(kv_verify(&copy_store) == KV_E_CORRUPT, "a page of an unknown kind");
    page[0] = 2;
    check(kv_verify(&copy_store) == 0, "the kind restored");
    uint16_t s0, s1;
    memcpy(&s0, page + 16, 2);
    memcpy(&s1, page + 18, 2);
    memcpy(page + 16, &s1, 2);
    memcpy(page + 18, &s0, 2);
    check(kv_verify(&copy_store) == KV_E_CORRUPT, "slots out of key order");
    memcpy(page + 16, &s0, 2);
    memcpy(page + 18, &s1, 2);
    check(kv_verify(&copy_store) == 0, "the slots restored");
    /* A malicious inline size must not wrap the layout walk's addition. */
    memset(page + s0 + 2, 0, 2);
    memset(page + s0 + 4, 0xff, 4);
    check(kv_verify(&copy_store) == KV_E_CORRUPT, "an overflowing inline size");
    printf("kvtest: the refusals and the corruption checks pass\n");
}

int main(void) {
    buf = aligned_alloc(KV_PAGE_SIZE, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    copy = aligned_alloc(KV_PAGE_SIZE, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    aside = aligned_alloc(KV_PAGE_SIZE, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    check(aside != NULL, "the buffer set aside");
    check(buf != NULL && copy != NULL, "the buffers");
    for (uint64_t seed = 1; seed <= SEEDS; seed++) {
        run_seed(seed);
    }
    deep_tree(33, 400, 0, 3);
    deep_tree(33, 400, 1, 3);
    deep_tree(KV_KEY_MAX, 16, 0, 4);
    deep_tree(KV_KEY_MAX, 16, 1, 4);
    compact_empty_then_put();
    compact_fresh_then_puts();
    compact_neighbours();
    first_child_drops();
    absent_delete();
    refusals();
    printf(
        "kvtest: %d seeds, %" PRIu64 " operations, %" PRIu64
        " commits, %u drains before a compaction, %u of them to empty: ok\n",
        SEEDS,
        ops_total,
        commits_total,
        drains,
        drains_empty);
    free(buf);
    free(copy);
    free(aside);
    return 0;
}
