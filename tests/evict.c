/* tests/evict: a space larger than the block pool, mapped whole and read
 * (docs/project.md 10). A space of 640 blocks, a quarter more than the
 * pool's 512 huge units, is written in batches of 64, each mapped,
 * tagged, committed and closed: every block has a tag on its first and
 * last page, blocks 1 to 8 one on every page. Then what a first access
 * costs, timed from the cell: a map of one block and its first load, for
 * block 0 on a small unit, for a huge block of a whole revision, one of a
 * revision of two pages and one never written, and the map and the first
 * store of a block never written. Then the whole space in one mapping,
 * which loads nothing, read and verified start to end and back: every
 * first access loads its block, and once the pool is full each load
 * evicts the clean block loaded longest ago. A second cell, spawned while
 * the 640 blocks are mapped, writes, commits and reads back a space of
 * its own beside them; the space is verified again after it. Last, two
 * seconds of NOP round trips beside a cell that reads the space in a
 * loop, as tests/stall times them beside commits: what a doorbell waits
 * while another cell's first accesses load blocks under Bedrock's lock. Bedrock's
 * pool line at the end says how many first accesses there were, how many
 * blocks were loaded and how many evicted. Run with incognito=1: it leaves
 * two spaces in the store.
 *   ./run.sh incognito=1 _build/tests/evict.bin */
#include "cell/cell.h"

