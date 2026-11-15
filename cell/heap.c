/* cell/heap.c: the heap, the cell's persistent space at SYS_HEAP_VA
 * (docs/m2.md 1, 4): mapped before cell_main from the handle in the boot
 * info, block i at SYS_HEAP_VA + i * SYS_BLOCK_SIZE, with the header in
 * block 0 that docs/store.md, "The heap header", defines, and the bump
 * allocator over it. Nothing is ever freed in M2.
 *
 * Cells that share a heap run at once, each on a core of its own
 * (docs/m3.md 1), on the same pages, and nothing orders their stores. The
 * header is the runtime's in every one of them, so its words are read with
 * load and written only by swap, from the value this cell read: a cell
 * never writes over what another cell has written since. The magic, the
 * version and the root are written once, from zero; used only grows.
 *
 * What is left to the single-writer convention of docs/m2.md 1: the
 * records, which are the app's, and growing the heap. A cell maps the
 * blocks the heap had at its start, every block it had by the time the
 * start read the header when another cell had allocated past them
 * meanwhile (map_grown), and the ones it grows the heap by itself. When another cell has grown the
 * heap and allocated there since, used is past what this cell has mapped, and an assertion ends
 * this cell: on used in cell_palloc at its next allocation, and in cell_root when the root starts
 * there. A pointer that leads there, a record's or the root's own when the record reaches past the
 * mapped blocks, is not the runtime's to check: following it is a data abort. The start does not
 * end there (map_grown): a heap another cell grew while this one was starting is sound, and ending
 * the cell for it would be a failed start of a cell nothing is wrong with (rsms/garden#181). */
#include "cell/cell.h"

#define HEAP_MAGIC   SYS_U64(0x504145484E445247) /* "GRDNHEAP" read little-endian */
#define HEAP_VERSION 1

struct heap_header {
    uint64_t magic;
    uint64_t version;
    uint64_t used; /* the next free offset from the base, at least sizeof(struct heap_header) */
    uint64_t root; /* the root record's offset from the base, 0 for none */
    uint64_t reserved[4];
};
_Static_assert(sizeof(struct heap_header) == 64, "the heap header is 64 bytes (docs/store.md)");

static struct heap_header* const heap = (struct heap_header*)SYS_HEAP_VA;

int64_t         cell_heap;   /* the handle, READ and WRITE */
static uint64_t heap_blocks; /* mapped at SYS_HEAP_VA: the space's size when last asked */

/* sv writes SPACE_MAP's report here: it has to be in the cell's RAM. */
static struct sys_space_info map_info;

/* Blocks [first, first + count) of the heap, at their addresses: 1, or 0
 * when the range is outside the space (SYS_E_INVALID), which map_grown
 * asks of a block the space may not have. */
static int map_try(uint64_t first, uint64_t count) {
    int64_t r = hcall(
        SYS_OP_SPACE_MAP, (uint64_t)cell_heap, first, count, (uint64_t)(uintptr_t)&map_info, 0, 0);
    if (r == SYS_E_INVALID) {
        return 0;
    }
    cell_assert(r > 0); /* the heap is sv's to give; another refusal is a bug on one side */
    cell_assert(map_info.rights == (SYS_RIGHT_READ | SYS_RIGHT_WRITE));
    cell_space_install(SYS_HEAP_VA + first * SYS_BLOCK_SIZE, (uint64_t)r, count, map_info.rights);
    return 1;
}

static void map_blocks(uint64_t first, uint64_t count) {
    cell_assert(map_try(first, count)); /* blocks the space has: a refusal is a bug */
}

/* The blocks of the heap past those mapped here, when used, read after the
 * map, is past them: another cell on the heap grew it since block 0's
 * report and allocated there, which the heap's single writer may (docs/m2.md
 * 1). SPACE_MAP of the next block reports the space's size, as block 0's
 * did, and the rest follow, as many as the heap's window holds; nothing
 * grows, so a start never adds a block to the store. Every block used
 * reaches was there before used said so (reach grows first), so a
 * refusal of the next block is a header whose used is past the heap's
 * end, which header_check then refuses. */
