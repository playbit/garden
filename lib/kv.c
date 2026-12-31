/* lib/kv.c: the key-value store (lib/kv.h, docs/kv.md). A copy-on-write
 * B+tree: every page a write transaction changes is copied to a fresh page
 * at the frontier first, unless the transaction allocated it itself since
 * its last bound (page_owned), so a committed page never changes and a
 * root is a snapshot. Pages are
 * allocated in a line, within the frontier's block and then from the
 * lowest free block or a grown one, so an operation's pages are in one or
 * two blocks. The format is docs/store.md, "The key-value store". */
#include "lib/kv.h"

#include <stddef.h>

void* memcpy(void* restrict dst, const void* restrict src, size_t n);
void* memset(void* dst, int c, size_t n);
int   memcmp(const void* a, const void* b, size_t n);

/* ---- The format --------------------------------------------------------- */

#define META_MAGIC   0x5453564B4E445247ull /* "GRDNKVST" read little-endian */
#define META_VERSION 2

#define PAGE_BRANCH   1
#define PAGE_LEAF     2
#define PAGE_OVERFLOW 3

#define HEADER_SIZE   16
#define NODE_HEADER   8
#define LEAF_OVERFLOW 0x1 /* the leaf node's value is a run */

/* The most nodes a page holds: the smallest node is 8 bytes and its slot 2. */
#define NODES_MAX ((KV_PAGE_SIZE - HEADER_SIZE) / (NODE_HEADER + 2))
/* The pages of the longest run: KV_VALUE_MAX after the first page's header. */
#define RUN_PAGES_MAX ((KV_VALUE_MAX + HEADER_SIZE + KV_PAGE_SIZE - 1) / KV_PAGE_SIZE)
/* The pages an operation may need: two per level, a new root and a run,
 * less than a block, so the rest of the frontier's block plus one more
 * block always suffices (docs/kv.md 3). */
#define NEED_MAX (2 * KV_DEPTH_MAX + 1 + RUN_PAGES_MAX)
/* A page with fewer bytes of nodes after a delete merges with a neighbor. */
#define UNDERFULL (KV_PAGE_SIZE / 4)

struct root_entry {
    uint32_t page;
    uint32_t flags; /* KV_ROOT_TREE, or 0 */
    uint64_t txn;
    uint8_t  hash[32]; /* the tree's root hash with KV_ROOT_TREE, else zero */
};

struct meta {
    uint64_t          magic;
    uint64_t          version;
    uint64_t          txn;
    uint32_t          frontier;
    uint32_t          blocks;
    uint64_t          free[KV_BLOCKS_MAX / 64];
    struct root_entry roots[KV_ROOTS_MAX];
    uint8_t           zero[KV_PAGE_SIZE - 832];
};

struct header {
    uint8_t  kind;
    uint8_t  flags;
    uint16_t count;
    uint16_t lower;
    uint16_t upper;
    uint64_t zero;
};

struct branch_node { /* then the key */
    uint16_t key_len;
    uint16_t zero;
    uint32_t child;
};

struct leaf_node { /* then the key, then the value or the run's first page */
    uint16_t key_len;
    uint16_t flags;
    uint32_t val_len;
};

_Static_assert(sizeof(struct meta) == KV_PAGE_SIZE, "the meta page is one page");
_Static_assert(offsetof(struct meta, free) == 32, "the free bitmap is at 32");
_Static_assert(offsetof(struct meta, roots) == 64, "the roots are at 64");
_Static_assert(sizeof(struct root_entry) == 48, "a root entry is 48 bytes");
_Static_assert(offsetof(struct meta, zero) == 832, "the roots end at 832");
_Static_assert(sizeof(struct header) == HEADER_SIZE, "a page header is 16 bytes");
_Static_assert(sizeof(struct branch_node) == NODE_HEADER, "a node header is 8 bytes");
_Static_assert(sizeof(struct leaf_node) == NODE_HEADER, "a node header is 8 bytes");
_Static_assert(KV_BLOCK_SIZE == 0x200000, "a block is 2 MiB, SYS_BLOCK_SIZE");
_Static_assert(RUN_PAGES_MAX == 257, "the longest run is 257 pages");
_Static_assert(NEED_MAX < KV_PAGES_PER_BLOCK, "an operation needs less than a block");
_Static_assert(
    HEADER_SIZE + 2 * (2 + NODE_HEADER + KV_KEY_MAX + KV_INLINE_MAX + 7) <= KV_PAGE_SIZE,
    "two entries of the largest key and inline value fit a leaf");
_Static_assert(
    2 * (NODE_HEADER + KV_KEY_MAX + 7) <= KV_PAGE_SIZE / 2, "two branch nodes in the pending area");
_Static_assert(
    NODE_HEADER + KV_KEY_MAX + KV_INLINE_MAX + 7 <= KV_PAGE_SIZE / 2,
    "a leaf node in the pending area");

static void require(int ok, const char* what) {
    if (!ok) {
        kv_host_fail(what);
    }
}

/* ---- Pages and nodes ------------------------------------------------------ */

static struct meta* meta_of(const struct kv* s) {
    return (struct meta*)s->base;
}

static uint8_t* page_at(const struct kv* s, uint32_t page) {
    require(page != 0 && page < s->blocks * KV_PAGES_PER_BLOCK, "kv: a page outside the mapping");
    return s->base + (uint64_t)page * KV_PAGE_SIZE;
}

static struct header* header_of(uint8_t* page) {
    return (struct header*)page;
}

static uint16_t* slots_of(uint8_t* page) {
    return (uint16_t*)(page + HEADER_SIZE);
}

static uint8_t* node_at(uint8_t* page, uint32_t i) {
    return page + slots_of(page)[i];
}

static uint32_t round8(uint32_t n) {
    return (n + 7) & ~(uint32_t)7;
}

static uint32_t load_u32(const uint8_t* p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return v;
}

static void store_u32(uint8_t* p, uint32_t v) {
    memcpy(p, &v, 4);
}

static uint32_t node_key_len(const uint8_t* n) {
    return ((const struct branch_node*)n)->key_len; /* the same offset in both kinds */
}

static const uint8_t* node_key(const uint8_t* n) {
    return n + NODE_HEADER;
}

static uint32_t branch_child(const uint8_t* n) {
    return ((const struct branch_node*)n)->child;
}

static void branch_set_child(uint8_t* n, uint32_t child) {
    ((struct branch_node*)n)->child = child;
}

static uint32_t node_size(uint8_t kind, const uint8_t* n) {
    uint32_t key_len = node_key_len(n);
    if (kind == PAGE_BRANCH) {
        return round8(NODE_HEADER + key_len);
    }
    const struct leaf_node* l = (const struct leaf_node*)n;
    return round8(NODE_HEADER + key_len + ((l->flags & LEAF_OVERFLOW) ? 4 : l->val_len));
}

/* A leaf node's value: inline, or the run's bytes after its header. */
static const uint8_t* leaf_value(const struct kv* s, const uint8_t* n, uint32_t* len) {
    const struct leaf_node* l = (const struct leaf_node*)n;
    const uint8_t*          after = node_key(n) + l->key_len;
    *len = l->val_len;
    if (l->flags & LEAF_OVERFLOW) {
        return page_at(s, load_u32(after)) + HEADER_SIZE;
    }
    return after;
}

static int key_cmp(const uint8_t* a, uint32_t alen, const uint8_t* b, uint32_t blen) {
    uint32_t n = alen < blen ? alen : blen;
    int      c = n == 0 ? 0 : memcmp(a, b, n);
    if (c != 0) {
        return c;
    }
    return alen < blen ? -1 : alen > blen ? 1 : 0;
}

/* The first slot whose key is at least key, count when none; *found when
 * one is equal. Bound: the binary search over at most NODES_MAX slots. */
static uint32_t page_lower_bound(uint8_t* page, const uint8_t* key, uint32_t key_len, int* found) {
    uint32_t lo = 0;
    uint32_t hi = header_of(page)->count;
    *found = 0;
    while (lo < hi) {
        uint32_t       mid = (lo + hi) / 2;
        const uint8_t* n = node_at(page, mid);
        int            c = key_cmp(node_key(n), node_key_len(n), key, key_len);
        if (c < 0) {
            lo = mid + 1;
        } else {
            if (c == 0) {
                *found = 1;
            }
            hi = mid;
        }
    }
    return lo;
}

/* The child of a branch for key: the last node whose key is at most key;
 * the first node's empty key is at most every key (docs/kv.md 2). */
static uint32_t branch_index(uint8_t* page, const uint8_t* key, uint32_t key_len) {
    int      found;
    uint32_t lb = page_lower_bound(page, key, key_len, &found);
    if (found) {
        return lb;
    }
    return lb == 0 ? 0 : lb - 1;
}

/* Writes count nodes, in key order, into page as a kind page: the header,
 * the slots and the nodes packed from the end. The nodes must not live in
 * page: a rebuild goes through s->scratch. */
