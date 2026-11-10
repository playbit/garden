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
 * blocks the heap had when it started and the ones it grows the heap by
 * itself; when another cell has grown the heap and allocated there,
 * cell_palloc's assertion on used ends this one. */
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

/* Blocks [first, first + count) of the heap, at their addresses. */
static void map_blocks(uint64_t first, uint64_t count) {
    int64_t r = hcall(
        SYS_OP_SPACE_MAP, (uint64_t)cell_heap, first, count, (uint64_t)(uintptr_t)&map_info, 0, 0);
    cell_assert(r > 0); /* the heap is sv's to give; a refusal is a bug on one side */
    cell_assert(map_info.rights == (SYS_RIGHT_READ | SYS_RIGHT_WRITE));
    cell_space_install(SYS_HEAP_VA + first * SYS_BLOCK_SIZE, (uint64_t)r, count, map_info.rights);
}

/* A header word as it is now. An atomic load: the loads of two words stay
 * in the order written here, against another cell's stores to them. */
static uint64_t load(const uint64_t* word) {
    return __atomic_load_n(word, __ATOMIC_SEQ_CST);
}

/* Writes to to a header word that is still from. 1 when this call wrote
 * it, 0 when a cell on the same heap has written the word since. */
static int swap(uint64_t* word, uint64_t from, uint64_t to) {
    return __atomic_compare_exchange_n(word, &from, to, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
}

/* A header of zeros is a new heap, since a block never written reads as
 * zero, and the runtime writes it: the magic first, then the version, then
 * used. Two cells that start on a new heap at once both come here; a word
 * one of them finds zero the other may have written by the time it swaps,
 * and then it leaves the word alone, so used, which the other may have
 * allocated from already, is never set back. A word that is not zero is
 * not touched, so a heap that has its header is not written at all.
 *
 * The words after the magic are read before it. When this cell's swap is
 * the one that wrote the magic, no cell had written a word after it at
 * that read, every cell writing the magic first: what was read is what the
 * store held, and anything but zeros there is not a new heap. */
static void header_write(void) {
    uint64_t version = load(&heap->version);
    uint64_t used = load(&heap->used);
    uint64_t root = load(&heap->root);
    if (load(&heap->magic) == 0 && swap(&heap->magic, 0, HEAP_MAGIC)) {
        cell_assert((version | used | root) == 0);
    }
    /* Before a word of a space that is no heap is written. */
    cell_assert(load(&heap->magic) == HEAP_MAGIC);
    /* A swap that returns 0 found the other cell's word, which header_check reads. */
    if (version == 0) {
        (void)swap(&heap->version, 0, HEAP_VERSION);
    }
    if (used == 0) {
        (void)swap(&heap->used, 0, sizeof *heap);
    }
}

/* The header as every cell on the heap must find it, whoever wrote it. */
static void header_check(void) {
    cell_assert(load(&heap->magic) == HEAP_MAGIC);
    cell_assert(load(&heap->version) == HEAP_VERSION);
    /* The root before used, which only grows: a root is below any later used. */
    uint64_t root = load(&heap->root);
    uint64_t used = load(&heap->used);
    cell_assert(used >= sizeof *heap && used % 16 == 0);
    cell_assert(used <= heap_blocks * SYS_BLOCK_SIZE);
    cell_assert(root == 0 || (root >= sizeof *heap && root < used));
}

/* Called from cell_init with boot->heap. Block 0's report says how many
 * blocks the heap has; the rest follow. */
void cell_heap_init(int64_t handle) {
    cell_assert(handle > 0 && cell_heap == 0);
    cell_heap = handle;
    map_blocks(0, 1);
    cell_assert(map_info.blocks >= 1 && map_info.blocks <= SYS_HEAP_BLOCKS_MAX);
    heap_blocks = map_info.blocks;
    if (heap_blocks > 1) {
        map_blocks(1, heap_blocks - 1);
    }
    header_write();
    header_check();
}

void* cell_root(void) {
    uint64_t root = load(&heap->root);
    if (root == 0) {
        return NULL;
    }
    cell_assert(root >= sizeof *heap && root < load(&heap->used));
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

/* Grows the heap until the blocks mapped here hold its first end bytes. */
static void reach(uint64_t end) {
    /* Bound: one block per round, SYS_HEAP_BLOCKS_MAX at most. */
    while (end > heap_blocks * SYS_BLOCK_SIZE) {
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
