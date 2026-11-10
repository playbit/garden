/* lib/kvt.c: the tree (lib/kvt.h, docs/kvt.md). The entries of a tree root
 * are leaves under 0x00, each with a keyed hash, a flags byte and a clock;
 * above them, under their level byte, one branch node per chunk of the
 * level below, keyed by the chunk's head, the first chunk's by the level
 * byte alone; the meta entry under 0x80. A node is a chunk head by its
 * own hash byte, so the shape is a function of the entries. After every
 * write the levels are re-chunked around the change (docs/kvt.md 3.1).
 * The map operations are lib/kv.c's; nothing here touches a page. */
#include "lib/kvt.h"

#include <stddef.h>

void* memcpy(void* restrict dst, const void* restrict src, size_t n);
void* memset(void* dst, int c, size_t n);
int   memcmp(const void* a, const void* b, size_t n);

#define META_MAGIC   0x454552544E445247ull /* "GRDNTREE" read little-endian */
#define META_VERSION 1
#define META_SIZE    64
#define LEAVES       0 /* the level byte of the leaves */
#define CLOCK_PT_MAX ((1ull << 48) - 1)
/* The most nodes a walk can visit: every entry of a full store. */
#define STEPS_MAX ((uint64_t)KV_PAGES_MAX * 408)

static void require(int ok, const char* what) {
    if (!ok) {
        kv_host_fail(what);
    }
}

/* ---- Keys, clocks, hashes ------------------------------------------------ */

/* byte then key into dst, KV_KEY_MAX bytes: the length. */
static uint32_t prefixed(uint8_t* dst, uint8_t byte, const uint8_t* key, uint32_t len) {
    require(len <= KVT_KEY_MAX, "kvt: a user key too long");
    dst[0] = byte;
    if (len != 0) {
        memcpy(dst + 1, key, len);
    }
    return len + 1;
}

static void ukey_set(struct kvt_key* k, const uint8_t* b, uint32_t len) {
    require(len <= KVT_KEY_MAX, "kvt: a user key too long");
    k->len = len;
    k->none = 0;
    if (len != 0) {
        memcpy(k->b, b, len);
    }
}

static void ukey_none(struct kvt_key* k) {
    k->len = 0;
    k->none = 1;
}

static int ukey_cmp(const uint8_t* a, uint32_t alen, const uint8_t* b, uint32_t blen) {
    uint32_t n = alen < blen ? alen : blen;
    int      c = n == 0 ? 0 : memcmp(a, b, n);
    if (c != 0) {
        return c;
    }
    return alen < blen ? -1 : alen > blen ? 1 : 0;
}

/* The user key of the node a cursor is on. */
static const uint8_t* ckey(const struct kv_cursor* c) {
    return c->key + 1;
}

static uint32_t ckey_len(const struct kv_cursor* c) {
    return c->key_len - 1;
}

static void clock_store(uint8_t out[8], uint64_t c) {
    for (uint32_t i = 0; i < 8; i++) {
        out[i] = (uint8_t)(c >> (56 - 8 * i));
    }
}

static uint64_t clock_load(const uint8_t in[8]) {
    uint64_t c = 0;
    for (uint32_t i = 0; i < 8; i++) {
        c = (c << 8) | in[i];
    }
    return c;
}

/* The write rule (docs/kvt.md 2): the physical part up to pt, the counter
 * on when it does not move. KVT_E_CLOCK when the counter cannot. */
static int64_t clock_advance(uint64_t clock, uint64_t pt_ms, uint64_t* out) {
    if (pt_ms > CLOCK_PT_MAX) {
        pt_ms = CLOCK_PT_MAX;
    }
    uint64_t l = clock >> 16;
    uint64_t c = clock & 0xFFFF;
    if (pt_ms > l) {
        *out = pt_ms << 16;
        return 0;
    }
    if (c == 0xFFFF) {
        return KVT_E_CLOCK;
    }
    *out = (l << 16) | (c + 1);
    return 0;
}

uint64_t kvt_now_ms(uint64_t unix_ns) {
    uint64_t ms = unix_ns / 1000000u;
    return ms < KVT_EPOCH_MS ? 0 : ms - KVT_EPOCH_MS;
}

/* SHA-256 of hash_key, 0x00, the key's length and bytes, the flags, the
 * clock and the value: the leaf's hash (docs/store.md, "The leaf"). */
static void leaf_hash(
    struct kvt*    t,
    const uint8_t* hash_key,
    const uint8_t* key,
    uint32_t       key_len,
    uint8_t        flags,
    uint64_t       clock,
    const uint8_t* value,
    uint32_t       value_len,
    uint8_t        out[SHA256_SIZE]) {
    uint8_t b[9];
    sha256_init(&t->h);
    sha256_update(&t->h, hash_key, SHA256_SIZE);
    b[0] = 0;
    b[1] = (uint8_t)key_len;
    b[2] = (uint8_t)(key_len >> 8);
    sha256_update(&t->h, b, 3);
    sha256_update(&t->h, key, key_len);
    b[0] = flags;
    clock_store(b + 1, clock);
    sha256_update(&t->h, b, 9);
    if (value_len != 0) {
        sha256_update(&t->h, value, value_len);
    }
    sha256_final(&t->h, out);
}

/* A chunk's hash: hash_key, the parent's level, then the members' hashes. */
static void chunk_begin(struct kvt* t, const uint8_t* hash_key, uint8_t level) {
    sha256_init(&t->h);
    sha256_update(&t->h, hash_key, SHA256_SIZE);
    sha256_update(&t->h, &level, 1);
}

static int boundary(uint8_t branch_factor, uint8_t hash0) {
    return hash0 < 256 / branch_factor;
}

/* A leaf's value parsed into e: whether it has the shape. */
static int leaf_parse(const uint8_t* v, uint32_t len, struct kvt_entry* e) {
    if (len < KVT_HEADER || (v[32] & ~(uint8_t)KVT_TOMBSTONE) != 0) {
        return 0;
    }
    e->hash = v;
    e->tombstone = v[32] & KVT_TOMBSTONE;
    e->clock = clock_load(v + 33);
    if (e->tombstone) {
        if (len != KVT_HEADER) {
            return 0;
        }
        e->value = NULL;
        e->value_len = 0;
    } else {
        e->value = v + KVT_HEADER;
        e->value_len = len - KVT_HEADER;
    }
    return 1;
}

/* ---- The meta entry --------------------------------------------------------- */

