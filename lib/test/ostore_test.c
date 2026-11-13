/* lib/test/ostore_test.c: the object store's model test (lib/ostore.h),
 * built with the host clang under ASan and UBSan and run by the Makefile
 * on every build. A buffer of 256 MiB is the device; the model is each
 * object's size, flags, family and the seeds of the pages of a few of its
 * blocks, from which an object's hash follows. Random operations from a
 * seed go to both and must agree. Every write to the device between two
 * flushes is journaled with what the page held before, so that the device
 * as it was after any one write, the writes since the last sync before it
 * kept or lost at random, can be opened beside the store: it must open to
 * the state of the flush whose superblock it holds, and ostore_verify must
 * find nothing. A page of each kind broken in turn must be survived and
 * reported, and a broken data page fail its block alone. The refusals and
 * the limits come last. */
#include "lib/ostore.h"

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "lib/sha256.h"

#define PAGE          OSTORE_PAGE_SIZE
#define BLOCK         OSTORE_BLOCK_PAGES
#define BLOCK_BYTES   ((uint64_t)BLOCK * PAGE)
#define HASH          OSTORE_HASH_SIZE
#define DEV_PAGES     OSTORE_DEVICE_MIN /* 256 MiB */
#define SEEDS         8
#define OPS           250 /* per seed */
#define MODEL_OBJECTS 16
#define MODEL_BLOCKS  3 /* blocks of an object whose pages the model holds */
#define JOURNAL_MAX   8192
#define SYNCS_MAX     64
#define REPORTS_MAX   64
#define TX_MAX        9

struct mblock {
    uint64_t block;
    uint64_t seed[BLOCK]; /* 0 for a page of zeros */
    uint8_t  hash[BLOCK][HASH];
};

struct mobj {
    uint64_t      id[2];
    uint64_t      size;
    uint64_t      flags;
    uint32_t      family; /* the index of its family's first member */
    uint32_t      nb;
    struct mblock b[MODEL_BLOCKS];
};

struct model {
    uint32_t    n; /* object k is record 2 + k: records are never freed yet */
    uint64_t    gen;
    struct mobj o[MODEL_OBJECTS];
};

struct device {
    uint8_t* mem;
    int      view; /* reads through over[]; refuses writes */
};

struct pick {
    uint32_t obj;
    uint32_t slot;
    uint64_t seed[BLOCK];
};

static struct ostore       st;  /* the store under test */
static struct ostore       vst; /* a view of its device, opened beside it */
static struct device       dmain;
static struct device       dview = { NULL, 1 };
static struct model        live;     /* what the store holds now */
static struct model        durable;  /* as of the last flush ended */
static struct model        flushing; /* as of the flush in flight's begin */
static struct ostore_reach reach[DEV_PAGES];
static struct ostore_reach vreach[DEV_PAGES];
static uint8_t             zero_hash[OSTORE_LEVELS + 1][HASH];
static uint8_t*            srcbuf;
static uint8_t*            readbuf;
static struct ostore_block nodes[TX_MAX];
static struct pick         picks[TX_MAX];

/* The journal of the writes since the last flush ended. */
static uint64_t j_page[JOURNAL_MAX];
static uint8_t* j_old; /* what each page held before the write */
static uint32_t j_n;
static int      j_over;
static uint32_t j_sync[SYNCS_MAX]; /* the writes before each sync */
static uint32_t j_nsync;
static int      journaling;

/* A view: the pages that differ from the device's. */
static const uint8_t* over[DEV_PAGES];
static uint32_t       over_list[JOURNAL_MAX + 1];
static uint32_t       over_n;
static int32_t        first_of[DEV_PAGES];
static int32_t        last_kept[DEV_PAGES];
static int32_t        next_same[JOURNAL_MAX];
static uint8_t        broken[PAGE];

static uint64_t debug_page = ~0ull;
static int      reports_allowed;
static uint32_t reports_n;
static uint64_t report_place[REPORTS_MAX];

static uint64_t    rng;
static uint64_t    seed_now;
static uint32_t    op_now;
static const char* phase = "start";
static uint64_t    stat_ops;
static uint64_t    stat_commits;
static uint64_t    stat_full;
static uint64_t    stat_flushes;
static uint64_t    stat_cuts;
static uint64_t    stat_drops;
static uint64_t    stat_breaks;
static uint64_t    stat_reopens;

static void check(int ok, const char* what) {
    if (!ok) {
        fprintf(
            stderr,
            "ostoretest: FAILED: %s (seed %" PRIu64 ", op %u, %s)\n",
            what,
            seed_now,
            op_now,
            phase);
        exit(1);
    }
}

static uint64_t rnd(void) {
    rng ^= rng >> 12;
    rng ^= rng << 25;
    rng ^= rng >> 27;
    return rng * 0x2545F4914F6CDD1Dull;
}

static uint64_t below(uint64_t n) {
    return n == 0 ? 0 : rnd() % n;
}

/* ---- The embedder's functions ----------------------------------------- */

void ostore_host_read(void* dev, uint64_t page, void* buf, uint64_t pages) {
    const struct device* d = dev;
    check(page + pages <= DEV_PAGES, "a read past the device");
    for (uint64_t i = 0; i < pages; i++) {
        uint64_t       p = page + i;
        const uint8_t* src = d->view && over[p] != NULL ? over[p] : dmain.mem + p * PAGE;
        memcpy((uint8_t*)buf + i * PAGE, src, PAGE);
    }
}

void ostore_host_write(void* dev, uint64_t page, const void* buf, uint64_t pages) {
    const struct device* d = dev;
    check(!d->view, "a view written: open and verify write nothing");
    check(page + pages <= DEV_PAGES, "a write past the device");
    for (uint64_t i = 0; i < pages; i++) {
        uint64_t p = page + i;
        if (journaling && j_n == JOURNAL_MAX) {
            j_over = 1;
        } else if (journaling) {
            j_page[j_n] = p;
            memcpy(j_old + (uint64_t)j_n * PAGE, dmain.mem + p * PAGE, PAGE);
            j_n++;
        }
        if (p == debug_page) {
            fprintf(
                stderr,
                "write %" PRIu64 " at op %u (%s), journal %u, %" PRIu64 " pages from %" PRIu64 "\n",
                p,
                op_now,
                phase,
                j_n,
                pages,
                page);
        }
        memcpy(dmain.mem + p * PAGE, (const uint8_t*)buf + i * PAGE, PAGE);
    }
}

void ostore_host_sync(void* dev) {
    const struct device* d = dev;
    check(!d->view, "a view synced");
    if (journaling) {
        check(j_nsync < SYNCS_MAX, "more syncs than the journal holds");
        j_sync[j_nsync++] = j_n;
    }
}

void ostore_host_report(void* dev, uint32_t kind, uint64_t place, const char* what) {
    (void)dev;
    if (!reports_allowed || kind == OSTORE_R_CHECK) {
        fprintf(stderr, "ostoretest: report: %s, at %" PRIu64 ", kind %u\n", what, place, kind);
        check(0, "a report where none may be");
    }
    if (reports_n < REPORTS_MAX) {
        report_place[reports_n] = place;
    }
    reports_n++;
}

_Noreturn void ostore_host_fail(void* dev, const char* what) {
    (void)dev;
    fprintf(
        stderr,
        "ostoretest: ostore_host_fail: %s (seed %" PRIu64 ", op %u, %s)\n",
        what,
        seed_now,
        op_now,
        phase);
    abort();
}

static void journal_reset(void) {
    j_n = 0;
    j_over = 0;
    j_nsync = 0;
}

/* ---- The model -------------------------------------------------------- */

static void page_fill(uint8_t* p, uint64_t seed) {
    if (seed == 0) {
        memset(p, 0, PAGE);
        return;
    }
    uint64_t x = seed * 0x9E3779B97F4A7C15ull | 1;
    for (uint32_t i = 0; i < PAGE / 8; i++) {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        memcpy(p + 8 * i, &x, 8);
    }
}

static void seed_hash(uint64_t seed, uint8_t out[HASH]) {
    uint8_t p[PAGE];
    if (seed == 0) {
        memcpy(out, zero_hash[0], HASH);
        return;
    }
    page_fill(p, seed);
    sha256(p, PAGE, out);
}

static void zero_hashes(void) {
    uint8_t p[PAGE];
    memset(p, 0, PAGE);
    sha256(p, PAGE, zero_hash[0]);
    for (uint32_t l = 1; l <= OSTORE_LEVELS; l++) {
        struct sha256 h;
        sha256_init(&h);
        for (uint32_t i = 0; i < BLOCK; i++) {
            sha256_update(&h, zero_hash[l - 1], HASH);
        }
        sha256_final(&h, zero_hash[l]);
    }
}

