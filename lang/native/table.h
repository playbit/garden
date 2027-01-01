/* lang/native/table.h: a table that grows with what a cell uses. Its rows lie
 * in blocks from the cell's pool, each twice as long as the one before. A row
 * never moves, so a pointer to one is good for the life of the cell.
 *
 * A new row takes the lowest free index. The order in which equal deadlines
 * wake and the numbers in a deadlock report follow the index, and low indices
 * keep the rows in use together. The free rows form a heap by index, linked
 * through the rows themselves, so finding one looks at no row in use. Freeing
 * a row and taking it again looks at two. */
#ifndef LANG_NATIVE_TABLE_H
#define LANG_NATIVE_TABLE_H

#include "cell/cell.h"

/* A local handle has 61 bits besides its kind (coro.c). With 24 for the index
 * the rows of a full table of channels take 3 GiB or more. 37 are left to tell the
 * users of a row apart: a program that does nothing but start and await
 * tasks needs hours to use them up, and the row then stays unused. */
enum { TABLE_INDEX_BITS = 24, TABLE_GENERATION_BITS = 37 };
#define TABLE_GENERATION_MAX ((UINT64_C(1) << TABLE_GENERATION_BITS) - 1)

/* First in each row. */
struct row {
    uint64_t generation;  /* of its user now, or of its last. 0 before the first */
    uint32_t id;          /* its index, once it has had a user */
    uint32_t left, right; /* in the heap, while it is free */
};

/* Index 0 is no row. Block k has 1 << (first + k) rows. */
struct table {
    uint32_t size, first; /* the bytes of a row, and the log2 of the rows in block 0 */
    uint32_t high, free;  /* the highest index so far, and the lowest free one below it */
    uint8_t* block[TABLE_INDEX_BITS];
};

/* Callers pass the size and first of their table as constants, which leaves
 * a count of leading zeros, a load and a multiplication. */
static inline void* table_row(const struct table* t, uint32_t size, uint32_t first, uint32_t id) {
    uint32_t n = id + (1u << first);
    uint32_t top = 31 - (uint32_t)__builtin_clz(n);
    return t->block[top - first] + (size_t)(n ^ (1u << top)) * size;
}

static inline struct row* table_at(const struct table* t, uint32_t id) {
    return table_row(t, t->size, t->first, id);
}

static inline uint8_t** table_block(struct table* t, uint32_t id) {
    return &t->block[31 - (uint32_t)__builtin_clz(id + (1u << t->first)) - t->first];
}

/* Whether the block of a row is there, with what it takes from the pool. */
static inline bool table_grow(struct table* t, uint32_t id) {
    uint8_t** block = table_block(t, id);
    if (!*block) {
        uint64_t bytes = (uint64_t)t->size << (t->first + (uint32_t)(block - t->block));
        *block = cell_pool_run((uint32_t)((bytes + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE));
    }
    return *block != NULL;
}

/* Merges two heaps (a skew heap: what a merge passes trades its sides, so
 * that a run of merges takes a logarithm of the rows for each). */
static inline uint32_t table_join(struct table* t, uint32_t a, uint32_t b) {
    uint32_t root = 0, *at = &root;
    while (a && b) { /* Bound: the free rows, each once */
        uint32_t low = a < b ? a : b;
        b = a < b ? b : a;
        struct row* r = table_at(t, low);
        *at = low;
        a = r->right;
        r->right = r->left;
        at = &r->left;
    }
    *at = a ? a : b;
    return root;
}

/* The index of a row for a new user, or 0 if the cell has no memory for it.
 * The row has its next generation and is otherwise as its last user left it. */
static inline uint32_t table_take(struct table* t) {
    uint32_t    id = t->free;
    struct row* r;
    if (id) {
        r = table_at(t, id);
        t->free = table_join(t, r->left, r->right);
    } else {
        id = t->high + 1;
        if (id >> TABLE_INDEX_BITS)
            return 0;
        if (!table_grow(t, id))
            return 0;
        t->high = id;
        r = table_at(t, id);
        r->id = id;
    }
    cell_assert(r->generation < TABLE_GENERATION_MAX);
    ++r->generation;
    return id;
}

/* No handle of an earlier user can name a later one, so a row that has had
 * its last generation is not used again. */
static inline void table_give(struct table* t, struct row* r) {
    cell_assert(r->id && r->id <= t->high && r == table_at(t, r->id));
    if (r->generation == TABLE_GENERATION_MAX)
        return;
    r->left = r->right = 0;
    t->free = table_join(t, t->free, r->id);
}

#endif
