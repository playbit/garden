/* sv/cap.h: objects and capability tables. docs/m1.md 2.1, docs/mailbox.md.
 *
 * Fixed tables, allocated at startup; an object lives for the run. Handles
 * are encoded as cell/sys.h says. Every function that takes a handle
 * validates it: a handle is untrusted input like everything else a cell
 * writes.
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
    /* A Channel endpoint, a mailbox (docs/mailbox.md 1, 2, 4; Decision 1
     * of docs/mailbox.md 13: a Channel stays a pair of endpoints, each
     * direction a mailbox): the
     * capabilities with SEND and with RECV on it, in every table, in
     * transit inside messages, and sv's own on the ends it keeps; a count
     * at zero stays there, since a capability is only made from one. The
     * depth is the buffer a send completes into at once. Per cell: how
     * many of its slots hold RECV on it, whether it pulls (counted, from
     * its first MSG_RECV until it holds no slot), its credits, and the
     * handle its events name. The cursor is the taker served last. */
    uint32_t senders;
    uint32_t receivers;
    uint32_t depth;
    uint32_t discarded; /* 1: closed for senders and the queue discarded, once */
    uint32_t cursor;
    uint8_t  recv_held[SYS_CELLS_MAX];
    uint8_t  counted[SYS_CELLS_MAX];
    uint8_t  credit[SYS_CELLS_MAX];
    uint64_t pull_handle[SYS_CELLS_MAX];
    /* A Cell (docs/mailbox.md 6): the slot and the incarnation that ran in
     * it when the object was made, so that a drop after the slot was
     * reused is a no-op. */
    uint32_t cell;
    uint64_t incarnation;
};

/* A capability inside a message: in transit between tables. */
struct msg_cap {
    uint32_t object;
    uint32_t rights;
};

/* A message queued at an endpoint for its takers (docs/mailbox.md 3). */
struct message {
    uint64_t       seq;     /* send order across every endpoint: the oldest goes first */
    uint64_t       size;    /* payload bytes, 0..SYS_MSG_MAX */
    uint32_t       ncaps;   /* the capabilities moving with it */
    uint32_t       pending; /* 1: its sender waits for TAKEN or CLOSED */
    struct msg_cap caps[SYS_MSG_CAPS];
    uint32_t       sender; /* the sender's slot; UINT32_MAX for a message of sv's */
    uint64_t       sender_incarnation;
    uint64_t       sender_handle; /* what the sender's TAKEN or CLOSED names */
    uint8_t        payload[SYS_MSG_MAX];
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
/* A free slot naming object with rights: its handle, or SYS_E_FULL. The
 * slot alone: the endpoint's counts are endpoint_hold's and
 * endpoint_enter's. */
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
/* Two Channel endpoint objects, each the other's peer, with empty queues,
 * no holders and the depth (0..SYS_CHANNEL_DEPTH, checked by the caller);
 * the caller checked objects_free_count() >= 2. */
void object_create_channel(uint32_t depth, uint32_t* endpoint0, uint32_t* endpoint1);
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
/* The object for a spawned cell (docs/mailbox.md 6): its index, or SYS_E_FULL. */
int64_t object_create_cell(uint32_t cell, uint64_t incarnation);
/* The object at a valid index (one that cap_alloc was given). */
struct object* object_at(uint32_t index);
/* The queue of messages waiting at a Channel endpoint object. */
struct queue* object_queue(uint32_t index);

/* The holders of an endpoint (docs/mailbox.md 2). endpoint_hold: a
 * capability with rights on object was made (CHANNEL_CREATE, CAP_CLONE,
 * sv's own); endpoint_release: one was destroyed (CAP_DROP, a cell's end,
 * a discarded message), and which counts reached zero by it. Both do
 * nothing for an object that is not an endpoint. */
#define ENDPOINT_NO_SENDERS   1
#define ENDPOINT_NO_RECEIVERS 2
void     endpoint_hold(uint32_t object, uint32_t rights);
uint32_t endpoint_release(uint32_t object, uint32_t rights);
/* A capability with rights on object entered cell's table, or left it: the
 * endpoint's count of that cell's RECV slots; the cell is standing again
 * once it holds none. Nothing for an object that is not an endpoint. */
void endpoint_enter(uint32_t object, uint32_t cell, uint32_t rights);
void endpoint_leave(uint32_t object, uint32_t cell, uint32_t rights);

/* Whether a capability to object waits inside a queued message of any
 * endpoint: in transit, held by nobody's table (docs/mailbox.md 2). */
int object_in_transit(uint32_t object);
/* The next message sequence number: send order across every endpoint. */
uint64_t message_seq_next(void);
/* Appends a message: the payload and the capabilities are copied now, the
 * send not pending. The message, or NULL when the queue is full. */
struct message* queue_push(
    struct queue*         q,
    const uint8_t*        payload,
    uint64_t              size,
    const struct msg_cap* caps,
    uint32_t              ncaps,
    uint32_t              sender,
    uint64_t              sender_incarnation,
    uint64_t              sender_handle);
/* The capabilities inside the queue's messages, in transit. */
uint32_t queue_caps(const struct queue* q);
/* The oldest message, or NULL when empty. */
struct message* queue_peek(struct queue* q);
/* The message at position i from the oldest; i < count. */
struct message* queue_at(struct queue* q, uint32_t i);
/* Removes the oldest message; the queue was not empty. */
void queue_pop(struct queue* q);
/* Removes the newest message: a send with SYS_MSG_NOW that could not
 * complete (docs/mailbox.md 3); the queue was not empty. */
void queue_pop_last(struct queue* q);

#endif /* SV_CAP_H */