static void meta_encode(uint8_t out[META_SIZE], const struct kvt_meta* m) {
    memset(out, 0, META_SIZE);
    for (uint32_t i = 0; i < 8; i++) {
        out[i] = (uint8_t)(META_MAGIC >> (8 * i));
        out[16 + i] = (uint8_t)(m->replica_id >> (8 * i));
    }
    out[8] = META_VERSION;
    out[10] = m->branch_factor;
    clock_store(out + 24, m->clock);
    memcpy(out + 32, m->hash_key, SHA256_SIZE);
}

static int meta_decode(const uint8_t* v, uint32_t len, struct kvt_meta* m) {
    if (len != META_SIZE || v[8] != META_VERSION || v[9] != 0) {
        return 0;
    }
    uint64_t magic = 0;
    m->replica_id = 0;
    for (uint32_t i = 0; i < 8; i++) {
        magic |= (uint64_t)v[i] << (8 * i);
        m->replica_id |= (uint64_t)v[16 + i] << (8 * i);
    }
    for (uint32_t i = 11; i < 16; i++) {
        if (v[i] != 0) {
            return 0;
        }
    }
    if (magic != META_MAGIC || v[10] < 2 || v[10] > 128) {
        return 0;
    }
    m->branch_factor = v[10];
    m->clock = clock_load(v + 24);
    memcpy(m->hash_key, v + 32, SHA256_SIZE);
    return 1;
}

/* The meta entry of the tree txn reads: 0, KV_E_INVALID for a root that is
 * no tree, KV_E_CORRUPT for one whose entry is wrong. */
static int64_t meta_read(struct kvt* t, int64_t txn, struct kvt_meta* m) {
    const uint8_t* v;
    uint8_t        k = KVT_META_KEY;
    int64_t        n = kv_get(t->s, txn, &k, 1, &v);
    if (n == KV_E_NOTFOUND) {
        return KV_E_INVALID;
    }
    if (n < 0) {
        return n;
    }
    return meta_decode(v, (uint32_t)n, m) ? 0 : KV_E_CORRUPT;
}

static int64_t meta_write(struct kvt* t, int64_t txn, const struct kvt_meta* m) {
    uint8_t k = KVT_META_KEY;
    meta_encode(t->meta_bytes, m);
    return kv_put(t->s, txn, &k, 1, t->meta_bytes, META_SIZE);
}

static int64_t top(struct kvt* t, int64_t txn, uint8_t out[SHA256_SIZE], uint32_t* levels);

/* The root entry's hash for the commit of txn (docs/snapshots.md 3): the
 * tree's top hash as the writer sees it, zero for an empty tree, with the
 * flag that says the root is a tree. */
static int64_t root_hash_set(struct kvt* t, int64_t txn) {
    uint8_t  h[SHA256_SIZE];
    uint32_t levels;
    int64_t  r = top(t, txn, h, &levels);
    if (r < 0) {
        return r;
    }
    return kv_set_root_hash(t->s, txn, h);
}

/* ---- Levels ------------------------------------------------------------------- */

/* Whether c is on a node of level: a key beginning with its byte. */
static int on_level(const struct kv_cursor* c, uint8_t level) {
    return !c->at_end && c->key_len >= 1 && c->key[0] == level;
}

/* A node's hash: the first 32 bytes of its value, leaf and branch alike. */
static const uint8_t* node_hash(const struct kv_cursor* c) {
    require(c->value_len >= SHA256_SIZE, "kvt: a node shorter than its hash");
    return c->value;
}

/* c to the first node of level whose user key is at least (key, len), the
 * level's first for len 0: whether there is one. */
static int level_seek(
    struct kvt*       t,
    int64_t           txn,
    struct kv_cursor* c,
    uint8_t           level,
    const uint8_t*    key,
    uint32_t          len) {
    uint32_t n = prefixed(t->key2, level, key, len);
    return kv_seek(t->s, txn, c, t->key2, n) == 0 && on_level(c, level);
}

static int level_next(struct kvt* t, struct kv_cursor* c, uint8_t level) {
    return kv_next(t->s, c) == 0 && on_level(c, level);
}

static int level_prev(struct kvt* t, struct kv_cursor* c, uint8_t level) {
    return kv_prev(t->s, c) == 0 && on_level(c, level);
}

/* The nodes of a level, counted up to max. */
static uint32_t level_count(struct kvt* t, int64_t txn, uint8_t level, uint32_t max) {
    struct kv_cursor c;
    if (max == 0 || !level_seek(t, txn, &c, level, NULL, 0)) {
        return 0;
    }
    uint32_t n = 1;
    while (n < max && level_next(t, &c, level)) {
        n++;
    }
    return n;
}

/* Whether (key, len) is the user key of the level's first node. */
static int level_first_is(
    struct kvt* t, int64_t txn, uint8_t level, const uint8_t* key, uint32_t len) {
    struct kv_cursor c;
    if (!level_seek(t, txn, &c, level, NULL, 0)) {
        return 0;
    }
    return ukey_cmp(ckey(&c), ckey_len(&c), key, len) == 0;
}

/* Whether the node at (key, len) of level is a chunk head now: the level's
 * first, or a boundary by its hash. 0 when there is no such node. */
static int level_head_at(
    struct kvt* t, int64_t txn, uint8_t level, uint8_t bf, const uint8_t* key, uint32_t len) {
    struct kv_cursor c;
    if (!level_seek(t, txn, &c, level, key, len) || ukey_cmp(ckey(&c), ckey_len(&c), key, len) != 0)
    {
        return 0;
    }
    if (boundary(bf, node_hash(&c)[0])) {
        return 1;
    }
    return level_first_is(t, txn, level, key, len);
}

/* ---- The re-chunk (docs/kvt.md 3.1) ------------------------------------------- */

/* A key changed at the level above: the next window's bounds. */
static void changed(struct kvt* t, const uint8_t* key, uint32_t len) {
    if (t->nlo.none) {
        ukey_set(&t->nlo, key, len);
        ukey_set(&t->nhi, key, len);
        return;
    }
    if (ukey_cmp(key, len, t->nlo.b, t->nlo.len) < 0) {
        ukey_set(&t->nlo, key, len);
    }
    if (ukey_cmp(key, len, t->nhi.b, t->nhi.len) > 0) {
        ukey_set(&t->nhi, key, len);
    }
}

/* c to the window's start at level: two heads back from the node at or
 * before lo, or the level's first node. *first says which. 0 when the
 * level has no node. */
