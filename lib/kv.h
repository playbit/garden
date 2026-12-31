/* lib/kv.h: the key-value store, an ordered map of byte keys to byte values
 * as a copy-on-write B+tree of 4 KiB pages in one space (docs/kv.md; the
 * pages are docs/store.md, "The key-value store"). Freestanding and without
 * I/O: the embedder maps the blocks and owns the struct kv. In a cell the
 * mapping is a space and the embedder is cell/kv.c; on the Mac the mapping
 * is a buffer and the embedder is lib/test/kv_test.c, whose model test
 * `gmake test-host` runs. The embedder defines kv_host_grow, kv_host_discard and kv_host_fail.
 * Every table here is fixed, nothing allocates, every loop is bounded by a
 * constant below, and no function recurses. Tier A: what stands between an
 * app and its data. */
#ifndef LIB_KV_H
#define LIB_KV_H

#include <stdint.h>

/* The page: LMDB's and the smallest host page; 512 to a block; two entries
 * of the largest key and inline value fit a leaf. */
#define KV_PAGE_SIZE       4096
#define KV_PAGES_PER_BLOCK 512
#define KV_BLOCK_SIZE                                                           \
    (KV_PAGE_SIZE * KV_PAGES_PER_BLOCK) /* SYS_BLOCK_SIZE, checked in cell/kv.c \
                                         */
/* The largest store, 512 MiB: a store, a heap and a photo fit the 1 GiB
 * block pool together, since a store is mapped eagerly; 131,072 pages, so a
 * page number is a uint32_t; the free bitmap is 256 bits. */
#define KV_BLOCKS_MAX 256
#define KV_PAGES_MAX  (KV_BLOCKS_MAX * KV_PAGES_PER_BLOCK)
/* LMDB's and kvdb's limit, so that K2's encoding fits unchanged, and two
 * maximal entries fit a leaf. */
#define KV_KEY_MAX 511
/* With KV_KEY_MAX, two entries fit a leaf, so a leaf is never underfull by
 * construction (lib/kv.c, "nodes"). */
#define KV_INLINE_MAX 1024
/* An overflow run of 257 pages at most; anything bigger is a space. */
#define KV_VALUE_MAX 1048576
/* The main root and a handful of forks: a 768-byte table in the meta page. */
#define KV_ROOTS_MAX 16
#define KV_ROOT_TREE 1u /* a root entry's flag: the root is a tree, its hash in the entry */
/* One per coroutine stack (cell_stack_count, docs/stacks.md). */
#define KV_READERS_MAX 64
/* A stack of (root, frontier) pairs per write transaction. */
#define KV_SAVEPOINTS_MAX 8
/* Cursors and the walks are arrays of this size. A tree of puts alone has
 * at most 11 levels over 131,072 pages, a split leaving three branch nodes
 * or more in each half; deletes may leave a branch with one child, and
 * then nothing shown bounds the depth below this. A put that would add a
 * level past it fails with KV_E_FULL (docs/kv.md 2). */
#define KV_DEPTH_MAX 12

/* The transaction handle of the one writer; readers are 0 to
 * KV_READERS_MAX - 1. */
#define KV_WRITER KV_READERS_MAX

/* Errors: negative, distinct from SYS_E_* (cell/sys.h). */
#define KV_E_INVALID (-65)  /* a key of 0 or over KV_KEY_MAX bytes, a value over  */
                            /* KV_VALUE_MAX, a root or transaction that does not  */
                            /* exist, a stale cursor, dropping root 0             */
#define KV_E_NOTFOUND (-66) /* no entry with that key; a cursor past the end      */
#define KV_E_FULL     (-67) /* the store at its capacity, or the readers, roots   */
                            /* or savepoints all in use                           */
#define KV_E_BUSY     (-68) /* a writer exists; a transaction is open at compact  */
#define KV_E_READONLY (-69) /* a write on a mapping without WRITE                 */
#define KV_E_FORMAT   (-70) /* the meta page at open is not a store's            */
#define KV_E_CORRUPT  (-71) /* kv_verify found a page or the meta wrong          */