static void page_build(uint8_t* page, uint8_t kind, const uint8_t* const* nodes, uint32_t count) {
    require(count <= NODES_MAX, "kv: too many nodes for a page");
    uint32_t  upper = KV_PAGE_SIZE;
    uint16_t* sl = slots_of(page);
    for (uint32_t i = 0; i < count; i++) {
        uint32_t size = node_size(kind, nodes[i]);
        require(upper >= HEADER_SIZE + 2 * count + size, "kv: nodes that do not fit a page");
        upper -= size;
        memcpy(page + upper, nodes[i], size);
        sl[i] = (uint16_t)upper;
    }
    struct header* h = header_of(page);
    memset(h, 0, HEADER_SIZE);
    h->kind = kind;
    h->count = (uint16_t)count;
    h->lower = (uint16_t)(HEADER_SIZE + 2 * count);
    h->upper = (uint16_t)upper;
}

static int page_fits(uint8_t* page, uint32_t size) {
    const struct header* h = header_of(page);
    return h->count < NODES_MAX && (uint32_t)(h->upper - h->lower) >= size + 2;
}

/* A node that fits, at slot pos, in place. */
static void page_insert(uint8_t* page, uint32_t pos, const uint8_t* node, uint32_t size) {
    struct header* h = header_of(page);
    uint16_t*      sl = slots_of(page);
    require(pos <= h->count && page_fits(page, size), "kv: a node that does not fit");
    h->upper = (uint16_t)(h->upper - size);
    memcpy(page + h->upper, node, size);
    for (uint32_t i = h->count; i > pos; i--) {
        sl[i] = sl[i - 1];
    }
    sl[pos] = h->upper;
    h->count++;
    h->lower = (uint16_t)(h->lower + 2);
}

/* The page without slot pos, rebuilt. */
static void page_remove(struct kv* s, uint8_t* page, uint32_t pos) {
    struct header* h = header_of(page);
    const uint8_t* list[NODES_MAX];
    uint32_t       n = 0;
    require(pos < h->count && h->count <= NODES_MAX, "kv: removing a slot a page does not have");
    for (uint32_t i = 0; i < h->count; i++) {
        if (i != pos) {
            list[n++] = node_at(page, i);
        }
    }
    page_build(s->scratch, h->kind, list, n);
    memcpy(page, s->scratch, KV_PAGE_SIZE);
}

/* A branch node into dst: its size. The first node of a branch has the
 * empty key (docs/kv.md 2): every key below the second node's belongs to
 * its child, so a branch's keys stay in order whatever the first child
 * comes to hold. */
static uint32_t branch_node_write(
    uint8_t* dst, const uint8_t* key, uint32_t key_len, uint32_t child) {
    struct branch_node* b = (struct branch_node*)dst;
    uint32_t            size = round8(NODE_HEADER + key_len);
    memset(dst, 0, size);
    b->key_len = (uint16_t)key_len;
    b->child = child;
    if (key_len != 0) {
        memcpy(dst + NODE_HEADER, key, key_len);
    }
    return size;
}

/* The separator for the parent, kept in s->sep: a key of a page about to
 * be rebuilt. */
static void sep_keep(struct kv* s, const uint8_t* key, uint32_t key_len) {
    require(key_len >= 1 && key_len <= KV_KEY_MAX, "kv: a separator of a bad length");
    memcpy(s->sep, key, key_len);
    s->sep_len = key_len;
}

/* Whether the nodes of a and b fit in one page, b's first node carrying
 * the key of sep_len bytes when they are branches. */
static int pages_fit_together(uint8_t* a, uint8_t* b, uint32_t sep_len) {
    const struct header* ha = header_of(a);
    const struct header* hb = header_of(b);
    uint32_t             count = (uint32_t)ha->count + hb->count;
    uint32_t bytes = (KV_PAGE_SIZE - ha->upper) + (KV_PAGE_SIZE - hb->upper) + 2 * count;
    if (ha->kind == PAGE_BRANCH) {
        bytes += round8(NODE_HEADER + sep_len) - node_size(PAGE_BRANCH, node_at(b, 0));
    }
    return count <= NODES_MAX && HEADER_SIZE + bytes <= KV_PAGE_SIZE;
}

/* right's nodes after left's, into left; right is garbage after. For
 * branches, right's first node takes the separator the parent held for
 * right, sep of sep_len bytes, in place of the empty key. s->pending holds
 * that node: the delete path, the one caller, has no pending node. */
static void page_merge(
    struct kv* s, uint8_t* left, uint8_t* right, const uint8_t* sep, uint32_t sep_len) {
    const struct header* hl = header_of(left);
    const struct header* hr = header_of(right);
    const uint8_t*       list[NODES_MAX];
    uint32_t             n = 0;
    require(pages_fit_together(left, right, sep_len), "kv: merging pages that do not fit");
    for (uint32_t i = 0; i < hl->count; i++) {
        list[n++] = node_at(left, i);
    }
    for (uint32_t i = 0; i < hr->count; i++) {
        list[n++] = node_at(right, i);
    }
    if (hl->kind == PAGE_BRANCH) {
        branch_node_write(s->pending, sep, sep_len, branch_child(node_at(right, 0)));
        list[hl->count] = s->pending;
    }
    page_build(s->scratch, hl->kind, list, n);
    memcpy(left, s->scratch, KV_PAGE_SIZE);
}

/* The branch without child pos, rebuilt: when the first child goes, the
 * second takes the empty key (docs/kv.md 2), its key a lower bound the
 * branch's own separator already gives. s->pending holds that node: the
 * delete path, the one caller, has no pending node. */
static void branch_drop(struct kv* s, uint8_t* page, uint32_t pos) {
    const struct header* h = header_of(page);
    require(
        h->kind == PAGE_BRANCH && pos < h->count && h->count <= NODES_MAX,
        "kv: dropping a child a branch lacks");
    if (pos != 0 || h->count == 1) {
        page_remove(s, page, pos);
        return;
    }
    const uint8_t* list[NODES_MAX];
    uint32_t       n = 0;
    branch_node_write(s->pending, NULL, 0, branch_child(node_at(page, 1)));
    list[n++] = s->pending;
    for (uint32_t i = 2; i < h->count; i++) {
        list[n++] = node_at(page, i);
    }
    page_build(s->scratch, PAGE_BRANCH, list, n);
    memcpy(page, s->scratch, KV_PAGE_SIZE);
}

/* A value in two parts, head then body, either empty (docs/kvt.md 5). */
struct parts {
    const uint8_t* head;
    const uint8_t* body;
    uint32_t       head_len;
    uint32_t       body_len;
};

static void parts_copy(uint8_t* dst, const struct parts* v) {
    if (v->head_len != 0) {
        memcpy(dst, v->head, v->head_len);
    }
    if (v->body_len != 0) {
        memcpy(dst + v->head_len, v->body, v->body_len);
    }
}

/* The node being inserted, in s->pending: a leaf entry with the value
 * inline or in the run at run, or a branch node. Its size. */
static uint32_t pending_leaf(
    struct kv* s, const uint8_t* key, uint32_t key_len, const struct parts* v, uint32_t run) {
    struct leaf_node* l = (struct leaf_node*)s->pending;
    uint32_t          value_len = v->head_len + v->body_len;
    uint32_t          size = round8(NODE_HEADER + key_len + (run != 0 ? 4 : value_len));
    memset(s->pending, 0, size);
    l->key_len = (uint16_t)key_len;
    l->flags = run != 0 ? LEAF_OVERFLOW : 0;
    l->val_len = value_len;
    memcpy(s->pending + NODE_HEADER, key, key_len);
    if (run != 0) {
        store_u32(s->pending + NODE_HEADER + key_len, run);
    } else {
        parts_copy(s->pending + NODE_HEADER + key_len, v);
    }
    return size;
}

static uint32_t pending_branch(struct kv* s, const uint8_t* key, uint32_t key_len, uint32_t child) {
    return branch_node_write(s->pending, key, key_len, child);
}

/* Splits page, holding the pending node at slot pos among its count + 1
 * nodes, into page (rebuilt) and the fresh page right, at the point where
 * the larger half is smallest: both halves then fit (docs/kv.md 2, the
 * sizes). The separator for the parent, right's first key, goes to s->sep;
 * in a branch, right's first node then takes the empty key. */
static void page_split(struct kv* s, uint8_t* page, uint32_t pos, uint8_t* right) {
    struct header* h = header_of(page);
    uint32_t       count = h->count;
    uint8_t        kind = h->kind;
    const uint8_t* list[NODES_MAX + 1];
    uint32_t       size[NODES_MAX + 1];
    uint32_t       total = 0;
    require(pos <= count && count <= NODES_MAX, "kv: a split of a page in a bad state");
    for (uint32_t i = 0; i <= count; i++) {
        list[i] = i < pos ? node_at(page, i) : i == pos ? s->pending : node_at(page, i - 1);
        size[i] = node_size(kind, list[i]) + 2;
        total += size[i];
    }
    uint32_t best = 1;
    uint32_t best_max = ~(uint32_t)0;
    uint32_t left = 0;
    for (uint32_t mid = 1; mid <= count; mid++) {
        left += size[mid - 1];
        uint32_t r = total - left;
        uint32_t m = left > r ? left : r;
        if (m < best_max) {
            best_max = m;
            best = mid;
        }
    }
    require(HEADER_SIZE + best_max <= KV_PAGE_SIZE, "kv: a split whose halves do not fit");
    sep_keep(s, node_key(list[best]), node_key_len(list[best]));
    if (kind == PAGE_BRANCH) {
        branch_node_write((uint8_t*)&s->first, NULL, 0, branch_child(list[best]));
        list[best] = (const uint8_t*)&s->first;
    }
    page_build(right, kind, list + best, count + 1 - best);
    page_build(s->scratch, kind, list, best);
    memcpy(page, s->scratch, KV_PAGE_SIZE);
}