static uint32_t height_for(uint64_t size) {
    if (size <= BLOCK) {
        return 1;
    }
    if (size <= 1ull << 18) {
        return 2;
    }
    return size <= 1ull << 27 ? 3 : 4;
}

static uint64_t blocks_of(uint64_t size) {
    return (size + BLOCK - 1) / BLOCK;
}

/* An object's hash from the model: its blocks' hashes, a level at a time
 * up to its height, the zero hash of a level where nothing is. */
static void model_top(const struct mobj* o, uint8_t out[HASH]) {
    uint32_t h = height_for(o->size);
    uint64_t pos[MODEL_BLOCKS];
    uint8_t  hs[MODEL_BLOCKS][HASH];
    uint32_t n = 0;
    for (uint32_t k = 0; k < o->nb; k++) {
        sha256(o->b[k].hash, sizeof o->b[k].hash, hs[n]);
        if (memcmp(hs[n], zero_hash[1], HASH) != 0) {
            pos[n++] = o->b[k].block;
        }
    }
    for (uint32_t l = 2; l <= h; l++) {
        uint64_t np[MODEL_BLOCKS];
        uint8_t  nh[MODEL_BLOCKS][HASH];
        uint32_t m = 0;
        for (uint32_t a = 0; a < n; a++) {
            uint64_t parent = pos[a] >> 9;
            int      done = 0;
            for (uint32_t b = 0; b < m; b++) {
                done |= np[b] == parent;
            }
            if (done) {
                continue;
            }
            struct sha256 sh;
            sha256_init(&sh);
            for (uint64_t i = 0; i < BLOCK; i++) {
                const uint8_t* c = zero_hash[l - 1];
                for (uint32_t b = 0; b < n; b++) {
                    c = pos[b] == parent * BLOCK + i ? hs[b] : c;
                }
                sha256_update(&sh, c, HASH);
            }
            np[m] = parent;
            sha256_final(&sh, nh[m]);
            m++;
        }
        memcpy(pos, np, sizeof pos);
        memcpy(hs, nh, sizeof hs);
        n = m;
    }
    if (n == 0) {
        memcpy(out, zero_hash[h], HASH);
        return;
    }
    check(n == 1 && pos[0] == 0, "the model's tree has one top");
    memcpy(out, hs[0], HASH);
}

static uint32_t family_count(const struct model* m, uint32_t family) {
    uint32_t n = 0;
    for (uint32_t k = 0; k < m->n; k++) {
        n += m->o[k].family == family;
    }
    return n;
}

/* Every block the model holds read back, and the blocks the store has
 * pages in listed, against the model. */
static void compare_blocks(struct ostore* s, const struct mobj* o, uint64_t rec) {
    uint64_t expect[MODEL_BLOCKS];
    uint32_t n = 0;
    for (uint32_t k = 0; k < o->nb; k++) {
        const struct mblock* b = &o->b[k];
        check(ostore_block_read(s, rec, b->block, readbuf, &nodes[0]) == 0, "a block reads");
        check(
            memcmp(nodes[0].hash, b->hash, sizeof b->hash) == 0, "a block's pages are the model's");
        uint8_t  p[PAGE];
        uint32_t i = (uint32_t)below(BLOCK);
        page_fill(p, b->seed[i]);
        check(memcmp(readbuf + (uint64_t)i * PAGE, p, PAGE) == 0, "a page's bytes are the model's");
        uint8_t h[HASH];
        sha256(b->hash, sizeof b->hash, h);
        if (memcmp(h, zero_hash[1], HASH) != 0) {
            uint32_t j = n++;
            for (; j > 0 && expect[j - 1] > b->block; j--) {
                expect[j] = expect[j - 1];
            }
            expect[j] = b->block;
        }
    }
    int64_t at = ostore_block_next(s, rec, 0);
    for (uint32_t j = 0; j < n; j++) {
        check(at == (int64_t)expect[j], "block_next lists the blocks with pages");
        at = ostore_block_next(s, rec, expect[j] + 1);
    }
    check(at == OSTORE_E_NOTFOUND, "block_next lists nothing more");
}

/* The store against a model: every object by its id, its record, its hash
 * and its family; with read, every block the model holds read back. */
static void compare(struct ostore* s, const struct model* m, int read) {
    for (uint32_t k = 0; k < m->n; k++) {
        const struct mobj*          o = &m->o[k];
        uint64_t                    rec = 2 + k;
        const struct ostore_record* r = ostore_record(s, rec);
        uint8_t                     top[HASH];
        check(ostore_find(s, o->id) == (int64_t)rec && r != NULL, "an object found by its id");
        check(
            r->size == o->size && (r->flags & OSTORE_REC_SYNCED) == o->flags
                && r->height == height_for(o->size),
            "an object's record is the model's");
        model_top(o, top);
        check(memcmp(top, r->top.hash, HASH) == 0, "an object's hash is the model's");
        uint32_t ring = 1;
        for (uint64_t q = r->relative; q != 0 && q != rec && ring <= OSTORE_FAMILY_MAX; ring++) {
            check(
                q >= 2 && q < 2 + m->n && m->o[q - 2].family == o->family,
                "a relative in its family");
            q = ostore_record(s, q)->relative;
        }
        check(ring == family_count(m, o->family), "a family's ring is the model's");
        if (read) {
            compare_blocks(s, o, rec);
        }
    }
    check(ostore_record(s, 2 + m->n) == NULL, "no object past the model's");
}

/* ---- Crashes ---------------------------------------------------------- */

static void view_clear(void) {
    for (uint32_t i = 0; i < over_n; i++) {
        over[over_list[i]] = NULL;
    }
    over_n = 0;
}

static int is_super(uint64_t p) {
    return p <= 1 || p >= DEV_PAGES - 2;
}

/* The device after the first k writes of the journal, with drops each
 * write since the last sync before the k-th kept or lost at random: each
 * page the content the last write kept gave it, or what it held before
 * the journal. Whether a superblock write was kept. */
static int view_build(uint32_t k, int drops) {
    view_clear();
    uint32_t synced = 0;
    for (uint32_t s = 0; s < j_nsync; s++) {
        synced = j_sync[s] <= k && j_sync[s] > synced ? j_sync[s] : synced;
    }
    for (uint32_t j = 0; j < j_n; j++) {
        first_of[j_page[j]] = -1;
        last_kept[j_page[j]] = -1;
    }
    for (uint32_t j = j_n; j-- > 0;) {
        next_same[j] = first_of[j_page[j]];
        first_of[j_page[j]] = (int32_t)j;
    }
    int sb = 0;
    for (uint32_t j = 0; j < k; j++) {
        if (j < synced || !drops || below(2) == 0) {
            last_kept[j_page[j]] = (int32_t)j;
            sb |= is_super(j_page[j]);
        }
    }
    for (uint32_t j = 0; j < j_n; j++) {
        uint64_t p = j_page[j];
        if (first_of[p] != (int32_t)j) {
            continue;
        }
        int32_t        w = last_kept[p];
        const uint8_t* c = j_old + (uint64_t)j * PAGE;
        if (w >= 0) {
            c = next_same[w] >= 0 ? j_old + (uint64_t)next_same[w] * PAGE : dmain.mem + p * PAGE;
        }
        over[p] = c;
        over_list[over_n++] = (uint32_t)p;
    }
    return sb;
}

static uint32_t synced_before(uint32_t k) {
    uint32_t synced = 0;
    for (uint32_t s = 0; s < j_nsync; s++) {
        synced = j_sync[s] <= k && j_sync[s] > synced ? j_sync[s] : synced;
    }
    return synced;
}

/* The data pages this window wrote that the cut's store reaches, each
 * against the model's page at its position: the pages it did not write
 * are as the last window left them, and were read then. */
static void window_pages(const struct model* m) {
    for (uint32_t i = 0; i < over_n; i++) {
        uint64_t                   p = over_list[i];
        const struct ostore_reach* r = &vreach[p];
        if (r->kind != OSTORE_AT_PAGE) {
            continue;
        }
        check(r->record >= 2 && r->record < 2 + m->n, "a page reached from an object");
        const struct mobj* o = &m->o[r->record - 2];
        uint32_t           k = 0;
        while (k < o->nb && o->b[k].block != r->pos / BLOCK) {
            k++;
        }
        check(k < o->nb, "a page of a block the model holds");
        uint8_t h[HASH];
        sha256(over[p], PAGE, h);
        check(
            memcmp(h, o->b[k].hash[r->pos % BLOCK], HASH) == 0,
            "a page the window wrote is the model's");
    }
}

/* The device cut off after k writes opened beside the store: the state
 * of the flush whose superblock it holds, and nothing for verify. */
