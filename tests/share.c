/* tests/share: cells of one binary on one heap at once (docs/m2.md 4, "The
 * header under two cells"). Run two of it on a new heap:
 * ./run.sh incognito=1 _build/tests/share.bin _build/tests/share.bin. Up to
 * eight run too, but they start one after another, so that fewer of them
 * meet in the header and at the root. The cells wait for the same tick of
 * the host's clock and then look for the root record together, so that
 * several find none and each record one: the first is the heap's and the
 * others get it back. Most runs race so; a cell that comes late finds the
 * root there, and now and then all but one do. Each then takes a number
 * from it, allocates 3,000 pieces of 16 to 48 bytes, tags every word with
 * a tag of its own and commits the heap every 40 pieces, which closes
 * every cell's windows under the others' allocations. At the end it
 * checks that its tags are all there, no word another cell's, that the
 * root is the record it was given and that no two cells recorded it.
 * incognito=1 because the commits are real: without it the next boots go
 * on in the same heap, which fills after three runs of four, and the app
 * then says so and exits until the store image is deleted. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

#define PIECES       3000 /* per cell */
#define COMMIT_EVERY 40
#define CELLS_MAX    8
#define PIECE_MAX    48                 /* bytes of heap, the largest piece */
#define TICK_NS      SYS_U64(100000000) /* 100 ms: cells of a boot mostly start within one */

struct shared {
    uint64_t cells;     /* numbers taken */
    uint64_t recorders; /* cells that recorded this record as the root: never two */
};

static uint64_t* pieces[PIECES];
static uint32_t  words[PIECES];

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

/* The heap's used, from its header (docs/store.md, "The heap header"). */
static uint64_t heap_used(void) {
    return __atomic_load_n((uint64_t*)(SYS_HEAP_VA + 16), __ATOMIC_SEQ_CST);
}

/* A word's tag: the cell's own, then the piece and the word. */
static uint64_t tag(uint64_t own, uint32_t piece, uint32_t word) {
    return (own << 20) | ((uint64_t)piece << 8) | word;
}

/* PIECES pieces, every word tagged. Returns the words that were not zero
 * when their piece arrived: another cell's. */
static uint64_t allocate(uint64_t id, uint64_t own, int64_t heap) {
    uint64_t bad = 0;
    for (uint32_t i = 0; i < PIECES; i++) {
        uint32_t  n = 1 + (i + (uint32_t)id) % 5; /* 8 to 40 bytes: 16, 32 or 48 of heap */
        uint64_t* p = cell_palloc(n * 8);
        for (uint32_t k = 0; k < n; k++) {
            bad += p[k] != 0;
            p[k] = tag(own, i, k);
        }
        pieces[i] = p;
        words[i] = n;
        if (i % COMMIT_EVERY == COMMIT_EVERY - 1) {
            cell_assert(cell_commit(&heap, 1, 0) > 0);
        }
    }
    return bad;
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t heap = (int64_t)boot->heap;
    if (heap_used() + CELLS_MAX * PIECES * PIECE_MAX > SYS_BLOCK_SIZE) {
        SAY("share: the heap has no room left for a run: delete _build/store.img\n");
        cell_exit(1);
    }
    /* The record this cell would record as the root, allocated before the
     * cells come together: the commit then closes every cell's window, so
     * that the store of the root is each cell's first to a closed window
     * and waits for Bedrock, while the others look and find none too. */
    struct shared* mine = cell_root() == NULL ? cell_palloc(sizeof *mine) : NULL;
    cell_assert(cell_commit(&heap, 1, 0) > 0);
    uint64_t tick = cell_time() / TICK_NS + 1;
    while (cell_time() / TICK_NS < tick) {}
    struct shared* s = cell_root();
    if (s != NULL) {
        mine = NULL; /* found: this cell records none */
    } else {
        s = cell_set_root(mine);
    }
    if (s == mine) { /* this cell's: no other was handed the same record, or it counts too */
        (void)__atomic_add_fetch(&s->recorders, 1, __ATOMIC_SEQ_CST);
    }
    /* The tags are not made from the number: the number is from the heap,
     * and two cells that were handed the same record take the same one.
     * The host's time is read for one cell at a time. */
    uint64_t own = cell_time();
    uint64_t id = __atomic_add_fetch(&s->cells, 1, __ATOMIC_SEQ_CST);
    uint64_t bad = allocate(id, own, heap);
    for (uint32_t i = 0; i < PIECES; i++) {
        for (uint32_t k = 0; k < words[i]; k++) {
            bad += pieces[i][k] != tag(own, i, k);
        }
    }
    SAY("share: cell ");
    put_u64(id);
    SAY(": 3000 pieces, ");
    put_u64(bad);
    SAY(" words another cell wrote; the root ");
    if (mine == NULL) {
        SAY("found\n");
    } else if (mine == s) {
        SAY("recorded\n");
    } else {
        SAY("another cell's, recorded first\n");
    }
    cell_assert(bad == 0);
    cell_assert(cell_root() == s);
    cell_assert(__atomic_load_n(&s->recorders, __ATOMIC_SEQ_CST) <= 1);
}