static int window_start(
    struct kvt* t, int64_t txn, uint8_t level, uint8_t bf, struct kv_cursor* c, int* first) {
    int on = level_seek(t, txn, c, level, t->lo.b, t->lo.len);
    if (!on) { /* nothing at or after lo: the level's last node, before the next level */
        uint8_t nb = (uint8_t)(level + 1);
        (void)kv_seek(t->s, txn, c, &nb, 1); /* positioned or at the end, which kv_prev takes */
        on = kv_prev(t->s, c) == 0 && on_level(c, level);
    } else if (ukey_cmp(ckey(c), ckey_len(c), t->lo.b, t->lo.len) > 0) {
        struct kv_cursor found =
            *c; /* the node found is after lo: the one before it, or it is the first */
        if (!level_prev(t, c, level)) {
            *c = found;
        }
    }
    if (!on) {
        return 0;
    }
    uint32_t heads = 0;
    for (uint64_t steps = 0; steps < STEPS_MAX; steps++) {
        if (boundary(bf, node_hash(c)[0])) {
            heads++;
            if (heads == 2) {
                break;
            }
        }
        struct kv_cursor before = *c;
        if (!level_prev(t, c, level)) {
            *c = before; /* the level's first node */
            break;
        }
    }
    struct kv_cursor probe = *c;
    *first = !level_prev(t, &probe, level);
    return 1;
}

/* t->end: the first head after hi at level, none when the level ends. When
 * the window starts at the level's first node, one head further: the node
 * that was first, or has become first, changes parent between the anchor
 * and a node of its own, so its chunk is in the window too. */
static void window_end(struct kvt* t, int64_t txn, uint8_t level, uint8_t bf, int first) {
    struct kv_cursor c;
    int              on = level_seek(t, txn, &c, level, t->hi.b, t->hi.len);
    uint32_t         skip = first ? 1 : 0;
    if (on && ukey_cmp(ckey(&c), ckey_len(&c), t->hi.b, t->hi.len) == 0) {
        on = level_next(t, &c, level); /* strictly after hi */
    }
    for (uint64_t steps = 0; on && steps < STEPS_MAX; steps++) {
        if (boundary(bf, node_hash(&c)[0])) {
            if (skip == 0) {
                ukey_set(&t->end, ckey(&c), ckey_len(&c));
                return;
            }
            skip--;
        }
        on = level_next(t, &c, level);
    }
    ukey_none(&t->end);
}

/* The parent of the chunk at hand, keyed by its head or the anchor, put
 * when it is new or changed: 0 or the store's error. */
static int64_t parent_put(struct kvt* t, int64_t txn, uint8_t level, int anchor) {
    const uint8_t* v;
    uint32_t       n = anchor ? prefixed(t->key, (uint8_t)(level + 1), NULL, 0)
                              : prefixed(t->key, (uint8_t)(level + 1), t->chead.b, t->chead.len);
    int64_t        r = kv_get(t->s, txn, t->key, n, &v);
    if (r == SHA256_SIZE && memcmp(v, t->hash, SHA256_SIZE) == 0) {
        return 0; /* as it was */
    }
    if (r < 0 && r != KV_E_NOTFOUND) {
        return r;
    }
    r = kv_put(t->s, txn, t->key, n, t->hash, SHA256_SIZE);
    if (r < 0) {
        return r;
    }
    changed(t, anchor ? NULL : t->chead.b, anchor ? 0 : t->chead.len);
    return 0;
}

/* The chunks of the window [start, end) at level, each hashed into its
 * parent: 0 or the store's error. The cursor is re-sought after every
 * write, since a write makes the writer's cursors stale. */
static int64_t chunks(struct kvt* t, int64_t txn, uint8_t level, uint8_t bf, int first) {
    struct kv_cursor c;
    require(
        level_seek(t, txn, &c, level, t->start.b, t->start.len), "kvt: the window's start is gone");
    for (uint64_t steps = 0; steps < STEPS_MAX; steps++) {
        ukey_set(&t->chead, ckey(&c), ckey_len(&c));
        chunk_begin(t, t->w.meta.hash_key, (uint8_t)(level + 1));
        sha256_update(&t->h, node_hash(&c), SHA256_SIZE);
        int more = 0; /* a next head inside the window */
        for (uint64_t m = 0; m < STEPS_MAX; m++) {
            if (!level_next(t, &c, level)
                || (!t->end.none && ukey_cmp(ckey(&c), ckey_len(&c), t->end.b, t->end.len) >= 0))
            {
                break;
            }
            if (boundary(bf, node_hash(&c)[0])) {
                ukey_set(&t->cnext, ckey(&c), ckey_len(&c));
                more = 1;
                break;
            }
            sha256_update(&t->h, node_hash(&c), SHA256_SIZE);
        }
        sha256_final(&t->h, t->hash);
        int64_t r = parent_put(t, txn, level, first);
        if (r < 0) {
            return r;
        }
        first = 0;
        if (!more) {
            return 0;
        }
        require(level_seek(t, txn, &c, level, t->cnext.b, t->cnext.len), "kvt: a head is gone");
    }
    kv_host_fail("kvt: a window that does not end");
}

/* The stored parents at level + 1 within the window whose heads are gone,
 * deleted: 0 or the store's error. */
static int64_t stale_parents(struct kvt* t, int64_t txn, uint8_t level, uint8_t bf, int first) {
    uint8_t          up = (uint8_t)(level + 1);
    struct kv_cursor c;
    int              on = first ? level_seek(t, txn, &c, up, NULL, 0)
                                : level_seek(t, txn, &c, up, t->start.b, t->start.len);
    for (uint64_t steps = 0; on && steps < STEPS_MAX; steps++) {
        if (!t->end.none && ukey_cmp(ckey(&c), ckey_len(&c), t->end.b, t->end.len) >= 0) {
            return 0;
        }
        if (ckey_len(&c) == 0) { /* the anchor stands while the level has a node */
            on = level_next(t, &c, up);
            continue;
        }
        if (level_head_at(t, txn, level, bf, ckey(&c), ckey_len(&c))
            && !level_first_is(t, txn, level, ckey(&c), ckey_len(&c)))
        {
            on = level_next(t, &c, up);
            continue;
        }
        ukey_set(&t->cnext, ckey(&c), ckey_len(&c)); /* stale: its head is gone or is the first */
        uint32_t n = prefixed(t->key, up, t->cnext.b, t->cnext.len);
        int64_t  r = kv_del(t->s, txn, t->key, n);
        if (r < 0) {
            return r;
        }
        changed(t, t->cnext.b, t->cnext.len);
        on = level_seek(t, txn, &c, up, t->cnext.b, t->cnext.len); /* the next after the deleted */
    }
    return 0;
}