/* ---- Allocation ----------------------------------------------------------- */

static uint32_t block_of(uint32_t page) {
    return page / KV_PAGES_PER_BLOCK;
}

static int free_test(const uint64_t* free, uint32_t b) {
    return (free[b / 64] >> (b % 64)) & 1;
}

static void free_set(uint64_t* free, uint32_t b) {
    free[b / 64] |= (uint64_t)1 << (b % 64);
}

static void free_clear(uint64_t* free, uint32_t b) {
    free[b / 64] &= ~((uint64_t)1 << (b % 64));
}

static int64_t free_lowest(const uint64_t* free) {
    for (uint32_t w = 0; w < KV_BLOCKS_MAX / 64; w++) {
        if (free[w] != 0) {
            return (int64_t)(w * 64 + (uint32_t)__builtin_ctzll(free[w]));
        }
    }
    return -1;
}

static uint32_t free_count(const uint64_t* free) {
    uint32_t n = 0;
    for (uint32_t w = 0; w < KV_BLOCKS_MAX / 64; w++) {
        n += (uint32_t)__builtin_popcountll(free[w]);
    }
    return n;
}

/* The pages left in the frontier's block: 0 at a block's end. */
static uint32_t alloc_left(const struct kv_alloc* a) {
    uint32_t in = a->frontier % KV_PAGES_PER_BLOCK;
    return in == 0 ? 0 : KV_PAGES_PER_BLOCK - in;
}

/* Makes sure need pages can be allocated: in the frontier's block, else
 * from a free block, else from one the mapping grows by, whose bit is set
 * so that the allocation takes it. 0, or a capacity or host error. */
static int64_t alloc_room(struct kv* s, struct kv_alloc* a, uint32_t need) {
    require(need <= NEED_MAX, "kv: an operation that needs more pages than NEED_MAX");
    uint32_t left = alloc_left(a);
    int64_t  next = free_lowest(a->free);
    if (left < need && next < 0) {
        if (s->blocks >= s->capacity)
            return KV_E_FULL;
        int64_t r = kv_host_grow(s);
        if (r < 0)
            return r;
        next = s->blocks++;
        free_set(a->free, (uint32_t)next);
    }
    if (s->prepare && left) {
        int64_t r = s->prepare(s->base + (uint64_t)block_of(a->frontier) * KV_BLOCK_SIZE);
        if (r < 0)
            return r;
    }
    if (s->prepare && left < need)
        return s->prepare(s->base + (uint64_t)next * KV_BLOCK_SIZE);
    return 0;
}

/* count consecutive pages, after alloc_room: the first. A run never
 * crosses a block: when the frontier's block cannot hold it, the rest of
 * that block is left and the lowest free block begins, at page 1 for
 * block 0, whose page 0 is the meta page. */
static uint32_t alloc_pages(struct kv* s, struct kv_alloc* a, uint32_t count) {
    require(count >= 1 && count <= RUN_PAGES_MAX, "kv: an allocation of a bad size");
    if (alloc_left(a) < count) {
        int64_t b = free_lowest(a->free);
        require(b >= 0 && b < (int64_t)s->blocks, "kv: no block for the pages alloc_room promised");
        free_clear(a->free, (uint32_t)b);
        free_set(a->owned, (uint32_t)b);
        a->frontier = (uint32_t)b * KV_PAGES_PER_BLOCK + (b == 0 ? 1 : 0);
    }
    uint32_t first = a->frontier;
    a->frontier += count;
    require(a->frontier <= s->blocks * KV_PAGES_PER_BLOCK, "kv: the frontier past the mapping");
    return first;
}

/* ---- The meta page ---------------------------------------------------------- */

static int pages_zero(const uint8_t* p, uint32_t pages) {
    for (uint32_t i = 0; i < pages * KV_PAGE_SIZE; i += sizeof(uint64_t)) {
        uint64_t word;
        __builtin_memcpy(&word, p + i, sizeof word);
        if (word != 0) {
            return 0;
        }
    }
    return 1;
}

static int bytes_zero(const uint8_t* b, uint32_t n) {
    for (uint32_t i = 0; i < n; i++) {
        if (b[i] != 0) {
            return 0;
        }
    }
    return 1;
}

/* Whether the meta page is a store's, in a mapping of blocks blocks. */
static int meta_ok(const struct meta* m, uint32_t blocks) {
    if (m->magic != META_MAGIC || m->version != META_VERSION || m->txn == 0) {
        return 0;
    }
    if (m->blocks == 0 || m->blocks > blocks || m->blocks > KV_BLOCKS_MAX) {
        return 0;
    }
    if (m->frontier == 0 || m->frontier > m->blocks * KV_PAGES_PER_BLOCK) {
        return 0;
    }
    for (uint32_t b = m->blocks; b < KV_BLOCKS_MAX; b++) {
        if (free_test(m->free, b)) {
            return 0;
        }
    }
    if (m->frontier % KV_PAGES_PER_BLOCK != 0 && free_test(m->free, block_of(m->frontier))) {
        return 0; /* the block the frontier is in marked free: its next pages would be lost */
    }
    if (m->roots[0].txn == 0) {
        return 0;
    }
    for (uint32_t r = 0; r < KV_ROOTS_MAX; r++) {
        const struct root_entry* e = &m->roots[r];
        if ((e->flags & ~KV_ROOT_TREE) != 0 || e->txn > m->txn
            || (e->txn == 0 && (e->page != 0 || e->flags != 0))
            || ((e->flags & KV_ROOT_TREE) == 0 && !bytes_zero(e->hash, sizeof e->hash)))
        {
            return 0; /* a stray flag, an unused entry with content, a hash without a tree */
        }
        if (e->page != 0
            && (e->page >= m->blocks * KV_PAGES_PER_BLOCK || free_test(m->free, block_of(e->page))))
        {
            return 0; /* a root page outside the store or in a free block; the frontier may be below
                         it */
        }
    }
    for (uint32_t i = 0; i < sizeof m->zero; i++) {
        if (m->zero[i] != 0) {
            return 0;
        }
    }
    return 1;
}

static void meta_format(struct meta* m, uint32_t blocks) {
    memset(m, 0, KV_PAGE_SIZE);
    m->magic = META_MAGIC;
    m->version = META_VERSION;
    m->txn = 1;
    m->frontier = 1;
    m->blocks = blocks;
    for (uint32_t b = 1; b < blocks; b++) {
        free_set(m->free, b);
    }
    m->roots[0].txn = 1;
}

/* Blocks the mapping has beyond the meta page's count hold nothing: free. */
static void meta_adopt_blocks(struct meta* m, uint32_t blocks) {
    for (uint32_t b = m->blocks; b < blocks; b++) {
        free_set(m->free, b);
    }
    m->blocks = blocks;
}

int64_t kv_open(
    struct kv* s, void* base, uint32_t blocks, uint32_t capacity, uint32_t writable, int64_t host) {
    require(
        s != NULL && base != NULL && (uintptr_t)base % KV_PAGE_SIZE == 0, "kv_open: a bad mapping");
    require(blocks >= 1 && blocks <= capacity && capacity <= KV_BLOCKS_MAX, "kv_open: bad sizes");
    memset(s, 0, offsetof(struct kv, move));
    s->base = base;
    s->blocks = blocks;
    s->capacity = capacity;
    s->writable = writable;
    s->host = host;
    struct meta* m = meta_of(s);
    if (pages_zero(s->base, 1)) {
        if (!writable) {
            return KV_E_READONLY;
        }
        meta_format(m, blocks);
        return 0;
    }
    if (!meta_ok(m, blocks)) {
        return KV_E_FORMAT;
    }
    return 0;
}

void kv_stat(const struct kv* s, struct kv_stat* st) {
    const struct meta* m = meta_of(s);
    memset(st, 0, sizeof *st);
    st->blocks = s->blocks;
    st->free_blocks = free_count(m->free);
    if (s->blocks > m->blocks)
        st->free_blocks += s->blocks - m->blocks;
    st->frontier = m->frontier;
    st->txn = m->txn;
    for (uint32_t r = 0; r < KV_ROOTS_MAX; r++) {
        st->roots += m->roots[r].txn != 0;
        if (m->roots[r].txn > st->last_write)
            st->last_write = m->roots[r].txn;
    }
}

/* ---- Transactions ----------------------------------------------------------- */

/* The root page a transaction reads, or -1 when txn is not an open one. */
static int64_t txn_root(const struct kv* s, int64_t txn) {
    if (txn == KV_WRITER) {
        return s->writer.open ? (int64_t)s->writer.page : -1;
    }
    if (txn < 0 || txn >= KV_READERS_MAX || !s->readers[txn].used) {
        return -1;
    }
    return s->readers[txn].page;
}

static struct kv_writer* writer_of(struct kv* s, int64_t txn) {
    return txn == KV_WRITER && s->writer.open ? &s->writer : NULL;
}