#define UNITS  (SYS_BLOCK_POOL_LEAST / SYS_BLOCK_SIZE) /* the huge units of 2,048 MiB, 512 */
#define BLOCKS (UNITS + UNITS / 4)                     /* 640 */
#define BATCH  64
#define WHOLE  8 /* blocks 1 to 8 are whole revisions */
#define PAGES  (SYS_BLOCK_SIZE / SYS_PAGE_SIZE)
#define TIMED  8  /* blocks of each kind a first access is timed on */
#define MINE   16 /* the second cell's blocks */
#define SAY(s) cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void fail(const char* what) {
    SAY("evict: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

static void put_hex(uint64_t v) {
    static const char digits[] = "0123456789abcdef";
    char              buf[18] = { '0', 'x' };
    for (uint32_t i = 0; i < 16; i++) {
        buf[2 + i] = digits[(v >> (60 - 4 * i)) & 0xf];
    }
    cell_write(buf, sizeof buf);
}

/* The word at w, read as got, is not the tag it should be: where, what
 * was there, what a second read finds and what should have been, then the
 * failure. */
static void wrong(
    const char* who, uint64_t b, const volatile uint64_t* w, uint64_t got, uint64_t want) {
    SAY("evict: ");
    uint64_t n = 0;
    while (who[n] != 0) {
        n++;
    }
    cell_write(who, n);
    SAY(": block ");
    put_u64(b);
    SAY(" holds ");
    put_hex(got);
    SAY(", read again ");
    put_hex(*w);
    SAY(", where its tag is ");
    put_hex(want);
    SAY("\n");
    fail("a block's tag");
}

static uint64_t us(uint64_t ticks) {
    return ticks * 1000000u / cell_ticks_per_second();
}

/* The word at the start of page p of block b: the parent's space, or with
 * MINE_TAG the second cell's, so that a word in the wrong place says
 * whose it is; a bit that no block or page number reaches and the
 * prefix's own bits do not set. */
#define MINE_TAG (SYS_U64(1) << 31)
static uint64_t tag(uint64_t b, uint64_t p) {
    return 0x6576696300000000u | b << 12 | p;
}

static uint64_t* word(uint8_t* base, uint64_t b, uint64_t p) {
    return (uint64_t*)(void*)(base + b * SYS_BLOCK_SIZE + p * SYS_PAGE_SIZE);
}

/* The space written: batches of BATCH blocks, each through a handle of its
 * own that is closed after the commit, so that no batch's blocks stay. */
static void write_space(const uint64_t id[2]) {
    for (uint64_t first = 0; first < BLOCKS; first += BATCH) {
        int64_t h = cell_space_open(cell_store_handle(), id);
        EXPECT(h > 0, "the space by id for a batch");
        uint8_t* p = cell_space_map(h, first, BATCH);
        EXPECT(p != NULL, "a batch maps");
        for (uint64_t b = first; b < first + BATCH; b++) {
            uint8_t* base = p - first * SYS_BLOCK_SIZE;
            if (b >= 1 && b <= WHOLE) {
                for (uint64_t q = 0; q < PAGES; q++) {
                    *word(base, b, q) = tag(b, q);
                }
            } else {
                *word(base, b, 0) = tag(b, 0);
                *word(base, b, PAGES - 1) = tag(b, PAGES - 1);
            }
        }
        EXPECT(cell_commit(&h, 1, 0) > 0, "a batch's commit");
        EXPECT(cell_space_close(h) == 0, "a batch closes");
    }
}

/* One block of the space mapped through a handle of its own, the map and
 * the first access timed; the access a load of its first word, or a store
 * to it. Added to *map and *first, in ticks. */
static void time_one(
    const uint64_t id[2], uint64_t b, int store, uint64_t expect, uint64_t* map, uint64_t* first) {
    int64_t h = cell_space_open(cell_store_handle(), id);
    EXPECT(h > 0, "the space by id for a timed block");
    uint64_t va = cell_space_reserve(h, 1);
    EXPECT(va != 0, "a slot for a timed block");
    uint64_t t0 = cell_ticks();
    EXPECT(cell_space_map_at(h, b, 1, va, NULL) == 0, "a timed block maps");
    uint64_t           t1 = cell_ticks();
    volatile uint64_t* w = (volatile uint64_t*)(uintptr_t)va;
    uint64_t           got = 0;
    if (store) {
        *w = expect;
    } else {
        got = *w;
    }
    uint64_t t2 = cell_ticks();
    EXPECT(store || got == expect, "a timed block's first word");
    *map += t1 - t0;
    *first += t2 - t1;
    if (store) {
        EXPECT(cell_commit(&h, 1, 0) > 0, "a timed store's commit"); /* no dirt left behind */
    }
    EXPECT(cell_space_close(h) == 0, "a timed block closes");
}

static void time_kind(
    const char* what, uint64_t size, const uint64_t id[2], uint64_t first, int store, int fresh) {
    uint64_t map = 0;
    uint64_t access = 0;
    for (uint64_t i = 0; i < TIMED; i++) {
        uint64_t b = first + i;
        time_one(id, b, store, fresh ? 0 : tag(b, 0), &map, &access);
    }
    SAY("evict: ");
    cell_write(what, size);
    SAY(": the map ");
    put_u64(us(map) / TIMED);
    SAY(" us, the first ");
    if (store) {
        SAY("store ");
    } else {
        SAY("load ");
    }
    put_u64(us(access) / TIMED);
    SAY(" us, together ");
    put_u64(us(map + access) / TIMED);
    SAY(" us\n");
}

#define TIME_KIND(s, id, first, store, fresh) time_kind(s, sizeof s - 1, id, first, store, fresh)

/* Every block of the mapping at p, in order or backwards: its two tags,
 * the first access timed. */
static void verify(uint8_t* p, int backwards, const char* what, uint64_t what_size) {
    uint64_t total = 0;
    uint64_t longest = 0;
    uint64_t slow = 0; /* first accesses of 10 us or more: the ones that left the cell */
    uint64_t start = cell_ticks();
    for (uint64_t i = 0; i < BLOCKS; i++) {
        uint64_t                 b = backwards ? BLOCKS - 1 - i : i;
        uint64_t                 t0 = cell_ticks();
        volatile const uint64_t* w = word(p, b, 0);
        uint64_t                 v = *w;
        uint64_t                 d = cell_ticks() - t0;
        if (v != tag(b, 0)) {
            wrong("a first tag", b, w, v, tag(b, 0));
        }
        volatile const uint64_t* l = word(p, b, PAGES - 1);
        uint64_t                 last = *l;
        if (last != tag(b, PAGES - 1)) {
            wrong("a last tag", b, l, last, tag(b, PAGES - 1));
        }
        total += d;
        longest = d > longest ? d : longest;
        slow += us(d) >= 10;
    }
    uint64_t all = cell_ticks() - start;
    SAY("evict: ");
    cell_write(what, what_size);
    SAY(": 640 blocks verified in ");
    put_u64(us(all) / 1000);
    SAY(" ms; ");
    put_u64(slow);
    SAY(" first accesses left the cell, ");
    put_u64(slow == 0 ? 0 : us(total) / slow);
    SAY(" us each on average, the longest ");
    put_u64(us(longest));
    SAY(" us\n");
}

#define VERIFY(p, backwards, s) verify(p, backwards, s, sizeof s - 1)

/* The next event that is not a COMMITTED, which the commits without SYNC
 * send, nor the second cell's READY or ENDED, on its Cell handle. */
static const struct sys_event* next_event(void) {
    for (;;) { /* Bound: the commits made, each one COMMITTED at most, and two more */
        const struct sys_event* e = cell_event_wait();
        if (e->kind != SYS_EVENT_COMMITTED && e->kind != SYS_EVENT_READY
            && e->kind != SYS_EVENT_ENDED)
        {
            return e;
        }
        cell_event_done();
    }
}

/* A first load through a window onto a block that another window of the
 * cell has loaded already: the exit and the memslot, with no read. */
static void time_mapped(const uint64_t id[2]) {
    uint64_t total = 0;
    for (uint64_t i = 0; i < TIMED; i++) {
        uint64_t b = 1 + WHOLE + TIMED + i;
        int64_t  a = cell_space_open(cell_store_handle(), id);
        int64_t  c = cell_space_open(cell_store_handle(), id);
        EXPECT(a > 0 && c > 0, "two handles for a loaded block");
        const volatile uint64_t* wa = cell_space_map(a, b, 1);
        const volatile uint64_t* wc = cell_space_map(c, b, 1);
        EXPECT(wa != NULL && wc != NULL, "a block mapped twice");
        EXPECT(*wa == tag(b, 0), "the first window's load");
        uint64_t t0 = cell_ticks();
        uint64_t v = *wc;
        total += cell_ticks() - t0;
        EXPECT(v == tag(b, 0), "the second window's load");
        EXPECT(cell_space_close(a) == 0 && cell_space_close(c) == 0, "the two handles close");
    }
    SAY("evict: a block another window has loaded: the first load ");
    put_u64(us(total) / TIMED);
    SAY(" us\n");
}

/* Entry 1, the second cell: a space of its own, written, committed and
 * read back, while its parent maps more than the pool holds; its result
 * back on the SEND end of its first message. */
static void second(void) {
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->ncaps == 1, "the second cell's first message");
    int64_t out = (int64_t)e->caps[0];
    cell_event_done();
    uint64_t id[2];
    int64_t  h = cell_space_create(cell_store_handle(), MINE, 0, id);
    EXPECT(h > 0, "the second cell's space");
    uint8_t* p = cell_space_map(h, 0, MINE);
    EXPECT(p != NULL, "the second cell's space maps");
    for (uint64_t b = 0; b < MINE; b++) {
        *word(p, b, 0) = tag(b, 0) | MINE_TAG;
    }
    EXPECT(cell_commit(&h, 1, 0) > 0, "the second cell's commit");
    for (uint64_t b = 0; b < MINE; b++) {
        EXPECT(*word(p, b, 0) == (tag(b, 0) | MINE_TAG), "the second cell's tags");
    }
    uint64_t done = MINE;
    EXPECT(cell_msg_send(out, &done, sizeof done, NULL, 0, 0) == 0, "the second cell's answer");
    cell_exit(0);
}