/* Every node of the levels from level up deleted: the tree is lower now. */
static int64_t delete_levels_from(struct kvt* t, int64_t txn, uint8_t level) {
    for (uint32_t l = level; l <= KVT_LEVELS_MAX; l++) {
        struct kv_cursor c;
        int              on = level_seek(t, txn, &c, (uint8_t)l, NULL, 0);
        if (!on) {
            return 0;
        }
        for (uint64_t steps = 0; on && steps < STEPS_MAX; steps++) {
            uint32_t n = prefixed(t->key, (uint8_t)l, ckey(&c), ckey_len(&c));
            int64_t  r = kv_del(t->s, txn, t->key, n);
            if (r < 0) {
                return r;
            }
            on = level_seek(t, txn, &c, (uint8_t)l, NULL, 0);
        }
    }
    return 0;
}

/* The levels re-chunked around the leaf at t->lo (= t->hi): docs/kvt.md
 * 3.1. 0, or the store's error, after which the transaction is not to be
 * used. */
static int64_t rechunk(struct kvt* t, int64_t txn) {
    uint8_t bf = t->w.meta.branch_factor;
    for (uint32_t level = 0; level < KVT_LEVELS_MAX; level++) {
        uint8_t l = (uint8_t)level;
        if (level >= 1 && level_count(t, txn, l, 2) <= 1) {
            return delete_levels_from(t, txn, (uint8_t)(level + 1)); /* this node is the root */
        }
        struct kv_cursor c;
        int              first;
        require(window_start(t, txn, l, bf, &c, &first), "kvt: a level with no node");
        ukey_set(&t->start, ckey(&c), ckey_len(&c));
        window_end(t, txn, l, bf, first);
        ukey_none(&t->nlo);
        ukey_none(&t->nhi);
        int64_t r = chunks(t, txn, l, bf, first);
        if (r == 0) {
            r = stale_parents(t, txn, l, bf, first);
        }
        if (r < 0) {
            return r;
        }
        if (t->nlo.none) {
            return 0; /* nothing above changed */
        }
        t->lo = t->nlo;
        t->hi = t->nhi;
    }
    kv_host_fail("kvt: a tree deeper than KVT_LEVELS_MAX");
}

/* ---- Writing --------------------------------------------------------------------- */

void kvt_attach(struct kvt* t, struct kv* s) {
    require(t != NULL && s != NULL, "kvt_attach: no store");
    memset(t, 0, sizeof *t);
    t->s = s;
}

int64_t kvt_init(
    struct kvt*   t,
    uint32_t      root,
    const uint8_t hash_key[SHA256_SIZE],
    uint64_t      replica_id,
    uint8_t       branch_factor) {
    if (branch_factor < 2 || branch_factor > 128 || hash_key == NULL) {
        return KV_E_INVALID;
    }
    if (t->w.open) {
        return KV_E_BUSY;
    }
    int64_t w = kv_begin_write(t->s, root);
    if (w < 0) {
        return w;
    }
    struct kv_cursor c;
    if (kv_seek(t->s, w, &c, NULL, 0) == 0) { /* an entry: not empty */
        kv_abort(t->s, w);
        return KV_E_INVALID;
    }
    struct kvt_meta m;
    memset(&m, 0, sizeof m);
    m.replica_id = replica_id;
    m.branch_factor = branch_factor;
    memcpy(m.hash_key, hash_key, SHA256_SIZE);
    int64_t r = meta_write(t, w, &m);
    if (r == 0) {
        r = root_hash_set(t, w);
    }
    if (r < 0) {
        kv_abort(t->s, w);
        return r;
    }
    r = kv_commit(t->s, w);
    return r < 0 ? r : 0;
}

int64_t kvt_begin_write(struct kvt* t, uint32_t root, uint64_t now_ms) {
    if (t->w.open) {
        return KV_E_BUSY;
    }
    int64_t w = kv_begin_write(t->s, root);
    if (w < 0) {
        return w;
    }
    int64_t r = meta_read(t, w, &t->w.meta);
    if (r == 0) {
        r = clock_advance(t->w.meta.clock, now_ms, &t->w.clock);
    }
    if (r < 0) {
        kv_abort(t->s, w);
        return r;
    }
    t->w.open = 1;
    t->w.root = root;
    return w;
}

/* The leaf for key with flags, clock and value, into the map and the tree
 * re-chunked. On an error the transaction is aborted: the tree would be
 * wrong half way. */
static int64_t put_entry(
    struct kvt*    t,
    int64_t        txn,
    const uint8_t* key,
    uint32_t       key_len,
    uint8_t        flags,
    uint64_t       clock,
    const uint8_t* value,
    uint32_t       value_len) {
    if (!t->w.open || txn != KV_WRITER || key == NULL || key_len == 0 || key_len > KVT_KEY_MAX
        || value_len > KVT_VALUE_MAX || (value == NULL && value_len != 0))
    {
        return KV_E_INVALID;
    }
    leaf_hash(t, t->w.meta.hash_key, key, key_len, flags, clock, value, value_len, t->head);
    t->head[32] = flags;
    clock_store(t->head + 33, clock);
    uint32_t n = prefixed(t->key, LEAVES, key, key_len);
    int64_t  r = kv_put2(t->s, txn, t->key, n, t->head, KVT_HEADER, value, value_len);
    if (r == 0) {
        ukey_set(&t->lo, key, key_len);
        ukey_set(&t->hi, key, key_len);
        r = rechunk(t, txn);
    }
    if (r < 0 && r != KV_E_INVALID) {
        kv_abort(t->s, txn);
        t->w.open = 0;
    }
    return r;
}

int64_t kvt_put(
    struct kvt*    t,
    int64_t        txn,
    const uint8_t* key,
    uint32_t       key_len,
    const uint8_t* value,
    uint32_t       value_len) {
    return put_entry(t, txn, key, key_len, 0, t->w.clock, value, value_len);
}

int64_t kvt_del(struct kvt* t, int64_t txn, const uint8_t* key, uint32_t key_len) {
    return put_entry(t, txn, key, key_len, KVT_TOMBSTONE, t->w.clock, NULL, 0);
}

