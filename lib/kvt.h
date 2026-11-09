/* lib/kvt.h: the tree over the key-value store (docs/kvt.md): a root of a
 * store whose entries carry a clock and a hash, with a Merkle tree above
 * them whose shape is a function of the entries alone, so that two roots
 * with the same entries are byte-identical, differ in work proportional
 * to the difference, and merge by record, the last writer winning by
 * clock. A layer over lib/kv.h: the pages, transactions, roots and
 * compaction are the store's. The format is docs/store.md, "The tree".
 * Freestanding, no I/O; the embedder owns the struct kvt and gives the
 * time. Tier A. */
#ifndef LIB_KVT_H
#define LIB_KVT_H

#include "lib/kv.h"
#include "lib/sha256.h"

#define KVT_KEY_MAX   510 /* KV_KEY_MAX less the prefix byte */
#define KVT_HEADER    41  /* hash, flags, clock */
#define KVT_VALUE_MAX (KV_VALUE_MAX - KVT_HEADER)
/* At a branch factor of 2 a tree of 2^32 leaves; a store holds far fewer
 * entries. The key byte allows 127; kvt_verify refuses deeper. */
#define KVT_LEVELS_MAX 32
/* The default: a tree of a million entries is four levels, a chunk's hash
 * 1 KiB. */
#define KVT_BRANCH_FACTOR 32
/* 2026-01-01T00:00:00 UTC in milliseconds since 1970: the clocks' epoch. */
#define KVT_EPOCH_MS 1767225600000ull

#define KVT_TOMBSTONE 0x1  /* the leaf's flag: a deletion */
#define KVT_META_KEY  0x80 /* the tree's meta entry: one byte */
#define KVT_LOCAL_KEY 0x81 /* reserved: entries outside the tree (K3) */

#define KVT_E_CLOCK (-72) /* the clock's counter has no successor this millisecond */

/* An entry as read: the value in the mapping, its clock, whether it is a
 * tombstone (then value is NULL and the length 0), and its hash. */
struct kvt_entry {
    const uint8_t* value;
    const uint8_t* hash; /* 32 bytes */
    uint32_t       value_len;
    uint32_t       tombstone;
    uint64_t       clock;
};

/* The tree's meta entry, parsed. */
struct kvt_meta {
    uint64_t clock;
    uint64_t replica_id;
    uint8_t  branch_factor;
    uint8_t  hash_key[SHA256_SIZE];
};

struct kvt_info {
    struct kvt_meta meta;
    uint8_t         root_hash[SHA256_SIZE]; /* zero for an empty tree */
    uint32_t        levels;                 /* 0 for an empty tree */
};

/* A cursor over the live entries, by user key, tombstones skipped. */
struct kvt_cursor {
    struct kv_cursor c;
    struct kvt_entry e;
    const uint8_t*   key;
    uint32_t         key_len;
    uint32_t         at_end;
};

/* A user key, copied: the re-chunk's bounds. */
struct kvt_key {
    uint32_t len;
    uint32_t none; /* no bound at all */
    uint8_t  b[KVT_KEY_MAX];
};

struct kvt_writer {
    uint32_t        open;
    uint32_t        root;
    uint64_t        clock; /* the transaction's */
    struct kvt_meta meta;
};

/* The embedder's. s is the store; the rest is the layer's. */
struct kvt {
    struct kv*        s;
    const char*       reason; /* what the last kvt_verify found */
    struct kvt_writer w;
    struct sha256     h;
    uint8_t           key[KV_KEY_MAX];   /* a prefixed key */
    uint8_t           key2[KV_KEY_MAX];  /* a second one */
    uint8_t           head[KVT_HEADER];  /* a leaf header being written */
    uint8_t           hash[SHA256_SIZE]; /* a hash being computed */
    uint8_t           hash2[SHA256_SIZE];
    uint8_t           meta_bytes[64];
    struct kvt_key    lo, hi;                   /* the keys changed at the level being re-chunked */
    struct kvt_key    nlo, nhi;                 /* and at the level above */
    struct kvt_key    start, end, chead, cnext; /* the window and the chunk at hand */
};

/* The walk of a diff between two trees (docs/kvt.md 4): a frame per level
 * of the span at hand, two cursors each. */
struct kvt_diff_frame {
    struct kv_cursor a;
    struct kv_cursor b;
    struct kvt_key   end;   /* the span's end, exclusive; none for the level's end */
    uint32_t         level; /* the nodes the cursors are on */
    uint32_t         a_on;  /* a is on a node inside the span */
    uint32_t         b_on;
};

/* The differences between the trees two transactions read, one at a time
 * through kvt_diff_next: the key, A's entry when it has one, B's. */
struct kvt_diff {
    int64_t               txn_a;
    int64_t               txn_b;
    uint32_t              depth; /* frames in use; 0 when done */
    uint32_t              done;
    uint8_t               branch_factor;
    uint64_t              visited; /* nodes looked at, both sides: the walk's work */
    const uint8_t*        key;     /* the difference at hand, into the mappings */
    uint32_t              key_len;
    uint32_t              has_a;
    uint32_t              has_b;
    struct kvt_entry      a;
    struct kvt_entry      b;
    struct kvt_diff_frame st[KVT_LEVELS_MAX + 1];
};

void kvt_attach(struct kvt* t, struct kv* s);
/* Milliseconds since the Garden epoch from a wall clock in nanoseconds
 * since 1970, 0 before the epoch. */
uint64_t kvt_now_ms(uint64_t unix_ns);

