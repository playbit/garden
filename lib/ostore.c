/* lib/ostore.c: the object store, format version 7; lib/ostore.h says what
 * it is and the format in brief. Freestanding: memcpy, memset and memcmp
 * from whoever links it, SHA-256 from lib/sha256.c. */
#include "lib/ostore_private.h"

#include <stddef.h>

#include "lib/sha256.h"

void* memcpy(void* restrict dst, const void* restrict src, size_t n);
void* memset(void* dst, int c, size_t n);
int   memcmp(const void* a, const void* b, size_t n);

/* Bedrock is built with -fno-builtin, so that a call to memcpy is the call
 * written; the core copies and compares a word, a hash, an entry, sizes
 * the compiler knows, which it expands in place only when they are named
 * as its builtins. As calls they were a call every eight bytes of a page
 * that is_zero read and a byte loop every hash compared. A size it does
 * not know is still a call to the embedder's function. */
#define memcpy(d, s, n) __builtin_memcpy(d, s, n)
#define memset(d, c, n) __builtin_memset(d, c, n)
#define memcmp(a, b, n) __builtin_memcmp(a, b, n)

#define PAGE   OSTORE_PAGE_SIZE
#define BLOCK  OSTORE_BLOCK_PAGES
#define HASH   OSTORE_HASH_SIZE
#define FANOUT OSTORE_FREE_FANOUT

#define SB_MAGIC   0x524F54534E445247ull /* "GRDNSTOR", as version 2 */
#define NO_EXTENT  (~0ull)
#define DENSE_HASH (BLOCK * HASH) /* a dense node's hashes, then its places */

#define FLUSH_IDLE    0
#define FLUSH_WRITING 1 /* begun: the fl_* fields are the writer's */
#define FLUSH_WRITTEN 2 /* on the drive; the end is to come */

/* What a page of a block being written becomes. */
#define PAGE_SAME 0 /* its place stays */
#define PAGE_OWN  1 /* written at a new place */
#define PAGE_ZERO 2 /* zeros: no place */

/* What a pointer may be at a position (ptr_ok). */
#define CTX_PAGE1 0 /* a data page of an object: one place */
#define CTX_PAGE2 1 /* a page of object 0 or 1: two places */
#define CTX_L1    2 /* a block of an object: a level-1 node of one place a child, or whole */
#define CTX_UPPER 3 /* a node above level 1 */
#define CTX_TABLE 4 /* object 0's or 1's level-1 node: two places a child */

/* What a relative holds of a path (rel_walk). */
#define HOLDS_NONE 0 /* nothing at the position */
#define HOLDS_ALL  1 /* what the object had there, all of it; or a node could not be read */
#define HOLDS_SOME 2 /* its own pointer at the position, in *x */

/* What a page of the bitmap has bits for among the released (s->released). */
#define REL_NEXT  1 /* in next, released by the next flush to begin */
#define REL_PRIOR 2 /* in prior, released by the flush in flight */
#define REL_PLAN  4 /* both bits, ownership unchanged until the publisher decides */

struct super { /* a superblock, 4,096 bytes */
    uint64_t          magic;
    uint64_t          version;
    uint64_t          generation;
    uint64_t          identity[2];
    uint64_t          pages;
    struct ostore_ptr objects; /* object 0's top */
    uint64_t          objects_height;
    uint64_t          objects_size;
    uint8_t           free_hash[HASH]; /* the free-space area's top entry */
    uint64_t          free_home;
    uint64_t          free_pages; /* zeros in the bitmap it names */
    uint64_t          deleting;   /* the dying list's first record, 0 for none */
    uint8_t           hash[HASH]; /* of the superblock with this field zero */
    uint8_t           zero[PAGE - 208];
};

_Static_assert(sizeof(struct super) == PAGE, "a superblock is a page");
_Static_assert(offsetof(struct super, hash) == 176, "the superblock's hash is at 176");
_Static_assert(sizeof(struct ostore_ptr) == 56, "a pointer is 56 bytes");
_Static_assert(sizeof(struct ostore_record) == 256, "a record is 256 bytes");
_Static_assert(offsetof(struct ostore_record, dying) == 152, "a record's dying link is at 152");
_Static_assert(
    OSTORE_OWED_STEP >= OSTORE_OWED(4) && OSTORE_OWED_STEP >= OSTORE_OWED_DELETE,
    "a step is admitted for the most it marks: a record freed, a record marked");
_Static_assert(sizeof(struct ostore_head) == 256, "record 0 is a record's size");
_Static_assert(sizeof(struct ostore_bucket) == PAGE, "a bucket is a page");
_Static_assert(sizeof(struct ostore_entry) == 40, "a free-space entry is 40 bytes");
_Static_assert(FANOUT * sizeof(struct ostore_entry) <= PAGE, "a hash page's entries fit it");
_Static_assert(OSTORE_SPARSE1_MAX * 48 <= PAGE && (OSTORE_SPARSE1_MAX + 1) * 48 > PAGE, "85 of 48");
_Static_assert(OSTORE_SPARSE2_MAX * 56 <= PAGE && (OSTORE_SPARSE2_MAX + 1) * 56 > PAGE, "73 of 56");
_Static_assert(OSTORE_UPPER_SPARSE_MAX * 64 == PAGE, "64 of 64");
_Static_assert(DENSE_HASH + BLOCK * 8 == 5 * PAGE, "a dense level-1 node is 5 pages");
_Static_assert(
    DENSE_HASH + BLOCK * 24 == OSTORE_NODE_PAGES * PAGE, "a dense node above level 1 is 7 pages");
_Static_assert(
    OSTORE_OWN_FAN1 == OSTORE_SPARSE2_MAX && OSTORE_OWN_FAN == OSTORE_UPPER_SPARSE_MAX,
    "a node of object 0 or 1 is one sparse page");
_Static_assert(OSTORE_PREFETCH >= 5, "a dense level-one node fits the read window");

/* ---- Small things ----------------------------------------------------- */

/* Whether two hashes are equal: four words, with no call, which memcmp
 * would be in Bedrock (above). */
static int hash_eq(const void* a, const void* b) {
    const uint8_t* x = a;
    const uint8_t* y = b;
    uint64_t       d = 0;
    for (uint32_t i = 0; i < HASH; i += 8) {
        uint64_t p;
        uint64_t q;
        memcpy(&p, x + i, 8);
        memcpy(&q, y + i, 8);
        d |= p ^ q;
    }
    return d == 0;
}

static void need(const struct ostore* s, int ok, const char* what) {
    if (!ok) {
        ostore_host_fail(s->dev, what);
    }
}

/* Whether n bytes are zeros, a word at a time, stopping at the first that
 * is not: a page that is not zeros is known by its first bytes. */
static int is_zero(const void* p, uint64_t n) {
    const uint8_t* b = p;
    uint64_t       any = 0;
    uint64_t       i = 0;
    for (; i + 8 <= n && any == 0; i += 8) { /* Bound: n */
        memcpy(&any, b + i, 8);
    }
    for (; i < n && any == 0; i++) {
        any = b[i];
    }
    return any == 0;
}

static uint64_t pg(uint64_t place) {
    return place & OSTORE_PLACE_PAGE;
}

static uint32_t form_of(uint64_t place) {
    return (uint32_t)(place >> 60);
}

static uint64_t mk(uint32_t form, uint64_t page) {
    return (uint64_t)form << 60 | page;
}

static uint32_t form_pages(uint32_t form) {
    switch (form) {
        case OSTORE_FORM_PAGE:
        case OSTORE_FORM_SPARSE1:
        case OSTORE_FORM_SPARSE2:
        case OSTORE_FORM_UPPER_SPARSE: return 1;
        case OSTORE_FORM_DENSE1:       return 5;
        case OSTORE_FORM_UPPER_DENSE:  return OSTORE_NODE_PAGES;
        case OSTORE_FORM_WHOLE:        return BLOCK;
        default:                       return 0;
    }
}

/* A node above level 1: two places and a check a child. */
static int upper(uint32_t form) {
    return form == OSTORE_FORM_UPPER_SPARSE || form == OSTORE_FORM_UPPER_DENSE;
}

static int two_places(uint32_t form) {
    return form == OSTORE_FORM_SPARSE2 || upper(form);
}

static int sparse(uint32_t form) {
    return form == OSTORE_FORM_SPARSE1 || form == OSTORE_FORM_SPARSE2
        || form == OSTORE_FORM_UPPER_SPARSE;
}

/* A sparse node's entry: its index, six zero bytes, its places, its check
 * above level 1, its hash. */
static uint32_t entry_size(uint32_t form) {
    return form == OSTORE_FORM_SPARSE1 ? 48 : form == OSTORE_FORM_SPARSE2 ? 56 : 64;
}

static uint32_t popcount(uint64_t v) {
    v = v - ((v >> 1) & 0x5555555555555555ull);
    v = (v & 0x3333333333333333ull) + ((v >> 2) & 0x3333333333333333ull);
    v = (v + (v >> 4)) & 0x0f0f0f0f0f0f0f0full;
    return (uint32_t)((v * 0x0101010101010101ull) >> 56);
}

static int bit(const uint64_t* m, uint64_t p) {
    return (int)((m[p >> 6] >> (p & 63)) & 1);
}

static void bit_set(uint64_t* m, uint64_t p) {
    m[p >> 6] |= 1ull << (p & 63);
}

static void bit_clear(uint64_t* m, uint64_t p) {
    m[p >> 6] &= ~(1ull << (p & 63));
}

static int zero_at(const struct ostore* s, const struct ostore_ptr* x, uint32_t level) {
    return hash_eq(x->hash, s->zero_hash[level]);
}

static void set_zero(const struct ostore* s, struct ostore_ptr* x, uint32_t level) {
    memcpy(x->hash, s->zero_hash[level], HASH);
    x->place[0] = 0;
    x->place[1] = 0;
    x->check = 0;
}

/* Two pointers to one write: the same places, and some. */
static int same_places(const struct ostore_ptr* a, const struct ostore_ptr* b) {
    return a->place[0] != 0 && a->place[0] == b->place[0] && a->place[1] == b->place[1];
}

/* The lowest height that covers size pages. */
static uint32_t height_for(uint64_t size) {
    if (size <= BLOCK) {
        return 1;
    }
    if (size <= 1ull << 18) {
        return 2;
    }
    return size <= 1ull << 27 ? 3 : 4;
}

static uint64_t blocks_of(const struct ostore_record* r) {
    return (r->size + BLOCK - 1) / BLOCK;
}

/* The first block of the position pos of level l: a node there covers
 * 512^(l-1) blocks. */
static uint64_t block_at(uint64_t pos, uint32_t l) {
    return pos << (9 * (l - 1));
}

static uint64_t pos_at(uint64_t block, uint32_t l) {
    return block >> (9 * (l - 1));
}

/* The child of the level-l node on block's path that leads to it. */
static uint32_t child_of(uint64_t block, uint32_t l) {
    return (uint32_t)((block >> (9 * (l - 2))) & (BLOCK - 1));
}

static void report(struct ostore* s, uint32_t kind, uint64_t place, const char* what) {
    s->problems++;
    ostore_host_report(s->dev, kind, place, what);
}

/* ---- The device ------------------------------------------------------- */

static void dev_read(struct ostore* s, uint64_t page, void* buf, uint64_t n) {
    need(s, n > 0 && page < s->pages && n <= s->pages - page, "store: a read outside the device");
    ostore_host_read(s->dev, page, buf, n);
}

static void dev_write(struct ostore* s, uint64_t page, const void* buf, uint64_t n) {
    need(s, n > 0 && page < s->pages && n <= s->pages - page, "store: a write outside the device");
    ostore_host_write(s->dev, page, buf, n);
}

/* A size the format takes for a volume: a power of two within the
 * limits, so a whole number of extents and of bitmap pages, and the end
 * of a volume is found among a few sizes (recorded_pages). */
static int size_ok(uint64_t pages) {
    return pages >= OSTORE_DEVICE_MIN && pages <= OSTORE_DEVICE_MAX && (pages & (pages - 1)) == 0;
}

/* The free-space area's items for a volume of a size the format takes: a
 * bitmap page per 32,768 pages, then levels of hash pages, each a
 * hundred-and-second of the one below rounded up, until a level is one
 * page; each level's first item and count, and how many levels. The
 * items. Bound: OSTORE_FREE_LEVELS, which covers OSTORE_DEVICE_MAX. */
static uint32_t area_items(uint64_t pages, uint32_t* first, uint32_t* count, uint32_t* levels) {
    uint32_t n = (uint32_t)(pages / OSTORE_BITMAP_BITS);
    uint32_t items = 0;
    uint32_t l = 0;
    for (; l < OSTORE_FREE_LEVELS; l++) {
        first[l] = items;
        count[l] = n;
        items += n;
        if (n == 1) {
            break;
        }
        n = (n + FANOUT - 1) / FANOUT;
    }
    *levels = l + 1;
    return items;
}
_Static_assert(
    OSTORE_DEVICE_MAX / OSTORE_BITMAP_BITS <= (uint64_t)FANOUT * FANOUT * FANOUT,
    "four levels of the free space cover the largest volume");

/* The layout from the volume's size: the free-space area's items, its two
 * copies one after the other before the superblocks' second copies, and
 * the pages given out by the bit from page 2 to them. 0 when the size is
 * not one the format takes. */
static int layout(struct ostore* s, uint64_t pages) {
    if (!size_ok(pages)) {
        return 0;
    }
    s->pages = pages;
    s->extents = pages / BLOCK;
    s->bitmap_pages = (uint32_t)(pages / OSTORE_BITMAP_BITS);
    s->items = area_items(pages, s->level_first, s->level_count, &s->free_levels);
    s->area_first = 2;
    s->area_end = pages - 2 - 4 * (uint64_t)s->items;
    /* What a cell's operation leaves free beside what the next flush is
     * owed: a sixty-fourth, which no flush takes from (room_for) and which
     * a delete, a birth and a step go into, down to OSTORE_FLOOR
     * (room_floor). */
    _Static_assert(OSTORE_DEVICE_MIN / 64 > OSTORE_FLOOR, "the reserve is more than the floor");
    s->reserve = pages / 64;
    return 1;
}

/* The hash of a page of zeros, and of 512 of each level's below. */
static void zero_hashes(struct ostore* s) {
    memset(s->nenc, 0, PAGE);
    sha256(s->nenc, PAGE, s->zero_hash[0]);
    for (uint32_t l = 1; l <= OSTORE_LEVELS; l++) {
        struct sha256 h;
        sha256_init(&h);
        for (uint32_t i = 0; i < BLOCK; i++) {
            sha256_update(&h, s->zero_hash[l - 1], HASH);
        }
        sha256_final(&h, s->zero_hash[l]);
    }
}

/* ---- Free space ------------------------------------------------------- */

/* n pages from page taken: in use from now. */
static void take(struct ostore* s, uint64_t page, uint64_t n) {
    for (uint64_t i = 0; i < n; i++) {
        uint64_t p = page + i;
        need(
            s,
            p >= s->area_first && p < s->area_end && !bit(s->live, p),
            "store: a page given out twice or outside the area");
        bit_set(s->live, p);
        s->efree[p / BLOCK]--;
        s->bitmap_dirty[p / OSTORE_BITMAP_BITS] = 1;
    }
    s->free_pages -= n;
}

/* Pages no superblock can name: free at once. */
static void give_back(struct ostore* s, uint64_t page, uint64_t n) {
    for (uint64_t i = 0; i < n; i++) {
        uint64_t p = page + i;
        need(
            s,
            p >= s->area_first && p < s->area_end && bit(s->live, p) && !bit(s->next, p)
                && !bit(s->prior, p) && !bit(s->temporary, p),
            "store: a page given back that was not taken");
        bit_clear(s->live, p);
        s->efree[p / BLOCK]++;
        s->bitmap_dirty[p / OSTORE_BITMAP_BITS] = 1;
    }
    s->free_pages += n;
}

/* Live pages cannot be retired by two flushes. Use the intersection as
 * a reversible mark. Temporary identifies a promotion, otherwise the
 * last owner is retiring. Neither the counts nor durable view change. */
static void propose(struct ostore* s, uint64_t page, uint64_t n, int promote) {
    need(s, s->plan->state == OSTORE_BUILD, "store: change after decision");
    for (uint64_t p = page; p < page + n; p++) {
        need(
            s,
            p >= s->area_first && p < s->area_end && bit(s->live, p) && !bit(s->next, p)
                && !bit(s->prior, p) && bit(s->temporary, p) == promote,
            "store: conflicting ownership proposal");
        bit_set(s->next, p);
        bit_set(s->prior, p);
        uint32_t b = (uint32_t)(p / OSTORE_BITMAP_BITS);
        s->released[b] |= REL_PLAN;
        if (b < s->plan->bitmap)
            s->plan->bitmap = b;
        if (b >= s->plan->end)
            s->plan->end = b + 1;
    }
}

/* Pages no committed tree names any more: retire at the end of the next
 * flush to begin (prior 0), or of the one beginning (prior 1), since until
 * then a superblock on the drive names a tree that holds them. The
 * distinction is version 2's extent_pending, a page at a time. */
static void release(struct ostore* s, uint64_t page, uint64_t n, int prior) {
    if (s->plan && !prior) {
        propose(s, page, n, 0);
        return;
    }
    for (uint64_t i = 0; i < n; i++) {
        uint64_t p = page + i;
        need(
            s,
            p >= s->area_first && p < s->area_end && bit(s->live, p) && !bit(s->next, p)
                && !bit(s->prior, p) && !bit(s->temporary, p),
            "store: a place released twice or never taken");
        bit_set(prior ? s->prior : s->next, p);
        s->bitmap_dirty[p / OSTORE_BITMAP_BITS] = 1;
        s->released[p / OSTORE_BITMAP_BITS] |= prior ? REL_PRIOR : REL_NEXT;
    }
    if (prior) {
        s->prior_pages += n;
    } else {
        s->next_pages += n;
    }
    s->changed = 1;
}

/* Both copies of a node, or a page of object 0 or 1. */
static void release_ptr(struct ostore* s, const struct ostore_ptr* x, int prior) {
    uint32_t form = form_of(x->place[0]);
    need(s, form != OSTORE_FORM_WHOLE, "store: a whole block released as one");
    for (uint32_t c = 0; c < 2; c++) {
        if (x->place[c] != 0) {
            release(s, pg(x->place[c]), form_pages(form), prior);
        }
    }
}

/* In extent e, the first free range of want pages, or the longest: its
 * length, 0 for none, and its start. */
static uint32_t extent_range(const struct ostore* s, uint64_t e, uint32_t want, uint64_t* start) {
    uint64_t base = e * BLOCK;
    uint32_t best = 0;
    uint32_t run = 0;
    for (uint32_t i = 0; i < BLOCK; i++) {
        uint64_t p = base + i;
        if ((i & 63) == 0 && s->live[p >> 6] == ~0ull) {
            run = 0;
            i += 63;
            continue;
        }
        if (bit(s->live, p)) {
            run = 0;
            continue;
        }
        run++;
        if (run > best) {
            best = run;
            *start = p + 1 - run;
            if (best >= want) {
                break;
            }
        }
    }
    return best;
}

/* A free range for n pages (at most an extent), not in extent avoid:
 * partly used extents first, from the cursor, so that wholly free ones
 * stay for blocks written whole, then a wholly free one; else, unless
 * exact, the longest range there is. Its length, 0 when there is none. */
static uint32_t find_range(
    struct ostore* s, uint64_t* cursor, uint32_t n, uint64_t avoid, int exact, uint64_t* start) {
    need(s, n > 0 && n <= BLOCK, "store: a range of more than an extent");
    uint64_t whole = NO_EXTENT;
    uint32_t best = 0;
    uint64_t best_at = 0;
    uint64_t best_e = 0;
    for (uint64_t k = 0; k < s->extents; k++) {
        uint64_t e = (*cursor + k) % s->extents;
        uint32_t f = s->efree[e];
        if (e == avoid || f == 0) {
            continue;
        }
        if (f == BLOCK) {
            whole = whole == NO_EXTENT ? e : whole;
            continue;
        }
        if (f < n && (exact || f <= best)) {
            continue;
        }
        uint64_t at = 0;
        uint32_t len = extent_range(s, e, n, &at);
        if (len >= n) {
            *cursor = e;
            *start = at;
            return n;
        }
        if (len > best) {
            best = len;
            best_at = at;
            best_e = e;
        }
    }
    if (whole != NO_EXTENT) {
        *cursor = whole;
        *start = whole * BLOCK;
        return n;
    }
    if (exact || best == 0) {
        return 0;
    }
    *cursor = best_e;
    *start = best_at;
    return best;
}

/* A wholly free extent, or NO_EXTENT. */
static uint64_t find_whole(const struct ostore* s) {
    for (uint64_t k = 0; k < s->extents; k++) {
        uint64_t e = (s->run_cursor + k) % s->extents;
        if (s->efree[e] == BLOCK) {
            return e;
        }
    }
    return NO_EXTENT;
}

/* A private leaf borrows only from its committed base. New pages and
 * both node copies stay live across every flush, but no bitmap on the
 * drive owns them. Promotion may follow a flush that cleared dirty. */
enum lifetime { STAGE, PROMOTE, ABANDON, PROPOSE };

static void temporary_range(struct ostore* s, uint64_t page, uint32_t n, enum lifetime how) {
    if (how == PROPOSE) {
        propose(s, page, n, 1);
        return;
    }
    for (uint64_t p = page; p < page + n; p++) {
        need(
            s,
            bit(s->live, p) && !bit(s->next, p) && !bit(s->prior, p)
                && bit(s->temporary, p) == (how != STAGE),
            "store: inconsistent temporary ownership");
        if (how == STAGE) {
            bit_set(s->temporary, p);
            s->temporary_pages++;
        } else {
            bit_clear(s->temporary, p);
            s->temporary_pages--;
            s->bitmap_dirty[p / OSTORE_BITMAP_BITS] = 1;
        }
    }
    if (how == ABANDON)
        give_back(s, page, n);
}

/* Each pair is held at its owner until the node is written. A failed
 * search returns every page taken here, including a lone first copy. */
static int pairs_take(struct ostore* s, struct ostore_pair* pairs, uint32_t n, uint32_t len) {
    for (uint32_t i = 0; i < n; i++) {
        uint64_t* at = pairs[i].page;
        if (find_range(s, &s->run_cursor, len, NO_EXTENT, 1, &at[0]) == len) {
            take(s, at[0], len);
            if (find_range(s, &s->copy_cursor, len, at[0] / BLOCK, 1, &at[1]) == len) {
                take(s, at[1], len);
                continue;
            }
            give_back(s, at[0], len);
        }
        for (uint32_t j = 0; j < i; j++) {
            give_back(s, pairs[j].page[0], len);
            give_back(s, pairs[j].page[1], len);
        }
        memset(pairs, 0, n * sizeof *pairs);
        return 0;
    }
    for (uint32_t i = 0; i < n; i++)
        for (uint32_t c = 0; c < 2; c++)
            temporary_range(s, pairs[i].page[c], len, STAGE);
    return 1;
}

/* Spend a leaf's reserved pair. Upper pairs stay with a prepared path. */
static void node_begin(struct ostore* s, struct ostore_pair* pair) {
    uint32_t len = OSTORE_NODE_PAGES;
    for (uint32_t c = 0; c < 2; c++) {
        uint64_t p = pair->page[c];
        need(s, p && !s->node_range[c].pages, "store: missing or overlapping node reservation");
        temporary_range(s, p, len, PROMOTE);
        s->node_range[c] = (struct ostore_range){ p, len, 0 };
        pair->page[c] = 0;
    }
}

static void node_end(struct ostore* s) {
    for (uint32_t c = 0; c < 2; c++) {
        struct ostore_range* r = &s->node_range[c];
        if (r->used < r->pages)
            give_back(s, r->page + r->used, r->pages - r->used);
        *r = (struct ostore_range){ 0 };
    }
}

/* The two places of a node of len pages, from the next pair: the first at
 * first when the caller placed it there (a block's node at its run),
 * else the pair's first range; the second in a range of another extent. */
static void node_places(struct ostore* s, uint32_t len, uint64_t first, uint64_t out[2]) {
    struct ostore_range* a = &s->node_range[0];
    struct ostore_range* b = &s->node_range[1];
    need(s, len <= a->pages && len <= b->pages, "store: a node longer than its range");
    if (first == 0) {
        a->used = len;
        b->used = len;
        out[0] = a->page;
        out[1] = b->page;
        return;
    }
    struct ostore_range* r = a->page / BLOCK != first / BLOCK ? a : b;
    r->used = len;
    out[0] = first;
    out[1] = r->page;
}