int64_t kvt_put_clocked(
    struct kvt*    t,
    int64_t        txn,
    const uint8_t* key,
    uint32_t       key_len,
    const uint8_t* value,
    uint32_t       value_len,
    uint64_t       clock,
    uint32_t       tombstone) {
    if (tombstone) {
        return put_entry(t, txn, key, key_len, KVT_TOMBSTONE, clock, NULL, 0);
    }
    return put_entry(t, txn, key, key_len, 0, clock, value, value_len);
}

int64_t kvt_commit(struct kvt* t, int64_t txn) {
    if (!t->w.open || txn != KV_WRITER) {
        return KV_E_INVALID;
    }
    t->w.meta.clock = t->w.clock;
    int64_t r = meta_write(t, txn, &t->w.meta);
    if (r == 0) {
        r = root_hash_set(t, txn);
    }
    if (r < 0) {
        kv_abort(t->s, txn);
        t->w.open = 0;
        return r;
    }
    t->w.open = 0;
    return kv_commit(t->s, txn);
}

int64_t kvt_abort(struct kvt* t, int64_t txn) {
    if (!t->w.open || txn != KV_WRITER) {
        return KV_E_INVALID;
    }
    t->w.open = 0;
    return kv_abort(t->s, txn);
}

/* ---- Reading ----------------------------------------------------------------------- */

int64_t kvt_get(
    struct kvt* t, int64_t txn, const uint8_t* key, uint32_t key_len, struct kvt_entry* e) {
    if (key == NULL || key_len == 0 || key_len > KVT_KEY_MAX || e == NULL) {
        return KV_E_INVALID;
    }
    memset(e, 0, sizeof *e);
    const uint8_t* v;
    uint32_t       n = prefixed(t->key, LEAVES, key, key_len);
    int64_t        r = kv_get(t->s, txn, t->key, n, &v);
    if (r < 0) {
        return r;
    }
    if (!leaf_parse(v, (uint32_t)r, e)) {
        return KV_E_CORRUPT;
    }
    return e->tombstone ? KV_E_NOTFOUND : (int64_t)e->value_len;
}

/* c onto the live leaf it is at, or the next (forward) or previous one
 * over tombstones: 0, or KV_E_NOTFOUND with c past the leaves (forward) or
 * at the first entry (backward), or KV_E_CORRUPT. */
static int64_t settle(struct kvt* t, struct kvt_cursor* c, int forward) {
    for (uint64_t steps = 0; steps < STEPS_MAX; steps++) {
        if (c->c.at_end || c->c.key_len < 1 || c->c.key[0] != LEAVES) {
            c->at_end = 1;
            c->key = NULL;
            c->key_len = 0;
            return KV_E_NOTFOUND;
        }
        if (!leaf_parse(c->c.value, c->c.value_len, &c->e)) {
            return KV_E_CORRUPT;
        }
        if (!c->e.tombstone) {
            c->key = ckey(&c->c);
            c->key_len = ckey_len(&c->c);
            c->at_end = 0;
            return 0;
        }
        int64_t r = forward ? kv_next(t->s, &c->c) : kv_prev(t->s, &c->c);
        if (r == KV_E_INVALID) {
            return r;
        }
        if (r != 0 && !forward) {
            return KV_E_NOTFOUND; /* the first entry, a tombstone */
        }
    }
    kv_host_fail("kvt: a walk over leaves that does not end");
}

int64_t kvt_seek(
    struct kvt* t, int64_t txn, struct kvt_cursor* c, const uint8_t* key, uint32_t key_len) {
    if (c == NULL || key_len > KVT_KEY_MAX || (key == NULL && key_len != 0)) {
        return KV_E_INVALID;
    }
    memset(c, 0, sizeof *c);
    uint32_t n = prefixed(t->key2, LEAVES, key, key_len);
    int64_t  r = kv_seek(t->s, txn, &c->c, t->key2, n);
    if (r == KV_E_INVALID) {
        return r;
    }
    return settle(t, c, 1);
}

int64_t kvt_next(struct kvt* t, struct kvt_cursor* c) {
    if (c == NULL) {
        return KV_E_INVALID;
    }
    if (c->at_end) {
        return KV_E_NOTFOUND;
    }
    int64_t r = kv_next(t->s, &c->c);
    if (r == KV_E_INVALID) {
        return r;
    }
    return settle(t, c, 1);
}

int64_t kvt_prev(struct kvt* t, struct kvt_cursor* c) {
    if (c == NULL) {
        return KV_E_INVALID;
    }
    int64_t r;
    if (c->at_end) { /* the last leaf: before the first key of another kind, which the meta entry is
                      */
        uint8_t one = 1;
        (void)kv_seek(t->s, c->c.txn, &c->c, &one, 1);
        r = kv_prev(t->s, &c->c);
        if (r != 0) {
            return r;
        }
        return settle(t, c, 0);
    }
    uint32_t keep = prefixed(t->key2, LEAVES, c->key, c->key_len); /* to come back to */
    r = kv_prev(t->s, &c->c);
    if (r == KV_E_INVALID) {
        return r;
    }
    if (r == 0) {
        r = settle(t, c, 0);
    }
    if (r == KV_E_NOTFOUND) { /* at the first live entry already: back on it */
        int64_t back = kv_seek(t->s, c->c.txn, &c->c, t->key2, keep);
        require(back == 0 && settle(t, c, 1) == 0, "kvt: a cursor's entry is gone");
    }
    return r;
}

/* The top node of the tree txn reads: the entry before the meta entry. 0
 * with *levels the top level, 0 for an empty tree and the zero hash;
 * KV_E_INVALID for a root that is no tree; KV_E_CORRUPT. */
static int64_t top(struct kvt* t, int64_t txn, uint8_t out[SHA256_SIZE], uint32_t* levels) {
    struct kv_cursor c;
    uint8_t          m = KVT_META_KEY;
    int64_t          r = kv_seek(t->s, txn, &c, &m, 1);
    if (r == KV_E_INVALID) {
        return r;
    }
    if (r != 0 || c.key_len != 1 || c.key[0] != KVT_META_KEY) {
        return KV_E_INVALID;
    }
    memset(out, 0, SHA256_SIZE);
    *levels = 0;
    r = kv_prev(t->s, &c);
    if (r == KV_E_NOTFOUND) {
        return 0; /* nothing before the meta entry: an empty tree */
    }
    if (r < 0) {
        return r;
    }
    if (c.key_len != 1 || c.key[0] < 1 || c.key[0] > KVT_LEVELS_MAX || c.value_len != SHA256_SIZE) {
        return KV_E_CORRUPT; /* a leaf with no level above, or a stray key */
    }
    memcpy(out, c.value, SHA256_SIZE);
    *levels = c.key[0];
    return 0;
}

