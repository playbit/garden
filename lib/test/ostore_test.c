/* lib/test/ostore_test.c: the object store's model test (lib/ostore.h),
 * built with the host clang under ASan and UBSan and run by the Makefile
 * on every build. A buffer of 256 MiB is the device; the model is each
 * object's size, flags, family, owner, whether it is new or being deleted
 * and whether the embedder holds it, and the seeds of the pages of a few
 * of its blocks, from which an object's hash follows. Random operations
 * from a seed go to both and must agree, steps of the walk among them; an
 * object the walk may have reached is held to nothing until the walk has
 * run out, and then to being gone. Every write to the device between two
 * flushes is journaled with what the page held before, so that the device
 * as it was after any one write, the writes since the last sync before it
 * kept or lost at random, can be opened beside the store: it must open to
 * the state of the flush whose superblock it holds, and ostore_verify must
 * find nothing; and every flush finds marked each page of objects 0 and 1
 * that changed since a flush took it. A page of each kind broken in turn
 * must be survived and reported, and a broken data page fail its block
 * alone; a node broken in both its copies must fail the blocks under it
 * by name. A node of object 0 or 1 forged well formed in every way but one
 * must be refused. The refusals and the limits come after, and deleting's
 * own cases last. */
#include "lib/ostore_private.h"

#include <inttypes.h>
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

#include "lib/sha256.h"

#define PAGE          OSTORE_PAGE_SIZE
#define BLOCK         OSTORE_BLOCK_PAGES
#define BLOCK_BYTES   ((uint64_t)BLOCK * PAGE)
#define HASH          OSTORE_HASH_SIZE
#define SB_HASH       176               /* superblock hash on disk */
#define SMALL_PAGES   OSTORE_DEVICE_MIN /* 256 MiB: the device of all but two phases */
#define BIG_PAGES     (1u << 23)        /* 32 GiB: a seed past what 16 GiB of tables held */
#define SEEDS         8
#define OPS           250 /* per seed */
#define MODEL_OBJECTS 24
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

#define M_GONE 0 /* no object: the slot is free */
#define M_LIVE 1
#define M_NEW  2 /* made and not yet born */
#define M_DEL  3 /* being deleted */

struct mobj {
    uint64_t      id[2];
    uint64_t      size;
    uint64_t      flags;
    uint64_t      rec;    /* its record */
    uint32_t      state;  /* M_* */
    uint32_t      held;   /* the embedder holds it: what ostore_host_held says */
    int32_t       owner;  /* its owner's slot, -1 for none */
    uint32_t      family; /* a number its relatives share */
    uint32_t      nb;
    struct mblock b[MODEL_BLOCKS];
};

struct model {
    uint32_t    n; /* the slots used so far: o[k] is an object unless it is gone */
    uint32_t    families;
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

static struct ostore        st;  /* the store under test */
static struct ostore        vst; /* a view of its device, opened beside it */
static struct device        dmain;
static struct device        dview = { NULL, 1 };
static uint32_t             oversized_reads;
static unsigned             plan_reads, bad_read;
static struct model         live;                    /* what the store holds now */
static struct model         durable;                 /* as of the last flush ended */
static struct model         flushing;                /* as of the flush in flight's begin */
static uint64_t             dev_pages = SMALL_PAGES; /* the device of the phase running */
static struct ostore_reach* reach;                   /* each BIG_PAGES entries, from main */
static struct ostore_reach* vreach;
static uint8_t              zero_hash[OSTORE_LEVELS + 1][HASH];
static uint8_t*             srcbuf;
static uint8_t*             readbuf;
static struct ostore_block  nodes[TX_MAX];
static struct pick          picks[TX_MAX];

/* The journal of the writes since the last flush ended. */
static uint64_t j_page[JOURNAL_MAX];
static uint8_t* j_old; /* what each page held before the write */
static uint32_t j_n;
static int      j_over;
static uint32_t j_sync[SYNCS_MAX]; /* the writes before each sync */
static uint32_t j_nsync;
static int      journaling;

/* A view: the pages that differ from the device's. */
static const uint8_t** over; /* BIG_PAGES entries, as first_of and last_kept */
static uint32_t        over_list[JOURNAL_MAX + 1];
static uint32_t        over_n;
static int32_t*        first_of;
static int32_t*        last_kept;
static int32_t         next_same[JOURNAL_MAX];
static uint8_t         broken[PAGE];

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
static uint64_t    stat_grows;
static uint64_t    stat_deletes;
static uint64_t    stat_steps;
static uint64_t    stat_freed;

static int (*held_other)(uint64_t rec); /* a phase without the model says what is held */
static int m_by_rec(const struct model* m, uint64_t rec);

/* What a phase without the model holds, by record. */
static uint8_t held_set[16384];

static int held_by_set(uint64_t rec) {
    return rec < sizeof held_set && held_set[rec];
}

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
    if (dev == NULL) {
        check(
            ++oversized_reads <= 21 && pages == 2,
            "a blank device's open reads its front and the end of each volume it holds");
        memset(buf, 0, 2 * PAGE);
        return;
    }
    const struct device* d = dev;
    check(page + pages <= dev_pages, "a read past the device");
    if (!d->view)
        plan_reads++;
    if (!d->view && bad_read && plan_reads >= bad_read) {
        memset(buf, 0xa5, pages * PAGE);
        return;
    }
    for (uint64_t i = 0; i < pages; i++) {
        uint64_t       p = page + i;
        const uint8_t* src = d->view && over[p] != NULL ? over[p] : dmain.mem + p * PAGE;
        memcpy((uint8_t*)buf + i * PAGE, src, PAGE);
    }
}