/* Places for n single pages in runs from the cursor, page i not in the
 * extent of avoid[i] when avoid is given: a flush's pages, which were
 * counted and left free above the floor, so that each is found, outside
 * any one extent too ("What the next flush owes", below). */
static void place_pages(
    struct ostore* s, uint64_t* cursor, uint32_t n, const uint64_t* avoid, uint64_t* out) {
    uint32_t i = 0;
    for (uint32_t turn = 0; turn < n && i < n; turn++) { /* Bound: a page a turn at least */
        uint64_t ax = avoid != NULL ? avoid[i] / BLOCK : NO_EXTENT;
        uint32_t want = 1;
        while (i + want < n && want < BLOCK && (avoid == NULL || avoid[i + want] / BLOCK == ax)) {
            want++;
        }
        uint64_t at = 0;
        uint32_t got = find_range(s, cursor, want, ax, 0, &at);
        need(s, got > 0, "store: no free page for the flush");
        take(s, at, got);
        for (uint32_t j = 0; j < got; j++) {
            out[i + j] = at + j;
        }
        i += got;
    }
    need(s, i == n, "store: the flush's pages not placed");
}

/* ---- Nodes ------------------------------------------------------------ */

/* Whether a pointer is one the format lets stand at a level in a context:
 * the zero hash and nothing else; or a known child with no place, which
 * the format can say and nothing here writes; or a form that fits, its
 * pages inside the area, the two copies of a node in different extents,
 * and a check only where it points to a node. What a place holds is not
 * judged here but where it is read, by its hash and a node's check. */
static int ptr_ok(
    const struct ostore* s, const struct ostore_ptr* x, uint32_t level, uint32_t ctx) {
    if (zero_at(s, x, level) || x->place[0] == 0) {
        return x->place[0] == 0 && x->place[1] == 0 && x->check == 0;
    }
    uint32_t f = form_of(x->place[0]);
    int      fits = 0;
    switch (ctx) {
        case CTX_PAGE1:
        case CTX_PAGE2: fits = f == OSTORE_FORM_PAGE; break;
        case CTX_L1:
            fits = f == OSTORE_FORM_SPARSE1 || f == OSTORE_FORM_DENSE1
                || (f == OSTORE_FORM_WHOLE && pg(x->place[0]) % BLOCK == 0);
            break;
        case CTX_UPPER: fits = upper(f); break;
        case CTX_TABLE: fits = f == OSTORE_FORM_SPARSE2; break;
        default:        break;
    }
    uint64_t n = form_pages(f);
    uint64_t p = pg(x->place[0]);
    if (!fits || p < s->area_first || p > s->area_end - n) {
        return 0;
    }
    int node = f != OSTORE_FORM_PAGE && f != OSTORE_FORM_WHOLE;
    if (!node && x->check != 0) {
        return 0;
    }
    if (!node && ctx != CTX_PAGE2) {
        return x->place[1] == 0;
    }
    uint64_t q = pg(x->place[1]);
    return form_of(x->place[1]) == f && q >= s->area_first && q <= s->area_end - n
        && p / BLOCK != q / BLOCK;
}

/* The context of a node's children by its level and form, and by whether
 * it is a node of object 0 or 1 (own), whose level-1 nodes have two places
 * a child. */
static uint32_t child_ctx(uint32_t level, uint32_t form, int own) {
    if (level == 1) {
        return two_places(form) ? CTX_PAGE2 : CTX_PAGE1;
    }
    if (level == 2) {
        return own ? CTX_TABLE : CTX_L1;
    }
    return CTX_UPPER;
}

/* A node's hash: of its 512 children's hashes in order, gathered into
 * one buffer for one call. */
static void node_hash(struct ostore* s, const struct ostore_node* n, uint8_t out[HASH]) {
    for (uint32_t i = 0; i < BLOCK; i++) {
        memcpy(s->hashes[i], n->child[i].hash, HASH);
    }
    sha256(s->hashes, sizeof s->hashes, out);
}

/* A sparse node's bytes into n: entries sorted by index, six zero bytes
 * each, a zero entry or the page's end after the last, then zeros. */
static int sparse_decode(
    const struct ostore* s,
    const uint8_t*       b,
    uint32_t             form,
    uint32_t             level,
    int                  own,
    struct ostore_node*  n) {
    uint32_t es = entry_size(form);
    uint32_t ctx = child_ctx(level, form, own);
    uint32_t k = 0;
    int64_t  last = -1;
    for (; k < PAGE / es; k++) {
        const uint8_t* e = b + (uint64_t)k * es;
        if (is_zero(e, es)) {
            break;
        }
        uint16_t idx = 0;
        memcpy(&idx, e, 2);
        if ((int64_t)idx <= last || idx >= BLOCK || !is_zero(e + 2, 6)) {
            return 0;
        }
        struct ostore_ptr* c = &n->child[idx];
        memcpy(&c->place[0], e + 8, 8);
        if (two_places(form)) {
            memcpy(&c->place[1], e + 16, 8);
        }
        if (upper(form)) {
            memcpy(&c->check, e + 24, 8);
        }
        memcpy(c->hash, e + es - HASH, HASH);
        if (zero_at(s, c, level - 1) || !ptr_ok(s, c, level - 1, ctx)) {
            return 0;
        }
        last = idx;
    }
    return is_zero(b + (uint64_t)k * es, PAGE - (uint64_t)k * es);
}

/* A node's bytes in a form into n, its shape and every child's pointer
 * checked: 1 when it is a node of that form. Its sums are the caller's. */
static int node_decode(
    const struct ostore* s,
    const uint8_t*       b,
    uint32_t             form,
    uint32_t             level,
    int                  own,
    struct ostore_node*  n) {
    for (uint32_t i = 0; i < BLOCK; i++) {
        set_zero(s, &n->child[i], level - 1);
    }
    if (sparse(form)) {
        return sparse_decode(s, b, form, level, own, n);
    }
    uint32_t ctx = child_ctx(level, form, own);
    for (uint32_t i = 0; i < BLOCK; i++) {
        struct ostore_ptr* c = &n->child[i];
        memcpy(c->hash, b + (uint64_t)i * HASH, HASH);
        memcpy(&c->place[0], b + DENSE_HASH + (uint64_t)i * 8, 8);
        if (upper(form)) {
            memcpy(&c->place[1], b + DENSE_HASH + BLOCK * 8 + (uint64_t)i * 8, 8);
            memcpy(&c->check, b + DENSE_HASH + BLOCK * 16 + (uint64_t)i * 8, 8);
        }
        if (!ptr_ok(s, c, level - 1, ctx)) {
            return 0;
        }
    }
    return 1;
}

/* n encoded into out, sparse when its children that are not zero fit a
 * page, else dense: at level 1 with one place a child, or two for object
 * 0's or 1's (table); above level 1 with two places and a check a child.
 * A node of object 0 or 1 is always sparse. Its form. */
static uint32_t node_encode(
    const struct ostore* s, const struct ostore_node* n, uint32_t level, int table, uint8_t* out) {
    uint32_t form =
        level > 1 ? OSTORE_FORM_UPPER_SPARSE
        : table   ? OSTORE_FORM_SPARSE2
                  : OSTORE_FORM_SPARSE1;
    uint32_t max = PAGE / entry_size(form);
    uint32_t count = 0;
    for (uint32_t i = 0; i < BLOCK; i++) {
        count += !zero_at(s, &n->child[i], level - 1);
    }
    if (count > max) {
        need(s, !table, "store: a node of object 0 or 1 not one page");
        form = level > 1 ? OSTORE_FORM_UPPER_DENSE : OSTORE_FORM_DENSE1;
    } else {
        memset(out, 0, PAGE);
    }
    uint32_t es = entry_size(form);
    uint32_t k = 0;
    for (uint32_t i = 0; i < BLOCK; i++) {
        const struct ostore_ptr* c = &n->child[i];
        if (!sparse(form)) {
            memcpy(out + (uint64_t)i * HASH, c->hash, HASH);
            memcpy(out + DENSE_HASH + (uint64_t)i * 8, &c->place[0], 8);
            if (upper(form)) {
                memcpy(out + DENSE_HASH + BLOCK * 8 + (uint64_t)i * 8, &c->place[1], 8);
                memcpy(out + DENSE_HASH + BLOCK * 16 + (uint64_t)i * 8, &c->check, 8);
            }
        } else if (!zero_at(s, c, level - 1)) {
            uint8_t* e = out + (uint64_t)k++ * es;
            uint16_t idx = (uint16_t)i;
            memcpy(e, &idx, 2);
            memcpy(e + 8, &c->place[0], 8);
            if (two_places(form)) {
                memcpy(e + 16, &c->place[1], 8);
            }
            if (upper(form)) {
                memcpy(e + 24, &c->check, 8);
            }
            memcpy(e + es - HASH, c->hash, HASH);
        }
    }
    return form;
}

/* A node's hash and its check, from its bytes as stored, b, in a form,
 * and from n, the node they decode to: the check is the first 8 bytes of
 * SHA-256 of the bytes. A dense node's bytes begin with its 512 hashes, so
 * its check goes on from the state that ends in its hash. */
static uint64_t node_sums(
    struct ostore*            s,
    const uint8_t*            b,
    uint32_t                  form,
    const struct ostore_node* n,
    uint8_t                   hash[HASH]) {
    struct sha256 st;
    uint8_t       d[HASH];
    uint64_t      check = 0;
    sha256_init(&st);
    if (sparse(form)) {
        node_hash(s, n, hash);
        sha256_update(&st, b, PAGE);
    } else {
        sha256_update(&st, b, DENSE_HASH);
        struct sha256 head = st;
        sha256_final(&head, hash);
        sha256_update(&st, b + DENSE_HASH, (uint64_t)form_pages(form) * PAGE - DENSE_HASH);
    }
    sha256_final(&st, d);
    memcpy(&check, d, 8);
    return check;
}

/* A copy of the node x names, its bytes b: 1, with it in n, when they
 * decode as x's form and give x's check and x's hash. own for a node of
 * object 0 or 1. */
static int copy_ok(
    struct ostore*           s,
    const uint8_t*           b,
    const struct ostore_ptr* x,
    uint32_t                 level,
    int                      own,
    struct ostore_node*      n) {
    uint32_t form = form_of(x->place[0]);
    uint8_t  h[HASH];
    return node_decode(s, b, form, level, own, n) && node_sums(s, b, form, n, h) == x->check
        && hash_eq(h, x->hash);
}

static void node_need(const struct ostore* s, const struct ostore_ptr* x) {
    uint32_t form = form_of(x->place[0]);
    uint32_t len = form_pages(form);
    need(
        s,
        len > 0 && len <= OSTORE_NODE_PAGES && form != OSTORE_FORM_PAGE && x->place[1] != 0,
        "store: a node read that is no node");
}

/* A copy of the node x names that failed, reported: the first, after
 * which the second is read, or the second, and the node is lost. */
static void node_failed(struct ostore* s, const struct ostore_ptr* x, uint32_t c) {
    report(
        s,
        OSTORE_R_NODE,
        pg(x->place[c]),
        c == 0 ? "a node's first copy fails: the second is read"
               : "a node's second copy fails too: the node is lost");
}

/* The node x names into n from its copies from copy from on: the first
 * that gives the check and the hash, a copy that does not reported; 0
 * when none does and the node is lost. A copy that gives the check is the
 * bytes that were written, so no copy is judged against its twin. */
static int node_read_from(
    struct ostore*           s,
    const struct ostore_ptr* x,
    uint32_t                 level,
    int                      own,
    struct ostore_node*      n,
    uint32_t                 from) {
    node_need(s, x);
    uint32_t len = form_pages(form_of(x->place[0]));
    for (uint32_t c = from; c < 2; c++) {
        dev_read(s, pg(x->place[c]), s->nbuf[0], len);
        s->reads++;
        if (copy_ok(s, s->nbuf[0], x, level, own, n)) {
            return 1;
        }
        node_failed(s, x, c);
    }
    return 0;
}

/* The node x names into n: its first copy, or its second when the first
 * fails; 0 when both fail and the node is lost. */
static int node_read(
    struct ostore* s, const struct ostore_ptr* x, uint32_t level, struct ostore_node* n) {
    return node_read_from(s, x, level, 0, n, 0);
}

/* A node of level level written now: no write when it is zeros, else two
 * copies from the next pair of ranges. Its pointer into out. */
static void upper_write(
    struct ostore*            s,
    const struct ostore_node* n,
    uint32_t                  level,
    struct ostore_ptr*        out,
    struct ostore_pair*       pair,
    uint32_t                  pages) {
    uint32_t form = node_encode(s, n, level, 0, s->nenc);
    out->check = node_sums(s, s->nenc, form, n, out->hash);
    uint32_t len = hash_eq(out->hash, s->zero_hash[level]) ? 0 : form_pages(form);
    need(s, len <= pages, "store: short upper pair");
    if (!len)
        set_zero(s, out, level);
    for (uint32_t c = 0; c < 2; c++) {
        uint64_t at = pair->page[c];
        if (len) {
            temporary_range(s, at, len, s->plan ? PROPOSE : PROMOTE);
            dev_write(s, at, s->nenc, len);
            out->place[c] = mk(form, at);
        }
        if (!s->plan) {
            temporary_range(s, at + len, pages - len, ABANDON);
            pair->page[c] = 0;
        }
    }
    s->st_nodes += len != 0;
    s->st_node_pages += 2 * len;
}

/* ---- Sorting places --------------------------------------------------- */

static void sift(struct ostore_sort* a, uint32_t root, uint32_t n) {
    for (uint32_t k = 0; k < 32; k++) { /* Bound: the depth of a heap of 512 */
        uint32_t c = 2 * root + 1;
        if (c >= n) {
            return;
        }
        if (c + 1 < n && a[c + 1].place > a[c].place) {
            c++;
        }
        if (a[root].place >= a[c].place) {
            return;
        }
        struct ostore_sort t = a[root];
        a[root] = a[c];
        a[c] = t;
        root = c;
    }
}

/* Heapsort by place: no recursion, n log n. */
static void sort_places(struct ostore_sort* a, uint32_t n) {
    for (uint32_t i = n / 2; i-- > 0;) {
        sift(a, i, n);
    }
    for (uint32_t end = n; end > 1; end--) {
        struct ostore_sort t = a[0];
        a[0] = a[end - 1];
        a[end - 1] = t;
        sift(a, 0, end - 1);
    }
}

/* ---- Objects 0 and 1 in memory ---------------------------------------- */

/* Object 0's pages, or object 1's (w). */
static uint8_t (*own_pages(struct ostore* s, int w)) [PAGE] {
    return (void*)(w ? (void*)s->table.bucket : (void*)s->table.rec);
}

/* The children a node of level l of object 0 or 1 has: only so many of
 * its 512 are used, so that it is one sparse page (lib/ostore.h). */
static uint32_t own_fan(uint32_t l) {
    return l == 1 ? OSTORE_OWN_FAN1 : OSTORE_OWN_FAN;
}

/* The nodes at level l of object 0 or 1 at pages pages; at level 0 its
 * pages. */
static uint64_t own_count(uint64_t pages, uint32_t l) {
    uint64_t n = pages;
    for (uint32_t k = 1; k <= l; k++) {
        n = (n + own_fan(k) - 1) / own_fan(k);
    }
    return n;
}

/* A free record carries its link too. At most one completely zero table
 * page can end the free list, and the format's four-level tree bounds it
 * on larger volumes. The volume page count is a conservative bound. */
static uint64_t table_limit(uint64_t pages) {
    return pages < OSTORE_TABLE_LIMIT ? pages : OSTORE_TABLE_LIMIT;
}

static uint64_t bucket_count(uint64_t tables) {
    return (tables * 16 * 4 + OSTORE_BUCKET_SLOTS - 1) / OSTORE_BUCKET_SLOTS;
}

static uint64_t flush_pages(uint64_t tables) {
    uint64_t buckets = bucket_count(tables), count = 0;
    for (uint32_t l = 0; l <= OSTORE_LEVELS; l++)
        count += own_count(tables, l) + own_count(buckets, l);
    return 2 * count;
}

/* Reserve consecutive arrays at their maximum for the largest volume the
 * device holds, and back only the prefix in use. Addresses survive
 * creates during a flush and the volume's growth. 64 KiB is a multiple of
 * all supported host page sizes. */
struct table_layout {
    uint8_t* base;
    uint64_t end;
    uint64_t backing;
};

static void* table_slice(
    struct table_layout* layout, uint64_t limit, uint64_t before, uint64_t after, uint64_t unit) {
    uint64_t at = layout->end;
    layout->end += (limit * unit + 65535) & ~UINT64_C(65535);
    uint64_t lo = (before * unit + 65535) & ~UINT64_C(65535);
    uint64_t hi = (after * unit + 65535) & ~UINT64_C(65535);
    layout->backing += hi - lo;
    if (!layout->base || !unit)
        return NULL;
    if (hi > lo)
        ostore_host_back(layout->base + at + lo, hi - lo);
    return layout->base + at;
}

static struct table_layout record_layout(
    struct ostore* s, uint8_t* base, uint64_t before, uint64_t after, struct ostore_tables* v) {
    struct table_layout layout = { .base = base };
    uint64_t            limit = table_limit(s->largest);
    v->rec = table_slice(&layout, limit, before, after, PAGE);
    v->head = (void*)v->rec;
    v->bucket = table_slice(
        &layout, bucket_count(limit), bucket_count(before), bucket_count(after), PAGE);
    v->mark = table_slice(&layout, limit, before, after, 16);
    v->host = table_slice(&layout, limit, before, after, 16 * ostore_host_record_size);
    v->data = table_slice(
        &layout, flush_pages(limit) / 2, flush_pages(before) / 2, flush_pages(after) / 2, PAGE);
    v->writes = table_slice(
        &layout, flush_pages(limit), flush_pages(before), flush_pages(after), sizeof *v->writes);
    for (uint32_t w = 0; w < 2; w++) {
        uint64_t           max = w ? bucket_count(limit) : limit;
        uint64_t           old = w ? bucket_count(before) : before;
        uint64_t           new = w ? bucket_count(after) : after;
        struct ostore_own* o = &v->own[w];
        o->dirty = table_slice(&layout, max, old, new, 1);
        for (uint32_t l = 0; l <= OSTORE_LEVELS; l++) {
            uint64_t m = own_count(max, l), a = own_count(old, l), b = own_count(new, l);
            o->ptr[l] = table_slice(&layout, m, a, b, sizeof *o->ptr[l]);
            if (l)
                o->due[l] = table_slice(&layout, m, a, b, 1);
            if (!w && l >= 2)
                v->touch[l] = table_slice(&layout, m, a, b, 1);
        }
    }
    return layout;
}

static int record_capacity(struct ostore* s, uint64_t pages) {
    if (pages <= s->backed_pages)
        return 1;
    uint64_t limit = table_limit(s->pages);
    if (pages > limit)
        return 0;
    /* One thousand records per increment keeps admission work infrequent
     * without reserving RAM proportional to a nearly empty disk. */
    uint64_t next = (pages + 63) & ~UINT64_C(63);
    if (next > limit)
        next = limit;
    struct ostore_tables v = { 0 };
    struct table_layout  layout = record_layout(s, NULL, s->backed_pages, next, &v);
    if (!ostore_host_room(layout.backing))
        return 0;
    record_layout(s, s->record_arena, s->backed_pages, next, &v);
    if (!s->backed_pages)
        s->table = v;
    s->backed_pages = next;
    s->flush_limit = flush_pages(next);
    return 1;
}

/* Its height: the lowest level that is one node. */
static uint32_t own_height_for(uint64_t pages) {
    uint32_t h = 1;
    while (h < OSTORE_LEVELS && own_count(pages, h) > 1) {
        h++;
    }
    return h;
}

/* Object 0 or 1 grown by a page, to pages pages: the page zeros, its
 * pointer the zero one, and the same for each node it is the first child
 * of, which is new with it. */
static void own_grow(struct ostore* s, int w, uint64_t pages) {
    struct ostore_own* o = &s->table.own[w];
    need(
        s,
        pages >= 1 && pages <= (w ? bucket_count(s->backed_pages) : s->backed_pages),
        "store: object 0 or 1 grown past its pages");
    uint64_t i = pages - 1;
    memset(own_pages(s, w)[i], 0, PAGE);
    o->dirty[i] = 0;
    for (uint32_t l = 0; l <= OSTORE_LEVELS; l++) {
        set_zero(s, &o->ptr[l][i], l);
        if (l)
            o->due[l][i] = 0;
        if (l == OSTORE_LEVELS || i % own_fan(l + 1) != 0) {
            break;
        }
        i /= own_fan(l + 1);
    }
}

/* ---- What the next flush owes ----------------------------------------- */

/* A flush writes the changed pages of objects 0 and 1 and every node above
 * one, each at two new places, and cannot refuse: what it writes was
 * changed in memory by operations that have returned. So its pages are
 * counted when those operations are admitted, and left free.
 *
 * The count. s->owed is the pages the next flush to begin takes at the
 * most: two for each page of object 0 or 1 marked changed since the last
 * begin, and two for each node above such a page, at levels 1 to 4,
 * counted when the first page under it is marked (own_due). own_mark is
 * the one place that marks a page. A flush takes no more: it writes a
 * level-1 node only where own_changed finds a marked page, a node above
 * only over a node it wrote, and takes two places for each (own_flush,
 * own_write); a page and a node are one page each (lib/ostore.h,
 * OSTORE_OWN_FAN1), so a count of free pages is all it asks of the free
 * space. It takes less where a marked page hashes as before or is zeros,
 * and for a level the tree does not have. The begin resets the count; the
 * one page a begin marks itself, record 1's when the index's top moves,
 * is marked already, by the operation that changed a bucket.
 *
 * The admission. A cell's operation, a create, a clone, a grow or a
 * transaction, is refused as full unless the free pages cover the
 * reserve, the pages it takes itself, what is owed, and what it may add
 * to that (room_for, OSTORE_OWED). A birth, a delete and a step of the
 * walk take no page, and are refused unless the free pages cover the
 * floor, what is owed and what they may add (room_floor): they go into
 * the reserve, which is what docs/store_plan.md 5 keeps it for. So when
 * any of them ends
 *
 *     free pages >= floor + owed                         (op_done)
 *
 * with the reserve for the floor after a cell's operation, and that holds
 * whenever pages are owed: between operations the free pages change only
 * at a flush, whose begin takes at most what is owed and sets it to zero,
 * and whose end frees.
 *
 * So a flush finds its pages. At its begin the inequality holds or nothing
 * is owed, and then nothing is taken. Before each page it places, the free
 * pages are the floor and what it has yet to take, so there is one. A
 * second copy must lie in another extent than its first: an extent holds
 * at most 512 free pages and the floor is one more (OSTORE_FLOOR), so
 * there is a free page outside any one extent as well. */

/* Page q of object 0 or 1 (w) changed: the next flush writes it, and the
 * nodes above it, which is counted the first time for each. */
static void own_mark(struct ostore* s, int w, uint64_t q) {
    struct ostore_own* o = &s->table.own[w];
    s->changed = 1;
    if (o->dirty[q]) {
        return;
    }
    o->dirty[q] = 1;
    s->owed += 2;
    uint64_t i = q;
    for (uint32_t l = 1; l <= OSTORE_LEVELS; l++) {
        i /= own_fan(l);
        need(s, i < own_count(s->backed_pages, l), "store: a node of object 0 or 1 past its level");
        if (s->table.own[w].due[l][i]) {
            break; /* and so every node above it */
        }
        s->table.own[w].due[l][i] = 1;
        s->owed += 2;
    }
    need(s, s->owed <= s->flush_limit, "store: more owed to a flush than the largest takes");
}

/* Whether a cell's operation may go ahead: one that takes at most pages
 * pages itself and adds at most marks to what the next flush is owed. */
static int room_for(const struct ostore* s, uint64_t pages, uint64_t marks) {
    return s->free_pages >= s->promised + s->reserve + pages + s->owed + marks;
}

/* Whether a birth, a delete or a step may go ahead: one that takes no
 * page itself and adds at most marks to what the next flush is owed. It
 * leaves the floor where a cell's other operations leave the reserve. */
static int room_floor(const struct ostore* s, uint64_t marks) {
    return s->free_pages >= s->promised + OSTORE_FLOOR + s->owed + marks;
}

/* An admitted operation's end: it marked no more than it was admitted
 * for, limit being what was owed at its begin and its marks, and left the
 * flush's pages free above keep, the reserve or the floor it was admitted
 * against. */