static void crash_view(uint32_t k, int drops) {
    int                 sb = view_build(k, drops);
    const struct model* m = sb ? &flushing : &durable;
    static char         what[128];
    snprintf(
        what,
        sizeof what,
        "crash: cut %u of %u writes, syncs at %u %u, drops %d, superblock %d",
        k,
        j_n,
        j_nsync > 0 ? j_sync[0] : 0,
        j_nsync > 1 ? j_sync[1] : 0,
        drops,
        sb);
    phase = what;
    reports_allowed = 0;
    check(ostore_open(&vst, &dview, DEV_PAGES) == 0, "the device cut off after a write opens");
    check(vst.flushed == m->gen, "the cut opens at the generation of its superblock");
    check(ostore_verify(&vst, vreach, 0) == 0, "the device cut off after a write verifies");
    compare(&vst, m, 0);
    window_pages(m);
    view_clear();
    stat_cuts++;
    stat_drops += drops;
}

/* Cuts of this window's journal: after its last write, just before the
 * superblock's first copy and just after it, and at random, with the
 * writes since the last sync before it lost at random half the time.
 * They stand for a cut after every single write: a store opened at a
 * state reads only the pages that state reaches, so if the device with
 * every write before the superblock applied opens to the state before the
 * flush, the device after fewer of them does too, and the same holds
 * after the superblock's second copy for the state the flush wrote. The
 * cut before any write is the last window's after its last. */
static void crash_tests(void (*view)(uint32_t, int)) {
    if (j_over || j_n == 0) {
        return;
    }
    uint32_t sb = j_n;
    for (uint32_t j = 0; j < j_n; j++) {
        if (is_super(j_page[j])) {
            sb = j;
            break;
        }
    }
    uint32_t cut[3] = { j_n, sb, sb + 1 < j_n ? sb + 1 : j_n };
    for (uint32_t c = 0; c < 3; c++) {
        view(cut[c], 0);
    }
    uint32_t k = (uint32_t)below(j_n + 1);
    view(k, k > synced_before(k) && below(2) == 0);
}

/* ---- Operations ------------------------------------------------------- */

static void block_set(struct mblock* b, const uint64_t* seed) {
    for (uint32_t i = 0; i < BLOCK; i++) {
        if (b->seed[i] != seed[i]) {
            b->seed[i] = seed[i];
            seed_hash(seed[i], b->hash[i]);
        }
    }
}

/* The slot of the model's object holding block, made when there is room:
 * its index, or MODEL_BLOCKS. */
static uint32_t slot_at(struct mobj* o, uint64_t block) {
    for (uint32_t k = 0; k < o->nb; k++) {
        if (o->b[k].block == block) {
            return k;
        }
    }
    if (o->nb == MODEL_BLOCKS) {
        return MODEL_BLOCKS;
    }
    struct mblock* b = &o->b[o->nb];
    b->block = block;
    for (uint32_t i = 0; i < BLOCK; i++) {
        b->seed[i] = 0;
        memcpy(b->hash[i], zero_hash[0], HASH);
    }
    return o->nb++;
}

static int64_t m_create(uint64_t size, uint64_t flags) {
    if (live.n == MODEL_OBJECTS) {
        return -1;
    }
    struct mobj* o = &live.o[live.n];
    memset(o, 0, sizeof *o);
    o->id[0] = rnd() | 1;
    o->id[1] = rnd();
    o->size = size;
    o->flags = flags;
    o->family = live.n;
    int64_t rec = ostore_create(&st, o->id, size, flags);
    check(rec == 2 + (int64_t)live.n, "a create");
    live.n++;
    return rec;
}

static int64_t m_clone(uint32_t k) {
    struct mobj* o = &live.o[k];
    uint64_t     id[2] = { rnd() | 1, rnd() };
    int64_t      c = ostore_clone(&st, 2 + k, id);
    if (family_count(&live, o->family) == OSTORE_FAMILY_MAX) {
        check(c == OSTORE_E_FULL, "a clone past the family's limit refused");
        return -1;
    }
    check(c == 2 + (int64_t)live.n && live.n < MODEL_OBJECTS, "a clone");
    struct mobj* n = &live.o[live.n++];
    memcpy(n, o, sizeof *n);
    n->id[0] = id[0];
    n->id[1] = id[1];
    return c;
}

/* The picks committed in one transaction: each block read first, against
 * the model, for its node; then written with its picked seeds. */
static void m_commit(uint32_t np) {
    for (uint32_t p = 0; p < np; p++) {
        struct mobj*   o = &live.o[picks[p].obj];
        struct mblock* b = &o->b[picks[p].slot];
        check(
            ostore_block_read(&st, 2 + picks[p].obj, b->block, readbuf, &nodes[p]) == 0,
            "a block read before its write");
        check(memcmp(nodes[p].hash, b->hash, sizeof b->hash) == 0, "a block as the model has it");
    }
    int64_t e = ostore_tx_begin(&st, np);
    if (e == OSTORE_E_FULL) {
        stat_full++;
        return;
    }
    check(e == 0, "a transaction begins");
    for (uint32_t p = 0; p < np; p++) {
        struct mobj*   o = &live.o[picks[p].obj];
        struct mblock* b = &o->b[picks[p].slot];
        for (uint32_t i = 0; i < BLOCK; i++) {
            page_fill(srcbuf + (uint64_t)i * PAGE, picks[p].seed[i]);
        }
        check(ostore_tx_write(&st, 2 + picks[p].obj, b->block, srcbuf, &nodes[p]) == 0, "a write");
        block_set(b, picks[p].seed);
        check(memcmp(nodes[p].hash, b->hash, sizeof b->hash) == 0, "the node a write leaves");
    }
    int64_t g = ostore_tx_end(&st);
    check(g >= (int64_t)live.gen, "a transaction's generation");
    live.gen = (uint64_t)g;
    stat_commits++;
}

/* New seeds for a block, in one of the shapes a commit has: a few pages,
 * many, nearly all (written whole), zeros, none, a run. Pages past the
 * object's size stay zero. */
static void mutate(const struct mobj* o, const struct mblock* b, uint64_t* seed) {
    uint64_t first = b->block * BLOCK;
    uint32_t limit = o->size - first >= BLOCK ? BLOCK : (uint32_t)(o->size - first);
    uint32_t n = 0;
    memcpy(seed, b->seed, sizeof b->seed);
    switch (below(40)) {
        case 0:
        case 1:
        case 2:
        case 3:
        case 4:
        case 5:
        case 6:
        case 7:
        case 8:
        case 9:
        case 10:
        case 11:
        case 12:
        case 13:
        case 14:
        case 15:
        case 16:
        case 17:
        case 18:
        case 19: n = 1 + (uint32_t)below(4); break;
        case 20:
        case 21:
        case 22: n = 20 + (uint32_t)below(80); break;
        case 23: n = 600 + (uint32_t)below(600); break;
        case 24:
        case 25:
        case 26:
        case 27:
        case 28:
            for (uint32_t t = 1 + (uint32_t)below(40); t > 0; t--) {
                seed[below(limit)] = 0;
            }
            return;
        case 29:
        case 30:
        case 31:
        case 32: memset(seed, 0, BLOCK * sizeof seed[0]); return;
        case 33: return;
        case 34:
        case 35:
            for (uint32_t i = 0; i < limit; i++) {
                seed[i] = rnd() | 1;
            }
            return;
        default: {
            uint32_t a = (uint32_t)below(limit);
            uint32_t len = 1 + (uint32_t)below(limit - a < 64 ? limit - a : 64);
            for (uint32_t i = a; i < a + len; i++) {
                seed[i] = rnd() | 1;
            }
            return;
        }
    }
    for (uint32_t t = 0; t < n; t++) {
        seed[below(limit)] = rnd() | 1;
    }
}

static void op_create(void) {
    static const uint64_t sizes[] = {
        1, 3, 512, 700, 1536, 5000, 1ull << 18, (1ull << 18) + 1, 1ull << 27, OSTORE_SIZE_MAX
    };
    uint64_t size = below(2) ? 1 + below(2048) : sizes[below(sizeof sizes / sizeof sizes[0])];
    if (live.n > 0 && below(10) == 0) {
        check(
            ostore_create(&st, live.o[below(live.n)].id, 1, 0) == OSTORE_E_EXISTS,
            "a create of an id in use refused");
        return;
    }
    (void)m_create(size, below(2) ? OSTORE_REC_SYNCED : 0);
}

static void op_clone(void) {
    if (live.n > 0 && live.n < MODEL_OBJECTS) {
        (void)m_clone((uint32_t)below(live.n));
    }
}

