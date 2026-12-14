/* lib/test/kvts_test.c: the sync's model test (docs/kvts.md 6), built with
 * the host clang under ASan and UBSan and run by the Makefile on every build.
 * Two stores with a tree of the same key are edited apart with the tree
 * test's model; a pull one way and then the other, through a pipe that
 * delivers bytes in random fragments, must leave them with one root hash
 * and the entries last writer wins predicts; an empty puller gets the
 * snapshot and a bare root adopts the key; another key is refused; a
 * pull abandoned half way leaves the tree as it was; hostile bytes end a
 * session with an error and never a fault. */
#include "lib/kvts.h"

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CAPACITY  32 /* blocks: 64 MiB a store */
#define MODEL_MAX 4096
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
    uint64_t     clock;
    struct entry e[MODEL_MAX];
};

struct side {
    struct kv    kv;
    struct kvt   t;
    uint8_t*     buf;
    struct model m;
    const char*  name;
};

struct pipe {
    uint8_t  buf[KVTS_FRAME_MAX + 64];
    uint32_t len;
};

static struct side       A;
static struct side       B;
static struct side       C;
static struct kvts_pull  pull;
static struct kvts_serve serve;
static struct pipe       to_server;
static struct pipe       to_puller;
static struct model      merged;
static uint8_t           vbuf[65536];
static uint8_t           vbuf2[65536];
static uint64_t          rng;
static uint64_t          seed_now;
static const char*       phase = "start";
static uint64_t          now_ms = 1000;
static uint32_t          corrupt_ppm; /* a byte flipped per million, on the pipe to the puller */
static uint64_t          sessions;

static void check(int ok, const char* what) {
    if (!ok) {
        fprintf(stderr, "kvtstest: FAILED: %s (seed %" PRIu64 ", %s)\n", what, seed_now, phase);
        if (A.t.reason != NULL) {
            fprintf(stderr, "kvtstest: A: %s\n", A.t.reason);
        }
        if (B.t.reason != NULL) {
            fprintf(stderr, "kvtstest: B: %s\n", B.t.reason);
        }
        fprintf(
            stderr,
            "kvtstest: pull %" PRId64 ", serve %" PRId64 "\n",
            kvts_pull_status(&pull),
            kvts_serve_status(&serve));
        exit(1);
    }
}

int64_t kv_host_grow(struct kv* s) {
    (void)s;
    return 0;
}

_Noreturn void kv_host_fail(const char* what) {
    fprintf(stderr, "kvtstest: kv_host_fail: %s (seed %" PRIu64 ", %s)\n", what, seed_now, phase);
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

/* ---- The model ----------------------------------------------------------------- */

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

static void model_advance(struct model* m, uint64_t ms) {
    uint64_t l = m->clock >> 16;
    if (ms > l) {
        m->clock = ms << 16;
    } else {
        check((m->clock & 0xFFFF) != 0xFFFF, "the model's clock has room");
        m->clock++;
    }
}

/* For each key the entry with the higher clock; the sides' clocks never tie. */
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
                "no clock tie");
            out->e[out->n++] = a->e[i].clock >= b->e[j].clock ? a->e[i] : b->e[j];
            i++;
            j++;
        }
    }
}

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
    return r < 70 ? rnd_below(64) : r < 95 ? 64 + rnd_below(3000) : 3000 + rnd_below(60000);
}

/* ---- Sides -------------------------------------------------------------------- */

