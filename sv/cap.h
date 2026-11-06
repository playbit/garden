/* sv/cap.h: objects and capability tables. docs/m1.md 2.1 and 2.2.
 *
 * Fixed tables, allocated at startup; nothing is freed in M1. Handles are
 * encoded as cell/sys.h says. Every function that takes a handle validates
 * it: a handle is untrusted input like everything else a cell writes.
 */
#ifndef SV_CAP_H
#define SV_CAP_H

#include <stdint.h>

#include "cell/sys.h"

struct object {
    uint32_t kind;   /* SYS_OBJ_* */
    uint32_t unused; /* keep the layout obvious */
    uint64_t size;   /* Memory: bytes, a multiple of SYS_PAGE_SIZE */
    uint8_t* host;   /* Memory: the pages, SYS_MEMSLOT_ALIGN aligned */
};

struct cap {
    uint64_t generation; /* 0: the slot is free; else the generation in the handle */
    uint32_t object;     /* index into the object table */
    uint32_t rights;     /* SYS_RIGHT_* */
    uint64_t mapped_ipa; /* Memory: where MEM_MAP put it in this cell, 0 if not yet */
};

struct cap_table {
    struct cap slots[SYS_CAP_SLOTS]; /* slot 0 is never used: index 0 is invalid */
    uint64_t   next_generation;      /* starts at 1, never goes back */
};

void cap_table_init(struct cap_table* t);
/* A free slot naming object with rights: its handle, or SYS_E_FULL. */
int64_t cap_alloc(struct cap_table* t, uint32_t object, uint32_t rights);
/* The slot a handle names, if the handle is well formed, current and names
 * an object of the given kind. NULL otherwise. */
struct cap* cap_lookup(struct cap_table* t, uint64_t handle, uint32_t kind);

/* Maps the Memory pool. -1 after printing why, if the host refuses. */
int64_t objects_init(void);
/* A Memory object of size bytes (a multiple of SYS_PAGE_SIZE, checked by the
 * caller) carved from the pool: its index, or SYS_E_FULL. */
int64_t object_create_memory(uint64_t size);
/* The object at a valid index (one that cap_alloc was given). */
struct object* object_at(uint32_t index);

#endif /* SV_CAP_H */