static void op_grow(void) {
    if (live.n == 0) {
        return;
    }
    uint32_t     k = (uint32_t)below(live.n);
    struct mobj* o = &live.o[k];
    uint64_t     add = below(3) == 0 ? (1ull << (9 * (1 + below(3)))) : 1 + below(1000);
    if (below(20) == 0) {
        add = OSTORE_SIZE_MAX - o->size + 1;
    }
    int64_t e = ostore_grow(&st, 2 + k, add);
    if (add > OSTORE_SIZE_MAX - o->size) {
        check(e == OSTORE_E_FULL, "a grow past the largest size refused");
        return;
    }
    check(e == (int64_t)(o->size + add), "a grow");
    o->size += add;
}

static void op_commit(void) {
    if (live.n == 0) {
        return;
    }
    uint32_t np = 0;
    uint32_t objs = 1 + (uint32_t)below(3);
    for (uint32_t a = 0; a < objs; a++) {
        uint32_t k = (uint32_t)below(live.n);
        int      dup = 0;
        for (uint32_t p = 0; p < np; p++) {
            dup |= picks[p].obj == k;
        }
        struct mobj* o = &live.o[k];
        uint64_t     blocks = blocks_of(o->size);
        uint32_t     first = np;
        for (uint32_t t = 1 + (uint32_t)below(3); t > 0 && !dup; t--) {
            uint64_t cand[4] = { 0, 1, blocks - 1, below(blocks) };
            uint64_t block = o->nb > 0 && below(2) ? o->b[below(o->nb)].block : cand[below(4)];
            uint32_t s = block < blocks ? slot_at(o, block) : MODEL_BLOCKS;
            for (uint32_t p = first; p < np && s < MODEL_BLOCKS; p++) {
                s = picks[p].slot == s ? MODEL_BLOCKS : s;
            }
            if (s == MODEL_BLOCKS) {
                continue;
            }
            uint32_t p = np++; /* in block order among the object's */
            for (; p > first && o->b[picks[p - 1].slot].block > block; p--) {
                picks[p] = picks[p - 1];
            }
            picks[p].obj = k;
            picks[p].slot = s;
            mutate(o, &o->b[s], picks[p].seed);
        }
    }
    if (np > 0) {
        m_commit(np);
    }
}

static void op_read(void) {
    if (live.n == 0) {
        return;
    }
    uint32_t     k = (uint32_t)below(live.n);
    struct mobj* o = &live.o[k];
    if (o->nb > 0 && below(4) != 0) {
        const struct mblock* b = &o->b[below(o->nb)];
        check(ostore_block_read(&st, 2 + k, b->block, readbuf, &nodes[0]) == 0, "a read");
        check(memcmp(nodes[0].hash, b->hash, sizeof b->hash) == 0, "a read is the model's");
        return;
    }
    uint64_t block = below(blocks_of(o->size));
    for (uint32_t j = 0; j < o->nb; j++) {
        if (o->b[j].block == block) {
            return;
        }
    }
    check(ostore_block_read(&st, 2 + k, block, readbuf, &nodes[0]) == 0, "a read of zeros");
    for (uint32_t i = 0; i < BLOCK; i++) {
        check(memcmp(nodes[0].hash[i], zero_hash[0], HASH) == 0, "a block never written is zeros");
    }
    check(
        ostore_block_read(&st, 2 + k, blocks_of(o->size), readbuf, &nodes[0]) == OSTORE_E_INVALID,
        "a read past the object refused");
}

static void random_op(int any);

/* A flush, with operations between its begin and its end when split: the
 * window's journal cut every way crash_tests takes, then the store
 * checked as the drive holds it when nothing came after the begin. */
static void op_flush(int split) {
    memcpy(&flushing, &live, sizeof live);
    uint64_t g = ostore_flush_begin(&st);
    if (g == 0) {
        return;
    }
    check(g > durable.gen, "a flush's generation");
    flushing.gen = g;
    live.gen = g > live.gen ? g : live.gen;
    for (uint32_t t = split ? 1 + (uint32_t)below(3) : 0; t > 0; t--) {
        random_op(0);
    }
    phase = "flush";
    ostore_flush_write(&st);
    if (split && below(2)) {
        random_op(0);
    }
    phase = "flush";
    check(ostore_flush_end(&st) == g, "a flush ends at its generation");
    stat_flushes++;
    phase = "crash";
    crash_tests(crash_view);
    memcpy(&durable, &flushing, sizeof durable);
    journal_reset();
    if (!st.changed) {
        phase = "verify";
        check(
            ostore_verify(&st, reach, stat_flushes % 8 == 0) == 0,
            "the store verifies after a flush");
    }
}

/* The store opened again from the device, as after a power cut once the
 * last flush ended: what came after it is gone. */
static void op_reopen(void) {
    phase = "reopen";
    reports_allowed = 0;
    check(ostore_open(&st, &dmain, DEV_PAGES) == 0, "the store opens again");
    memcpy(&live, &durable, sizeof live);
    check(st.flushed == durable.gen, "the store opens at the last flush's generation");
    check(ostore_verify(&st, reach, 1) == 0, "the store verifies when opened again");
    compare(&st, &live, 1);
    journal_reset();
    stat_reopens++;
}

/* The first page of what holds page p: a node's first page, the page. */
static uint64_t thing_start(const struct ostore_reach* r, uint64_t p) {
    uint64_t q = p;
    for (uint32_t k = 0; k < 6 && q > 0; k++) {
        const struct ostore_reach* a = &r[q - 1];
        if (a->kind != r[p].kind || a->kind != OSTORE_AT_NODE || a->record != r[p].record
            || a->level != r[p].level || a->copy != r[p].copy || a->pos != r[p].pos)
        {
            break;
        }
        q--;
    }
    return q;
}

/* After a page was broken, every block the model holds read: the blocks
 * of the family that held a broken data page at its position may fail,
 * the first that reached it must; every other one is the model's. */
static void reads_after_break(const struct ostore_reach* at) {
    uint32_t fam = at->record >= 2 ? live.o[at->record - 2].family : MODEL_OBJECTS;
    for (uint32_t k = 0; k < live.n; k++) {
        const struct mobj* o = &live.o[k];
        for (uint32_t j = 0; j < o->nb; j++) {
            const struct mblock* b = &o->b[j];
            int64_t              e = ostore_block_read(&vst, 2 + k, b->block, readbuf, &nodes[0]);
            int may = at->kind == OSTORE_AT_PAGE && o->family == fam && b->block == at->pos / BLOCK;
            if (e == OSTORE_E_IO) {
                check(may, "a block failed that did not hold the broken page");
                continue;
            }
            check(
                e == 0 && (!may || 2 + k != at->record), "the block that held a broken page read");
            check(memcmp(nodes[0].hash, b->hash, sizeof b->hash) == 0, "a block after a break");
        }
    }
}

static int all_zero(const uint8_t* p, uint64_t n) {
    for (uint64_t i = 0; i < n; i++) {
        if (p[i] != 0) {
            return 0;
        }
    }
    return 1;
}

/* A free page, as the last verify of the store found it, for a break
 * that moves a child: DEV_PAGES for none. And a wholly free extent the
 * view gives another's 512 pages, for a break that moves a whole block. */
static uint8_t  broken2[PAGE];
static uint64_t extra_page = DEV_PAGES;
static uint64_t whole_from = DEV_PAGES;
static uint64_t whole_to = DEV_PAGES;

/* The place of a stored child broken in a copy of the node page p is part
 * of, the one part of a node its hash does not cover: zeroed; a bit of its
 * first or its second place flipped; or, for a child that is a page,
 * moved to a free page given the same bytes, as a copy left from before a
 * lost write would name a page freed since, or to a page in use by
 * something else. The node's page that holds
 * the place is returned, its broken bytes in broken, and a page the move
 * wrote in extra_page and broken2. mode 0 to 3 is one of these, in that
 * order, and 4 any. */
