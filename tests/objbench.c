/* tests/objbench: the object store's numbers (docs/store_plan.md, step 2),
 * as the cell measures them with CNTVCT_EL0; the bytes each commit wrote
 * are in Bedrock's commit lines. A commit of one page, 200 times, into an
 * object of one page, into an object of one full block, and into an
 * object of 1 GiB with a page in every block and the written block full;
 * then objects of one page, a word written in each, created and committed
 * 64 to a commit until the sample is complete or the store is full.
 * The next boot opens each by id and reads its word, which loads its
 * block, timed; Bedrock's line at that boot's start says what opening the
 * store with them took. A first boot retains the sample: run it
 * with incognito=1, or on an image of its own for the second boot. */
#include "cell/cell.h"

#define SAY(s)      cell_write(s, sizeof s - 1)
#define ROUNDS      200
#define LARGE       512 /* blocks: 1 GiB */
#define BATCH       SYS_TX_SPACES_MAX
#define OBJECTS_MAX 16384
#define WORDS       (SYS_PAGE_SIZE / 8) /* a page's */

struct record {
    uint64_t boots;
    uint64_t count;
    uint64_t id[OBJECTS_MAX][2];
};

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

static uint64_t us(uint64_t ticks) {
    return ticks * 1000000 / cell_ticks_per_second();
}

static void fail(const char* what) {
    SAY("objbench: FAILED: ");
    put_str(what);
    SAY("\n");
    cell_exit(1);
}

static void expect(int ok, const char* what) {
    if (!ok) {
        fail(what);
    }
}

/* The mean, the least and the most of n times, in microseconds. */
static void put_times(uint64_t sum, uint64_t least, uint64_t most, uint64_t n) {
    SAY("mean ");
    put_u64(us(sum / n));
    SAY(" us, least ");
    put_u64(us(least));
    SAY(", most ");
    put_u64(us(most));
    SAY("\n");
}

/* ROUNDS commits of the word at w, each a new value, without SYNC. */
static void rounds(int64_t h, uint64_t* w, const char* what) {
    uint64_t sum = 0;
    uint64_t least = ~(uint64_t)0;
    uint64_t most = 0;
    for (uint64_t i = 1; i <= ROUNDS; i++) {
        *w = i;
        uint64_t t0 = cell_ticks();
        expect(cell_commit(&h, 1, 0) > 0, "a round commits");
        uint64_t t = cell_ticks() - t0;
        sum += t;
        least = t < least ? t : least;
        most = t > most ? t : most;
    }
    SAY("objbench: a commit of one page into ");
    put_str(what);
    SAY(", ");
    put_u64(ROUNDS);
    SAY(" of them: ");
    put_times(sum, least, most, ROUNDS);
}

/* A word in every page of a block. */
static void block_fill(uint64_t* block, uint64_t salt) {
    for (uint64_t i = 0; i < SYS_BLOCK_SIZE / SYS_PAGE_SIZE; i++) {
        block[i * WORDS] = salt + i + 1;
    }
}

static void commits(void) {
    uint64_t id[2];
    int64_t  h = cell_space_create(cell_store_handle(), 1, 0, id);
    expect(h > 0, "an object of one page");
    uint64_t* p = cell_space_map(h, 0, 1);
    expect(p != 0, "it maps");
    p[0] = 1;
    expect(cell_commit(&h, 1, 0) > 0, "its first commit");
    rounds(h, &p[0], "an object of one page");

    h = cell_space_create(cell_store_handle(), 1, 0, id);
    expect(h > 0, "an object of one block");
    p = cell_space_map(h, 0, 1);
    expect(p != 0, "it maps");
    block_fill(p, 0);
    expect(cell_commit(&h, 1, 0) > 0, "its first commit");
    rounds(h, &p[7 * WORDS], "an object of one full block");

    h = cell_space_create(cell_store_handle(), LARGE, 0, id);
    expect(h > 0, "an object of 1 GiB");
    p = cell_space_map(h, 0, LARGE);
    expect(p != 0, "it maps");
    for (uint64_t b = 0; b < LARGE; b++) {
        uint64_t* block = p + b * (SYS_BLOCK_SIZE / 8);
        if (b == 1) {
            block_fill(block, 0);
        } else {
            block[3 * WORDS] = b + 1;
        }
        if (b % 128 == 127) { /* within the pool's units */
            expect(cell_commit(&h, 1, 0) > 0, "a quarter of it commits");
        }
    }
    rounds(h, p + SYS_BLOCK_SIZE / 8 + 7 * WORDS, "an object of 1 GiB, its block full");
}