static void map_grown(uint64_t used) {
    if (used <= heap_blocks * SYS_BLOCK_SIZE || heap_blocks == SYS_HEAP_BLOCKS_MAX) {
        return;
    }
    if (!map_try(heap_blocks, 1)) {
        return;
    }
    uint64_t n = map_info.blocks < SYS_HEAP_BLOCKS_MAX ? map_info.blocks : SYS_HEAP_BLOCKS_MAX;
    cell_assert(n > heap_blocks);
    if (n > heap_blocks + 1) {
        map_blocks(heap_blocks + 1, n - heap_blocks - 1);
    }
    heap_blocks = n;
}

/* A header word as it is now. An atomic load: the loads of two words stay
 * in the order written here, against another cell's stores to them, and a
 * word is read whole, also when the load exits because another cell's
 * commit is remapping this cell's window: it runs again here once the
 * window is back (docs/m3.md 4). */
static uint64_t load(const uint64_t* word) {
    return __atomic_load_n(word, __ATOMIC_SEQ_CST);
}

/* Writes to to a header word that is still from. 1 when this call wrote
 * it, 0 when a cell on the same heap has written the word since. */
static int swap(uint64_t* word, uint64_t from, uint64_t to) {
    return __atomic_compare_exchange_n(word, &from, to, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
}

/* The header's words as this cell reads them now, in the reverse of the
 * order in which they are first written, which is what header_check
 * relies on: every cell writes the magic first, then the version, then
 * used, and records a root only after it has allocated. The reserved
 * words are never written. */
static void header_load(struct heap_header* h) {
    h->root = load(&heap->root);
    h->used = load(&heap->used);
    h->version = load(&heap->version);
    h->magic = load(&heap->magic);
    for (uint32_t i = 0; i < 4; i++) {
        h->reserved[i] = load(&heap->reserved[i]);
    }
}

/* What a heap's header may hold while cells start on it. A word that
 * reads zero had not been written at its load, so neither had the words
 * written after it, which were loaded before it: the header is the first
 * words of magic, version, used and root, in that order, and zeros after
 * them. All zeros is a new heap, since a block never written reads as
 * zero. A root is below used, which was loaded after it and only grows.
 * Anything else is not a heap of this version. */
static void header_check(const struct heap_header* h) {
    cell_assert((h->reserved[0] | h->reserved[1] | h->reserved[2] | h->reserved[3]) == 0);
    cell_assert(h->magic == HEAP_MAGIC || (h->magic | h->version) == 0);
    cell_assert(h->version == HEAP_VERSION || (h->version | h->used) == 0);
    if (h->used == 0) {
        cell_assert(h->root == 0);
        return;
    }
    cell_assert(h->used >= sizeof *heap && h->used % 16 == 0);
    cell_assert(h->used <= heap_blocks * SYS_BLOCK_SIZE);
    cell_assert(h->root == 0 || (h->root >= sizeof *heap && h->root < h->used));
}

/* Writes the words of the header that h read as zero. Two cells that start
 * on a new heap at once both come here; a word one of them read as zero
 * the other may have written by the time it swaps, and then the swap
 * returns 0 and leaves the word alone, so used, which the other may have
 * allocated from already, is never set back. A word that is not zero is
 * not touched: a heap that has its header is not written at all. */
static void header_write(const struct heap_header* h) {
    if (h->magic == 0) {
        (void)swap(&heap->magic, 0, HEAP_MAGIC);
    }
    if (h->version == 0) {
        (void)swap(&heap->version, 0, HEAP_VERSION);
    }
    if (h->used == 0) {
        (void)swap(&heap->used, 0, sizeof *heap);
    }
}

/* Called from cell_init with boot->heap. Block 0's report says how many
 * blocks the heap has; the rest follow, as many as the heap's window
 * holds: a space a program grew past SYS_HEAP_BLOCKS_MAX itself, by
 * SPACE_GROW on its heap handle, is a heap whose used is never past the
 * window, since the runtime grows a heap no further (reach). The header is checked
 * before a word of it is written, so that a space that is not a heap of
 * this version is refused as it was found, and again once every word is
 * there, this cell's or another's; before each check, the blocks another
 * cell grew the heap by meanwhile (map_grown). */
void cell_heap_init(int64_t handle) {
    cell_assert(handle > 0 && cell_heap == 0);
    cell_heap = handle;
    map_blocks(0, 1);
    cell_assert(map_info.blocks >= 1);
    heap_blocks = map_info.blocks < SYS_HEAP_BLOCKS_MAX ? map_info.blocks : SYS_HEAP_BLOCKS_MAX;
    if (heap_blocks > 1) {
        map_blocks(1, heap_blocks - 1);
    }
    struct heap_header h;
    header_load(&h);
    map_grown(h.used);
    header_check(&h);
    header_write(&h);
    header_load(&h);
    map_grown(h.used);
    cell_assert(h.magic == HEAP_MAGIC && h.version == HEAP_VERSION && h.used != 0);
    header_check(&h);
}

/* The root record, which starts in the blocks mapped here: one that
 * another cell recorded in a block it grew the heap by is not this cell's
 * to follow. The runtime does not know where the record ends. */
void* cell_root(void) {
    uint64_t root = load(&heap->root);
    if (root == 0) {
        return NULL;
    }
    cell_assert(root >= sizeof *heap && root < load(&heap->used));
    cell_assert(root < heap_blocks * SYS_BLOCK_SIZE);
    return (uint8_t*)SYS_HEAP_VA + root;
}

/* The root is recorded once. Of two cells that find none and each record
 * one, the first is the heap's and both get it back. */
void* cell_set_root(void* p) {
    uint64_t off = (uint64_t)(uintptr_t)p - SYS_HEAP_VA;
    cell_assert(p != NULL && off >= sizeof *heap && off < load(&heap->used));
    /* A swap that returns 0 found the other cell's record, the root returned below. */
    (void)swap(&heap->root, 0, off);
    void* root = cell_root();
    cell_assert(root != NULL);
    return root;
}

/* Grows the heap until the blocks mapped here hold its first end bytes.
 * A heap whose window this cell has mapped whole ends the cell before it
 * grows the space, which would keep a block no cell could map. A space
 * grown past what this cell mapped, by a second cell that grows the heap
 * or by the program's own SPACE_GROW on cell_heap, both outside the
 * single-writer convention, can still end the cell after the grow, at
 * the assertion on n, with one such block kept. */
static void reach(uint64_t end) {
    /* Bound: one block per round, SYS_HEAP_BLOCKS_MAX at most. */
    while (end > heap_blocks * SYS_BLOCK_SIZE) {
        cell_assert(heap_blocks < SYS_HEAP_BLOCKS_MAX); /* the heap is full */
        int64_t n = cell_space_grow(cell_heap, 1);
        cell_assert(n > 0 && (uint64_t)n > heap_blocks && (uint64_t)n <= SYS_HEAP_BLOCKS_MAX);
        map_blocks(heap_blocks, (uint64_t)n - heap_blocks); /* another cell may have grown it too */
        heap_blocks = (uint64_t)n;
    }
}

void* cell_palloc(uint64_t size) {
    cell_assert(size != 0 && size <= SYS_HEAP_BLOCKS_MAX * SYS_BLOCK_SIZE - sizeof *heap);
    size = (size + 15) & ~SYS_U64(15);
    uint64_t used;
    /* Bound: a turn is lost to a cell on the same heap that allocated
     * between the load and the swap, 16 bytes at least of a heap that the
     * assertion holds to the blocks mapped here. */
    do {
        used = load(&heap->used);
        cell_assert(used >= sizeof *heap && used % 16 == 0 && used <= heap_blocks * SYS_BLOCK_SIZE);
        reach(used + size);
    } while (!swap(&heap->used, used, used + size));
    uint8_t* p = (uint8_t*)SYS_HEAP_VA + used; /* [used, used + size) is this call's alone */
    memset(p, 0, size);
    return p;
}