static uint64_t place_flip(uint64_t p, uint32_t mode) {
    uint64_t                   start = thing_start(reach, p);
    const struct ostore_reach* r = &reach[start];
    uint32_t                   len = 1;
    while (len < 6 && start + len < DEV_PAGES && thing_start(reach, start + len) == start
           && reach[start + len].kind == OSTORE_AT_NODE)
    {
        len++;
    }
    const uint8_t* node = dmain.mem + start * PAGE;
    uint64_t       off = 0;
    uint32_t       bytes = 8; /* of the places: a dense node's first, or an entry's */
    int            found = 0;
    if (len >= 5) { /* dense: a stored child's first place, after the 512 hashes */
        for (uint32_t t = 0; t < 4096 && !found; t++) {
            uint32_t i = (uint32_t)below(BLOCK);
            found = memcmp(node + (uint64_t)i * HASH, zero_hash[r->level - 1], HASH) != 0;
            off = (uint64_t)BLOCK * HASH + 8 * (uint64_t)i;
        }
        if (len == 6 && below(2)) { /* two places a child: the second's page */
            off += (uint64_t)BLOCK * 8;
        }
    } else { /* sparse: an entry's places */
        uint32_t es = r->record >= 2 && r->level == 1 ? 48 : 56;
        uint32_t n = 0;
        while (n < PAGE / es && !all_zero(node + (uint64_t)n * es, es)) {
            n++;
        }
        found = n > 0;
        off = below(n) * es + 8;
        bytes = es == 56 ? 16 : 8;
    }
    check(found, "a stored child whose place to break");
    uint64_t page = start + off / PAGE;
    uint8_t* at = broken + off % PAGE;
    uint32_t how = mode < 4 ? mode : (uint32_t)below(4);
    memcpy(broken, dmain.mem + page * PAGE, PAGE);
    if (how == 0) { /* no place, as a child known and not here */
        memset(at, 0, bytes);
    } else if ((how == 1 || how == 2) && r->level == 1) {
        /* a free page given the child's bytes, or a page in use by something
         * else, holding other bytes; for a page of objects 0 and 1, either
         * of its places, the other copy's extent avoided */
        uint32_t c = bytes == 16 ? (uint32_t)below(2) : 0;
        uint64_t was = 0;
        uint64_t twin = 0;
        uint64_t q = DEV_PAGES;
        memcpy(&was, at + 8 * c, 8);
        if (bytes == 16) {
            memcpy(&twin, at + 8 * (1 - c), 8);
        }
        const uint8_t* child = dmain.mem + (was & OSTORE_PLACE_PAGE) * PAGE;
        for (uint32_t t = 0; t < 100000 && q == DEV_PAGES; t++) {
            uint64_t x = below(DEV_PAGES);
            uint32_t k = reach[x].kind;
            int      free = k == 0 && x > 0;
            int      used = k == OSTORE_AT_PAGE || k == OSTORE_AT_NODE || k == OSTORE_AT_RECORD;
            if ((how == 1 ? free : used) && x != (was & OSTORE_PLACE_PAGE)
                && (bytes == 8 || x / BLOCK != (twin & OSTORE_PLACE_PAGE) / BLOCK)
                && (how == 1 || memcmp(dmain.mem + x * PAGE, child, PAGE) != 0))
            {
                q = x;
            }
        }
        if (q == DEV_PAGES) { /* none such yet: a bit of the place */
            at[8 * c] ^= 1;
        } else {
            if (how == 1) {
                memcpy(broken2, child, PAGE);
                extra_page = q;
            }
            was = (was & ~OSTORE_PLACE_PAGE) | q;
            memcpy(at + 8 * c, &was, 8);
        }
    } else {
        uint32_t c = bytes == 16 ? (uint32_t)below(2) : 0;
        at[8 * c + below(6)] ^= (uint8_t)(1u << below(8)); /* within the device, or past it */
    }
    return page;
}

/* A page of kind want broken into broken: a bit of it, all of it, or for
 * a node a place it names. Its number, or DEV_PAGES when there is none. */
static uint64_t break_pick(uint32_t want) {
    uint64_t count = 0;
    for (uint64_t p = 0; p < DEV_PAGES; p++) {
        count += reach[p].kind == want;
    }
    if (count == 0) {
        return DEV_PAGES;
    }
    uint64_t p = 0;
    for (uint64_t pick = below(count); reach[p].kind != want || pick-- != 0; p++) {}
    uint32_t how = (uint32_t)below(4); /* half a node's breaks are of a place */
    if (want == OSTORE_AT_NODE && how >= 2) {
        return place_flip(p, 4);
    }
    memcpy(broken, dmain.mem + p * PAGE, PAGE);
    if (how == 0) {
        uint64_t b = below(PAGE * 8);
        broken[b / 8] ^= (uint8_t)(1u << (b % 8));
    } else {
        for (uint32_t i = 0; i < PAGE; i++) {
            broken[i] = (uint8_t)rnd();
        }
    }
    return p;
}

/* The device with page p broken opened beside the store and verified,
 * with its data pages read when pages: it opens, something is reported,
 * and every report names the page or what holds it. */
static void break_open(uint64_t p, int pages) {
    view_clear();
    over[p] = broken;
    over_list[over_n++] = (uint32_t)p;
    if (extra_page != DEV_PAGES) {
        over[extra_page] = broken2;
        over_list[over_n++] = (uint32_t)extra_page;
    }
    for (uint64_t i = 0; whole_to != DEV_PAGES && i < BLOCK; i++) {
        over[whole_to + i] = dmain.mem + (whole_from + i) * PAGE;
        over_list[over_n++] = (uint32_t)(whole_to + i);
    }
    reports_allowed = 1;
    reports_n = 0;
    check(ostore_open(&vst, &dview, DEV_PAGES) == 0, "a store with a broken page opens");
    (void)ostore_verify(&vst, vreach, pages);
    check(reports_n > 0, "a broken page is reported");
    uint64_t start = thing_start(reach, p);
    for (uint32_t r = 0; r < reports_n && r < REPORTS_MAX; r++) {
        uint64_t q = report_place[r];
        check(
            q == p || q == start || q == (p & ~(uint64_t)(BLOCK - 1)), "a report names the break");
    }
}

static void break_done(void) {
    reports_allowed = 0;
    extra_page = DEV_PAGES;
    whole_to = DEV_PAGES;
    view_clear();
    stat_breaks++;
}

/* A page of one kind broken in a view of the device: it is survived and
 * reported, and every block but a broken data page's reads as the model
 * says. */
static void op_break(void) {
    if (st.changed) {
        op_flush(0);
    }
    phase = "break";
    check(ostore_verify(&st, reach, 0) == 0, "the store verifies before a break");
    static const uint32_t kinds[] = {
        OSTORE_AT_SUPER, OSTORE_AT_FREE, OSTORE_AT_RECORD,
        OSTORE_AT_PAGE,  OSTORE_AT_NODE, OSTORE_AT_NODE
    };
    uint32_t want = kinds[below(sizeof kinds / sizeof kinds[0])];
    uint64_t p = break_pick(want);
    if (p == DEV_PAGES) {
        return;
    }
    break_open(p, want == OSTORE_AT_PAGE);
    compare(&vst, &live, 0);
    if (want == OSTORE_AT_NODE || want == OSTORE_AT_PAGE) {
        reads_after_break(&reach[p]);
    }
    break_done();
}

/* The first copy of a level-1 node of an object with a place moved to a
 * page in use by something else: the copy decodes and hashes right, and a
 * block's load, which reads that copy alone, must find the page at the
 * second copy's place. */
static void op_break_load(void) {
    if (st.changed) {
        op_flush(0);
    }
    phase = "break a load";
    check(ostore_verify(&st, reach, 0) == 0, "the store verifies before a break");
    uint64_t count = 0;
    for (uint64_t p = 0; p < DEV_PAGES; p++) {
        const struct ostore_reach* r = &reach[p];
        count += r->kind == OSTORE_AT_NODE && r->level == 1 && r->record >= 2 && r->copy == 0;
    }
    if (count == 0) {
        return;
    }
    uint64_t p = 0;
    for (uint64_t pick = below(count);; p++) {
        const struct ostore_reach* r = &reach[p];
        if (r->kind == OSTORE_AT_NODE && r->level == 1 && r->record >= 2 && r->copy == 0
            && pick-- == 0)
        {
            break;
        }
    }
    const struct ostore_reach at = reach[thing_start(reach, p)];
    p = place_flip(p, 2);
    break_open(p, 0);
    compare(&vst, &live, 0);
    reads_after_break(&at);
    break_done();
}

/* The byte offset in a level-2 node's copy at start of the first place of
 * a child that is a block written whole, from a random child on: 0 for
 * none. */
static uint64_t whole_child(uint64_t start) {
    const uint8_t* node = dmain.mem + start * PAGE;
    int            dense = start + 1 < DEV_PAGES && thing_start(reach, start + 1) == start
                        && reach[start + 1].kind == OSTORE_AT_NODE;
    uint32_t       n = dense ? BLOCK : PAGE / 56;
    uint32_t       k0 = (uint32_t)below(n);
    for (uint32_t t = 0; t < n; t++) {
        uint64_t off = dense ? (uint64_t)BLOCK * HASH + 8 * (uint64_t)((k0 + t) % n)
                             : (uint64_t)((k0 + t) % n) * 56 + 8;
        uint64_t place = 0;
        memcpy(&place, node + off, 8);
        if (place >> 60 == OSTORE_FORM_WHOLE) {
            return off;
        }
    }
    return 0;
}