/* A position in a tree: the path from the root, the slot taken at each
 * level, and the entry there. Made by kv_seek, moved by kv_next and
 * kv_prev; key and value point into the mapping and are valid as long as
 * the entry they came from is (docs/kv.md 3). A write through the writer
 * makes every cursor of the writer's stale: kv_seek again. */
struct kv_cursor {
    uint32_t       page[KV_DEPTH_MAX];
    uint16_t       index[KV_DEPTH_MAX];
    uint32_t       depth;  /* levels in the path; 0 for an empty tree */
    uint32_t       at_end; /* past the last entry: no key, no value */
    int64_t        txn;
    uint64_t       gen; /* the writer's write count at the seek */
    const uint8_t* key;
    const uint8_t* value;
    uint32_t       key_len;
    uint32_t       value_len;
};

struct kv_stat {
    uint32_t blocks;      /* in the mapping */
    uint32_t free_blocks; /* marked free in the meta page */
    uint32_t frontier;    /* the committed one */
    uint32_t roots;       /* entries in use */
    uint64_t txn;
    uint64_t last_write; /* newest live root transaction, unchanged by compaction */
};

/* The allocator's state: the next page, the free bitmap, one bit per
 * block, and the blocks taken since the owner's in-place bound was set,
 * which with the bound say which pages a transaction may write in place
 * (docs/kv.md 1). The writer and the compaction each work on a copy and
 * the commit writes the first two to the meta page. */
struct kv_alloc {
    uint32_t frontier;
    uint64_t free[KV_BLOCKS_MAX / 64];
    uint64_t owned[KV_BLOCKS_MAX / 64];
};

struct kv_savepoint {
    uint32_t page;   /* the in-progress root */
    uint32_t blocks; /* the mapping's size: blocks grown after are free again at a rollback */
    struct kv_alloc alloc;
};

struct kv_writer {
    uint32_t open;
    uint32_t root;  /* the entry it writes */
    uint32_t page;  /* the in-progress root page */
    uint32_t start; /* the frontier at begin */
    uint32_t bound; /* the frontier when alloc.owned was last cleared: at begin, a  */
                    /* savepoint or a rollback. Pages at or past it in its block and */
                    /* every page of a block in alloc.owned are written in place.    */
    uint32_t            savepoints_n;
    uint32_t            tree;     /* kv_set_root_hash was called: the entry gets the flag */
    uint8_t             hash[32]; /* and this, at the commit */
    uint64_t            gen;      /* writes so far */
    struct kv_alloc     alloc;
    struct kv_savepoint savepoints[KV_SAVEPOINTS_MAX];
};

struct kv_reader {
    uint32_t used;
    uint32_t page; /* the pinned root page */
};

/* The embedder's, static. base is the mapping of blocks blocks, which may
 * grow to capacity blocks through kv_host_grow; host is the embedder's
 * word (the space handle in a cell). The rest is the library's. */
struct kv {
    uint8_t*    base;
    uint32_t    blocks;
    uint32_t    capacity;
    uint32_t    writable;
    uint32_t    readers_open;
    int64_t     host;
    const char* reason;                    /* what the last kv_verify found, NULL for nothing */
    int64_t (*prepare)(const void* block); /* optional admission before metadata and data writes */
    struct kv_reader readers[KV_READERS_MAX];
    struct kv_writer writer;
    uint32_t         move[KV_PAGES_MAX];           /* compaction: old page to new */
    uint64_t         visited[KV_PAGES_MAX / 64];   /* verification: a page reached */
    _Alignas(8) uint8_t scratch[KV_PAGE_SIZE];     /* a page rebuilt before it is copied back */
    _Alignas(8) uint8_t pending[KV_PAGE_SIZE / 2]; /* the node being inserted */
    _Alignas(8) uint8_t sep[KV_KEY_MAX + 1];       /* a split's separator for the parent */
    uint32_t sep_len;
    uint64_t first; /* a branch's first node with the empty key, 8 bytes */
};