int64_t kv_begin_read(struct kv* s, uint32_t root) {
    const struct meta* m = meta_of(s);
    if (root >= KV_ROOTS_MAX || m->roots[root].txn == 0) {
        return KV_E_INVALID;
    }
    for (uint32_t i = 0; i < KV_READERS_MAX; i++) {
        if (!s->readers[i].used) {
            s->readers[i].used = 1;
            s->readers[i].page = m->roots[root].page;
            s->readers_open++;
            return (int64_t)i;
        }
    }
    return KV_E_FULL;
}

int64_t kv_end_read(struct kv* s, int64_t txn) {
    if (txn < 0 || txn >= KV_READERS_MAX || !s->readers[txn].used) {
        return KV_E_INVALID;
    }
    s->readers[txn].used = 0;
    s->readers_open--;
    return 0;
}

static int64_t prepare_meta(struct kv* s) {
    return s->prepare ? s->prepare(s->base) : 0;
}

int64_t kv_begin_write(struct kv* s, uint32_t root) {
    const struct meta* m = meta_of(s);
    if (!s->writable) {
        return KV_E_READONLY;
    }
    if (root >= KV_ROOTS_MAX || m->roots[root].txn == 0) {
        return KV_E_INVALID;
    }
    if (s->writer.open) {
        return KV_E_BUSY;
    }
    /* Commit and even abort after growth write block zero. Admit it
     * before the writer can allocate a page or change the mapping. */
    int64_t admitted = prepare_meta(s);
    if (admitted < 0)
        return admitted;
    /* Growth can survive an abandoned writer. Reopening for a read
     * needs no grant, so account for the extra blocks here. */
    if (m->blocks < s->blocks)
        meta_adopt_blocks(meta_of(s), s->blocks);
    struct kv_writer* w = &s->writer;
    memset(w, 0, sizeof *w);
    w->open = 1;
    w->root = root;
    w->page = m->roots[root].page;
    w->start = m->frontier;
    w->bound = m->frontier;
    w->alloc.frontier = m->frontier;
    memcpy(w->alloc.free, m->free, sizeof m->free);
    return KV_WRITER;
}

int64_t kv_commit(struct kv* s, int64_t txn) {
    struct kv_writer* w = writer_of(s, txn);
    if (w == NULL) {
        return KV_E_INVALID;
    }
    struct meta* m = meta_of(s);
    m->txn++;
    m->roots[w->root].page = w->page;
    m->roots[w->root].txn = m->txn;
    if (w->tree) { /* else as they were: kvt is a tree root's one writer */
        m->roots[w->root].flags = KV_ROOT_TREE;
        memcpy(m->roots[w->root].hash, w->hash, sizeof w->hash);
    }
    m->frontier = w->alloc.frontier;
    memcpy(m->free, w->alloc.free, sizeof m->free);
    m->blocks = s->blocks;
    w->open = 0;
    return (int64_t)m->txn;
}

int64_t kv_abort(struct kv* s, int64_t txn) {
    struct kv_writer* w = writer_of(s, txn);
    if (w == NULL) {
        return KV_E_INVALID;
    }
    meta_adopt_blocks(meta_of(s), s->blocks); /* a block the transaction grew by holds garbage */
    w->open = 0;
    return 0;
}

/* Whether the writer may write page in place: at or past the bound in the
 * bound's block, or in a block taken since the bound was set. Not a
 * comparison with the frontier alone: the frontier takes the lowest free
 * block, so after a compaction it moves down past live pages. */
static int page_owned(const struct kv_writer* w, uint32_t page) {
    if (w->bound % KV_PAGES_PER_BLOCK != 0 && block_of(page) == block_of(w->bound)) {
        return page >= w->bound;
    }
    return free_test(w->alloc.owned, block_of(page));
}

/* ---- The walk ------------------------------------------------------------------ */

struct path {
    uint32_t page[KV_DEPTH_MAX];
    uint16_t index[KV_DEPTH_MAX];
    uint32_t depth; /* 0 for an empty tree */
    int      found; /* the key is at index[depth - 1] of the leaf */
};

/* The path from root to the leaf where key is or would be. */
static void descend(
    struct kv* s, uint32_t root, const uint8_t* key, uint32_t key_len, struct path* p) {
    p->depth = 0;
    p->found = 0;
    if (root == 0) {
        return;
    }
    uint32_t pg = root;
    for (uint32_t level = 0; level < KV_DEPTH_MAX; level++) {
        uint8_t*       page = page_at(s, pg);
        struct header* h = header_of(page);
        p->page[level] = pg;
        if (h->kind == PAGE_LEAF) {
            int      found;
            uint32_t lb = page_lower_bound(page, key, key_len, &found);
            p->index[level] = (uint16_t)lb;
            p->depth = level + 1;
            p->found = found;
            return;
        }
        require(h->kind == PAGE_BRANCH && h->count > 0, "kv: a tree page of the wrong kind");
        uint32_t i = branch_index(page, key, key_len);
        p->index[level] = (uint16_t)i;
        pg = branch_child(node_at(page, i));
    }
    kv_host_fail("kv: a tree deeper than KV_DEPTH_MAX");
}

static int key_ok(const uint8_t* key, uint32_t key_len) {
    return key != NULL && key_len >= 1 && key_len <= KV_KEY_MAX;
}

int64_t kv_get(
    struct kv* s, int64_t txn, const uint8_t* key, uint32_t key_len, const uint8_t** value) {
    int64_t root = txn_root(s, txn);
    if (root < 0 || !key_ok(key, key_len) || value == NULL) {
        return KV_E_INVALID;
    }
    struct path p;
    descend(s, (uint32_t)root, key, key_len, &p);
    if (!p.found) {
        return KV_E_NOTFOUND;
    }
    uint32_t len;
    *value = leaf_value(s, node_at(page_at(s, p.page[p.depth - 1]), p.index[p.depth - 1]), &len);
    return len;
}

/* ---- Cursors -------------------------------------------------------------------- */

static void cursor_end(struct kv_cursor* c) {
    c->at_end = 1;
    c->key = NULL;
    c->value = NULL;
    c->key_len = 0;
    c->value_len = 0;
}

/* The entry at the path's leaf slot into the cursor. */
static void cursor_load(struct kv* s, struct kv_cursor* c) {
    uint8_t*       leaf = page_at(s, c->page[c->depth - 1]);
    const uint8_t* n = node_at(leaf, c->index[c->depth - 1]);
    c->at_end = 0;
    c->key = node_key(n);
    c->key_len = node_key_len(n);
    c->value = leaf_value(s, n, &c->value_len);
}

/* Completes the path below level with the first (last) leaf under the
 * child chosen at level. */
static void cursor_fill(struct kv* s, struct kv_cursor* c, uint32_t level, int last) {
    while (level + 1 < c->depth) {
        uint8_t* page = page_at(s, c->page[level]);
        uint32_t child = branch_child(node_at(page, c->index[level]));
        level++;
        c->page[level] = child;
        const struct header* h = header_of(page_at(s, child));
        require(h->count > 0, "kv: an empty page under a branch");
        c->index[level] = (uint16_t)(last ? h->count - 1 : 0);
    }
}

/* Whether c belongs to an open transaction and, for the writer, saw no
 * write since its seek. */
static int cursor_ok(const struct kv* s, const struct kv_cursor* c) {
    if (c == NULL || txn_root(s, c->txn) < 0) {
        return 0;
    }
    return c->txn != KV_WRITER || c->gen == s->writer.gen;
}

/* The entry after the path's: 0, or KV_E_NOTFOUND past the end. */
static int64_t cursor_advance(struct kv* s, struct kv_cursor* c) {
    uint32_t level = c->depth - 1;
    c->index[level]++;
    while (c->index[level] >= header_of(page_at(s, c->page[level]))->count) {
        if (level == 0) {
            cursor_end(c);
            return KV_E_NOTFOUND;
        }
        level--;
        c->index[level]++;
    }
    cursor_fill(s, c, level, 0);
    cursor_load(s, c);
    return 0;
}

int64_t kv_seek(
    struct kv* s, int64_t txn, struct kv_cursor* c, const uint8_t* key, uint32_t key_len) {
    int64_t root = txn_root(s, txn);
    if (root < 0 || c == NULL || (key == NULL && key_len != 0) || key_len > KV_KEY_MAX) {
        return KV_E_INVALID;
    }
    memset(c, 0, sizeof *c);
    c->txn = txn;
    c->gen = s->writer.gen;
    struct path p;
    descend(s, (uint32_t)root, key, key_len, &p);
    c->depth = p.depth;
    if (p.depth == 0) {
        cursor_end(c);
        return KV_E_NOTFOUND;
    }
    for (uint32_t level = 0; level < p.depth; level++) {
        c->page[level] = p.page[level];
        c->index[level] = p.index[level];
    }
    uint32_t count = header_of(page_at(s, p.page[p.depth - 1]))->count;
    require(count > 0, "kv: an empty leaf in a tree");
    if (p.index[p.depth - 1] < count) {
        cursor_load(s, c);
        return 0;
    }
    c->index[c->depth - 1] = (uint16_t)(count - 1); /* past this leaf: the next one */
    return cursor_advance(s, c);
}