/* A block written whole moved, in one copy of the level-2 node above it,
 * to a wholly free extent the view gives the same 512 pages: the copy
 * decodes and hashes right and every place it names holds what it says,
 * so that only the rule that a place is on pages in use, tested a word at
 * a time over a whole block, refuses it. Every block reads. */
static void op_break_whole(void) {
    if (st.changed) {
        op_flush(0);
    }
    phase = "break a whole block";
    check(ostore_verify(&st, reach, 0) == 0, "the store verifies before a break");
    uint64_t start = DEV_PAGES;
    uint64_t off = 0;
    uint64_t p0 = below(DEV_PAGES);
    for (uint64_t k = 0; k < DEV_PAGES && off == 0; k++) {
        uint64_t                   p = (p0 + k) % DEV_PAGES;
        const struct ostore_reach* r = &reach[p];
        if (r->kind == OSTORE_AT_NODE && r->level == 2 && r->record >= 2
            && thing_start(reach, p) == p)
        {
            off = whole_child(p);
            start = p;
        }
    }
    uint64_t to = DEV_PAGES;
    for (uint64_t e = 1; e < DEV_PAGES / BLOCK && to == DEV_PAGES && off != 0; e++) {
        uint64_t i = 0;
        while (i < BLOCK && reach[e * BLOCK + i].kind == 0) {
            i++;
        }
        to = i == BLOCK ? e * BLOCK : DEV_PAGES;
    }
    if (off == 0 || to == DEV_PAGES) {
        return;
    }
    uint64_t page = start + off / PAGE;
    uint64_t place = 0;
    memcpy(broken, dmain.mem + page * PAGE, PAGE);
    memcpy(&place, broken + off % PAGE, 8);
    whole_from = place & OSTORE_PLACE_PAGE;
    whole_to = to;
    place = (place & ~OSTORE_PLACE_PAGE) | to;
    memcpy(broken + off % PAGE, &place, 8);
    const struct ostore_reach at = reach[start];
    break_open(page, 0);
    compare(&vst, &live, 0);
    reads_after_break(&at);
    break_done();
}

static void random_op(int any) {
    uint32_t r = (uint32_t)below(100);
    phase = "op";
    if (r < 8) {
        phase = "create";
        op_create();
    } else if (r < 12) {
        phase = "clone";
        op_clone();
    } else if (r < 16) {
        phase = "grow";
        op_grow();
    } else if (r < 60 || !any) {
        phase = "commit";
        op_commit();
    } else if (r < 70) {
        phase = "read";
        op_read();
    } else if (r < 84) {
        op_flush(0);
    } else if (r < 92) {
        op_flush(1);
    } else if (r < 94) {
        op_reopen();
    } else if (r < 98) {
        op_break();
    } else {
        phase = "compare";
        compare(&st, &live, 1);
    }
}

/* ---- Seeds and the limits --------------------------------------------- */

/* A new device, formatted; the model empty at generation 1. */
static void fresh(uint64_t seed) {
    seed_now = seed;
    rng = seed * 0x9E3779B97F4A7C15ull + 1;
    op_now = 0;
    phase = "format";
    memset(dmain.mem, 0, (uint64_t)DEV_PAGES * PAGE);
    journaling = 0;
    uint64_t id[2] = { rnd() | 1, rnd() };
    check(ostore_format(&st, &dmain, DEV_PAGES, id) == 0, "a format");
    journal_reset();
    journaling = 1;
    memset(&live, 0, sizeof live);
    live.gen = 1;
    memcpy(&durable, &live, sizeof live);
    reports_allowed = 0;
}

static void run_seed(uint64_t seed) {
    fresh(seed);
    for (op_now = 0; op_now < OPS; op_now++) {
        random_op(1);
        stat_ops++;
    }
    op_flush(0);
    for (uint32_t b = 0; b < 8; b++) {
        op_break_load();
        op_break_whole();
    }
    op_reopen();
}

/* The device filled by blocks written again and again with no flush,
 * until a begin is refused for the reserve; then the flush, which may use
 * the reserve, makes the room again. */
static void fill(void) {
    fresh(101);
    phase = "fill";
    journaling = 0;
    int64_t rec = m_create(MODEL_BLOCKS * BLOCK, 0);
    check(rec == 2, "the filled object");
    uint32_t full = 0;
    for (uint32_t round = 0; round < 600 && full < 2; round++) {
        uint32_t n = 1 + (uint32_t)below(MODEL_BLOCKS);
        uint32_t base = (uint32_t)below(MODEL_BLOCKS - n + 1);
        for (uint32_t p = 0; p < n; p++) {
            picks[p].obj = 0;
            picks[p].slot = slot_at(&live.o[0], base + p);
            for (uint32_t i = 0; i < BLOCK;
                 i++) { /* whole on odd rounds, pages and a node on even */
                picks[p].seed[i] =
                    round % 2 || below(3) == 0 ? rnd() | 1 : live.o[0].b[picks[p].slot].seed[i];
            }
        }
        uint64_t before = stat_full;
        m_commit(n);
        if (stat_full != before) {
            full++;
            check(
                st.free_pages < st.reserve + n * OSTORE_TX_BLOCK_PAGES + BLOCK,
                "a begin refused with room");
            op_flush(0);
        }
    }
    check(full > 0, "the device filled");
    op_flush(0);
    op_reopen();
}

/* Every record of the table taken, and the next create refused. */
static void records(void) {
    fresh(102);
    phase = "records";
    for (uint64_t i = 0; i < OSTORE_RECORDS_MAX - 2; i++) {
        uint64_t id[2] = { i + 1, 7 };
        check(ostore_create(&st, id, 1 + i % 600, 0) == (int64_t)(2 + i), "a create of the table");
    }
    uint64_t id[2] = { OSTORE_RECORDS_MAX, 7 };
    check(ostore_create(&st, id, 1, 0) == OSTORE_E_FULL, "a create past the table refused");
    check(ostore_flush_begin(&st) != 0, "the table flushed");
    ostore_flush_write(&st);
    (void)ostore_flush_end(&st);
    check(ostore_open(&st, &dmain, DEV_PAGES) == 0, "the full table opens");
    check(ostore_verify(&st, reach, 1) == 0, "the full table verifies");
    for (uint64_t i = 0; i < OSTORE_RECORDS_MAX - 2; i++) {
        uint64_t x[2] = { i + 1, 7 };
        check(ostore_find(&st, x) == (int64_t)(2 + i), "every object found");
    }
}

/* The index grown a bucket at a time past what the random phase reaches,
 * a flush after each batch of creates cut every way crash_tests takes, a
 * page of object 0 or 1 or one of their nodes broken after it: the ids of
 * the state a cut holds found at their records, and no record after; six
 * pages broken after each, most of them those nodes, whose children have
 * two places each. */
static uint64_t index_made;   /* ids 1 to it created */
static uint64_t index_before; /* as of the last flush ended */
static uint64_t index_gen;
static uint64_t index_gen_before;

static void index_check(struct ostore* s, uint64_t n) {
    for (uint64_t i = 0; i < n; i++) {
        uint64_t id[2] = { i + 1, 0x77 };
        check(ostore_find(s, id) == (int64_t)(2 + i), "an object found in the index");
    }
    check(ostore_record(s, 2 + n) == NULL, "no object past the index's");
}

static void index_view(uint32_t k, int drops) {
    int sb = view_build(k, drops);
    reports_allowed = 0;
    check(ostore_open(&vst, &dview, DEV_PAGES) == 0, "the index cut off after a write opens");
    check(vst.flushed == (sb ? index_gen : index_gen_before), "the index's cut's generation");
    check(ostore_verify(&vst, vreach, 0) == 0, "the index cut off after a write verifies");
    index_check(&vst, sb ? index_made : index_before);
    view_clear();
    stat_cuts++;
    stat_drops += drops;
}

static void index_grow(void) {
    fresh(106);
    phase = "index";
    index_made = 0;
    index_before = 0;
    index_gen_before = 1;
    for (uint32_t round = 0; round < 8; round++) {
        for (uint64_t t = 40 + below(60); t > 0; t--) {
            uint64_t id[2] = { index_made + 1, 0x77 };
            check(
                ostore_create(&st, id, 1 + below(2048), 0) == (int64_t)(2 + index_made),
                "a create");
            index_made++;
        }
        index_gen = ostore_flush_begin(&st);
        check(index_gen != 0, "the index flushed");
        ostore_flush_write(&st);
        (void)ostore_flush_end(&st);
        crash_tests(index_view);
        journal_reset();
        index_before = index_made;
        index_gen_before = index_gen;
        check(ostore_verify(&st, reach, 0) == 0, "the index verifies");
        for (uint32_t b = 0; b < 6; b++) {
            uint64_t p = break_pick(below(3) == 0 ? OSTORE_AT_RECORD : OSTORE_AT_NODE);
            check(p != DEV_PAGES, "a page of the records to break");
            break_open(p, 0);
            index_check(&vst, index_made);
            break_done();
        }
    }
    check(st.table.rec[1].size >= 8, "the index split into eight buckets or more");
}