int64_t kvt_root_hash(struct kvt* t, int64_t txn, uint8_t out[SHA256_SIZE]) {
    uint32_t levels;
    return top(t, txn, out, &levels);
}

int64_t kvt_info(struct kvt* t, int64_t txn, struct kvt_info* info) {
    if (info == NULL) {
        return KV_E_INVALID;
    }
    memset(info, 0, sizeof *info);
    int64_t r = meta_read(t, txn, &info->meta);
    if (r < 0) {
        return r;
    }
    return top(t, txn, info->root_hash, &info->levels);
}

/* ---- Diff (docs/kvt.md 4) ------------------------------------------------------- */

/* Whether a cursor is on a node of the frame's level inside its span. */
static int in_span(const struct kvt_diff_frame* f, const struct kv_cursor* c) {
    if (!on_level(c, (uint8_t)f->level)) {
        return 0;
    }
    return f->end.none || ukey_cmp(ckey(c), ckey_len(c), f->end.b, f->end.len) < 0;
}

/* The key of the node after c at the frame's level, or the span's end,
 * into out: the end of c's node's extent. */
static void extent_end(
    struct kvt* t, const struct kvt_diff_frame* f, const struct kv_cursor* c, struct kvt_key* out) {
    struct kv_cursor n = *c;
    if (level_next(t, &n, (uint8_t)f->level)
        && (f->end.none || ukey_cmp(ckey(&n), ckey_len(&n), f->end.b, f->end.len) < 0))
    {
        ukey_set(out, ckey(&n), ckey_len(&n));
        return;
    }
    *out = f->end;
}

static void ukey_min(struct kvt_key* k, const struct kvt_key* other) {
    if (k->none || (!other->none && ukey_cmp(other->b, other->len, k->b, k->len) < 0)) {
        *k = *other;
    }
}

/* A frame for level over the span [from, end) pushed, both cursors sought
 * to from. */
static void diff_push(
    struct kvt*           t,
    struct kvt_diff*      d,
    uint32_t              level,
    const struct kvt_key* from,
    const struct kvt_key* end) {
    require(d->depth <= KVT_LEVELS_MAX, "kvt: a diff deeper than the levels");
    struct kvt_diff_frame* f = &d->st[d->depth++];
    f->level = level;
    f->end = *end;
    f->a_on = level_seek(t, d->txn_a, &f->a, (uint8_t)level, from->b, from->len)
           && in_span(f, &f->a);
    f->b_on = level_seek(t, d->txn_b, &f->b, (uint8_t)level, from->b, from->len)
           && in_span(f, &f->b);
}

int64_t kvt_diff_begin(struct kvt* t, int64_t txn_a, int64_t txn_b, struct kvt_diff* d) {
    struct kvt_info ia;
    struct kvt_info ib;
    if (d == NULL) {
        return KV_E_INVALID;
    }
    memset(d, 0, sizeof *d);
    d->txn_a = txn_a;
    d->txn_b = txn_b;
    int64_t r = kvt_info(t, txn_a, &ia);
    if (r == 0) {
        r = kvt_info(t, txn_b, &ib);
    }
    if (r < 0) {
        return r;
    }
    if (memcmp(ia.meta.hash_key, ib.meta.hash_key, SHA256_SIZE) != 0
        || ia.meta.branch_factor != ib.meta.branch_factor)
    {
        return KV_E_INVALID; /* trees of different keys cannot be compared by hash */
    }
    d->branch_factor = ia.meta.branch_factor;
    if (memcmp(ia.root_hash, ib.root_hash, SHA256_SIZE) == 0) {
        d->done = 1; /* the same entries */
        return 0;
    }
    struct kvt_key from;
    struct kvt_key end;
    ukey_set(&from, NULL, 0);
    ukey_none(&end);
    diff_push(t, d, ia.levels < ib.levels ? ia.levels : ib.levels, &from, &end);
    return 0;
}

/* The leaf at c into e and the difference's key. */
static int64_t diff_take(struct kvt_diff* d, const struct kv_cursor* c, struct kvt_entry* e) {
    if (!leaf_parse(c->value, c->value_len, e)) {
        return KV_E_CORRUPT;
    }
    d->key = ckey(c);
    d->key_len = ckey_len(c);
    return 0;
}

/* One step at the leaves: the next difference out, or both sides advanced
 * past an equal entry. 1 when a difference is out, 0 when not, negative on
 * an error. */
static int64_t diff_leaves(struct kvt* t, struct kvt_diff* d, struct kvt_diff_frame* f) {
    int c =
        f->a_on && f->b_on ? ukey_cmp(ckey(&f->a), ckey_len(&f->a), ckey(&f->b), ckey_len(&f->b))
        : f->a_on          ? -1
                           : 1;
    d->has_a = c <= 0;
    d->has_b = c >= 0;
    int64_t r = 0;
    if (d->has_a) {
        r = diff_take(d, &f->a, &d->a);
    }
    if (r == 0 && d->has_b) {
        r = diff_take(d, &f->b, &d->b);
    }
    if (r < 0) {
        return r;
    }
    int same = d->has_a && d->has_b && memcmp(d->a.hash, d->b.hash, SHA256_SIZE) == 0;
    d->visited += (uint64_t)d->has_a + d->has_b;
    if (d->has_a) {
        f->a_on = level_next(t, &f->a, 0) && in_span(f, &f->a);
    }
    if (d->has_b) {
        f->b_on = level_next(t, &f->b, 0) && in_span(f, &f->b);
    }
    return same ? 0 : 1;
}

/* One step at a branch level: equal nodes of equal extent skipped, else a
 * frame for the level below over the extent at hand. */