/* ---- The embedder's functions --------------------------------------- */

/* Makes block s->blocks of the mapping available at s->base + s->blocks *
 * KV_BLOCK_SIZE: 0, or a negative error passed through to the writer.
 * Called only while s->blocks < s->capacity. */
int64_t kv_host_grow(struct kv* s);
/* Discard the whole free blocks above block zero as one working change.
 * A refusal leaves all the named blocks intact. */
int64_t kv_host_discard(struct kv* s, const uint64_t free_blocks[KV_BLOCKS_MAX / 64]);
/* A broken invariant inside the library: does not return. */
_Noreturn void kv_host_fail(const char* what);

/* ---- The store ---------------------------------------------------------- */

/* Opens the store in the mapping of blocks blocks at base, which may grow
 * to capacity (at most KV_BLOCKS_MAX). A meta page of zeros is a new store
 * and is formatted when writable, KV_E_READONLY otherwise; a meta page that
 * is not a store's is KV_E_FORMAT. Blocks the mapping has beyond the meta
 * page's count are free. 0 on success. */
int64_t kv_open(
    struct kv* s, void* base, uint32_t blocks, uint32_t capacity, uint32_t writable, int64_t host);
void kv_stat(const struct kv* s, struct kv_stat* st);
/* Walks every committed root and checks the meta page (docs/kv.md 2,
 * "Verification"): 0, or KV_E_CORRUPT with the reason in s->reason. */
int64_t kv_verify(struct kv* s);

/* ---- Reading -------------------------------------------------------------- */

/* A read transaction on root: its handle, 0 to KV_READERS_MAX - 1, or
 * KV_E_FULL, or KV_E_INVALID for a root not in use. */
int64_t kv_begin_read(struct kv* s, uint32_t root);
int64_t kv_end_read(struct kv* s, int64_t txn);
/* The value of key in transaction txn (a reader's or KV_WRITER): its
 * length, *value pointing into the mapping, valid until the transaction
 * ends or, for the writer, its next write; KV_E_NOTFOUND. */
int64_t kv_get(
    struct kv* s, int64_t txn, const uint8_t* key, uint32_t key_len, const uint8_t** value);
/* Positions c at the first entry whose key is at least key (key_len 0: the
 * first entry): 0, or KV_E_NOTFOUND with c past the end. */
int64_t kv_seek(
    struct kv* s, int64_t txn, struct kv_cursor* c, const uint8_t* key, uint32_t key_len);
/* The next entry: 0, or KV_E_NOTFOUND with c past the end. */
int64_t kv_next(struct kv* s, struct kv_cursor* c);
/* The previous entry, the last from past the end: 0, or KV_E_NOTFOUND at the
 * first entry, where c stays. */
int64_t kv_prev(struct kv* s, struct kv_cursor* c);

/* ---- Writing -------------------------------------------------------------- */

/* The one write transaction, on root: KV_WRITER, or KV_E_BUSY, KV_E_READONLY,
 * KV_E_INVALID or the embedder's refusal to prepare block zero. */
int64_t kv_begin_write(struct kv* s, uint32_t root);
/* Puts or replaces the entry: 0, or KV_E_INVALID, KV_E_FULL before anything
 * changed: the store at its capacity, or a tree of KV_DEPTH_MAX levels the
 * put could deepen. kv_put2's value is two parts, head then value, together at most
 * KV_VALUE_MAX: the tree's leaf (docs/kvt.md 5) without a buffer to join
 * them. */
int64_t kv_put(
    struct kv*     s,
    int64_t        txn,
    const uint8_t* key,
    uint32_t       key_len,
    const uint8_t* value,
    uint32_t       value_len);