/* Ids chosen into one bucket, until it is full and refuses a create. */
static void bucket(void) {
    fresh(103);
    phase = "bucket";
    uint64_t made = 0;
    for (uint64_t k = 1; made <= OSTORE_BUCKET_SLOTS && k < 1000000; k++) {
        uint8_t  in[32];
        uint8_t  h[HASH];
        uint64_t id[2] = { k, 0x1234 };
        uint64_t v = 0;
        memcpy(in, st.identity, 16);
        memcpy(in + 16, id, 16);
        sha256(in, sizeof in, h);
        memcpy(&v, h, 8);
        if ((v & 63) != 0) {
            continue;
        }
        int64_t e = ostore_create(&st, id, 1, 0);
        check(
            made < OSTORE_BUCKET_SLOTS ? e == (int64_t)(2 + made) : e == OSTORE_E_FULL,
            "a bucket fills and refuses");
        made++;
    }
    check(made == OSTORE_BUCKET_SLOTS + 1, "ids for one bucket");
    for (uint64_t k = 1; k < 64; k++) { /* an id of the other bucket */
        uint8_t  in[32];
        uint8_t  h[HASH];
        uint64_t id[2] = { k, 0x5678 };
        uint64_t v = 0;
        memcpy(in, st.identity, 16);
        memcpy(in + 16, id, 16);
        sha256(in, sizeof in, h);
        memcpy(&v, h, 8);
        if ((v & 1) != 0) {
            check(ostore_create(&st, id, 1, 0) >= 0, "another bucket takes a create");
            break;
        }
    }
    check(ostore_flush_begin(&st) != 0, "the index flushed");
    ostore_flush_write(&st);
    (void)ostore_flush_end(&st);
    check(
        ostore_open(&st, &dmain, DEV_PAGES) == 0 && ostore_verify(&st, reach, 1) == 0,
        "a full bucket opens and verifies");
}

/* A family of sixteen, the seventeenth refused; every member written at
 * some of its blocks; the flush and an open again find what each holds. */
static void family(void) {
    fresh(104);
    phase = "family";
    check(m_create(4 * BLOCK, 0) == 2, "the first of a family");
    picks[0].obj = 0;
    picks[0].slot = slot_at(&live.o[0], 1);
    for (uint32_t i = 0; i < BLOCK; i++) {
        picks[0].seed[i] = rnd() | 1;
    }
    m_commit(1);
    for (uint32_t c = 1; c < OSTORE_FAMILY_MAX; c++) {
        check(m_clone((uint32_t)below(c)) == 2 + (int64_t)c, "a clone");
    }
    check(m_clone(3) == -1, "the seventeenth refused");
    for (uint32_t t = 0; t < 40; t++) {
        uint32_t     k = (uint32_t)below(OSTORE_FAMILY_MAX);
        struct mobj* o = &live.o[k];
        picks[0].obj = k;
        picks[0].slot = slot_at(o, below(4));
        if (picks[0].slot < MODEL_BLOCKS) {
            mutate(o, &o->b[picks[0].slot], picks[0].seed);
            m_commit(1);
        }
        if (t % 10 == 9) {
            op_flush(0);
        }
    }
    op_flush(0);
    op_reopen();
}

/* An object of 80 blocks with a page in each, so that the level-2 node
 * above them is dense with two places a child, which the random phase's
 * objects of three blocks never make; a clone of it written at its even
 * blocks, the original then at its first ten; flushed, opened again,
 * verified, read back; then every page of the dense nodes broken in turn,
 * each survived and reported, every block still read. */
#define DENSE_BLOCKS 80

static int dense_second; /* the original's first ten blocks written the second time */

static uint64_t dense_seed(uint64_t rec, uint64_t page, uint64_t block) {
    if (page == 1 && (rec != 2 || block >= 10 || !dense_second)) {
        return 0;
    }
    if (page == 1) {
        return (4ull << 40 | block) * 2 + 1;
    }
    uint64_t from = rec == 3 && block % 2 == 0 ? 3 : 2;
    return (from << 40 | block) * 2 + 1;
}

static void dense_check(struct ostore* s) {
    for (uint64_t rec = 2; rec <= 3; rec++) {
        for (uint64_t b = 0; b < DENSE_BLOCKS; b++) {
            check(
                ostore_block_read(s, rec, b, readbuf, &nodes[0]) == 0,
                "a block of the dense object");
            for (uint32_t i = 0; i < BLOCK; i++) {
                uint8_t h[HASH];
                seed_hash(i < 2 ? dense_seed(rec, i, b) : 0, h);
                check(memcmp(nodes[0].hash[i], h, HASH) == 0, "a page of the dense object");
            }
            check(
                ostore_block_next(s, rec, b) == (int64_t)b,
                "every block of the dense object listed");
        }
        check(ostore_block_next(s, rec, DENSE_BLOCKS) == OSTORE_E_NOTFOUND, "none after the last");
    }
}

/* Blocks from to to-1 of rec written, a transaction of eight at a time,
 * with the pages dense_seed gives. */
static void dense_write(uint64_t rec, uint64_t from, uint64_t to, uint64_t step) {
    for (uint64_t b = from; b < to;) {
        uint64_t n = 0;
        uint64_t list[8];
        for (; n < 8 && b < to; b += step) {
            list[n++] = b;
        }
        for (uint64_t k = 0; k < n; k++) {
            check(ostore_block_read(&st, rec, list[k], readbuf, &nodes[k]) == 0, "a block read");
        }
        check(ostore_tx_begin(&st, n) == 0, "a begin");
        for (uint64_t k = 0; k < n; k++) {
            memset(srcbuf, 0, BLOCK_BYTES);
            page_fill(srcbuf, dense_seed(rec, 0, list[k]));
            page_fill(srcbuf + PAGE, dense_seed(rec, 1, list[k]));
            check(ostore_tx_write(&st, rec, list[k], srcbuf, &nodes[k]) == 0, "a write");
        }
        (void)ostore_tx_end(&st);
    }
}

static uint64_t dense_gen;

static void dense_place2(uint64_t start, uint32_t way);

/* A cut of the dense objects' flush: the objects whole, or none. */
static void dense_view(uint32_t k, int drops) {
    int sb = view_build(k, drops);
    reports_allowed = 0;
    check(
        ostore_open(&vst, &dview, DEV_PAGES) == 0, "the dense objects cut off after a write open");
    check(vst.flushed == (sb ? dense_gen : 1), "the dense cut's generation");
    check(ostore_verify(&vst, vreach, 0) == 0, "the dense objects cut off after a write verify");
    if (sb) {
        dense_check(&vst);
    } else {
        check(ostore_record(&vst, 2) == NULL, "no object before the dense objects' flush");
    }
    view_clear();
    stat_cuts++;
    stat_drops += drops;
}

static void dense(void) {
    fresh(107);
    phase = "dense";
    uint64_t a[2] = { 11, 1 };
    uint64_t b[2] = { 12, 1 };
    check(ostore_create(&st, a, DENSE_BLOCKS * BLOCK, 0) == 2, "the dense object");
    dense_write(2, 0, DENSE_BLOCKS, 1);
    check(ostore_clone(&st, 2, b) == 3, "its clone");
    dense_write(3, 0, DENSE_BLOCKS, 2);
    dense_second = 1;
    dense_write(2, 0, 10, 1);
    dense_gen = ostore_flush_begin(&st);
    check(dense_gen != 0, "the dense objects flushed");
    ostore_flush_write(&st);
    (void)ostore_flush_end(&st);
    crash_tests(dense_view);
    journal_reset();
    check(ostore_open(&st, &dmain, DEV_PAGES) == 0, "the dense objects open");
    check(ostore_verify(&st, reach, 1) == 0, "the dense objects verify");
    dense_check(&st);
    uint64_t dense_pages = 0;
    for (uint64_t p = 0; p < DEV_PAGES; p++) {
        dense_pages += reach[p].kind == OSTORE_AT_NODE && reach[p].level == 2;
    }
    check(dense_pages >= 4 * 6, "the level-2 nodes dense, six pages a copy");
    /* Every page of every copy once, by a bit or by random bytes, and each
     * copy once more by a child's place, its first or its second. */
    uint64_t p = 0;
    for (uint64_t t = 0; t < dense_pages; t++, p++) {
        while (reach[p].kind != OSTORE_AT_NODE || reach[p].level != 2) {
            p++;
        }
        for (uint32_t way = 0; way < (thing_start(reach, p) == p ? 2u : 1u); way++) {
            uint64_t at = p;
            memcpy(broken, dmain.mem + p * PAGE, PAGE);
            if (way == 1) {
                at = place_flip(p, 3);
            } else if (below(2)) {
                broken[below(PAGE)] ^= (uint8_t)(1u << below(8));
            } else {
                for (uint32_t i = 0; i < PAGE; i++) {
                    broken[i] = (uint8_t)rnd();
                }
            }
            break_open(at, 0);
            dense_check(&vst);
            break_done();
        }
    }
    for (uint64_t q = 0; q < DEV_PAGES; q++) {
        if (reach[q].kind == OSTORE_AT_NODE && reach[q].level == 2 && thing_start(reach, q) == q) {
            for (uint32_t way = 0; way < 4; way++) {
                dense_place2(q, way);
            }
        }
    }
}