int64_t kv_next(struct kv* s, struct kv_cursor* c) {
    if (!cursor_ok(s, c)) {
        return KV_E_INVALID;
    }
    if (c->at_end || c->depth == 0) {
        cursor_end(c);
        return KV_E_NOTFOUND;
    }
    return cursor_advance(s, c);
}

/* The last entry of the tree into c: 0, or KV_E_NOTFOUND for an empty tree. */
static int64_t cursor_last(struct kv* s, struct kv_cursor* c) {
    int64_t root = txn_root(s, c->txn);
    if (root == 0) {
        cursor_end(c);
        return KV_E_NOTFOUND;
    }
    c->page[0] = (uint32_t)root;
    for (uint32_t level = 0; level < KV_DEPTH_MAX; level++) {
        uint8_t*             page = page_at(s, c->page[level]);
        const struct header* h = header_of(page);
        require(h->count > 0, "kv: an empty page in a tree");
        c->index[level] = (uint16_t)(h->count - 1);
        if (h->kind == PAGE_LEAF) {
            c->depth = level + 1;
            cursor_load(s, c);
            return 0;
        }
        require(level + 1 < KV_DEPTH_MAX, "kv: a tree deeper than KV_DEPTH_MAX");
        c->page[level + 1] = branch_child(node_at(page, h->count - 1));
    }
    kv_host_fail("kv: a tree deeper than KV_DEPTH_MAX");
}

int64_t kv_prev(struct kv* s, struct kv_cursor* c) {
    if (!cursor_ok(s, c)) {
        return KV_E_INVALID;
    }
    if (c->at_end) {
        return cursor_last(s, c);
    }
    uint32_t level = c->depth - 1;
    while (c->index[level] == 0) {
        if (level == 0) {
            return KV_E_NOTFOUND; /* at the first entry, which c keeps */
        }
        level--;
    }
    c->index[level]--;
    cursor_fill(s, c, level, 1);
    cursor_load(s, c);
    return 0;
}

/* ---- Writes ------------------------------------------------------------------------ */

/* Every page of the path the writer does not own copied to a fresh page,
 * root first, so that each parent is writable when its child pointer
 * moves; the root's move is the writer's new root. */
static void path_writable(struct kv* s, struct kv_writer* w, struct path* p) {
    for (uint32_t level = 0; level < p->depth; level++) {
        uint32_t pg = p->page[level];
        if (page_owned(w, pg)) {
            continue;
        }
        uint32_t np = alloc_pages(s, &w->alloc, 1);
        memcpy(page_at(s, np), page_at(s, pg), KV_PAGE_SIZE);
        if (level == 0) {
            w->page = np;
        } else {
            branch_set_child(node_at(page_at(s, p->page[level - 1]), p->index[level - 1]), np);
        }
        p->page[level] = np;
    }
}

/* Inserts the pending node, of size bytes, at slot pos of the page at
 * level of the writable path, splitting up the path as needed and making a
 * new root when the root splits. */
static void insert_up(
    struct kv*        s,
    struct kv_writer* w,
    struct path*      p,
    uint32_t          level,
    uint32_t          pos,
    uint32_t          size) {
    for (uint32_t i = 0; i <= KV_DEPTH_MAX; i++) {
        uint8_t* page = page_at(s, p->page[level]);
        if (page_fits(page, size)) {
            page_insert(page, pos, s->pending, size);
            return;
        }
        uint32_t right = alloc_pages(s, &w->alloc, 1);
        page_split(s, page, pos, page_at(s, right));
        if (level == 0) { /* a new root over the two halves: the empty key, the separator */
            const uint8_t* two[2] = { s->scratch, s->scratch + KV_PAGE_SIZE / 2 };
            branch_node_write(s->scratch, NULL, 0, p->page[0]);
            branch_node_write(s->scratch + KV_PAGE_SIZE / 2, s->sep, s->sep_len, right);
            uint32_t np = alloc_pages(s, &w->alloc, 1);
            page_build(page_at(s, np), PAGE_BRANCH, two, 2);
            w->page = np;
            return;
        }
        size = pending_branch(s, s->sep, s->sep_len, right);
        level--;
        pos = (uint32_t)p->index[level] + 1;
    }
    kv_host_fail("kv: a split past the root");
}

/* Whether a put of a leaf node of size bytes down path p could split every
 * page of the path, the root among them, and so add a level to a tree of
 * KV_DEPTH_MAX levels, which no walk could then follow: the leaf has no
 * room for the node, after the entry it replaces, and no branch has room
 * for a separator of the longest key. Asked before anything changes, so
 * that such a put fails whole with KV_E_FULL (docs/kv.md 2). */
static int put_adds_level(struct kv* s, const struct path* p, uint32_t size) {
    if (p->depth < KV_DEPTH_MAX) {
        return 0;
    }
    uint8_t*             leaf = page_at(s, p->page[p->depth - 1]);
    const struct header* h = header_of(leaf);
    uint32_t             room = (uint32_t)(h->upper - h->lower);
    uint32_t             count = h->count;
    if (p->found) {
        room += node_size(PAGE_LEAF, node_at(leaf, p->index[p->depth - 1])) + 2;
        count--;
    }
    if (count < NODES_MAX && room >= size + 2) {
        return 0;
    }
    for (uint32_t level = 0; level + 1 < p->depth; level++) {
        if (page_fits(page_at(s, p->page[level]), round8(NODE_HEADER + KV_KEY_MAX))) {
            return 0;
        }
    }
    return 1;
}

/* kv_put and kv_put2: the value as parts. */
static int64_t put_parts(
    struct kv* s, int64_t txn, const uint8_t* key, uint32_t key_len, const struct parts* v) {
    struct kv_writer* w = writer_of(s, txn);
    if (w == NULL || !key_ok(key, key_len) || v->head_len > KV_VALUE_MAX
        || v->body_len > KV_VALUE_MAX - v->head_len || (v->head == NULL && v->head_len != 0)
        || (v->body == NULL && v->body_len != 0))
    {
        return KV_E_INVALID;
    }
    uint32_t value_len = v->head_len + v->body_len;
    uint32_t run_pages = 0;
    if (value_len > KV_INLINE_MAX) {
        run_pages = (value_len + HEADER_SIZE + KV_PAGE_SIZE - 1) / KV_PAGE_SIZE;
    }
    /* The walk and the depth check first: descend reads the writer's pages
     * and writes only p, and alloc_room changes the allocator and may grow
     * the mapping but no page of the tree, so p stays true across it, and a
     * refusal at the depth limit leaves the store as it was. */
    uint32_t    leaf_size = round8(NODE_HEADER + key_len + (run_pages != 0 ? 4 : value_len));
    struct path p;
    descend(s, w->page, key, key_len, &p);
    if (put_adds_level(s, &p, leaf_size)) {
        return KV_E_FULL;
    }
    int64_t r = alloc_room(s, &w->alloc, 2 * KV_DEPTH_MAX + 1 + run_pages);
    if (r < 0) {
        return r;
    }
    uint32_t run = 0;
    if (run_pages != 0) {
        run = alloc_pages(s, &w->alloc, run_pages);
        uint8_t* rp = page_at(s, run);
        memset(rp, 0, HEADER_SIZE);
        header_of(rp)->kind = PAGE_OVERFLOW;
        header_of(rp)->count = (uint16_t)run_pages;
        parts_copy(rp + HEADER_SIZE, v);
    }
    uint32_t size = pending_leaf(s, key, key_len, v, run);
    require(size == leaf_size, "kv: a leaf node of another size than counted");
    if (p.depth == 0) { /* the first entry: a leaf as the root */
        const uint8_t* one = s->pending;
        uint32_t       np = alloc_pages(s, &w->alloc, 1);
        page_build(page_at(s, np), PAGE_LEAF, &one, 1);
        w->page = np;
        w->gen++;
        return 0;
    }
    path_writable(s, w, &p);
    uint32_t level = p.depth - 1;
    uint32_t pos = p.index[level];
    if (p.found) {
        page_remove(s, page_at(s, p.page[level]), pos); /* the old entry, its run garbage */
    }
    insert_up(s, w, &p, level, pos, size);
    w->gen++;
    return 0;
}

int64_t kv_put(
    struct kv*     s,
    int64_t        txn,
    const uint8_t* key,
    uint32_t       key_len,
    const uint8_t* value,
    uint32_t       value_len) {
    struct parts v = { NULL, value, 0, value_len };
    return put_parts(s, txn, key, key_len, &v);
}

int64_t kv_put2(
    struct kv*     s,
    int64_t        txn,
    const uint8_t* key,
    uint32_t       key_len,
    const uint8_t* head,
    uint32_t       head_len,
    const uint8_t* value,
    uint32_t       value_len) {
    struct parts v = { head, value, head_len, value_len };
    return put_parts(s, txn, key, key_len, &v);
}

/* The writer's root after a delete: an empty leaf is the empty tree, and a
 * branch with one child goes, the child taking its place, until the root
 * is a leaf or has two children (docs/kv.md 2). One step is all that about
 * 60 million operations of stress have needed, and the argument for why is
 * this: a branch left with one child tries both neighbors, and another
 * branch with one child always fits with it; a split leaves more than a
 * quarter page in each half; so a root's two children are not both
 * branches of one child, and losing one leaves the other with two. The
 * step not established is how two pages become neighbors: a merge of
 * branches [x, a] and [b, y] puts a and b side by side, and both may have
 * one child. So the root collapses in a loop, bounded by the depth. */