static void op_done(const struct ostore* s, uint64_t limit, uint64_t keep) {
    need(
        s,
        s->owed <= limit && s->free_pages >= s->promised + keep + s->owed,
        "store: an operation left the next flush less than it is owed");
}

/* ---- Records and the index -------------------------------------------- */

const struct ostore_record* ostore_record(const struct ostore* s, uint64_t rec) {
    if (rec < 2 || rec >= s->table.head->count || (s->table.rec[rec].flags & OSTORE_REC_USED) == 0)
    {
        return NULL;
    }
    return &s->table.rec[rec];
}

/* A record in use that an operation may read or write: one being deleted
 * only while the walk has let go of nothing of it, which it does once the
 * embedder no longer holds it (ostore_host_held). */
static struct ostore_record* object_at(struct ostore* s, uint64_t rec) {
    struct ostore_record* r = (struct ostore_record*)ostore_record(s, rec);
    if (r != NULL && (r->flags & OSTORE_REC_DELETING) != 0 && r->progress != 0) {
        return NULL;
    }
    return r;
}

static void rec_dirty(struct ostore* s, uint64_t rec) {
    own_mark(s, 0, rec / 16);
}

/* An id's place in the index: SHA-256 of the store's identity and the id,
 * so that ids from elsewhere cannot be chosen to fill one bucket. */
static uint64_t id_hash(const struct ostore* s, const uint64_t id[2]) {
    uint8_t in[32];
    uint8_t h[HASH];
    memcpy(in, s->identity, 16);
    memcpy(in + 16, id, 16);
    sha256(in, sizeof in, h);
    uint64_t v = 0;
    memcpy(&v, h, 8);
    return v;
}

static uint64_t pow2_below(uint64_t n) {
    uint64_t m = 1;
    for (uint32_t k = 0; k < 63 && m * 2 <= n; k++) {
        m *= 2;
    }
    return m;
}

/* Linear hashing over n buckets: the buckets below the split pointer,
 * n - m, are addressed by one bit more. */
static uint64_t bucket_of(uint64_t h, uint64_t n) {
    uint64_t m = pow2_below(n);
    uint64_t b = h & (m - 1);
    return b < n - m ? h & (2 * m - 1) : b;
}

static struct ostore_bucket* bucket_for(struct ostore* s, const uint64_t id[2]) {
    return &s->table.bucket[bucket_of(id_hash(s, id), s->table.rec[1].size)];
}

int64_t ostore_find(const struct ostore* s, const uint64_t id[2]) {
    if (id[0] == 0 && id[1] == 0) {
        return OSTORE_E_NOTFOUND;
    }
    const struct ostore_bucket* b =
        &s->table.bucket[bucket_of(id_hash(s, id), s->table.rec[1].size)];
    for (uint64_t k = 0; k < b->count && k < OSTORE_BUCKET_SLOTS; k++) {
        if (b->slot[k].id[0] == id[0] && b->slot[k].id[1] == id[1]) {
            return (int64_t)b->slot[k].record;
        }
    }
    return OSTORE_E_NOTFOUND;
}

int ostore_room(struct ostore* s, const uint64_t* ids, uint32_t n, uint32_t owned) {
    need(s, owned <= n, "store: more creates under an owner than creates");
    if (n == 0) {
        return 0; /* nothing made, no record changed: what is free is no matter */
    }
    uint64_t marks =
        (uint64_t)(n - owned) * OSTORE_OWED_CREATE + (uint64_t)owned * OSTORE_OWED_OWNED;
    if (!record_capacity(s, (s->table.head->used + 2 + n + 15) / 16)) {
        return OSTORE_E_FULL;
    }
    uint64_t buckets = s->table.rec[1].size;
    for (uint32_t i = 0; i < n; i++) { /* Bound: n squared, n two in Bedrock */
        uint64_t b = bucket_of(id_hash(s, ids + 2 * i), buckets);
        uint64_t k = s->table.bucket[b].count;
        for (uint32_t j = 0; j < n; j++) {
            k += bucket_of(id_hash(s, ids + 2 * j), buckets) == b;
        }
        if (k > OSTORE_BUCKET_SLOTS) {
            return OSTORE_E_FULL;
        }
    }
    return room_for(s, 0, marks) ? 0 : OSTORE_E_DISK_FULL;
}

/* One bucket more when the index is past a quarter full: the one at the
 * split pointer gives the new one the ids that one bit more addresses
 * there. A quarter, since the buckets not yet split take twice the
 * average: at half the average, as this split at first, the bucket at the
 * pointer expects 115 of its 127 slots at 922 objects, and tests/objbench
 * found one full at 919. At a quarter it expects at most half, with a full
 * one eight standard deviations out. */
static void index_split(struct ostore* s) {
    uint64_t n = s->table.rec[1].size;
    if (4 * s->table.head->used <= OSTORE_BUCKET_SLOTS * n) {
        return;
    }
    need(s, n < bucket_count(s->backed_pages), "store: the index past its buckets");
    uint64_t              m = pow2_below(n);
    uint64_t              from = n - m;
    struct ostore_bucket* a = &s->table.bucket[from];
    struct ostore_bucket* b = &s->table.bucket[n];
    own_grow(s, 1, n + 1);
    uint64_t keep = 0;
    for (uint64_t k = 0; k < a->count && k < OSTORE_BUCKET_SLOTS; k++) {
        struct ostore_slot x = a->slot[k];
        if ((id_hash(s, x.id) & (2 * m - 1)) == from) {
            a->slot[keep++] = x;
        } else {
            b->slot[b->count++] = x;
        }
    }
    memset(&a->slot[keep], 0, (a->count - keep) * sizeof a->slot[0]);
    a->count = keep;
    s->table.rec[1].size = n + 1;
    own_mark(s, 1, from);
    own_mark(s, 1, n);
    rec_dirty(s, 1);
}

/* Record rec out of the index: the slot that names it in its id's bucket,
 * its bucket's last slot moved into its place. The index keeps its
 * buckets; none is merged. The bucket's page changes, and with it the
 * index's top at the next flush, which is in record 1: its page is marked
 * here, as a create and a split mark it, so that the flush marks nothing
 * that was not counted. */
static void index_remove(struct ostore* s, uint64_t rec) {
    const uint64_t*       id = s->table.rec[rec].id;
    struct ostore_bucket* b = bucket_for(s, id);
    uint64_t              k = 0;
    need(s, b->count <= OSTORE_BUCKET_SLOTS, "store: a bucket of more slots than it has");
    while (k < b->count && b->slot[k].record != rec) {
        k++;
    }
    need(
        s,
        k < b->count && b->slot[k].id[0] == id[0] && b->slot[k].id[1] == id[1],
        "store: a record taken out of the index that is not in it");
    b->count--;
    b->slot[k] = b->slot[b->count];
    memset(&b->slot[b->count], 0, sizeof b->slot[0]);
    own_mark(s, 1, (uint64_t)(b - s->table.bucket));
    rec_dirty(s, 1);
}

/* A new record under id, in the index: its number, or an error. A free
 * record before a fresh one. marks is what the caller's operation may add
 * to what the flush is owed, all of it: here record 0's page and the new
 * record's, the id's bucket and the two a split changes. */
static int64_t record_new(struct ostore* s, const uint64_t id[2], uint64_t marks) {
    need(s, !s->tx_open, "store: an object made inside a transaction");
    if (id[0] == 0 && id[1] == 0) {
        return OSTORE_E_INVALID;
    }
    if (ostore_find(s, id) >= 0) {
        return OSTORE_E_EXISTS;
    }
    struct ostore_bucket* b = bucket_for(s, id);
    struct ostore_head*   h = s->table.head;
    if (b->count == OSTORE_BUCKET_SLOTS || (h->free == 0 && !record_capacity(s, h->count / 16 + 1)))
    {
        return OSTORE_E_FULL;
    }
    if (!room_for(s, 0, marks))
        return OSTORE_E_DISK_FULL;
    uint64_t rec = h->free;
    if (rec != 0) {
        need(
            s,
            rec >= 2 && rec < h->count && s->table.rec[rec].flags == 0,
            "store: the free list names a record that is not free");
        h->free = s->table.rec[rec].next;
    } else {
        rec = h->count++;
        if (rec / 16 == s->table_size) { /* the first record of a page */
            s->table_size++;
            own_grow(s, 0, s->table_size);
        }
    }
    h->used++;
    struct ostore_record* r = &s->table.rec[rec];
    memset(r, 0, sizeof *r);
    r->id[0] = id[0];
    r->id[1] = id[1];
    b->slot[b->count] = (struct ostore_slot){ { id[0], id[1] }, rec, 0 };
    b->count++;
    own_mark(s, 1, (uint64_t)(b - s->table.bucket));
    rec_dirty(s, 0);
    rec_dirty(s, rec);
    index_split(s);
    return (int64_t)rec;
}

/* A record onto the dying list, at its front: its page changes, and the
 * superblock's first. The walk's place holds: it looks after a record
 * still on the list, or from the new front. */
static void dying_push(struct ostore* s, uint64_t rec) {
    struct ostore_record* r = &s->table.rec[rec];
    need(s, (r->flags & OSTORE_REC_LISTED) == 0, "store: a record put on the dying list twice");
    r->flags |= OSTORE_REC_LISTED;
    r->dying = s->dying;
    s->dying = rec;
    s->dying_count++;
    rec_dirty(s, rec);
}

/* The record the walk stands at, the one after s->step_after, off the
 * dying list: the one before it there, or the superblock, names the
 * next. */
static void dying_pass(struct ostore* s, uint64_t rec) {
    struct ostore_record* r = &s->table.rec[rec];
    need(
        s,
        (r->flags & OSTORE_REC_LISTED) != 0 && s->dying_count > 0,
        "store: a record taken off the dying list that is not on it");
    if (s->step_after != 0) {
        s->table.rec[s->step_after].dying = r->dying;
        rec_dirty(s, s->step_after);
    } else {
        s->dying = r->dying;
    }
    r->dying = 0;
    r->flags &= ~(uint64_t)OSTORE_REC_LISTED;
    s->dying_count--;
    rec_dirty(s, rec);
}

/* A record marked as being deleted: out of the index, off its owner's
 * list, onto the dying list unless it is there. Its record changes, record
 * 1's for the index, its owner's or that of the one before it among its
 * owner's, that of the one after it, and its id's bucket:
 * OSTORE_OWED_DELETE at the most. What it owns stays under it and its
 * tree whole, for the walk. */
static void record_doom(struct ostore* s, uint64_t rec) {
    struct ostore_record* r = &s->table.rec[rec];
    index_remove(s, rec);
    if (r->owner != 0 && r->prev != 0) {
        s->table.rec[r->prev].next = r->next;
        rec_dirty(s, r->prev);
    } else if (r->owner != 0) {
        s->table.rec[r->owner].first = r->next;
        rec_dirty(s, r->owner);
    }
    if (r->next != 0) {
        s->table.rec[r->next].prev = r->prev;
        rec_dirty(s, r->next);
    }
    r->owner = 0;
    r->next = 0;
    r->prev = 0;
    uint64_t old_flags = r->flags;
    r->flags = (old_flags & ~(uint64_t)OSTORE_REC_NEW) | OSTORE_REC_DELETING;
    if ((r->flags & OSTORE_REC_LISTED) == 0) {
        dying_push(s, rec);
    }
    rec_dirty(s, rec);
    ostore_host_unlinked(s->dev, rec, old_flags);
}

int64_t ostore_create(
    struct ostore* s, const uint64_t id[2], uint64_t pages, uint64_t flags, uint64_t owner) {
    if (pages == 0 || pages > OSTORE_SIZE_MAX
        || (flags
            & ~(uint64_t)(OSTORE_REC_SYNCED | OSTORE_REC_NEW | OSTORE_REC_CELL
                          | OSTORE_REC_PRIVATE))
               != 0
        || ((flags & OSTORE_REC_PRIVATE) && (flags & OSTORE_REC_SYNCED))
        || ((flags & OSTORE_REC_CELL) != 0 && owner == 0))
    {
        return OSTORE_E_INVALID;
    }
    const struct ostore_record* o = ostore_record(s, owner);
    if (owner != 0 && (o == NULL || (o->flags & OSTORE_REC_DELETING) != 0)) {
        return OSTORE_E_INVALID;
    }
    uint64_t marks = owner != 0 ? OSTORE_OWED_OWNED : OSTORE_OWED_CREATE;
    uint64_t limit = s->owed + marks;
    int64_t  rec = record_new(s, id, marks);
    if (rec < 0) {
        return rec;
    }
    struct ostore_record* r = &s->table.rec[rec];
    r->flags = OSTORE_REC_USED | flags;
    r->size = pages;
    r->height = height_for(pages);
    set_zero(s, &r->top, (uint32_t)r->height);
    if (owner != 0) { /* the first of its owner's: the owner's record, and the first before */
        struct ostore_record* w = &s->table.rec[owner];
        r->owner = owner;
        r->next = w->first;
        if (w->first != 0) {
            s->table.rec[w->first].prev = (uint64_t)rec;
            rec_dirty(s, w->first);
        }
        w->first = (uint64_t)rec;
        rec_dirty(s, owner);
    }
    if ((flags & OSTORE_REC_NEW) != 0) {
        dying_push(s, (uint64_t)rec);
    }
    op_done(s, limit, s->reserve);
    return rec;
}

int64_t ostore_born(struct ostore* s, uint64_t rec) {
    need(s, !s->tx_open, "store: a birth inside a transaction");
    struct ostore_record* r = (struct ostore_record*)ostore_record(s, rec);
    if (r == NULL || (r->flags & OSTORE_REC_NEW) == 0) {
        return OSTORE_E_INVALID;
    }
    if (!room_floor(s, OSTORE_OWED(1))) {
        return OSTORE_E_FULL;
    }
    uint64_t limit = s->owed + OSTORE_OWED(1);
    r->flags &= ~(uint64_t)OSTORE_REC_NEW; /* on the dying list still: the walk passes it */
    rec_dirty(s, rec);
    op_done(s, limit, OSTORE_FLOOR);
    return 0;
}

int64_t ostore_delete(struct ostore* s, uint64_t rec) {
    need(s, !s->tx_open, "store: a delete inside a transaction");
    const struct ostore_record* r = ostore_record(s, rec);
    if (r == NULL || (r->flags & OSTORE_REC_DELETING) != 0) {
        return OSTORE_E_INVALID;
    }
    if (!room_floor(s, OSTORE_OWED_DELETE)) {
        return OSTORE_E_FULL;
    }
    uint64_t limit = s->owed + OSTORE_OWED_DELETE;
    record_doom(s, rec);
    op_done(s, limit, OSTORE_FLOOR);
    return 0;
}

/* The number of objects in rec's family, itself among them. */
static uint32_t family_size(const struct ostore* s, uint64_t rec) {
    uint32_t n = 1;
    uint64_t q = s->table.rec[rec].relative;
    for (; q != 0 && q != rec && n <= OSTORE_FAMILY_MAX; q = s->table.rec[q].relative) {
        n++;
    }
    return n;
}

int64_t ostore_clone(struct ostore* s, uint64_t rec, const uint64_t id[2], int temporary) {
    if (object_at(s, rec) == NULL) {
        return OSTORE_E_INVALID;
    }
    if (family_size(s, rec) >= OSTORE_FAMILY_MAX) {
        return OSTORE_E_FULL;
    }
    uint64_t limit = s->owed + OSTORE_OWED_CLONE;
    int64_t  c = record_new(s, id, OSTORE_OWED_CLONE); /* and the original's record, below */
    if (c < 0) {
        return c;
    }
    struct ostore_record* o = &s->table.rec[rec];
    struct ostore_record* r = &s->table.rec[c];
    r->flags = o->flags & (OSTORE_REC_USED | OSTORE_REC_SYNCED | OSTORE_REC_PRIVATE);
    r->size = o->size;
    r->height = o->height;
    r->generation = o->generation;
    r->top = o->top;
    r->relative = o->relative != 0 ? o->relative : rec;
    o->relative = (uint64_t)c;
    if (temporary) {
        r->flags |= OSTORE_REC_NEW;
        dying_push(s, (uint64_t)c);
    }
    rec_dirty(s, rec);
    op_done(s, limit, s->reserve);
    return c;
}

int64_t ostore_grow(struct ostore* s, uint64_t rec, uint64_t pages) {
    need(s, !s->tx_open, "store: a grow inside a transaction");
    struct ostore_record* r = object_at(s, rec);
    if (r == NULL || pages == 0) {
        return OSTORE_E_INVALID;
    }
    if (pages > OSTORE_SIZE_MAX - r->size) {
        return OSTORE_E_FULL;
    }
    uint32_t h = (uint32_t)r->height;
    uint32_t to = height_for(r->size + pages);
    int      taller = to > h && !zero_at(s, &r->top, h);
    uint64_t limit = s->owed + OSTORE_OWED(1);
    if (!room_for(s, taller ? 2 * (to - h) : 0, OSTORE_OWED(1))) {
        return OSTORE_E_FULL;
    }
    if (taller) {
        /* A taller tree: each new top a node whose child 0 is the old one. */
        struct ostore_pair pairs[OSTORE_LEVELS - 1];
        if (!pairs_take(s, pairs, to - h, 1)) {
            return OSTORE_E_FULL;
        }
        for (uint32_t l = h + 1; l <= to; l++) {
            struct ostore_node* n = &s->l1;
            for (uint32_t i = 0; i < BLOCK; i++) {
                set_zero(s, &n->child[i], l - 1);
            }
            n->child[0] = r->top;
            upper_write(s, n, l, &r->top, &pairs[l - h - 1], 1);
        }
    } else if (to > h) {
        set_zero(s, &r->top, to);
    }
    r->size += pages;
    r->height = to;
    rec_dirty(s, rec);
    op_done(s, limit, s->reserve);
    return (int64_t)r->size;
}

/* ---- Reading a block -------------------------------------------------- */

/* Each walk owns its decoded upper nodes until it ends. Match the
 * entire pointer, including both places, the check and the logical hash.
 * A failed read may overwrite the old node. */
static int read_upper(
    struct ostore*           s,
    const struct ostore_ptr* x,
    uint32_t                 level,
    struct ostore_node*      node,
    struct ostore_scan*      scan) {
    if (!scan)
        return node_read(s, x, level, node);
    struct ostore_ptr* last = &scan->upper[level - 2];
    if (last->place[0] && !memcmp(last, x, sizeof *x))
        return 1;
    if (!node_read(s, x, level, node)) {
        memset(last, 0, sizeof *last);
        return 0;
    }
    *last = *x;
    return 1;
}

/* The pointer to block's level-1 node or whole extent, through the nodes
 * above it: 0, or OSTORE_E_IO when one of them is lost. */
static int64_t path_to(
    struct ostore*              s,
    const struct ostore_record* r,
    uint64_t                    block,
    struct ostore_ptr*          out,
    struct ostore_scan*         scan) {
    struct ostore_ptr x = r->top;
    for (uint32_t l = (uint32_t)r->height; l >= 2; l--) {
        if (zero_at(s, &x, l)) {
            set_zero(s, out, 1);
            return 0;
        }
        if (x.place[0] == 0) {
            report(s, OSTORE_R_NODE, 0, "a node known and not on this machine");
            return OSTORE_E_IO;
        }
        if (!read_upper(s, &x, l, &s->walk[l], scan)) {
            return OSTORE_E_IO;
        }
        x = s->walk[l].child[child_of(block, l)];
    }
    *out = x;
    return 0;
}

/* The first pages pages of a level-1 node into dst, a read a run of
 * consecutive places but for the part of a run that s->pre holds already,
 * the wn pages from place wfirst, each checked against its hash:
 * s->page_state[i] is 1 for each that fails, and their count is returned. */
static uint32_t pages_gather(
    struct ostore*            s,
    const struct ostore_node* n,
    uint32_t                  pages,
    uint8_t*                  dst,
    uint64_t                  wfirst,
    uint32_t                  wn) {
    uint32_t count = 0;
    uint32_t bad = 0;
    for (uint32_t i = 0; i < pages; i++) {
        const struct ostore_ptr* c = &n->child[i];
        s->page_state[i] = 0;
        if (zero_at(s, c, 0)) {
            if (dst)
                memset(dst + (uint64_t)i * PAGE, 0, PAGE);
        } else if (c->place[0] == 0) {
            s->page_state[i] = 1; /* known and absent */
            bad++;
        } else {
            s->sort[count++] = (struct ostore_sort){ pg(c->place[0]), i, 0 };
        }
    }
    sort_places(s->sort, count);
    for (uint32_t k = 0; k < count;) { /* Bound: a run a turn */
        uint32_t len = 1;
        while (k + len < count && s->sort[k + len].place == s->sort[k].place + len) {
            len++;
        }
        uint64_t at = s->sort[k].place;
        uint32_t held = 0; /* the run's first pages that the window holds */
        if (at >= wfirst && at < wfirst + wn) {
            held = wfirst + wn - at < len ? (uint32_t)(wfirst + wn - at) : len;
        }
        if (held < len) {
            dev_read(s, at + held, s->run, len - held);
        }
        for (uint32_t j = 0; j < len; j++) {
            uint32_t       i = s->sort[k + j].page;
            const uint8_t* b = j < held ? s->pre[at - wfirst + j] : s->run[j - held];
            uint8_t        h[HASH];
            if (dst)
                memcpy(dst + (uint64_t)i * PAGE, b, PAGE);
            sha256(b, PAGE, h);
            if (!hash_eq(h, n->child[i].hash)) {
                s->page_state[i] = 1;
                bad++;
            }
        }
        k += len;
    }
    return bad;
}

static void block_out(const struct ostore_node* n, struct ostore_block* out) {
    for (uint32_t i = 0; i < BLOCK; i++) {
        memcpy(out->hash[i], n->child[i].hash, HASH);
        out->place[i] = n->child[i].place[0];
    }
}

/* A block stored as pages and a node: the node, its first copy alone
 * unless that fails, and the pages it names, each against its hash. The
 * first copy is read with the pages in use after it in its extent, up to
 * OSTORE_PREFETCH pages in all, in one read, since a commit puts the pages
 * it writes there (runs_place): a small object loads in that read. A page
 * that fails is a bad page: the node that names it gave its check. */
static int64_t block_nodes(
    struct ostore* s, const struct ostore_ptr* x, uint8_t* dst, struct ostore_block* out) {
    struct ostore_node* n = &s->walk[1];
    node_need(s, x);
    uint64_t at = pg(x->place[0]);
    uint32_t len = form_pages(form_of(x->place[0]));
    uint64_t end = (at / BLOCK + 1) * BLOCK;
    end = end < s->area_end ? end : s->area_end;
    uint32_t wn = end - at < len ? (uint32_t)(end - at) : len;
    /* The window ends at the first free page after the node: a free page
     * holds nothing of this block, and one never written since the host
     * started is in no cache, so its read waits for the drive, behind a
     * flush's fsync when one is in flight, under the embedder's lock. */
    while (wn < OSTORE_PREFETCH && at + wn < end && bit(s->live, at + wn)) {
        wn++;
    }
    int pre = wn >= len; /* else a node past its extent's end, which no write makes */
    if (pre) {
        dev_read(s, at, s->pre, wn);
    }
    if (!pre || !copy_ok(s, s->pre[0], x, 1, 0, n)) {
        uint32_t from = 0;
        if (pre) {
            node_failed(s, x, 0);
            from = 1;
        }
        wn = 0; /* the window is no node's: none of its pages is taken */
        if (!node_read_from(s, x, 1, 0, n, from)) {
            return OSTORE_E_IO;
        }
    }
    if (pages_gather(s, n, BLOCK, dst, at, wn) > 0) {
        for (uint32_t i = 0; i < BLOCK; i++) {
            if (s->page_state[i]) {
                report(s, OSTORE_R_PAGE, pg(n->child[i].place[0]), "a page fails its hash");
            }
        }
        return OSTORE_E_IO;
    }
    block_out(n, out);
    return 0;
}

/* A block written whole: its 512 pages, their hashes made here. */
static int64_t block_whole(
    struct ostore* s, const struct ostore_ptr* x, uint8_t* dst, struct ostore_block* out) {
    uint64_t at = pg(x->place[0]);
    dev_read(s, at, dst, BLOCK);
    for (uint32_t i = 0; i < BLOCK; i++) {
        sha256(dst + (uint64_t)i * PAGE, PAGE, out->hash[i]);
        out->place[i] = at + i;
    }
    uint8_t h[HASH];
    sha256(out->hash, sizeof out->hash, h);
    if (!hash_eq(h, x->hash)) {
        report(s, OSTORE_R_WHOLE, at, "a block written whole fails its hash");
        return OSTORE_E_IO;
    }
    return 0;
}