/* A dense node copy at start with a stored child's second place broken
 * so that ptr_ok refuses the copy, each way by one of its checks of a
 * second place: 0, a page of the free-space area at the device's end, in
 * use, in another extent and given the child's bytes, which only the range
 * of places refuses; 1, a free page in another extent given the child's
 * bytes, which only in_use refuses; 2, the first place itself, which only
 * the rule that a node's copies lie in two extents refuses; 3, its own
 * page as a block written whole, which the form refuses: without it,
 * node_resolve would read a whole block of 512 pages at that place to
 * judge the copy, which here runs past the device and ends the run, so
 * the form is what keeps every read at a second place to the size of the
 * first's. Survived and reported, every block read. */
static void dense_place2(uint64_t start, uint32_t way) {
    const uint8_t* node = dmain.mem + start * PAGE;
    uint32_t       i = 0;
    while (i < BLOCK && memcmp(node + (uint64_t)i * HASH, zero_hash[1], HASH) == 0) {
        i++;
    }
    check(i < BLOCK, "a stored child of a dense node");
    uint64_t off = (uint64_t)BLOCK * HASH + (uint64_t)BLOCK * 8 + 8 * (uint64_t)i;
    uint64_t first = 0;
    uint64_t second = 0;
    memcpy(&first, node + off - (uint64_t)BLOCK * 8, 8);
    memcpy(&second, node + off, 8);
    check(second >> 60 == OSTORE_FORM_SPARSE1, "a level-1 node of one page under the dense node");
    uint64_t page = start + off / PAGE;
    memcpy(broken, dmain.mem + page * PAGE, PAGE);
    if (way == 2) {
        second = first;
    } else if (way == 3) {
        second = (second & OSTORE_PLACE_PAGE) | (uint64_t)OSTORE_FORM_WHOLE << 60;
    } else {
        /* way 0 a page of the free-space area's second copy, at the end,
         * in use and outside what places name; way 1 a free page */
        uint64_t e = (first & OSTORE_PLACE_PAGE) / BLOCK;
        uint32_t kind = way == 0 ? OSTORE_AT_FIXED : 0;
        uint64_t q = DEV_PAGES;
        for (uint64_t x = DEV_PAGES / 2; x < DEV_PAGES && q == DEV_PAGES; x++) {
            if (reach[x].kind == kind && x / BLOCK != e) {
                q = x;
            }
        }
        for (uint64_t x = 1; x < DEV_PAGES && q == DEV_PAGES && way == 1; x++) {
            if (reach[x].kind == 0 && x / BLOCK != e) {
                q = x;
            }
        }
        check(q != DEV_PAGES, "a page in another extent to move a place to");
        memcpy(broken2, dmain.mem + (second & OSTORE_PLACE_PAGE) * PAGE, PAGE);
        extra_page = q;
        second = (second & ~OSTORE_PLACE_PAGE) | q;
    }
    memcpy(broken + off % PAGE, &second, 8);
    break_open(page, 0);
    dense_check(&vst);
    break_done();
}

/* Objects of every height, written at their far ends; a grow of one
 * holding data from one page to the largest size, its clone keeping what
 * it had; the refusals of arguments; an open of zeros and of garbage. */
static void limits(void) {
    fresh(105);
    phase = "limits";
    uint64_t id[2] = { 9, 9 };
    check(ostore_create(&st, id, 0, 0) == OSTORE_E_INVALID, "a size of 0 refused");
    check(ostore_create(&st, id, OSTORE_SIZE_MAX + 1, 0) == OSTORE_E_INVALID, "too large refused");
    check(ostore_create(&st, id, 1, 8) == OSTORE_E_INVALID, "a flag of no meaning refused");
    check(ostore_find(&st, id) == OSTORE_E_NOTFOUND, "an id not there");
    check(m_create(5, 0) == 2, "an object of five pages");
    check(ostore_grow(&st, 2, 0) == OSTORE_E_INVALID, "a grow of 0 refused");
    check(ostore_block_read(&st, 2, 1, readbuf, &nodes[0]) == OSTORE_E_INVALID, "a block past");
    check(ostore_block_read(&st, 2, 0, readbuf, &nodes[0]) == 0, "block 0");
    memset(srcbuf, 0, BLOCK_BYTES);
    srcbuf[7 * PAGE] = 1;
    check(ostore_tx_begin(&st, 1) == 0, "a begin");
    check(ostore_tx_write(&st, 2, 0, srcbuf, &nodes[0]) == OSTORE_E_INVALID, "a page past refused");
    (void)ostore_tx_end(&st);
    check(m_create(OSTORE_SIZE_MAX, 0) == 3, "an object of the largest size");
    static const uint64_t far[3] = { 0, 1ull << 18, (1ull << 27) - 1 };
    for (uint32_t p = 0; p < 3; p++) {
        picks[p].obj = 1;
        picks[p].slot = slot_at(&live.o[1], far[p]);
        mutate(&live.o[1], &live.o[1].b[picks[p].slot], picks[p].seed);
        picks[p].seed[p] = rnd() | 1;
    }
    m_commit(3);
    check(m_create(1, 0) == 4, "an object of one page");
    picks[0].obj = 2;
    picks[0].slot = slot_at(&live.o[2], 0);
    memset(picks[0].seed, 0, sizeof picks[0].seed);
    picks[0].seed[0] = rnd() | 1;
    m_commit(1);
    check(m_clone(2) == 5, "its clone");
    check(
        ostore_grow(&st, 4, OSTORE_SIZE_MAX - 1) == (int64_t)OSTORE_SIZE_MAX, "grown to the most");
    live.o[2].size = OSTORE_SIZE_MAX;
    picks[0].seed[0] = rnd() | 1;
    m_commit(1);
    op_flush(0);
    op_reopen();
    memset(dmain.mem, 0, 8 * PAGE);
    memset(dmain.mem + (uint64_t)(DEV_PAGES - 2) * PAGE, 0, 2 * PAGE);
    check(ostore_open(&vst, &dmain, DEV_PAGES) == OSTORE_E_EMPTY, "a device of zeros is empty");
    memset(dmain.mem, 0x5a, PAGE);
    reports_allowed = 1;
    check(ostore_open(&vst, &dmain, DEV_PAGES) == OSTORE_E_CORRUPT, "garbage refused");
    reports_allowed = 0;
}

int main(void) {
    dmain.mem = calloc(DEV_PAGES, PAGE);
    j_old = malloc((uint64_t)JOURNAL_MAX * PAGE);
    srcbuf = malloc(BLOCK_BYTES);
    readbuf = malloc(BLOCK_BYTES);
    check(dmain.mem != NULL && j_old != NULL && srcbuf != NULL && readbuf != NULL, "the buffers");
    zero_hashes();
    if (getenv("OSTORE_DEBUG_PAGE") != NULL) {
        debug_page = strtoull(getenv("OSTORE_DEBUG_PAGE"), NULL, 10);
    }
    for (uint64_t seed = 1; seed <= SEEDS; seed++) {
        run_seed(seed);
    }
    fill();
    records();
    index_grow();
    bucket();
    family();
    dense();
    limits();
    printf(
        "ostoretest: %d seeds, %" PRIu64 " operations, %" PRIu64 " commits (%" PRIu64
        " refused for room), %" PRIu64 " flushes, %" PRIu64 " cuts (%" PRIu64
        " losing writes since a sync), %" PRIu64 " pages broken, %" PRIu64 " opens again: ok\n",
        SEEDS,
        stat_ops,
        stat_commits,
        stat_full,
        stat_flushes,
        stat_cuts,
        stat_drops,
        stat_breaks,
        stat_reopens);
    free(dmain.mem);
    free(j_old);
    free(srcbuf);
    free(readbuf);
    return 0;
}