static void root_collapse(struct kv* s, struct kv_writer* w) {
    for (uint32_t i = 0; i < KV_DEPTH_MAX; i++) {
        const struct header* h = header_of(page_at(s, w->page));
        require(h->kind == PAGE_LEAF || h->kind == PAGE_BRANCH, "kv: a root of the wrong kind");
        if (h->count == 0) {
            require(h->kind == PAGE_LEAF, "kv: a branch root with no child");
            w->page = 0;
            return;
        }
        if (h->kind == PAGE_LEAF || h->count > 1) {
            return;
        }
        w->page = branch_child(node_at(page_at(s, w->page), 0));
    }
    kv_host_fail("kv: a root collapse deeper than KV_DEPTH_MAX");
}

/* After a removal at level of the writable path: a page left empty goes
 * from its parent; an underfull page merges with the neighbor it fits
 * with; up the path; the root collapses. A branch that fits with neither
 * neighbor stays, with one child if need be, and the empty page rule is
 * what keeps a leaf under it from staying empty when its last entry goes. */
static void merge_up(struct kv* s, struct kv_writer* w, struct path* p, uint32_t level) {
    for (uint32_t i = 0; i <= KV_DEPTH_MAX; i++) {
        uint8_t*       page = page_at(s, p->page[level]);
        struct header* h = header_of(page);
        if (level == 0) {
            root_collapse(s, w);
            return;
        }
        uint8_t* parent = page_at(s, p->page[level - 1]);
        uint32_t idx = p->index[level - 1];
        uint32_t pcount = header_of(parent)->count;
        require(idx < pcount, "kv: a path off its parent");
        if (h->count == 0) { /* nothing is left under it: it goes, a neighbor there or not */
            branch_drop(s, parent, idx);
            level--;
            continue;
        }
        if (KV_PAGE_SIZE - h->upper >= UNDERFULL) {
            return;
        }
        if (idx + 1 < pcount) {
            const uint8_t* sep = node_at(parent, idx + 1); /* the right neighbor's separator */
            uint8_t*       sib = page_at(s, branch_child(sep));
            if (pages_fit_together(page, sib, node_key_len(sep))) {
                page_merge(s, page, sib, node_key(sep), node_key_len(sep));
                page_remove(s, parent, idx + 1);
                level--;
                continue;
            }
        }
        if (idx > 0) {
            const uint8_t* sep = node_at(parent, idx); /* this page's separator */
            uint32_t       sp = branch_child(node_at(parent, idx - 1));
            uint8_t*       sib = page_at(s, sp);
            if (pages_fit_together(sib, page, node_key_len(sep))) {
                if (!page_owned(w, sp)) { /* the left neighbor becomes this transaction's */
                    uint32_t np = alloc_pages(s, &w->alloc, 1);
                    memcpy(page_at(s, np), sib, KV_PAGE_SIZE);
                    sib = page_at(s, np);
                    branch_set_child(node_at(parent, idx - 1), np);
                }
                page_merge(s, sib, page, node_key(sep), node_key_len(sep));
                page_remove(s, parent, idx);
                level--;
                continue;
            }
        }
        return;
    }
    kv_host_fail("kv: a merge past the root");
}

int64_t kv_del(struct kv* s, int64_t txn, const uint8_t* key, uint32_t key_len) {
    struct kv_writer* w = writer_of(s, txn);
    if (w == NULL || !key_ok(key, key_len)) {
        return KV_E_INVALID;
    }
    struct path p; /* the walk first, as in put_parts: an absent key costs nothing */
    descend(s, w->page, key, key_len, &p);
    if (!p.found) {
        return KV_E_NOTFOUND;
    }
    int64_t r = alloc_room(s, &w->alloc, 2 * KV_DEPTH_MAX);
    if (r < 0) {
        return r;
    }
    path_writable(s, w, &p);
    uint32_t level = p.depth - 1;
    page_remove(s, page_at(s, p.page[level]), p.index[level]);
    merge_up(s, w, &p, level);
    w->gen++;
    return 0;
}

/* ---- Savepoints (docs/kv.md 3) --------------------------------------------- */

int64_t kv_savepoint(struct kv* s, int64_t txn) {
    struct kv_writer* w = writer_of(s, txn);
    if (w == NULL) {
        return KV_E_INVALID;
    }
    if (w->savepoints_n >= KV_SAVEPOINTS_MAX) {
        return KV_E_FULL;
    }
    struct kv_savepoint* sp = &w->savepoints[w->savepoints_n];
    sp->page = w->page;
    sp->blocks = s->blocks;
    sp->alloc = w->alloc;
    w->bound = w->alloc.frontier; /* what was written so far stays as it is */
    memset(w->alloc.owned, 0, sizeof w->alloc.owned);
    return (int64_t)w->savepoints_n++;
}

int64_t kv_rollback(struct kv* s, int64_t txn, int64_t savepoint) {
    struct kv_writer* w = writer_of(s, txn);
    if (w == NULL || savepoint < 0 || savepoint >= (int64_t)w->savepoints_n) {
        return KV_E_INVALID;
    }
    const struct kv_savepoint* sp = &w->savepoints[savepoint];
    w->page = sp->page;
    w->alloc = sp->alloc;
    for (uint32_t b = sp->blocks; b < s->blocks; b++) {
        free_set(w->alloc.free, b); /* grown since: garbage */
    }
    w->bound = sp->alloc.frontier; /* the savepoint's tree stays as it is */
    memset(w->alloc.owned, 0, sizeof w->alloc.owned);
    w->savepoints_n = (uint32_t)savepoint + 1;
    w->gen++;
    return 0;
}

/* ---- Roots (docs/kv.md 3) ------------------------------------------------------ */

static int root_in_use(const struct meta* m, uint32_t root) {
    return root < KV_ROOTS_MAX && m->roots[root].txn != 0;
}

int64_t kv_fork(struct kv* s, uint32_t from) {
    struct meta* m = meta_of(s);
    if (!s->writable) {
        return KV_E_READONLY;
    }
    if (!root_in_use(m, from)) {
        return KV_E_INVALID;
    }
    for (uint32_t r = 0; r < KV_ROOTS_MAX; r++) {
        if (m->roots[r].txn == 0) {
            int64_t admitted = prepare_meta(s);
            if (admitted < 0)
                return admitted;
            m->txn++;
            m->roots[r].page = m->roots[from].page;
            m->roots[r].flags = m->roots[from].flags;
            memcpy(m->roots[r].hash, m->roots[from].hash, sizeof m->roots[r].hash);
            m->roots[r].txn = m->txn;
            return (int64_t)r;
        }
    }
    return KV_E_FULL;
}

int64_t kv_root_set(struct kv* s, uint32_t dst, uint32_t src) {
    struct meta* m = meta_of(s);
    if (!s->writable) {
        return KV_E_READONLY;
    }
    if (!root_in_use(m, dst) || !root_in_use(m, src) || dst == src) {
        return KV_E_INVALID;
    }
    if (s->writer.open && s->writer.root == dst) {
        return KV_E_BUSY;
    }
    int64_t admitted = prepare_meta(s);
    if (admitted < 0)
        return admitted;
    m->txn++;
    m->roots[dst].page = m->roots[src].page;
    m->roots[dst].flags = m->roots[src].flags;
    memcpy(m->roots[dst].hash, m->roots[src].hash, sizeof m->roots[dst].hash);
    m->roots[dst].txn = m->txn;
    return 0;
}

int64_t kv_root_drop(struct kv* s, uint32_t root) {
    struct meta* m = meta_of(s);
    if (!s->writable) {
        return KV_E_READONLY;
    }
    if (root == 0 || !root_in_use(m, root)) {
        return KV_E_INVALID;
    }
    if (s->writer.open && s->writer.root == root) {
        return KV_E_BUSY;
    }
    int64_t admitted = prepare_meta(s);
    if (admitted < 0)
        return admitted;
    m->txn++;
    memset(&m->roots[root], 0, sizeof m->roots[root]);
    return 0;
}

/* ---- The root hash (docs/snapshots.md 3) ---------------------------------------- */

int64_t kv_set_root_hash(struct kv* s, int64_t txn, const uint8_t hash[32]) {
    struct kv_writer* w = writer_of(s, txn);
    if (w == NULL || hash == NULL) {
        return KV_E_INVALID;
    }
    w->tree = 1;
    memcpy(w->hash, hash, sizeof w->hash);
    return 0;
}

int64_t kv_root_hash(const uint8_t* page, uint32_t root, uint32_t* flags, uint8_t hash[32]) {
    if (page == NULL || flags == NULL || hash == NULL) {
        return KV_E_INVALID;
    }
    uint64_t magic;
    uint64_t version;
    memcpy(&magic, page, 8); /* by offset, from bytes of any alignment (docs/kv.md 2) */
    memcpy(&version, page + 8, 8);
    if (magic != META_MAGIC || version != META_VERSION) {
        return KV_E_FORMAT;
    }
    if (root >= KV_ROOTS_MAX) {
        return KV_E_INVALID;
    }
    const uint8_t* e =
        page + offsetof(struct meta, roots) + (uint64_t)root * sizeof(struct root_entry);
    uint64_t txn;
    memcpy(&txn, e + offsetof(struct root_entry, txn), 8);
    if (txn == 0) {
        return KV_E_INVALID;
    }
    memcpy(flags, e + offsetof(struct root_entry, flags), 4);
    memcpy(hash, e + offsetof(struct root_entry, hash), 32);
    return 0;
}