static void node_home(struct ostore_block* node, const struct ostore_ptr* leaf) {
    memcpy(node->home, leaf->place, sizeof node->home);
    node->check = leaf->check;
}

/* Verify a leaf from its pointer alone, including a whole extent's
 * hash and the distinction between zero and missing content. With no
 * destination, verify the bytes and return just the decoded node. */
static int64_t leaf_read(
    struct ostore* s, const struct ostore_ptr* x, uint8_t* dst, struct ostore_block* out) {
    node_home(out, x);
    if (zero_at(s, x, 1)) {
        if (dst)
            memset(dst, 0, (uint64_t)BLOCK * PAGE);
        for (uint32_t i = 0; i < BLOCK; i++) {
            memcpy(out->hash[i], s->zero_hash[0], HASH);
            out->place[i] = 0;
        }
        return 0;
    }
    if (x->place[0] == 0) {
        report(s, OSTORE_R_NODE, 0, "a block known and not on this machine");
        return OSTORE_E_IO;
    }
    if (form_of(x->place[0]) == OSTORE_FORM_WHOLE) {
        return block_whole(s, x, dst ? dst : s->run[0], out);
    }
    return block_nodes(s, x, dst, out);
}

static int64_t block_leaf(struct ostore* s, uint64_t rec, uint64_t block, struct ostore_ptr* leaf) {
    const struct ostore_record* r = object_at(s, rec);
    if (r == NULL || block >= blocks_of(r)) {
        return OSTORE_E_INVALID;
    }
    return path_to(s, r, block, leaf, NULL);
}

int64_t ostore_block_read(
    struct ostore* s, uint64_t rec, uint64_t block, uint8_t* dst, struct ostore_block* out) {
    struct ostore_ptr x;
    int64_t           e = block_leaf(s, rec, block, &x);
    if (e < 0) {
        return e;
    }
    return leaf_read(s, &x, dst, out);
}

int64_t ostore_block_next(struct ostore* s, uint64_t rec, uint64_t from) {
    const struct ostore_record* r = object_at(s, rec);
    if (r == NULL) {
        return OSTORE_E_INVALID;
    }
    uint32_t           h = (uint32_t)r->height;
    uint64_t           b = from;
    struct ostore_scan scan = { 0 };
    /* Bound: a node is passed over only when nothing at or after b's child
     * in it is stored, which happens on the first path alone, at a higher
     * level each time: at most a turn a level and one more. */
    for (uint32_t turn = 0; turn <= OSTORE_LEVELS; turn++) {
        if (b >= blocks_of(r)) {
            return OSTORE_E_NOTFOUND;
        }
        struct ostore_ptr x = r->top;
        uint32_t          l = h;
        int               again = 0;
        for (; l >= 2; l--) {
            if (zero_at(s, &x, l)) {
                return OSTORE_E_NOTFOUND; /* the top: a child taken is never zero */
            }
            if (!read_upper(s, &x, l, &s->walk[l], &scan))
                return OSTORE_E_IO;
            uint32_t k0 = child_of(b, l);
            uint32_t k = k0;
            while (k < BLOCK && zero_at(s, &s->walk[l].child[k], l - 1)) {
                k++;
            }
            if (k == BLOCK) { /* nothing more in this node: the next one */
                b = block_at(pos_at(b, l) + 1, l);
                again = 1;
                break;
            }
            if (k != k0) {
                b = block_at(pos_at(b, l), l) + ((uint64_t)k << (9 * (l - 2)));
            }
            x = s->walk[l].child[k];
        }
        if (!again) {
            return zero_at(s, &x, 1) ? OSTORE_E_NOTFOUND : (int64_t)b;
        }
    }
    need(s, 0, "store: block_next past its bound");
    return OSTORE_E_NOTFOUND;
}

int64_t ostore_block_pages(
    struct ostore*      s,
    uint64_t            rec,
    uint64_t            block,
    uint64_t            pages[OSTORE_BLOCK_PAGES / 64],
    struct ostore_scan* scan) {
    const struct ostore_record* r = object_at(s, rec);
    if (r == NULL || block >= blocks_of(r)) {
        return OSTORE_E_INVALID;
    }
    memset(pages, 0, BLOCK / 8);
    struct ostore_ptr x;
    int64_t           e = path_to(s, r, block, &x, scan);
    if (e < 0) {
        return e;
    }
    if (zero_at(s, &x, 1)) {
        return 0;
    }
    if (x.place[0] == 0) {
        report(s, OSTORE_R_NODE, 0, "a block known and not on this machine");
        return OSTORE_E_IO;
    }
    if (form_of(x.place[0]) == OSTORE_FORM_WHOLE) {
        memset(pages, 0xff, BLOCK / 8);
        return 0;
    }
    if (!node_read(s, &x, 1, &s->walk[1])) {
        return OSTORE_E_IO;
    }
    for (uint32_t i = 0; i < BLOCK; i++) {
        if (!zero_at(s, &s->walk[1].child[i], 0)) {
            bit_set(pages, i);
        }
    }
    return 0;
}

/* ---- Relatives -------------------------------------------------------- */

/* The walk sees earlier replacements in publish order. Ordinary reads
 * and flushes still start at the committed record. */
static const struct ostore_ptr* proposed_top(const struct ostore* s, uint64_t rec) {
    if (s->plan)
        for (uint32_t i = 0; i < s->plan->count; i++)
            if (s->plan->roots[i].rec == rec)
                return &s->plan->roots[i].top;
    return &s->table.rec[rec].top;
}

/* The deletion walk conservatively keeps places it cannot account for.
 * Reversible preparation can refuse instead, even on the last upper read. */
static void preparation_failed(struct ostore* s) {
    if (s->plan)
        s->plan->failed = 1;
}

/* What relative q holds of the path to block, from its top down to level
 * stop, against old, the object's pointers on that path before the
 * transaction (old[l] for the object's levels up to height h): ALL when
 * q's pointer at a level has old's places there, so that everything below
 * is shared, and when a node of q's cannot be read, so that nothing is
 * released; NONE when q has nothing at the position, which one being
 * deleted has not of what lies wholly below its progress; else SOME with
 * q's pointer at level stop in *x. */
static uint32_t rel_walk(
    struct ostore*           s,
    uint64_t                 q,
    uint64_t                 block,
    uint32_t                 stop,
    const struct ostore_ptr* old,
    uint32_t                 h,
    struct ostore_ptr*       x) {
    const struct ostore_record* r = &s->table.rec[q];
    uint32_t                    hq = (uint32_t)r->height;
    if (hq < stop || pos_at(block, hq) != 0) {
        return HOLDS_NONE;
    }
    if ((r->flags & OSTORE_REC_DELETING) != 0
        && block_at(pos_at(block, stop) + 1, stop) <= r->progress)
    {
        return HOLDS_NONE; /* the walk let go of it, or passed it as another's */
    }
    struct ostore_ptr cur = *proposed_top(s, q);
    for (uint32_t l = hq; l >= stop; l--) {
        if (l <= h && same_places(&cur, &old[l])) {
            return HOLDS_ALL;
        }
        if (l == stop) {
            *x = cur;
            return HOLDS_SOME;
        }
        if (zero_at(s, &cur, l) || cur.place[0] == 0) {
            return HOLDS_NONE;
        }
        if (!read_upper(s, &cur, l, &s->rel[l], s->plan ? &s->plan->relatives : NULL)) {
            preparation_failed(s);
            return HOLDS_ALL;
        }
        cur = s->rel[l].child[child_of(block, l)];
    }
    return HOLDS_NONE;
}

/* Return the places of a leaf's pages in out. Return 0 when
 * its node cannot be read. */
static int leaf_places(struct ostore* s, const struct ostore_ptr* x, uint64_t* out) {
    if (zero_at(s, x, 1) || x->place[0] == 0) {
        memset(out, 0, BLOCK * sizeof *out);
        return 1;
    }
    if (form_of(x->place[0]) == OSTORE_FORM_WHOLE) {
        for (uint32_t i = 0; i < BLOCK; i++) {
            out[i] = pg(x->place[0]) + i;
        }
        return 1;
    }
    if (!node_read(s, x, 1, &s->rel[1])) {
        return 0;
    }
    for (uint32_t i = 0; i < BLOCK; i++) {
        out[i] = s->rel[1].child[i].place[0];
    }
    return 1;
}

static int rel_pages(struct ostore* s, const struct ostore_ptr* x) {
    return leaf_places(s, x, s->rel_page);
}

/* What a block's write replaced, released unless a relative holds it at
 * the same position: the old level-1 node, old[1], and the pages s->cand
 * names (their old places, 0 for none). */
static void release_block(
    struct ostore* s, uint64_t rec, uint64_t block, const struct ostore_ptr* old) {
    const struct ostore_record* r = &s->table.rec[rec];
    uint64_t                    q = r->relative;
    int node = old[1].place[0] != 0 && form_of(old[1].place[0]) != OSTORE_FORM_WHOLE;
    for (uint32_t k = 0; q != 0 && q != rec && k < OSTORE_FAMILY_MAX; k++) {
        struct ostore_ptr x;
        uint32_t          got = rel_walk(s, q, block, 1, old, (uint32_t)r->height, &x);
        if (got == HOLDS_ALL) {
            return;
        }
        if (got == HOLDS_SOME) {
            if (!rel_pages(s, &x)) {
                preparation_failed(s);
                return;
            }
            for (uint32_t i = 0; i < BLOCK; i++) {
                if (s->cand[i] != 0 && s->rel_page[i] == s->cand[i]) {
                    s->cand[i] = 0;
                }
            }
        }
        q = s->table.rec[q].relative;
    }
    if (node) {
        release_ptr(s, &old[1], 0);
    }
    for (uint32_t i = 0; i < BLOCK; i++) {
        if (s->cand[i] != 0) {
            release(s, s->cand[i], 1, 0);
        }
    }
}

/* Whether a relative of rec holds all of what old[l] names at block's
 * position of level l. */
static int held_whole(
    struct ostore* s, uint64_t rec, uint64_t block, uint32_t l, const struct ostore_ptr* old) {
    const struct ostore_record* r = &s->table.rec[rec];
    uint64_t                    q = r->relative;
    for (uint32_t k = 0; q != 0 && q != rec && k < OSTORE_FAMILY_MAX; k++) {
        struct ostore_ptr x;
        if (rel_walk(s, q, block, l, old, (uint32_t)r->height, &x) == HOLDS_ALL) {
            return 1;
        }
        q = s->table.rec[q].relative;
    }
    return 0;
}

/* A node above level 1 that a write replaced or the walk passed, old[l],
 * released unless a relative holds it at its position. */
static void release_upper(
    struct ostore* s, uint64_t rec, uint32_t l, uint64_t pos, const struct ostore_ptr* old) {
    if (old[l].place[0] == 0 || held_whole(s, rec, block_at(pos, l), l, old)) {
        return;
    }
    release_ptr(s, &old[l], 0);
}

/* ---- Transactions ----------------------------------------------------- */

void ostore_tx_begin(struct ostore* s) {
    need(s, !s->tx_open && room_floor(s, 0), "store: invalid transaction begin");
    s->tx_open = 1;
    s->tx_gen = s->generation + 1;
    s->tx_written = 0;
    s->tx_rec = 0;
}

/* The pointers of the object being written on block's path as they were
 * before the transaction: old[1] its level-1 pointer, old[l] the node at
 * level l, zero above its height. */
static void path_old(struct ostore* s, uint64_t block, struct ostore_ptr* old) {
    uint32_t h = (uint32_t)s->table.rec[s->tx_rec].height;
    for (uint32_t l = 1; l <= OSTORE_LEVELS; l++) {
        set_zero(s, &old[l], l);
    }
    old[1] = h == 1 ? s->tx_top : s->path[2].node.child[block & (BLOCK - 1)];
    for (uint32_t l = 2; l <= h; l++) {
        old[l] = s->path[l].old;
    }
}

/* The node at level l of the path, written if the transaction changed it,
 * its pointer put into its parent, or as the new top; what it replaced
 * released after the check against relatives. */
static void level_finish(struct ostore* s, uint32_t l, uint32_t h) {
    struct ostore_path* p = &s->path[l];
    if (!p->valid) {
        return;
    }
    if (p->dirty) {
        struct ostore_ptr nw;
        struct ostore_ptr old[OSTORE_LEVELS + 1];
        need(s, s->tx_paths, "store: missing upper node pair");
        upper_write(s, &p->node, l, &nw, &s->tx_path[--s->tx_paths], OSTORE_NODE_PAGES);
        path_old(s, block_at(p->pos, l), old);
        release_upper(s, s->tx_rec, l, p->pos, old);
        if (l < h) {
            s->path[l + 1].node.child[p->pos & (BLOCK - 1)] = nw;
            s->path[l + 1].dirty = 1;
        } else {
            s->tx_top = nw;
        }
    }
    p->valid = 0;
    p->dirty = 0;
}

/* The path's nodes for block, those above level 1: the ones whose position
 * changed finished bottom up, then read top down. A failed read refuses
 * preparation. A direct writer has already changed ownership and must stop. */
static int path_move(struct ostore* s, uint64_t block) {
    uint32_t h = (uint32_t)s->table.rec[s->tx_rec].height;
    uint32_t top = 0;
    for (uint32_t l = h; l >= 2; l--) {
        if (!s->path[l].valid || s->path[l].pos != pos_at(block, l)) {
            top = l;
            break;
        }
    }
    if (top == 0) {
        return 1;
    }
    for (uint32_t l = 2; l <= top; l++) {
        level_finish(s, l, h);
    }
    for (uint32_t l = top; l >= 2; l--) {
        struct ostore_path* p = &s->path[l];
        p->pos = pos_at(block, l);
        p->old = l == h ? s->tx_top : s->path[l + 1].node.child[p->pos & (BLOCK - 1)];
        if (zero_at(s, &p->old, l)) {
            for (uint32_t i = 0; i < BLOCK; i++) {
                set_zero(s, &p->node.child[i], l - 1);
            }
        } else if (!p->old.place[0] || !node_read(s, &p->old, l, &p->node)) {
            need(s, s->plan != NULL, "store: a node on a written block's path cannot be read");
            preparation_failed(s);
            return 0;
        }
        p->valid = 1;
        p->dirty = 0;
    }
    return 1;
}

/* Finish the object's path. Save its proposed top for later relatives
 * or, for a direct writer, update its record immediately. */
static void object_finish(struct ostore* s) {
    if (s->tx_rec == 0) {
        return;
    }
    struct ostore_record* r = &s->table.rec[s->tx_rec];
    uint32_t              h = (uint32_t)r->height;
    for (uint32_t l = 2; l <= h; l++) {
        level_finish(s, l, h);
    }
    if (s->plan) {
        struct ostore_root* root = &s->plan->roots[s->plan->count++];
        root->top = s->tx_top;
        root->changed = s->tx_obj;
    } else {
        ostore_return_work(s, s->tx_path, s->tx_paths, OSTORE_OWED(1));
    }
    s->tx_path = NULL;
    s->tx_paths = 0;
    if (!s->plan && s->tx_obj) {
        uint64_t limit = s->owed + OSTORE_OWED(1);
        r->top = s->tx_top;
        r->generation = s->tx_gen;
        rec_dirty(s, s->tx_rec);
        op_done(s, limit, OSTORE_FLOOR);
    }
    s->tx_rec = 0;
}

void ostore_tx_object(struct ostore* s, uint64_t rec, struct ostore_pair* path, uint32_t paths) {
    need(s, s->tx_open, "store: an object outside a transaction");
    object_finish(s);
    const struct ostore_record* r = object_at(s, rec);
    need(
        s,
        r && r->generation != s->tx_gen && s->promised >= OSTORE_OWED(1) && (!paths || path),
        "store: invalid or unreserved transaction object");
    if (s->plan) {
        struct ostore_plan* p = s->plan;
        need(
            s,
            p->state == OSTORE_BUILD && p->count < OSTORE_PLAN_ROOTS
                && proposed_top(s, rec) == &r->top,
            "store: invalid prepared object");
        p->roots[p->count] = (struct ostore_root){ .rec = rec, .path = path, .paths = paths };
    }
    s->tx_path = path;
    s->tx_paths = paths;
    s->tx_rec = rec;
    s->tx_block = UINT64_MAX;
    s->tx_top = s->table.rec[rec].top;
    s->tx_obj = 0;
    for (uint32_t l = 0; l <= OSTORE_LEVELS; l++) {
        s->path[l].valid = 0;
        s->path[l].dirty = 0;
    }
}

/* Each page of the block against the node as loaded: the same, its own,
 * or zeros. The pages that changed, and in *own those to write. */
static uint32_t classify(struct ostore* s, const struct ostore_block* node, uint32_t* own) {
    uint32_t changed = 0;
    *own = 0;
    for (uint32_t i = 0; i < BLOCK; i++) {
        int was_zero = hash_eq(node->hash[i], s->zero_hash[0]);
        if (hash_eq(s->page_hash[i], s->zero_hash[0])) {
            s->page_state[i] = PAGE_ZERO;
            changed += !was_zero;
        } else if (hash_eq(s->page_hash[i], node->hash[i])) {
            need(s, node->place[i] != 0, "store: a page kept that has no place");
            s->page_state[i] = PAGE_SAME;
        } else {
            s->page_state[i] = PAGE_OWN;
            (*own)++;
            changed++;
        }
    }
    return changed;
}

/* The fold (docs/revisions.md decision 4, by run): while the pages kept
 * and the new run would lie in more than OSTORE_FOLD_RUNS runs of
 * consecutive places, the shortest run of kept pages is written again
 * with the new ones, from memory. */
static void fold(struct ostore* s, const struct ostore_block* node, uint32_t* own) {
    uint32_t n = 0;
    for (uint32_t i = 0; i < BLOCK; i++) {
        if (s->page_state[i] == PAGE_SAME) {
            s->sort[n++] = (struct ostore_sort){ node->place[i], i, 0 };
        }
    }
    sort_places(s->sort, n);
    uint32_t runs = 0;
    for (uint32_t k = 0; k < n; k++) {
        if (k == 0 || s->sort[k].place != s->sort[k - 1].place + 1) {
            s->run_at[runs] = k;
            s->run_len[runs++] = 0;
        }
        s->run_len[runs - 1]++;
    }
    for (uint32_t turn = 0; turn < BLOCK && runs + (*own > 0) > OSTORE_FOLD_RUNS; turn++) {
        uint32_t f = 0;
        for (uint32_t j = 1; j < runs; j++) {
            f = s->run_len[j] < s->run_len[f] ? j : f;
        }
        for (uint32_t k = 0; k < s->run_len[f]; k++) {
            s->page_state[s->sort[s->run_at[f] + k].page] = PAGE_OWN;
        }
        *own += s->run_len[f];
        s->run_at[f] = s->run_at[runs - 1];
        s->run_len[f] = s->run_len[runs - 1];
        runs--;
        s->st_folds++;
    }
}

/* Places for the block's own pages in page order, and for the node's first
 * copy, len pages, at the start of the first run when it fits: the runs in
 * s->seg, the node's place in *first or 0. */
static uint32_t runs_place(struct ostore* s, uint32_t own, uint32_t len, uint64_t* first) {
    uint32_t nseg = 0;
    uint32_t placed = 0;
    *first = 0;
    for (uint32_t turn = 0; turn <= BLOCK && (placed < own || turn == 0); turn++) {
        uint32_t lead = turn == 0 ? len : 0; /* the node, before the first run's pages */
        uint32_t want = own - placed + lead;
        want = want > BLOCK ? BLOCK : want;
        uint64_t at = 0;
        uint32_t got = find_range(s, &s->run_cursor, want, NO_EXTENT, 0, &at);
        need(s, got > 0, "store: no free page for a transaction's run");
        if (lead > 0 && got < lead) {
            lead = 0; /* too short for the node: it goes to its pair */
        }
        uint32_t pages = got - lead > own - placed ? own - placed : got - lead;
        if (lead + pages == 0) {
            continue;
        }
        take(s, at, lead + pages);
        if (lead > 0) {
            *first = at;
        }
        s->seg[nseg++] = (struct ostore_range){ at, lead + pages, lead };
        placed += pages;
    }
    need(s, placed == own, "store: a block's pages not placed");
    return nseg;
}

/* Each run of s->seg written in one write: the node first where the run
 * has it, then the block's own pages in page order. */
static void runs_write(struct ostore* s, const uint8_t* src, uint32_t nseg) {
    uint32_t i = 0;
    for (uint32_t g = 0; g < nseg; g++) {
        const struct ostore_range* r = &s->seg[g];
        if (r->used > 0) {
            memcpy(s->run[0], s->nenc, (uint64_t)r->used * PAGE);
        }
        for (uint32_t j = r->used; j < r->pages; j++) {
            while (i < BLOCK && s->page_state[i] != PAGE_OWN) {
                i++;
            }
            need(s, i < BLOCK, "store: a run longer than the block's own pages");
            memcpy(s->run[j], src + (uint64_t)i * PAGE, PAGE);
            i++;
        }
        dev_write(s, r->page, s->run, r->pages);
        s->st_pages += r->pages - r->used;
    }
}

/* A block written whole into a wholly free extent: page i at its page i,
 * zeros too, and no node stored. A write a run of pages of zeros or not,
 * the zeros from s->run and never from src, which ostore_stage may not
 * read there. */
static void write_whole(struct ostore* s, uint64_t e, const uint8_t* src, struct ostore_ptr* nw) {
    uint64_t at = e * BLOCK;
    take(s, at, BLOCK);
    uint32_t j = 0;
    for (uint32_t i = 0; i < BLOCK; i = j) { /* Bound: a run a turn, j past i */
        int zero = s->page_state[i] == PAGE_ZERO;
        for (j = i + 1; j < BLOCK && (s->page_state[j] == PAGE_ZERO) == zero; j++) {}
        if (zero) {
            memset(s->run, 0, (uint64_t)(j - i) * PAGE);
        }
        dev_write(s, at + i, zero ? s->run[0] : src + (uint64_t)i * PAGE, j - i);
    }
    for (uint32_t i = 0; i < BLOCK; i++) {
        s->page_new[i] = at + i;
    }
    sha256(s->page_hash, sizeof s->page_hash, nw->hash);
    nw->place[0] = mk(OSTORE_FORM_WHOLE, at);
    nw->place[1] = 0;
    nw->check = 0;
    s->st_whole++;
    s->st_pages += BLOCK;
}

/* A block written as its changed pages and a node: the pages placed, the
 * node made and written, its first copy before the first run's pages,
 * each run in one write. The new places in s->page_new, the pointer in nw. */
static void write_nodes(
    struct ostore*             s,
    const uint8_t*             src,
    const struct ostore_block* node,
    uint32_t                   own,
    struct ostore_ptr*         nw) {
    fold(s, node, &own);
    uint32_t nonzero = 0;
    for (uint32_t i = 0; i < BLOCK; i++) {
        nonzero += s->page_state[i] != PAGE_ZERO;
    }
    uint32_t len = nonzero <= OSTORE_SPARSE1_MAX ? 1 : 5;
    uint64_t first = 0;
    uint32_t nseg = runs_place(s, own, len, &first);
    uint32_t sg = 0;
    uint64_t at = s->seg[0].page + s->seg[0].used;
    for (uint32_t i = 0; i < BLOCK; i++) {
        struct ostore_ptr* c = &s->l1.child[i];
        if (s->page_state[i] == PAGE_ZERO) {
            set_zero(s, c, 0);
            s->page_new[i] = 0;
            continue;
        }
        if (s->page_state[i] == PAGE_SAME) {
            memcpy(c->hash, node->hash[i], HASH);
            s->page_new[i] = node->place[i];
        } else {
            for (; at == s->seg[sg].page + s->seg[sg].pages; at = s->seg[sg].page + s->seg[sg].used)
            {
                sg++; /* Bound: nseg runs */
                need(s, sg < nseg, "store: a page past its runs");
            }
            memcpy(c->hash, s->page_hash[i], HASH);
            s->page_new[i] = at++;
        }
        c->place[0] = s->page_new[i];
        c->place[1] = 0;
        c->check = 0;
    }
    uint32_t form = node_encode(s, &s->l1, 1, 0, s->nenc);
    need(s, form_pages(form) == len, "store: a node not the length it was given");
    uint64_t places[2];
    node_places(s, len, first, places);
    runs_write(s, src, nseg);
    if (first == 0) {
        dev_write(s, places[0], s->nenc, len);
    }
    dev_write(s, places[1], s->nenc, len);
    nw->check = node_sums(s, s->nenc, form, &s->l1, nw->hash);
    nw->place[0] = mk(form, places[0]);
    nw->place[1] = mk(form, places[1]);
    s->st_nodes++;
    s->st_node_pages += 2 * len;
}