/* Entry 2: the space whose id the first message carries, mapped whole and
 * read in a loop, until the parent drops the Cell handle. Each block's
 * first access in the first round faults and exits to Bedrock, over 100 us,
 * since no window of a new cell has memory before it does: one that takes
 * under 10 us took no fault at all, read through a translation that
 * neither Bedrock nor the guest's KVM made, which the cell alone can see. A
 * first access that faults and is answered without Bedrock, about 66 us, is
 * not told apart here; its word is compared like any other. */
static void reader(void) {
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->size == 2 * sizeof(uint64_t), "the reader's id");
    uint64_t id[2];
    memcpy(id, e->payload, sizeof id);
    cell_event_done();
    int64_t h = cell_space_open(cell_store_handle(), id);
    EXPECT(h > 0, "the reader's handle");
    uint8_t* p = cell_space_map(h, 0, BLOCKS);
    EXPECT(p != NULL, "the reader's mapping");
    for (uint64_t round = 0;; round++) { /* Bound: the parent's drop of the Cell handle */
        for (uint64_t b = 0; b < BLOCKS; b++) {
            volatile const uint64_t* w = word(p, b, 0);
            uint64_t                 t0 = cell_ticks();
            uint64_t                 v = *w;
            uint64_t                 d = cell_ticks() - t0;
            if (round == 0 && us(d) < 10) {
                SAY("evict: the reader: the first access to block ");
                put_u64(b);
                SAY(" took no fault, and read ");
                put_hex(v);
                SAY("\n");
                fail("a window read before it had memory");
            }
            if (v != tag(b, 0)) {
                wrong("the reader", b, w, v, tag(b, 0));
            }
        }
    }
}