/* An empty root becomes a tree, in a transaction of its own: 0, or
 * KV_E_INVALID (entries, or a tree already, or a branch factor outside 2
 * to 128), KV_E_BUSY while the writer is open, the store's errors. */
int64_t kvt_init(
    struct kvt*   t,
    uint32_t      root,
    const uint8_t hash_key[SHA256_SIZE],
    uint64_t      replica_id,
    uint8_t       branch_factor);
/* The meta fields and the root hash of the tree txn reads: 0, or
 * KV_E_INVALID for a root that is not a tree. */
int64_t kvt_info(struct kvt* t, int64_t txn, struct kvt_info* info);

/* The one write transaction on a tree root: KV_WRITER, with the clock
 * advanced from now_ms, or KV_E_BUSY, KV_E_INVALID (not a tree),
 * KVT_E_CLOCK (the writer then not open). */
int64_t kvt_begin_write(struct kvt* t, uint32_t root, uint64_t now_ms);
/* The entry with the transaction's clock, and the tree re-chunked: 0, or
 * KV_E_INVALID, KV_E_FULL. */
int64_t kvt_put(
    struct kvt*    t,
    int64_t        txn,
    const uint8_t* key,
    uint32_t       key_len,
    const uint8_t* value,
    uint32_t       value_len);
/* A tombstone, whether or not the key was there: 0, or KV_E_INVALID,
 * KV_E_FULL. */
int64_t kvt_del(struct kvt* t, int64_t txn, const uint8_t* key, uint32_t key_len);
/* An entry with a clock of its own: a merge's, and a rebuild's in the
 * test. tombstone nonzero writes a tombstone and ignores the value. */
int64_t kvt_put_clocked(
    struct kvt*    t,
    int64_t        txn,
    const uint8_t* key,
    uint32_t       key_len,
    const uint8_t* value,
    uint32_t       value_len,
    uint64_t       clock,
    uint32_t       tombstone);
/* The meta entry with the transaction's clock, then the store's commit:
 * the transaction's number. */
int64_t kvt_commit(struct kvt* t, int64_t txn);
int64_t kvt_abort(struct kvt* t, int64_t txn);

/* The entry at key in the tree txn reads: its length, or KV_E_NOTFOUND for
 * a key absent or deleted, e->tombstone and e->clock saying which. */
int64_t kvt_get(
    struct kvt* t, int64_t txn, const uint8_t* key, uint32_t key_len, struct kvt_entry* e);
/* The first live entry at or after key (key_len 0: the first): 0, or
 * KV_E_NOTFOUND past the end. */
int64_t kvt_seek(
    struct kvt* t, int64_t txn, struct kvt_cursor* c, const uint8_t* key, uint32_t key_len);
int64_t kvt_next(struct kvt* t, struct kvt_cursor* c);
int64_t kvt_prev(struct kvt* t, struct kvt_cursor* c);
/* The top node's hash, zero for an empty tree. */
int64_t kvt_root_hash(struct kvt* t, int64_t txn, uint8_t out[SHA256_SIZE]);
/* Every leaf's hash and every level's parents recomputed and compared, the
 * meta entry's fields in range, no key of another kind: 0, or KV_E_CORRUPT
 * with the reason in t->reason, KV_E_INVALID for a root that is not a
 * tree. Opens a reader of its own. */
int64_t kvt_verify(struct kvt* t, uint32_t root);

/* The writer on a tree root for a merge or a pull (docs/kvt.md 4, docs/kvts.md
 * 3): the clock advanced by the receive rule over remote_clock and now_ms.
 * KV_WRITER, or KV_E_BUSY, KV_E_INVALID (not a tree), KVT_E_CLOCK. */
int64_t kvt_begin_merge(struct kvt* t, uint32_t root, uint64_t now_ms, uint64_t remote_clock);
/* A leaf's stored value as a peer sent it, for key: parsed into e and its
 * hash recomputed under hash_key. 1 when it is whole and the hash agrees,
 * 0 otherwise. */
int kvt_leaf_check(
    struct kvt*       t,
    const uint8_t     hash_key[SHA256_SIZE],
    const uint8_t*    key,
    uint32_t          key_len,
    const uint8_t*    entry,
    uint32_t          entry_len,
    struct kvt_entry* e);

/* ---- Diff and merge (docs/kvt.md 4) --------------------------------------- */

/* The differences between the trees txn_a and txn_b read, in key order:
 * 0, or KV_E_INVALID when either is no tree or the two do not share the
 * hash key and branch factor. Then kvt_diff_next: 0 with d->key, d->a
 * (when d->has_a) and d->b (when d->has_b), tombstones included, valid
 * until the next call; KV_E_NOTFOUND at the end. The walk skips every
 * span whose nodes have equal hashes on both sides and the same extent. */
int64_t kvt_diff_begin(struct kvt* t, int64_t txn_a, int64_t txn_b, struct kvt_diff* d);
int64_t kvt_diff_next(struct kvt* t, struct kvt_diff* d);
/* src merged into dst, one transaction on dst: for every difference the
 * entry with the higher clock wins, an entry over none, the higher hash at
 * equal clocks; a winner from src is written into dst with its own clock;
 * dst's clock advances by the receive rule over src's. The count of
 * entries applied, or KV_E_BUSY, KV_E_INVALID, KVT_E_CLOCK, the store's
 * errors. d is the walk's state, the caller's. */
int64_t kvt_merge(
    struct kvt* t, uint32_t dst_root, uint32_t src_root, uint64_t now_ms, struct kvt_diff* d);

#endif /* LIB_KVT_H */