/* The hash of each page of a block to write: the node's for a page that
 * changed has no bit for (ostore_stage), the zero hash for a page of
 * zeros, known without hashing it, else its hash. 0 when a page at or past
 * the object's size is not zeros. */
static int src_hash(
    struct ostore*              s,
    const struct ostore_record* r,
    uint64_t                    block,
    const uint8_t*              src,
    const uint64_t*             changed,
    const struct ostore_block*  node) {
    for (uint32_t i = 0; i < BLOCK; i++) {
        const uint8_t* page = src + (uint64_t)i * PAGE;
        if (changed != NULL && !bit(changed, i)) {
            memcpy(s->page_hash[i], node->hash[i], HASH);
        } else if (is_zero(page, PAGE)) { /* far cheaper than its hash, and common */
            memcpy(s->page_hash[i], s->zero_hash[0], HASH);
        } else {
            sha256(page, PAGE, s->page_hash[i]);
        }
    }
    uint64_t first = block * BLOCK;
    for (uint64_t i = r->size > first ? r->size - first : 0; i < BLOCK; i++) {
        if (!hash_eq(s->page_hash[i], s->zero_hash[0])) {
            return 0;
        }
    }
    return 1;
}

/* Build a replacement from the page hashes in s->page_hash. Leave
 * the old node, its places and the transaction path alone. On success
 * nw and s->page_new describe the new leaf. Return 0 for no change. */
static int leaf_build(
    struct ostore* s, const uint8_t* src, const struct ostore_block* node, struct ostore_ptr* nw) {
    uint32_t own = 0;
    if (classify(s, node, &own) == 0)
        return 0;
    uint32_t zeros = 0;
    for (uint32_t i = 0; i < BLOCK; i++) {
        zeros += s->page_state[i] == PAGE_ZERO;
    }
    if (zeros == BLOCK) {
        memset(s->page_new, 0, sizeof s->page_new);
        set_zero(s, nw, 1);
        return 1;
    }
    uint64_t whole = own > OSTORE_WHOLE_PAGES ? find_whole(s) : NO_EXTENT;
    if (whole != NO_EXTENT) {
        write_whole(s, whole, src, nw);
    } else {
        write_nodes(s, src, node, own, nw);
    }
    return 1;
}

/* Block b of a tree being let go of, old[1] its pointer: its pages' places
 * into s->cand, from its node or its extent, and they and the node let go
 * of unless a relative has them there. Of a node that cannot be read,
 * which was reported, the node alone: its pages stay in use, lost with
 * it. */
static void release_leaf(struct ostore* s, uint64_t rec, uint64_t b, const struct ostore_ptr* old) {
    const struct ostore_ptr* x = &old[1];
    memset(s->cand, 0, sizeof s->cand);
    if (form_of(x->place[0]) == OSTORE_FORM_WHOLE) {
        for (uint32_t i = 0; i < BLOCK; i++) {
            s->cand[i] = pg(x->place[0]) + i;
        }
    } else if (node_read(s, x, 1, &s->walk[1])) {
        for (uint32_t i = 0; i < BLOCK; i++) {
            s->cand[i] = s->walk[1].child[i].place[0];
        }
    } else {
        preparation_failed(s);
    }
    release_block(s, rec, b, old);
}

/* Install the replacement leaf on the current path. Compare old and new places
 * before walking the family, which reuses rel_page. A discard has no
 * cached node and a hash-only leaf has no local places to release. */
static void tx_install(
    struct ostore*           s,
    const struct ostore_ptr* old,
    const struct ostore_ptr* leaf,
    const uint64_t*          before,
    const uint64_t*          after) {
    uint64_t rec = s->tx_rec;
    uint64_t block = s->tx_block;
    if (before) {
        for (uint32_t i = 0; i < BLOCK; i++)
            s->cand[i] = before[i] != after[i] ? before[i] : 0;
        release_block(s, rec, block, old);
    } else if (old[1].place[0]) {
        release_leaf(s, rec, block, old);
    }
    if (s->table.rec[rec].height == 1) {
        s->tx_top = *leaf;
    } else {
        s->path[2].node.child[block & (BLOCK - 1)] = *leaf;
        s->path[2].dirty = 1;
    }
    s->tx_obj = 1;
}

static int tx_position(struct ostore* s, uint64_t rec, uint64_t block, struct ostore_ptr* old) {
    need(
        s,
        s->tx_written < OSTORE_TX_BLOCKS_MAX && s->tx_rec == rec
            && (s->tx_block == UINT64_MAX || block > s->tx_block),
        "store: too many blocks or out of order");
    s->tx_written++;
    s->tx_block = block;
    if (!path_move(s, block))
        return 0;
    path_old(s, block, old);
    return 1;
}

int64_t ostore_tx_discard(struct ostore* s, uint64_t rec, uint64_t block) {
    need(s, s->tx_open, "store: a discard outside a transaction");
    const struct ostore_record* r = object_at(s, rec);
    if (!r || block >= blocks_of(r))
        return OSTORE_E_INVALID;
    struct ostore_ptr old[OSTORE_LEVELS + 1];
    if (!tx_position(s, rec, block, old))
        return OSTORE_E_IO;
    if (!zero_at(s, &old[1], 1)) {
        struct ostore_ptr leaf;
        set_zero(s, &leaf, 1);
        tx_install(s, old, &leaf, NULL, NULL);
    }
    return 0;
}

/* A reader or a new flush may still select the committed roots up to
 * the decision. The bitmap changes during apply precede the root switch. */
static int can_snapshot(const struct ostore* s) {
    return !s->tx_open || (s->plan && s->plan->state != OSTORE_APPLY);
}

/* Volatile readers name physical places. The family walk still releases
 * exactly what loses its last durable owner, even if a different clone
 * goes last. Keep the verified places so unpin need not reread an old
 * node that may since have been damaged. */
static int pin_page(struct ostore_pin* pin, uint32_t capacity, uint64_t p) {
    uint64_t w = p / 64;
    uint32_t i = 0;
    while (i < pin->count && pin->words[i].word != w)
        i++;
    if (i == pin->count) {
        if (i == capacity)
            return 0;
        pin->words[pin->count++] = (struct ostore_hold){ .word = w };
    }
    pin->words[i].mask |= 1ull << (p % 64);
    return 1;
}

int64_t ostore_pin(
    struct ostore*      s,
    uint64_t            rec,
    uint64_t            block,
    struct ostore_pin*  pin,
    struct ostore_hold* words,
    uint32_t            capacity) {
    need(s, can_snapshot(s) && is_zero(&pin->leaf, sizeof pin->leaf), "store: invalid pin");
    struct ostore_pin next = { .words = words };
    int64_t           e = block_leaf(s, rec, block, &next.leaf);
    if (e < 0)
        return e;
    if (leaf_read(s, &next.leaf, NULL, &s->scratch) < 0)
        return OSTORE_E_IO;
    for (uint32_t i = 0; i < BLOCK; i++) {
        uint64_t p = s->scratch.place[i];
        if (p && !pin_page(&next, capacity, p))
            return OSTORE_E_FULL;
    }
    if (next.leaf.place[1]) {
        uint32_t len = form_pages(form_of(next.leaf.place[0]));
        for (uint32_t c = 0; c < 2; c++)
            for (uint32_t i = 0; i < len; i++)
                if (!pin_page(&next, capacity, pg(next.leaf.place[c]) + i))
                    return OSTORE_E_FULL;
    }
    for (uint32_t i = 0; i < next.count; i++) {
        struct ostore_hold* h = &words[i];
        uint64_t            b = h->word / (PAGE / 8);
        need(
            s,
            (s->live[h->word] & h->mask) == h->mask
                && !(((s->next[h->word] ^ s->prior[h->word]) | s->temporary[h->word]) & h->mask),
            "store: pin outside committed storage");
        h->next = s->pins[b];
        s->pins[b] = h;
    }
    s->pin_words += next.count;
    *pin = next;
    return 0;
}

int64_t ostore_pin_read(
    struct ostore* s, const struct ostore_pin* pin, uint8_t* dst, struct ostore_block* node) {
    need(s, pin->count || zero_at(s, &pin->leaf, 1), "store: read without a pin");
    return leaf_read(s, &pin->leaf, dst, node);
}

/* Only the intersection with temporary has passed its releasing flush.
 * Leave next and prior alone, even while that flush is being written. */
void ostore_unpin(struct ostore* s, struct ostore_pin* pin) {
    need(s, pin->count || zero_at(s, &pin->leaf, 1), "store: unpin without a pin");
    for (uint32_t i = 0; i < pin->count; i++) {
        struct ostore_hold*  h = &pin->words[i];
        struct ostore_hold** head = &s->pins[h->word / (PAGE / 8)];
        struct ostore_hold** link = head;
        uint64_t             left = s->pin_words;
        while (*link && *link != h && left) {
            link = &(*link)->next;
            left--;
        }
        need(s, left && *link == h, "store: missing reader hold");
        *link = h->next;
        s->pin_words--;
        uint64_t drop = s->temporary[h->word] & h->mask;
        left = s->pin_words;
        for (struct ostore_hold* other = *head; drop && other; other = other->next) {
            need(s, left-- > 0, "store: cycle in reader holds");
            if (other->word == h->word)
                drop &= ~other->mask;
        }
        for (uint32_t j = 0; drop && j < 64; j++, drop >>= 1)
            if (drop & 1)
                temporary_range(s, h->word * 64 + j, 1, ABANDON);
    }
    *pin = (struct ostore_pin){ 0 };
}

int ostore_reserve_work(struct ostore* s, struct ostore_pair* pairs, uint32_t n, uint64_t credit) {
    need(s, (!s->tx_open || s->plan) && n <= OSTORE_LEVELS + 2, "store: invalid reservation");
    if (!room_for(s, credit + 2 * n * OSTORE_NODE_PAGES, 0)
        || !pairs_take(s, pairs, n, OSTORE_NODE_PAGES))
        return 0;
    s->promised += credit;
    return 1;
}

void ostore_return_work(struct ostore* s, struct ostore_pair* pairs, uint32_t n, uint64_t credit) {
    need(s, credit <= s->promised, "store: invalid refund");
    for (uint32_t i = 0; i < n; i++) {
        for (uint32_t c = 0; c < 2; c++)
            temporary_range(s, pairs[i].page[c], OSTORE_NODE_PAGES, ABANDON);
        pairs[i] = (struct ostore_pair){ 0 };
    }
    s->promised -= credit;
}

/* At staging only places different from the base are ours. From
 * then on temporary distinguishes our pages from borrowed ones. */
static void private_places(
    struct ostore*               s,
    const struct ostore_private* work,
    const uint64_t*              places,
    const uint64_t*              base,
    enum lifetime                how) {
    const struct ostore_ptr* x = &work->leaf;
    if (!x->place[0] || same_places(x, &work->base))
        return;
    uint32_t form = form_of(x->place[0]);
    if (form == OSTORE_FORM_WHOLE) {
        temporary_range(s, pg(x->place[0]), BLOCK, how);
        return;
    }
    for (uint32_t i = 0; i < BLOCK; i++) {
        uint64_t p = places[i];
        if (p && (base ? p != base[i] : bit(s->temporary, p)))
            temporary_range(s, p, 1, how);
    }
    for (uint32_t i = 0; i < 2; i++)
        temporary_range(s, pg(x->place[i]), form_pages(form), how);
}

/* A prepared block's data and retained tails together cover its
 * next write. Release the tails on commit, abandonment or resumption. */
static void unretain(struct ostore* s, const struct ostore_private* work) {
    need(s, s->promised >= work->credit, "store: missing rewrite credits");
    s->promised -= work->credit;
    for (uint32_t c = 0; c < 2; c++) {
        const struct ostore_range* r = &work->retained[c];
        if (r->pages > r->used)
            temporary_range(s, r->page + r->used, r->pages - r->used, ABANDON);
    }
}

/* A checked rewrite recovers exactly its old pair, including the part
 * occupied by the leaf. Verify the inventory before consuming anything. */
int ostore_resume(
    struct ostore*             s,
    struct ostore_private*     work,
    struct ostore_pair*        pair,
    const struct ostore_block* cached) {
    need(s, (!s->tx_open || s->plan) && work->retained[0].pages, "store: resume without a promise");
    if (!cached && !rel_pages(s, &work->leaf))
        return 0;
    private_places(s, work, cached ? cached->place : s->rel_page, NULL, ABANDON);
    unretain(s, work);
    for (uint32_t c = 0; c < 2; c++) {
        uint64_t p = work->retained[c].page;
        take(s, p, OSTORE_NODE_PAGES);
        temporary_range(s, p, OSTORE_NODE_PAGES, STAGE);
        pair->page[c] = p;
    }
    s->promised += OSTORE_RUN_PAGES;
    need(s, room_floor(s, 0), "store: a prepared rewrite lost its credits");
    memset(work, 0, sizeof *work);
    return 1;
}

void ostore_abandon(struct ostore* s, struct ostore_private* work) {
    need(s, !s->tx_open || s->plan, "store: abandonment inside a transaction");
    unretain(s, work);
    /* If both node copies failed, leave the temporary places quarantined
     * until reopen. Never infer their ownership from damaged bytes. */
    if (work->rec && !same_places(&work->leaf, &work->base) && rel_pages(s, &work->leaf))
        private_places(s, work, s->rel_page, NULL, ABANDON);
    memset(work, 0, sizeof *work);
}

int64_t ostore_reload(
    struct ostore* s, const struct ostore_private* work, uint8_t* dst, struct ostore_block* node) {
    if (!work->rec)
        return OSTORE_E_INVALID;
    return leaf_read(s, &work->leaf, dst, node);
}

static void spill_finish(
    struct ostore* s, struct ostore_target target, struct ostore_private* next, uint64_t free) {
    if (target.mode != OSTORE_SPILL) {
        need(s, free - s->free_pages <= OSTORE_RUN_PAGES, "store: rewrite exceeded its credit");
        next->credit = OSTORE_RUN_PAGES - (uint32_t)(free - s->free_pages);
        s->promised += next->credit;
        for (uint32_t c = 0; c < 2; c++) {
            struct ostore_range* r = &s->node_range[c];
            next->retained[c] = *r;
            temporary_range(s, r->page + r->used, r->pages - r->used, STAGE);
            r->used = r->pages;
        }
    }
    ostore_abandon(s, target.work);
    *target.work = *next;
}

/* Only the frozen Space walk supplies edits. A cache hit supplies
 * immutable places regardless of when the frame was loaded. */
int64_t ostore_tx_adopt(
    struct ostore*               s,
    uint64_t                     block,
    const struct ostore_private* work,
    const struct ostore_block*   cached) {
    need(s, s->plan && s->plan->state == OSTORE_BUILD, "store: adoption outside preparation");
    const struct ostore_record* r = object_at(s, s->tx_rec);
    const struct ostore_ptr*    leaf = &work->leaf;
    if (!r || work->rec != s->tx_rec || work->block != block || block >= blocks_of(r)
        || !ptr_ok(s, leaf, 1, CTX_L1) || (!leaf->place[0] && !zero_at(s, leaf, 1)))
        goto invalid;
    struct ostore_ptr old[OSTORE_LEVELS + 1];
    if (!tx_position(s, work->rec, block, old))
        return OSTORE_E_IO;
    if (memcmp(&old[1], &work->base, sizeof work->base))
        goto invalid;
    if (cached
        && (memcmp(cached->home, leaf->place, sizeof cached->home) || cached->check != leaf->check))
        goto invalid;

    /* Even an unchanged leaf must pass the path checks above. There
     * are then no places to promote or retire. */
    if (!memcmp(leaf, &work->base, sizeof *leaf))
        return 0;
    if ((!cached && !leaf_places(s, leaf, s->scratch.place)) || !rel_pages(s, &work->base)) {
        preparation_failed(s);
        return OSTORE_E_IO;
    }
    const uint64_t* after = cached ? cached->place : s->scratch.place;
    for (uint32_t i = 0; i < BLOCK; i++) {
        uint64_t p = after[i];
        if (p
            && (p < s->area_first || p >= s->area_end
                || (p != s->rel_page[i] && !bit(s->temporary, p))))
            goto invalid;
    }
    private_places(s, work, after, NULL, PROPOSE);
    tx_install(s, old, leaf, s->rel_page, after);
    return 0;
invalid:
    preparation_failed(s);
    return OSTORE_E_INVALID;
}

int64_t ostore_stage(
    struct ostore*       s,
    uint64_t             rec,
    uint64_t             block,
    const uint8_t*       src,
    const uint64_t*      changed,
    struct ostore_block* node,
    struct ostore_target target) {
    need(
        s,
        target.pair && (target.work ? !s->tx_open || s->plan : s->tx_open && !s->plan),
        "store: wrong staging destination");
    const struct ostore_record* r = object_at(s, rec);
    if (!r || block >= blocks_of(r) || !src || !node)
        return OSTORE_E_INVALID;

    struct ostore_ptr          old[OSTORE_LEVELS + 1];
    const struct ostore_block* base = node;
    if (target.work && target.work->rec) {
        const struct ostore_private* work = target.work;
        if (work->rec != rec || work->block != block)
            return OSTORE_E_INVALID;
        if (path_to(s, r, block, &old[1], NULL) < 0)
            return OSTORE_E_IO;
        if (memcmp(&old[1], &work->base, sizeof old[1]))
            return OSTORE_E_INVALID;
        if (leaf_read(s, &old[1], NULL, &s->scratch) < 0)
            return OSTORE_E_IO;
        base = &s->scratch;
    }
    if (!src_hash(s, r, block, src, changed, base))
        return OSTORE_E_INVALID;
    if (target.work && base == node) {
        memcpy(old[1].place, node->home, sizeof node->home);
        old[1].check = node->check;
        sha256(node->hash, sizeof node->hash, old[1].hash);
    } else if (!target.work) {
        if (!tx_position(s, rec, block, old))
            return OSTORE_E_IO;
        uint8_t h[HASH];
        sha256(node->hash, sizeof node->hash, h);
        need(s, hash_eq(h, old[1].hash), "store: a block written against a node it does not have");
    }
    need(s, s->promised >= OSTORE_RUN_PAGES, "store: missing data credits");
    s->promised -= OSTORE_RUN_PAGES;
    uint64_t free = s->free_pages;
    node_begin(s, target.pair);
    struct ostore_ptr leaf;
    int               replaced = leaf_build(s, src, base, &leaf);
    if (target.work) {
        struct ostore_private next = {
            .rec = rec, .block = block, .base = old[1], .leaf = replaced ? leaf : old[1]
        };
        if (replaced)
            private_places(s, &next, s->page_new, base->place, STAGE);
        spill_finish(s, target, &next, free);
    } else if (replaced) {
        tx_install(s, old, &leaf, node->place, s->page_new);
    }
    node_end(s);
    if (replaced) {
        node_home(node, &leaf);
        memcpy(node->hash, s->page_hash, sizeof node->hash);
        memcpy(node->place, s->page_new, sizeof node->place);
    } else if (base != node) {
        *node = *base;
    }
    return 0;
}

void ostore_consumed(struct ostore* s, struct ostore_private* work) {
    unretain(s, work);
    memset(work, 0, sizeof *work);
}

int64_t ostore_tx_end(struct ostore* s) {
    need(s, s->tx_open && !s->plan, "store: a transaction ended that was not begun");
    object_finish(s);
    need(s, room_floor(s, 0), "store: transaction exhausted flush room");
    s->tx_open = 0;
    if (s->tx_written > 0) {
        s->generation = s->tx_gen;
        s->st_commits++;
        s->changed = 1;
    }
    return (int64_t)s->generation;
}

/* ---- Reversible preparation ------------------------------------------- */

void ostore_plan_begin(struct ostore* s, struct ostore_plan* plan) {
    ostore_tx_begin(s);
    plan->count = plan->cleanup = plan->end = 0;
    plan->bitmap = s->bitmap_pages;
    plan->state = OSTORE_BUILD;
    plan->failed = 0;
    plan->marks = 0;
    memset(&plan->relatives, 0, sizeof plan->relatives);
    s->plan = plan;
}

/* Finish even the last family's reads before deciding. The caller has
 * validated the births and unlinks. Hold their debt across all batches
 * until the caller takes it over under the last step's lock. */
int64_t ostore_decide(struct ostore* s, int publish, uint64_t marks) {
    struct ostore_plan* p = s->plan;
    need(s, p && p->state == OSTORE_BUILD, "store: repeated publication decision");
    if (publish && !p->failed)
        object_finish(s);
    s->tx_rec = 0;
    s->tx_path = NULL;
    s->tx_paths = 0;
    p->state = OSTORE_CANCEL;
    if (p->failed)
        return OSTORE_E_IO;
    if (!publish)
        return 0;
    if (marks > s->free_pages || !room_floor(s, marks))
        return OSTORE_E_FULL;
    s->promised += marks;
    p->marks = marks;
    p->state = OSTORE_APPLY;
    return 0;
}

/* One bitmap page. Pending releases for other commits, including
 * those of an older flush in flight, are disjoint from both masks. */
static void settle_page(struct ostore* s, uint32_t b) {
    s->released[b] &= (uint8_t)~REL_PLAN;
    uint64_t w0 = (uint64_t)b * (PAGE / 8);
    for (uint64_t w = w0; w < w0 + PAGE / 8; w++) {
        uint64_t change = s->next[w] & s->prior[w];
        if (!change)
            continue;
        s->prior[w] &= ~change;
        if (s->plan->state == OSTORE_CANCEL) {
            s->next[w] &= ~change;
            continue;
        }
        uint64_t promote = change & s->temporary[w];
        s->temporary[w] &= ~promote;
        s->temporary_pages -= popcount(promote);
        s->next[w] &= ~promote;
        if (change != promote) {
            s->released[b] |= REL_NEXT;
            s->next_pages += popcount(change & ~promote);
        }
        s->bitmap_dirty[b] = 1;
    }
}

/* Each path pair is still in its owner's hands. After promotion only
 * its unused suffix is temporary, including both ranges for a zero. */
static void path_refund(struct ostore* s, struct ostore_root* root) {
    /* An object may have accumulated many small reservations. */
    for (uint32_t i = 0; root->paths && i < OSTORE_LEVELS + 2; i++) {
        struct ostore_pair* pair = &root->path[--root->paths];
        for (uint32_t c = 0; c < 2; c++) {
            uint64_t page = pair->page[c];
            uint32_t n = 0;
            while (n < OSTORE_NODE_PAGES && !bit(s->temporary, page + n))
                n++;
            temporary_range(s, page + n, OSTORE_NODE_PAGES - n, ABANDON);
            pair->page[c] = 0;
        }
    }
}

/* No reads, allocation or refusal. Skip at most 64 empty summaries,
 * process one bitmap page or one batch of path pairs, or switch the bounded root set. */
int ostore_plan_step(struct ostore* s) {
    struct ostore_plan* p = s->plan;
    need(s, p && p->state != OSTORE_BUILD, "store: undecided publication");
    if (p->bitmap < p->end) {
        for (uint32_t i = 0; i < 64 && p->bitmap < p->end; i++) {
            uint32_t b = p->bitmap++;
            if (s->released[b] & REL_PLAN) {
                settle_page(s, b);
                break;
            }
        }
        return 0;
    }
    if (p->state == OSTORE_CANCEL) {
        s->tx_open = 0;
        s->plan = NULL;
        return 1;
    }
    if (p->cleanup < p->count) {
        struct ostore_root* root = &p->roots[p->cleanup];
        path_refund(s, root);
        if (!root->paths)
            p->cleanup++;
        return 0;
    }
    s->tx_gen = s->generation + 1; /* an unrelated flush may have advanced it */
    uint64_t debt = p->count * OSTORE_OWED(1);
    uint64_t limit = s->owed + debt;
    ostore_return_work(s, NULL, 0, debt + p->marks);
    for (uint32_t i = 0; i < p->count; i++) {
        const struct ostore_root* root = &p->roots[i];
        if (root->changed) {
            struct ostore_record* r = &s->table.rec[root->rec];
            r->top = root->top;
            r->generation = s->tx_gen;
            rec_dirty(s, root->rec);
        }
    }
    op_done(s, limit, OSTORE_FLOOR);
    s->plan = NULL;
    (void)ostore_tx_end(s);
    return 1;
}

/* ---- Deleting --------------------------------------------------------- */