static void diff_branches(struct kvt* t, struct kvt_diff* d, struct kvt_diff_frame* f) {
    int c =
        f->a_on && f->b_on ? ukey_cmp(ckey(&f->a), ckey_len(&f->a), ckey(&f->b), ckey_len(&f->b))
        : f->a_on          ? -1
                           : 1;
    struct kvt_key head;
    struct kvt_key end_a;
    struct kvt_key end_b;
    struct kvt_key child_end = f->end;
    d->visited += (uint64_t)(c <= 0) + (c >= 0);
    ukey_set(&head, c <= 0 ? ckey(&f->a) : ckey(&f->b), c <= 0 ? ckey_len(&f->a) : ckey_len(&f->b));
    if (c <= 0) {
        extent_end(t, f, &f->a, &end_a);
        ukey_min(&child_end, &end_a);
    } else {
        ukey_set(
            &end_a, ckey(&f->a), ckey_len(&f->a)); /* a's node starts a chunk b lacks at head */
        if (f->a_on) {
            ukey_min(&child_end, &end_a);
        }
    }
    if (c >= 0) {
        extent_end(t, f, &f->b, &end_b);
        ukey_min(&child_end, &end_b);
    } else {
        ukey_set(&end_b, ckey(&f->b), ckey_len(&f->b));
        if (f->b_on) {
            ukey_min(&child_end, &end_b);
        }
    }
    if (c == 0 && memcmp(node_hash(&f->a), node_hash(&f->b), SHA256_SIZE) == 0
        && end_a.none == end_b.none
        && (end_a.none || ukey_cmp(end_a.b, end_a.len, end_b.b, end_b.len) == 0))
    {
        f->a_on = level_next(t, &f->a, (uint8_t)f->level) && in_span(f, &f->a);
        f->b_on = level_next(t, &f->b, (uint8_t)f->level) && in_span(f, &f->b);
        return; /* the same subtree over the same keys */
    }
    if (c <= 0) {
        f->a_on = level_next(t, &f->a, (uint8_t)f->level) && in_span(f, &f->a);
    }
    if (c >= 0) {
        f->b_on = level_next(t, &f->b, (uint8_t)f->level) && in_span(f, &f->b);
    }
    diff_push(t, d, f->level - 1, &head, &child_end);
}

int64_t kvt_diff_next(struct kvt* t, struct kvt_diff* d) {
    if (d == NULL) {
        return KV_E_INVALID;
    }
    for (uint64_t steps = 0; !d->done && steps < 4 * STEPS_MAX; steps++) {
        if (d->depth == 0) {
            d->done = 1;
            break;
        }
        struct kvt_diff_frame* f = &d->st[d->depth - 1];
        if (!f->a_on && !f->b_on) {
            d->depth--;
            continue;
        }
        if (f->level == 0) {
            int64_t r = diff_leaves(t, d, f);
            if (r != 0) {
                return r < 0 ? r : 0;
            }
            continue;
        }
        diff_branches(t, d, f);
    }
    d->has_a = 0;
    d->has_b = 0;
    d->key = NULL;
    d->key_len = 0;
    return KV_E_NOTFOUND;
}

/* ---- Merge (docs/kvt.md 4) ------------------------------------------------------ */

/* The receive rule (docs/kvt.md 2): the local clock, the remote one and
 * the physical time. KVT_E_CLOCK when the counter cannot. */
static int64_t clock_receive(uint64_t local, uint64_t remote, uint64_t pt_ms, uint64_t* out) {
    if (pt_ms > CLOCK_PT_MAX) {
        pt_ms = CLOCK_PT_MAX;
    }
    uint64_t l = local >> 16;
    uint64_t c = local & 0xFFFF;
    uint64_t ml = remote >> 16;
    uint64_t mc = remote & 0xFFFF;
    uint64_t nl = l > ml ? l : ml;
    if (pt_ms > nl) {
        *out = pt_ms << 16;
        return 0;
    }
    uint64_t nc;
    if (nl == l && nl == ml) {
        nc = (c > mc ? c : mc) + 1;
    } else if (nl == l) {
        nc = c + 1;
    } else {
        nc = mc + 1;
    }
    if (nc > 0xFFFF) {
        return KVT_E_CLOCK;
    }
    *out = (nl << 16) | nc;
    return 0;
}

int64_t kvt_begin_merge(struct kvt* t, uint32_t root, uint64_t now_ms, uint64_t remote_clock) {
    if (t->w.open) {
        return KV_E_BUSY;
    }
    int64_t w = kv_begin_write(t->s, root);
    if (w < 0) {
        return w;
    }
    int64_t r = meta_read(t, w, &t->w.meta);
    if (r == 0) {
        r = clock_receive(t->w.meta.clock, remote_clock, now_ms, &t->w.clock);
    }
    if (r < 0) {
        kv_abort(t->s, w);
        return r;
    }
    t->w.open = 1;
    t->w.root = root;
    return w;
}

int kvt_leaf_check(
    struct kvt*       t,
    const uint8_t     hash_key[SHA256_SIZE],
    const uint8_t*    key,
    uint32_t          key_len,
    const uint8_t*    entry,
    uint32_t          entry_len,
    struct kvt_entry* e) {
    if (key_len == 0 || key_len > KVT_KEY_MAX || !leaf_parse(entry, entry_len, e)) {
        return 0;
    }
    leaf_hash(
        t,
        hash_key,
        key,
        key_len,
        (uint8_t)(e->tombstone ? KVT_TOMBSTONE : 0),
        e->clock,
        e->value,
        e->value_len,
        t->hash2);
    return memcmp(t->hash2, e->hash, SHA256_SIZE) == 0;
}

/* Whether b wins over a: the higher clock, else the higher hash. */
static int wins(const struct kvt_entry* a, const struct kvt_entry* b) {
    if (b->clock != a->clock) {
        return b->clock > a->clock;
    }
    return memcmp(b->hash, a->hash, SHA256_SIZE) > 0;
}

int64_t kvt_merge(
    struct kvt* t, uint32_t dst_root, uint32_t src_root, uint64_t now_ms, struct kvt_diff* d) {
    if (d == NULL || dst_root == src_root) {
        return KV_E_INVALID;
    }
    if (t->w.open) {
        return KV_E_BUSY;
    }
    int64_t rd = kv_begin_read(
        t->s, dst_root); /* dst as committed: what the diff reads while the writer copies */
    if (rd < 0) {
        return rd;
    }
    int64_t rs = kv_begin_read(t->s, src_root);
    if (rs < 0) {
        kv_end_read(t->s, rd);
        return rs;
    }
    struct kvt_meta ms;
    int64_t         w = meta_read(t, rs, &ms);
    if (w == 0) {
        w = kvt_diff_begin(t, rd, rs, d);
    }
    if (w == 0) {
        w = kvt_begin_merge(t, dst_root, now_ms, ms.clock);
    }
    if (w != KV_WRITER) {
        kv_end_read(t->s, rd);
        kv_end_read(t->s, rs);
        return w;
    }
    int64_t applied = 0;
    int64_t r;
    while ((r = kvt_diff_next(t, d)) == 0) {
        if (!d->has_b || (d->has_a && !wins(&d->a, &d->b))) {
            continue; /* dst's stands */
        }
        r = kvt_put_clocked(
            t, w, d->key, d->key_len, d->b.value, d->b.value_len, d->b.clock, d->b.tombstone);
        if (r < 0) {
            break; /* the writer is aborted */
        }
        applied++;
    }
    kv_end_read(t->s, rd);
    kv_end_read(t->s, rs);
    if (r != KV_E_NOTFOUND) {
        if (t->w.open) {
            kvt_abort(t, w);
        }
        return r;
    }
    r = kvt_commit(t, w);
    return r < 0 ? r : applied;
}