/* ---- Compaction (docs/kv.md 4) -------------------------------------------------- */

/* One fresh page for the copy, its block noted as written. */
static int64_t compact_page(struct kv* s, struct kv_alloc* a, uint64_t* written, uint32_t count) {
    int64_t r = alloc_room(s, a, count);
    if (r < 0) {
        return r;
    }
    uint32_t page = alloc_pages(s, a, count);
    free_set(written, block_of(page));
    return (int64_t)page;
}

/* A leaf and the runs of its entries copied; the move table gets the leaf. */
static int64_t compact_leaf(struct kv* s, struct kv_alloc* a, uint64_t* written, uint32_t old) {
    int64_t np = compact_page(s, a, written, 1);
    if (np < 0) {
        return np;
    }
    uint8_t* page = page_at(s, (uint32_t)np);
    memcpy(page, page_at(s, old), KV_PAGE_SIZE);
    const struct header* h = header_of(page);
    for (uint32_t i = 0; i < h->count; i++) {
        uint8_t*          n = node_at(page, i);
        struct leaf_node* l = (struct leaf_node*)n;
        if (!(l->flags & LEAF_OVERFLOW)) {
            continue;
        }
        uint8_t* at = n + NODE_HEADER + l->key_len;
        uint32_t run = load_u32(at);
        uint32_t pages = (l->val_len + HEADER_SIZE + KV_PAGE_SIZE - 1) / KV_PAGE_SIZE;
        int64_t  nr = compact_page(s, a, written, pages);
        if (nr < 0) {
            return nr;
        }
        memcpy(page_at(s, (uint32_t)nr), page_at(s, run), (uint64_t)pages * KV_PAGE_SIZE);
        store_u32(at, (uint32_t)nr);
    }
    s->move[old] = (uint32_t)np;
    return 0;
}

/* The tree at root copied to fresh pages, leaves first, with an explicit
 * stack; a page another root already had copied is shared again through
 * the move table. The new root page, or KV_E_FULL. */
static int64_t compact_tree(struct kv* s, struct kv_alloc* a, uint64_t* written, uint32_t root) {
    struct {
        uint32_t page;
        uint32_t next;
    } st[KV_DEPTH_MAX];
    uint32_t depth = 1;
    if (root == 0) {
        return 0;
    }
    if (s->move[root] != 0) {
        return s->move[root];
    }
    st[0].page = root;
    st[0].next = 0;
    /* Bound: every page is pushed once and popped once, every child
     * pointer followed once. */
    for (uint64_t steps = 0; depth > 0; steps++) {
        require(steps <= (uint64_t)4 * KV_PAGES_MAX, "kv: a compaction that does not end");
        uint8_t*             page = page_at(s, st[depth - 1].page);
        const struct header* h = header_of(page);
        if (h->kind == PAGE_LEAF) {
            int64_t r = compact_leaf(s, a, written, st[depth - 1].page);
            if (r < 0) {
                return r;
            }
            depth--;
            continue;
        }
        require(h->kind == PAGE_BRANCH && h->count > 0, "kv: a tree page of the wrong kind");
        if (st[depth - 1].next < h->count) {
            uint32_t child = branch_child(node_at(page, st[depth - 1].next));
            st[depth - 1].next++;
            if (s->move[child] == 0) {
                require(depth < KV_DEPTH_MAX, "kv: a tree deeper than KV_DEPTH_MAX");
                st[depth].page = child;
                st[depth].next = 0;
                depth++;
            }
            continue;
        }
        int64_t np = compact_page(s, a, written, 1); /* every child copied: this branch */
        if (np < 0) {
            return np;
        }
        uint8_t* copy = page_at(s, (uint32_t)np);
        memcpy(copy, page, KV_PAGE_SIZE);
        for (uint32_t i = 0; i < h->count; i++) {
            uint32_t moved = s->move[branch_child(node_at(page, i))];
            require(moved != 0, "kv: a child the compaction did not copy");
            branch_set_child(node_at(copy, i), moved);
        }
        s->move[st[depth - 1].page] = (uint32_t)np;
        depth--;
    }
    return s->move[root];
}

int64_t kv_compact(struct kv* s) {
    struct meta* m = meta_of(s);
    if (!s->writable) {
        return KV_E_READONLY;
    }
    if (s->writer.open || s->readers_open != 0) {
        return KV_E_BUSY;
    }
    int64_t admitted = prepare_meta(s);
    if (admitted < 0)
        return admitted;
    if (m->blocks < s->blocks)
        meta_adopt_blocks(m, s->blocks);
    struct kv_alloc a;
    uint64_t        written[KV_BLOCKS_MAX / 64] = { 0 };
    uint32_t        pages[KV_ROOTS_MAX];
    a.frontier = m->frontier;
    memcpy(a.free, m->free, sizeof a.free);
    memset(s->move, 0, sizeof s->move);
    for (uint32_t r = 0; r < KV_ROOTS_MAX; r++) {
        pages[r] = 0;
        if (m->roots[r].txn == 0) {
            continue;
        }
        int64_t np = compact_tree(s, &a, written, m->roots[r].page);
        if (np < 0) {
            meta_adopt_blocks(m, s->blocks); /* grown for nothing: free */
            return np;
        }
        pages[r] = (uint32_t)np;
    }
    if (alloc_left(&a) != 0)
        free_set(written, block_of(a.frontier)); /* allocations continue in this block */
    memset(a.free, 0, sizeof a.free);
    for (uint32_t b = 0; b < s->blocks; b++) {
        if (!free_test(written, b))
            free_set(a.free, b);
    }
    /* Include stale free blocks from older writers. Submit the whole set
     * before publishing roots: a refused discard leaves the old tree live. */
    int64_t err = kv_host_discard(s, a.free);
    if (err < 0) {
        meta_adopt_blocks(m, s->blocks);
        return err;
    }
    if (free_test(a.free, 0) && !pages_zero(page_at(s, 1), KV_PAGES_PER_BLOCK - 1))
        memset(page_at(s, 1), 0, KV_BLOCK_SIZE - KV_PAGE_SIZE);
    m->txn++;
    for (uint32_t r = 0; r < KV_ROOTS_MAX; r++) {
        if (m->roots[r].txn != 0)
            m->roots[r].page = pages[r];
    }
    m->frontier = a.frontier;
    memcpy(m->free, a.free, sizeof m->free);
    m->blocks = s->blocks;
    return (int64_t)m->txn;
}

/* ---- Verification ------------------------------------------------------------------- */

struct vframe {
    uint32_t       page;
    uint32_t       next; /* the child to visit next */
    const uint8_t* lo;   /* keys below are at least lo, when has_lo */
    const uint8_t* hi;   /* and below hi, when has_hi */
    uint32_t       lo_len;
    uint32_t       hi_len;
    uint32_t       has_lo;
    uint32_t       has_hi;
};

/* Every check returns NULL when it holds and the reason when it does not;
 * kv_verify keeps the reason in s->reason. */

/* A page the walk reaches: in the store, in a block not marked free, and
 * not reached before from this root. */
static const char* verify_reach(struct kv* s, const struct meta* m, uint32_t page) {
    if (page == 0 || page >= s->blocks * KV_PAGES_PER_BLOCK) {
        return "a page outside the store";
    }
    if (block_of(page) >= m->blocks) {
        return "a page in a block the meta page does not have";
    }
    if (free_test(m->free, block_of(page))) {
        return "a page in a block marked free";
    }
    if ((s->visited[page / 64] >> (page % 64)) & 1) {
        return "a page reached twice";
    }
    s->visited[page / 64] |= (uint64_t)1 << (page % 64);
    return NULL;
}

/* The header, slots and nodes of a branch or leaf: in range, the nodes
 * whole and packed without a gap or an overlap. */
static const char* verify_layout(uint8_t* page) {
    const struct header* h = header_of(page);
    const uint16_t*      sl = slots_of(page);
    uint64_t             cover[KV_PAGE_SIZE / 8 / 64] = { 0 };
    uint32_t             bytes = 0;
    if (h->kind != PAGE_BRANCH && h->kind != PAGE_LEAF) {
        return "a tree page of an unknown kind";
    }
    if (h->flags != 0 || h->zero != 0) {
        return "a page header's zero fields";
    }
    if (h->count == 0 || h->count > NODES_MAX) {
        return "a page's node count";
    }
    if (h->lower != HEADER_SIZE + 2 * h->count || h->upper < h->lower || h->upper > KV_PAGE_SIZE) {
        return "a page's lower or upper";
    }
    for (uint32_t i = 0; i < h->count; i++) {
        uint32_t off = sl[i];
        if (off % 8 != 0 || off < h->upper || off + NODE_HEADER > KV_PAGE_SIZE) {
            return "a slot outside the node area";
        }
        if (h->kind == PAGE_LEAF) {
            const struct leaf_node* leaf = (const struct leaf_node*)(page + off);
            if (!(leaf->flags & LEAF_OVERFLOW) && leaf->val_len > KV_INLINE_MAX)
                return "an inline value's length";
        }
        uint32_t size = node_size(h->kind, page + off);
        if (size < NODE_HEADER || off + size > KV_PAGE_SIZE) {
            return "a node past the page's end";
        }
        for (uint32_t u = off / 8; u < (off + size) / 8; u++) {
            if ((cover[u / 64] >> (u % 64)) & 1) {
                return "two nodes overlapping";
            }
            cover[u / 64] |= (uint64_t)1 << (u % 64);
        }
        bytes += size;
    }
    return bytes == (uint32_t)(KV_PAGE_SIZE - h->upper) ? NULL : "a gap in the node area";
}