/* An object is deleted in pieces, each under one hold of the embedder's
 * lock (ostore_step). Its record says how far it is: what it owns is
 * marked one record a step, each put on the dying list in its turn, so
 * nothing recurses; then its tree is let go of in block order, progress
 * the blocks passed; then the record is free. A block's pages and node are
 * let go of unless a relative has them at their position, and a node above
 * once the walk has passed its last block, by the rule a transaction
 * releases what it replaced by (release_block, release_upper). A relative
 * asked in its turn has nothing that lies wholly below this progress
 * (rel_walk), so of two that share a page the one that passes it second
 * lets go of it.
 *
 * The next flush to begin writes the record with its progress and the
 * bitmap without the released pages, even those still pinned in memory.
 * The drive never has one without the other.
 * After a power cut the walk goes on from the progress the drive has. */

/* Whether the walk, standing at block, passes what old[level] names at
 * block's position, to its end: zeros or nothing on this machine,
 * wherever the walk stands in it, and what a relative has all of, where
 * it begins. A progress inside a child of zeros is none that a step of
 * this core leaves, but one the open takes, which a table another writer
 * made may have: so the walk goes on from any progress within the tree,
 * and reads no node that is not one. */
static int walk_passes(
    struct ostore* s, uint64_t rec, uint64_t block, uint32_t level, const struct ostore_ptr* old) {
    if (zero_at(s, &old[level], level) || old[level].place[0] == 0) {
        return 1;
    }
    return block % block_at(1, level) == 0 && held_whole(s, rec, block, level, old);
}

/* The nodes of level from and above that end where the walk now stands,
 * old[l] each: let go of unless a relative has one at its position. */
static void walk_ended(
    struct ostore* s, uint64_t rec, uint32_t from, const struct ostore_ptr* old) {
    const struct ostore_record* r = &s->table.rec[rec];
    for (uint32_t l = from; l <= r->height && r->progress % block_at(1, l) == 0; l++) {
        release_upper(s, rec, l, pos_at(r->progress - 1, l), old);
    }
}

/* A piece of the walk of record rec's tree, from its progress on:
 * positions in block order until OSTORE_STEP_READS nodes were read or
 * OSTORE_STEP_MOVES positions passed. From the top down the path to the
 * block the walk stands at, a child that is passed (walk_passes) is one
 * move whatever it covers, to its end and past the children of zeros
 * after it; else the block is let go of (release_leaf). A node on the path
 * that cannot be read, reported, is passed with all it named, which stays
 * in use. The record's progress is further on when it returns. */
static void tree_step(struct ostore* s, uint64_t rec) {
    struct ostore_record* r = &s->table.rec[rec];
    uint32_t              h = (uint32_t)r->height;
    uint64_t              span = block_at(1, h);
    uint64_t              reads = s->reads;
    uint64_t              at[OSTORE_LEVELS + 1]; /* the position s->walk holds at each level */
    uint32_t              have = 0;
    struct ostore_ptr     old[OSTORE_LEVELS + 1];
    for (uint32_t l = 1; l <= OSTORE_LEVELS; l++) {
        set_zero(s, &old[l], l);
    }
    old[h] = r->top;
    if (walk_passes(s, rec, r->progress, h, old)) {
        r->progress = span;
    }
    /* One position at the least, whatever asking the relatives of the top
     * read: a step that moved nothing would be run again and move nothing
     * again. */
    for (uint32_t move = 0;
         r->progress < span
         && (move == 0 || (move < OSTORE_STEP_MOVES && s->reads - reads < OSTORE_STEP_READS));
         move++)
    {
        uint64_t b = r->progress;
        uint32_t l = h;
        int      lost = 0;
        int      pass = 0;
        while (l >= 2 && !lost && !pass) { /* Bound: a level a turn */
            if ((have >> l & 1) == 0 || at[l] != pos_at(b, l)) {
                have &= ~(1u << l);
                lost = !node_read(s, &old[l], l, &s->walk[l]);
                if (lost) {
                    break;
                }
                have |= 1u << l;
                at[l] = pos_at(b, l);
            }
            old[l - 1] = s->walk[l].child[child_of(b, l)];
            pass = walk_passes(s, rec, b, l - 1, old);
            l -= !pass;
        }
        if (lost) { /* the node of level l on the path */
            release_upper(s, rec, l, pos_at(b, l), old);
            r->progress = block_at(pos_at(b, l) + 1, l);
            walk_ended(s, rec, l + 1, old);
        } else if (pass) { /* the child of level l - 1 that begins at b */
            uint32_t k = child_of(b, l) + 1;
            while (k < BLOCK && zero_at(s, &s->walk[l].child[k], l - 1)) {
                k++;
            }
            r->progress = block_at(pos_at(b, l), l) + k * block_at(1, l - 1);
            walk_ended(s, rec, l, old);
        } else {
            release_leaf(s, rec, b, old);
            r->progress = b + 1;
            walk_ended(s, rec, 2, old);
        }
    }
    rec_dirty(s, rec);
}

/* A record being deleted with nothing left: out of its family's ring, off
 * the dying list, where the walk stands at it, and free. Its page changes,
 * record 0's, that of the one before it in the ring and that of the one
 * before it on the list. */
static void record_free(struct ostore* s, uint64_t rec) {
    struct ostore_record* r = &s->table.rec[rec];
    uint64_t              p = r->relative;
    for (uint32_t k = 0; p != 0 && s->table.rec[p].relative != rec && k < OSTORE_FAMILY_MAX; k++) {
        p = s->table.rec[p].relative;
    }
    need(
        s,
        r->relative == 0 || (p != 0 && s->table.rec[p].relative == rec),
        "store: a family's ring that does not close");
    if (p != 0) {
        s->table.rec[p].relative = r->relative == p ? 0 : r->relative;
        rec_dirty(s, p);
    }
    dying_pass(s, rec);
    memset(r, 0, sizeof *r);
    r->next = s->table.head->free;
    s->table.head->free = rec;
    s->table.head->used--;
    rec_dirty(s, 0);
    rec_dirty(s, rec);
}

int ostore_step(struct ostore* s) {
    need(s, !s->tx_open, "store: a step inside a transaction");
    for (uint32_t k = 0; k < OSTORE_STEP_RECORDS; k++) {
        uint64_t rec = s->step_after != 0 ? s->table.rec[s->step_after].dying : s->dying;
        if (rec == 0 && s->step_after == 0) {
            return 0; /* nothing is on the list */
        }
        if (rec == 0) {
            s->step_after = 0; /* the list's end: from its first again */
            continue;
        }
        need(s, rec >= 2 && rec < s->table.head->count, "store: the dying list names no record");
        struct ostore_record* r = &s->table.rec[rec];
        need(
            s,
            (r->flags & (OSTORE_REC_USED | OSTORE_REC_LISTED))
                == (OSTORE_REC_USED | OSTORE_REC_LISTED),
            "store: the dying list names a record that is not on it");
        int born = (r->flags & (OSTORE_REC_NEW | OSTORE_REC_DELETING)) == 0;
        if (!born && ostore_host_held(s->dev, rec)) {
            s->step_after = rec;
            continue;
        }
        if (!room_floor(s, OSTORE_OWED_STEP)) {
            return OSTORE_E_FULL; /* until a flush's end: the caller is told, not left to guess */
        }
        uint64_t limit = s->owed + OSTORE_OWED_STEP;
        if (born) {
            dying_pass(s, rec);
        } else if ((r->flags & OSTORE_REC_NEW) != 0) {
            record_doom(s, rec);
        } else if (r->first != 0) {
            record_doom(s, r->first); /* held or not: it is whole while it is held */
        } else if (r->progress < block_at(1, (uint32_t)r->height)) {
            tree_step(s, rec);
        } else {
            record_free(s, rec);
        }
        op_done(s, limit, OSTORE_FLOOR);
        return 1;
    }
    return 0;
}

/* ---- The free-space area ---------------------------------------------- */

/* Item i's home h in copy c of the area: the first copy at the area's
 * start, the second after it, before the superblocks' second copies. */
static uint64_t item_page(const struct ostore* s, uint32_t i, uint32_t h, uint32_t c) {
    return s->area_end + 2 * (uint64_t)s->items * c + 2 * (uint64_t)i + h;
}

/* An item's current version: front, its page of the area's first copy as
 * read with its neighbours, or, when that does not hash right, its page of
 * the second copy, read into buf. NULL when neither does; a copy that
 * fails is reported. */
static const uint8_t* item_take(struct ostore* s, uint32_t i, const uint8_t* front, uint8_t* buf) {
    uint8_t h[HASH];
    sha256(front, PAGE, h);
    if (hash_eq(h, s->item_hash[i])) {
        return front;
    }
    report(
        s, OSTORE_R_FREE, item_page(s, i, s->item_home[i], 0), "a free-space page fails its hash");
    uint64_t at = item_page(s, i, s->item_home[i], 1);
    dev_read(s, at, buf, 1);
    sha256(buf, PAGE, h);
    if (hash_eq(h, s->item_hash[i])) {
        return buf;
    }
    report(s, OSTORE_R_FREE, at, "a free-space page fails its hash");
    return NULL;
}

/* A hash page's entries, j of level k: each child's hash and home, the
 * entries past the level zero, and the page's rest. */
static int entries_load(struct ostore* s, uint32_t k, uint32_t j, const uint8_t* page) {
    uint32_t base = s->level_first[k - 1];
    uint32_t count = s->level_count[k - 1];
    for (uint32_t e = 0; e < FANOUT; e++) {
        struct ostore_entry x;
        uint32_t            child = j * FANOUT + e;
        memcpy(&x, page + (uint64_t)e * sizeof x, sizeof x);
        if (child >= count) {
            if (!is_zero(&x, sizeof x)) {
                return 0;
            }
            continue;
        }
        if (x.home > 1) {
            return 0;
        }
        memcpy(s->item_hash[base + child], x.hash, HASH);
        s->item_home[base + child] = (uint8_t)x.home;
    }
    return is_zero(
        page + FANOUT * sizeof(struct ostore_entry), PAGE - FANOUT * sizeof(struct ostore_entry));
}

/* The fixed pages, superblocks and the area's copies, in use; the bits
 * past the device set. With mark, made so; else checked. */
static int fixed_bits(struct ostore* s, int mark) {
    uint64_t end = (uint64_t)s->bitmap_pages * OSTORE_BITMAP_BITS;
    for (uint64_t p = 0; p < end; p++) {
        if (p == s->area_first) {
            p = s->area_end;
        }
        if (mark) {
            bit_set(s->live, p);
        } else if (!bit(s->live, p)) {
            return 0;
        }
    }
    return 1;
}

/* The free pages of each extent and of the device, from the bitmap. */
static void free_counts(struct ostore* s) {
    s->free_pages = 0;
    for (uint64_t e = 0; e < s->extents; e++) {
        uint32_t f = 0;
        for (uint32_t w = 0; w < BLOCK / 64; w++) {
            f += 64 - popcount(s->live[e * (BLOCK / 64) + w]);
        }
        s->efree[e] = (uint16_t)f;
        s->free_pages += f;
    }
}

/* The free-space area from the superblock's top entry down, a level at a
 * time: each item from its current home, each hash page's entries naming
 * the next level's, the bitmap's pages into the bitmap. The first copy is
 * read 256 items a read, both homes of each, where an item a read was
 * 12 ms of an open at 16 GiB. 0 when an item fails in both copies, or is
 * not what it must be. */
static int free_load(struct ostore* s, const struct super* sb) {
    uint32_t top = s->items - 1;
    memcpy(s->item_hash[top], sb->free_hash, HASH);
    s->item_home[top] = (uint8_t)sb->free_home;
    for (uint32_t k = s->free_levels; k-- > 0;) {
        uint32_t first = s->level_first[k];
        uint32_t count = s->level_count[k];
        for (uint32_t j = 0; j < count; j += BLOCK / 2) { /* Bound: a read a turn */
            uint32_t n = count - j < BLOCK / 2 ? count - j : BLOCK / 2;
            dev_read(s, item_page(s, first + j, 0, 0), s->run, 2 * (uint64_t)n);
            for (uint32_t e = 0; e < n; e++) {
                uint32_t       i = first + j + e;
                const uint8_t* page = item_take(s, i, s->run[2 * e + s->item_home[i]], s->hbuf);
                if (page == NULL || (k > 0 && !entries_load(s, k, j + e, page))) {
                    return 0;
                }
                if (k == 0) {
                    memcpy(&s->live[(uint64_t)i * (PAGE / 8)], page, PAGE);
                }
            }
        }
    }
    if (!fixed_bits(s, 0)) {
        return 0;
    }
    free_counts(s);
    return 1;
}

/* ---- The flush -------------------------------------------------------- */

static void flush_add(struct ostore* s, uint64_t page, const uint8_t* buf) {
    need(s, s->fl_writes < s->flush_limit, "store: a flush of more writes than it holds");
    s->table.writes[s->fl_writes++] = (struct ostore_write){ page, buf };
}

static uint8_t* flush_page(struct ostore* s) {
    need(s, s->fl_data_used < s->flush_limit / 2, "store: a flush of more pages than it holds");
    return s->table.data[s->fl_data_used++];
}

/* Node i of level l of object 0 or 1 (w) made again from its children's
 * pointers, of which the level below has below, for the flush's writer:
 * at two new places, a page each, in different extents; at level 1 with
 * the n changed pages idx names, their first copies in the run after the
 * node's, so that the node and its pages are read together, their second
 * copies in another. A node whose children are all zero is not stored.
 * What it replaces is released, free at this flush's end. */
static void own_write(
    struct ostore*  s,
    int             w,
    uint32_t        l,
    uint64_t        i,
    uint64_t        below,
    const uint32_t* idx,
    uint32_t        n) {
    struct ostore_own*  o = &s->table.own[w];
    struct ostore_node* node = &s->l1;
    uint64_t            c0 = i * own_fan(l);
    uint32_t            cn = below - c0 < own_fan(l) ? (uint32_t)(below - c0) : own_fan(l);
    int                 any = 0;
    for (uint32_t c = 0; c < cn; c++) {
        any |= !zero_at(s, &o->ptr[l - 1][c0 + c], l - 1);
    }
    struct ostore_ptr nw;
    set_zero(s, &nw, l);
    if (any) {
        uint64_t first[1 + OSTORE_OWN_FAN1];
        uint64_t second[1 + OSTORE_OWN_FAN1];
        place_pages(s, &s->run_cursor, 1 + n, NULL, first);
        place_pages(s, &s->copy_cursor, 1 + n, first, second);
        for (uint32_t k = 0; k < n; k++) {
            struct ostore_ptr* c = &o->ptr[0][idx[k]];
            uint8_t*           buf = flush_page(s);
            memcpy(buf, own_pages(s, w)[idx[k]], PAGE);
            c->place[0] = mk(OSTORE_FORM_PAGE, first[1 + k]);
            c->place[1] = mk(OSTORE_FORM_PAGE, second[1 + k]);
            flush_add(s, first[1 + k], buf);
            flush_add(s, second[1 + k], buf);
        }
        for (uint32_t c = 0; c < BLOCK; c++) {
            if (c < cn) {
                node->child[c] = o->ptr[l - 1][c0 + c];
            } else {
                set_zero(s, &node->child[c], l - 1);
            }
        }
        uint8_t* buf = flush_page(s);
        uint32_t form = node_encode(s, node, l, 1, buf);
        flush_add(s, first[0], buf);
        flush_add(s, second[0], buf);
        nw.check = node_sums(s, buf, form, node, nw.hash);
        nw.place[0] = mk(form, first[0]);
        nw.place[1] = mk(form, second[0]);
    }
    if (o->ptr[l][i].place[0] != 0) {
        release_ptr(s, &o->ptr[l][i], 1);
    }
    o->ptr[l][i] = nw;
}

/* The changed pages of a level-1 node of object 0 or 1, node i, at a
 * flush's begin: each hashed, and one that is not what the drive has given
 * the new hash and no place, what it replaces released to be free at this
 * flush's end. Those to write into idx, their count into *n; 1 when any
 * changed. */
static int own_changed(
    struct ostore* s, int w, uint64_t i, uint64_t pages, uint32_t* idx, uint32_t* n) {
    struct ostore_own* o = &s->table.own[w];
    uint64_t           end = (i + 1) * OSTORE_OWN_FAN1 < pages ? (i + 1) * OSTORE_OWN_FAN1 : pages;
    int                changed = 0;
    *n = 0;
    for (uint64_t q = i * OSTORE_OWN_FAN1; q < end; q++) {
        if (!o->dirty[q]) {
            continue;
        }
        o->dirty[q] = 0;
        struct ostore_ptr* c = &o->ptr[0][q];
        uint8_t            h[HASH];
        sha256(own_pages(s, w)[q], PAGE, h);
        if (hash_eq(h, c->hash)) {
            continue; /* written back as it was */
        }
        changed = 1;
        if (c->place[0] != 0) {
            release_ptr(s, c, 1);
        }
        memcpy(c->hash, h, HASH);
        c->place[0] = 0;
        c->place[1] = 0;
        if (!hash_eq(h, s->zero_hash[0])) {
            idx[(*n)++] = (uint32_t)q;
        }
    }
    return changed;
}

/* Object 0's or 1's changed pages at a flush's begin, of its pages pages:
 * copied for the writer to two new places each, and every node above one
 * made again, up to the top, whose new pointer goes into *top. A tree that
 * gained a level since the last flush gets its new top the same way: it
 * grew by a record or a split, which changed a page under that top. 1
 * when the top moved. */
static int own_flush(struct ostore* s, int w, uint64_t pages, struct ostore_ptr* top) {
    struct ostore_own* o = &s->table.own[w];
    uint32_t           h = own_height_for(pages);
    int                moved = 0;
    for (uint32_t l = 2; l <= OSTORE_LEVELS; l++)
        memset(s->table.touch[l], 0, own_count(pages, l));
    uint64_t n1 = own_count(pages, 1);
    for (uint64_t i = 0; i < n1; i++) {
        uint32_t idx[OSTORE_OWN_FAN1];
        uint32_t n = 0;
        if (own_changed(s, w, i, pages, idx, &n)) {
            own_write(s, w, 1, i, pages, idx, n);
            s->table.touch[2][i / OSTORE_OWN_FAN] = 1;
            moved = 1;
        }
    }
    for (uint32_t l = 2; l <= h; l++) {
        uint64_t nl = own_count(pages, l);
        for (uint64_t i = 0; i < nl; i++) {
            if (s->table.touch[l][i]) {
                own_write(s, w, l, i, own_count(pages, l - 1), NULL, 0);
                if (l < OSTORE_LEVELS) {
                    s->table.touch[l + 1][i / OSTORE_OWN_FAN] = 1;
                }
                moved = 1;
            }
        }
    }
    if (moved) {
        *top = o->ptr[h][0];
    }
    return moved;
}

/* A hash page of the free-space area made again when a child of it is
 * written by this flush: each child's hash and the home it goes to. */
static void free_entries(struct ostore* s, uint32_t k, uint32_t j) {
    uint32_t i = s->level_first[k] + j;
    uint32_t base = s->level_first[k - 1];
    uint32_t count = s->level_count[k - 1];
    int      any = 0;
    s->fl_item_written[i] = 0;
    for (uint32_t e = 0; e < FANOUT && j * FANOUT + e < count; e++) {
        any |= s->fl_item_written[base + j * FANOUT + e];
    }
    if (!any) {
        return;
    }
    uint8_t* page = (uint8_t*)s->fl_item[i];
    memset(page, 0, PAGE);
    for (uint32_t e = 0; e < FANOUT && j * FANOUT + e < count; e++) {
        uint32_t            c = base + j * FANOUT + e;
        int                 w = s->fl_item_written[c];
        struct ostore_entry x;
        memcpy(x.hash, w ? s->fl_item_hash[c] : s->item_hash[c], HASH);
        x.home = w ? 1u - s->item_home[c] : s->item_home[c];
        memcpy(page + (uint64_t)e * sizeof x, &x, sizeof x);
    }
    sha256(page, PAGE, s->fl_item_hash[i]);
    s->fl_item_written[i] = 1;
}

/* The free space as of the begin: each changed bitmap page as in use but
 * for temporary places and what was released before it, to the other
 * home, and the hash pages above up to the top; both copies. */
static void free_flush(struct ostore* s) {
    for (uint32_t b = 0; b < s->bitmap_pages; b++) {
        s->fl_item_written[b] = 0;
        if (!s->bitmap_dirty[b]) {
            continue;
        }
        s->bitmap_dirty[b] = 0;
        uint64_t* img = s->fl_item[b];
        uint64_t  w0 = (uint64_t)b * (PAGE / 8);
        for (uint32_t w = 0; w < PAGE / 8; w++) {
            uint64_t prior = s->prior[w0 + w];
            if (s->released[b] & REL_PLAN)
                prior &= ~s->next[w0 + w];
            img[w] = s->live[w0 + w] & ~(prior | s->temporary[w0 + w]);
        }
        sha256(img, PAGE, s->fl_item_hash[b]);
        s->fl_item_written[b] = !hash_eq(s->fl_item_hash[b], s->item_hash[b]);
    }
    for (uint32_t k = 1; k < s->free_levels; k++) {
        for (uint32_t j = 0; j < s->level_count[k]; j++) {
            free_entries(s, k, j);
        }
    }
}

/* The superblock the flush writes, to the letter that is not current. */
static void super_build(struct ostore* s) {
    struct super* sb = (struct super*)s->fl_super;
    uint32_t      top = s->items - 1;
    int           w = s->fl_item_written[top];
    memset(sb, 0, sizeof *sb);
    sb->magic = SB_MAGIC;
    sb->version = OSTORE_VERSION;
    sb->generation = s->fl_gen;
    sb->identity[0] = s->identity[0];
    sb->identity[1] = s->identity[1];
    sb->pages = s->pages;
    sb->objects = s->table_top;
    sb->objects_height = own_height_for(s->table_size);
    sb->objects_size = s->table_size;
    memcpy(sb->free_hash, w ? s->fl_item_hash[top] : s->item_hash[top], HASH);
    sb->free_home = w ? 1u - s->item_home[top] : s->item_home[top];
    sb->free_pages = s->free_pages + s->prior_pages + s->temporary_pages;
    sb->deleting = s->dying;
    sha256(sb, sizeof *sb, sb->hash);
    s->fl_letter = 1u - s->letter;
}

uint64_t ostore_flush_begin(struct ostore* s) {
    need(
        s,
        can_snapshot(s) && s->flush_state == FLUSH_IDLE,
        "store: a flush begun inside a transaction or before the last one ended");
    if (!s->changed && !s->both) {
        return 0;
    }
    s->fl_both = s->both;
    s->both = 0;
    if (s->generation == s->flush_gen) { /* records alone: a generation of their own */
        s->generation++;
    }
    s->fl_gen = s->generation;
    s->flush_gen = s->generation;
    /* Collect releases since the last begin by bitmap page. */
    for (uint32_t b = 0; b < s->bitmap_pages; b++) {
        need(s, (s->released[b] & REL_PRIOR) == 0, "store: a flush's releases left from the last");
        if ((s->released[b] & REL_NEXT) == 0) {
            continue;
        }
        s->released[b] = (s->released[b] & REL_PLAN) | REL_PRIOR;
        uint64_t w0 = (uint64_t)b * (PAGE / 8);
        for (uint32_t w = 0; w < PAGE / 8; w++) {
            uint64_t next = s->next[w0 + w];
            s->next[w0 + w] = (s->released[b] & REL_PLAN) ? next & s->prior[w0 + w] : 0;
            s->prior[w0 + w] = next;
        }
    }
    s->prior_pages = s->next_pages;
    s->next_pages = 0;
    s->fl_writes = 0;
    s->fl_data_used = 0;
    /* The pages of objects 0 and 1: counted, and free above the floor
     * ("What the next flush owes"). */
    uint64_t owed = s->owed;
    uint64_t free = s->free_pages;
    need(
        s,
        owed == 0 || free >= s->promised + OSTORE_FLOOR + owed,
        "store: a flush begun with less free than it is owed above the floor");
    struct ostore_record* r1 = &s->table.rec[1];
    if (own_flush(s, 1, r1->size, &r1->top)) {
        r1->height = own_height_for(r1->size);
        rec_dirty(s, 1); /* marked already: a bucket changed with record 0 or record 1 */
    }
    (void)own_flush(s, 0, s->table_size, &s->table_top);
    need(
        s,
        s->owed == owed && free - s->free_pages <= owed,
        "store: a flush took pages that were not counted");
    s->owed = 0;
    for (int w = 0; w < 2; w++) {
        uint64_t pages = w ? r1->size : s->table_size;
        for (uint32_t l = 1; l <= OSTORE_LEVELS; l++)
            memset(s->table.own[w].due[l], 0, own_count(pages, l));
    }
    free_flush(s);
    super_build(s);
    s->changed = 0;
    s->flush_state = FLUSH_WRITING;
    s->st_flushes++;
    return s->fl_gen;
}