/* Two seconds of NOP round trips, each timed, as tests/stall's. */
static void probe(void) {
    uint64_t freq = cell_ticks_per_second();
    uint64_t end = cell_ticks() + 2 * freq;
    uint64_t count = 0;
    uint64_t sum = 0;
    uint64_t longest = 0;
    uint64_t slow = 0;   /* a millisecond or more */
    uint64_t slower = 0; /* five or more */
    uint64_t t0 = cell_ticks();
    while (t0 < end) { /* Bound: the counter runs */
        EXPECT(hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0) == 0, "NOP");
        uint64_t t1 = cell_ticks();
        uint64_t d = t1 - t0;
        count++;
        sum += d;
        longest = d > longest ? d : longest;
        slow += d >= freq / 1000;
        slower += d >= freq / 200;
        t0 = t1;
    }
    SAY("evict: beside a cell that reads the space in a loop: ");
    put_u64(count);
    SAY(" round trips, mean ");
    put_u64(sum * 1000000000u / freq / count);
    SAY(" ns, the longest ");
    put_u64(us(longest));
    SAY(" us, ");
    put_u64(slow);
    SAY(" of 1 ms or more, ");
    put_u64(slower);
    SAY(" of 5 ms or more\n");
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        second();
    }
    if (boot->entry == 2) {
        reader();
    }
    uint64_t id[2];
    int64_t  made = cell_space_create(cell_store_handle(), BLOCKS, 0, id);
    EXPECT(made > 0, "a space of 640 blocks");
    /* A commit names it, so that it outlives the handle (docs/store_plan.md 13). */
    EXPECT(cell_commit(&made, 1, 0) > 0 && cell_cap_drop(made) == 0, "the creating handle goes");
    write_space(id);
    SAY("evict: 640 blocks written and committed in batches of 64\n");
    uint64_t fresh[2];
    int64_t  f = cell_space_create(cell_store_handle(), 2 * TIMED + 1, 0, fresh);
    EXPECT(
        f > 0 && cell_commit(&f, 1, 0) > 0 && cell_cap_drop(f) == 0,
        "a fresh space for the timings");
    TIME_KIND("block 0 of two pages, small", id, 0, 0, 0);
    TIME_KIND("a block of a whole revision", id, 1, 0, 0);
    TIME_KIND("a block of a revision of two pages", id, 1 + WHOLE, 0, 0);
    TIME_KIND("a block never written", fresh, 1, 0, 1);
    TIME_KIND("a block never written, stored to", fresh, 1 + TIMED, 1, 1);
    time_mapped(id);
    int64_t h = cell_space_open(cell_store_handle(), id);
    EXPECT(h > 0, "the space by id");
    uint64_t t0 = cell_ticks();
    uint8_t* p = cell_space_map(h, 0, BLOCKS);
    uint64_t t1 = cell_ticks();
    EXPECT(p != NULL, "640 blocks map at once");
    SAY("evict: 640 blocks mapped in one SPACE_MAP in ");
    put_u64(us(t1 - t0));
    SAY(" us, a quarter more than the pool's huge units\n");
    VERIFY(p, 0, "start to end");
    VERIFY(p, 1, "end to start");
    int64_t s;
    int64_t r = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &s);
    EXPECT(r > 0 && s > 0, "a Channel for the second cell");
    int64_t child = cell_fork(1, NULL, 0, &s, 1);
    EXPECT(child > 0, "the second cell starts beside the 640 mapped blocks");
    EXPECT(hcall(SYS_OP_MSG_RECV, (uint64_t)r, 1, 0, 0, 0, 0) == 1, "a credit");
    const struct sys_event* e = next_event();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->size == sizeof(uint64_t), "the second cell's answer");
    uint64_t done;
    memcpy(&done, e->payload, sizeof done);
    cell_event_done();
    EXPECT(done == MINE, "the second cell's blocks");
    SAY("evict: a second cell started beside them, and wrote, committed and read back 16 blocks\n");
    VERIFY(p, 0, "start to end again");
    EXPECT(cell_space_close(h) == 0, "the space closes");
    int64_t reader_cell = cell_fork(2, id, sizeof id, NULL, 0);
    EXPECT(reader_cell > 0, "the reader starts");
    probe();
    EXPECT(cell_cap_drop(reader_cell) == 0, "the reader ends");
    SAY("evict: ok\n");
    cell_exit(0);
}