/* The keys of a page: a branch's first node's empty, every other 1 to
 * KV_KEY_MAX bytes, ascending, inside the frame's bounds; a branch node's
 * zero word zero. */
static const char* verify_keys(uint8_t* page, const struct vframe* f) {
    const struct header* h = header_of(page);
    for (uint32_t i = 0; i < h->count; i++) {
        const uint8_t* n = node_at(page, i);
        uint32_t       klen = node_key_len(n);
        int            first = h->kind == PAGE_BRANCH && i == 0;
        if (first ? klen != 0 : (klen == 0 || klen > KV_KEY_MAX)) {
            return "a key's length";
        }
        if (h->kind == PAGE_BRANCH && ((const struct branch_node*)n)->zero != 0) {
            return "a branch node's zero word";
        }
        if (first) {
            continue;
        }
        if (f->has_lo && key_cmp(node_key(n), klen, f->lo, f->lo_len) < 0) {
            return "a key below its parent's bound";
        }
        if (f->has_hi && key_cmp(node_key(n), klen, f->hi, f->hi_len) >= 0) {
            return "a key at or above its parent's bound";
        }
        if (i > 0) {
            const uint8_t* prev = node_at(page, i - 1);
            if (key_cmp(node_key(prev), node_key_len(prev), node_key(n), klen) >= 0) {
                return "keys out of order";
            }
        }
    }
    return NULL;
}

int64_t kv_get_inline_snapshot(
    kv_read_block_fn read,
    void*            context,
    const uint8_t*   key,
    uint32_t         key_size,
    void*            out,
    uint32_t         size) {
    uint8_t* block;
    if (!read || !out || !key_ok(key, key_size) || size > KV_INLINE_MAX)
        return KV_E_INVALID;
    int64_t blocks = read(context, 0, &block);
    if (blocks < 0)
        return blocks;
    const struct meta* m = (const struct meta*)block;
    if (pages_zero(block, 1))
        return KV_E_NOTFOUND;
    if (blocks > KV_BLOCKS_MAX || !meta_ok(m, (uint32_t)blocks) || m->roots[0].flags)
        return KV_E_FORMAT;
    uint32_t pg = m->roots[0].page, limit = m->blocks * KV_PAGES_PER_BLOCK;
    if (!pg)
        return KV_E_NOTFOUND;
    const struct vframe unbounded = { 0 };
    for (uint32_t depth = 0; depth < KV_DEPTH_MAX; depth++) {
        if (!pg || pg >= limit)
            return KV_E_CORRUPT;
        int64_t n = read(context, block_of(pg), &block);
        if (n < 0)
            return n;
        uint8_t* page = block + (pg % KV_PAGES_PER_BLOCK) * KV_PAGE_SIZE;
        if (verify_layout(page) || verify_keys(page, &unbounded))
            return KV_E_CORRUPT;
        if (header_of(page)->kind == PAGE_BRANCH) {
            pg = branch_child(node_at(page, branch_index(page, key, key_size)));
            continue;
        }
        int      found;
        uint32_t i = page_lower_bound(page, key, key_size, &found);
        if (!found)
            return KV_E_NOTFOUND;
        const uint8_t*          node = node_at(page, i);
        const struct leaf_node* leaf = (const struct leaf_node*)node;
        if (leaf->flags || leaf->val_len != size)
            return KV_E_FORMAT;
        memcpy(out, node_key(node) + leaf->key_len, size);
        return 0;
    }
    return KV_E_CORRUPT;
}

/* The values of a leaf: flags known, lengths in their class, every page of
 * a run reached once and the run's header right. */
static const char* verify_values(struct kv* s, const struct meta* m, uint8_t* page) {
    const struct header* h = header_of(page);
    for (uint32_t i = 0; i < h->count; i++) {
        const struct leaf_node* l = (const struct leaf_node*)node_at(page, i);
        if ((l->flags & ~(uint16_t)LEAF_OVERFLOW) != 0) {
            return "a leaf node's flags";
        }
        if (l->val_len > KV_VALUE_MAX) {
            return "a value's length";
        }
        if (!(l->flags & LEAF_OVERFLOW)) {
            if (l->val_len > KV_INLINE_MAX) {
                return "an inline value too long";
            }
            continue;
        }
        if (l->val_len <= KV_INLINE_MAX) {
            return "a run for a value that fits inline";
        }
        uint32_t run = load_u32((const uint8_t*)l + NODE_HEADER + l->key_len);
        uint32_t pages = (l->val_len + HEADER_SIZE + KV_PAGE_SIZE - 1) / KV_PAGE_SIZE;
        for (uint32_t j = 0; j < pages; j++) {
            const char* why = run + j < run ? "a run past the store" : verify_reach(s, m, run + j);
            if (why != NULL) {
                return why;
            }
        }
        const struct header* rh = header_of(page_at(s, run));
        if (rh->kind != PAGE_OVERFLOW || rh->flags != 0 || rh->count != pages || rh->lower != 0
            || rh->upper != 0 || rh->zero != 0)
        {
            return "a run's header";
        }
    }
    return NULL;
}

/* The child at f->next of the branch at f pushed as the frame at c. */
static void verify_push(uint8_t* page, const struct vframe* f, struct vframe* c, uint32_t child) {
    const struct header* h = header_of(page);
    const uint8_t*       n = node_at(page, f->next);
    memset(c, 0, sizeof *c);
    c->page = child;
    if (f->next == 0) {
        c->lo = f->lo;
        c->lo_len = f->lo_len;
        c->has_lo = f->has_lo;
    } else {
        c->lo = node_key(n);
        c->lo_len = node_key_len(n);
        c->has_lo = 1;
    }
    if (f->next + 1 < h->count) {
        const uint8_t* nn = node_at(page, f->next + 1);
        c->hi = node_key(nn);
        c->hi_len = node_key_len(nn);
        c->has_hi = 1;
    } else {
        c->hi = f->hi;
        c->hi_len = f->hi_len;
        c->has_hi = f->has_hi;
    }
}

/* One root's tree, depth first with an explicit stack: every leaf at one
 * depth, every page reached once. NULL or the reason. */
static const char* verify_root(struct kv* s, const struct meta* m, uint32_t root) {
    struct vframe st[KV_DEPTH_MAX];
    uint32_t      depth = 1;
    int64_t       leaf_depth = -1;
    const char*   why;
    memset(s->visited, 0, sizeof s->visited);
    if (root == 0) {
        return NULL;
    }
    if ((why = verify_reach(s, m, root)) != NULL) {
        return why;
    }
    memset(&st[0], 0, sizeof st[0]);
    st[0].page = root;
    /* Bound: every page is pushed once and popped once, and every child
     * pointer followed once. */
    for (uint64_t steps = 0; depth > 0; steps++) {
        if (steps > (uint64_t)4 * KV_PAGES_MAX) {
            return "a walk that does not end";
        }
        struct vframe*       f = &st[depth - 1];
        uint8_t*             page = page_at(s, f->page);
        const struct header* h = header_of(page);
        if (f->next == 0) {
            if ((why = verify_layout(page)) != NULL || (why = verify_keys(page, f)) != NULL) {
                return why;
            }
            if (h->kind == PAGE_LEAF) {
                if ((why = verify_values(s, m, page)) != NULL) {
                    return why;
                }
                if (leaf_depth >= 0 && leaf_depth != (int64_t)depth) {
                    return "leaves at two depths";
                }
                leaf_depth = (int64_t)depth;
                depth--;
                continue;
            }
        }
        if (f->next >= h->count) {
            depth--;
            continue;
        }
        if (depth >= KV_DEPTH_MAX) {
            return "a tree deeper than KV_DEPTH_MAX";
        }
        uint32_t child = branch_child(node_at(page, f->next));
        if ((why = verify_reach(s, m, child)) != NULL) {
            return why;
        }
        verify_push(page, f, &st[depth], child);
        f->next++;
        depth++;
    }
    return NULL;
}

int64_t kv_verify(struct kv* s) {
    const struct meta* m = meta_of(s);
    s->reason = NULL;
    if (!meta_ok(m, s->blocks)) {
        s->reason = "the meta page";
        return KV_E_CORRUPT;
    }
    for (uint32_t r = 0; r < KV_ROOTS_MAX; r++) {
        if (m->roots[r].txn == 0) {
            continue;
        }
        const char* why = verify_root(s, m, m->roots[r].page);
        if (why != NULL) {
            s->reason = why;
            return KV_E_CORRUPT;
        }
    }
    return 0;
}