/* What the begin took: the pages of objects 0 and 1, the free-space
 * area's changed items to both copies, the drive's sync, then the
 * superblock to the front and to the volume's end, and the sync again.
 * With fl_both both letters, so that a volume that grew leaves no
 * superblock that names the end it had, whose pages the end frees
 * (ostore_expand): the end's two copies first, which no front names
 * until one is written, then each front with a sync of its own. */
void ostore_flush_write(struct ostore* s) {
    need(s, s->flush_state == FLUSH_WRITING, "store: a flush written that was not begun");
    for (uint32_t i = 0; i < s->fl_writes; i++) {
        dev_write(s, s->table.writes[i].page, s->table.writes[i].buf, 1);
    }
    for (uint32_t i = 0; i < s->items; i++) {
        if (s->fl_item_written[i]) {
            uint32_t h = 1u - s->item_home[i];
            dev_write(s, item_page(s, i, h, 0), s->fl_item[i], 1);
            dev_write(s, item_page(s, i, h, 1), s->fl_item[i], 1);
        }
    }
    ostore_host_sync(s->dev);
    if (s->fl_both) {
        dev_write(s, s->pages - 2, s->fl_super, 1);
        dev_write(s, s->pages - 1, s->fl_super, 1);
        ostore_host_sync(s->dev);
        dev_write(s, s->fl_letter, s->fl_super, 1);
        ostore_host_sync(s->dev);
        dev_write(s, 1u - s->fl_letter, s->fl_super, 1);
    } else {
        dev_write(s, s->fl_letter, s->fl_super, 1);
        dev_write(s, s->pages - 2 + s->fl_letter, s->fl_super, 1);
    }
    ostore_host_sync(s->dev);
    s->flush_state = FLUSH_WRITTEN;
}

uint64_t ostore_flush_end(struct ostore* s) {
    need(s, s->flush_state == FLUSH_WRITTEN, "store: a flush ended that was not written");
    s->letter = s->fl_letter;
    s->flushed = s->fl_gen;
    for (uint32_t i = 0; i < s->items; i++) {
        if (s->fl_item_written[i]) {
            s->item_home[i] ^= 1;
            memcpy(s->item_hash[i], s->fl_item_hash[i], HASH);
            s->fl_item_written[i] = 0;
        }
    }
    for (uint32_t b = 0; b < s->bitmap_pages; b++) {
        if ((s->released[b] & REL_PRIOR) == 0) {
            continue;
        }
        s->released[b] &= (uint8_t)~REL_PRIOR;
        /* The durable bitmap already excludes these releases. Move the
         * pinned subset straight to temporary, once per physical page
         * even when several readers saved it. No change to live or efree. */
        uint64_t left = s->pin_words;
        for (struct ostore_hold* h = s->pins[b]; h; h = h->next) {
            need(s, left-- > 0, "store: cycle in reader holds");
            uint64_t keep = s->prior[h->word] & ~s->next[h->word] & h->mask;
            s->prior[h->word] &= ~keep;
            s->temporary[h->word] |= keep;
            s->temporary_pages += popcount(keep);
        }
        uint64_t w0 = (uint64_t)b * (PAGE / 8);
        for (uint64_t w = w0; w < w0 + PAGE / 8; w++) {
            uint64_t freed = s->prior[w];
            if (s->released[b] & REL_PLAN)
                freed &= ~s->next[w];
            if (freed != 0) {
                uint32_t n = popcount(freed);
                s->live[w] &= ~freed;
                s->prior[w] &= ~freed;
                s->efree[w / (BLOCK / 64)] = (uint16_t)(s->efree[w / (BLOCK / 64)] + n);
                s->free_pages += n;
            }
        }
    }
    s->prior_pages = 0;
    s->flush_state = FLUSH_IDLE;
    return s->flushed;
}

void ostore_stats(const struct ostore* s, struct ostore_stats* out) {
    memset(out, 0, sizeof *out);
    out->identity[0] = s->identity[0];
    out->identity[1] = s->identity[1];
    out->generation = s->generation;
    out->flushed = s->flushed;
    /* The generation a flush begun now would take, or with nothing
     * changed the newest one a flush took, on the drive already or on its
     * way there (ostore_flush_begin). */
    out->target =
        !s->changed && !s->both ? s->flush_gen
        : s->generation == s->flush_gen
            ? s->generation + 1
            : s->generation;
    out->pages = s->pages;
    out->free_pages = s->free_pages;
    out->objects = s->table.head->used;
    out->records = s->table.head->count;
    out->dying = s->dying_count;
    out->commits = s->st_commits;
    out->whole = s->st_whole;
    out->nodes = s->st_nodes;
    out->node_pages = s->st_node_pages;
    out->data_pages = s->st_pages;
    out->folds = s->st_folds;
    out->flushes = s->st_flushes;
}

/* ---- Format and open -------------------------------------------------- */

/* The free-space area's item count for a volume of pages pages, 0 for
 * none. */
static uint64_t items_of(uint64_t pages) {
    uint32_t first[OSTORE_FREE_LEVELS];
    uint32_t count[OSTORE_FREE_LEVELS];
    uint32_t levels;
    return pages == 0 ? 0 : area_items(pages, first, count, &levels);
}

/* The largest volume a device of device pages holds: the largest size the
 * format takes in it, 0 for none. Bound: the sizes, 20. */
static uint64_t largest_in(uint64_t device) {
    if (device < OSTORE_DEVICE_MIN) {
        return 0;
    }
    uint64_t p = OSTORE_DEVICE_MIN;
    while (p < OSTORE_DEVICE_MAX && p * 2 <= device) {
        p *= 2;
    }
    return p;
}

/* The volume's tables in the workspace, laid out as record_layout lays
 * out the records' for the largest volume the device holds and backed
 * from a volume of before pages, 0 for none, to one of after: the
 * four bitmaps and the reader list per bitmap page; the area's items; each
 * extent's free count; what a flush looks at by the bitmap's page and by
 * the item. With base, the tables' places set. */
static struct table_layout work_layout(
    struct ostore* s, uint8_t* base, uint64_t before, uint64_t after) {
    struct table_layout layout = { .base = base };
    uint64_t            im = items_of(s->largest);
    uint64_t            ib = items_of(before);
    uint64_t            ia = items_of(after);
    uint64_t            bm = s->largest / OSTORE_BITMAP_BITS;
    uint64_t            bb = before / OSTORE_BITMAP_BITS;
    uint64_t            ba = after / OSTORE_BITMAP_BITS;
    uint64_t*           live = table_slice(&layout, bm, bb, ba, PAGE);
    uint64_t*           next = table_slice(&layout, bm, bb, ba, PAGE);
    uint64_t*           prior = table_slice(&layout, bm, bb, ba, PAGE);
    uint64_t*           temporary = table_slice(&layout, bm, bb, ba, PAGE);
    void*               fl_item = table_slice(&layout, im, ib, ia, PAGE);
    void*               pins = table_slice(&layout, bm, bb, ba, sizeof *s->pins);
    uint16_t*           efree = table_slice(
        &layout, s->largest / BLOCK, before / BLOCK, after / BLOCK, sizeof *s->efree);
    void*    item_hash = table_slice(&layout, im, ib, ia, HASH);
    void*    fl_item_hash = table_slice(&layout, im, ib, ia, HASH);
    uint8_t* bitmap_dirty = table_slice(&layout, bm, bb, ba, 1);
    uint8_t* released = table_slice(&layout, bm, bb, ba, 1);
    uint8_t* item_home = table_slice(&layout, im, ib, ia, 1);
    uint8_t* fl_item_written = table_slice(&layout, im, ib, ia, 1);
    if (base != NULL) {
        s->live = live;
        s->next = next;
        s->prior = prior;
        s->temporary = temporary;
        s->pins = pins;
        s->fl_item = fl_item;
        s->efree = efree;
        s->item_hash = item_hash;
        s->fl_item_hash = fl_item_hash;
        s->bitmap_dirty = bitmap_dirty;
        s->released = released;
        s->item_home = item_home;
        s->fl_item_written = fl_item_written;
    }
    return layout;
}

/* The workspace and the record arena reserved for a device whose largest
 * volume is largest pages, once for it: a reservation is address space,
 * which the tables' growth then backs. OSTORE_E_FULL when the embedder
 * has none, the store then reserved for no device. */
static int reserve(struct ostore* s, uint64_t largest) {
    if (s->largest == largest) {
        return 0;
    }
    s->largest = largest;
    uint64_t bytes = work_layout(s, NULL, 0, 0).end;
    void*    w = ostore_host_reserve(s->workspace, s->work_bytes, bytes);
    if (w != NULL) {
        s->workspace = w;
        s->work_bytes = bytes;
        s->work_pages = 0;
        struct ostore_tables v = { 0 };
        bytes = record_layout(s, NULL, 0, 1, &v).end;
        void* arena = ostore_host_reserve(s->record_arena, s->arena_bytes, bytes);
        if (arena != NULL) {
            s->record_arena = arena;
            s->arena_bytes = bytes;
            return 0;
        }
    }
    s->largest = 0;
    return OSTORE_E_FULL;
}

/* The volume's tables backed for a volume of pages pages, from the
 * largest they were backed for, asked of the embedder first: 0, or
 * OSTORE_E_FULL with nothing backed. Their places set either way. */
static int work_back(struct ostore* s, uint64_t pages) {
    uint64_t to = pages > s->work_pages ? pages : s->work_pages;
    uint64_t bytes = work_layout(s, NULL, s->work_pages, to).backing;
    if (bytes != 0 && !ostore_host_room(bytes)) {
        (void)work_layout(s, s->workspace, s->work_pages, s->work_pages);
        return OSTORE_E_FULL;
    }
    (void)work_layout(s, s->workspace, s->work_pages, to);
    s->work_pages = to;
    return 0;
}

/* The store's memory for a volume of pages pages on a device whose
 * largest volume is largest pages: everything before the tables zeros;
 * the tables reserved and backed; of them the released bits and the
 * changed flags of every page of the bitmap zeros, the rest written
 * before it is read (lib/ostore.h). OSTORE_E_INVALID for geometry the
 * format does not take, OSTORE_E_FULL for a refused workspace. */
static int reset(struct ostore* s, void* dev, uint64_t pages, uint64_t largest) {
    memset(s, 0, offsetof(struct ostore, workspace));
    s->dev = dev;
    if (!layout(s, pages) || !size_ok(largest) || pages > largest) {
        return OSTORE_E_INVALID;
    }
    if (reserve(s, largest) < 0 || work_back(s, pages) < 0) {
        return OSTORE_E_FULL;
    }
    memset(s->released, 0, s->bitmap_pages);
    memset(s->bitmap_dirty, 0, s->bitmap_pages);
    zero_hashes(s);
    /* Whole pages of the bitmap: a flush moves and frees the released a
     * bitmap page at a time. */
    memset(s->next, 0, (uint64_t)s->bitmap_pages * PAGE);
    memset(s->prior, 0, (uint64_t)s->bitmap_pages * PAGE);
    memset(s->temporary, 0, (uint64_t)s->bitmap_pages * PAGE);
    memset(s->pins, 0, s->bitmap_pages * sizeof *s->pins);
    /* Geometry can change even when rounded reservations have equal sizes. */
    s->backed_pages = 0;
    return record_capacity(s, 1) ? 0 : OSTORE_E_FULL;
}

/* Every item of the free-space area to be written by the next flush, to
 * home 0, its hash none a page has. */
static void items_unwritten(struct ostore* s) {
    for (uint32_t i = 0; i < s->items; i++) {
        s->item_home[i] = 1;
        s->fl_item_written[i] = 0;
        memset(s->item_hash[i], 0xff, HASH);
    }
    for (uint32_t b = 0; b < s->bitmap_pages; b++) {
        s->bitmap_dirty[b] = 1;
    }
}

int64_t ostore_format(
    struct ostore* s, void* dev, uint64_t device, uint64_t pages, const uint64_t identity[2]) {
    if (!identity[0] && !identity[1])
        return OSTORE_E_INVALID;
    int e = reset(s, dev, pages, largest_in(device));
    if (e < 0)
        return e;
    s->identity[0] = identity[0];
    s->identity[1] = identity[1];
    memset(s->live, 0, (uint64_t)s->bitmap_pages * PAGE);
    (void)fixed_bits(s, 1);
    free_counts(s);
    items_unwritten(s);
    s->table_size = 1;
    for (int w = 0; w < 2; w++)
        for (uint32_t l = 1; l <= OSTORE_LEVELS; l++)
            s->table.own[w].due[l][0] = 0;
    own_grow(s, 0, 1);
    own_grow(s, 1, 1);
    s->table.head->count = 2;
    set_zero(s, &s->table_top, 1);
    struct ostore_record* r1 = &s->table.rec[1];
    r1->flags = OSTORE_REC_USED;
    r1->size = 1;
    r1->height = 1;
    set_zero(s, &r1->top, 1);
    own_mark(s, 0, 0);
    s->letter = 1; /* so that the first flush writes A, */
    s->both = 1;   /* and B the same: every copy verifies */
    s->copy_cursor = s->extents / 2;
    need(s, ostore_flush_begin(s) == 1, "store: the format's flush");
    ostore_flush_write(s);
    (void)ostore_flush_end(s);
    return 0;
}

int64_t ostore_expand(struct ostore* s, uint64_t pages) {
    need(
        s,
        !s->tx_open && s->flush_state == FLUSH_IDLE,
        "store: a volume grown inside a transaction or a flush");
    uint64_t old = s->pages;
    if (!size_ok(pages) || pages <= old || pages > s->largest) {
        return OSTORE_E_INVALID;
    }
    if (work_back(s, pages) < 0) {
        return OSTORE_E_FULL;
    }
    uint64_t old_end = s->area_end;
    uint64_t from = (uint64_t)s->bitmap_pages;
    (void)layout(s, pages);
    /* The new half's tables, which may hold a larger volume's from before
     * an open: its pages free, nothing released. */
    uint64_t n = (uint64_t)s->bitmap_pages - from;
    memset(s->live + from * (PAGE / 8), 0, n * PAGE);
    memset(s->next + from * (PAGE / 8), 0, n * PAGE);
    memset(s->prior + from * (PAGE / 8), 0, n * PAGE);
    memset(s->temporary + from * (PAGE / 8), 0, n * PAGE);
    memset(s->pins + from, 0, n * sizeof *s->pins);
    memset(s->released + from, 0, n);
    /* The new end in use from now; the old one in use until the end of
     * the flush that writes the new, both superblocks, which names it no
     * more. */
    (void)fixed_bits(s, 1);
    release(s, old_end, old - old_end, 0);
    free_counts(s);
    items_unwritten(s);
    s->both = 1;
    return 0;
}

/* A superblock copy of a volume of pages pages: magic, this version,
 * every field in its range, the volume's size, and its hash. */
static int super_ok(uint64_t pages, const uint8_t* page, struct super* sb) {
    memcpy(sb, page, sizeof *sb);
    if (sb->magic != SB_MAGIC || sb->version != OSTORE_VERSION || sb->generation == 0
        || (sb->identity[0] == 0 && sb->identity[1] == 0) || sb->pages != pages
        || sb->objects_size == 0 || sb->objects_size > table_limit(pages)
        || sb->objects_height != own_height_for(sb->objects_size) || sb->free_home > 1
        || sb->free_pages > pages || !is_zero(sb->zero, sizeof sb->zero))
    {
        return 0;
    }
    struct super c;
    uint8_t      h[HASH];
    memcpy(&c, sb, sizeof c);
    memset(c.hash, 0, HASH);
    sha256(&c, sizeof c, h);
    return hash_eq(h, sb->hash);
}

/* Copy at of a superblock of the volume: 1 when it verifies; 0 when it
 * is one from before the volume grew, a copy that verifies at a smaller
 * size, which the flush that grew it was replacing when it stopped
 * (ostore_flush_write); -1 when neither, reported. */
static int super_copy(struct ostore* s, uint64_t at, const uint8_t* page, struct super* t) {
    if (super_ok(s->pages, page, t)) {
        return 1;
    }
    struct super o;
    memcpy(&o, page, sizeof o);
    if (size_ok(o.pages) && o.pages < s->pages && super_ok(o.pages, page, &o)) {
        return 0;
    }
    report(s, OSTORE_R_SUPER, at, "a superblock copy does not verify");
    return -1;
}

/* The four copies: the newest that verifies, the fronts before the ends
 * and A before B at one generation; a copy that does not is reported.
 * The current letter is the picked copy's. A growth's flush writes both
 * end copies, then its letter's front, then the other's: cut between
 * the fronts, the store's newest state is at one front and both ends,
 * and the other front is the volume's before, which does not verify at
 * this size. The letter is then that of the front that verifies, so the
 * next flush writes the stale front, not the one front that names this
 * volume. */
static int64_t super_pick(struct ostore* s, struct super* out) {
    uint64_t at[4] = { 0, 1, s->pages - 2, s->pages - 1 };
    int      got = -1;
    for (uint32_t c = 0; c < 4; c++) {
        struct super t;
        dev_read(s, at[c], s->run[c], 1);
        if (super_copy(s, at[c], s->run[c], &t) < 1) {
            continue;
        }
        if (got < 0 || t.generation > out->generation) {
            memcpy(out, &t, sizeof t);
            got = (int)c;
        }
    }
    if (got < 0) {
        return OSTORE_E_CORRUPT;
    }
    s->letter = (uint32_t)got % 2;
    return 0;
}

/* A page of object 0 or 1 into dst from the first of its places that
 * hashes to its hash, a copy that does not reported: 1, or 0. */
static int rec_page_read(struct ostore* s, const struct ostore_ptr* x, uint8_t* dst) {
    if (zero_at(s, x, 0)) {
        memset(dst, 0, PAGE);
        return 1;
    }
    for (uint32_t c = 0; c < 2 && x->place[c] != 0; c++) {
        uint8_t h[HASH];
        dev_read(s, pg(x->place[c]), dst, 1);
        sha256(dst, PAGE, h);
        if (hash_eq(h, x->hash)) {
            return 1;
        }
        report(s, OSTORE_R_RECORD, pg(x->place[c]), "a page of the store's records fails its hash");
    }
    return 0;
}

/* The pages of a level-1 node of object 0 or 1, its first pages children,
 * into dst: each from its first place, a run of consecutive places a read,
 * and one that does not hash right, reported, from its second. 0 when a
 * page fails at both. */
static int own_pages_read(
    struct ostore* s, const struct ostore_node* n, uint32_t pages, uint8_t* dst) {
    if (pages_gather(s, n, pages, dst, 0, 0) == 0) {
        return 1;
    }
    for (uint32_t i = 0; i < pages; i++) {
        if (s->page_state[i] && !rec_page_read(s, &n->child[i], dst + (uint64_t)i * PAGE)) {
            return 0;
        }
    }
    return 1;
}

/* Object 0 or 1 (w) into memory from its top, at pages pages: every node,
 * top down, and every page. A node is sparse and may have only the
 * children the tree's shape gives it (lib/ostore.h), and no child known
 * and not here. 0 when a node or a page fails in both copies or breaks
 * that. */
static int own_load(struct ostore* s, int w, const struct ostore_ptr* top, uint64_t pages) {
    struct ostore_own* o = &s->table.own[w];
    memset(o->dirty, 0, pages);
    for (uint32_t l = 1; l <= OSTORE_LEVELS; l++)
        memset(o->due[l], 0, own_count(pages, l));
    uint32_t h = own_height_for(pages);
    if (!ptr_ok(s, top, h, h == 1 ? CTX_TABLE : CTX_UPPER)) {
        return 0;
    }
    for (uint32_t l = h; l <= OSTORE_LEVELS; l++) {
        set_zero(s, &o->ptr[l][0], l); /* a level it may grow to */
    }
    o->ptr[h][0] = *top;
    for (uint32_t l = h; l >= 1; l--) {
        uint64_t nl = own_count(pages, l);
        uint64_t below = own_count(pages, l - 1);
        for (uint64_t i = 0; i < nl; i++) {
            const struct ostore_ptr* x = &o->ptr[l][i];
            struct ostore_node*      n = &s->walk[l];
            uint64_t                 c0 = i * own_fan(l);
            uint32_t cn = below - c0 < own_fan(l) ? (uint32_t)(below - c0) : own_fan(l);
            uint32_t form = l == 1 ? OSTORE_FORM_SPARSE2 : OSTORE_FORM_UPPER_SPARSE;
            if (zero_at(s, x, l)) {
                for (uint32_t c = 0; c < BLOCK; c++) {
                    set_zero(s, &n->child[c], l - 1);
                }
            } else if (form_of(x->place[0]) != form || !node_read_from(s, x, l, 1, n, 0)) {
                return 0; /* known and not here, or dense: no node of theirs is */
            }
            for (uint32_t c = cn; c < BLOCK; c++) {
                if (!zero_at(s, &n->child[c], l - 1)) {
                    return 0;
                }
            }
            for (uint32_t c = 0; c < cn; c++) {
                o->ptr[l - 1][c0 + c] = n->child[c];
            }
            if (l == 1 && !own_pages_read(s, n, cn, own_pages(s, w)[c0])) {
                return 0;
            }
        }
    }
    return 1;
}

/* A record of an object, n: every field in range, its top a pointer its
 * height may have, and its state one a record has: new or being deleted,
 * not both, and then on the dying list; one being deleted without an
 * owner and its progress within its tree, any other with none; neighbours
 * only under an owner. What it names of other records is links_ok's. */
static int record_ok(const struct ostore* s, uint64_t n, uint64_t generation) {
    const struct ostore_record* r = &s->table.rec[n];
    uint64_t                    f = r->flags;
    uint64_t all = OSTORE_REC_USED | OSTORE_REC_SYNCED | OSTORE_REC_DELETING | OSTORE_REC_NEW
                 | OSTORE_REC_LISTED | OSTORE_REC_CELL | OSTORE_REC_PRIVATE;
    if ((r->id[0] == 0 && r->id[1] == 0) || (f & ~all) != 0 || r->size == 0
        || r->size > OSTORE_SIZE_MAX || r->height != height_for(r->size)
        || r->generation > generation || !is_zero(r->zero, sizeof r->zero))
    {
        return 0;
    }
    uint32_t h = (uint32_t)r->height;
    int      del = (f & OSTORE_REC_DELETING) != 0;
    int      fresh = (f & OSTORE_REC_NEW) != 0;
    int      listed = (f & OSTORE_REC_LISTED) != 0;
    if (((f & OSTORE_REC_PRIVATE) && (f & OSTORE_REC_SYNCED))
        || ((f & OSTORE_REC_CELL) && !del && r->owner == 0) || (del && fresh)
        || ((del || fresh) && !listed) || (!listed && r->dying != 0) || (del && r->owner != 0)
        || (r->owner == 0 && (r->next != 0 || r->prev != 0))
        || r->progress > (del ? block_at(1, h) : 0))
    {
        return 0;
    }
    return ptr_ok(s, &r->top, h, h == 1 ? CTX_L1 : CTX_UPPER);
}

/* A record number that names a record in use, or none. */
static int names_used(const struct ostore* s, uint64_t q) {
    return q == 0
        || (q >= 2 && q < s->table.head->count && (s->table.rec[q].flags & OSTORE_REC_USED) != 0);
}

/* What record n names of other records: each a record in use and not
 * itself; the first it owns and its neighbours among its owner's name it
 * back, and its owner's first is it when none is before it; the next on
 * the dying list is on that list. */
static int links_ok(const struct ostore* s, uint64_t n) {
    const struct ostore_record* t = s->table.rec;
    const struct ostore_record* r = &t[n];
    if (!names_used(s, r->owner) || !names_used(s, r->first) || !names_used(s, r->next)
        || !names_used(s, r->prev) || !names_used(s, r->dying) || !names_used(s, r->relative)
        || r->owner == n || r->relative == n)
    {
        return 0;
    }
    if ((r->first != 0 && (t[r->first].owner != n || t[r->first].prev != 0))
        || (r->next != 0 && (t[r->next].owner != r->owner || t[r->next].prev != n))
        || (r->prev != 0 && t[r->prev].next != n)
        || (r->prev == 0 && r->owner != 0 && t[r->owner].first != n))
    {
        return 0;
    }
    return r->dying == 0 || (t[r->dying].flags & OSTORE_REC_LISTED) != 0;
}