void ostore_host_write(void* dev, uint64_t page, const void* buf, uint64_t pages) {
    const struct device* d = dev;
    check(!d->view, "a view written: open and verify write nothing");
    check(page + pages <= dev_pages, "a write past the device");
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

void ostore_host_unlinked(void* dev, uint64_t rec, uint64_t old_flags) {
    (void)old_flags;
    (void)dev;
    (void)rec;
}

int ostore_host_held(void* dev, uint64_t rec) {
    const struct device* d = dev;
    check(!d->view, "a view asked what is held: nothing steps it");
    if (held_other != NULL) {
        return held_other(rec);
    }
    int k = m_by_rec(&live, rec);
    check(k >= 0, "the walk asks of a record the model has");
    return (int)live.o[k].held;
}

static const char* expected_failure;
static jmp_buf     failure_return;

const uint64_t ostore_host_record_size = 0;

void* ostore_host_reserve(void* old, uint64_t old_size, uint64_t size) {
    void* p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    if (p == MAP_FAILED)
        return NULL;
    if (old && munmap(old, old_size))
        abort();
    return p;
}

static int refuse_growth;

int ostore_host_room(uint64_t bytes) {
    return !bytes || !refuse_growth;
}

void ostore_host_back(void* at, uint64_t bytes) {
    (void)at;
    (void)bytes;
}

_Noreturn void ostore_host_fail(void* dev, const char* what) {
    (void)dev;
    if (expected_failure && strcmp(what, expected_failure) == 0)
        longjmp(failure_return, 1);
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

static int m_by_rec(const struct model* m, uint64_t rec) {
    for (uint32_t k = 0; k < m->n; k++) {
        if (m->o[k].state != M_GONE && m->o[k].rec == rec) {
            return (int)k;
        }
    }
    return -1;
}

/* Whether the walk marks object k as being deleted, now or once it comes
 * to it: it is being deleted, new and not held, or owned by one that the
 * walk marks and that is not held, which then sheds what it owns. */
static int doomed(const struct model* m, uint32_t k) {
    const struct mobj* o = &m->o[k];
    if (o->state == M_DEL || (o->state == M_NEW && !o->held)) {
        return 1;
    }
    return o->owner >= 0 && !m->o[o->owner].held && doomed(m, (uint32_t)o->owner);
}

/* Whether the walk may have let go of object k, in part or all of it:
 * nothing holds the walk off it. Its record is held to nothing. */
static int maybe_gone(const struct model* m, uint32_t k) {
    return !m->o[k].held && doomed(m, k);
}

/* Whether the walk may have marked object k and may not have: its record
 * is in use and its pages whole, held as it is, and no more is known. */
static int limbo(const struct model* m, uint32_t k) {
    return doomed(m, k) && !(m->o[k].state == M_DEL && m->o[k].held);
}

/* Whether object k can be read and written by its record. */
static int usable(const struct model* m, uint32_t k) {
    return m->o[k].state != M_GONE && !maybe_gone(m, k);
}

/* The members of a family: those the walk cannot have freed, or all. */
static uint32_t family_count(const struct model* m, uint32_t family, int all) {
    uint32_t n = 0;
    for (uint32_t k = 0; k < m->n; k++) {
        n += m->o[k].state != M_GONE && m->o[k].family == family && (all || !maybe_gone(m, k));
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

/* The store against a model: every object the walk cannot have reached by
 * its record, its hash and its family, and unless the walk may have marked
 * it, by its id, its state and its owner; with read, every block the
 * model holds read back. The records in use are the model's objects, less
 * at the most those the walk may have freed. */
static void compare(struct ostore* s, const struct model* m, int read) {
    uint32_t sure = 0;
    uint32_t all = 0;
    for (uint32_t k = 0; k < m->n; k++) {
        const struct mobj* o = &m->o[k];
        if (o->state == M_GONE) {
            continue;
        }
        all++;
        if (maybe_gone(m, k)) {
            continue;
        }
        sure++;
        uint64_t                    rec = o->rec;
        const struct ostore_record* r = ostore_record(s, rec);
        uint8_t                     top[HASH];
        check(
            r != NULL && r->id[0] == o->id[0] && r->id[1] == o->id[1],
            "an object's record is in use");
        check(
            r->size == o->size && (r->flags & OSTORE_REC_SYNCED) == o->flags
                && r->height == height_for(o->size),
            "an object's record is the model's");
        model_top(o, top);
        check(memcmp(top, r->top.hash, HASH) == 0, "an object's hash is the model's");
        if (!limbo(m, k)) {
            int del = o->state == M_DEL;
            check(
                ((r->flags & OSTORE_REC_DELETING) != 0) == del
                    && ((r->flags & OSTORE_REC_NEW) != 0) == (o->state == M_NEW),
                "an object is new or being deleted as the model says");
            check(
                ostore_find(s, o->id) == (del ? OSTORE_E_NOTFOUND : (int64_t)rec),
                "an object found by its id until it is deleted");
            check(
                r->owner == (o->owner >= 0 ? m->o[o->owner].rec : 0),
                "an object's owner is the model's");
        }
        uint32_t ring = 1;
        for (uint64_t q = r->relative; q != 0 && q != rec && ring <= OSTORE_FAMILY_MAX; ring++) {
            int j = m_by_rec(m, q);
            check(j >= 0 && m->o[j].family == o->family, "a relative in its family");
            q = ostore_record(s, q)->relative;
        }
        check(
            ring >= family_count(m, o->family, 0) && ring <= family_count(m, o->family, 1),
            "a family's ring is the model's");
        if (read) {
            compare_blocks(s, o, rec);
        }
    }
    struct ostore_stats now;
    ostore_stats(s, &now);
    check(now.objects >= sure && now.objects <= all, "the records in use are the model's objects");
}

/* ---- Crashes ---------------------------------------------------------- */

static void view_clear(void) {
    for (uint32_t i = 0; i < over_n; i++) {
        over[over_list[i]] = NULL;
    }
    over_n = 0;
}

/* A page of the superblocks of the volume whose flush the journal holds:
 * a front copy, or one at its end. */
static int is_super(uint64_t p) {
    return p <= 1 || (p >= st.pages - 2 && p < st.pages);
}

/* A superblock write that, kept, has a cut open at the state its flush
 * wrote: a front copy's, and an end copy's but for a flush that grew the
 * volume, whose new end no front names until one of them is written
 * (lib/ostore.c, ostore_flush_write). */
static int super_kept(uint64_t p) {
    return p <= 1 || (!st.fl_both && is_super(p));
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
            sb |= super_kept(j_page[j]);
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
 * are as the last window left them, and were read then. A page past the
 * cut's volume, which a flush that grew it wrote, it does not reach. */
static void window_pages(const struct model* m) {
    for (uint32_t i = 0; i < over_n; i++) {
        uint64_t                   p = over_list[i];
        const struct ostore_reach* r = &vreach[p];
        if (p >= vst.pages || r->kind != OSTORE_AT_PAGE) {
            continue;
        }
        int j = m_by_rec(m, r->record);
        check(j >= 0, "a page reached from an object");
        const struct mobj* o = &m->o[j];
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
    check(ostore_open(&vst, &dview, dev_pages) == 0, "the device cut off after a write opens");
    check(vst.flushed == m->gen, "the cut opens at the generation of its superblock");
    check(ostore_verify(&vst, vreach, 0) == 0, "the device cut off after a write verifies");
    compare(&vst, m, 0);
    window_pages(m);
    view_clear();
    stat_cuts++;
    stat_drops += drops;
}

/* Cuts of this window's journal: after its last write, just before the
 * superblock's first copy and just after it, the same for its first
 * front copy, which a flush that grew the volume writes after its end's
 * copies, and at random, with the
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
    uint32_t front = j_n;
    for (uint32_t j = j_n; j-- > 0;) {
        sb = is_super(j_page[j]) ? j : sb;
        front = j_page[j] <= 1 ? j : front;
    }
    uint32_t cut[5] = {
        j_n, sb, sb + 1 < j_n ? sb + 1 : j_n, front, front + 1 < j_n ? front + 1 : j_n
    };
    for (uint32_t c = 0; c < 5; c++) {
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

/* Object k of the model gone: the walk freed its record, which it does
 * after it marked what the object owned. */
static void m_gone(uint32_t k) {
    for (uint32_t c = 0; c < live.n; c++) {
        if (live.o[c].state != M_GONE && live.o[c].owner == (int32_t)k) {
            live.o[c].state = M_DEL;
            live.o[c].owner = -1;
        }
    }
    live.o[k].state = M_GONE;
    stat_freed++;
}

/* A slot for one more object, or MODEL_OBJECTS. */
static uint32_t m_slot(void) {
    uint32_t k = 0;
    while (k < live.n && live.o[k].state != M_GONE) {
        k++;
    }
    return k;
}

/* A record a create or a clone returned: one the model has as an object's
 * that the walk may have freed says that it did. */
static void m_record(int64_t rec) {
    check(rec >= 2, "a record made");
    int j = m_by_rec(&live, (uint64_t)rec);
    if (j >= 0) {
        check(maybe_gone(&live, (uint32_t)j), "a record given out that an object has");
        m_gone((uint32_t)j);
    }
}

/* An object made under owner, a slot or -1 for none, new with fresh, and
 * held by its maker: its record, or -1 when the model has no slot. */
static int64_t m_make(uint64_t size, uint64_t flags, int32_t owner, int fresh) {
    if (m_slot() == MODEL_OBJECTS) {
        return -1;
    }
    uint64_t id[2] = { rnd() | 1, rnd() };
    int64_t  rec = ostore_create(
        &st, id, size, flags | (fresh ? OSTORE_REC_NEW : 0), owner >= 0 ? live.o[owner].rec : 0);
    m_record(rec);
    uint32_t     k = m_slot();
    struct mobj* o = &live.o[k];
    memset(o, 0, sizeof *o);
    o->id[0] = id[0];
    o->id[1] = id[1];
    o->size = size;
    o->flags = flags;
    o->rec = (uint64_t)rec;
    o->state = fresh ? M_NEW : M_LIVE;
    o->held = 1;
    o->owner = owner;
    o->family = ++live.families;
    live.n += k == live.n;
    return rec;
}

static int64_t m_create(uint64_t size, uint64_t flags) {
    return m_make(size, flags, -1, 0);
}

/* A clone of object k, which has no owner, is not new and is held: its
 * record, or -1 when its family is full. */
static int64_t m_clone(uint32_t k) {
    struct mobj* o = &live.o[k];
    uint64_t     id[2] = { rnd() | 1, rnd() };
    int64_t      c = ostore_clone(&st, o->rec, id, 0);
    if (c == OSTORE_E_FULL) {
        check(
            family_count(&live, o->family, 1) >= OSTORE_FAMILY_MAX,
            "a clone refused short of the family's limit");
        return -1;
    }
    check(family_count(&live, o->family, 0) < OSTORE_FAMILY_MAX, "a clone past the family's limit");
    m_record(c);
    uint32_t to = m_slot();
    check(to < MODEL_OBJECTS, "a slot for a clone");
    struct mobj* n = &live.o[to];
    memcpy(n, o, sizeof *n);
    n->id[0] = id[0];
    n->id[1] = id[1];
    n->rec = (uint64_t)c;
    n->state = M_LIVE;
    n->held = 1;
    n->owner = -1;
    live.n += to == live.n;
    return c;
}

/* A random object of the model of one kind, its slot, or -1 for none. */
#define P_USABLE 0 /* read and written by its record */
#define P_SURE   1 /* found by its id: not being deleted and not on the walk's way */
#define P_HELD   2
#define P_BORN   3 /* new, held and sure: to be born */
#define P_DYING  4 /* being deleted and held */
#define P_LOOSE  5 /* sure and not held: to be opened again */
static int m_pick(uint32_t what) {
    uint32_t c[MODEL_OBJECTS];
    uint32_t n = 0;
    for (uint32_t k = 0; k < live.n; k++) {
        const struct mobj* o = &live.o[k];
        if (o->state == M_GONE) {
            continue;
        }
        int sure = !doomed(&live, k);
        int ok =
            what == P_USABLE ? usable(&live, k)
            : what == P_SURE ? sure
            : what == P_HELD ? (int)o->held
            : what == P_BORN ? o->state == M_NEW && sure
            : what == P_DYING
                ? o->state == M_DEL && o->held
                : sure && !o->held;
        if (ok) {
            c[n++] = k;
        }
    }
    return n == 0 ? -1 : (int)c[below(n)];
}

/* Test writers keep their own leaf and path promises, as a Space does.
 * The simple single-object cases below touch just one upper path. */
struct test_path {
    struct ostore_pair pairs[MODEL_BLOCKS * (OSTORE_LEVELS - 1)];
    uint32_t           count;
};

static int begin_one(uint64_t rec, struct test_path* path, struct ostore_pair* leaves, uint32_t n) {
    path->count = (uint32_t)st.table.rec[rec].height - 1;
    if (!ostore_reserve_work(&st, path->pairs, path->count, OSTORE_OWED(1)))
        return 0;
    for (uint32_t i = 0; i < n; i++) {
        if (!ostore_reserve_work(&st, &leaves[i], 1, OSTORE_RUN_PAGES)) {
            ostore_return_work(&st, leaves, i, i * OSTORE_RUN_PAGES);
            ostore_return_work(&st, path->pairs, path->count, OSTORE_OWED(1));
            return 0;
        }
    }
    ostore_tx_begin(&st);
    ostore_tx_object(&st, rec, path->pairs, path->count);
    return 1;
}

static struct ostore_target resident(struct ostore_pair* pair) {
    return (struct ostore_target){ .pair = pair };
}

/* The picks committed in one transaction: each block read first, against
 * the model, for its node; then written with its picked seeds. */
static void commit_picks(uint32_t np, int prepare) {
    struct test_path   paths[TX_MAX] = { 0 };
    struct ostore_pair leaves[TX_MAX] = { 0 };
    uint32_t           first = 0;
    for (uint32_t p = 0; p < np; p++) {
        struct mobj*   o = &live.o[picks[p].obj];
        struct mblock* b = &o->b[picks[p].slot];
        check(
            ostore_block_read(&st, o->rec, b->block, readbuf, &nodes[p]) == 0,
            "a block read before its write");
        check(memcmp(nodes[p].hash, b->hash, sizeof b->hash) == 0, "a block as the model has it");

        /* Admit each pick against the ancestors it adds to this object. */
        if (!p || picks[p - 1].obj != picks[p].obj)
            first = p;
        struct test_path* path = &paths[first];
        uint32_t          add = 0;
        for (uint32_t l = 1; l < st.table.rec[o->rec].height; l++) {
            if (p != first && !((b->block ^ o->b[picks[p - 1].slot].block) >> (9 * l)))
                break;
            add++;
        }
        check(path->count + add <= MODEL_BLOCKS * (OSTORE_LEVELS - 1), "model paths fit");
        if (!ostore_reserve_work(
                &st, path->pairs + path->count, add, p == first ? OSTORE_OWED(1) : 0))
            goto full;
        path->count += add;
        uint32_t i = 0;
        while (i < BLOCK && picks[p].seed[i] == 0)
            i++;
        /* Exercise both discard and writing a resident frame of zeros. */
        if ((i == BLOCK && !below(2)) || ostore_reserve_work(&st, &leaves[p], 1, OSTORE_RUN_PAGES))
            continue;
        if (p == first)
            ostore_return_work(&st, path->pairs, path->count, OSTORE_OWED(1));
    full:
        for (uint32_t j = 0; j < p; j++) {
            if (!j || picks[j - 1].obj != picks[j].obj)
                ostore_return_work(&st, paths[j].pairs, paths[j].count, OSTORE_OWED(1));
            if (leaves[j].page[0])
                ostore_return_work(&st, &leaves[j], 1, OSTORE_RUN_PAGES);
        }
        stat_full++;
        return;
    }
    struct ostore_plan    plan;
    struct ostore_private work[TX_MAX] = { 0 };
    if (prepare)
        ostore_plan_begin(&st, &plan);
    else
        ostore_tx_begin(&st);
    for (uint32_t p = 0; p < np; p++) {
        struct mobj*   o = &live.o[picks[p].obj];
        struct mblock* b = &o->b[picks[p].slot];
        if (!p || picks[p - 1].obj != picks[p].obj)
            ostore_tx_object(&st, o->rec, paths[p].pairs, paths[p].count);
        if (!leaves[p].page[0]) {
            check(!ostore_tx_discard(&st, o->rec, b->block), "a discard");
            block_set(b, picks[p].seed);
            continue;
        }
        /* Half the writes say which pages may have changed, the pages that
         * did and a few more, as Bedrock's diff against a shadow does; a page
         * of zeros before and after without its bit is garbage in src,
         * which the core must not read. */
        uint64_t chg[BLOCK / 64];
        int      say = below(2) == 0;
        memset(chg, 0, sizeof chg);
        for (uint32_t i = 0; i < BLOCK; i++) {
            if (picks[p].seed[i] != b->seed[i] || below(16) == 0) {
                chg[i / 64] |= 1ull << (i % 64);
            }
            int unread = say && (chg[i / 64] >> (i % 64) & 1) == 0 && picks[p].seed[i] == 0;
            if (unread) {
                memset(srcbuf + (uint64_t)i * PAGE, 0xa5, PAGE);
            } else {
                page_fill(srcbuf + (uint64_t)i * PAGE, picks[p].seed[i]);
            }
        }
        /* Exercise fresh encodes and both types of spill in one plan. */
        struct ostore_target target = { .pair = &leaves[p] };
        if (prepare) {
            target.work = &work[p];
            target.mode = p % 3 == 2 ? OSTORE_SPILL : OSTORE_RETAIN;
        }
        check(
            ostore_stage(&st, o->rec, b->block, srcbuf, say ? chg : NULL, &nodes[p], target) == 0,
            "a write");
        if (prepare) {
            if (p % 3)
                check(!ostore_reload(&st, &work[p], NULL, &st.scratch), "verify spill");
            check(!ostore_tx_adopt(&st, b->block, &work[p], p % 3 ? NULL : &nodes[p]), "install");
        }
        block_set(b, picks[p].seed);
        check(memcmp(nodes[p].hash, b->hash, sizeof b->hash) == 0, "the node a write leaves");
    }
    if (prepare) {
        check(!ostore_decide(&st, 1, 0), "publish the prepared picks");
        for (uint32_t i = 0; !ostore_plan_step(&st); i++)
            check(i <= st.bitmap_pages + np * OSTORE_LEVELS, "publication completes");
        for (uint32_t i = 0; i < np; i++)
            if (work[i].rec)
                ostore_consumed(&st, &work[i]);
    } else {
        check(ostore_tx_end(&st) > 0, "direct publication");
    }
    int64_t g = (int64_t)st.generation;
    check(g >= (int64_t)live.gen, "a transaction's generation");
    live.gen = (uint64_t)g;
    stat_commits++;
}

static void m_commit(uint32_t np) {
    commit_picks(np, 0);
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
    int      sure = m_pick(P_SURE);
    int      dying = m_pick(P_DYING);
    if (sure >= 0 && below(10) == 0) {
        check(
            ostore_create(&st, live.o[sure].id, 1, 0, 0) == OSTORE_E_EXISTS,
            "a create of an id in use refused");
        return;
    }
    if (dying >= 0 && below(10) == 0) {
        uint64_t id[2] = { rnd() | 1, rnd() };
        check(
            ostore_create(&st, id, 1, 0, live.o[dying].rec) == OSTORE_E_INVALID,
            "a create under an owner being deleted refused");
        return;
    }
    /* Half under an owner, a third new: held by its maker either way. */
    (void)m_make(
        size, below(2) ? OSTORE_REC_SYNCED : 0, below(2) ? m_pick(P_SURE) : -1, below(3) == 0);
}

static void op_clone(void) {
    int k = m_pick(P_USABLE);
    if (k >= 0 && m_slot() < MODEL_OBJECTS) {
        (void)m_clone((uint32_t)k);
    }
}

/* A new object born; one that is not new refused. */
static void op_born(void) {
    int k = m_pick(P_BORN);
    int sure = m_pick(P_SURE);
    if (sure >= 0 && live.o[sure].state == M_LIVE) {
        check(
            ostore_born(&st, live.o[sure].rec) == OSTORE_E_INVALID, "a birth of one born refused");
    }
    if (k >= 0) {
        check(ostore_born(&st, live.o[k].rec) == 0, "a birth");
        live.o[k].state = M_LIVE;
    }
}

/* An object deleted, held or not: found by no id from now, and whole
 * while it is held. One being deleted already is refused. */
static void op_delete(void) {
    int k = m_pick(P_SURE);
    int dying = m_pick(P_DYING);
    if (dying >= 0) {
        check(
            ostore_delete(&st, live.o[dying].rec) == OSTORE_E_INVALID,
            "a delete of one being deleted refused");
    }
    if (k < 0) {
        return;
    }
    struct mobj* o = &live.o[k];
    int64_t      e = ostore_delete(&st, o->rec);
    if (e == OSTORE_E_FULL) { /* the floor: a flush's end makes the room */
        check(
            st.free_pages < OSTORE_FLOOR + st.owed + OSTORE_OWED_DELETE,
            "a delete refused with room above the floor");
        stat_full++;
        return;
    }
    check(e == 0 && ostore_find(&st, o->id) == OSTORE_E_NOTFOUND, "a delete");
    o->state = M_DEL;
    o->owner = -1;
    stat_deletes++;
}

/* The embedder lets go of an object it holds, or opens one again by its
 * id: one found, which a new one the walk has not come to yet still is. */
static void op_hold(int drop) {
    int k = m_pick(drop ? P_HELD : P_LOOSE);
    if (drop && k >= 0) {
        live.o[k].held = 0;
        return;
    }
    for (uint32_t j = 0; j < live.n && below(2); j++) {
        struct mobj* o = &live.o[j];
        if (o->state == M_NEW && !o->held && ostore_find(&st, o->id) == (int64_t)o->rec) {
            check(
                (ostore_record(&st, o->rec)->flags & OSTORE_REC_NEW) != 0,
                "a new object found by its id is new still");
            o->held = 1;
            return;
        }
    }
    if (k >= 0) {
        live.o[k].held = 1;
    }
}

static uint64_t walk_left(void);

/* One step of the walk, and what it says: 1, 0 or full, and full only
 * with a record to do something to and no room above the floor for what
 * a step may mark. Whatever it did, the next flush's pages stay free
 * above the floor. */
static int step(void) {
    int did = ostore_step(&st);
    check(did == 1 || did == 0 || did == OSTORE_E_FULL, "a step says what it did");
    check(
        did != OSTORE_E_FULL || st.free_pages < OSTORE_FLOOR + st.owed + OSTORE_OWED_STEP,
        "a step says full only with no room above the floor");
    check(did != OSTORE_E_FULL || walk_left() > 0, "a step says full only at a record to act on");
    check(
        st.owed == 0 || st.free_pages >= OSTORE_FLOOR + st.owed,
        "a step leaves what the flush is owed above the floor");
    stat_steps += did == 1;
    return did;
}

static void op_step(uint32_t n) {
    for (uint32_t t = 0; t < n; t++) {
        (void)step();
    }
}

static void op_grow(void) {
    int pick = m_pick(P_USABLE);
    if (pick < 0) {
        return;
    }
    uint32_t     k = (uint32_t)pick;
    struct mobj* o = &live.o[k];
    uint64_t     add = below(3) == 0 ? (1ull << (9 * (1 + below(3)))) : 1 + below(1000);
    if (below(20) == 0) {
        add = OSTORE_SIZE_MAX - o->size + 1;
    }
    int64_t e = ostore_grow(&st, o->rec, add);
    if (add > OSTORE_SIZE_MAX - o->size) {
        check(e == OSTORE_E_FULL, "a grow past the largest size refused");
        return;
    }
    check(e == (int64_t)(o->size + add), "a grow");
    o->size += add;
}

static void op_commit(void) {
    uint32_t np = 0;
    uint32_t objs = 1 + (uint32_t)below(3);
    for (uint32_t a = 0; a < objs; a++) {
        int pick = m_pick(P_USABLE);
        if (pick < 0) {
            return;
        }
        uint32_t k = (uint32_t)pick;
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
        /* Odd seeds prepare roots. Seed seven spans more path pairs in
         * one object than fit in a single reservation. */
        commit_picks(np, (int)(seed_now & 1));
    }
}

static void op_read(void) {
    int pick = m_pick(P_USABLE);
    if (pick < 0) {
        return;
    }
    struct mobj* o = &live.o[pick];
    if (o->nb > 0 && below(4) != 0) {
        const struct mblock* b = &o->b[below(o->nb)];
        check(ostore_block_read(&st, o->rec, b->block, readbuf, &nodes[0]) == 0, "a read");
        check(memcmp(nodes[0].hash, b->hash, sizeof b->hash) == 0, "a read is the model's");
        /* Its pages that are not zeros by its node alone: those, or every
         * page of a block written whole. */
        uint64_t pages[BLOCK / 64];
        int      all = 1;
        int      over = 0;
        check(ostore_block_pages(&st, o->rec, b->block, pages, NULL) == 0, "a block's pages");
        for (uint32_t i = 0; i < BLOCK; i++) {
            int set = (int)(pages[i / 64] >> (i % 64) & 1);
            all &= set;
            over |= set && b->seed[i] == 0;
            check(set || b->seed[i] == 0, "a block's pages hold its pages");
        }
        check(!over || all, "a block's pages hold no other but a whole block's");
        return;
    }
    uint64_t block = below(blocks_of(o->size));
    for (uint32_t j = 0; j < o->nb; j++) {
        if (o->b[j].block == block) {
            return;
        }
    }
    check(ostore_block_read(&st, o->rec, block, readbuf, &nodes[0]) == 0, "a read of zeros");
    uint64_t pages[BLOCK / 64];
    check(ostore_block_pages(&st, o->rec, block, pages, NULL) == 0, "a block of zeros' pages");
    for (uint32_t w = 0; w < BLOCK / 64; w++) {
        check(pages[w] == 0, "a block of zeros has no page");
    }
    for (uint32_t i = 0; i < BLOCK; i++) {
        check(memcmp(nodes[0].hash[i], zero_hash[0], HASH) == 0, "a block never written is zeros");
    }
    check(
        ostore_block_read(&st, o->rec, blocks_of(o->size), readbuf, &nodes[0]) == OSTORE_E_INVALID,
        "a read past the object refused");
}

static void random_op(int any);

/* What the next flush is owed (lib/ostore.c, "What the next flush owes"),
 * counted again from the marks: two pages for each marked page of objects
 * 0 and 1 and for each node above one, at levels 1 to 3. Into *unwritten
 * the marked pages a flush does not write: those that hash as what the
 * drive has, and those of zeros. And every page not marked is as the
 * last flush that took it left it, its pointer's hash its bytes': a page
 * an operation changed and did not mark is one the flush would not
 * write, and the drive would have the record or the bucket as it was. */
static uint64_t owed_by_marks(uint64_t* unwritten) {
    uint64_t owed = 0;
    *unwritten = 0;
    for (int w = 0; w < 2; w++) {
        uint64_t pages = w ? st.table.rec[1].size : st.table_size;
        uint8_t* seen = calloc(OSTORE_LEVELS + 1, pages);
        check(seen != NULL, "space to count the flush debt");
        for (uint64_t q = 0; q < pages; q++) {
            uint8_t h[HASH];
            sha256(w ? (uint8_t*)&st.table.bucket[q] : (uint8_t*)&st.table.rec[q * 16], PAGE, h);
            int same = memcmp(h, st.table.own[w].ptr[0][q].hash, HASH) == 0;
            if (!st.table.own[w].dirty[q]) {
                check(same, "a page of objects 0 and 1 that changed since its flush is marked");
                continue;
            }
            *unwritten += same || memcmp(h, zero_hash[0], HASH) == 0;
            owed += 2;
            uint64_t i = q;
            for (uint32_t l = 1; l <= OSTORE_LEVELS; l++) {
                i /= l == 1 ? OSTORE_OWN_FAN1 : OSTORE_OWN_FAN;
                owed += seen[l * pages + i] ? 0 : 2;
                seen[l * pages + i] = 1;
            }
        }
        free(seen);
    }
    return owed;
}

/* A flush's begin, every one of the test's, with the count checked from
 * both sides. The core's count, kept as pages are marked, is the marks'
 * counted here. The flush takes no more pages than it, which is why it
 * finds them: an operation was let in only with them free above the
 * reserve. And it takes not much less, so little room is held back for
 * nothing: all of it but 8 pages, two for each node counted above level
 * 1, which a tree of one node does not have, and 4 for each marked page
 * the flush does not write, the page's and those of a level-1 node that
 * then may not be written either. The seeds' flushes take 4 pages of 8
 * after a commit or a grow and 8 of 16 after a create, objects 0 and 1
 * being a page and a node each; the flush of a device filled to what it
 * is owed (room, below) takes 1,274 of 1,278, and the one of every record
 * and bucket the core holds (records) 3,130 of 3,134. An unwritten page
 * is a bucket of a split that moved none of its ids, or all of them. */
static uint64_t flush_begin(void) {
    uint64_t unwritten = 0;
    uint64_t owed = owed_by_marks(&unwritten);
    uint64_t free = st.free_pages;
    check(st.owed == owed, "what a flush is owed is counted as its marks are");
    check(owed == 0 || free >= OSTORE_FLOOR + owed, "what a flush is owed is free above the floor");
    uint64_t g = ostore_flush_begin(&st);
    uint64_t took = free - st.free_pages;
    check(took <= owed, "a flush takes no more pages than were counted for it");
    check(
        owed <= took + 12 + 4 * unwritten, "a flush takes what was counted but for what it skips");
    check(st.owed == 0, "nothing is owed after a flush's begin");
    return g;
}

/* A flush, with operations between its begin and its end when split: the
 * window's journal cut every way crash_tests takes, then the store
 * checked as the drive holds it when nothing came after the begin. */
static void op_flush(int split) {
    memcpy(&flushing, &live, sizeof live);
    uint64_t g = flush_begin();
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

/* The records on the dying list that a step would do something to: born
 * since, or new or being deleted with nothing holding them. */
static uint64_t walk_left(void) {
    uint64_t n = 0;
    for (uint64_t q = st.dying; q != 0; q = st.table.rec[q].dying) {
        uint64_t f = st.table.rec[q].flags;
        n += (f & (OSTORE_REC_NEW | OSTORE_REC_DELETING)) == 0 || !ostore_host_held(&dmain, q);
    }
    return n;
}

/* A flush from its begin to its end with no cut, for a phase that keeps
 * no model. */
static void flush_now(void) {
    if (flush_begin() != 0) {
        ostore_flush_write(&st);
        (void)ostore_flush_end(&st);
        stat_flushes++;
    }
    journal_reset();
}

/* Steps until the walk can do nothing more: as many in a row as look
 * through the list said so, by the count lib/ostore.h gives, and then
 * every record left on it is held. A step that says full waits for a
 * flush's end: one cut every way with cuts, which needs the model. */
static void walk_out(int cuts) {
    for (uint32_t round = 0; walk_left() > 0; round++) {
        check(round < 100000, "the walk runs out");
        uint64_t idle = 0;
        uint32_t t = 0;
        int      did = 0;
        for (; t < 200000 && did != OSTORE_E_FULL && idle <= st.dying_count / OSTORE_STEP_RECORDS;
             t++)
        {
            did = step();
            idle = did == 1 ? 0 : idle + 1;
        }
        check(t < 200000, "steps that say they did something come to an end");
        if (walk_left() > 0) {
            check(
                did == OSTORE_E_FULL,
                "the walk said nothing was left to do with a record to do something to");
            if (cuts) {
                op_flush(0);
            } else {
                flush_now();
            }
        }
    }
}

/* The walk run out, and the model with it: what the walk could mark it
 * marked, and what nothing held is gone. The store is then the model's
 * exactly: its objects, and on the dying list those that are held. */
static void op_settle(void) {
    phase = "settle";
    walk_out(1);
    uint8_t  marked[MODEL_OBJECTS];
    uint8_t  freed[MODEL_OBJECTS];
    uint32_t objects = 0;
    uint32_t listed = 0;
    for (uint32_t k = 0; k < live.n; k++) {
        marked[k] = live.o[k].state != M_GONE && doomed(&live, k);
        freed[k] = live.o[k].state != M_GONE && maybe_gone(&live, k);
    }
    for (uint32_t k = 0; k < live.n; k++) {
        struct mobj* o = &live.o[k];
        if (freed[k]) {
            o->state = M_GONE;
            stat_freed++;
        } else if (marked[k]) {
            o->state = M_DEL;
            o->owner = -1;
        }
        objects += o->state != M_GONE;
        listed += o->state == M_NEW || o->state == M_DEL;
    }
    struct ostore_stats now;
    ostore_stats(&st, &now);
    check(now.objects == objects, "with the walk run out, the records in use are the model's");
    check(now.dying == listed, "with the walk run out, the dying list is what is held");
    compare(&st, &live, 1);
}

/* The volume doubled where the device holds it, between flushes: the
 * half it adds free at once but for its new end, which is in use, and
 * the old end released, free at the end of the flush that writes the new
 * one and both superblocks (crash_tests, super_kept). A size the device
 * does not hold refused. */
static void op_expand(void) {
    phase = "expand";
    uint64_t pages = st.pages;
    if (2 * pages > st.largest) {
        check(
            ostore_expand(&st, 2 * pages) == OSTORE_E_INVALID, "a volume past the device refused");
        return;
    }
    uint64_t free = st.free_pages;
    uint64_t released = st.next_pages;
    uint64_t end = st.area_end;
    check(ostore_expand(&st, pages) == OSTORE_E_INVALID, "a volume no larger refused");
    check(ostore_expand(&st, 2 * pages) == 0, "a volume grown");
    check(
        st.pages == 2 * pages && st.free_pages == free + st.area_end - pages
            && st.next_pages == released + pages - end && st.both,
        "the half it grew by free but its end, the old end released");
    stat_grows++;
}

/* The store opened again from the device, as after a power cut once the
 * last flush ended: what came after it is gone. */
static void op_reopen(void) {
    phase = "reopen";
    reports_allowed = 0;
    check(ostore_open(&st, &dmain, dev_pages) == 0, "the store opens again");
    memcpy(&live, &durable, sizeof live);
    for (uint32_t k = 0; k < live.n; k++) {
        live.o[k].held = 0; /* nothing holds an object across a power cut */
    }
    check(st.flushed == durable.gen, "the store opens at the last flush's generation");
    check(ostore_verify(&st, reach, 1) == 0, "the store verifies when opened again");
    compare(&st, &live, 1);
    journal_reset();
    stat_reopens++;
}

/* The first page of what holds page p: a node's first page, the page. */
static uint64_t thing_start(const struct ostore_reach* r, uint64_t p) {
    uint64_t q = p;
    for (uint32_t k = 0; k + 1 < OSTORE_NODE_PAGES && q > 0; k++) {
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
 * of the family under what was lost at its position, a data page or with
 * lost a node, may fail, the first that reached it must; every other one
 * is the model's. */
static void reads_after_break(const struct ostore_reach* at, int lost) {
    int      owner = m_by_rec(&live, at->record);
    uint32_t fam = owner >= 0 ? live.o[owner].family : 0;
    for (uint32_t k = 0; k < live.n; k++) {
        const struct mobj* o = &live.o[k];
        for (uint32_t j = 0; j < o->nb && usable(&live, k); j++) {
            const struct mblock* b = &o->b[j];
            int64_t              e = ostore_block_read(&vst, o->rec, b->block, readbuf, &nodes[0]);
            int                  under = at->kind == OSTORE_AT_PAGE
                                           ? b->block == at->pos / BLOCK
                                           : lost && b->block >> (9 * (at->level - 1)) == at->pos;
            int                  may = under && o->family == fam;
            if (e == OSTORE_E_IO) {
                check(may, "a block failed that was not under what was broken");
                continue;
            }
            check(e == 0 && (!may || o->rec != at->record), "the block under what was lost read");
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
 * that moves a child, and what the view gives it: dev_pages for none. */
static uint8_t  broken2[PAGE];
static uint64_t extra_page = SMALL_PAGES;

/* The place of a stored child broken in a copy of the node page p is part
 * of, which the node's hash does not cover and its check does: zeroed, as
 * a child known and not here; for a child that is a page, moved to a free
 * page given the same bytes, as a copy left from before a lost write would
 * name a page freed since; or a bit of its first or second place flipped.
 * how is one of these, in that order, or 3 for any. The node's page that
 * holds the place is returned, its broken bytes in broken, and a page the
 * move wrote in extra_page and broken2. */
static uint64_t place_flip(uint64_t p, uint32_t how) {
    uint64_t                   start = thing_start(reach, p);
    const struct ostore_reach* r = &reach[start];
    uint32_t                   len = 1;
    while (len < OSTORE_NODE_PAGES && start + len < st.pages
           && thing_start(reach, start + len) == start && reach[start + len].kind == OSTORE_AT_NODE)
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
        if (len == OSTORE_NODE_PAGES && below(2)) { /* above level 1: the second place's page */
            off += (uint64_t)BLOCK * 8;
        }
    } else { /* sparse: an entry's places */
        uint32_t es = r->level > 1 ? 64 : r->record >= 2 ? 48 : 56;
        uint32_t n = 0;
        while (n < PAGE / es && !all_zero(node + (uint64_t)n * es, es)) {
            n++;
        }
        found = n > 0;
        off = below(n) * es + 8;
        bytes = es == 48 ? 8 : 16;
    }
    check(found, "a stored child whose place to break");
    uint64_t page = start + off / PAGE;
    uint8_t* at = broken + off % PAGE;
    how = how < 3 ? how : (uint32_t)below(3);
    memcpy(broken, dmain.mem + page * PAGE, PAGE);
    if (bytes == 16 && below(2) && !all_zero(at + 8, 8)) {
        at += 8; /* the second place, where there is one: a whole block's is 0 */
    }
    uint64_t was = 0;
    uint64_t q = dev_pages;
    memcpy(&was, at, 8);
    for (uint32_t t = 0; t < 100000 && how == 1 && r->level == 1 && q == dev_pages; t++) {
        uint64_t x = below(st.pages);
        q = reach[x].kind == 0 && x > 0 ? x : dev_pages;
    }
    if (how == 0) {
        memset(at, 0, 8);
    } else if (q != dev_pages) {
        memcpy(broken2, dmain.mem + (was & OSTORE_PLACE_PAGE) * PAGE, PAGE);
        extra_page = q;
        was = (was & ~OSTORE_PLACE_PAGE) | q;
        memcpy(at, &was, 8);
    } else { /* a bit, within the device or past it */
        at[below(6)] ^= (uint8_t)(1u << below(8));
    }
    return page;
}

/* A page of kind want broken into broken: a bit of it, all of it, or for
 * a node a place it names. Its number, or dev_pages when there is none. */
static uint64_t break_pick(uint32_t want) {
    uint64_t count = 0;
    for (uint64_t p = 0; p < st.pages; p++) {
        count += reach[p].kind == want;
    }
    if (count == 0) {
        return dev_pages;
    }
    uint64_t p = 0;
    for (uint64_t pick = below(count); reach[p].kind != want || pick-- != 0; p++) {}
    uint32_t how = (uint32_t)below(4); /* half a node's breaks are of a place */
    if (want == OSTORE_AT_NODE && how >= 2) {
        return place_flip(p, 3);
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
    if (extra_page != dev_pages) {
        over[extra_page] = broken2;
        over_list[over_n++] = (uint32_t)extra_page;
    }
    reports_allowed = 1;
    reports_n = 0;
    check(ostore_open(&vst, &dview, dev_pages) == 0, "a store with a broken page opens");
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
    extra_page = dev_pages;
    view_clear();
    stat_breaks++;
}

/* A page of one kind broken in a view of the device: it is survived and
 * reported, and every block but a broken data page's reads as the model
 * says. */
static void op_break(void) {
    op_settle(); /* so that every object is read, and a break of one is found */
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
    if (p == dev_pages) {
        return;
    }
    break_open(p, want == OSTORE_AT_PAGE);
    compare(&vst, &live, 0);
    if (want == OSTORE_AT_NODE || want == OSTORE_AT_PAGE) {
        reads_after_break(&reach[p], 0);
    }
    break_done();
}

/* A node of an object broken in both its copies, a place in each: the
 * node is lost, the case the check gives up knowingly when the two breaks
 * are at different children, where a reader that pieced the copies
 * together could have read it. Every block under it fails by name in the
 * object that reached it first and may in its relatives; every other
 * block reads, both copies of the node are reported, and nothing else. */
static void op_break_both(void) {
    op_settle();
    if (st.changed) {
        op_flush(0);
    }
    phase = "break both copies";
    check(ostore_verify(&st, reach, 0) == 0, "the store verifies before a break");
    uint64_t count = 0;
    for (uint64_t p = 0; p < st.pages; p++) {
        const struct ostore_reach* r = &reach[p];
        count += r->kind == OSTORE_AT_NODE && r->record >= 2 && r->copy == 0
              && thing_start(reach, p) == p;
    }
    if (count == 0) {
        return;
    }
    uint64_t at[2] = { 0, dev_pages };
    for (uint64_t pick = below(count);; at[0]++) {
        const struct ostore_reach* r = &reach[at[0]];
        if (r->kind == OSTORE_AT_NODE && r->record >= 2 && r->copy == 0
            && thing_start(reach, at[0]) == at[0] && pick-- == 0)
        {
            break;
        }
    }
    const struct ostore_reach a = reach[at[0]];
    for (uint64_t q = 0; q < st.pages && at[1] == dev_pages; q++) {
        const struct ostore_reach* r = &reach[q];
        if (r->kind == OSTORE_AT_NODE && r->record == a.record && r->level == a.level
            && r->pos == a.pos && r->copy == 1 && thing_start(reach, q) == q)
        {
            at[1] = q;
        }
    }
    check(at[1] != dev_pages, "a node's second copy");
    uint64_t b0 = place_flip(at[0], 2 * (uint32_t)below(2));
    memcpy(broken2, broken, PAGE);
    uint64_t b1 = place_flip(at[1], 2 * (uint32_t)below(2));
    view_clear();
    over[b0] = broken2;
    over[b1] = broken;
    over_list[over_n++] = (uint32_t)b0;
    over_list[over_n++] = (uint32_t)b1;
    reports_allowed = 1;
    reports_n = 0;
    check(ostore_open(&vst, &dview, dev_pages) == 0, "a store with a node lost opens");
    compare(&vst, &live, 0);
    reads_after_break(&a, 1);
    int named[2] = { 0, 0 };
    for (uint32_t r = 0; r < reports_n && r < REPORTS_MAX; r++) {
        check(report_place[r] == at[0] || report_place[r] == at[1], "a report names a lost copy");
        named[report_place[r] == at[1]] = 1;
    }
    check(named[0] && named[1], "both copies of the lost node reported");
    break_done();
}

/* One operation at random; without any, one of those that go between a
 * flush's begin and its end. */
static void random_op(int any) {
    uint32_t r = (uint32_t)below(any ? 101 : 82);
    phase = "op";
    if (r < 7) {
        phase = "create";
        op_create();
    } else if (r < 10) {
        phase = "clone";
        op_clone();
    } else if (r < 13) {
        phase = "grow";
        op_grow();
    } else if (r < 44) {
        phase = "commit";
        op_commit();
    } else if (r < 52) {
        phase = "read";
        op_read();
    } else if (r < 58) {
        phase = "delete";
        op_delete();
    } else if (r < 62) {
        phase = "born";
        op_born();
    } else if (r < 68) {
        phase = "drop";
        op_hold(1);
    } else if (r < 70) {
        phase = "hold";
        op_hold(0);
    } else if (r < 82) {
        phase = "step";
        op_step(1 + (uint32_t)below(12));
    } else if (r < 84) {
        op_settle();
    } else if (r < 90) {
        op_flush(0);
    } else if (r < 94) {
        op_flush(1);
    } else if (r < 96) {
        op_reopen();
    } else if (r < 99) {
        op_break();
    } else if (r < 100) {
        phase = "compare";
        compare(&st, &live, 1);
    } else {
        op_expand();
    }
}

/* ---- Seeds and the limits --------------------------------------------- */

/* A new device of pages pages, zeros: memory the host gives a page of when
 * it is written, so that a large device costs what the store writes to
 * it. */
static void device(uint64_t pages) {
    if (dmain.mem != NULL) {
        check(munmap(dmain.mem, dev_pages * PAGE) == 0, "the last device unmapped");
    }
    dev_pages = pages;
    extra_page = pages;
    dmain.mem = mmap(NULL, pages * PAGE, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    check(dmain.mem != MAP_FAILED, "a device mapped");
}

/* A new device of pages pages, formatted with a volume of volume pages;
 * the model empty at generation 1. */
static void fresh_on(uint64_t seed, uint64_t pages, uint64_t volume) {
    seed_now = seed;
    rng = seed * 0x9E3779B97F4A7C15ull + 1;
    op_now = 0;
    phase = "format";
    device(pages);
    journaling = 0;
    uint64_t id[2] = { rnd() | 1, rnd() };
    check(ostore_format(&st, &dmain, dev_pages, volume, id) == 0, "a format");
    journal_reset();
    journaling = 1;
    memset(&live, 0, sizeof live);
    live.gen = 1;
    memcpy(&durable, &live, sizeof live);
    reports_allowed = 0;
    held_other = NULL;
}

static void fresh(uint64_t seed) {
    fresh_on(seed, SMALL_PAGES, SMALL_PAGES);
}

/* A seed's store begins with a free list whose first records lie each on
 * a table page of its own, from page 1 on, so that the model's records,
 * which a create takes from it and the walk gives back to it, are not on
 * the page every create marks: a mark an operation leaves out shows at
 * the next flush (owed_by_marks) unless the same interval marked the page
 * for another record. Records 2 to 399 made, deleted in the order the
 * creates are to take them, and the walk run out. */
#define SCATTER_PAGES 25
static void scatter(void) {
    phase = "scatter";
    held_other = held_by_set;
    memset(held_set, 0, sizeof held_set);
    for (uint64_t n = 2; n < 16 * SCATTER_PAGES; n++) {
        uint64_t id[2] = { n, 0x5CA7 };
        check(ostore_create(&st, id, 1, 0, 0) == (int64_t)n, "a record to scatter");
    }
    for (uint64_t j = 0; j < 16; j++) {
        for (uint64_t q = 0; q < SCATTER_PAGES; q++) {
            check(16 * q + j < 2 || ostore_delete(&st, 16 * q + j) == 0, "a record let go of");
        }
    }
    walk_out(0);
    flush_now();
    check(st.table.head->used == 0 && st.table.head->free == 16, "the free list, one a page");
    held_other = NULL;
    live.gen = st.flushed;
    memcpy(&durable, &live, sizeof live);
}

static void run_seed(uint64_t seed, uint64_t pages, uint64_t volume, uint32_t ops) {
    fresh_on(seed, pages, volume);
    scatter();
    for (op_now = 0; op_now < ops; op_now++) {
        if (op_now == ops / 2) {
            op_expand(); /* at least once a seed where the device holds it */
        }
        random_op(1);
        stat_ops++;
    }
    op_flush(0);
    for (uint32_t b = 0; b < 8; b++) {
        op_break_both();
    }
    op_reopen();
    op_settle(); /* nothing is held after a power cut: what was new or being deleted goes */
    op_flush(0);
    op_flush(0); /* and what the walk let go of is free at this one's end */
    phase = "verify";
    check(
        st.changed || ostore_verify(&st, reach, 1) == 0,
        "the store verifies with the walk run out");
}

/* The device filled by blocks written again and again with no flush,
 * until a begin is refused for the reserve; then the flush, whose end
 * frees what the commits replaced, makes the room again. */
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
                st.free_pages
                    < st.reserve + st.owed + OSTORE_OWED(n)
                          + n * (OSTORE_RUN_PAGES + 2 * OSTORE_NODE_PAGES * OSTORE_LEVELS) + BLOCK,
                "a begin refused with room");
            op_flush(0);
        }
    }
    check(full > 0, "the device filled");
    op_flush(0);
    op_reopen();
}

/* Cross the former record limit during an outstanding flush, then grow
 * a second level-two node. Reopen from disk and look up every object. */
static void records(void) {
    const uint64_t count = 80000;
    fresh(102);
    phase = "records";
    journaling = 0;
    for (uint64_t i = 0; i < count; i++) {
        uint64_t id[2] = { i + 1, 7 };
        if (i == 16382) {
            refuse_growth = 1;
            check(
                ostore_room(&st, id, 1, 0) == OSTORE_E_FULL
                    && ostore_create(&st, id, 1, 0, 0) == OSTORE_E_FULL
                    && st.table.head->count == 16384,
                "metadata admission refused before changing a record");
            refuse_growth = 0;
        }
        check(ostore_room(&st, id, 1, 0) == 0, "the next record fits");
        check(ostore_create(&st, id, 1 + i % 600, 0, 0) == (int64_t)(2 + i), "create record");
    }
    check(flush_begin() != 0, "the large table flushed");
    ostore_flush_write(&st);
    (void)ostore_flush_end(&st);
    check(ostore_open(&st, &dmain, dev_pages) == 0, "the large table opens");
    check(ostore_verify(&st, reach, 1) == 0, "the large table verifies");
    for (uint64_t i = 0; i < count; i++) {
        uint64_t id[2] = { i + 1, 7 };
        check(ostore_find(&st, id) == (int64_t)(2 + i), "every object found");
    }
}

/* The table and the index grown past what the random phase reaches, from
 * start objects made with no cut: rounds of 40 to 99 creates, a flush
 * after each cut every way crash_tests takes, then pages of object 0 or 1
 * or of their nodes broken, breaks of them: the ids of the state a cut
 * holds found at their records, and no record after. From 0 the index
 * splits bucket by bucket; from just below a count at which object 0's or
 * object 1's tree gains a level (lib/ostore.h, OSTORE_OWN_FAN1), a cut
 * falls on either side of the flush that writes the new top. */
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
    check(ostore_open(&vst, &dview, dev_pages) == 0, "the index cut off after a write opens");
    check(vst.flushed == (sb ? index_gen : index_gen_before), "the index's cut's generation");
    check(ostore_verify(&vst, vreach, 0) == 0, "the index cut off after a write verifies");
    index_check(&vst, sb ? index_made : index_before);
    view_clear();
    stat_cuts++;
    stat_drops += drops;
}

static void index_create(void) {
    uint64_t id[2] = { index_made + 1, 0x77 };
    check(ostore_create(&st, id, 1 + below(2048), 0, 0) == (int64_t)(2 + index_made), "a create");
    index_made++;
}

/* Every node above level 1 of objects 0 and 1, as the last verify found
 * them: each copy broken in turn, by a bit, which the other copy survives;
 * then both copies of one, which nothing survives: the store is refused
 * as corrupt (docs/store.md, "Reading", 4). The nodes there were. */
static uint32_t index_uppers(void) {
    uint64_t at[2] = { dev_pages, dev_pages };
    uint32_t n = 0;
    for (uint64_t p = 0; p < dev_pages; p++) {
        const struct ostore_reach* r = &reach[p];
        if (r->kind != OSTORE_AT_NODE || r->record >= 2 || r->level < 2) {
            continue;
        }
        n++;
        if (at[r->copy] == dev_pages
            && (r->copy == 0
                || (at[0] != dev_pages && reach[at[0]].record == r->record
                    && reach[at[0]].level == r->level && reach[at[0]].pos == r->pos)))
        {
            at[r->copy] = p;
        }
        memcpy(broken, dmain.mem + p * PAGE, PAGE);
        broken[below(PAGE)] ^= (uint8_t)(1u << below(8));
        break_open(p, 0);
        index_check(&vst, index_made);
        break_done();
    }
    if (at[0] != dev_pages && at[1] != dev_pages) {
        view_clear();
        memset(broken, 0x3c, PAGE);
        over[at[0]] = broken;
        over[at[1]] = broken;
        over_list[over_n++] = (uint32_t)at[0];
        over_list[over_n++] = (uint32_t)at[1];
        reports_allowed = 1;
        check(
            ostore_open(&vst, &dview, dev_pages) == OSTORE_E_CORRUPT,
            "a node of the records lost in both copies refuses the store");
        break_done();
    }
    return n;
}

static void index_grow(uint64_t seed, uint64_t start, uint32_t rounds, uint32_t breaks) {
    fresh(seed);
    phase = "index";
    index_made = 0;
    index_before = 0;
    index_gen_before = 1;
    journaling = 0;
    while (index_made < start) {
        index_create();
    }
    if (start > 0) {
        index_gen_before = flush_begin();
        check(index_gen_before != 0, "the first objects flushed");
        ostore_flush_write(&st);
        (void)ostore_flush_end(&st);
        index_before = index_made;
    }
    journaling = 1;
    for (uint32_t round = 0; round < rounds; round++) {
        for (uint64_t t = 40 + below(60); t > 0; t--) {
            index_create();
        }
        index_gen = flush_begin();
        check(index_gen != 0, "the index flushed");
        ostore_flush_write(&st);
        (void)ostore_flush_end(&st);
        crash_tests(index_view);
        journal_reset();
        index_before = index_made;
        index_gen_before = index_gen;
        check(ostore_verify(&st, reach, 0) == 0, "the index verifies");
        for (uint32_t b = 0; b < breaks; b++) {
            uint64_t p = break_pick(below(3) == 0 ? OSTORE_AT_RECORD : OSTORE_AT_NODE);
            check(p != dev_pages, "a page of the records to break");
            break_open(p, 0);
            index_check(&vst, index_made);
            break_done();
        }
    }
}

/* The three places the trees of objects 0 and 1 are grown through: the
 * index's first buckets; object 0's 74th page, at 1,167 objects, which
 * gives it a second level; and object 1's 74th bucket, at 2,318. A third
 * level takes 74,751 objects, more than the core holds. */
static void index_grown(void) {
    index_grow(106, 0, 8, 6);
    check(st.table.rec[1].size >= 8, "the index split into eight buckets or more");
    index_grow(108, 1100, 4, 6);
    check(st.table_size > OSTORE_OWN_FAN1, "object 0 of two levels");
    check(index_uppers() == 2, "object 0's level-2 node, twice");
    index_grow(109, 2250, 4, 6);
    check(
        st.table.rec[1].size > OSTORE_OWN_FAN1 && st.table.rec[1].height == 2,
        "object 1 of two levels");
    check(index_uppers() == 4, "a level-2 node of each of objects 0 and 1, twice");
}

/* Object 1 given its second level by a bucket that stays empty: ids
 * chosen so that none falls in bucket 9 of 64, which is the bucket split
 * when the 74th is made, so that the new bucket is a page of zeros and
 * nothing is stored for it. The flush writes the new top all the same,
 * for the bucket the create went into, and the store opens with every id
 * found. */
static void raise(void) {
    fresh(113);
    phase = "raise";
    journaling = 0;
    uint64_t made = 0;
    for (uint64_t k = 1; made < 2400 && k < 100000; k++) {
        uint8_t  in[32];
        uint8_t  h[HASH];
        uint64_t id[2] = { k, 0x4321 };
        uint64_t v = 0;
        memcpy(in, st.identity, 16);
        memcpy(in + 16, id, 16);
        sha256(in, sizeof in, h);
        memcpy(&v, h, 8);
        if ((v & 63) != 9) {
            check(
                ostore_create(&st, id, 1, 0, 0) == (int64_t)(2 + made), "a create beside bucket 9");
            made++;
        }
        if (st.table.rec[1].size == OSTORE_OWN_FAN1 && st.changed) { /* 73 buckets on the drive */
            check(flush_begin() != 0, "the index of one level flushed");
            ostore_flush_write(&st);
            (void)ostore_flush_end(&st);
            check(st.table.rec[1].height == 1, "object 1 of one level");
        }
    }
    check(made == 2400 && st.table.bucket[OSTORE_OWN_FAN1].count == 0, "the 74th bucket empty");
    check(flush_begin() != 0, "the index of two levels flushed");
    ostore_flush_write(&st);
    (void)ostore_flush_end(&st);
    check(
        ostore_open(&st, &dmain, dev_pages) == 0 && ostore_verify(&st, reach, 0) == 0,
        "the raised index opens and verifies");
    check(
        st.table.rec[1].height == 2 && ostore_record(&st, 2 + made) == NULL,
        "object 1 of two levels");
}

/* The second copy of every page and node of objects 0 and 1 in another
 * extent than the first, as memory holds their pointers. */
static void own_copies_apart(void) {
    for (int w = 0; w < 2; w++) {
        uint64_t n = w ? st.table.rec[1].size : st.table_size; /* its pages, then a level's nodes */
        for (uint32_t l = 0; l < OSTORE_LEVELS; l++) {
            for (uint64_t i = 0; i < n; i++) {
                const struct ostore_ptr* x = &st.table.own[w].ptr[l][i];
                check(
                    x->place[0] == 0
                        || (x->place[1] != 0
                            && (x->place[0] & OSTORE_PLACE_PAGE) / BLOCK
                                   != (x->place[1] & OSTORE_PLACE_PAGE) / BLOCK),
                    "the two copies of a page or a node of the records in two extents");
            }
            if (l > 0 && n == 1) {
                break; /* the top */
            }
            uint32_t fan = l == 0 ? OSTORE_OWN_FAN1 : OSTORE_OWN_FAN;
            n = (n + fan - 1) / fan;
        }
    }
}

/* The room a flush is owed (lib/ostore.c, "What the next flush owes"), on
 * a device filled to it. 8,000 objects, flushed, and 2,000 of them grown,
 * which marks 126 pages of records. Blocks written again and again with
 * no flush while two more would fit; then objects grown, each on a record
 * page not marked yet, until the free pages cover a block's transaction
 * and not the record page its flush would owe: a begin is refused there,
 * by fewer than 8 pages. Objects made until a create is refused,
 * ostore_room saying before each what the create answers; objects grown
 * as before until a grow is refused. Each is refused for the pages the
 * flush would owe after it, with the reserve whole and fewer than that
 * free above it and what is owed, and then a clone is refused too. The
 * flush finds its pages, hundreds, above the reserve, every second copy in
 * another extent than its first. Between its begin and its end a begin is
 * still refused, since what the commits replaced is free at its end;
 * after it a commit, a create and a grow are taken again. */
static uint64_t room_gap(void) {
    check(st.free_pages >= st.reserve + st.owed, "what is owed is free above the reserve");
    return st.free_pages - st.reserve - st.owed;
}

static void room(void) {
    const uint64_t block_pages = OSTORE_RUN_PAGES + 2 * OSTORE_NODE_PAGES * OSTORE_LEVELS;
    const uint64_t begin1 = block_pages + OSTORE_OWED(1); /* a begin of one block */
    fresh(111);
    phase = "room";
    journaling = 0;
    check(m_create(MODEL_BLOCKS * BLOCK, 0) == 2, "the object that fills the device");
    uint64_t made = 0;
    for (; made < 8000; made++) {
        uint64_t id[2] = { made + 1, 0x99 };
        check(
            ostore_create(&st, id, 1, 0, 0) == (int64_t)(3 + made), "a create on an empty device");
    }
    check(flush_begin() != 0, "the objects flushed");
    ostore_flush_write(&st);
    (void)ostore_flush_end(&st);
    for (uint64_t i = 0; i < 2000; i++) {
        check(ostore_grow(&st, 3 + i, 1) == 2, "a grow on an empty device");
    }
    check(st.owed > 250, "126 pages of records owed to the flush");
    uint64_t refused = stat_full;
    for (uint32_t round = 0; round < 2000 && room_gap() >= 2 * begin1; round++) {
        picks[0].obj = 0;
        picks[0].slot = slot_at(&live.o[0], below(MODEL_BLOCKS));
        for (uint32_t i = 0; i < BLOCK; i++) {
            picks[0].seed[i] = rnd() | 1;
        }
        m_commit(1);
    }
    check(stat_full == refused && room_gap() >= begin1, "the device filled but for a block or two");
    uint64_t grown = 0; /* each grow's record page a new one: 2 pages owed, or 4 with a node */
    for (; grown < 350 && room_gap() >= begin1; grown++) {
        check(ostore_grow(&st, 3 + 2000 + 16 * (grown + 1), 1) == 2, "a grow on a page of its own");
    }
    check(
        room_gap() >= block_pages && room_gap() < begin1,
        "room for a block and not for its record's page at the flush");
    struct ostore_pair pairs[OSTORE_LEVELS];
    check(
        !ostore_reserve_work(&st, pairs, OSTORE_LEVELS, OSTORE_RUN_PAGES + OSTORE_OWED(1)),
        "a reservation refused for what its flush would owe");
    check(
        !ostore_reserve_work(&st, NULL, 0, 150 * OSTORE_OWED(1)),
        "the cleared blocks fit but their 150 records' flush debt does not");
    uint64_t id[2] = { 0, 0x99 };
    int64_t  e = 0;
    for (; e >= 0 && made < 8600; made += e >= 0) {
        id[0] = made + 1;
        uint64_t owner = made % 2 != 0 ? 3 : 0; /* every other one under an owner */
        int      room = ostore_room(&st, id, 1, owner != 0);
        e = ostore_create(&st, id, 1, 0, owner);
        check(e == (room ? room : (int64_t)(3 + made)), "room answers as the create does");
    }
    check(
        e == OSTORE_E_DISK_FULL && made > 8000
            && room_gap() < (made % 2 != 0 ? OSTORE_OWED_OWNED : OSTORE_OWED_CREATE),
        "a create refused for what the flush would owe after it");
    check(ostore_room(&st, id, 1, 1) == OSTORE_E_DISK_FULL, "no room under an owner either");
    for (e = 0; e >= 0 && grown < 350; grown += e >= 0) {
        e = ostore_grow(&st, 3 + 2000 + 16 * (grown + 1), 1);
        check(e == 2 || e == OSTORE_E_FULL, "a grow or its refusal");
    }
    check(
        e == OSTORE_E_FULL && room_gap() < OSTORE_OWED(1),
        "a grow refused for what the flush would owe after it");
    uint64_t cid[2] = { 9000, 0x99 };
    check(ostore_clone(&st, 3, cid, 0) == OSTORE_E_DISK_FULL, "a clone refused with the grow");
    check(ostore_room(&st, id, 1, 0) == OSTORE_E_DISK_FULL, "no room for a record");
    check(ostore_room(&st, id, 0, 0) == 0, "room for no record, whatever is free");
    uint64_t free = st.free_pages;
    check(flush_begin() != 0, "the changed records' flush begins");
    check(
        free - st.free_pages > 500 && st.free_pages >= st.reserve,
        "the flush found its pages, and above the reserve");
    check(
        !ostore_reserve_work(&st, pairs, OSTORE_LEVELS, OSTORE_RUN_PAGES + OSTORE_OWED(1)),
        "a begin before the flush's end refused");
    check(ostore_room(&st, id, 0, 0) == 0, "room for no record, during a flush too");
    ostore_flush_write(&st);
    (void)ostore_flush_end(&st);
    own_copies_apart();
    m_commit(1);
    check(stat_full == refused, "a commit taken again after the flush's end");
    check(ostore_create(&st, id, 1, 0, 0) == (int64_t)(3 + made), "a create taken again");
    check(ostore_grow(&st, 3, 1) == 3, "a grow taken again");
    check(flush_begin() != 0, "the last record flushed");
    ostore_flush_write(&st);
    (void)ostore_flush_end(&st);
    check(
        ostore_open(&st, &dmain, dev_pages) == 0 && ostore_verify(&st, reach, 0) == 0,
        "the full device opens and verifies");
}

/* Tables backed for a larger volume than the one open: on a device of
 * four times the seeds' volume, the volume grown and a block written
 * again and again with no flush until pages released lie in the half it
 * grew by; then a power cut, which opens the volume the last flush left,
 * and the volume grown again, whose new half's tables then hold nothing
 * from before: written, flushed, verified and opened again. */
static void smaller(void) {
    fresh_on(114, 4 * SMALL_PAGES, SMALL_PAGES);
    phase = "smaller";
    journaling = 0;
    check(m_create(MODEL_BLOCKS * BLOCK, 0) == 2, "an object on the volume");
    op_flush(0);
    op_expand();
    int left = 0;
    for (uint32_t round = 0; round < 240 && !left; round++) {
        picks[0].obj = 0;
        picks[0].slot = slot_at(&live.o[0], round % MODEL_BLOCKS);
        for (uint32_t i = 0; i < BLOCK; i++) {
            picks[0].seed[i] = rnd() | 1;
        }
        m_commit(1);
        for (uint64_t w = SMALL_PAGES / 64; w < 2 * SMALL_PAGES / 64; w++) {
            left |= st.next[w] != 0;
        }
    }
    check(left, "pages released in the half the volume grew by");
    op_reopen();
    check(
        st.pages == SMALL_PAGES && st.work_pages == 2 * SMALL_PAGES,
        "the volume of the last flush");
    op_expand();
    for (uint64_t w = SMALL_PAGES / 64; w < 2 * SMALL_PAGES / 64; w++) {
        check(st.next[w] == 0 && st.prior[w] == 0, "nothing released in the half grown again");
    }
    for (uint32_t round = 0; round < 8; round++) {
        picks[0].obj = 0;
        picks[0].slot = slot_at(&live.o[0], round % MODEL_BLOCKS);
        for (uint32_t i = 0; i < BLOCK; i++) {
            picks[0].seed[i] = rnd() | 1;
        }
        m_commit(1);
    }
    op_flush(0);
    op_flush(0);
    check(ostore_verify(&st, reach, 1) == 0, "the store grown again verifies");
    op_reopen();
}

/* A cut between the two front copies of a growth's flush, then a cut of
 * the next flush with its front written torn and its end not at all, for
 * each letter the growth's flush may write first: the store opens at the
 * grown volume and the growth's generation each time. The flush after the
 * first cut is to write the front that names the volume before, never
 * the one front that names this one. */
static void growth_cut_twice(void) {
    for (uint32_t first = 0; first < 2; first++) {
        fresh_on(115 + first, 2 * SMALL_PAGES, SMALL_PAGES);
        phase = "growth cut twice";
        uint64_t id[2] = { 115, 1 };
        for (uint32_t n = 0; n < 3 && 1 - st.letter != first; n++) {
            id[1]++;
            check(ostore_create(&st, id, BLOCK, 0, 0) > 0, "a record before the growth");
            check(ostore_flush_begin(&st) > 0, "a flush before the growth");
            ostore_flush_write(&st);
            (void)ostore_flush_end(&st);
        }
        check(1 - st.letter == first, "the letter the growth's flush writes first");
        op_expand();
        phase = "growth cut twice";
        journal_reset();
        uint64_t g = ostore_flush_begin(&st);
        ostore_flush_write(&st);
        check(j_n > 0 && j_page[j_n - 1] == 1 - first, "a growth's flush ends at the second front");
        memcpy(dmain.mem + (1 - first) * PAGE, j_old + (uint64_t)(j_n - 1) * PAGE, PAGE);
        journal_reset();
        reports_allowed = 0;
        check(ostore_open(&st, &dmain, dev_pages) == 0, "the store opens cut between its fronts");
        check(
            st.pages == 2 * SMALL_PAGES && st.flushed == g && st.letter == first,
            "the grown volume, its letter the front's that verifies");
        id[1]++;
        check(ostore_create(&st, id, BLOCK, 0, 0) > 0, "a record after the growth");
        uint64_t g2 = ostore_flush_begin(&st);
        ostore_flush_write(&st);
        check(
            g2 > g && j_n >= 2 && j_page[j_n - 2] == 1 - first
                && j_page[j_n - 1] == st.pages - 1 - first,
            "the next flush writes the stale front, then its end");
        memset(dmain.mem + (1 - first) * PAGE, 0xa5, PAGE / 2); /* torn */
        memcpy(dmain.mem + (st.pages - 1 - first) * PAGE, j_old + (uint64_t)(j_n - 1) * PAGE, PAGE);
        journal_reset();
        reports_allowed = 1;
        reports_n = 0;
        check(ostore_open(&st, &dmain, dev_pages) == 0, "the store opens with a torn front");
        check(
            reports_n == 1 && report_place[0] == 1 - first,
            "the torn front reported, and nothing else");
        check(
            st.pages == 2 * SMALL_PAGES && st.flushed == g,
            "the grown volume at the growth's generation");
        reports_allowed = 0;
        id[1]++;
        check(ostore_create(&st, id, BLOCK, 0, 0) > 0, "a record after the torn front");
        check(ostore_flush_begin(&st) > g, "a flush after the torn front");
        ostore_flush_write(&st);
        (void)ostore_flush_end(&st);
        check(
            ostore_verify(&st, reach, 1) == 0, "the torn front written again, the store verifies");
    }
}

/* A 200 GiB device, of which the host gives the pages written, with a
 * volume of 128 GiB, the largest it holds: formatted, an object written
 * at three blocks, flushed, opened again and read back. A node's second
 * copy lies far into the volume, past every page number a device of
 * 16 GiB has. Not verified: that takes an entry a page of the device, and
 * the buffers are a 32 GiB device's. Then what an open finds: a volume
 * smaller than its device, its size from the front superblocks or, when
 * they are lost, from the end of each size it may have; an older
 * version's superblocks, which are none; a blank device larger than the
 * largest volume, read at its front and at each volume's end. */
static void large_geometry(void) {
    const uint64_t pages = 200ull << 18; /* 200 GiB */
    const uint64_t volume = 128ull << 18;
    fresh_on(112, pages, volume);
    phase = "large geometry";
    journaling = 0;
    check(
        st.pages == volume && st.largest == volume
            && st.bitmap_pages == volume / OSTORE_BITMAP_BITS,
        "its free space");
    check(ostore_expand(&st, 2 * volume) == OSTORE_E_INVALID, "no volume past the device");
    check(m_create(MODEL_BLOCKS * BLOCK, 0) == 2, "an object on the 200 GiB device");
    for (uint32_t p = 0; p < MODEL_BLOCKS; p++) {
        picks[p].obj = 0;
        picks[p].slot = slot_at(&live.o[0], p);
        for (uint32_t i = 0; i < BLOCK; i++) {
            picks[p].seed[i] = p == 0 || i % 7 == 0 ? rnd() | 1 : 0; /* whole; pages and a node */
        }
    }
    m_commit(MODEL_BLOCKS);
    check(flush_begin() != 0, "the 200 GiB device flushed");
    ostore_flush_write(&st);
    (void)ostore_flush_end(&st);
    check(ostore_open(&st, &dmain, dev_pages) == 0, "the 200 GiB device opens");
    compare(&st, &live, 1);
    const struct ostore_record* r = ostore_record(&st, 2);
    check((r->top.place[1] & OSTORE_PLACE_PAGE) > volume / 4, "a second copy far into the volume");
    uint64_t copies[] = { 0, 1, volume - 2, volume - 1 };
    uint64_t version = 6;
    for (uint32_t i = 0; i < 4; i++) {
        uint8_t* sb = dmain.mem + copies[i] * PAGE;
        memcpy(sb + 8, &version, sizeof version);
        memset(sb + SB_HASH, 0, HASH);
        sha256(sb, PAGE, sb + SB_HASH);
    }
    check(ostore_open(&st, &dmain, pages) == OSTORE_E_CORRUPT, "a version 6 store is none");
    check(
        ostore_open(&st, NULL, OSTORE_DEVICE_MAX + BLOCK) == OSTORE_E_EMPTY
            && oversized_reads == 21,
        "a blank device past the largest volume read at its front and each volume's end");
    const uint64_t id[2] = { 112, 17 };
    device(4 * SMALL_PAGES);
    check(
        ostore_format(&st, &dmain, dev_pages, SMALL_PAGES + BLOCK, id) == OSTORE_E_INVALID
            && ostore_format(&st, &dmain, dev_pages, 8 * SMALL_PAGES, id) == OSTORE_E_INVALID,
        "a volume of a size the format does not take, or past its device, refused");
    check(
        ostore_format(&st, &dmain, dev_pages, SMALL_PAGES, id) == 0 && st.largest == dev_pages,
        "a volume a fourth of its device");
    check(ostore_open(&st, &dmain, dev_pages) == 0 && st.pages == SMALL_PAGES, "opens at its size");
    memset(dmain.mem, 0, 2 * PAGE);
    reports_allowed = 1;
    check(
        ostore_open(&st, &dmain, dev_pages) == 0 && st.pages == SMALL_PAGES,
        "the end's copies find the volume when the front's are lost");
    check(ostore_expand(&st, 2 * SMALL_PAGES) == 0, "the volume grown");
    flush_now();
    check(
        ostore_open(&st, &dmain, dev_pages) == 0 && st.pages == 2 * SMALL_PAGES,
        "the volume a grown store's front names");
    check(ostore_verify(&st, reach, 1) == 0, "a grown store verifies");
    memset(dmain.mem, 0, 2 * PAGE);
    check(
        ostore_open(&st, &dmain, dev_pages) == 0 && st.pages == 2 * SMALL_PAGES,
        "the newest end's copies, the grown volume's, when the front's are lost");
    reports_allowed = 0;
    memset(dmain.mem + (2 * SMALL_PAGES - 2) * PAGE, 0, 2 * PAGE);
    memset(dmain.mem + (SMALL_PAGES - 2) * PAGE, 0, 2 * PAGE);
    check(ostore_open(&st, &dmain, dev_pages) == OSTORE_E_EMPTY, "no superblock left is blank");
    refuse_growth = 1;
    check(
        ostore_format(&st, &dmain, dev_pages, SMALL_PAGES, id) == OSTORE_E_FULL,
        "initial record workspace refusal is a memory limit");
    refuse_growth = 0;
    device(SMALL_PAGES);
}

/* Ids chosen into one bucket, until it is full and refuses a create. */
static void bucket(void) {
    fresh(103);
    phase = "bucket";
    static uint64_t ids[OSTORE_BUCKET_SLOTS + 2][2]; /* every one of bucket 0 at any count */
    uint64_t        found = 0;
    for (uint64_t k = 1; found < OSTORE_BUCKET_SLOTS + 2 && k < 1000000; k++) {
        uint8_t  in[32];
        uint8_t  h[HASH];
        uint64_t id[2] = { k, 0x1234 };
        uint64_t v = 0;
        memcpy(in, st.identity, 16);
        memcpy(in + 16, id, 16);
        sha256(in, sizeof in, h);
        memcpy(&v, h, 8);
        if ((v & 63) == 0) {
            ids[found][0] = id[0];
            ids[found][1] = id[1];
            found++;
        }
    }
    check(found == OSTORE_BUCKET_SLOTS + 2, "ids for one bucket");
    for (uint64_t m = 0; m <= OSTORE_BUCKET_SLOTS; m++) {
        uint64_t two = OSTORE_BUCKET_SLOTS - m >= 2; /* room for this id and the next */
        check(
            ostore_room(&st, ids[m], 2, 0) == (two ? 0 : OSTORE_E_FULL),
            "room for two as two creates find it");
        check(
            ostore_room(&st, ids[m], 1, 0) == (m < OSTORE_BUCKET_SLOTS ? 0 : OSTORE_E_FULL),
            "room as a create finds it");
        int64_t e = ostore_create(&st, ids[m], 1, 0, 0);
        check(
            m < OSTORE_BUCKET_SLOTS ? e == (int64_t)(2 + m) : e == OSTORE_E_FULL,
            "a bucket fills and refuses");
    }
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
            check(ostore_room(&st, id, 1, 0) == 0, "room in another bucket");
            check(ostore_create(&st, id, 1, 0, 0) >= 0, "another bucket takes a create");
            break;
        }
    }
    check(flush_begin() != 0, "the index flushed");
    ostore_flush_write(&st);
    (void)ostore_flush_end(&st);
    check(
        ostore_open(&st, &dmain, dev_pages) == 0 && ostore_verify(&st, reach, 1) == 0,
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
 * above them is dense, two places and a check a child, which the random
 * phase's objects of three blocks never make; a clone of it written at its
 * even blocks, the original then at its first ten; flushed, opened again,
 * verified, read back; then every page of the dense nodes broken in turn,
 * each survived and reported, every block still read; then the original's
 * dense node broken in both copies, at a different child in each. */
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

/* The dense objects' blocks read back, from record from to the clone. */
static void dense_check(struct ostore* s, uint64_t from) {
    for (uint64_t rec = from; rec <= 3; rec++) {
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
        struct test_path   path;
        struct ostore_pair leaves[8];
        check(begin_one(rec, &path, leaves, (uint32_t)n), "a begin");
        for (uint64_t k = 0; k < n; k++) {
            memset(srcbuf, 0, BLOCK_BYTES);
            page_fill(srcbuf, dense_seed(rec, 0, list[k]));
            page_fill(srcbuf + PAGE, dense_seed(rec, 1, list[k]));
            check(
                ostore_stage(&st, rec, list[k], srcbuf, NULL, &nodes[k], resident(&leaves[k])) == 0,
                "a write");
        }
        (void)ostore_tx_end(&st);
    }
}

static uint64_t dense_gen;

/* A cut of the dense objects' flush: the objects whole, or none. */
static void dense_view(uint32_t k, int drops) {
    int sb = view_build(k, drops);
    reports_allowed = 0;
    check(
        ostore_open(&vst, &dview, dev_pages) == 0, "the dense objects cut off after a write open");
    check(vst.flushed == (sb ? dense_gen : 1), "the dense cut's generation");
    check(ostore_verify(&vst, vreach, 0) == 0, "the dense objects cut off after a write verify");
    if (sb) {
        dense_check(&vst, 2);
    } else {
        check(ostore_record(&vst, 2) == NULL, "no object before the dense objects' flush");
    }
    view_clear();
    stat_cuts++;
    stat_drops += drops;
}

/* The original's level-2 node broken in both copies, child 0's first
 * place in the first and child 1's in the second: each copy fails its
 * check, so the node is lost though the two together hold every byte of
 * it. Every block of the original fails by name, both copies of the node
 * are reported and nothing else, and the clone's blocks, under a level-2
 * node of its own, read. */
static void dense_lost(void) {
    uint64_t at[2] = { dev_pages, dev_pages };
    for (uint64_t q = 0; q < dev_pages; q++) {
        const struct ostore_reach* r = &reach[q];
        if (r->kind == OSTORE_AT_NODE && r->level == 2 && r->record == 2
            && thing_start(reach, q) == q)
        {
            at[r->copy] = q;
        }
    }
    check(at[0] != dev_pages && at[1] != dev_pages, "the original's dense node, both copies");
    view_clear();
    for (uint32_t c = 0; c < 2; c++) {
        uint64_t page = at[c] + (uint64_t)BLOCK * HASH / PAGE; /* the first places */
        uint8_t* buf = c == 0 ? broken : broken2;
        memcpy(buf, dmain.mem + page * PAGE, PAGE);
        buf[8 * c] ^= 1;
        over[page] = buf;
        over_list[over_n++] = (uint32_t)page;
    }
    reports_allowed = 1;
    reports_n = 0;
    check(ostore_open(&vst, &dview, dev_pages) == 0, "the dense objects with a node lost open");
    for (uint64_t b = 0; b < DENSE_BLOCKS; b++) {
        check(
            ostore_block_read(&vst, 2, b, readbuf, &nodes[0]) == OSTORE_E_IO,
            "a block under the lost node fails");
    }
    dense_check(&vst, 3);
    int named[2] = { 0, 0 };
    for (uint32_t r = 0; r < reports_n && r < REPORTS_MAX; r++) {
        check(report_place[r] == at[0] || report_place[r] == at[1], "a report names a lost copy");
        named[report_place[r] == at[1]] = 1;
    }
    check(named[0] && named[1], "both copies of the lost node reported");
    break_done();
}

static void dense(void) {
    fresh(107);
    phase = "dense";
    uint64_t a[2] = { 11, 1 };
    uint64_t b[2] = { 12, 1 };
    check(ostore_create(&st, a, DENSE_BLOCKS * BLOCK, 0, 0) == 2, "the dense object");
    dense_write(2, 0, DENSE_BLOCKS, 1);
    check(ostore_clone(&st, 2, b, 0) == 3, "its clone");
    dense_write(3, 0, DENSE_BLOCKS, 2);
    dense_second = 1;
    dense_write(2, 0, 10, 1);
    dense_gen = flush_begin();
    check(dense_gen != 0, "the dense objects flushed");
    ostore_flush_write(&st);
    (void)ostore_flush_end(&st);
    crash_tests(dense_view);
    journal_reset();
    check(ostore_open(&st, &dmain, dev_pages) == 0, "the dense objects open");
    check(ostore_verify(&st, reach, 1) == 0, "the dense objects verify");
    dense_check(&st, 2);
    uint64_t dense_pages = 0;
    for (uint64_t p = 0; p < dev_pages; p++) {
        dense_pages += reach[p].kind == OSTORE_AT_NODE && reach[p].level == 2;
    }
    check(dense_pages >= 4 * OSTORE_NODE_PAGES, "the level-2 nodes dense, seven pages a copy");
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
            dense_check(&vst, 2);
            break_done();
        }
    }
    dense_lost();
}

/* Omit one credit deliberately. No other owner can cover it here. */
static void reservation_test(int data) {
    fresh(260);
    phase = "transaction reservations";
    check(m_create(BLOCK, 0) == 2, "one single-block object");
    struct ostore_pair pair;
    check(ostore_reserve_work(&st, &pair, 1, data ? OSTORE_OWED(1) : 0), "hold a pair");
    check(!ostore_block_read(&st, 2, 0, readbuf, &nodes[0]), "read the original");
    memset(srcbuf, 1, BLOCK_BYTES);
    expected_failure =
        data ? "store: missing data credits" : "store: invalid or unreserved transaction object";
    if (setjmp(failure_return) == 0) {
        ostore_tx_begin(&st);
        ostore_tx_object(&st, 2, NULL, 0);
        (void)ostore_stage(&st, 2, 0, srcbuf, NULL, &nodes[0], resident(&pair));
        check(0, "exceeded the reservation without a refusal");
    }
    expected_failure = NULL;
}

static void discard_nonresident(void) {
    fresh(261);
    phase = "discard a nonresident leaf";
    check(m_create(BLOCK, 0) == 2, "a single-block object");
    /* The format can name content by hash alone. It owns no local extent. */
    st.table.rec[2].top.hash[0] ^= 1;
    struct test_path path;
    uint64_t         free_before = st.free_pages;
    check(begin_one(2, &path, NULL, 0), "reserve the discard");
    check(ostore_tx_discard(&st, 2, 0) == 0, "discard the hash");
    check(ostore_tx_end(&st) > 0 && st.free_pages == free_before, "no local pages to release");
    check(ostore_block_read(&st, 2, 0, readbuf, &nodes[0]) == 0, "read the new zero leaf");
    check(!memcmp(st.table.rec[2].top.hash, st.zero_hash[1], HASH), "zero subtree hash");
}

/* Objects of every height, written at their far ends; a grow of one
 * holding data from one page to the largest size, its clone keeping what
 * it had; the refusals of arguments; an open of zeros and of garbage. */
static void limits(void) {
    fresh(105);
    phase = "limits";
    uint64_t id[2] = { 9, 9 };
    check(ostore_create(&st, id, 0, 0, 0) == OSTORE_E_INVALID, "a size of 0 refused");
    check(
        ostore_create(&st, id, OSTORE_SIZE_MAX + 1, 0, 0) == OSTORE_E_INVALID, "too large refused");
    check(ostore_create(&st, id, 1, 128, 0) == OSTORE_E_INVALID, "a flag of no meaning refused");
    check(
        ostore_create(&st, id, 1, OSTORE_REC_DELETING, 0) == OSTORE_E_INVALID
            && ostore_create(&st, id, 1, OSTORE_REC_LISTED, 0) == OSTORE_E_INVALID,
        "a flag that is the walk's refused");
    check(
        ostore_create(&st, id, 1, 0, 1) == OSTORE_E_INVALID
            && ostore_create(&st, id, 1, 0, 2) == OSTORE_E_INVALID,
        "an owner that is no object refused");
    check(ostore_find(&st, id) == OSTORE_E_NOTFOUND, "an id not there");
    check(m_create(5, 0) == 2, "an object of five pages");
    check(ostore_grow(&st, 2, 0) == OSTORE_E_INVALID, "a grow of 0 refused");
    check(ostore_block_read(&st, 2, 1, readbuf, &nodes[0]) == OSTORE_E_INVALID, "a block past");
    check(ostore_block_read(&st, 2, 0, readbuf, &nodes[0]) == 0, "block 0");
    memset(srcbuf, 0, BLOCK_BYTES);
    srcbuf[7 * PAGE] = 1;
    struct test_path   path;
    struct ostore_pair pair;
    check(begin_one(2, &path, &pair, 1), "a begin");
    check(
        ostore_stage(&st, 2, 0, srcbuf, NULL, &nodes[0], resident(&pair)) == OSTORE_E_INVALID,
        "a page past refused");
    ostore_return_work(&st, &pair, 1, OSTORE_RUN_PAGES);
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
    memset(dmain.mem + (uint64_t)(dev_pages - 2) * PAGE, 0, 2 * PAGE);
    check(ostore_open(&vst, &dmain, dev_pages) == OSTORE_E_EMPTY, "a device of zeros is empty");
    memset(dmain.mem, 0x5a, PAGE);
    reports_allowed = 1;
    check(ostore_open(&vst, &dmain, dev_pages) == OSTORE_E_CORRUPT, "garbage refused");
    reports_allowed = 0;
}

/* ---- Nodes of objects 0 and 1 forged ---------------------------------- */

/* A store whose object 0 or 1 holds a node that is well formed in every
 * way but one, which the open must refuse as corrupt (docs/store.md, "The
 * trees of objects 0 and 1" and "Reading", 3): a child past the children
 * the tree's shape uses or past the object's size, a node above level 1
 * stored dense, a child named by its hash with no place, or the top's two
 * copies in one extent. A bit flipped
 * in a node never reaches these rules, since the node's check fails first
 * and its other copy serves, so the store is forged in the view by the
 * test's own reading and writing of the format, not the core's: the node,
 * changed, at two places taken from pages the last verify found free, its
 * old places released; each node above it encoded again in place with
 * the child's new pointer, its hash and check computed again, up to the
 * top, which the superblock holds, or for object 1 record 1, in object
 * 0's table page 0, which is carried up object 0's tree in turn; the
 * bitmap's pages with what was taken and released, the hash pages above
 * them, and the superblock's free-space fields and its own hash, at both
 * copies of the current one. Every node the forge reads must encode again
 * to the bytes the core wrote and give the hash and check its pointer
 * holds. Nothing may be reported, so that no case is refused for a copy
 * that fails its check; which check refuses each case shows only when
 * that check is taken out of the core and the case is no longer refused.
 * The control, the same forge with nothing wrong, opens, verifies and
 * finds every object. */
#define FORGE_FAN1  73    /* the children a level-1 node of object 0 or 1 uses */
#define FORGE_FAN   64    /* and a node above level 1 */
#define FORGE_PAGES 64    /* the most pages a forge writes in the view */
#define FORGE_BITS  32768 /* a bitmap page's bits (docs/store.md, "Free space") */
#define FORGE_ITEMS 102   /* a hash page's entries, 40 bytes each: hash, home */
#define SB_GEN      16    /* the superblock's fields (docs/store.md) */
#define SB_OBJECTS  48    /* object 0's top: a pointer, 56 bytes */
#define SB_HEIGHT   104
#define SB_SIZE     112
#define SB_FREE     120 /* free_hash, then free_home at 152 and free_pages at 160 */
#define REC1        256 /* record 1 in table page 0: size at 24, height 40, top 48 */
#define F_SAME      0   /* nothing wrong: the control */
#define F_CHILD     1   /* a child the shape does not allow, at an index */
#define F_DENSE     2   /* stored dense, form 3, with the same children */
#define F_NOWHERE   3   /* a child named by its hash with no place */
#define F_EXTENT    4   /* the top's two copies in one extent */

struct fnode {
    struct ostore_ptr c[BLOCK];
};

static uint8_t*     forge_buf; /* the view's forged pages */
static uint64_t     forge_at[FORGE_PAGES];
static uint32_t     forge_n;
static uint8_t      forge_bytes[OSTORE_NODE_PAGES * PAGE];
static struct fnode forge_walk; /* forge_find's */
static struct fnode forge_up;   /* forge_set's */
static struct fnode forge_node; /* the case's */
static struct fnode forge_aux;  /* a child made or dropped */
static uint32_t     forge_levels;
static uint32_t     forge_first[8];
static uint32_t     forge_items;
static char         forge_what[160];

static void forge_clear(void) {
    view_clear();
    forge_n = 0;
}

static uint64_t forge_pg(uint64_t place) {
    return place & OSTORE_PLACE_PAGE;
}

static uint32_t forge_form(uint64_t place) {
    return (uint32_t)(place >> 60);
}

/* Page p as the view has it. */
static const uint8_t* forge_rd(uint64_t p) {
    check(p < dev_pages, "a forged read on the device");
    return over[p] != NULL ? over[p] : dmain.mem + p * PAGE;
}

/* Page p of the view to write: a copy of the device's, made at the
 * first write. */
static uint8_t* forge_wr(uint64_t p) {
    for (uint32_t i = 0; i < forge_n; i++) {
        if (forge_at[i] == p) {
            return forge_buf + (uint64_t)i * PAGE;
        }
    }
    check(p < dev_pages && over[p] == NULL && forge_n < FORGE_PAGES, "a page the forge may write");
    uint8_t* b = forge_buf + (uint64_t)forge_n * PAGE;
    forge_at[forge_n++] = p;
    memcpy(b, dmain.mem + p * PAGE, PAGE);
    over[p] = b;
    over_list[over_n++] = (uint32_t)p;
    return b;
}

/* The current superblock's front page: of A and B the one of the higher
 * generation, A when they are equal. */
static uint64_t forge_sb(void) {
    uint64_t a = 0;
    uint64_t b = 0;
    memcpy(&a, forge_rd(0) + SB_GEN, 8);
    memcpy(&b, forge_rd(1) + SB_GEN, 8);
    return b > a ? 1 : 0;
}

static uint64_t forge_sb_get(uint32_t off) {
    uint64_t v = 0;
    memcpy(&v, forge_rd(forge_sb()) + off, 8);
    return v;
}

/* The current superblock with len bytes at off from src, its hash that of
 * its page with the hash zero, at its front and end pages. */
static void forge_sb_put(uint32_t off, const void* src, uint32_t len) {
    uint64_t f = forge_sb();
    uint8_t* b = forge_wr(f);
    uint8_t  h[HASH];
    memcpy(b + off, src, len);
    memset(b + SB_HASH, 0, HASH);
    sha256(b, PAGE, h);
    memcpy(b + SB_HASH, h, HASH);
    memcpy(forge_wr(dev_pages - 2 + f), b, PAGE);
}

/* The free-space area's items by level, from P: the bitmap's pages, then
 * levels of hash pages, each a hundred-and-second of the one below
 * rounded up, until a level is one page. */
static void forge_layout(void) {
    uint32_t count = (uint32_t)((dev_pages + FORGE_BITS - 1) / FORGE_BITS);
    uint32_t first = 0;
    forge_levels = 0;
    for (;;) {
        check(forge_levels < 8, "the free space's levels");
        forge_first[forge_levels++] = first;
        first += count;
        if (forge_levels > 1 && count == 1) {
            break;
        }
        count = (count + FORGE_ITEMS - 1) / FORGE_ITEMS;
    }
    forge_items = first;
}

/* Home h of item i, at the area's first copy or its second, one after
 * the other before the superblocks' second copies. */
static uint64_t forge_item(uint32_t i, uint32_t h, uint32_t copy) {
    uint64_t base = dev_pages - 2 - 4 * (uint64_t)forge_items + 2 * (uint64_t)forge_items * copy;
    return base + 2 * (uint64_t)i + h;
}

/* The home of item i, of level k: the superblock's for the top, else its
 * entry's in the hash page above it, read from the top down. */
static uint32_t forge_home(uint32_t i, uint32_t k) {
    uint32_t home = (uint32_t)forge_sb_get(SB_FREE + 32);
    uint32_t x = forge_items - 1;
    for (uint32_t l = forge_levels - 1; l > k; l--) {
        uint32_t j = i - forge_first[k]; /* i's ancestor at level l − 1, its index there */
        for (uint32_t m = k; m + 1 < l; m++) {
            j /= FORGE_ITEMS;
        }
        uint64_t h = 0;
        memcpy(&h, forge_rd(forge_item(x, home, 0)) + 40 * (j % FORGE_ITEMS) + 32, 8);
        check(h <= 1, "a free-space entry's home");
        home = (uint32_t)h;
        x = forge_first[l - 1] + j;
    }
    check(x == i, "an item's home found from the top");
    return home;
}

static int forge_bit(uint64_t p) {
    uint32_t i = (uint32_t)(p / FORGE_BITS);
    uint64_t w = 0;
    memcpy(&w, forge_rd(forge_item(i, forge_home(i, 0), 0)) + (p % FORGE_BITS) / 64 * 8, 8);
    return (int)(w >> (p % 64) & 1);
}

/* Page p marked in use, or free, in the view's bitmap: its bitmap page at
 * both copies of its home, each hash page above it in turn, and the
 * superblock's free_hash and free_pages. */
static void forge_mark(uint64_t p, int used) {
    check(forge_bit(p) != used, "a page forged in use was free, or free in use");
    uint32_t x = (uint32_t)(p / FORGE_BITS);
    uint32_t home = forge_home(x, 0);
    uint8_t* b = forge_wr(forge_item(x, home, 0));
    uint64_t w = 0;
    memcpy(&w, b + (p % FORGE_BITS) / 64 * 8, 8);
    w ^= 1ull << (p % 64);
    memcpy(b + (p % FORGE_BITS) / 64 * 8, &w, 8);
    memcpy(forge_wr(forge_item(x, home, 1)), b, PAGE);
    for (uint32_t k = 0; k + 1 < forge_levels; k++) {
        uint32_t j = x - forge_first[k];
        uint32_t up = forge_first[k + 1] + j / FORGE_ITEMS;
        uint32_t uh = forge_home(up, k + 1);
        uint8_t* u = forge_wr(forge_item(up, uh, 0));
        sha256(forge_rd(forge_item(x, home, 0)), PAGE, u + 40 * (j % FORGE_ITEMS));
        memcpy(forge_wr(forge_item(up, uh, 1)), u, PAGE);
        x = up;
        home = uh;
    }
    uint8_t  h[HASH];
    uint64_t zeros = forge_sb_get(SB_FREE + 40) + (used ? (uint64_t)-1 : 1);
    sha256(forge_rd(forge_item(x, home, 0)), PAGE, h);
    forge_sb_put(SB_FREE, h, HASH);
    forge_sb_put(SB_FREE + 40, &zeros, 8);
}

/* A run of n pages in one extent, that of page other when same and
 * another when not (other dev_pages for any), that the last verify found
 * nothing at and the view's bitmap has free: marked in use, its first
 * page. */
static uint64_t forge_take(uint32_t n, uint64_t other, int same) {
    uint64_t end = dev_pages - 2 - 4 * (uint64_t)forge_items;
    for (uint64_t p = 2; p + n <= end; p++) {
        if ((p / BLOCK == other / BLOCK) != same || p % BLOCK + n > BLOCK) {
            continue;
        }
        uint32_t k = 0;
        while (k < n && reach[p + k].kind == 0 && !forge_bit(p + k)) {
            k++;
        }
        if (k == n) {
            for (k = 0; k < n; k++) {
                forge_mark(p + k, 1);
            }
            return p;
        }
    }
    check(0, "free pages to forge into");
    return 0;
}

static int forge_zero_at(const struct ostore_ptr* x, uint32_t level) {
    return memcmp(x->hash, zero_hash[level], HASH) == 0;
}

static void forge_zero(struct ostore_ptr* x, uint32_t level) {
    memset(x, 0, sizeof *x);
    memcpy(x->hash, zero_hash[level], HASH);
}

/* A sparse entry's size: 56 bytes in form 5, 64 in form 6. */
static uint32_t forge_es(uint32_t form) {
    return form == OSTORE_FORM_SPARSE2 ? 56 : 64;
}

/* A node of level level in form 5, 6 or 3 into out (docs/store.md, "A
 * node as stored"): its length in bytes. */
static uint32_t forge_encode(const struct fnode* n, uint32_t level, uint32_t form, uint8_t* out) {
    if (form == OSTORE_FORM_UPPER_DENSE) {
        for (uint32_t i = 0; i < BLOCK; i++) {
            const struct ostore_ptr* c = &n->c[i];
            memcpy(out + 32 * i, c->hash, HASH);
            memcpy(out + 16384 + 8 * i, &c->place[0], 8);
            memcpy(out + 20480 + 8 * i, &c->place[1], 8);
            memcpy(out + 24576 + 8 * i, &c->check, 8);
        }
        return OSTORE_NODE_PAGES * PAGE;
    }
    uint32_t es = forge_es(form);
    uint32_t k = 0;
    memset(out, 0, PAGE);
    for (uint32_t i = 0; i < BLOCK; i++) {
        const struct ostore_ptr* c = &n->c[i];
        if (forge_zero_at(c, level - 1)) {
            continue;
        }
        check(k < PAGE / es, "a sparse node's entries fit its page");
        uint8_t* e = out + k++ * es;
        uint16_t idx = (uint16_t)i;
        memcpy(e, &idx, 2);
        memcpy(e + 8, &c->place[0], 8);
        memcpy(e + 16, &c->place[1], 8);
        if (form == OSTORE_FORM_UPPER_SPARSE) {
            memcpy(e + 24, &c->check, 8);
        }
        memcpy(e + es - HASH, c->hash, HASH);
    }
    return PAGE;
}

static void forge_decode(const uint8_t* b, uint32_t level, uint32_t form, struct fnode* n) {
    uint32_t es = forge_es(form);
    for (uint32_t i = 0; i < BLOCK; i++) {
        forge_zero(&n->c[i], level - 1);
    }
    for (uint32_t k = 0; k < PAGE / es && !all_zero(b + k * es, es); k++) {
        const uint8_t* e = b + k * es;
        uint16_t       idx = 0;
        memcpy(&idx, e, 2);
        check(idx < BLOCK, "a sparse entry's index");
        struct ostore_ptr* c = &n->c[idx];
        memcpy(&c->place[0], e + 8, 8);
        memcpy(&c->place[1], e + 16, 8);
        if (form == OSTORE_FORM_UPPER_SPARSE) {
            memcpy(&c->check, e + 24, 8);
        }
        memcpy(c->hash, e + es - HASH, HASH);
    }
}

/* A node's hash, of its 512 children's hashes, and its check, the first 8
 * bytes of the hash of its len bytes as stored, into x. */
static void forge_sums(
    const struct fnode* n, const uint8_t* b, uint32_t len, struct ostore_ptr* x) {
    struct sha256 st2;
    uint8_t       d[HASH];
    sha256_init(&st2);
    for (uint32_t i = 0; i < BLOCK; i++) {
        sha256_update(&st2, n->c[i].hash, HASH);
    }
    sha256_final(&st2, x->hash);
    sha256(b, len, d);
    memcpy(&x->check, d, 8);
}

/* The node x names, of level level, into n through the view: one sparse
 * page of its level's form, its two copies the same bytes, which decode
 * and encode again to themselves and give x's hash and check. */
static void forge_load(const struct ostore_ptr* x, uint32_t level, struct fnode* n) {
    uint32_t form = forge_form(x->place[0]);
    check(
        form == (level == 1 ? OSTORE_FORM_SPARSE2 : OSTORE_FORM_UPPER_SPARSE)
            && forge_form(x->place[1]) == form,
        "a node of object 0 or 1 one page of its level's form");
    const uint8_t*    b = forge_rd(forge_pg(x->place[0]));
    struct ostore_ptr y = *x;
    check(memcmp(b, forge_rd(forge_pg(x->place[1])), PAGE) == 0, "a node's copies the same bytes");
    forge_decode(b, level, form, n);
    forge_encode(n, level, form, forge_bytes);
    check(memcmp(forge_bytes, b, PAGE) == 0, "a node encoded again to the bytes stored");
    forge_sums(n, b, PAGE, &y);
    check(
        memcmp(y.hash, x->hash, HASH) == 0 && y.check == x->check,
        "a node's hash and check the ones its pointer holds");
}

/* n, of level level, in form at pages at[0] and at[1] of the view: x
 * its pointer. */
static void forge_put(
    const struct fnode* n,
    uint32_t            level,
    uint32_t            form,
    const uint64_t      at[2],
    struct ostore_ptr*  x) {
    uint32_t len = forge_encode(n, level, form, forge_bytes);
    for (uint32_t c = 0; c < 2; c++) {
        for (uint32_t k = 0; k < len / PAGE; k++) {
            memcpy(forge_wr(at[c] + k), forge_bytes + (uint64_t)k * PAGE, PAGE);
        }
        x->place[c] = (uint64_t)form << 60 | at[c];
    }
    forge_sums(n, forge_bytes, len, x);
}

/* n at two places taken, in different extents, or in one when same. */
static void forge_store(
    const struct fnode* n, uint32_t level, uint32_t form, int same, struct ostore_ptr* x) {
    uint32_t len = form == OSTORE_FORM_UPPER_DENSE ? OSTORE_NODE_PAGES : 1;
    uint64_t at[2];
    at[0] = forge_take(len, dev_pages, 0);
    at[1] = forge_take(len, at[0], same);
    forge_put(n, level, form, at, x);
}

/* A page of bytes b at two places taken: x its pointer. */
static void forge_page(const uint8_t* b, struct ostore_ptr* x) {
    memset(x, 0, sizeof *x);
    x->place[0] = forge_take(1, dev_pages, 0);
    x->place[1] = forge_take(1, x->place[0], 0);
    memcpy(forge_wr(x->place[0]), b, PAGE);
    memcpy(forge_wr(x->place[1]), b, PAGE);
    sha256(b, PAGE, x->hash);
}

static uint32_t forge_fan(uint32_t l) {
    return l == 1 ? FORGE_FAN1 : FORGE_FAN;
}

/* Of an object 0 or 1 of size table pages, its nodes at level l; its
 * pages at level 0. */
static uint64_t forge_count(uint64_t size, uint32_t l) {
    for (uint32_t k = 1; k <= l; k++) {
        size = (size + forge_fan(k) - 1) / forge_fan(k);
    }
    return size;
}

/* The pointer at level l, position pos, of the tree under top, of height
 * h, read through the view. */
static void forge_find(
    const struct ostore_ptr* top, uint64_t h, uint32_t l, uint64_t pos, struct ostore_ptr* out) {
    uint64_t          at[OSTORE_LEVELS + 1];
    struct ostore_ptr x = *top;
    check(l <= h && h <= OSTORE_LEVELS, "a level of the tree");
    at[l] = pos;
    for (uint32_t k = l + 1; k <= h; k++) {
        at[k] = at[k - 1] / forge_fan(k);
    }
    check(at[h] == 0, "a position under the top");
    for (uint32_t k = (uint32_t)h; k > l; k--) {
        forge_load(&x, k, &forge_walk);
        x = forge_walk.c[at[k - 1] % forge_fan(k)];
    }
    *out = x;
}

/* Object w's top, height and size through the view: the superblock's, or
 * record 1's in object 0's table page 0. */
static void forge_top(int w, struct ostore_ptr* top, uint64_t* h, uint64_t* size) {
    const uint8_t* sb = forge_rd(forge_sb());
    memcpy(top, sb + SB_OBJECTS, sizeof *top);
    memcpy(h, sb + SB_HEIGHT, 8);
    memcpy(size, sb + SB_SIZE, 8);
    if (w == 1) {
        struct ostore_ptr p;
        uint8_t           x[HASH];
        forge_find(top, *h, 0, 0, &p);
        const uint8_t* r = forge_rd(forge_pg(p.place[0]));
        sha256(r, PAGE, x);
        check(memcmp(x, p.hash, HASH) == 0, "table page 0 its hash's");
        memcpy(size, r + REC1 + 24, 8);
        memcpy(h, r + REC1 + 40, 8);
        memcpy(top, r + REC1 + 48, sizeof *top);
    }
}

/* The pointer at level l, position pos, of object w, made x: each node
 * above it encoded again in place with its child's new pointer, up to the
 * top, which the superblock takes, or for object 1 record 1, whose page
 * is then set in object 0 the same way. */
static void forge_set(int w, uint32_t l, uint64_t pos, const struct ostore_ptr* x) {
    struct ostore_ptr top;
    struct ostore_ptr cur = *x;
    uint64_t          h = 0;
    uint64_t          size = 0;
    forge_top(w, &top, &h, &size);
    for (uint32_t k = l + 1; k <= h; k++) {
        struct ostore_ptr px;
        forge_find(&top, h, k, pos / forge_fan(k), &px);
        forge_load(&px, k, &forge_up);
        forge_up.c[pos % forge_fan(k)] = cur;
        uint64_t at[2] = { forge_pg(px.place[0]), forge_pg(px.place[1]) };
        forge_put(&forge_up, k, forge_form(px.place[0]), at, &cur);
        pos /= forge_fan(k);
    }
    if (w == 0) {
        forge_sb_put(SB_OBJECTS, &cur, sizeof cur);
        return;
    }
    struct ostore_ptr p0;
    forge_top(0, &top, &h, &size);
    forge_find(&top, h, 0, 0, &p0);
    uint8_t* b = forge_wr(forge_pg(p0.place[0]));
    memcpy(b + REC1 + 48, &cur, sizeof cur);
    memcpy(forge_wr(forge_pg(p0.place[1])), b, PAGE);
    sha256(b, PAGE, p0.hash);
    forge_set(0, 0, 0, &p0);
}

/* The two places of a page or a sparse node released. */
static void forge_free(const struct ostore_ptr* x) {
    forge_mark(forge_pg(x->place[0]), 0);
    forge_mark(forge_pg(x->place[1]), 0);
}

/* What x, of level level, holds released: its places, and a level-1
 * node's pages. */
static void forge_drop(const struct ostore_ptr* x, uint32_t level) {
    check(level <= 1, "a child dropped of level 0 or 1");
    if (level == 1) {
        forge_load(x, 1, &forge_aux);
        for (uint32_t i = 0; i < BLOCK; i++) {
            if (!forge_zero_at(&forge_aux.c[i], 0)) {
                forge_free(&forge_aux.c[i]);
            }
        }
    }
    forge_free(x);
}

/* A child of a node of level l of object 0 or 1 that its tree would hold
 * at a position it uses: a page of bytes, or a level-1 node of one. */
static void forge_child(uint32_t l, struct ostore_ptr* x) {
    uint8_t b[PAGE];
    page_fill(b, 0xF00D + l);
    if (l == 1) {
        forge_page(b, x);
        return;
    }
    check(l == 2, "a child forged under level 2 at most");
    for (uint32_t i = 0; i < BLOCK; i++) {
        forge_zero(&forge_aux.c[i], 0);
    }
    forge_page(b, &forge_aux.c[0]);
    forge_store(&forge_aux, 1, OSTORE_FORM_SPARSE2, 0, x);
}

static uint32_t forge_first_child(const struct fnode* n, uint32_t l) {
    for (uint32_t i = 0; i < BLOCK; i++) {
        if (!forge_zero_at(&n->c[i], l - 1)) {
            return i;
        }
    }
    check(0, "a node with a child");
    return 0;
}

/* The last node of level l of object w forged as how says, idx the child
 * of F_CHILD; then the view opened: refused as corrupt, or for F_SAME
 * opened, verified and every object found. Nothing may be reported. */
static void forge_case(int w, uint32_t l, uint32_t how, uint32_t idx, const char* what) {
    snprintf(forge_what, sizeof forge_what, "forge: object %d, level %u: %s", w, l, what);
    phase = forge_what;
    forge_clear();
    struct ostore_ptr top;
    struct ostore_ptr x;
    struct ostore_ptr nw;
    uint64_t          h = 0;
    uint64_t          size = 0;
    forge_top(w, &top, &h, &size);
    uint64_t pos = forge_count(size, l) - 1;
    forge_find(&top, h, l, pos, &x);
    forge_load(&x, l, &forge_node);
    uint32_t form = l == 1 ? OSTORE_FORM_SPARSE2 : OSTORE_FORM_UPPER_SPARSE;
    uint32_t c = forge_first_child(&forge_node, l);
    if (how == F_CHILD) {
        check(forge_zero_at(&forge_node.c[idx], l - 1), "a child forged where there is none");
        forge_child(l, &forge_node.c[idx]);
    } else if (how == F_NOWHERE) {
        forge_drop(&forge_node.c[c], l - 1);
        forge_node.c[c].place[0] = 0;
        forge_node.c[c].place[1] = 0;
        forge_node.c[c].check = 0;
    } else if (how == F_DENSE) {
        form = OSTORE_FORM_UPPER_DENSE;
    } else if (l == 1) { /* the control moves a page too, as a child forged is made */
        struct ostore_ptr moved;
        forge_page(forge_rd(forge_pg(forge_node.c[c].place[0])), &moved);
        forge_free(&forge_node.c[c]);
        forge_node.c[c] = moved;
    }
    forge_store(&forge_node, l, form, how == F_EXTENT, &nw);
    forge_free(&x);
    forge_set(w, l, pos, &nw);
    reports_allowed = 0;
    int64_t e = ostore_open(&vst, &dview, dev_pages);
    if (how == F_SAME) {
        check(e == 0, "the control opens");
        check(ostore_verify(&vst, vreach, 1) == 0, "the control verifies");
        index_check(&vst, index_made);
        check(
            memcmp(&vst.table_top, &st.table_top, sizeof st.table_top) != 0,
            "the control is a store forged");
    } else {
        check(e == OSTORE_E_CORRUPT, "the forged node refused as corrupt");
    }
    forge_clear();
}

/* Objects 0 and 1 of two levels each, the last level-1 node of each
 * holding fewer than 73 table pages, forged, the controls first. */
static void forge(void) {
    index_grow(114, 2400, 0, 0);
    phase = "forge";
    check(ostore_verify(&st, reach, 0) == 0, "the store to forge verifies");
    forge_layout();
    forge_buf = malloc((uint64_t)FORGE_PAGES * PAGE);
    check(forge_buf != NULL, "the forge's pages");
    for (int w = 0; w < 2; w++) {
        uint64_t size = w ? st.table.rec[1].size : st.table_size;
        uint32_t last = (uint32_t)(size % FORGE_FAN1); /* the last level-1 node's pages */
        uint32_t nodes = (uint32_t)forge_count(size, 1);
        check(
            forge_count(size, 2) == 1 && nodes > 1 && last != 0,
            "objects 0 and 1 of two levels, the last level-1 node not full");
        forge_case(w, 1, F_SAME, 0, "the control, a level-1 node and a page moved");
        forge_case(w, 2, F_SAME, 0, "the control, the top moved");
        forge_case(w, 1, F_CHILD, last, "a child past the last table page");
        forge_case(w, 1, F_CHILD, FORGE_FAN1, "a child at index 73");
        forge_case(w, 1, F_CHILD, BLOCK - 1, "a child at index 511");
        forge_case(w, 2, F_CHILD, nodes, "a child past the last level-1 node");
        forge_case(w, 2, F_CHILD, FORGE_FAN, "a child at index 64");
        forge_case(w, 2, F_CHILD, BLOCK - 1, "a child at index 511");
        forge_case(w, 2, F_DENSE, 0, "the top stored dense, form 3");
        forge_case(w, 1, F_NOWHERE, 0, "a page named by its hash with no place");
        forge_case(w, 2, F_NOWHERE, 0, "a level-1 node named by its hash with no place");
        forge_case(w, 2, F_EXTENT, 0, "the top's two copies in one extent");
    }
    free(forge_buf);
}

/* ---- Deleting --------------------------------------------------------- */

/* The store verified, with nothing changed since a flush; the pages of
 * objects 0 and 1 and of their nodes counted; with none, no page and no
 * node of any other object is reached. */
static uint64_t own_pages(int none) {
    phase = "verify";
    check(!st.changed && ostore_verify(&st, reach, 0) == 0, "the store verifies");
    uint64_t own = 0;
    for (uint64_t p = 0; p < dev_pages; p++) {
        const struct ostore_reach* r = &reach[p];
        int theirs = r->kind == OSTORE_AT_PAGE || (r->kind == OSTORE_AT_NODE && r->record >= 2);
        check(!none || !theirs, "a page of an object left when every object is gone");
        own += r->kind == OSTORE_AT_RECORD || (r->kind == OSTORE_AT_NODE && r->record < 2);
    }
    return own;
}

/* Block block of the model's object k committed: every every-th of its
 * pages new, the others as they were. 7 leaves a sparse node, 3 a dense
 * one, and 1 a block written whole. */
static void m_write(uint32_t k, uint64_t block, uint32_t every) {
    struct mobj* o = &live.o[k];
    picks[0].obj = k;
    picks[0].slot = slot_at(o, block);
    check(picks[0].slot < MODEL_BLOCKS, "a block the model holds");
    const struct mblock* b = &o->b[picks[0].slot];
    for (uint32_t i = 0; i < BLOCK; i++) {
        int fresh = i % every == 0 && block * BLOCK + i < o->size;
        picks[0].seed[i] = fresh ? rnd() | 1 : b->seed[i];
    }
    uint64_t before = stat_full;
    m_commit(1);
    check(stat_full == before, "a directed commit has room");
}

/* A one-page edit turns a whole extent into a dense leaf. The clone
 * still owns the old page and shares every other page with the writer. */
static void shared_whole(void) {
    fresh(262);
    phase = "replace a shared whole block";
    check(m_create(BLOCK, 0) == 2, "a one-block object");
    m_write(0, 0, 1);
    struct ostore_ptr whole = st.table.rec[2].top;
    check(forge_form(whole.place[0]) == OSTORE_FORM_WHOLE, "a whole extent");
    check(m_clone(0) == 3, "clone the extent");
    op_flush(0);

    uint64_t free_before = st.free_pages;
    m_write(0, 0, BLOCK);
    struct ostore_ptr leaf = st.table.rec[2].top;
    check(forge_form(leaf.place[0]) == OSTORE_FORM_DENSE1, "a dense replacement");
    check(free_before - st.free_pages == 11 && !st.next_pages, "one page and two five-page nodes");
    uint64_t first = forge_pg(whole.place[0]);
    for (uint32_t i = 0; i < BLOCK; i++)
        check((nodes[0].place[i] == first + i) == (i != 0), "only page zero moved");

    free_before = st.free_pages;
    uint64_t generation = st.generation;
    m_commit(1); /* the same bytes again */
    check(st.generation == generation + 1, "unchanged write advances generation");
    check(!memcmp(&leaf, &st.table.rec[2].top, sizeof leaf), "unchanged leaf kept");
    check(st.free_pages == free_before && !st.next_pages, "no allocation or release");
    op_flush(0);

    picks[0].obj = 1;
    memset(picks[0].seed, 0, sizeof picks[0].seed);
    m_commit(1);
    check(st.next_pages == 1, "clearing the clone releases only its page zero");
    op_flush(0);
    op_reopen();
}

/* Cut the real journal on both sides of every sync. The old and new
 * free counts come from the expected leaf costs, independently of the
 * allocator's count and of the superblock it wrote. */
static void leaf_cuts(
    uint64_t block, uint64_t before, uint64_t after, uint8_t old, uint8_t published) {
    uint64_t generation = st.flushed;
    ostore_flush_write(&st);
    check(!j_over && j_nsync == (st.fl_both ? 4 : 2), "every sync journaled");
    for (uint32_t i = 0; i < j_nsync; i++) {
        for (uint32_t pass = 0; pass < 3; pass++) {
            int sb = view_build(j_sync[i] - (pass != 0), pass == 2);
            check(ostore_open(&vst, &dview, dev_pages) == 0, "leaf cut opens");
            check(vst.flushed == (sb ? st.fl_gen : generation), "generation at a sync cut");
            check(vst.free_pages == (sb ? after : before), "exact free count at a sync cut");
            check(
                !vst.pin_words && !vst.temporary_pages && !ostore_verify(&vst, vreach, 1),
                "leaf cut verifies");
            check(ostore_block_read(&vst, 2, block, readbuf, &nodes[0]) == 0, "recovered leaf");
            check(readbuf[0] == (sb ? published : old), "only the published edit recovered");
            view_clear();
            stat_cuts++;
            stat_drops += pass == 2;
        }
    }
    check(ostore_flush_end(&st) == st.fl_gen, "leaf flush ends");
    journal_reset();
}

static int64_t stage(
    struct ostore_private* work, uint64_t rec, uint64_t block, const uint8_t* src) {
    struct ostore_pair pair;
    if (!ostore_reserve_work(&st, &pair, 1, OSTORE_RUN_PAGES))
        return OSTORE_E_FULL;
    if (!work->rec)
        check(!ostore_block_read(&st, rec, block, readbuf, &nodes[0]), "read committed base");
    struct ostore_target spill = { &pair, work, OSTORE_SPILL };
    int64_t              e = ostore_stage(&st, rec, block, src, NULL, &nodes[0], spill);
    if (e < 0)
        ostore_return_work(&st, &pair, 1, OSTORE_RUN_PAGES);
    return e;
}

static void publish_plan(void) {
    check(!ostore_decide(&st, 1, 0), "publish the plan");
    for (unsigned i = 0; !ostore_plan_step(&st); i++)
        check(i <= st.bitmap_pages + OSTORE_PLAN_ROOTS, "finish the plan");
}

static void private_leaves(void) {
    fresh_on(263, 2 * SMALL_PAGES, SMALL_PAGES);
    check(m_create(BLOCK, 0) == 2 && m_create(BLOCK, 0) == 3, "two Spaces");
    m_write(0, 0, 1);
    check(m_clone(0) == 4, "a clone keeps the entire original extent");
    op_flush(0);
    phase = "private leaves";
    uint64_t              free = st.free_pages;
    uint64_t              gen = st.generation;
    struct ostore_private a = { 0 }, b = { 0 };
    check(!ostore_block_read(&st, 2, 0, srcbuf, &nodes[0]), "the original block");
    uint8_t old = srcbuf[0];
    check(!stage(&a, 2, 0, srcbuf) && !st.temporary_pages, "unchanged");
    srcbuf[0] ^= 1;
    struct ostore_pair reserve;
    check(ostore_reserve_work(&st, &reserve, 1, OSTORE_RUN_PAGES), "reserve for retry");
    struct ostore_target retry = { &reserve, &a, OSTORE_SPILL };
    struct ostore_pair   before = reserve;
    nodes[1] = nodes[0];
    uint64_t bad = nodes[0].place[0] * PAGE;
    dmain.mem[bad] ^= 1;
    reports_allowed = 1;
    uint64_t changed[BLOCK / 64] = { 1 };
    check(
        ostore_stage(&st, 2, 0, srcbuf, changed, &nodes[0], retry) == OSTORE_E_IO
            && !memcmp(&nodes[0], &nodes[1], sizeof nodes[0])
            && !memcmp(&reserve, &before, sizeof reserve) && st.promised == OSTORE_RUN_PAGES
            && st.free_pages == free - 2 * OSTORE_NODE_PAGES && a.rec == 2,
        "a damaged base preserves the cache, private leaf and reservation");
    reports_allowed = 0;
    dmain.mem[bad] ^= 1;
    check(
        !ostore_stage(&st, 2, 0, srcbuf, changed, &nodes[0], retry) && st.temporary_pages == 11
            && !ostore_reload(&st, &a, readbuf, &nodes[1])
            && !memcmp(&nodes[0], &nodes[1], sizeof nodes[0])
            && !memcmp(srcbuf, readbuf, BLOCK_BYTES),
        "retry borrows 511 pages and refills the retained frame's node");
    srcbuf[0] ^= 2;
    check(!stage(&a, 2, 0, srcbuf) && st.free_pages == free - 11, "overwrite");
    check(
        !ostore_reload(&st, &a, readbuf, &nodes[0]) && !memcmp(srcbuf, readbuf, BLOCK_BYTES),
        "reload replacement");
    uint64_t page = nodes[0].place[0];
    for (uint32_t i = 0; i < BLOCK; i++) {
        uint64_t p = nodes[0].place[i];
        check((st.live[p / 64] >> (p % 64)) & 1, "every place live");
        check(((st.temporary[p / 64] >> (p % 64)) & 1) == (i == 0), "borrowed pages stay public");
    }
    struct ostore_plan plan;
    check(ostore_reserve_work(&st, NULL, 0, OSTORE_OWED(1)), "reserve record");
    for (uint32_t i = 0; i < 2; i++) {
        check(!ostore_reload(&st, &a, NULL, &nodes[1]), "check every borrowed page");
        if (!i) {
            nodes[1].place[1] = nodes[1].place[2];
            ostore_plan_begin(&st, &plan);
            ostore_tx_object(&st, 2, NULL, 0);
            check(
                ostore_tx_adopt(&st, 0, &a, &nodes[1]) == OSTORE_E_INVALID
                    && ostore_decide(&st, 1, 0) == OSTORE_E_IO && ostore_plan_step(&st),
                "reject borrowing from another position before marking");
            dmain.mem[nodes[0].place[1] * PAGE] ^= 1;
            reports_allowed = 1;
            check(ostore_reload(&st, &a, NULL, &nodes[1]) == OSTORE_E_IO, "damaged borrowed page");
            reports_allowed = 0;
            dmain.mem[nodes[0].place[1] * PAGE] ^= 1;
        }
    }
    ostore_return_work(&st, NULL, 0, OSTORE_OWED(1));
    check(st.free_pages == free - 11 && !st.next_pages && st.generation == gen, "exact refusal");
    /* Damage after reload must still be detected in preparation. */
    dmain.mem[page * PAGE] ^= 1;
    reports_allowed = 1;
    check(ostore_reload(&st, &a, readbuf, &nodes[0]) == OSTORE_E_IO, "no fallback on corruption");
    check(
        ostore_reload(&st, &a, NULL, &st.scratch) == OSTORE_E_IO && st.generation == gen
            && a.rec == 2,
        "corrupt owned page refuses preparation");
    reports_allowed = 0;
    dmain.mem[page * PAGE] ^= 1;
    ostore_abandon(&st, &a);
    check(st.free_pages == free && !st.temporary_pages && !st.next_pages, "abort");
    check(!stage(&a, 2, 0, srcbuf), "stage again");
    uint8_t edited = srcbuf[0];
    check(!ostore_flush_begin(&st) && st.generation == gen, "no publication from staging");

    m_write(1, 0, BLOCK);
    check(flush_begin() > gen, "unrelated commit");
    leaf_cuts(0, free, free - 3, old, old);
    free -= 3;
    check(st.free_pages == free - 11 && st.temporary_pages == 11, "still held after sync");

    uint64_t end = st.area_end;
    check(!ostore_expand(&st, dev_pages), "grow with a private leaf");
    uint64_t grown = free + st.area_end - end;
    check(flush_begin() != 0, "two fronts");
    leaf_cuts(0, free, grown, old, old);
    check(
        st.free_pages == grown - 11 && !ostore_reload(&st, &a, readbuf, &nodes[0])
            && readbuf[0] == edited,
        "growth preserved the hold");

    memset(srcbuf, 0, BLOCK_BYTES);
    check(!stage(&b, 3, 0, srcbuf) && !b.leaf.place[0], "private zero");
    memset(srcbuf, 7, BLOCK_BYTES);
    check(
        !stage(&b, 3, 0, srcbuf) && st.temporary_pages == 11 + BLOCK,
        "a second Space holds a private extent");
    uint32_t bitmap = (uint32_t)(forge_pg(a.leaf.place[0]) / OSTORE_BITMAP_BITS);
    check(ostore_grow(&st, 2, BLOCK) == 2 * BLOCK, "a taller path around the base");
    check(flush_begin() != 0, "freeze the old roots and allocation map");
    struct ostore_pair path;
    check(ostore_reserve_work(&st, &path, 1, OSTORE_OWED(1)), "reserve the taller path");
    ostore_plan_begin(&st, &plan);
    ostore_tx_object(&st, 2, &path, 1);
    check(!ostore_tx_adopt(&st, 0, &a, NULL), "promote inside the older flush");
    publish_plan();
    ostore_consumed(&st, &a);
    check(st.bitmap_dirty[bitmap], "promotion dirties the bitmap again");
    check(!a.rec && st.temporary_pages == BLOCK, "only the selected places promoted");
    leaf_cuts(0, grown, grown - 2, old, old);
    check(flush_begin() != 0, "publish the new root");
    leaf_cuts(0, grown - 2, grown - 13, old, edited);
    check(
        !ostore_reload(&st, &b, readbuf, &nodes[0]) && !memcmp(srcbuf, readbuf, BLOCK_BYTES),
        "the other private leaf survived both flushes");
    ostore_abandon(&st, &b);
    check(
        !st.temporary_pages && st.free_pages == grown - 13 && !ostore_verify(&st, reach, 1),
        "after abort the live allocator agrees exactly with recovery");

    /* The held pair, its unused tails and the credits all survive
     * another Space's flush. No new range search on a checked rewrite. */
    struct ostore_pair pair;
    check(ostore_reserve_work(&st, &pair, 1, OSTORE_RUN_PAGES), "prepare");
    struct ostore_pair saved = pair;
    memset(srcbuf, 0, BLOCK_BYTES);
    srcbuf[0] = 9;
    struct ostore_target spill = { &pair, &b, OSTORE_RETAIN };
    check(!ostore_block_read(&st, 3, 0, readbuf, &nodes[0]), "prepared base");
    check(!ostore_stage(&st, 3, 0, srcbuf, NULL, &nodes[0], spill), "spill prepared write");
    uint64_t held = OSTORE_RUN_PAGES + 2 * OSTORE_NODE_PAGES;
    check(st.temporary_pages + st.promised == held, "prepared capacity conserved");
    check(ostore_grow(&st, 4, BLOCK) == 2 * BLOCK && flush_begin(), "flush another Space");
    leaf_cuts(0, grown - 13, grown - 15, edited, edited);
    check(!ostore_reload(&st, &b, readbuf, &nodes[0]) && readbuf[0] == 9, "reload prepared");
    check(
        ostore_resume(&st, &b, &pair, NULL) && !memcmp(&pair, &saved, sizeof pair)
            && st.promised == OSTORE_RUN_PAGES,
        "recover the reserved pair and credits");
    check(!ostore_block_read(&st, 3, 0, readbuf, &nodes[0]), "resume base");
    memset(srcbuf, 8, BLOCK_BYTES);
    check(
        !ostore_stage(&st, 3, 0, srcbuf, NULL, &nodes[0], spill)
            && st.temporary_pages + st.promised == held,
        "prepared whole replacement");
    ostore_abandon(&st, &b);
    check(
        !st.temporary_pages && !st.promised && st.free_pages == grown - 15
            && !ostore_verify(&st, reach, 1),
        "abort returns the entire promise");
}

/* Damage after staging must refuse even an unchanged leaf. Retry with
 * the same reservation, using the second node copy when the first fails. */
static void adopt_spills(void) {
    fresh(283);
    phase = "frozen spill verification";
    check(m_create(BLOCK, 0) == 2, "one block");
    flush_now();
    uint64_t free = st.free_pages;
    memset(srcbuf, 0, BLOCK_BYTES);
    srcbuf[0] = 9;
    enum { SPARSE, UNCHANGED, WHOLE };
    for (unsigned i = SPARSE; i <= WHOLE; i++) {
        struct ostore_private work = { 0 };
        if (i == WHOLE)
            memset(srcbuf, 7, BLOCK_BYTES);
        check(
            !stage(&work, 2, 0, srcbuf) && ostore_reserve_work(&st, NULL, 0, OSTORE_OWED(1)),
            "reserve a sparse, unchanged or whole spill");
        uint64_t pages = i == WHOLE ? BLOCK : 3;
        check(st.temporary_pages == (i == UNCHANGED ? 0 : pages), "private pages");
        uint64_t first = forge_pg(work.leaf.place[0]) * PAGE;
        uint64_t bad = i == SPARSE ? forge_pg(work.leaf.place[1]) * PAGE : nodes[0].place[0] * PAGE;
        struct ostore_private saved = work;
        uint64_t              gen = st.generation, available = st.free_pages;
        uint64_t              temporary = st.temporary_pages, promised = st.promised;
        struct ostore_plan    plan;
        reports_allowed = 1;
        if (i == SPARSE)
            dmain.mem[first] ^= 1;
        dmain.mem[bad] ^= 1;
        check(
            ostore_reload(&st, &work, NULL, &st.scratch) == OSTORE_E_IO,
            "refuse damaged copies or data before entering the publisher");
        check(
            !memcmp(&work, &saved, sizeof work) && st.generation == gen
                && st.free_pages == available && st.temporary_pages == temporary
                && st.promised == promised && !st.next_pages,
            "keep exact ownership");
        dmain.mem[bad] ^= 1;
        reports_n = 0;
        check(!ostore_reload(&st, &work, NULL, &st.scratch), "verify on retry");
        if (i == SPARSE) {
            check(
                reports_n == 1 && report_place[0] == first / PAGE, "fallback during verification");
            dmain.mem[bad] ^= 1;
            ostore_plan_begin(&st, &plan);
            ostore_tx_object(&st, 2, NULL, 0);
            check(
                ostore_tx_adopt(&st, 0, &work, NULL) == OSTORE_E_IO
                    && ostore_decide(&st, 1, 0) == OSTORE_E_IO && ostore_plan_step(&st)
                    && st.free_pages == available && st.promised == promised,
                "refuse two bad node copies after successful verification");
            dmain.mem[bad] ^= 1;
            check(!ostore_reload(&st, &work, NULL, &st.scratch), "check again after late refusal");
        }
        uint64_t data = nodes[0].place[0] * PAGE;
        dmain.mem[data] ^= 1;
        ostore_plan_begin(&st, &plan);
        ostore_tx_object(&st, 2, NULL, 0);
        plan_reads = 0;
        check(!ostore_tx_adopt(&st, 0, &work, NULL), "damage after check escapes installation");
        if (i == UNCHANGED)
            check(!plan_reads, "no inventories for an unchanged spill");
        if (i == WHOLE)
            check(plan_reads == 1, "only the old sparse inventory");
        check(!ostore_decide(&st, 0, 0), "cancel");
        for (unsigned step = 0; !ostore_plan_step(&st); step++)
            check(step < 8, "bounded cancellation");
        check(
            ostore_reload(&st, &work, NULL, &st.scratch) == OSTORE_E_IO && st.generation == gen
                && st.free_pages == available && st.promised == promised
                && st.temporary_pages == temporary && !memcmp(&work, &saved, sizeof work),
            "retry detects damage and preserves exact accounting");
        dmain.mem[data] ^= 1;
        for (unsigned j = 0; j < 5; j++) {
            struct ostore_private wrong = work;
            if (!j)
                wrong.base.check ^= 1;
            if (j == 1)
                wrong.rec++;
            if (j == 2)
                wrong.block++;
            check(!ostore_reload(&st, &work, NULL, &st.scratch), "fresh data check");
            ostore_plan_begin(&st, &plan);
            ostore_tx_object(&st, 2, NULL, 0);
            if (j == 3)
                st.scratch.check ^= 1;
            if (j == 4)
                wrong.leaf.place[1] = 1;
            check(
                ostore_tx_adopt(&st, 0, &wrong, &st.scratch) == OSTORE_E_INVALID
                    && ostore_decide(&st, 1, 0) == OSTORE_E_IO && ostore_plan_step(&st)
                    && !st.next_pages && st.generation == gen,
                "wrong base, record or position");
        }
        check(!ostore_reload(&st, &work, NULL, &st.scratch), "repair and retry");
        reports_n = 0;
        ostore_plan_begin(&st, &plan);
        ostore_tx_object(&st, 2, NULL, 0);
        check(!ostore_tx_adopt(&st, 0, &work, NULL), "retry the same spill");
        if (i == SPARSE) {
            check(
                reports_n == 1 && report_place[0] == first / PAGE, "fallback during installation");
            dmain.mem[first] ^= 1;
        }
        dmain.mem[data] ^= 1;
        publish_plan();
        ostore_consumed(&st, &work);
        check(
            ostore_block_read(&st, 2, 0, readbuf, &nodes[1]) == OSTORE_E_IO,
            "first verified committed read detects damage after the check");
        dmain.mem[data] ^= 1;
        reports_allowed = 0;
        check(
            st.generation == gen + 1 && st.table.rec[2].generation == gen + (i != UNCHANGED),
            "unchanged advances only the store");
        flush_now();
        check(
            !st.promised && !st.temporary_pages && st.free_pages == free - pages
                && !ostore_verify(&st, reach, 1),
            "exactly the published leaf remains");
    }
}

/* The same upper nodes serve adjacent holes. A failed replacement can
 * clobber the decoded node, so retrying the old group must read it again. */
static void scan_groups(void) {
    struct ostore_scan scan = { 0 };
    uint64_t           pages[BLOCK / 64];
    plan_reads = 0;
    check(
        !ostore_block_pages(&st, 2, 16, pages, &scan) && !pages[0] && plan_reads == 2,
        "read both upper levels");
    check(
        !ostore_block_pages(&st, 2, 17, pages, &scan) && pages[0] == 1 && plan_reads == 3,
        "read only the sparse leaf");
    reports_allowed = 1;
    bad_read = 4;
    check(
        ostore_block_pages(&st, 2, 17, pages, &scan) == OSTORE_E_IO && plan_reads == 5,
        "check the leaf again even with a verified parent");
    check(
        ostore_block_pages(&st, 2, 620, pages, &scan) == OSTORE_E_IO && plan_reads == 7,
        "both copies of the next group failed");
    bad_read = reports_allowed = 0;
    check(
        !ostore_block_pages(&st, 2, 17, pages, &scan) && pages[0] == 1 && plan_reads == 9,
        "reread the displaced parent and leaf");
}

/* Two changing relatives, three different level-two groups. Leave an
 * older revision pinned across the flush, then compare with recovery. */
static void stream_relatives(void) {
    fresh(274);
    phase = "streamed replacements";
    check(m_create(1401 * BLOCK, 0) == 2, "three groups");
    m_write(0, 17, BLOCK);
    m_write(0, 620, BLOCK);
    m_write(0, 1400, BLOCK);
    check(m_clone(0) == 3, "shared tree");
    scan_groups();
    op_flush(0);
    uint64_t           free = st.free_pages;
    struct ostore_pin  pin = { 0 };
    struct ostore_hold holds[8];
    check(!ostore_pin(&st, 2, 1400, &pin, holds, 8), "pin the shared discard");
    struct ostore_private work = { 0 };
    memset(srcbuf, 0, BLOCK_BYTES);
    srcbuf[0] = 90;
    check(!stage(&work, 2, 620, srcbuf), "spill the middle group");
    struct ostore_pair path[4], other[2], leaf;
    check(
        ostore_reserve_work(&st, path, 4, OSTORE_OWED(1))
            && ostore_reserve_work(&st, other, 2, OSTORE_OWED(1))
            && ostore_reserve_work(&st, &leaf, 1, OSTORE_RUN_PAGES),
        "two paths and one data write");
    check(!ostore_block_read(&st, 2, 17, srcbuf, &nodes[0]), "resident base");
    uint8_t old = srcbuf[0];
    srcbuf[0] ^= 1;
    struct ostore_plan    plan;
    struct ostore_private first = { 0 };
    struct ostore_target  target = { &leaf, &first, OSTORE_RETAIN };
    check(!ostore_stage(&st, 2, 17, srcbuf, NULL, &nodes[0], target), "first group");
    check(!ostore_reload(&st, &work, NULL, &st.scratch), "check second group");
    ostore_plan_begin(&st, &plan);
    ostore_tx_object(&st, 2, path, 4);
    check(!ostore_tx_adopt(&st, 17, &first, &nodes[0]), "first group cached");
    check(!ostore_tx_adopt(&st, 620, &work, NULL), "second group");
    check(!ostore_tx_discard(&st, 2, 1400), "last group");
    ostore_tx_object(&st, 3, other, 2);
    check(!ostore_tx_discard(&st, 3, 1400), "last owner discards");
    publish_plan();
    ostore_consumed(&st, &first);
    ostore_consumed(&st, &work);
    check(!st.promised && !st.temporary_pages, "all promises spent");
    /* Two new leaves, two groups and two roots cost 14. The old root,
     * discarded group and discarded leaf return 7, of which 3 are pinned. */
    check(st.free_pages == free - 14 && st.next_pages == 7 && flush_begin(), "exact releases");
    leaf_cuts(17, free, free - 7, old, srcbuf[0]);
    check(st.free_pages == free - 10 && st.temporary_pages == 3, "pin holds just the leaf");
    check(!ostore_block_read(&st, 2, 620, readbuf, &nodes[0]) && readbuf[0] == 90, "adopted");
    for (uint64_t rec = 2; rec <= 3; rec++)
        check(!ostore_block_read(&st, rec, 1400, readbuf, &nodes[0]) && !readbuf[0], "discarded");
    ostore_unpin(&st, &pin);
    check(st.free_pages == free - 7 && !ostore_verify(&st, reach, 1), "live agrees with recovery");
}

static void private_full(void) {
    fresh(264);
    phase = "private leaf allocation failure";
    enum { COUNT = SMALL_PAGES / BLOCK };
    struct ostore_private work[COUNT] = { 0 };
    check(m_create(COUNT * BLOCK, 0) == 2, "space to fill the device");
    check(m_create(BLOCK, 0) == 3, "one whole extent to retire");
    m_write(1, 0, 1);
    flush_now();
    journaling = 0;
    struct ostore_pin  pin = { 0 };
    struct ostore_hold words[8];
    uint64_t           p = forge_pg(st.table.rec[3].top.place[0]) * PAGE;
    dmain.mem[p] ^= 1;
    reports_allowed = 1;
    check(
        ostore_pin(&st, 3, 0, &pin, words, 8) == OSTORE_E_IO && !st.pin_words,
        "eager verification refuses a damaged extent");
    reports_allowed = 0;
    dmain.mem[p] ^= 1;
    check(!ostore_pin(&st, 3, 0, &pin, words, 8), "pin the extent");
    memset(srcbuf, 0, BLOCK_BYTES);
    struct test_path   path;
    struct ostore_pair pair;
    check(
        begin_one(3, &path, &pair, 1)
            && !ostore_stage(&st, 3, 0, srcbuf, NULL, &nodes[0], resident(&pair))
            && ostore_tx_end(&st) > 0,
        "write zeros over the whole extent");
    flush_now();
    check(st.temporary_pages == BLOCK, "a retired extent still costs a block");
    uint64_t free = st.free_pages + BLOCK;
    memset(srcbuf, 3, BLOCK_BYTES);
    uint32_t n = 0;
    while (n < COUNT && !stage(&work[n], 2, n, srcbuf))
        n++;
    check(n && n < COUNT && !work[n].rec, "staging reached the reserve");
    uint64_t left = st.free_pages;
    srcbuf[0]++;
    check(
        stage(&work[0], 2, 0, srcbuf) == OSTORE_E_FULL && st.free_pages == left,
        "failed overwrite spends nothing");
    check(
        !ostore_reload(&st, &work[0], readbuf, &nodes[0]) && readbuf[0] == 3,
        "failed overwrite retains the previous leaf");
    check(
        !ostore_pin_read(&st, &pin, readbuf, &nodes[0])
            && !memcmp(readbuf, dmain.mem + p, BLOCK_BYTES),
        "a cold reader survives exhaustion");
    ostore_unpin(&st, &pin);
    check(
        st.free_pages == left + BLOCK && !stage(&work[0], 2, 0, srcbuf),
        "last close alone makes room for retry");
    for (uint32_t i = 0; i < n; i++)
        ostore_abandon(&st, &work[i]);
    check(
        st.free_pages == free && !st.temporary_pages && !ostore_verify(&st, reach, 1),
        "every temporary page returned");
}

/* The model's object k deleted, and let go of by whoever held it. */
static void m_delete(uint32_t k) {
    check(ostore_delete(&st, live.o[k].rec) == 0, "a delete");
    live.o[k].state = M_DEL;
    live.o[k].owner = -1;
    live.o[k].held = 0;
    stat_deletes++;
}

struct reader {
    struct ostore_pin   pin;
    struct ostore_hold  words[OSTORE_PIN_WORDS_MAX];
    struct ostore_block original;
};

static void pin_block(struct reader* r, uint64_t rec, uint64_t block) {
    check(!ostore_block_read(&st, rec, block, readbuf, &r->original), "read the selected revision");
    check(!ostore_pin(&st, rec, block, &r->pin, r->words, OSTORE_PIN_WORDS_MAX), "pin the leaf");
}

/* Independently reconstruct the union of the saved leaves and the tree
 * on disk. Check every bit and every extent, including shared pages. */
static void check_readers(struct reader* readers, uint32_t count, uint64_t retired) {
    static uint8_t wanted[2 * SMALL_PAGES];
    check(st.pages <= sizeof wanted && !st.changed, "check pins after publication");
    memset(wanted, 0, sizeof wanted);
    check(
        !ostore_open(&vst, &dview, dev_pages) && !ostore_verify(&vst, vreach, 1),
        "durable reach without pins");
    for (uint32_t i = 0; i < count; i++) {
        struct reader* r = &readers[i];
        check(!ostore_pin_read(&st, &r->pin, readbuf, &nodes[0]), "read without a resident frame");
        for (uint32_t j = 0; j < BLOCK; j++) {
            uint8_t hash[HASH];
            sha256(readbuf + (uint64_t)j * PAGE, PAGE, hash);
            check(!memcmp(hash, r->original.hash[j], HASH), "reader kept the original bytes");
            if (r->original.place[j])
                wanted[r->original.place[j]] = 1;
        }
        const struct ostore_ptr* leaf = &r->pin.leaf;
        if (leaf->place[1]) {
            uint32_t len = forge_form(leaf->place[0]) == OSTORE_FORM_DENSE1 ? 5 : 1;
            for (uint32_t c = 0; c < 2; c++)
                memset(wanted + forge_pg(leaf->place[c]), 1, len);
        }
    }
    uint64_t free = 0;
    for (uint64_t e = 0; e < st.extents; e++) {
        uint32_t n = 0;
        for (uint64_t p = e * BLOCK; p < (e + 1) * BLOCK; p++) {
            int durable_page = vreach[p].kind != 0;
            int used = durable_page || wanted[p];
            check((int)(st.live[p / 64] >> (p % 64) & 1) == used, "exact live bitmap");
            check(
                (int)(st.temporary[p / 64] >> (p % 64) & 1) == (used && !durable_page),
                "only retired places held back");
            n += !used;
        }
        check(n == st.efree[e], "exact free count per extent");
        free += n;
    }
    check(
        st.free_pages == free && vst.free_pages == free + retired && st.temporary_pages == retired
            && !st.next_pages && !st.prior_pages,
        "exact live and durable counts");
}

/* These belong to the Spaces, not the committing cell. */
struct pending {
    struct ostore_private work;
    struct ostore_pair    path[3]; /* two groups and their root */
};

static int64_t prepare_relative(struct pending* edit) {
    uint64_t rec = edit->work.rec;
    ostore_tx_object(&st, rec, edit->path, 3);
    int64_t e = ostore_tx_adopt(&st, 17, &edit->work, NULL);
    return e < 0 ? e : ostore_tx_discard(&st, rec, 620);
}

/* Make every read starting at the nth return bad bytes, including
 * both copies of any node. Retry on the same reservations. No decision
 * may depend on a later read. */
static void plan_failures(struct pending edits[2]) {
    struct pending saved[2];
    memcpy(saved, edits, sizeof saved);
    uint64_t rest = room_gap() - st.promised;
    check(ostore_reserve_work(&st, NULL, 0, rest), "other edits reach the reserve");
    uint64_t free = st.free_pages, promised = st.promised, temporary = st.temporary_pages;
    uint64_t gen = st.generation;
    for (unsigned n = 1; n <= 128; n++) {
        struct ostore_plan plan;
        for (unsigned i = 0; i < 2; i++)
            check(!ostore_reload(&st, &edits[i].work, NULL, &st.scratch), "verify each retry");
        ostore_plan_begin(&st, &plan);
        reports_allowed = 1;
        bad_read = n;
        plan_reads = 0;
        if (!prepare_relative(&edits[0]))
            (void)prepare_relative(&edits[1]);
        /* At the reserve even 16 unlinks would breach the floor. */
        int64_t  e = ostore_decide(&st, 1, 16 * OSTORE_OWED_DELETE);
        unsigned reads = plan_reads;
        bad_read = 0;
        reports_allowed = 0;
        check(e == (reads >= n ? OSTORE_E_IO : OSTORE_E_FULL), "late refusal");
        for (unsigned step = 0; !ostore_plan_step(&st); step++)
            check(step < 3, "undo bounded by bitmap pages");
        check(plan_reads == reads && !memcmp(saved, edits, sizeof saved), "read-free undo");
        check(
            st.generation == gen && st.free_pages == free && st.temporary_pages == temporary
                && st.promised == promised && !st.next_pages && !st.prior_pages && !st.changed,
            "failed proposal preserves reservations and visibility");
        for (uint64_t w = 0; w < st.pages / 64; w++)
            check(!(st.next[w] | st.prior[w]), "no marks after refusal");
        if (reads < n) {
            ostore_return_work(&st, NULL, 0, rest);
            return;
        }
    }
    check(0, "every read failed in turn");
}

/* Compare both roots, their generations, a birth and an unlink together. */
static void publication_view(const struct ostore* s, const struct ostore_record* roots) {
    for (uint64_t i = 0; i < 2; i++) {
        const struct ostore_record* r = &s->table.rec[2 + i];
        check(
            !memcmp(&r->top, &roots[i].top, sizeof r->top) && r->generation == roots[i].generation,
            "both roots and generations together");
    }
    check(
        s->table.rec[5].flags == roots[3].flags && s->table.rec[6].flags == roots[4].flags,
        "birth and retirement with roots");
}

static void publication_flush(const struct ostore_record* old, uint64_t before, uint64_t after) {
    uint64_t gen = st.flushed;
    check(flush_begin() == st.generation, "flush publication");
    ostore_flush_write(&st);
    check(!j_over && j_nsync == 2, "ordinary publication journal");
    for (uint32_t i = 0; i <= j_n; i++) {
        for (int drops = 0; drops <= 1; drops++) {
            int sb = view_build(i, drops);
            check(
                !ostore_open(&vst, &dview, dev_pages) && !ostore_verify(&vst, vreach, 1),
                "every publication cut opens with exact reachability");
            check(
                vst.flushed == (sb ? st.generation : gen)
                    && vst.free_pages == (sb ? after : before),
                "cut generation and free count");
            publication_view(&vst, sb ? &st.table.rec[2] : old);
            view_clear();
            stat_cuts++;
            stat_drops += drops && i > synced_before(i);
        }
    }
    check(ostore_flush_end(&st) == st.generation, "publication durable");
    journal_reset();
}

static void prepare_edits(struct pending edits[2]) {
    for (uint32_t i = 0; i < 2; i++) {
        check(!ostore_block_read(&st, 2 + i, 17, srcbuf, &nodes[0]), "shared extent");
        srcbuf[0] ^= (uint8_t)(1 + i);
        srcbuf[PAGE] ^= (uint8_t)i; /* only the first relative borrows page one */
        struct ostore_pair pair;
        check(
            ostore_reserve_work(&st, edits[i].path, 3, OSTORE_OWED(1))
                && ostore_reserve_work(&st, &pair, 1, OSTORE_RUN_PAGES),
            "hold paths and data");
        struct ostore_target target = {
            &pair, &edits[i].work, i == 0 ? OSTORE_RETAIN : OSTORE_SPILL
        };
        check(!ostore_stage(&st, 2 + i, 17, srcbuf, NULL, &nodes[0], target), "stage replacement");
    }
}

/* A flush can assign a generation during preparation. A submitted write
 * of the same bytes still advances the store, leaving the record alone. */
static void plan_generations(void) {
    fresh(282);
    phase = "publication generations";
    check(m_create(BLOCK, 0) == 2, "unflushed creation");
    struct ostore_plan    plan;
    struct ostore_private work = { 0 };
    memset(srcbuf, 0, BLOCK_BYTES);
    check(
        !stage(&work, 2, 0, srcbuf) && ostore_reserve_work(&st, NULL, 0, OSTORE_OWED(1)),
        "stage identical zeros");
    ostore_plan_begin(&st, &plan);
    ostore_tx_object(&st, 2, NULL, 0);
    check(!ostore_tx_adopt(&st, 0, &work, NULL), "prepare unchanged write");
    flush_now();
    check(st.flushed == 2 && !ostore_decide(&st, 1, 0), "creation took generation two");
    check(!ostore_plan_step(&st) && ostore_plan_step(&st), "one path and switch");
    ostore_consumed(&st, &work);
    check(st.generation == 3 && !st.table.rec[2].generation, "unchanged dirty generation");
    ostore_plan_begin(&st, &plan);
    check(
        !ostore_decide(&st, 1, 0) && ostore_plan_step(&st) && st.generation == 3,
        "empty commit does not advance");
    flush_now();
    check(!ostore_verify(&st, reach, 1), "unchanged publication verifies");
}

static void prepare_roots(int overlap) {
    fresh(280 + (uint64_t)overlap);
    check(m_create(621 * BLOCK, 0) == 2, "two groups");
    m_write(0, 17, 1);
    m_write(0, 620, BLOCK);
    check(m_clone(0) == 3 && m_create(BLOCK, 0) == 4, "clone and unrelated Space");
    check(m_make(BLOCK, 0, 0, 1) == 5 && m_create(BLOCK, 0) == 6, "birth and retirement");
    op_flush(0);
    phase = "prepare replacement roots";
    uint64_t             free = st.free_pages;
    struct ostore_record old[5];
    memcpy(old, &st.table.rec[2], sizeof old);
    struct reader readers[2] = { 0 };
    pin_block(&readers[0], 2, 17);
    uint8_t        original = readbuf[0];
    struct pending edits[2] = { 0 };
    prepare_edits(edits);
    if (!overlap)
        plan_failures(edits);

    /* An unrelated writer already committed twice. Its first leaf must
     * be freed even if the same bitmap page contains proposed releases. */
    m_write(2, 0, BLOCK);
    m_write(2, 0, BLOCK);
    uint64_t           generation = st.generation;
    struct ostore_plan plan;
    for (unsigned i = 0; i < 2; i++)
        check(!ostore_reload(&st, &edits[i].work, NULL, &st.scratch), "check both relatives");
    ostore_plan_begin(&st, &plan);
    check(!prepare_relative(&edits[0]), "prepare first relative");
    check(!prepare_relative(&edits[1]), "prepare second relative against first proposal");
    pin_block(&readers[1], 3, 620); /* a proposed retirement is still committed */
    publication_view(&st, old);
    check(flush_begin() == generation, "freeze old roots while preparing");
    if (!overlap) {
        leaf_cuts(17, free, free - 3, original, original);
        check(!ostore_decide(&st, 0, 0), "caller exits before decision");
        for (unsigned step = 0; !ostore_plan_step(&st); step++)
            check(step < 3, "undo bounded by bitmap pages");
        publication_view(&st, old);
        for (unsigned i = 0; i < 2; i++)
            check(!ostore_reload(&st, &edits[i].work, NULL, &st.scratch), "retry after stop");
        ostore_plan_begin(&st, &plan);
        check(!prepare_relative(&edits[1]) && !prepare_relative(&edits[0]), "retry in reverse");
    }
    struct ostore_private peer = { 0 };
    memset(srcbuf, 0, BLOCK_BYTES);
    srcbuf[PAGE] = 2;
    check(!stage(&peer, 4, 0, srcbuf), "an independent writer spills during preparation");
    check(!ostore_decide(&st, 1, OSTORE_OWED(1) + OSTORE_OWED_DELETE), "irreversible");
    live.o[0].held = live.o[1].held = 0; /* the cell exits */
    for (uint32_t step = 0;; step++) {
        unsigned reads = plan_reads;
        int      done = ostore_plan_step(&st);
        check(reads == plan_reads && step < 8, "bounded, read-free completion");
        if (done)
            break;
        publication_view(&st, old);
        check(st.generation == generation, "no partial generation");
        if (!step && overlap)
            leaf_cuts(17, free, free - 3, original, original);
        if (!step)
            ostore_unpin(&st, &readers[1].pin);
        check(
            !ostore_pin_read(&st, &readers[0].pin, readbuf, &nodes[0]) && readbuf[0] == original,
            "old reader still works during accounting");
        check(!ostore_reload(&st, &peer, readbuf, &nodes[0]) && readbuf[PAGE] == 2, "peer reload");
    }
    check(!ostore_born(&st, 5) && !ostore_delete(&st, 6), "finish metadata under same lock");
    uint64_t new_gen = generation + 1;
    check(
        st.generation == new_gen && st.table.rec[2].generation == new_gen
            && st.table.rec[3].generation == new_gen,
        "single generation");
    for (uint32_t i = 0; i < 2; i++) {
        ostore_consumed(&st, &edits[i].work);
        check(
            !ostore_block_read(&st, 2 + i, 17, readbuf, &nodes[0])
                && readbuf[0] == (original ^ (1 + i)),
            "new extent bytes");
        check(!ostore_block_read(&st, 2 + i, 620, readbuf, &nodes[0]) && !readbuf[0], "discard");
    }
    ostore_abandon(&st, &peer);
    /* Two dense leaves cost 11+12, two new paths 4+4. Both old groups,
     * root, sparse leaf and only the first page of the shared extent die. */
    check(
        !st.promised && !st.temporary_pages && st.free_pages == free - 3 - 31
            && st.next_pages == 10,
        "exact promotions and releases");
    publication_flush(old, free - 3, free - 3 - 21);
    check_readers(readers, 1, 1);
    ostore_unpin(&st, &readers[0].pin);
    check_readers(readers, 0, 0);
    live.o[4].held = 0;
    walk_out(0);
    flush_now();
    check(!ostore_verify(&st, reach, 1) && st.free_pages == free - 24, "retirement complete");
}

static void pinned_whole(void) {
    fresh_on(265, 2 * SMALL_PAGES, SMALL_PAGES);
    check(m_create(BLOCK, 0) == 2, "one block");
    m_write(0, 0, 1);
    check(m_clone(0) == 3, "clone owns the original extent too");
    op_flush(0);
    phase = "pinned whole extent and dense replacement";
    struct reader r[3] = { 0 };
    uint64_t      free = st.free_pages;
    check(
        ostore_pin(&st, 2, 0, &r[0].pin, r[0].words, 7) == OSTORE_E_FULL && !st.pin_words
            && st.free_pages == free,
        "short pin storage leaves no holds");
    pin_block(&r[1], 2, 0);
    pin_block(&r[2], 2, 0);
    uint8_t old = readbuf[0];
    check(r[1].pin.count == 8, "eight words per whole extent");
    m_write(0, 0, BLOCK);
    pin_block(&r[0], 2, 0);
    uint8_t edited = readbuf[0];
    check(!st.next_pages && st.free_pages == free - 11, "clone still shares 511 pages");
    m_delete(1);
    walk_out(0);
    check(st.next_pages == 1 && flush_begin(), "the clone retires just page zero");
    leaf_cuts(0, free, free - 10, old, edited);
    check_readers(r, 3, 1);

    struct test_path path;
    check(
        begin_one(2, &path, NULL, 0) && !ostore_tx_discard(&st, 2, 0) && ostore_tx_end(&st) > 0
            && st.next_pages == BLOCK + 10,
        "discard dense leaf");
    uint64_t end = st.area_end;
    check(!ostore_expand(&st, dev_pages) && flush_begin(), "grow with pending and retired pins");
    ostore_unpin(&st, &r[2].pin);
    leaf_cuts(0, free - 10, free + BLOCK + st.area_end - end, edited, 0);
    check_readers(r, 2, BLOCK + 11);
    ostore_unpin(&st, &r[1].pin);
    check_readers(r, 1, BLOCK + 10);
    ostore_unpin(&st, &r[0].pin);
    check_readers(r, 0, 0);
    check(!st.pin_words && !ostore_flush_begin(&st), "dropping pins needs no publication");
}

static void pinned_sparse(void) {
    fresh(266);
    check(m_create(18 * BLOCK, 0) == 2, "an object with an upper path");
    struct ostore_pin zero = { 0 };
    check(!ostore_pin(&st, 2, 17, &zero, NULL, 0) && !st.pin_words, "zeros need no hold");
    m_write(0, 17, BLOCK);
    op_flush(0);
    phase = "pin across deletion, record reuse and an older flush";
    struct reader r[2] = { 0 };
    uint64_t      free = st.free_pages;
    pin_block(&r[1], 2, 17);
    uint8_t first = readbuf[0];
    m_write(0, 17, BLOCK);
    check(flush_begin() && st.prior_pages >= 5, "exclude the first revision");
    pin_block(&r[0], 2, 17);
    uint8_t second = readbuf[0];
    m_delete(0);
    walk_out(0);
    check(st.next_pages == 5 && !ostore_record(&st, 2), "retire leaf and both upper nodes");
    uint64_t during = st.free_pages;
    ostore_unpin(&st, &r[1].pin);
    check(st.free_pages == during, "early close cannot recycle before sync");
    leaf_cuts(17, free, free, first, second);
    check(!st.temporary_pages && st.next_pages == 5, "later releases still pending");
    check(m_create(18 * BLOCK, 0) == 2, "reuse the record while its reader lives");
    m_write(0, 17, BLOCK);
    check(flush_begin(), "publish the reuse");
    leaf_cuts(17, free, free, second, srcbuf[0]);
    check_readers(r, 1, 3);
    check(
        !ostore_pin_read(&st, &zero, readbuf, &nodes[0]) && all_zero(readbuf, BLOCK_BYTES),
        "zero revision survives reuse");
    ostore_unpin(&st, &zero);

    uint64_t p = r[0].original.place[0] * PAGE;
    uint64_t a = forge_pg(r[0].pin.leaf.place[0]) * PAGE;
    uint64_t b = forge_pg(r[0].pin.leaf.place[1]) * PAGE;
    reports_allowed = 1;
    dmain.mem[p] ^= 1;
    check(
        ostore_pin_read(&st, &r[0].pin, readbuf, &nodes[0]) == OSTORE_E_IO,
        "no fallback to newer data");
    dmain.mem[p] ^= 1;
    dmain.mem[a] ^= 1;
    check(!ostore_pin_read(&st, &r[0].pin, readbuf, &nodes[0]), "second copy still protected");
    dmain.mem[b] ^= 1;
    check(
        ostore_pin_read(&st, &r[0].pin, readbuf, &nodes[0]) == OSTORE_E_IO,
        "both node copies lost");
    reports_allowed = 0;
    ostore_unpin(&st, &r[0].pin);
    check_readers(r, 0, 0);
}

/* The refusals, and an object's life: deleted while held it is found by
 * no id, read and written as before, and what it owns is as it was; let
 * go of, what it owns goes with it and the records are free, taken again
 * before a fresh one. An owner deleted leaves what is held under it
 * whole, by its record, until that is let go of or the store is opened. */
static void deleting(void) {
    fresh(201);
    phase = "deleting";
    check(m_make(4 * BLOCK, 0, -1, 0) == 2, "a table");
    check(m_make(MODEL_BLOCKS * BLOCK, 0, 0, 0) == 3, "an object under it");
    check(m_make(5, 0, 0, 1) == 4, "a new one under it");
    check(m_make(1, 0, 1, 0) == 5, "one under the second");
    m_write(1, 0, 7);
    m_write(1, 2, 1);
    m_write(3, 0, 1);
    op_flush(0);
    check(
        ostore_delete(&st, 0) == OSTORE_E_INVALID && ostore_delete(&st, 1) == OSTORE_E_INVALID
            && ostore_delete(&st, 6) == OSTORE_E_INVALID,
        "a delete of no object refused");
    check(
        ostore_born(&st, 3) == OSTORE_E_INVALID && ostore_born(&st, 6) == OSTORE_E_INVALID,
        "a birth of none that is new refused");
    check(ostore_born(&st, 4) == 0 && ostore_born(&st, 4) == OSTORE_E_INVALID, "a birth, once");
    live.o[2].state = M_LIVE;
    check(
        ostore_delete(&st, 3) == 0 && ostore_delete(&st, 3) == OSTORE_E_INVALID, "a delete, once");
    live.o[1].state = M_DEL;
    live.o[1].owner = -1;
    check(ostore_find(&st, live.o[1].id) == OSTORE_E_NOTFOUND, "one being deleted found by no id");
    m_write(1, 1, 3);
    op_step(64);
    compare(&st, &live, 1);
    check(ostore_record(&st, 5)->owner == 3, "what it owns is under it while it is held");
    op_flush(0);
    live.o[1].held = 0;
    live.o[3].held = 0;
    op_settle();
    check(ostore_record(&st, 3) == NULL && ostore_record(&st, 5) == NULL, "both records are free");
    int64_t a = m_create(1, 0);
    int64_t b = m_create(1, 0);
    check((a == 3 && b == 5) || (a == 5 && b == 3), "a free record is taken before a fresh one");
    check(m_create(1, 0) == 6, "and then a fresh one");
    op_flush(0);
    for (uint32_t k = 0; k < live.n; k++) {
        live.o[k].held = k == 2;
    }
    m_delete(0);
    op_settle();
    check(
        ostore_record(&st, 2) == NULL && (ostore_record(&st, 4)->flags & OSTORE_REC_DELETING) != 0,
        "an owner gone, and what was held under it being deleted and whole");
    op_flush(0);
    op_reopen();
    op_settle();
    check(
        ostore_record(&st, 4) == NULL && st.table.head->used == 3, "gone once the store is opened");
    op_flush(0);
    (void)own_pages(0);
}

/* A clone deleted while its original commits the blocks they share: the
 * walk before the commits (0), after them (1), a step and a commit in turn
 * with a flush between (2), and the original deleted too while the clone's
 * walk is under way (3). Each page of the two is let go of once, by the
 * one that has it last, and with both gone nothing of them is left. */
static void delete_clone(uint32_t order) {
    fresh(210 + order);
    phase = "a clone deleted";
    check(m_create(MODEL_BLOCKS * BLOCK, 0) == 2, "an original");
    m_write(0, 0, 7);
    m_write(0, 1, 1);
    m_write(0, 2, 3);
    op_flush(0);
    check(m_clone(0) == 3, "its clone");
    m_write(1, 0, 11); /* pages of its own in a block they share */
    op_flush(0);
    m_delete(1);
    if (order == 0) {
        op_settle();
    }
    for (uint64_t b = 0; b < MODEL_BLOCKS && live.o[0].state == M_LIVE; b++) {
        if (order >= 2) {
            op_step(1);
            op_flush(0);
        }
        if (order == 3 && b == 1) {
            m_delete(0);
        } else {
            m_write(0, b, 5);
        }
    }
    op_settle();
    op_flush(0);
    if (live.o[0].state == M_LIVE) {
        (void)own_pages(0);
        compare(&st, &live, 1);
        m_delete(0);
        op_settle();
        op_flush(0);
    }
    (void)own_pages(1);
}

/* A tree of four levels let go of beside a relative, a step and a flush
 * at a time: blocks at the first position, at the last under the first
 * node of level 3 and at the first under the second, so that nodes of two
 * levels end at one block and a run of zero children is passed at each
 * level; the clone has pages of its own in the middle one. The original
 * first (0) or the clone first (1); with both gone nothing of them is
 * left. */
static void delete_tall(uint32_t order) {
    static const uint64_t at[MODEL_BLOCKS] = { 0, (1ull << 18) - 1, 1ull << 18 };
    fresh(215 + order);
    phase = "a tall tree deleted";
    check(m_create(OSTORE_SIZE_MAX, 0) == 2, "an object of four levels");
    for (uint32_t b = 0; b < MODEL_BLOCKS; b++) {
        m_write(0, at[b], b == 0 ? 1 : 3);
    }
    op_flush(0);
    check(m_clone(0) == 3, "its clone");
    m_write(1, at[1], 5);
    op_flush(0);
    for (uint32_t turn = 0; turn < 2; turn++) {
        m_delete(turn == 0 ? order : 1 - order);
        for (uint32_t steps = 0; walk_left() > 0; steps++) {
            check(steps < 400, "a tall tree's walk runs out");
            phase = "a tall tree deleted";
            op_step(1);
            op_flush(0);
        }
        op_settle();
        op_flush(0);
        (void)own_pages(turn);
    }
}

/* An object of one block deleted beside four clones that grew to four
 * levels and wrote the block: asking them of the object's top reads three
 * nodes of each, more than a step reads before it stops, and the step
 * lets go of the block all the same: the next frees the record. */
static void delete_short(void) {
    fresh(217);
    phase = "a short tree beside tall relatives";
    check(m_create(BLOCK, 0) == 2, "an object of one block");
    m_write(0, 0, 3);
    for (uint32_t c = 1; c <= 4; c++) {
        check(m_clone(0) == 2 + (int64_t)c, "a clone");
        check(
            ostore_grow(&st, 2 + c, OSTORE_SIZE_MAX - BLOCK) == (int64_t)OSTORE_SIZE_MAX,
            "grown to four levels");
        live.o[c].size = OSTORE_SIZE_MAX;
        m_write(c, 0, 5);
    }
    op_flush(0);
    m_delete(0);
    op_step(2);
    check(ostore_record(&st, 2) == NULL, "let go of in one step and freed in the next");
    op_settle();
    op_flush(0);
    (void)own_pages(0);
}

/* The walk a step at a time with a flush after each, cut every way: every
 * state the dying list and a progress take is on the drive once, and
 * opens. The object deleted owns others, one of them new and one born
 * since, and has three clones; each of the four wrote pages of its own in
 * blocks they share, so that no block is another's whole, a block reads
 * every relative's path, and the tree takes a step a block: a progress
 * part way is on the drive too. Part way the store is opened again and the
 * walk goes on from what the drive has. */
static void walk_states(void) {
    fresh(220);
    phase = "the walk's states";
    check(m_create(MODEL_BLOCKS * BLOCK, 0) == 2, "an owner");
    for (uint64_t b = 0; b < MODEL_BLOCKS; b++) {
        m_write(0, b, 3);
    }
    for (uint32_t c = 0; c < 3; c++) {
        check(m_clone(0) == 3 + c, "a clone");
        m_write(1 + c, c, 5);
    }
    for (uint64_t b = 0; b < MODEL_BLOCKS; b++) {
        m_write(0, b, 2);
    }
    check(m_make(MODEL_BLOCKS * BLOCK, 0, 0, 0) == 6, "one it owns");
    m_write(4, 0, 1);
    m_write(4, 1, 7);
    check(m_make(3, 0, 4, 1) == 7, "a new one under that");
    check(m_make(1, 0, 0, 1) == 8, "a new one it owns, to be born");
    op_flush(0);
    check(ostore_born(&st, 8) == 0, "born, and on the dying list still");
    live.o[6].state = M_LIVE;
    for (uint32_t k = 0; k < live.n; k++) {
        live.o[k].held = k == 5;
    }
    m_delete(0);
    uint32_t steps = 0;
    uint32_t part = 0; /* flushes with the deleted object's tree let go of in part */
    for (; walk_left() > 0; steps++) {
        check(steps < 400, "the walk runs out a step at a time");
        phase = "the walk's states";
        op_step(1);
        const struct ostore_record* r = ostore_record(&st, 2);
        part += r != NULL && r->progress > 0 && r->progress < BLOCK;
        check(
            r == NULL || r->progress == 0
                || ostore_block_read(&st, 2, 0, readbuf, &nodes[0]) == OSTORE_E_INVALID,
            "an object the walk let go of in part is read no more");
        op_flush(0);
        if (steps == 6) {
            op_reopen();
        }
    }
    check(steps >= 10 && part >= 2, "the walk took its steps one at a time, the tree in parts");
    op_settle();
    op_flush(0);
    check(st.table.head->used == 3, "the clones are left");
    (void)own_pages(0);
    for (uint32_t c = 0; c < 3; c++) {
        m_delete(1 + c);
    }
    op_settle();
    op_flush(0);
    (void)own_pages(1);
}

/* An id made again while the object that had it is held and being
 * deleted. Then an owner of a thousand, every tenth of them under the one
 * before it and every fourth new, deleted: those held are marked and stay
 * whole, passed over by the walk time after time, and go when they are
 * let go of. Every record given back is taken again before a fresh one. */
#define MANY 1000
static void many_owned(void) {
    fresh(230);
    phase = "an owner of a thousand";
    held_other = held_by_set;
    memset(held_set, 0, sizeof held_set);
    journaling = 0;
    uint64_t id[2] = { 7, 7 };
    check(ostore_create(&st, id, 1, 0, 0) == 2, "an object");
    held_set[2] = 1;
    check(ostore_delete(&st, 2) == 0 && ostore_find(&st, id) == OSTORE_E_NOTFOUND, "deleted, held");
    check(ostore_create(&st, id, 1, 0, 0) == 3 && ostore_find(&st, id) == 3, "its id made again");
    flush_now();
    check(ostore_verify(&st, reach, 0) == 0, "two records of one id, one being deleted");
    check(ostore_step(&st) == 0, "the walk does nothing to what is held");
    held_set[2] = 0;
    walk_out(0);
    check(
        ostore_record(&st, 2) == NULL && ostore_find(&st, id) == 3, "the first gone, the id found");
    uint64_t last = 3;
    uint32_t held = 0;
    for (uint64_t i = 0; i < MANY; i++) {
        uint64_t cid[2] = { i + 1, 9 };
        int64_t  rec = ostore_create(
            &st, cid, 1 + i % 600, i % 4 == 0 ? OSTORE_REC_NEW : 0, i % 10 == 9 ? last : 3);
        check(
            i == 0 ? rec == 2 : rec == (int64_t)(3 + i),
            "one of the thousand: the free record first");
        last = (uint64_t)rec;
        if (i % 50 == 25) {
            held_set[rec] = 1;
            held++;
        }
    }
    flush_now();
    check(ostore_delete(&st, 3) == 0, "the owner deleted");
    walk_out(0);
    struct ostore_stats now;
    ostore_stats(&st, &now);
    check(now.objects == held && now.dying == held, "what is held is left, being deleted");
    flush_now();
    check(ostore_verify(&st, reach, 0) == 0, "the store verifies with the held left");
    memset(held_set, 0, sizeof held_set);
    walk_out(0);
    flush_now();
    ostore_stats(&st, &now);
    check(now.objects == 0 && now.dying == 0, "every object gone");
    check(
        now.records == st.table.head->count && now.records > 2,
        "the table's records counted, the freed among them");
    (void)own_pages(1);
    uint64_t count = st.table.head->count;
    check(
        count == 3 + MANY && ostore_room(&st, id, 1, 0) == 0,
        "the table as it grew, and room in it");
    for (uint64_t i = 0; i + 2 < count; i++) {
        uint64_t cid[2] = { i + 1, 21 };
        int64_t  rec = ostore_create(&st, cid, 1, 0, 0);
        check(rec >= 2 && rec < (int64_t)count, "a record given back is taken again");
    }
    id[0] = 8;
    check(ostore_create(&st, id, 1, 0, 0) == (int64_t)count, "and then a fresh one");
    flush_now();
    check(ostore_open(&st, &dmain, dev_pages) == 0, "the table opens again");
    check(ostore_verify(&st, reach, 1) == 0, "and verifies");
}

/* A block of the object of record rec written in a transaction of its
 * own, every every-th page of it new, the others as they were: 0, or what
 * the begin said. */
static int64_t write_fresh(uint64_t rec, uint64_t block, uint32_t every) {
    check(ostore_block_read(&st, rec, block, srcbuf, &nodes[0]) == 0, "a block read to write");
    struct test_path   path;
    struct ostore_pair pair;
    if (!begin_one(rec, &path, &pair, 1))
        return OSTORE_E_FULL;
    for (uint32_t i = 0; i < BLOCK; i += every) {
        page_fill(srcbuf + (uint64_t)i * PAGE, rnd() | 1);
    }
    check(
        ostore_stage(&st, rec, block, srcbuf, NULL, &nodes[0], resident(&pair)) == 0,
        "a block written");
    (void)ostore_tx_end(&st);
    return 0;
}

/* Append data objects at first until the next write is refused. */
static uint64_t fill_to_reserve(uint64_t first) {
    uint64_t big = 0;
    int64_t  e = 0;
    for (; e == 0 && big < 64; big++) {
        uint64_t id[2] = { big + 1, 32 };
        check(ostore_create(&st, id, 24 * BLOCK, 0, 0) == (int64_t)(first + big), "a large one");
        for (uint64_t b = 0; b < 24 && e == 0; b++) {
            e = write_fresh(first + big, b, b % 4 == 3 ? 1 : 3);
        }
        flush_now();
    }
    check(e == OSTORE_E_FULL && big > 4, "a begin refused: the device is full to its reserve");
    check(st.free_pages >= st.reserve, "a cell's operations leave the reserve");
    return big;
}

/* A crash fixture for tests/start: uncommitted label root and child,
 * behind enough deletions that the startup walk runs out of metadata room. */
static void start_backlog(const char* path) {
    fresh(231);
    phase = "interrupted start";
    held_other = held_by_set;
    journaling = 0;
    static const char label[] = "garden store\0/garden/recovered.bin";
    uint8_t           digest[SHA256_SIZE];
    uint64_t          id[2];
    sha256(label, sizeof label - 1, digest);
    memcpy(id, digest, sizeof id);
    int64_t pending = ostore_create(&st, id, BLOCK, OSTORE_REC_NEW, 0);
    check(pending == 2 && write_fresh((uint64_t)pending, 0, BLOCK) == 0, "nonzero pending store");
    const uint64_t child_id[2] = { 0xa4, 0xb1 };
    check(
        ostore_create(&st, child_id, BLOCK, OSTORE_REC_NEW | OSTORE_REC_CELL, 2) == 3,
        "child of pending store");
    const uint64_t owner_id[2] = { 23, 74 };
    check(ostore_create(&st, owner_id, BLOCK, 0, 0) == 4, "owner of backlog");
    const uint32_t count = 15500;
    for (uint32_t i = 0; i < count; i++) {
        uint64_t small[2] = { i + 1, 31 };
        int64_t  rec = ostore_create(&st, small, BLOCK, OSTORE_REC_NEW | OSTORE_REC_CELL, 4);
        check(rec == (int64_t)(5 + i) && !ostore_born(&st, (uint64_t)rec), "born child");
    }
    flush_now();
    (void)fill_to_reserve(5 + count);
    for (uint32_t i = 0; i < count; i++) {
        /* Visit each record once across table pages before returning to a page. */
        uint64_t rec = 5 + (i * 2999) % count;
        int64_t  r = ostore_delete(&st, rec);
        if (r == OSTORE_E_FULL) {
            flush_now();
            r = ostore_delete(&st, rec);
        }
        check(r == 0, "queued deletion");
    }
    flush_now();
    check(
        ostore_open(&st, &dmain, dev_pages) == 0 && ostore_verify(&st, reach, 1) == 0,
        "backlog disk verifies");
    FILE* f = fopen(path, "wbx");
    check(f && fwrite(dmain.mem, PAGE, dev_pages, f) == dev_pages && !fclose(f), "save backlog");
    /* As at boot, take steps without a flush. The label must still name
     * the original NEW record when the next step asks for room. */
    int r = 0;
    for (uint32_t i = 0; i < 4 * st.table.head->count; i++) {
        r = ostore_step(&st);
        if (r <= 0)
            break;
    }
    check(r == OSTORE_E_FULL && ostore_find(&st, id) == pending, "abandoned root still indexed");
}

/* A page count cannot tell a waiter whether two copies will fit. */
static void fragmented_admission(void) {
    fresh(294);
    phase = "fragmented reservation";
    struct ostore_pair held, candidate;
    check(ostore_reserve_work(&st, &held, 1, 0), "hold a pair");
    /* Synthetic occupancy for this allocator test only. Break every
     * node-sized run outside one extent, except the held second copy. */
    for (uint64_t p = st.area_first; p < st.area_end; p++) {
        uint64_t bit = UINT64_C(1) << (p % 64);
        if (p / BLOCK == held.page[0] / BLOCK || p % OSTORE_NODE_PAGES || (st.live[p / 64] & bit))
            continue;
        st.live[p / 64] |= bit;
        st.efree[p / BLOCK]--;
        st.free_pages--;
    }
    uint64_t before = st.free_pages;
    uint64_t pair = 2 * OSTORE_NODE_PAGES;
    check(before >= st.reserve + st.owed + pair + OSTORE_RUN_PAGES, "enough pages in total");
    for (int i = 0; i < 1000; i++) {
        check(!ostore_reserve_work(&st, &candidate, 1, OSTORE_RUN_PAGES), "no second extent");
        check(
            st.free_pages == before && !st.promised && st.temporary_pages == pair,
            "failed search returned the first copy and spent no credit");
    }
    ostore_return_work(&st, &held, 1, 0);
    check(ostore_reserve_work(&st, NULL, 0, pair), "replace runs with credits");
    check(
        st.free_pages - st.promised == before
            && ostore_reserve_work(&st, &candidate, 1, OSTORE_RUN_PAGES),
        "same available count, usable pair");
    ostore_return_work(&st, &candidate, 1, OSTORE_RUN_PAGES + pair);
    check(st.free_pages == before + pair && !st.promised && !st.temporary_pages, "all returned");
}

static void flush_admission(void) {
    fresh(295);
    phase = "reclaim through flush";
    check(m_create(BLOCK, 0) == 2, "victim");
    m_write(0, 0, 1);
    flush_now();
    m_delete(0);
    for (int i = 0; walk_left() && i < 64; i++)
        check(step() != OSTORE_E_FULL, "reclaim victim");
    check(!walk_left() && flush_begin() && st.prior_pages >= BLOCK, "await physical release");
    uint64_t           before = st.free_pages, retired = st.prior_pages;
    uint64_t           request = OSTORE_RUN_PAGES + 2 * OSTORE_NODE_PAGES;
    uint64_t           credit = before - st.reserve - request + 1;
    struct ostore_pair pair;
    check(ostore_reserve_work(&st, NULL, 0, credit), "one page short through sync");
    check(!ostore_reserve_work(&st, &pair, 1, OSTORE_RUN_PAGES), "walk alone cannot admit");
    ostore_flush_write(&st);
    check(!ostore_reserve_work(&st, &pair, 1, OSTORE_RUN_PAGES), "sync alone cannot admit");
    (void)ostore_flush_end(&st);
    check(st.free_pages == before + retired && !st.prior_pages, "flush end releases retired pages");
    check(ostore_reserve_work(&st, &pair, 1, OSTORE_RUN_PAGES), "retry after flush end");
    ostore_return_work(&st, &pair, 1, OSTORE_RUN_PAGES + credit);
    check(
        st.free_pages == before + retired && !st.promised && !st.temporary_pages
            && !ostore_verify(&st, reach, 1),
        "reclaimed disk verifies");
}

/* A device filled to its reserve and emptied by deletes. Eight thousand
 * objects of no pages, then blocks until a begin is refused. Deletes go
 * into the reserve with no flush between, until what they would owe the
 * next flush reaches the floor: one is refused there and not before, a
 * step waits, the flush finds its pages, and its end makes the room. With
 * every object deleted and the walk run out, the store verified as it
 * goes, the free pages are a fresh store's but for the records' own. */
#define SMALL 8000
static void fill_delete(void) {
    fresh(231);
    phase = "filled and emptied";
    held_other = held_by_set;
    memset(held_set, 0, sizeof held_set);
    journaling = 0;
    uint64_t free0 = st.free_pages;
    uint64_t own0 = own_pages(1);
    for (uint64_t i = 0; i < SMALL; i++) {
        uint64_t id[2] = { i + 1, 31 };
        check(ostore_create(&st, id, 1, 0, 0) == (int64_t)(2 + i), "a small object");
    }
    flush_now();
    uint64_t big = fill_to_reserve(2 + SMALL);
    int64_t  e;
    uint64_t done = 0;
    for (e = 0; done < SMALL && e == 0; done += e == 0) {
        e = ostore_delete(&st, 2 + done);
        check(
            st.free_pages >= OSTORE_FLOOR + st.owed,
            "a delete leaves what is owed above the floor");
    }
    check(e == OSTORE_E_FULL && done > 100, "a delete refused at the floor");
    check(
        st.free_pages < OSTORE_FLOOR + st.owed + OSTORE_OWED_DELETE
            && st.free_pages < st.reserve + st.owed,
        "refused at the floor and not before, inside the reserve");
    memset(held_set, 1, sizeof held_set);
    check(ostore_step(&st) == 0, "there too a step says 0 of records that are held, not full");
    memset(held_set, 0, sizeof held_set);
    check(ostore_step(&st) == OSTORE_E_FULL, "a step says full there, at a record to act on");
    uint64_t cid[2] = { 1, 33 };
    check(
        ostore_create(&st, cid, 1, 0, 0) == OSTORE_E_DISK_FULL
            && ostore_room(&st, cid, 1, 0) == OSTORE_E_DISK_FULL,
        "no create there");
    check(flush_begin() != 0 && st.free_pages >= OSTORE_FLOOR, "the flush finds its pages");
    ostore_flush_write(&st);
    (void)ostore_flush_end(&st);
    for (; done < SMALL + big; done++) {
        e = ostore_delete(&st, 2 + done);
        if (e == OSTORE_E_FULL) {
            flush_now();
            e = ostore_delete(&st, 2 + done);
        }
        check(e == 0, "a delete taken after a flush's end");
    }
    for (uint32_t round = 0; walk_left() > 0; round++) {
        check(round < 2000, "the walk empties the device");
        for (uint32_t t = 0; t < 400 && step() != OSTORE_E_FULL; t++) {}
        flush_now();
        check(ostore_verify(&st, reach, 0) == 0, "the store verifies with the walk under way");
    }
    flush_now();
    uint64_t            own1 = own_pages(1);
    struct ostore_stats now;
    ostore_stats(&st, &now);
    check(now.objects == 0 && now.dying == 0, "every object gone");
    check(
        st.free_pages + own1 == free0 + own0,
        "the free pages are a fresh store's but for the records' own");
    struct ostore_pair pair;
    check(ostore_reserve_work(&st, &pair, 1, OSTORE_RUN_PAGES), "can reserve again");
    ostore_return_work(&st, &pair, 1, OSTORE_RUN_PAGES);
}

/* What a delete may owe the flush is what it is admitted for, and no
 * less: of an owner and three records it owns, each in a table page
 * under a level-1 node of its own, the second it owns is deleted with
 * nothing else changed since a flush. Its page changes, those of the one
 * before it and the one
 * after it among the owner's, record 1's for the index's top, and its
 * bucket, each with the nodes above it. The flush then takes no page it
 * was not owed. */
static void delete_owed(void) {
    fresh(232);
    phase = "what a delete owes";
    held_other = held_by_set;
    memset(held_set, 0, sizeof held_set);
    journaling = 0;
    uint64_t made = 0;
    uint64_t at[4]; /* the owner, and three it owns, 1,200 records apart */
    for (uint32_t k = 0; k < 4; k++) {
        for (; made < 2 + 1200ull * k; made++) {
            uint64_t id[2] = { made + 1, 61 };
            check(ostore_create(&st, id, 1, 0, 0) == (int64_t)(2 + made), "a record between");
        }
        uint64_t id[2] = { made + 1, 62 };
        at[k] = 2 + made++;
        check(
            ostore_create(&st, id, 1, 0, k == 0 ? 0 : at[0]) == (int64_t)at[k], "one of the four");
        flush_now();
    }
    check(
        at[1] / 16 / 73 == 1 && at[2] / 16 / 73 == 2 && at[3] / 16 / 73 == 3,
        "each under a level-1 node of its own");
    check(st.owed == 0 && ostore_delete(&st, at[2]) == 0, "the third deleted");
    check(
        st.owed == 32 && st.owed <= OSTORE_OWED_DELETE,
        "four record paths and one bucket path counted");
    flush_now();
    check(ostore_verify(&st, reach, 0) == 0, "the store verifies with it being deleted");
    held_set[at[2]] = 0;
    walk_out(0);
    flush_now();
    check(ostore_record(&st, at[2]) == NULL && st.table.rec[at[3]].next == at[1], "it is gone");
}

/* A node lost under the walk, both its copies, a block's or with upper
 * the one above the blocks: it is reported, its own pages are let go of,
 * and what it named stays in use, lost with it; everything else of the
 * object is free. */
static void walk_lost(int upper) {
    fresh(240 + (uint64_t)upper);
    phase = "a node lost under the walk";
    held_other = held_by_set;
    memset(held_set, 0, sizeof held_set);
    journaling = 0;
    uint64_t id[2] = { 1, 41 };
    check(ostore_create(&st, id, 3 * BLOCK, 0, 0) == 2, "an object");
    check(write_fresh(2, 0, 3) == 0 && write_fresh(2, 1, 3) == 0, "two blocks of it");
    flush_now();
    check(ostore_verify(&st, reach, 0) == 0, "the store verifies before the break");
    uint64_t under = 0;
    for (uint64_t p = 0; p < dev_pages; p++) {
        const struct ostore_reach* r = &reach[p];
        int                        node = r->record == 2 && r->kind == OSTORE_AT_NODE;
        if (node && (upper ? r->level == 2 : r->level == 1 && r->pos == 1)) {
            dmain.mem[p * PAGE + 9] ^= 0x40;
        }
        under += r->record == 2 && (r->kind == OSTORE_AT_PAGE || node)
              && (upper ? r->level < 2 : r->kind == OSTORE_AT_PAGE && r->pos / BLOCK == 1);
    }
    check(under == (upper ? 2 * (171 + 2 * 5) : 171), "what the node names");
    check(ostore_delete(&st, 2) == 0, "the object deleted");
    reports_allowed = 1;
    reports_n = 0;
    walk_out(0);
    reports_allowed = 0;
    check(reports_n == 2, "the lost node's two copies reported");
    flush_now();
    check(st.table.head->used == 0, "the record is free");
    for (uint64_t p = 0; p < dev_pages; p++) {
        const struct ostore_reach* r = &reach[p];
        if (r->record != 2 || (r->kind != OSTORE_AT_PAGE && r->kind != OSTORE_AT_NODE)) {
            continue;
        }
        int used = (int)(st.live[p >> 6] >> (p & 63) & 1);
        int lost = upper ? r->level < 2 : r->kind == OSTORE_AT_PAGE && r->pos / BLOCK == 1;
        check(
            used == lost, "what the lost node named stays in use, and nothing else of the object");
    }
}

/* A progress no step of this core leaves, which a table another writer
 * made may have: inside a top of zeros, and inside a child of zeros below
 * a node. The open takes any progress within the tree, and the walk passes
 * the zeros from wherever it stands in them, so that such a drive is
 * walked out and does not end its embedder at every open. Forged in
 * memory and flushed, so that every hash on the drive is right: an object
 * of two levels never written, its progress 1; one of three levels with
 * block 1,100 alone written, its progress 600, inside the child of zeros
 * that covers blocks 512 to 1,023. Nothing lies below either progress, so
 * nothing is left of them. Then a top known with no place, which a step
 * passes as it passes zeros. */
static void walk_forged(void) {
    fresh(242);
    phase = "a progress no step leaves";
    held_other = held_by_set;
    memset(held_set, 0, sizeof held_set);
    journaling = 0;
    uint64_t a[2] = { 1, 43 };
    uint64_t b[2] = { 2, 43 };
    uint64_t c[2] = { 3, 43 };
    check(
        ostore_create(&st, a, 600, 0, 0) == 2 && ostore_create(&st, b, 1200 * BLOCK, 0, 0) == 3,
        "an object of two levels and one of three");
    check(write_fresh(3, 1100, 3) == 0, "block 1,100 of the second");
    held_set[2] = 1;
    held_set[3] = 1;
    check(ostore_delete(&st, 2) == 0 && ostore_delete(&st, 3) == 0, "both deleted, held");
    st.table.rec[2].progress = 1;
    st.table.rec[3].progress = 600;
    check(ostore_create(&st, c, 1, 0, 0) == 4, "a create, which marks their table page");
    flush_now();
    check(ostore_open(&st, &dmain, dev_pages) == 0, "the store with them opens");
    check(ostore_verify(&st, reach, 1) == 0, "and verifies");
    held_set[2] = 0;
    held_set[3] = 0;
    walk_out(0);
    flush_now();
    check(ostore_record(&st, 2) == NULL && ostore_record(&st, 3) == NULL, "both walked out");
    (void)own_pages(1);
    /* A top known and with no place, which the format can say, the open
     * takes and verify reports: the walk passes it from its progress. */
    phase = "a top of no place";
    uint64_t d[2] = { 4, 43 };
    uint64_t e[2] = { 5, 43 };
    int64_t  rec = ostore_create(&st, d, 600, 0, 0);
    check(rec >= 2, "an object of two levels");
    held_set[rec] = 1;
    check(ostore_delete(&st, (uint64_t)rec) == 0, "deleted, held");
    memset(st.table.rec[rec].top.hash, 0x5a, HASH);
    st.table.rec[rec].progress = 1;
    check(ostore_create(&st, e, 1, 0, 0) >= 2, "a create, which marks its table page");
    flush_now();
    check(ostore_open(&st, &dmain, dev_pages) == 0, "the store with a top of no place opens");
    held_set[rec] = 0;
    walk_out(0);
    flush_now();
    check(ostore_record(&st, (uint64_t)rec) == NULL, "walked out");
    (void)own_pages(1);
}

/* The bounds of a step, and of what a relative is asked. An original of
 * ten blocks, nine written whole, and its clone, their tops apart by a
 * block of the clone's own: the clone deleted, one step reads the clone's
 * top and the original's for each block it passes as the original's,
 * eight reads, and stands at block 7. The original then commits block 6,
 * which ends where the clone's walk stands, and lets go of what it
 * replaced: the clone has nothing that lies wholly below its progress
 * (rel_walk). With both gone nothing of them is left. Then an object
 * alone of 65 blocks written whole, which the walk lets go of without
 * reading a node of a block: one step passes OSTORE_STEP_MOVES of them and
 * no more. */
static void walk_bounds(void) {
    fresh(243);
    phase = "a step's bounds";
    held_other = held_by_set;
    memset(held_set, 0, sizeof held_set);
    journaling = 0;
    uint64_t id[2] = { 1, 44 };
    check(ostore_create(&st, id, 10 * BLOCK, 0, 0) == 2, "an original of ten blocks");
    for (uint64_t b = 0; b < 9; b++) {
        check(write_fresh(2, b, 1) == 0, "a block written whole");
    }
    id[0] = 2;
    check(ostore_clone(&st, 2, id, 0) == 3, "its clone");
    check(write_fresh(3, 9, 3) == 0, "a block of the clone's own");
    flush_now();
    check(ostore_delete(&st, 3) == 0 && ostore_step(&st) == 1, "the clone deleted, a step");
    check(st.table.rec[3].progress == 7, "a step stands where its reads stop it");
    check(write_fresh(2, 6, 5) == 0, "the original's block 6, at the clone's progress");
    walk_out(0);
    flush_now();
    check(ostore_delete(&st, 2) == 0, "the original deleted");
    walk_out(0);
    flush_now();
    (void)own_pages(1);
    phase = "a step's bounds";
    id[0] = 3;
    int64_t rec = ostore_create(&st, id, 65 * BLOCK, 0, 0);
    check(rec >= 2, "an object alone of 65 blocks");
    for (uint64_t b = 0; b < 65; b++) {
        check(write_fresh((uint64_t)rec, b, 1) == 0, "a block written whole");
    }
    flush_now();
    check(ostore_delete(&st, (uint64_t)rec) == 0 && ostore_step(&st) == 1, "deleted, a step");
    check(
        st.table.rec[rec].progress == OSTORE_STEP_MOVES,
        "a step that reads no node passes OSTORE_STEP_MOVES blocks");
    walk_out(0);
    flush_now();
    (void)own_pages(1);
}

/* Records made up to rec, objects of one page that stay; and then one at
 * rec, of flags under owner, which a multiple of 16 puts on a table page
 * of its own. */
static void made_to(uint64_t rec) {
    for (uint64_t n = st.table.head->count; n < rec; n++) {
        uint64_t id[2] = { n, 71 };
        check(ostore_create(&st, id, 1, 0, 0) == (int64_t)n, "a record between");
    }
}

static uint64_t made_at(uint64_t rec, uint64_t flags, uint64_t owner) {
    made_to(rec);
    uint64_t id[2] = { rec, 72 };
    check(ostore_create(&st, id, 1, flags, owner) == (int64_t)rec, "a record of a page of its own");
    held_set[rec] = 1;
    return rec;
}

/* What an operation changes of records other than its own, each record on
 * a table page of its own and a flush before and after each operation, so
 * that a page it changes and does not mark shows at the flush's begin
 * (owed_by_marks): a create under an owner changes the owner's former
 * first; a birth its record; a step that passes a born record the one the
 * walk stands after; a clone its original; and a step that frees the
 * clone the one before it in its family's ring. */
static void marks(void) {
    fresh(233);
    phase = "the pages an operation marks";
    held_other = held_by_set;
    memset(held_set, 0, sizeof held_set);
    journaling = 0;
    uint64_t owner = made_at(16, 0, 0);
    uint64_t first = made_at(32, 0, owner);
    uint64_t original = made_at(48, 0, 0);
    uint64_t born = made_at(64, OSTORE_REC_NEW, 0);
    uint64_t after = made_at(80, OSTORE_REC_NEW, 0); /* held, before the born on the list */
    flush_now();
    check(
        made_at(96, 0, owner) == 96 && st.table.rec[first].prev == 96,
        "one made under the owner, before its former first");
    flush_now();
    check(ostore_born(&st, born) == 0, "a birth");
    flush_now();
    check(
        ostore_step(&st) == 1 && st.dying == after && st.table.rec[after].dying == 0,
        "the born passed, after one held");
    flush_now();
    made_to(112);
    flush_now();
    uint64_t id[2] = { 112, 72 };
    check(ostore_clone(&st, original, id, 0) == 112, "a clone");
    flush_now();
    check(ostore_delete(&st, 112) == 0, "the clone deleted");
    flush_now();
    check(ostore_step(&st) == 1 && ostore_record(&st, 112) != NULL, "its tree let go of");
    flush_now();
    check(
        ostore_step(&st) == 1 && ostore_record(&st, 112) == NULL
            && st.table.rec[original].relative == 0,
        "its record freed, out of the ring");
    flush_now();
    check(ostore_verify(&st, reach, 0) == 0, "the store verifies");
    check(ostore_open(&st, &dmain, dev_pages) == 0, "and opens again");
}

/* Records forged: a store whose table holds a record that is well formed
 * in every way but one, which the open must refuse as corrupt
 * (docs/store_plan.md 13, "On the drive"): a state no record has, a link
 * to a record that does not name it back, a list that misses a record or
 * comes back to itself, an owner owned by what it owns, an id under two
 * records. Forged in the view as the nodes above are: the record's bytes
 * changed in its table page at both its places, or a slot's in its
 * bucket, the page's hash carried up to the superblock. The control, a
 * field written again as it is, opens and verifies. */
#define R_ID        0 /* a record's fields (lib/ostore.h, struct ostore_record) */
#define R_FLAGS     16
#define R_SIZE      24
#define R_OWNER     104
#define R_FIRST     112
#define R_NEXT      120
#define R_PREV      128
#define R_RELATIVE  136
#define R_PROGRESS  144
#define R_DYING     152
#define SB_DELETING 168
#define B_SLOT      32 /* a bucket's first slot, of 32 bytes: an id, its record */

/* Eight bytes at off of page q of object w made v, at both its places,
 * the page's hash carried up. */
static void forge_word(int w, uint64_t q, uint32_t off, uint64_t v) {
    struct ostore_ptr top;
    struct ostore_ptr x;
    uint64_t          h = 0;
    uint64_t          size = 0;
    forge_top(w, &top, &h, &size);
    forge_find(&top, h, 0, q, &x);
    uint8_t* b = forge_wr(forge_pg(x.place[0]));
    memcpy(b + off, &v, 8);
    memcpy(forge_wr(forge_pg(x.place[1])), b, PAGE);
    sha256(b, PAGE, x.hash);
    forge_set(w, 0, q, &x);
}

static void forge_rec(uint64_t rec, uint32_t off, uint64_t v) {
    forge_word(0, rec / 16, (uint32_t)(rec % 16) * 256 + off, v);
}

/* The view as forged opened: refused as corrupt, or with ok opened and
 * verified. Nothing may be reported. */
static void forged(int ok, const char* what) {
    snprintf(forge_what, sizeof forge_what, "records forged: %s", what);
    phase = forge_what;
    reports_allowed = 0;
    int64_t e = ostore_open(&vst, &dview, dev_pages);
    if (ok) {
        check(e == 0 && ostore_verify(&vst, vreach, 1) == 0, "the control opens and verifies");
    } else {
        check(e == OSTORE_E_CORRUPT, "the forged record refused as corrupt");
    }
    forge_clear();
}

/* Record 2 owns 5, 4 and 3, in that order; 6 is new and held; 7 is being
 * deleted and held, the dying list's first, before 6; 8 was deleted and is
 * free; 9 is an object alone. */
static void forge_records(void) {
    fresh(250);
    phase = "records forged";
    held_other = held_by_set;
    memset(held_set, 0, sizeof held_set);
    journaling = 0;
    for (uint64_t r = 2; r <= 9; r++) {
        uint64_t id[2] = { r, 51 };
        int64_t  e = ostore_create(
            &st, id, 1, r == 6 ? OSTORE_REC_NEW : 0, r >= 3 && r <= 5 ? 2 : 0);
        check(e == (int64_t)r, "a record to forge");
    }
    held_set[6] = 1;
    held_set[7] = 1;
    check(ostore_delete(&st, 7) == 0 && ostore_delete(&st, 8) == 0, "two of them deleted");
    walk_out(0);
    flush_now();
    check(ostore_verify(&st, reach, 0) == 0, "the store to forge verifies");
    check(
        st.dying == 7 && st.table.rec[7].dying == 6 && st.table.head->free == 8
            && st.table.head->used == 7 && st.table.rec[2].first == 5,
        "the records as the cases take them");
    forge_layout();
    forge_buf = malloc((uint64_t)FORGE_PAGES * PAGE);
    check(forge_buf != NULL, "the forge's pages");
    forge_clear();
    forge_rec(3, R_NEXT, 0);
    forged(1, "the control, a field written as it is");
    forge_rec(9, R_FLAGS, OSTORE_REC_USED | 128);
    forged(0, "a flag of no meaning");
    forge_rec(9, R_FLAGS, OSTORE_REC_USED | OSTORE_REC_NEW);
    forged(0, "new and not on the dying list");
    forge_rec(9, R_FLAGS, OSTORE_REC_USED | OSTORE_REC_LISTED);
    forged(0, "on the dying list by its flag, and not on it");
    forge_rec(
        7, R_FLAGS, OSTORE_REC_USED | OSTORE_REC_NEW | OSTORE_REC_DELETING | OSTORE_REC_LISTED);
    forged(0, "new and being deleted, out of the index as one being deleted is");
    forge_rec(7, R_OWNER, 2);
    forge_rec(7, R_NEXT, 5);
    forge_rec(5, R_PREV, 7);
    forge_rec(2, R_FIRST, 7);
    forged(0, "being deleted and among an owner's, linked both ways");
    forge_rec(9, R_DYING, 6);
    forged(0, "a dying link in a record not on the list");
    forge_rec(9, R_PROGRESS, 1);
    forged(0, "a progress in one that is not being deleted");
    forge_rec(7, R_PROGRESS, 2);
    forged(0, "a progress past its tree");
    forge_rec(9, R_OWNER, 8);
    forged(0, "an owner that is a free record");
    forge_rec(9, R_OWNER, 2);
    forged(0, "an owner that does not list it");
    forge_rec(4, R_NEXT, 0);
    forged(0, "an owner's list cut short");
    forge_rec(2, R_FIRST, 4);
    forged(0, "an owner's first that has one before it");
    forge_rec(3, R_PREV, 5);
    forged(0, "a neighbour that does not name it back");
    forge_rec(5, R_NEXT, 0);
    forge_rec(4, R_PREV, 3);
    forge_rec(3, R_NEXT, 4);
    forged(0, "two owned that name each other, a ring no owner's first reaches");
    uint64_t k9 = 0;
    while (k9 < st.table.bucket[0].count && st.table.bucket[0].slot[k9].record != 9) {
        k9++;
    }
    check(st.table.rec[1].size == 1 && k9 < st.table.bucket[0].count, "one bucket, record 9 in it");
    forge_rec(9, R_ID, 3);
    forge_word(1, 0, B_SLOT + 32 * (uint32_t)k9, 3);
    forged(0, "two records under one id, each in the index");
    forge_rec(2, R_OWNER, 3);
    forge_rec(3, R_FIRST, 2);
    forged(0, "an owner owned by what it owns");
    uint64_t zero = 0;
    forge_sb_put(SB_DELETING, &zero, 8);
    forged(0, "the dying list lost");
    forge_rec(6, R_DYING, 7);
    forged(0, "the dying list come back to itself");
    forge_rec(0, 0, 0);
    forged(0, "a free record on no list");
    forge_rec(8, R_NEXT, 8);
    forged(0, "the free list come back to itself");
    forge_rec(8, R_SIZE, 1);
    forged(0, "a free record with a field");
    forge_rec(0, 16, 8);
    forged(0, "more records in use than there are");
    forge_rec(9, R_RELATIVE, 8);
    forged(0, "a relative that is a free record");
    free(forge_buf);
}

int main(int argc, char** argv) {
    j_old = malloc((uint64_t)JOURNAL_MAX * PAGE);
    srcbuf = malloc(BLOCK_BYTES);
    readbuf = malloc(BLOCK_BYTES);
    reach = calloc(BIG_PAGES, sizeof *reach);
    vreach = calloc(BIG_PAGES, sizeof *vreach);
    over = calloc(BIG_PAGES, sizeof *over);
    first_of = calloc(BIG_PAGES, sizeof *first_of);
    last_kept = calloc(BIG_PAGES, sizeof *last_kept);
    check(
        j_old != NULL && srcbuf != NULL && readbuf != NULL && reach != NULL && vreach != NULL
            && over != NULL && first_of != NULL && last_kept != NULL,
        "the buffers");
    zero_hashes();
    if (argc == 3 && !strcmp(argv[1], "--start-backlog")) {
        start_backlog(argv[2]);
        return 0;
    }
    if (argc != 1) {
        fprintf(stderr, "usage: ostoretest [--start-backlog new-disk.img]\n");
        return 2;
    }
    if (getenv("OSTORE_DEBUG_PAGE") != NULL) {
        debug_page = strtoull(getenv("OSTORE_DEBUG_PAGE"), NULL, 10);
    }
    private_leaves();
    adopt_spills();
    stream_relatives();
    plan_generations();
    prepare_roots(0);
    prepare_roots(1);
    fragmented_admission();
    flush_admission();
    private_full();
    pinned_whole();
    pinned_sparse();
    for (uint64_t seed = 1; seed <= SEEDS; seed++) {
        run_seed(seed, 4 * SMALL_PAGES, SMALL_PAGES, OPS);
    }
    run_seed(SEEDS + 1, BIG_PAGES, BIG_PAGES, 40);
    large_geometry();
    smaller();
    growth_cut_twice();
    fill();
    room();
    records();
    index_grown();
    raise();
    forge();
    bucket();
    family();
    dense();
    reservation_test(1);
    reservation_test(0);
    discard_nonresident();
    shared_whole();
    limits();
    deleting();
    for (uint32_t order = 0; order < 4; order++) {
        delete_clone(order);
    }
    delete_tall(0);
    delete_tall(1);
    delete_short();
    walk_states();
    many_owned();
    fill_delete();
    delete_owed();
    walk_lost(0);
    walk_lost(1);
    walk_forged();
    walk_bounds();
    marks();
    forge_records();
    printf(
        "ostoretest: %d seeds and one on 32 GiB, %" PRIu64 " operations, %" PRIu64
        " commits (%" PRIu64 " refused for room), %" PRIu64 " deletes, %" PRIu64
        " steps of the walk, %" PRIu64 " objects it freed, %" PRIu64 " flushes, %" PRIu64
        " cuts (%" PRIu64 " losing writes since a sync), %" PRIu64 " pages broken, %" PRIu64
        " volumes grown, %" PRIu64 " opens again: ok\n",
        SEEDS,
        stat_ops,
        stat_commits,
        stat_full,
        stat_deletes,
        stat_steps,
        stat_freed,
        stat_flushes,
        stat_cuts,
        stat_drops,
        stat_breaks,
        stat_grows,
        stat_reopens);
    free(j_old);
    free(srcbuf);
    free(readbuf);
    return 0;
}