int64_t kv_put2(
    struct kv*     s,
    int64_t        txn,
    const uint8_t* key,
    uint32_t       key_len,
    const uint8_t* head,
    uint32_t       head_len,
    const uint8_t* value,
    uint32_t       value_len);
/* Removes the entry: 0, KV_E_NOTFOUND, or KV_E_FULL before anything changed. */
int64_t kv_del(struct kv* s, int64_t txn, const uint8_t* key, uint32_t key_len);
/* The transaction into the meta page: its number. Durable at the space's
 * COMMIT, the embedder's business. */
int64_t kv_commit(struct kv* s, int64_t txn);
/* Discards the transaction: 0. */
int64_t kv_abort(struct kv* s, int64_t txn);
/* A savepoint inside the write transaction: its number, 0 to
 * KV_SAVEPOINTS_MAX - 1, or KV_E_FULL. Pages written before it are copied,
 * not changed, after it. */
int64_t kv_savepoint(struct kv* s, int64_t txn);
/* The transaction back to savepoint: what was written since is discarded,
 * savepoints taken since are gone, this one stays. 0 or KV_E_INVALID. */
int64_t kv_rollback(struct kv* s, int64_t txn, int64_t savepoint);

/* ---- Roots (docs/kv.md 3) ------------------------------------------------- */

/* Each root change can also return the embedder's refusal to prepare block zero. */
/* A new root with the committed tree of root from, sharing every page: its
 * number, or KV_E_FULL, KV_E_INVALID, KV_E_READONLY. */
int64_t kv_fork(struct kv* s, uint32_t from);
/* Root dst's tree becomes src's committed tree: 0, or KV_E_BUSY while the
 * writer is on dst, KV_E_INVALID, KV_E_READONLY. */
int64_t kv_root_set(struct kv* s, uint32_t dst, uint32_t src);
/* Root root, not 0, goes out of use: 0, or KV_E_BUSY while the writer is on
 * it, KV_E_INVALID, KV_E_READONLY. Its pages are garbage until a
 * compaction unless another root reaches them. */
int64_t kv_root_drop(struct kv* s, uint32_t root);

/* Read one fixed-size inline value from plain root 0. The callback gives a
 * block and returns the block count of what it reads: a snapshot, or the
 * writer's own mapping. The meta page and the pages it reaches must not
 * change until this returns. A result pointer lasts until the next callback. */
typedef int64_t (*kv_read_block_fn)(void* context, uint32_t block, uint8_t** data);
int64_t kv_get_inline_snapshot(
    kv_read_block_fn read,
    void*            context,
    const uint8_t*   key,
    uint32_t         key_size,
    void*            out,
    uint32_t         size);

/* ---- The root hash (docs/snapshots.md 3) --------------------------------- */

/* The writer's root is a tree whose root hash is hash: both go into the
 * root entry at the commit, and stay with the root through forks and root
 * sets until a drop. 0, or KV_E_INVALID without the writer. */
int64_t kv_set_root_hash(struct kv* s, int64_t txn, const uint8_t hash[32]);
/* From the bytes of a meta page, without a store open: root's flags
 * (KV_ROOT_TREE or 0) and its hash. KV_E_FORMAT when the page is not a
 * store's, KV_E_INVALID for a root out of range or not in use. */
int64_t kv_root_hash(const uint8_t* page, uint32_t root, uint32_t* flags, uint8_t hash[32]);

/* ---- Compaction (docs/kv.md 4) -------------------------------------------- */

/* Every root's tree copied to fresh pages past the frontier, every other
 * reusable block cleared (except page zero) and marked free: the transaction's
 * number. KV_E_READONLY on a read-only mapping, KV_E_BUSY with a reader or
 * the writer open, KV_E_FULL when the live copies or their discards cannot
 * fit, or the embedder's negative error on refusal. The old roots remain
 * readable. Blocks grown during the attempt become free for later writes.
 * The embedder commits the relocated roots and cleared blocks together. */
int64_t kv_compact(struct kv* s);

#endif /* LIB_KV_H */