/* A free record, n: zeros but for next. */
static int free_ok(const struct ostore* s, uint64_t n) {
    struct ostore_record r = s->table.rec[n];
    r.next = 0;
    return is_zero(&r, sizeof r);
}

/* The lists, each walked to its end and the records met counted against
 * those it must hold, so that one that misses a record or comes back to
 * itself fails the count: the free list from record 0, every record below
 * count that is not among the used in use; the dying list from the
 * superblock's first, the listed that say so by their flag; and each
 * record's list of what it owns, the owned in all. */
static int lists_ok(struct ostore* s, uint64_t used, uint64_t listed, uint64_t owned) {
    const struct ostore_record* t = s->table.rec;
    uint64_t                    count = s->table.head->count;
    uint64_t                    n = 0;
    uint64_t                    q = s->table.head->free;
    for (; q != 0 && n <= count; q = t[q].next) {
        if (q < 2 || q >= count || t[q].flags != 0) {
            return 0;
        }
        n++;
    }
    if (q != 0 || n != count - 2 - used) {
        return 0;
    }
    n = 0;
    for (q = s->dying; q != 0 && n <= count; q = t[q].dying) {
        if (q < 2 || q >= count || (t[q].flags & OSTORE_REC_LISTED) == 0) {
            return 0;
        }
        n++;
    }
    if (q != 0 || n != listed) {
        return 0;
    }
    s->dying_count = listed;
    n = 0;
    for (uint64_t o = 2; o < count; o++) { /* links_ok held each first and next to a record */
        for (q = t[o].flags != 0 ? t[o].first : 0; q != 0 && n <= count; q = t[q].next) {
            n++;
        }
    }
    return n == owned;
}

/* No chain of owners comes back to itself: from each record up its owners,
 * marking the way, to one marked before; a mark of this walk's own there
 * is a ring. A record is walked from once and marked twice. */
static int owners_ok(struct ostore* s) {
    const struct ostore_record* t = s->table.rec;
    uint8_t*                    mark = s->table.mark;
    uint64_t                    count = s->table.head->count;
    memset(mark, 0, count);
    for (uint64_t n = 2; n < count; n++) {
        uint64_t q = n;
        for (; q != 0 && mark[q] == 0; q = t[q].owner) {
            mark[q] = 1;
        }
        if (q != 0 && mark[q] == 1) {
            return 0;
        }
        for (q = n; q != 0 && mark[q] == 1; q = t[q].owner) {
            mark[q] = 2;
        }
    }
    return 1;
}

/* Every family a ring: each member's relative is another member, the
 * walk from it comes back within OSTORE_FAMILY_MAX, and no record is the
 * relative of two. */
static int rings_ok(struct ostore* s) {
    uint8_t* pred = s->table.mark;
    uint64_t count = s->table.head->count;
    memset(pred, 0, count);
    for (uint64_t n = 2; n < count; n++) {
        uint64_t q = s->table.rec[n].relative;
        if (q == 0) {
            continue;
        }
        if (pred[q]++ != 0 || q < 2) {
            return 0;
        }
        uint32_t k = 1;
        for (; q != n && q != 0 && k < OSTORE_FAMILY_MAX; k++) {
            q = s->table.rec[q].relative;
        }
        if (q != n) {
            return 0;
        }
    }
    return 1;
}

/* The table: its head, record 1 the index's, every record before count
 * an object's or free and every one after it in the table's last page
 * zero; then what the records name of each other, and the lists. */
static int records_ok(struct ostore* s, uint64_t generation) {
    const struct ostore_head*   h = s->table.head;
    const struct ostore_record* i1 = &s->table.rec[1];
    if (h->count < 2 || h->count > s->backed_pages * 16 || (h->count + 15) / 16 != s->table_size
        || h->used > h->count - 2 || !is_zero(h->zero, sizeof h->zero))
    {
        return 0;
    }
    if (i1->id[0] != 0 || i1->id[1] != 0 || i1->flags != OSTORE_REC_USED || i1->size == 0
        || i1->size > bucket_count(s->table_size) || i1->height != own_height_for(i1->size)
        || i1->generation != 0 || i1->owner != 0 || i1->first != 0 || i1->next != 0 || i1->prev != 0
        || i1->relative != 0 || i1->progress != 0 || i1->dying != 0
        || !is_zero(i1->zero, sizeof i1->zero))
    {
        return 0;
    }
    uint64_t used = 0;
    uint64_t listed = 0;
    uint64_t owned = 0;
    for (uint64_t n = 2; n < s->table_size * 16; n++) {
        const struct ostore_record* r = &s->table.rec[n];
        if (n >= h->count || (r->flags & OSTORE_REC_USED) == 0) {
            if (n >= h->count ? !is_zero(r, sizeof *r) : !free_ok(s, n)) {
                return 0;
            }
            continue;
        }
        if (!record_ok(s, n, generation) || !links_ok(s, n)) {
            return 0;
        }
        used++;
        listed += (r->flags & OSTORE_REC_LISTED) != 0;
        owned += r->owner != 0;
    }
    return used == h->used && lists_ok(s, used, listed, owned) && owners_ok(s) && rings_ok(s);
}

/* Slot j of bucket b, in use, of an index of n buckets: its record an
 * object's that is not being deleted and that no slot named before, under
 * the record's id, where linear hashing puts it, and an id no slot before
 * it in the bucket has: of two, ostore_find would take the first and the
 * second would be found by no id, which no create makes. */
static int slot_ok(struct ostore* s, const struct ostore_bucket* k, uint64_t j, uint64_t b) {
    const struct ostore_slot* x = &k->slot[j];
    if (x->record < 2 || x->record >= s->table.head->count || s->table.mark[x->record]++ != 0
        || x->zero != 0
        || (s->table.rec[x->record].flags & (OSTORE_REC_USED | OSTORE_REC_DELETING))
               != OSTORE_REC_USED
        || s->table.rec[x->record].id[0] != x->id[0] || s->table.rec[x->record].id[1] != x->id[1]
        || bucket_of(id_hash(s, x->id), s->table.rec[1].size) != b)
    {
        return 0;
    }
    for (uint64_t i = 0; i < j; i++) { /* Bound: the slots before, 126 at most */
        if (k->slot[i].id[0] == x->id[0] && k->slot[i].id[1] == x->id[1]) {
            return 0;
        }
    }
    return 1;
}

/* The index: each bucket's slots packed, each id where linear hashing puts
 * it, once, and naming its record, every record of an object in it once
 * but those being deleted, which are in it no more. */
static int index_ok(struct ostore* s) {
    uint64_t n = s->table.rec[1].size;
    uint64_t total = 0;
    memset(s->table.mark, 0, s->table.head->count);
    for (uint64_t b = 0; b < n; b++) {
        const struct ostore_bucket* k = &s->table.bucket[b];
        if (k->count > OSTORE_BUCKET_SLOTS || k->zero[0] || k->zero[1] || k->zero[2]) {
            return 0;
        }
        for (uint64_t j = 0; j < OSTORE_BUCKET_SLOTS; j++) {
            if (j >= k->count ? !is_zero(&k->slot[j], sizeof k->slot[j]) : !slot_ok(s, k, j, b)) {
                return 0;
            }
        }
        total += k->count;
    }
    for (uint64_t r = 2; r < s->table.head->count; r++) {
        total += (s->table.rec[r].flags & OSTORE_REC_DELETING) != 0;
    }
    return total == s->table.head->used;
}

/* A candidate superblock page for a volume of pages pages: the newest
 * that verifies so far kept in *got and *gen, the smaller volume at one
 * generation. */
static void candidate(const uint8_t* page, uint64_t pages, uint64_t* got, uint64_t* gen) {
    struct super sb;
    if (super_ok(pages, page, &sb) && sb.generation > *gen) {
        *got = pages;
        *gen = sb.generation;
    }
}

/* The volume on a device whose largest is largest pages: the size the
 * newest front superblock copy that verifies names; when neither does,
 * the size at whose end the newest second copy verifies, of each size the
 * format takes up to largest. OSTORE_E_EMPTY when every page looked at is
 * zero, a device a format may write, else OSTORE_E_CORRUPT: a superblock
 * of another version verifies at no size. Bound: two pages, then two at
 * each of 20 sizes. */
static int64_t volume_pages(struct ostore* s, void* dev, uint64_t largest) {
    uint64_t got = 0;
    uint64_t gen = 0;
    int      blank = 1;
    ostore_host_read(dev, 0, s->run[0], 2);
    for (uint32_t c = 0; c < 2; c++) {
        struct super sb;
        memcpy(&sb, s->run[c], sizeof sb);
        blank &= is_zero(s->run[c], PAGE);
        if (size_ok(sb.pages) && sb.pages <= largest) {
            candidate(s->run[c], sb.pages, &got, &gen);
        }
    }
    int front = got != 0;
    for (uint64_t p = OSTORE_DEVICE_MIN; !front && p <= largest; p *= 2) {
        ostore_host_read(dev, p - 2, s->run[0], 2);
        for (uint32_t c = 0; c < 2; c++) {
            blank &= is_zero(s->run[c], PAGE);
            candidate(s->run[c], p, &got, &gen);
        }
    }
    if (got != 0) {
        return (int64_t)got;
    }
    return blank ? OSTORE_E_EMPTY : OSTORE_E_CORRUPT;
}

int64_t ostore_open(struct ostore* s, void* dev, uint64_t physical) {
    uint64_t largest = largest_in(physical);
    if (largest == 0)
        return OSTORE_E_INVALID;
    int64_t pages = volume_pages(s, dev, largest);
    if (pages < 0)
        return pages;
    int initialized = reset(s, dev, (uint64_t)pages, largest);
    if (initialized < 0)
        return initialized;
    struct super sb;
    int64_t      e = super_pick(s, &sb);
    if (e < 0) {
        return e;
    }
    s->identity[0] = sb.identity[0];
    s->identity[1] = sb.identity[1];
    if (!free_load(s, &sb) || s->free_pages != sb.free_pages) {
        return OSTORE_E_CORRUPT;
    }
    if (!record_capacity(s, sb.objects_size))
        return OSTORE_E_FULL;
    s->table_top = sb.objects;
    s->table_size = sb.objects_size;
    s->dying = sb.deleting;
    if (!own_load(s, 0, &s->table_top, s->table_size) || !records_ok(s, sb.generation)) {
        return OSTORE_E_CORRUPT;
    }
    const struct ostore_record* r1 = &s->table.rec[1];
    if (!own_load(s, 1, &r1->top, r1->size) || !index_ok(s)) {
        return OSTORE_E_CORRUPT;
    }
    s->generation = sb.generation;
    s->flushed = sb.generation;
    s->flush_gen = sb.generation;
    s->copy_cursor = s->extents / 2;
    return 0;
}

/* ---- Verify ----------------------------------------------------------- */

static int related(const struct ostore* s, uint64_t a, uint64_t b) {
    uint64_t q = s->table.rec[a].relative;
    for (uint32_t k = 0; q != 0 && q != a && k < OSTORE_FAMILY_MAX; k++) {
        if (q == b) {
            return 1;
        }
        q = s->table.rec[q].relative;
    }
    return 0;
}

/* Page p reached as kind from rec at a level's position, by a place's
 * copy: 1 the first time, 0 when a relative reached it there before; any
 * other second time is reported. */
static int reach_mark(
    struct ostore* s,
    uint64_t       p,
    uint32_t       kind,
    uint64_t       rec,
    uint32_t       level,
    uint32_t       copy,
    uint64_t       pos) {
    struct ostore_reach* e = &s->reach[p];
    if (e->kind == 0) {
        *e = (struct ostore_reach){ kind, (uint32_t)rec, level, copy, pos };
        return 1;
    }
    if (e->kind == kind && e->level == level && e->copy == copy && e->pos == pos
        && related(s, e->record, rec))
    {
        return 0;
    }
    report(s, OSTORE_R_CHECK, p, "a page reached twice");
    return 0;
}

/* Whether a place holds the page, at level 0, or the block written whole,
 * at level 1, whose hash is hash. */
static int holds(struct ostore* s, uint64_t place, const uint8_t hash[HASH], uint32_t level) {
    uint8_t h[HASH];
    if (level == 0) {
        dev_read(s, pg(place), s->hbuf, 1);
        sha256(s->hbuf, PAGE, h);
        return hash_eq(h, hash);
    }
    need(s, form_of(place) == OSTORE_FORM_WHOLE, "store: a node judged as a block");
    struct sha256 st;
    sha256_init(&st);
    for (uint32_t i = 0; i < BLOCK; i++) {
        uint8_t ph[HASH];
        dev_read(s, pg(place) + i, s->hbuf, 1);
        sha256(s->hbuf, PAGE, ph);
        sha256_update(&st, ph, HASH);
    }
    sha256_final(&st, h);
    return hash_eq(h, hash);
}

/* Both copies of the node x names, each checked as a read checks it and
 * a failure reported, and the two equal: 1, with a good one in n, or 0
 * when both fail. own for a node of object 0 or 1. */
static int verify_node(
    struct ostore* s, const struct ostore_ptr* x, uint32_t level, int own, struct ostore_node* n) {
    uint32_t form = form_of(x->place[0]);
    uint32_t len = form_pages(form);
    need(
        s,
        len > 0 && len <= OSTORE_NODE_PAGES && form != OSTORE_FORM_PAGE && x->place[1] != 0,
        "store: a node verified that is no node");
    dev_read(s, pg(x->place[0]), s->nbuf[0], len);
    dev_read(s, pg(x->place[1]), s->nbuf[1], len);
    int ok0 = copy_ok(s, s->nbuf[0], x, level, own, n);
    int ok1 = copy_ok(s, s->nbuf[1], x, level, own, &s->alt);
    for (uint32_t c = 0; c < 2; c++) {
        if (!(c == 0 ? ok0 : ok1)) {
            report(
                s,
                OSTORE_R_NODE,
                pg(x->place[c]),
                "a node's copy fails its check, its hash or its shape");
        }
    }
    if (ok0 && ok1 && memcmp(s->nbuf[0], s->nbuf[1], (uint64_t)len * PAGE) != 0) {
        report(s, OSTORE_R_CHECK, pg(x->place[1]), "a node's two copies differ");
    }
    if (!ok0 && ok1) {
        memcpy(n, &s->alt, sizeof *n);
    }
    return ok0 || ok1;
}

/* The superblocks and the free-space area: every page of them marked,
 * each current home's two copies read and checked, the bitmap's against
 * the bitmap in memory. */
static void verify_fixed(struct ostore* s) {
    uint64_t at[4] = { 0, s->pages - 2, 1, s->pages - 1 };
    for (uint32_t c = 0; c < 4; c++) {
        struct super t;
        (void)reach_mark(s, at[c], OSTORE_AT_SUPER, 0, 0, c, 0);
        dev_read(s, at[c], s->hbuf, 1);
        if (super_copy(s, at[c], s->hbuf, &t) == 1
            && (t.identity[0] != s->identity[0] || t.identity[1] != s->identity[1]))
        {
            report(s, OSTORE_R_CHECK, at[c], "a superblock of another store");
        }
    }
    for (uint32_t i = 0; i < s->items; i++) {
        for (uint32_t c = 0; c < 2; c++) {
            for (uint32_t h = 0; h < 2; h++) {
                uint64_t p = item_page(s, i, h, c);
                uint32_t kind = h == s->item_home[i] ? OSTORE_AT_FREE : OSTORE_AT_FIXED;
                (void)reach_mark(s, p, kind, 0, 0, c, i);
            }
            uint64_t p = item_page(s, i, s->item_home[i], c);
            uint8_t  h[HASH];
            dev_read(s, p, s->hbuf, 1);
            sha256(s->hbuf, PAGE, h);
            if (!hash_eq(h, s->item_hash[i])) {
                report(s, OSTORE_R_FREE, p, "a free-space page fails its hash");
            } else if (
                i < s->bitmap_pages
                && memcmp(s->hbuf, &s->live[(uint64_t)i * (PAGE / 8)], PAGE) != 0)
            {
                report(s, OSTORE_R_CHECK, p, "the bitmap on the drive is not the one in memory");
            }
        }
    }
}

/* A page of object 0 or 1, q, against memory: its pointer the one memory
 * holds, its bytes at both places its hash's and the page's in memory. */
static void verify_own_page(struct ostore* s, int w, uint64_t q) {
    const struct ostore_ptr* x = &s->table.own[w].ptr[0][q];
    const uint8_t*           mem = own_pages(s, w)[q];
    uint8_t                  h[HASH];
    if (zero_at(s, x, 0)) {
        if (!is_zero(mem, PAGE)) {
            report(s, OSTORE_R_CHECK, 0, "a page of records the drive has as zeros");
        }
        return;
    }
    sha256(mem, PAGE, h);
    if (!hash_eq(h, x->hash)) {
        report(s, OSTORE_R_CHECK, pg(x->place[0]), "a page of records not the one in memory");
    }
    for (uint32_t c = 0; c < 2; c++) {
        (void)reach_mark(s, pg(x->place[c]), OSTORE_AT_RECORD, (uint64_t)w, 0, c, q);
        if (!holds(s, x->place[c], x->hash, 0)) {
            report(s, OSTORE_R_RECORD, pg(x->place[c]), "a page of the store's records fails");
        }
    }
}

/* Object 0 or 1 (w), at pages pages under top: every node's two copies,
 * each child the pointer memory holds for it and none where the tree's
 * shape has none, and every page. */
static void verify_own(struct ostore* s, int w, const struct ostore_ptr* top, uint64_t pages) {
    const struct ostore_own* o = &s->table.own[w];
    uint32_t                 h = own_height_for(pages);
    if (memcmp(top, &o->ptr[h][0], sizeof *top) != 0) {
        report(s, OSTORE_R_CHECK, 0, "the top of the records not the one in memory");
    }
    for (uint32_t l = h; l >= 1; l--) {
        uint64_t nl = own_count(pages, l);
        uint64_t below = own_count(pages, l - 1);
        for (uint64_t i = 0; i < nl; i++) {
            const struct ostore_ptr* x = &o->ptr[l][i];
            struct ostore_node*      n = &s->ver[l];
            uint64_t                 c0 = i * own_fan(l);
            uint32_t cn = below - c0 < own_fan(l) ? (uint32_t)(below - c0) : own_fan(l);
            if (zero_at(s, x, l)) {
                for (uint32_t c = 0; c < BLOCK; c++) {
                    set_zero(s, &n->child[c], l - 1);
                }
            } else {
                for (uint32_t c = 0; c < 2; c++) {
                    (void)reach_mark(s, pg(x->place[c]), OSTORE_AT_NODE, (uint64_t)w, l, c, i);
                }
                if (!verify_node(s, x, l, 1, n)) {
                    continue;
                }
            }
            for (uint32_t c = 0; c < BLOCK; c++) {
                struct ostore_ptr zero;
                set_zero(s, &zero, l - 1);
                const struct ostore_ptr* m = c < cn ? &o->ptr[l - 1][c0 + c] : &zero;
                if (memcmp(&n->child[c], m, sizeof *m) != 0) {
                    report(
                        s,
                        OSTORE_R_CHECK,
                        pg(x->place[0]),
                        "a node of the records not as memory has it");
                }
            }
        }
    }
    for (uint64_t q = 0; q < pages; q++) {
        verify_own_page(s, w, q);
    }
}

/* A pointer of an object's tree at a level's position: its pages marked;
 * a page or a whole block hashed the first time it is reached, with
 * pages; a node's copies read. 1 when it is a node to walk, in
 * s->ver[level]. */
static int verify_ptr(
    struct ostore*           s,
    uint64_t                 rec,
    const struct ostore_ptr* x,
    uint32_t                 level,
    uint64_t                 pos,
    int                      pages) {
    if (zero_at(s, x, level)) {
        return 0;
    }
    if (x->place[0] == 0) {
        report(s, OSTORE_R_CHECK, 0, "a child known and not on this machine");
        return 0;
    }
    uint64_t p = pg(x->place[0]);
    uint32_t f = form_of(x->place[0]);
    if (level == 0) {
        if (reach_mark(s, p, OSTORE_AT_PAGE, rec, 0, 0, pos) && pages
            && !holds(s, x->place[0], x->hash, 0))
        {
            report(s, OSTORE_R_PAGE, p, "a page fails its hash");
        }
        return 0;
    }
    int fresh = 0;
    if (f == OSTORE_FORM_WHOLE) {
        for (uint32_t i = 0; i < BLOCK; i++) {
            fresh |= reach_mark(s, p + i, OSTORE_AT_PAGE, rec, 0, 0, pos * BLOCK + i);
        }
        if (fresh && pages && !holds(s, x->place[0], x->hash, 1)) {
            report(s, OSTORE_R_WHOLE, p, "a block written whole fails its hash");
        }
        return 0;
    }
    for (uint32_t c = 0; c < 2; c++) {
        for (uint32_t j = 0; j < form_pages(f); j++) {
            fresh |= reach_mark(s, pg(x->place[c]) + j, OSTORE_AT_NODE, rec, level, c, pos);
        }
    }
    return fresh && verify_node(s, x, level, 0, &s->ver[level]);
}

/* An object's tree, depth first without recursion: a frame a level. Of
 * one being deleted, what lies at or after its progress: the walk let go
 * of the rest, or passed it as a relative's. */
static void verify_object(struct ostore* s, uint64_t rec, int pages) {
    const struct ostore_record* r = &s->table.rec[rec];
    uint32_t                    h = (uint32_t)r->height;
    uint64_t                    pos[OSTORE_LEVELS + 1];
    uint32_t                    next[OSTORE_LEVELS + 1];
    uint64_t                    gone = (r->flags & OSTORE_REC_DELETING) != 0 ? r->progress : 0;
    if (gone >= block_at(1, h) || !verify_ptr(s, rec, &r->top, h, 0, pages)) {
        return;
    }
    uint32_t l = h;
    pos[l] = 0;
    next[l] = 0;
    uint64_t bound = s->pages * BLOCK + 2 * BLOCK; /* Bound: each turn a child of a node read */
    for (uint64_t turn = 0; turn < bound && l <= h; turn++) {
        if (next[l] == BLOCK) {
            l++;
            continue;
        }
        uint32_t                 k = next[l]++;
        const struct ostore_ptr* c = &s->ver[l].child[k];
        uint64_t                 cpos = pos[l] * BLOCK + k;
        if (zero_at(s, c, l - 1) || (l >= 2 && block_at(cpos + 1, l - 1) <= gone)) {
            continue;
        }
        if ((cpos << (9 * (l - 1))) >= r->size) {
            report(s, OSTORE_R_CHECK, pg(c->place[0]), "a child past its object's size");
        }
        if (verify_ptr(s, rec, c, l - 1, cpos, pages)) {
            l--;
            pos[l] = cpos;
            next[l] = 0;
        }
    }
}

/* What the walk reached against the bitmap, page by page. */
static void verify_bitmap(struct ostore* s) {
    uint64_t wrong = 0;
    uint64_t zeros = 0;
    for (uint64_t p = 0; p < s->pages; p++) {
        int used = bit(s->live, p);
        zeros += !used;
        if (used != (s->reach[p].kind != 0)) {
            if (wrong++ < 8) {
                report(
                    s,
                    OSTORE_R_CHECK,
                    p,
                    used ? "a page in use that nothing reaches" : "a page reached that is free");
            }
        }
        if (bit(s->next, p) || bit(s->prior, p)) {
            report(s, OSTORE_R_CHECK, p, "a page released and not free");
        }
    }
    if (zeros != s->free_pages) {
        report(s, OSTORE_R_CHECK, zeros, "the free pages counted wrong");
    }
}

uint64_t ostore_verify(struct ostore* s, struct ostore_reach* reach, int pages) {
    need(
        s,
        !s->tx_open && s->flush_state == FLUSH_IDLE && !s->changed && !s->temporary_pages,
        "store: verify of a store not as the drive holds it");
    uint64_t before = s->problems;
    s->reach = reach;
    memset(reach, 0, s->pages * sizeof *reach);
    if (!records_ok(s, s->flushed) || !index_ok(s)) {
        report(s, OSTORE_R_CHECK, 0, "the records or the index break a rule");
    }
    verify_fixed(s);
    verify_own(s, 0, &s->table_top, s->table_size);
    verify_own(s, 1, &s->table.rec[1].top, s->table.rec[1].size);
    for (uint64_t n = 2; n < s->table.head->count; n++) {
        if ((s->table.rec[n].flags & OSTORE_REC_USED) != 0) {
            verify_object(s, n, pages);
        }
    }
    verify_bitmap(s);
    s->reach = NULL;
    return s->problems - before;
}