/* Sample up to OBJECTS_MAX one-page objects, BATCH to a commit. */
static void objects(struct record* rec, int64_t heap) {
    uint64_t t0 = cell_ticks();
    uint64_t commit_ticks = 0;
    int64_t  refused = 0;
    while (refused == 0 && rec->count < OBJECTS_MAX) {
        int64_t  h[BATCH];
        uint64_t n = 0;
        for (; n < BATCH && rec->count < OBJECTS_MAX; n++) {
            uint64_t id[2]; /* in RAM, where Bedrock writes it, then into the heap */
            int64_t  r = cell_space_create(cell_store_handle(), 1, 0, id);
            if (r < 0) {
                refused = r;
                break;
            }
            rec->id[rec->count][0] = id[0];
            rec->id[rec->count][1] = id[1];
            h[n] = r;
            uint64_t* p = cell_space_map(r, 0, 1);
            expect(p != 0, "an object maps");
            p[0] = rec->count + 1;
            rec->count++;
        }
        if (n != 0) {
            uint64_t t1 = cell_ticks();
            expect(cell_commit(h, n, 0) > 0, "a batch of objects commits");
            commit_ticks += cell_ticks() - t1;
        }
        for (uint64_t k = 0; k < n; k++) {
            expect(cell_space_close(h[k]) == 0, "an object closes");
        }
    }
    expect(cell_commit(&heap, 1, SYS_COMMIT_SYNC) > 0, "the ids commit");
    SAY("objbench: ");
    put_u64(rec->count);
    SAY(" objects of one page created, written and committed in ");
    put_u64(us(cell_ticks() - t0) / 1000);
    SAY(" ms, of which the commits ");
    put_u64(us(commit_ticks) / 1000);
    if (refused) {
        SAY(" ms, next create refused with ");
        put_u64((uint64_t)-refused);
        SAY("\n");
        expect(refused == SYS_E_FULL, "expected store capacity refusal");
    } else {
        SAY(" ms, reached benchmark sample limit\n");
    }
}

/* Each object opened by id and its word read, the read loading its
 * block; in an order that skips about the store, object k * 1021 mod
 * the count, so that no load finds the one before it read ahead. */
static void loads(const struct record* rec) {
    uint64_t sum = 0;
    uint64_t least = ~(uint64_t)0;
    uint64_t most = 0;
    uint64_t step = rec->count % 1021 == 0 ? 1019 : 1021; /* primes: a permutation */
    for (uint64_t j = 0; j < rec->count; j++) {
        uint64_t k = j * step % rec->count;
        int64_t  h = cell_space_open(cell_store_handle(), rec->id[k]);
        expect(h > 0, "an object opens by id");
        volatile uint64_t* p = cell_space_map(h, 0, 1);
        expect(p != 0, "an object maps");
        uint64_t t0 = cell_ticks();
        uint64_t v = p[0];
        uint64_t t = cell_ticks() - t0;
        expect(v == k + 1, "an object's word as written");
        sum += t;
        least = t < least ? t : least;
        most = t > most ? t : most;
        expect(cell_space_close(h) == 0, "an object closes");
    }
    SAY("objbench: ");
    put_u64(rec->count);
    SAY(" objects opened by id, the first read of each loading its block: ");
    put_times(sum, least, most, rec->count);
}

void cell_main(const struct sys_boot_info* boot) {
    struct record* rec = cell_root();
    if (rec == 0) {
        rec = cell_palloc(sizeof *rec);
        expect(rec != 0, "the record");
        cell_set_root(rec);
    }
    rec->boots++;
    int64_t heap = (int64_t)boot->heap;
    if (rec->boots == 1) {
        commits();
        objects(rec, heap);
    } else {
        loads(rec);
        expect(cell_commit(&heap, 1, 0) > 0, "the boot's count");
    }
    SAY("objbench: ok\n");
}