static void side_open(struct side* s, const char* name) {
    memset(s->buf, 0, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    check(kv_open(&s->kv, s->buf, 1, CAPACITY, 1, 0) == 0, "a side's store opens");
    kvt_attach(&s->t, &s->kv);
    s->m.n = 0;
    s->m.clock = 0;
    s->name = name;
}

/* A transaction of random edits on a side, at an odd or even millisecond. */
static void side_edit(struct side* s, uint32_t count, int odd, const struct model* shared) {
    now_ms += 2 + rnd_below(40);
    uint64_t at = odd ? now_ms | 1ull : now_ms & ~1ull;
    model_advance(&s->m, at);
    int64_t w = kvt_begin_write(&s->t, 0, at);
    check(w == KV_WRITER, "a side's writer");
    for (uint32_t i = 0; i < count; i++) {
        uint8_t  key[KVT_KEY_MAX];
        uint32_t klen;
        if (shared != NULL && shared->n > 0 && rnd_below(2) == 0) {
            const struct entry* e = &shared->e[rnd_below(shared->n)];
            klen = e->klen;
            memcpy(key, e->key, klen);
        } else {
            klen = rnd_key(key);
        }
        if (rnd_below(4) == 0) {
            check(kvt_del(&s->t, w, key, klen) == 0, "a side's del");
            model_put(&s->m, key, klen, 0, 0, 1);
        } else {
            uint32_t vlen = rnd_vlen();
            uint64_t vseed = rnd();
            gen_value(vbuf2, vlen, vseed);
            check(kvt_put(&s->t, w, key, klen, vbuf2, vlen) == 0, "a side's put");
            model_put(&s->m, key, klen, vlen, vseed, 0);
        }
    }
    check(kvt_commit(&s->t, w) > 0, "a side commits");
    check(kvt_verify(&s->t, 0) == 0, "a side verifies");
}

static void expect_entry(struct side* s, int64_t txn, const struct entry* e) {
    struct kvt_entry got;
    int64_t          r = kvt_get(&s->t, txn, e->key, e->klen, &got);
    if (e->tombstone) {
        check(
            r == KV_E_NOTFOUND && got.tombstone && got.clock == e->clock,
            "a tombstone as the model has it");
        return;
    }
    check(r == (int64_t)e->vlen && got.clock == e->clock, "an entry's length and clock");
    gen_value(vbuf, e->vlen, e->vseed);
    check(e->vlen == 0 || memcmp(got.value, vbuf, e->vlen) == 0, "an entry's bytes");
}

static void expect_all(struct side* s, const struct model* m) {
    int64_t r = kv_begin_read(&s->kv, 0);
    check(r >= 0, "a reader");
    for (uint32_t i = 0; i < m->n; i++) {
        expect_entry(s, r, &m->e[i]);
    }
    struct kvt_cursor c;
    uint32_t          live = 0;
    for (int64_t ok = kvt_seek(&s->t, r, &c, NULL, 0); ok == 0; ok = kvt_next(&s->t, &c)) {
        live++;
    }
    uint32_t expect = 0;
    for (uint32_t i = 0; i < m->n; i++) {
        expect += !m->e[i].tombstone;
    }
    check(live == expect, "as many live entries as the model");
    check(kv_end_read(&s->kv, r) == 0, "the reader ends");
}

static void root_hash(struct side* s, uint8_t out[32]) {
    int64_t r = kv_begin_read(&s->kv, 0);
    check(r >= 0 && kvt_root_hash(&s->t, r, out) == 0, "a root hash");
    check(kv_end_read(&s->kv, r) == 0, "the hash's reader ends");
}

/* ---- The pipe and a session -------------------------------------------------- */

/* Up to cap bytes of p delivered through f in random fragments, flipping a
 * byte now and then when corrupt_ppm is set. 0 when nothing moved. */
static uint32_t pipe_deliver(struct pipe* p, int to_server_side, uint32_t frag_max) {
    uint32_t moved = 0;
    while (p->len > 0) {
        uint32_t k = 1 + rnd_below(frag_max < p->len ? frag_max : p->len);
        if (corrupt_ppm != 0 && !to_server_side) {
            for (uint32_t i = 0; i < k; i++) {
                if (rnd() % 1000000 < corrupt_ppm) {
                    p->buf[i] ^= (uint8_t)(1 << rnd_below(8));
                }
            }
        }
        if (to_server_side) {
            kvts_serve_in(&serve, p->buf, k);
        } else {
            kvts_pull_in(&pull, p->buf, k);
        }
        memmove(p->buf, p->buf + k, p->len - k);
        p->len -= k;
        moved += k;
    }
    return moved;
}

struct session_result {
    int64_t  pulled; /* kvts_pull_finish's */
    int64_t  served; /* kvts_serve_end's */
    uint64_t frames_to_server;
    uint64_t frames_to_puller;
    uint64_t bytes_to_server;
    uint64_t bytes_to_puller;
};

/* puller pulls root 0 from server: the whole session, or its first steps
 * when steps is not 0. */
static struct session_result session(
    struct side* puller, struct side* server, uint32_t frag_max, uint32_t steps) {
    struct session_result res;
    memset(&res, 0, sizeof res);
    now_ms += 3;
    uint64_t at = puller == &A ? now_ms & ~1ull : now_ms | 1ull;
    check(kvts_pull_begin(&pull, &puller->t, 0, at, 0x5eed0000 + sessions) == 0, "a pull begins");
    check(kvts_serve_begin(&serve, &server->t, 0) == 0, "a server begins");
    to_server.len = 0;
    to_puller.len = 0;
    uint32_t idle = 0;
    for (uint32_t i = 0; i < 1000000 && (steps == 0 || i < steps); i++) {
        uint32_t moved = 0;
        to_server.len += kvts_pull_out(
            &pull, to_server.buf + to_server.len, (uint32_t)sizeof to_server.buf - to_server.len);
        moved += pipe_deliver(&to_server, 1, frag_max);
        to_puller.len += kvts_serve_out(
            &serve, to_puller.buf + to_puller.len, (uint32_t)sizeof to_puller.buf - to_puller.len);
        moved += pipe_deliver(&to_puller, 0, frag_max);
        int pulling = kvts_pull_status(&pull) == KVTS_WORKING;
        int serving = kvts_serve_status(&serve) == KVTS_WORKING;
        if (!pulling && !serving) {
            break;
        }
        if (moved == 0) {
            if (++idle > 4) {
                break; /* nothing moves: a side ended and the other waits */
            }
        } else {
            idle = 0;
        }
    }
    res.frames_to_server = pull.io.frames_out;
    res.frames_to_puller = serve.io.frames_out;
    res.bytes_to_server = pull.io.bytes_out;
    res.bytes_to_puller = serve.io.bytes_out;
    res.pulled = kvts_pull_finish(&pull);
    res.served = kvts_serve_end(&serve);
    sessions++;
    return res;
}

/* ---- Collect mode (docs/kvr.md 4), applied by the owner's rule (docs/kvr.md 5) --- */

#define BATCH 8
/* A frame's size, its first four bytes little-endian (docs/kvts.md 2). */
static uint32_t frame_size(const uint8_t* p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

struct batch_leaf {
    uint32_t klen;
    uint32_t vlen;
    uint32_t tombstone;
    uint64_t clock;
    uint8_t  hash[32];
    uint8_t  key[KVT_KEY_MAX];
    uint8_t  value[65536];
};
static struct batch_leaf batch[BATCH];
static uint32_t          batch_n;
static uint64_t          batch_clock;

/* The batch into owner's tree in one merge transaction: a leaf written when
 * it wins by clock, then by hash, against what the owner has now. */
static void batch_apply(struct side* owner) {
    if (batch_n == 0) {
        return;
    }
    int64_t w = kvt_begin_merge(&owner->t, 0, now_ms, batch_clock);
    check(w == KV_WRITER, "the owner's merge begins");
    for (uint32_t i = 0; i < batch_n; i++) {
        struct batch_leaf* l = &batch[i];
        struct kvt_entry   local;
        int64_t            r = kvt_get(&owner->t, w, l->key, l->klen, &local);
        check(r >= 0 || r == KV_E_NOTFOUND, "the owner reads its own leaf");
        if (r >= 0 || local.hash != NULL) {
            int wins = l->clock != local.clock
                         ? l->clock > local.clock
                         : memcmp(l->hash, local.hash, 32) > 0;
            if (!wins) {
                continue;
            }
        }
        check(
            kvt_put_clocked(
                &owner->t, w, l->key, l->klen, l->value, l->vlen, l->clock, l->tombstone)
                == 0,
            "the owner applies a leaf");
    }
    check(kvt_commit(&owner->t, w) > 0, "the owner's batch commits");
    batch_n = 0;
    batch_clock = 0;
}

/* owner pulls root 0 from server in collect mode: whole frames in, every
 * leaf handed over copied into a batch and applied by the owner's rule;
 * with bare, owner starts as a bare root and adopts the key at the first
 * leaf. The count handed over. */
static int64_t session_collect(struct side* owner, struct side* server, int bare) {
    now_ms += 3;
    check(
        kvts_pull_begin_collect(&pull, &owner->t, 0, now_ms, 0x5eed0000 + sessions) == 0,
        "a collect pull begins");
    check(kvts_serve_begin(&serve, &server->t, 0) == 0, "a server begins");
    to_server.len = 0;
    to_puller.len = 0;
    batch_n = 0;
    batch_clock = 0;
    int      adopted = !bare;
    uint32_t handed = 0;
    uint32_t idle = 0;
    for (uint32_t i = 0; i < 1000000; i++) {
        uint32_t moved = 0;
        uint32_t n = kvts_pull_out(&pull, to_server.buf, (uint32_t)sizeof to_server.buf);
        if (n != 0) {
            kvts_serve_in(&serve, to_server.buf, n);
            moved++;
        }
        to_puller.len += kvts_serve_out(
            &serve, to_puller.buf + to_puller.len, (uint32_t)sizeof to_puller.buf - to_puller.len);
        if (kvts_pull_status(&pull) == KVTS_LEAF) {
            if (!adopted) {
                check(
                    kvt_init(&owner->t, 0, pull.sender_key, 77, pull.sender_bf) == 0,
                    "the owner adopts the sender's key");
                adopted = 1;
            }
            struct batch_leaf* l = &batch[batch_n++];
            check(
                pull.leaf.key_len <= KVT_KEY_MAX && pull.leaf.value_len <= sizeof l->value,
                "a leaf fits the batch");
            l->klen = pull.leaf.key_len;
            l->vlen = pull.leaf.value_len;
            l->tombstone = pull.leaf.tombstone;
            l->clock = pull.leaf.clock;
            memcpy(l->hash, pull.leaf.hash, 32);
            memcpy(l->key, pull.leaf.key, l->klen);
            memcpy(l->value, pull.leaf.value, l->vlen);
            if (l->clock > batch_clock) {
                batch_clock = l->clock;
            }
            handed++;
            if (batch_n == BATCH) {
                batch_apply(owner);
            }
            check(kvts_pull_resume(&pull) == 0, "the pull resumes");
            moved++;
        } else if (kvts_pull_status(&pull) == KVTS_WORKING && to_puller.len >= 4) {
            uint32_t size = frame_size(to_puller.buf);
            if (to_puller.len >= size) { /* a whole frame, alone */
                kvts_pull_in(&pull, to_puller.buf, size);
                memmove(to_puller.buf, to_puller.buf + size, to_puller.len - size);
                to_puller.len -= size;
                moved++;
            }
        }
        int pulling = kvts_pull_status(&pull) == KVTS_WORKING;
        int serving = kvts_serve_status(&serve) == KVTS_WORKING;
        if (!pulling && !serving && kvts_pull_status(&pull) != KVTS_LEAF) {
            break;
        }
        if (moved == 0) {
            if (++idle > 4) {
                break;
            }
        } else {
            idle = 0;
        }
    }
    batch_apply(owner);
    int64_t pulled = kvts_pull_finish(&pull);
    check(pulled == (int64_t)handed, "the collect pull counts what it handed over");
    check(kvts_serve_end(&serve) == 0, "the collect pull's server ends");
    sessions++;
    return pulled;
}

/* C becomes a copy of s, as a snapshot of it would be. */
static void copy_side(struct side* s) {
    memcpy(C.buf, s->buf, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    check(kv_open(&C.kv, C.buf, s->kv.blocks, CAPACITY, 1, 0) == 0, "C opens as a copy");
    kvt_attach(&C.t, &C.kv);
    C.name = "C";
}

/* ---- One seed ------------------------------------------------------------------- */

static int64_t refuse_write(const void* block) {
    check(block == B.kv.base, "admission starts at block zero");
    return KV_E_FULL;
}

static void run_seed(uint64_t seed, uint8_t bf) {
    uint8_t key[32];
    uint8_t ha[32];
    uint8_t hb[32];
    seed_now = seed;
    rng = seed * 0x9E3779B97F4A7C15ull + 11;
    for (uint32_t i = 0; i < 32; i++) {
        key[i] = (uint8_t)rnd();
    }
    phase = "setup";
    side_open(&A, "A");
    side_open(&B, "B");
    side_open(&C, "C");
    check(
        kvt_init(&A.t, 0, key, 1, bf) == 0 && kvt_init(&B.t, 0, key, 2, bf) == 0,
        "A and B are trees of one key");
    uint32_t frag = seed % 3 == 0 ? 1 : seed % 3 == 1 ? 17 : 4096;

    /* Both empty: SAME. */
    struct session_result r = session(&A, &B, frag, 0);
    check(
        r.pulled == 0 && r.served == 0 && r.frames_to_puller == 1,
        "two empty trees: SAME in one frame");

    /* A gets content; B, an empty tree, and C, a bare root, pull it: the snapshot. */
    phase = "snapshot";
    for (uint32_t t = 0; t < 6; t++) {
        side_edit(&A, 10 + rnd_below(40), 0, NULL);
    }
    /* ROOT and the first LEAVES are one answer. A refusal between
     * them would leave a stale frame on the link for the next turn. */
    B.kv.prepare = refuse_write;
    r = session(&B, &A, frag, 0);
    check(r.pulled == KV_E_FULL && r.served == KVTS_E_PEER, "snapshot admission refused");
    check(pull.io.frames_in == 2, "both snapshot frames consumed before refusal");
    B.kv.prepare = NULL;
    r = session(&B, &A, frag, 0);
    check(r.pulled > 0 && r.served == 0, "B pulls the snapshot");
    B.m = A.m;
    root_hash(&A, ha);
    root_hash(&B, hb);
    check(memcmp(ha, hb, 32) == 0, "B has A's hash after the snapshot");
    check(kvt_verify(&B.t, 0) == 0, "B verifies");
    expect_all(&B, &B.m);
    r = session(&C, &A, frag, 0);
    check(r.pulled > 0 && r.served == 0, "C, a bare root, pulls the snapshot");
    struct kvt_info info;
    int64_t         rc = kv_begin_read(&C.kv, 0);
    check(
        kvt_info(&C.t, rc, &info) == 0 && memcmp(info.meta.hash_key, key, 32) == 0
            && info.meta.branch_factor == bf,
        "C adopted A's key");
    check(memcmp(info.root_hash, ha, 32) == 0, "C has A's hash");
    check(kv_end_read(&C.kv, rc) == 0 && kvt_verify(&C.t, 0) == 0, "C verifies");
    C.m = A.m;
    expect_all(&C, &C.m);
    side_open(&C, "C");
    int64_t handed = session_collect(&C, &A, 1);
    check(handed == (int64_t)A.m.n, "a bare root in collect mode is handed every leaf");
    root_hash(&C, hb);
    rc = kv_begin_read(&C.kv, 0);
    check(
        kvt_info(&C.t, rc, &info) == 0 && memcmp(info.meta.hash_key, key, 32) == 0,
        "the owner adopted the key the collect pull reported");
    check(kv_end_read(&C.kv, rc) == 0, "the reader ends");
    check(memcmp(ha, hb, 32) == 0 && kvt_verify(&C.t, 0) == 0, "collect mode gave A's hash");
    C.m = A.m; /* side_open emptied the model */
    expect_all(&C, &C.m);

    /* Edited apart, then pulled both ways: one hash, last writer wins. */
    phase = "both ways";
    struct model shared = A.m;
    for (uint32_t t = 0; t < 6; t++) {
        side_edit(&A, 1 + rnd_below(20), 0, &shared);
        side_edit(&B, 1 + rnd_below(20), 1, &shared);
    }
    model_merge(&A.m, &B.m, &merged);
    copy_side(&A);
    r = session(&A, &B, frag, 0);
    check(r.pulled >= 0 && r.served == 0, "A pulls B");
    int64_t collected = session_collect(&C, &B, 0);
    check(collected == r.pulled, "collect mode hands over what the normal pull applied");
    root_hash(&A, ha);
    root_hash(&C, hb);
    check(
        memcmp(ha, hb, 32) == 0 && kvt_verify(&C.t, 0) == 0,
        "the leaves applied by the owner's rule give the normal pull's hash");
    struct session_result r2 = session(&B, &A, frag, 0);
    check(r2.pulled >= 0 && r2.served == 0, "B pulls A");
    root_hash(&A, ha);
    root_hash(&B, hb);
    check(memcmp(ha, hb, 32) == 0, "one root hash after both pulls");
    check(kvt_verify(&A.t, 0) == 0 && kvt_verify(&B.t, 0) == 0, "both verify after the pulls");
    expect_all(&A, &merged);
    expect_all(&B, &merged);
    A.m = merged;
    B.m = merged;
    struct session_result r3 = session(&A, &B, frag, 0);
    check(r3.pulled == 0 && r3.frames_to_puller == 1, "nothing left: SAME");

    /* A pull abandoned half way leaves the puller as it was. */
    phase = "abandoned";
    for (uint32_t t = 0; t < 3; t++) {
        side_edit(&B, 5 + rnd_below(20), 1, &shared);
    }
    root_hash(&A, ha);
    struct session_result r4 = session(&A, &B, frag, 3);
    check(r4.pulled < 0, "an abandoned pull reports an error");
    root_hash(&A, hb);
    check(
        memcmp(ha, hb, 32) == 0 && kvt_verify(&A.t, 0) == 0, "the abandoned pull changed nothing");
    expect_all(&A, &A.m);
    struct session_result r5 = session(&A, &B, frag, 0);
    check(r5.pulled >= 0, "the pull completes afterwards");
    A.m = B.m;
    expect_all(&A, &A.m);

    /* Corrupting pipe: the session ends in an error or done, the tree is
     * whole either way, and no entry with a wrong hash got in. */
    phase = "corrupting pipe";
    for (uint32_t t = 0; t < 3; t++) {
        side_edit(&B, 5 + rnd_below(20), 1, &shared);
    }
    for (uint32_t round = 0; round < 6; round++) {
        corrupt_ppm = 2000 + 20000 * round;
        struct session_result rc2 = session(&A, &B, frag, 0);
        check(
            rc2.pulled >= 0 || rc2.pulled == KVTS_E_FRAME || rc2.pulled == KVTS_E_KEY
                || rc2.pulled == KVTS_E_PEER || rc2.pulled == KVTS_E_STATE,
            "a corrupted session ends in an error or done");
        check(kvt_verify(&A.t, 0) == 0, "the puller's tree is whole after a corrupted session");
    }
    corrupt_ppm = 0;
    struct session_result r6 = session(&A, &B, frag, 0);
    check(r6.pulled >= 0, "a clean pull afterwards");
    A.m = B.m;
    expect_all(&A, &A.m);

    /* Another key is refused. */
    phase = "another key";
    uint8_t other[32];
    memset(other, 0x11, sizeof other);
    side_open(&C, "C");
    check(kvt_init(&C.t, 0, other, 3, bf) == 0, "C with another key");
    struct session_result r7 = session(&C, &A, frag, 0);
    check(
        r7.pulled == KVTS_E_KEY && r7.served == KVTS_E_KEY, "another key is refused on both sides");

    printf(
        "kvtstest: seed %" PRIu64
        " at branch factor %u, fragments of %u: %u entries, snapshot %" PRIu64
        " frames and %" PRIu64 " bytes, the pull of the edits %" PRIu64 " frames and %" PRIu64
        " bytes\n",
        seed,
        bf,
        frag,
        merged.n,
        r.frames_to_puller,
        r.bytes_to_puller,
        r2.frames_to_puller,
        r2.bytes_to_puller);
}

/* ---- The numbers of docs/kvts.md 7 and hostile bytes ----------------------------- */

static void apart(uint32_t n) {
    phase = "the numbers";
    uint8_t key[32];
    memset(key, 0x42, sizeof key);
    side_open(&A, "A");
    side_open(&B, "B");
    check(
        kvt_init(&A.t, 0, key, 1, KVT_BRANCH_FACTOR) == 0
            && kvt_init(&B.t, 0, key, 2, KVT_BRANCH_FACTOR) == 0,
        "trees for the numbers");
    int64_t w = kvt_begin_write(&A.t, 0, 5000);
    uint8_t k[16];
    memset(vbuf2, 7, 32);
    for (uint32_t i = 0; i < 10000; i++) {
        memcpy(k, "entry-", 6);
        for (uint32_t d = 0; d < 10; d++) {
            k[15 - d] =
                (uint8_t)('0'
                          + (i
                             / (d == 0   ? 1
                                : d == 1 ? 10
                                : d == 2 ? 100
                                : d == 3 ? 1000
                                         : 10000))
                                % 10);
        }
        check(kvt_put(&A.t, w, k, 16, vbuf2, 32) == 0, "an entry of the numbers");
    }
    check(kvt_commit(&A.t, w) > 0, "the numbers' load");
    struct session_result snap = session(&B, &A, 4096, 0);
    check(snap.pulled == 10000, "the snapshot of 10,000");
    w = kvt_begin_write(&A.t, 0, 5001);
    for (uint32_t i = 0; i < n; i++) {
        memcpy(k, "apart-", 6);
        for (uint32_t d = 0; d < 10; d++) {
            k[15 - d] =
                (uint8_t)('0'
                          + (i
                             / (d == 0   ? 1
                                : d == 1 ? 10
                                : d == 2 ? 100
                                         : 1000))
                                % 10);
        }
        check(kvt_put(&A.t, w, k, 16, vbuf2, 32) == 0, "an entry apart");
    }
    check(kvt_commit(&A.t, w) > 0, "the entries apart");
    struct session_result r = session(&B, &A, 4096, 0);
    check(r.pulled == (int64_t)n, "the pull of the entries apart");
    printf(
        "kvtstest: 10,000 entries, %u apart: %" PRIu64 " frames and %" PRIu64
        " bytes to the puller, %" PRIu64 " frames and %" PRIu64
        " bytes to the server; the snapshot %" PRIu64 " frames and %" PRIu64 " bytes\n",
        n,
        r.frames_to_puller,
        r.bytes_to_puller,
        r.frames_to_server,
        r.bytes_to_server,
        snap.frames_to_puller,
        snap.bytes_to_puller);
}

static void hostile(void) {
    phase = "hostile";
    uint8_t key[32];
    memset(key, 0x33, sizeof key);
    side_open(&A, "A");
    check(kvt_init(&A.t, 0, key, 1, 4) == 0, "a tree for hostile bytes");
    side_edit(&A, 50, 0, NULL);
    static uint8_t junk[8192];
    for (uint32_t round = 0; round < 200; round++) {
        uint32_t n = 1 + rnd_below(sizeof junk);
        for (uint32_t i = 0; i < n; i++) {
            junk[i] = (uint8_t)rnd();
        }
        if (round % 2 == 0) { /* a plausible size and type in front */
            uint32_t size = 8 + rnd_below(200);
            junk[0] = (uint8_t)size;
            junk[1] = (uint8_t)(size >> 8);
            junk[2] = 0;
            junk[3] = 0;
            junk[4] = (uint8_t)(1 + rnd_below(9));
            junk[5] = 0;
        }
        check(kvts_serve_begin(&serve, &A.t, 0) == 0, "a server for junk");
        kvts_serve_in(&serve, junk, n);
        uint8_t out[512];
        for (uint32_t i = 0; i < 8; i++) {
            kvts_serve_out(&serve, out, sizeof out);
        }
        check(
            kvts_serve_status(&serve) != KVTS_DONE || junk[4] == KVTS_BYE,
            "junk does not finish a server");
        kvts_serve_end(&serve);
        check(kvts_pull_begin(&pull, &A.t, 0, 7000, 9) == 0, "a puller for junk");
        kvts_pull_out(&pull, out, sizeof out);
        kvts_pull_in(&pull, junk, n);
        for (uint32_t i = 0; i < 8; i++) {
            kvts_pull_out(&pull, out, sizeof out);
        }
        int64_t st = kvts_pull_status(&pull);
        check(st != KVTS_DONE || (junk[4] == KVTS_ROOT), "junk does not finish a pull but as SAME");
        int64_t fin = kvts_pull_finish(&pull);
        (void)fin;
        check(kvts_pull_begin_collect(&pull, &A.t, 0, 7000, 9) == 0, "a collect puller for junk");
        kvts_pull_out(&pull, out, sizeof out);
        kvts_pull_in(&pull, junk, n);
        if (kvts_pull_status(&pull) == KVTS_LEAF) {
            kvts_pull_resume(&pull);
        }
        check(kvts_pull_status(&pull) != KVTS_LEAF, "junk hands no leaf over");
        kvts_pull_finish(&pull);
        check(kvt_verify(&A.t, 0) == 0, "the tree is whole after junk");
    }
    printf(
        "kvtstest: 200 rounds of hostile bytes into a server and two pullers: errors, no fault\n");
}

int main(void) {
    A.buf = aligned_alloc(KV_PAGE_SIZE, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    B.buf = aligned_alloc(KV_PAGE_SIZE, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    C.buf = aligned_alloc(KV_PAGE_SIZE, (uint64_t)CAPACITY * KV_BLOCK_SIZE);
    check(A.buf != NULL && B.buf != NULL && C.buf != NULL, "the buffers");
    static const uint8_t factors[3] = { 2, 4, 32 };
    for (uint64_t seed = 1; seed <= SEEDS; seed++) {
        run_seed(seed, factors[seed % 3]);
    }
    rng = 77;
    apart(10);
    apart(1000);
    hostile();
    printf("kvtstest: %d seeds, %" PRIu64 " sessions: ok\n", SEEDS, sessions);
    free(A.buf);
    free(B.buf);
    free(C.buf);
    return 0;
}