/* ---- Verification ------------------------------------------------------------------- */

/* Every entry of the root: its kind by the first byte, a leaf's hash
 * recomputed, a branch node's value 32 bytes. *leaves counted. */
static const char* verify_entries(
    struct kvt* t, int64_t txn, const struct kvt_meta* m, uint64_t* leaves) {
    struct kv_cursor c;
    struct kvt_entry e;
    *leaves = 0;
    int64_t r = kv_seek(t->s, txn, &c, NULL, 0);
    for (uint64_t steps = 0; r == 0 && steps < STEPS_MAX; steps++) {
        uint8_t kind = c.key[0];
        if (kind == LEAVES) {
            if (c.key_len < 2 || !leaf_parse(c.value, c.value_len, &e)) {
                return "a leaf's shape";
            }
            leaf_hash(
                t,
                m->hash_key,
                ckey(&c),
                ckey_len(&c),
                (uint8_t)(e.tombstone ? KVT_TOMBSTONE : 0),
                e.clock,
                e.value,
                e.value_len,
                t->hash);
            if (memcmp(t->hash, e.hash, SHA256_SIZE) != 0) {
                return "a leaf's hash";
            }
            (*leaves)++;
        } else if (kind >= 1 && kind <= KVT_LEVELS_MAX) {
            if (c.value_len != SHA256_SIZE) {
                return "a branch node's size";
            }
        } else if (kind == KVT_META_KEY) {
            if (c.key_len != 1) {
                return "a key under the meta entry's byte";
            }
        } else if (kind != KVT_LOCAL_KEY) {
            return "a key of an unknown kind";
        }
        r = kv_next(t->s, &c);
    }
    return NULL;
}

/* The chunks of level recomputed and compared with the stored parents, one
 * by one; *parents counted. */
static const char* verify_level(
    struct kvt* t, int64_t txn, const struct kvt_meta* m, uint8_t level, uint64_t* parents) {
    struct kv_cursor c;
    const uint8_t*   v;
    *parents = 0;
    int on = level_seek(t, txn, &c, level, NULL, 0);
    int first = 1;
    for (uint64_t steps = 0; on && steps < STEPS_MAX; steps++) {
        ukey_set(&t->chead, ckey(&c), ckey_len(&c));
        chunk_begin(t, m->hash_key, (uint8_t)(level + 1));
        sha256_update(&t->h, node_hash(&c), SHA256_SIZE);
        on = level_next(t, &c, level);
        for (uint64_t k = 0; on && !boundary(m->branch_factor, node_hash(&c)[0]) && k < STEPS_MAX;
             k++)
        {
            sha256_update(&t->h, node_hash(&c), SHA256_SIZE);
            on = level_next(t, &c, level);
        }
        sha256_final(&t->h, t->hash);
        uint32_t n = first ? prefixed(t->key, (uint8_t)(level + 1), NULL, 0)
                           : prefixed(t->key, (uint8_t)(level + 1), t->chead.b, t->chead.len);
        int64_t  r = kv_get(t->s, txn, t->key, n, &v);
        if (r != SHA256_SIZE || memcmp(v, t->hash, SHA256_SIZE) != 0) {
            return first ? "the anchor's hash" : "a parent's hash";
        }
        (*parents)++;
        first = 0;
        if (on) { /* back on the head the inner loop stopped at */
            require(level_seek(t, txn, &c, level, ckey(&c), ckey_len(&c)), "kvt: a head is gone");
        }
    }
    return NULL;
}

int64_t kvt_verify(struct kvt* t, uint32_t root) {
    struct kvt_meta m;
    uint64_t        leaves;
    uint64_t        parents;
    t->reason = NULL;
    int64_t txn = kv_begin_read(t->s, root);
    if (txn < 0) {
        return txn;
    }
    int64_t r = meta_read(t, txn, &m);
    if (r < 0) {
        kv_end_read(t->s, txn);
        t->reason = r == KV_E_CORRUPT ? "the meta entry" : NULL;
        return r;
    }
    const char* why = verify_entries(t, txn, &m, &leaves);
    uint8_t     level = 0;
    if (why == NULL && leaves == 0 && level_count(t, txn, 1, 1) != 0) {
        why = "a level above no leaves";
    }
    for (; why == NULL && leaves != 0 && level < KVT_LEVELS_MAX; level++) {
        why = verify_level(t, txn, &m, level, &parents);
        if (why != NULL) {
            break;
        }
        if (level_count(t, txn, (uint8_t)(level + 1), 2) != (parents < 2 ? (uint32_t)parents : 2)
            || (parents >= 2 && level_count(t, txn, (uint8_t)(level + 1), ~0u) != parents))
        {
            why = "a parent without a chunk";
            break;
        }
        if (parents == 1) { /* the root */
            if (level_count(t, txn, (uint8_t)(level + 2), 1) != 0) {
                why = "a level above the root";
            }
            break;
        }
    }
    if (why == NULL && leaves != 0 && level >= KVT_LEVELS_MAX) {
        why = "a tree deeper than KVT_LEVELS_MAX";
    }
    if (why
        == NULL) { /* the root entry: the flag, and the tree's root hash (docs/snapshots.md 3) */
        uint8_t  h[SHA256_SIZE];
        uint32_t levels;
        uint32_t flags = 0;
        uint8_t  entry[SHA256_SIZE];
        if (top(t, txn, h, &levels) < 0 || kv_root_hash(t->s->base, root, &flags, entry) < 0) {
            why = "the root entry";
        } else if ((flags & KV_ROOT_TREE) == 0) {
            why = "the root entry says no tree";
        } else if (memcmp(entry, h, SHA256_SIZE) != 0) {
            why = "the root entry's hash is not the tree's";
        }
    }
    kv_end_read(t->s, txn);
    t->reason = why;
    return why == NULL ? 0 : KV_E_CORRUPT;
}
