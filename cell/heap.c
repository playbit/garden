/* cell/heap.c: the heap, the cell's persistent space at SYS_HEAP_VA
 * (docs/m2.md 1, 4): mapped before cell_main from the handle in the boot
 * info, block i at SYS_HEAP_VA + i * SYS_BLOCK_SIZE, with the header in
 * block 0 that docs/store.md, "The heap header", defines, and the bump
 * allocator over it. Nothing is ever freed in M2. Two cells on one heap
 * allocating at once would race on used: the single-writer convention of
 * docs/m2.md 1. */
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

void* memset(void* dst, int c, size_t n); /* cell/mem.c */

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

/* Called from cell_init with boot->heap. Block 0's report says how many
 * blocks the heap has; the rest follow. A header of zeros is a new heap,
 * since a block never written reads as zero, and the runtime writes it. */
void cell_heap_init(int64_t handle) {
    cell_assert(handle > 0 && cell_heap == 0);
    cell_heap = handle;
    map_blocks(0, 1);
    cell_assert(map_info.blocks >= 1 && map_info.blocks <= SYS_HEAP_BLOCKS_MAX);
    heap_blocks = map_info.blocks;
    if (heap_blocks > 1) {
        map_blocks(1, heap_blocks - 1);
    }
    if ((heap->magic | heap->version | heap->used | heap->root) == 0) {
        heap->magic = HEAP_MAGIC;
        heap->version = HEAP_VERSION;
        heap->used = sizeof *heap;
        return;
    }
    cell_assert(heap->magic == HEAP_MAGIC);
    cell_assert(heap->version == HEAP_VERSION);
    cell_assert(heap->used >= sizeof *heap && heap->used % 16 == 0);
    cell_assert(heap->used <= heap_blocks * SYS_BLOCK_SIZE);
    cell_assert(heap->root == 0 || (heap->root >= sizeof *heap && heap->root < heap->used));
}

void* cell_root(void) {
    uint64_t root = heap->root;
    if (root == 0) {
        return NULL;
    }
    cell_assert(root >= sizeof *heap && root < heap->used);
    return (uint8_t*)SYS_HEAP_VA + root;
}

void cell_set_root(void* p) {
    uint64_t off = (uint64_t)(uintptr_t)p - SYS_HEAP_VA;
    cell_assert(p != NULL && off >= sizeof *heap && off < heap->used);
    heap->root = off;
}

void* cell_palloc(uint64_t size) {
    cell_assert(size != 0 && size <= SYS_HEAP_BLOCKS_MAX * SYS_BLOCK_SIZE - sizeof *heap);
    size = (size + 15) & ~SYS_U64(15);
    uint64_t used = heap->used;
    cell_assert(used >= sizeof *heap && used % 16 == 0 && used <= heap_blocks * SYS_BLOCK_SIZE);
    /* Bound: one block per round, SYS_HEAP_BLOCKS_MAX at most. */
    while (used + size > heap_blocks * SYS_BLOCK_SIZE) {
        int64_t n = cell_space_grow(cell_heap, 1);
        cell_assert(n > 0 && (uint64_t)n > heap_blocks && (uint64_t)n <= SYS_HEAP_BLOCKS_MAX);
        map_blocks(heap_blocks, (uint64_t)n - heap_blocks); /* another cell may have grown it too */
        heap_blocks = (uint64_t)n;
    }
    uint8_t* p = (uint8_t*)SYS_HEAP_VA + used;
    memset(p, 0, size);
    heap->used = used + size;
    return p;
}
