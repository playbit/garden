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
    uint32_t kind;  /* SYS_OBJ_* */
    uint32_t peer;  /* Channel: the index of the other endpoint */
    uint64_t size;  /* Memory: bytes, a multiple of SYS_PAGE_SIZE */
    uint8_t* host;  /* Memory: the pages, SYS_MEMSLOT_ALIGN aligned */
    uint32_t space; /* Space: the store's index of it (sv/store.h) */
};

/* A message queued at an endpoint for its holder (docs/m1.md 2.2). */
struct message {
    uint64_t seq;        /* send order across every endpoint: "any" picks the lowest */
    uint64_t size;       /* payload bytes, 0..SYS_MSG_MAX */
    uint32_t cap_object; /* the capability that came with it: its object... */
    uint32_t cap_rights; /* ...and rights; 0 rights means no capability */
    uint8_t  payload[SYS_MSG_MAX];
};

struct queue {
    struct message msgs[SYS_CHANNEL_DEPTH];
    uint32_t       head;  /* the oldest message, when count > 0 */
    uint32_t       count; /* 0..SYS_CHANNEL_DEPTH */
};

struct cap {
    uint64_t generation; /* 0: the slot is free; else the generation in the handle */
    uint32_t object;     /* index into the object table */
    uint32_t rights;     /* SYS_RIGHT_* */
    uint64_t mapped_ipa; /* Memory: where MEM_MAP put it in this cell, 0 if not yet */
    uint32_t memslot;    /* Memory: the memslot of that mapping */
};

struct cap_table {
    struct cap slots[SYS_CAP_SLOTS]; /* slot 0 is never used: index 0 is invalid */
    uint64_t   next_generation;      /* starts at 1, never goes back */
};

void cap_table_init(struct cap_table* t);
/* Free slots left. */
uint32_t cap_free_count(const struct cap_table* t);
/* A free slot naming object with rights: its handle, or SYS_E_FULL. */
int64_t cap_alloc(struct cap_table* t, uint32_t object, uint32_t rights);
/* The slot a handle names, if the handle is well formed, current and names
 * an object of the given kind (0: any kind). NULL otherwise. */
struct cap* cap_lookup(struct cap_table* t, uint64_t handle, uint32_t kind);
/* The handle of a slot of t. */
int64_t cap_handle(const struct cap_table* t, const struct cap* c);
/* Retires the slot: its generation is never used again. */
void cap_drop(struct cap* c);

/* Maps the Memory pool. -1 after printing why, if the host refuses. */
int64_t objects_init(void);
/* A Memory object of size bytes (a multiple of SYS_PAGE_SIZE, checked by the
 * caller) carved from the pool: its index, or SYS_E_FULL. */
int64_t object_create_memory(uint64_t size);
/* Free objects left. */
uint32_t objects_free_count(void);
/* Two Channel endpoint objects, each the other's peer, with empty queues;
 * the caller checked objects_free_count() >= 2. */
void object_create_channel(uint32_t* endpoint0, uint32_t* endpoint1);
/* The one object for a space (a store index), shared by every open of it
 * in the run: its index, or -1 when it has none yet. */
int64_t object_find_space(uint32_t space);
/* A new object for a space: its index, or SYS_E_FULL. */
int64_t object_create_space(uint32_t space);
/* The object for the display (docs/m4.md 2): its index, or SYS_E_FULL. */
int64_t object_create_display(void);
int64_t object_create_input(void);
/* The object for the System (docs/m6.md 1): its index, or SYS_E_FULL. */
int64_t object_create_system(void);
/* The object at a valid index (one that cap_alloc was given). */
struct object* object_at(uint32_t index);
/* The queue of messages waiting at a Channel endpoint object. */
struct queue* object_queue(uint32_t index);

/* Appends a message: the payload is copied now. -1 when the queue is full. */
int64_t queue_push(
    struct queue*  q,
    const uint8_t* payload,
    uint64_t       size,
    uint32_t       cap_object,
    uint32_t       cap_rights);
/* The oldest message, or NULL when empty. */
struct message* queue_peek(struct queue* q);
/* Removes the oldest message; the queue was not empty. */
void queue_pop(struct queue* q);

#endif /* SV_CAP_H */
