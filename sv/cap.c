/* sv/cap.c: see sv/cap.h. */
#include "sv/cap.h"

#include "sv/mem.h"
#include "sv/print.h"
#include "sv/linux.h"
#include "sv/sv.h"
#include "sv/vm.h"

static struct object objects[SYS_OBJECTS_MAX];
static struct queue  queues[SYS_OBJECTS_MAX]; /* one per object; only endpoints use theirs */
static uint32_t      object_count;
static uint64_t      message_seq; /* the last sequence number handed out */
static uint8_t*      pool;        /* SYS_MEMORY_POOL_SIZE bytes */
static uint64_t      pool_used;   /* the last object's end, a multiple of SYS_MEMSLOT_ALIGN */

static _Noreturn void bug(const char* what) {
    print_str(SV_STDERR, "sv: bug: ");
    print_str(SV_STDERR, what);
    print_str(SV_STDERR, "\n");
    linux_exit_group(2);
}

/* Every change to a table or a queue happens under sv's lock (docs/m3.md
 * 1): a message arrives on another cell's thread. */
static void locked(void) {
    if (!sv_locked()) {
        bug("a table changed without the lock");
    }
}

void cap_table_init(struct cap_table* t) {
    memset(t, 0, sizeof *t); /* every slot free: generation 0 */
    t->next_generation = 1;
}

uint32_t cap_free_count(const struct cap_table* t) {
    uint32_t n = 0;
    for (uint32_t i = 1; i < SYS_CAP_SLOTS; i++) {
        if (t->slots[i].generation == 0) {
            n++;
        }
    }
    return n;
}

int64_t cap_alloc(struct cap_table* t, uint32_t object, uint32_t rights) {
    locked();
    if (object >= object_count) {
        bug("cap_alloc of an object that does not exist");
    }
    if (rights == 0) {
        bug("cap_alloc with no rights");
    }
    if (t->next_generation >= SYS_U64(1) << 31) {
        bug("capability generations exhausted"); /* 2^31 allocations: not in M1 */
    }
    /* Index 0 is invalid by the encoding, so the search starts at 1. */
    for (uint32_t i = 1; i < SYS_CAP_SLOTS; i++) {
        struct cap* c = &t->slots[i];
        if (c->generation != 0) {
            continue;
        }
        c->generation = t->next_generation++;
        c->object = object;
        c->rights = rights;
        c->mapped_ipa = 0;
        c->memslot = 0;
        int64_t handle = (int64_t)SYS_HANDLE(c->generation, (uint64_t)i);
        if (handle <= 0) {
            bug("handle is not positive");
        }
        return handle;
    }
    return SYS_E_FULL;
}

struct cap* cap_lookup(struct cap_table* t, uint64_t handle, uint32_t kind) {
    uint64_t index = SYS_HANDLE_INDEX(handle);
    uint64_t generation = SYS_HANDLE_GENERATION(handle);
    if ((handle >> 63) != 0 || index == 0 || index >= SYS_CAP_SLOTS || generation == 0) {
        return NULL;
    }
    struct cap* c = &t->slots[index];
    if (c->generation != generation) {
        return NULL; /* free, or retired and reallocated since */
    }
    if (kind != 0 && objects[c->object].kind != kind) {
        return NULL;
    }
    return c;
}

int64_t cap_handle(const struct cap_table* t, const struct cap* c) {
    uint64_t index = (uint64_t)(c - t->slots);
    if (index == 0 || index >= SYS_CAP_SLOTS || c->generation == 0) {
        bug("cap_handle of a slot that is not in use");
    }
    return (int64_t)SYS_HANDLE(c->generation, index);
}

void cap_drop(struct cap* c) {
    locked();
    if (c->generation == 0) {
        bug("cap_drop of a free slot");
    }
    c->generation = 0; /* the next allocation of this slot gets a new generation */
}

int64_t objects_init(void) {
    if (vm_alloc_host(SYS_MEMORY_POOL_SIZE, &pool) < 0) {
        return -1;
    }
    if ((uint64_t)(uintptr_t)pool % SYS_BLOCK_SIZE != 0) {
        bug("the pool does not start on a block"); /* object_create_memory counts on it */
    }
    pool_used = 0;
    object_count = 0;
    return 0;
}

/* The next object, zero but for its kind; the caller checked the room. */
static struct object* object_new(uint32_t kind) {
    locked();
    if (object_count == SYS_OBJECTS_MAX) {
        bug("object_new without room, not checked by the caller");
    }
    struct object* o = &objects[object_count];
    memset(o, 0, sizeof *o);
    o->kind = kind;
    return o;
}

static int64_t object_index(const struct object* o) {
    return (int64_t)(o - objects);
}

int64_t object_create_memory(uint64_t size) {
    locked();
    if (size == 0 || size % SYS_PAGE_SIZE != 0) {
        bug("object_create_memory size not checked by the caller");
    }
    /* Whole memslot units, so the object can be mapped on any host page size. */
    uint64_t span = (size + SYS_MEMSLOT_ALIGN - 1) & ~(SYS_MEMSLOT_ALIGN - 1);
    /* An object of a block or more starts on a block of the pool, whose
     * start is one of the host's: every whole block of the object is then a
     * 2 MiB page of the host's, which KVM maps as one stage-2 block where
     * the object's IPA agrees (sv/cell.c, window_place). The bytes skipped,
     * less than a block, are not handed out. A smaller object holds no
     * block and starts where the last one ended. */
    uint64_t start = pool_used;
    if (span >= SYS_BLOCK_SIZE) {
        start = (start + SYS_BLOCK_SIZE - 1) & ~(SYS_BLOCK_SIZE - 1);
    }
    /* start <= SYS_MEMORY_POOL_SIZE: pool_used is, and the pool is whole
     * blocks (cell/sys.h asserts it), so the subtraction does not wrap. */
    if (object_count == SYS_OBJECTS_MAX || span > SYS_MEMORY_POOL_SIZE - start) {
        return SYS_E_FULL;
    }
    struct object* o = object_new(SYS_OBJ_MEMORY);
    o->size = size;
    o->host = pool + start;
    pool_used = start + span;
    object_count++;
    return object_index(o);
}

int64_t object_find_space(uint32_t space) {
    for (uint32_t i = 0; i < object_count; i++) {
        if (objects[i].kind == SYS_OBJ_SPACE && objects[i].space == space) {
            return (int64_t)i;
        }
    }
    return -1;
}

int64_t object_create_space(uint32_t space) {
    if (object_count == SYS_OBJECTS_MAX) {
        return SYS_E_FULL;
    }
    struct object* o = object_new(SYS_OBJ_SPACE);
    o->space = space;
    object_count++;
    return object_index(o);
}

int64_t object_create_display(void) {
    if (object_count == SYS_OBJECTS_MAX) {
        return SYS_E_FULL;
    }
    struct object* o = object_new(SYS_OBJ_DISPLAY);
    object_count++;
    return object_index(o);
}

int64_t object_create_system(void) {
    if (object_count == SYS_OBJECTS_MAX) {
        return SYS_E_FULL;
    }
    struct object* o = object_new(SYS_OBJ_SYSTEM);
    object_count++;
    return object_index(o);
}

int64_t object_create_input(void) {
    if (object_count == SYS_OBJECTS_MAX) {
        return SYS_E_FULL;
    }
    struct object* o = object_new(SYS_OBJ_INPUT);
    object_count++;
    return object_index(o);
}

int64_t object_create_cell(uint32_t cell, uint64_t incarnation) {
    if (object_count == SYS_OBJECTS_MAX) {
        return SYS_E_FULL;
    }
    struct object* o = object_new(SYS_OBJ_CELL);
    o->cell = cell;
    o->incarnation = incarnation;
    object_count++;
    return object_index(o);
}

uint32_t objects_free_count(void) {
    return SYS_OBJECTS_MAX - object_count;
}

void object_create_channel(uint32_t depth, uint32_t* endpoint0, uint32_t* endpoint1) {
    locked();
    if (objects_free_count() < 2) {
        bug("object_create_channel without room, not checked by the caller");
    }
    if (depth > SYS_CHANNEL_DEPTH) {
        bug("object_create_channel depth not checked by the caller");
    }
    struct object* e0 = object_new(SYS_OBJ_CHANNEL);
    object_count++;
    struct object* e1 = object_new(SYS_OBJ_CHANNEL);
    object_count++;
    e0->peer = (uint32_t)object_index(e1);
    e0->depth = depth;
    e1->peer = (uint32_t)object_index(e0);
    e1->depth = depth;
    memset(&queues[object_index(e0)], 0, sizeof queues[0]);
    memset(&queues[object_index(e1)], 0, sizeof queues[0]);
    *endpoint0 = (uint32_t)object_index(e0);
    *endpoint1 = (uint32_t)object_index(e1);
}

struct object* object_at(uint32_t index) {
    if (index >= object_count) {
        bug("object_at with no such object");
    }
    return &objects[index];
}

struct queue* object_queue(uint32_t index) {
    if (index >= object_count || objects[index].kind != SYS_OBJ_CHANNEL) {
        bug("object_queue of something that is not an endpoint");
    }
    return &queues[index];
}

void endpoint_hold(uint32_t object, uint32_t rights) {
    locked();
    struct object* o = object_at(object);
    if (o->kind != SYS_OBJ_CHANNEL) {
        return;
    }
    if ((rights & SYS_RIGHT_SEND) != 0) {
        o->senders++;
    }
    if ((rights & SYS_RIGHT_RECV) != 0) {
        o->receivers++;
    }
}

uint32_t endpoint_release(uint32_t object, uint32_t rights) {
    locked();
    struct object* o = object_at(object);
    if (o->kind != SYS_OBJ_CHANNEL) {
        return 0;
    }
    uint32_t closed = 0;
    if ((rights & SYS_RIGHT_SEND) != 0) {
        if (o->senders == 0) {
            bug("an endpoint's senders below zero");
        }
        if (--o->senders == 0) {
            closed |= ENDPOINT_NO_SENDERS;
        }
    }
    if ((rights & SYS_RIGHT_RECV) != 0) {
        if (o->receivers == 0) {
            bug("an endpoint's receivers below zero");
        }
        if (--o->receivers == 0) {
            closed |= ENDPOINT_NO_RECEIVERS;
        }
    }
    return closed;
}

void endpoint_enter(uint32_t object, uint32_t cell, uint32_t rights) {
    locked();
    struct object* o = object_at(object);
    if (o->kind != SYS_OBJ_CHANNEL || (rights & SYS_RIGHT_RECV) == 0) {
        return;
    }
    if (cell >= SYS_CELLS_MAX || o->recv_held[cell] == SYS_CAP_SLOTS - 1) {
        bug("endpoint_enter: no such cell, or more RECV slots than a table has");
    }
    o->recv_held[cell]++;
}

void endpoint_leave(uint32_t object, uint32_t cell, uint32_t rights) {
    locked();
    struct object* o = object_at(object);
    if (o->kind != SYS_OBJ_CHANNEL || (rights & SYS_RIGHT_RECV) == 0) {
        return;
    }
    if (cell >= SYS_CELLS_MAX || o->recv_held[cell] == 0) {
        bug("endpoint_leave: no such cell, or a RECV slot it did not hold");
    }
    if (--o->recv_held[cell] == 0) { /* standing again, if it ever holds one again */
        o->counted[cell] = 0;
        o->credit[cell] = 0;
        o->pull_handle[cell] = 0;
    }
}

int object_in_transit(uint32_t object) { /* Decision 18 of docs/mailbox.md 13: in transit is held */
    locked();
    for (uint32_t e = 0; e < object_count; e++) { /* Bound: the objects */
        if (objects[e].kind != SYS_OBJ_CHANNEL) {
            continue;
        }
        const struct queue* q = &queues[e];
        for (uint32_t i = 0; i < q->count; i++) { /* Bound: SYS_CHANNEL_DEPTH */
            const struct message* m = &q->msgs[(q->head + i) % SYS_CHANNEL_DEPTH];
            for (uint32_t k = 0; k < m->ncaps; k++) { /* Bound: SYS_MSG_CAPS */
                if (m->caps[k].object == object) {
                    return 1;
                }
            }
        }
    }
    return 0;
}

uint64_t message_seq_next(void) {
    locked();
    return ++message_seq;
}

struct message* queue_push(
    struct queue*         q,
    const uint8_t*        payload,
    uint64_t              size,
    const struct msg_cap* caps,
    uint32_t              ncaps,
    uint32_t              sender,
    uint64_t              sender_incarnation,
    uint64_t              sender_handle) {
    locked();
    if (size > SYS_MSG_MAX || ncaps > SYS_MSG_CAPS) {
        bug("queue_push of more than SYS_MSG_MAX or SYS_MSG_CAPS, not checked by the caller");
    }
    if (q->count == SYS_CHANNEL_DEPTH) {
        return NULL;
    }
    struct message* m = &q->msgs[(q->head + q->count) % SYS_CHANNEL_DEPTH];
    m->seq = message_seq_next();
    m->size = size;
    m->ncaps = ncaps;
    m->pending = 0;
    for (uint32_t i = 0; i < ncaps; i++) { /* Bound: SYS_MSG_CAPS */
        m->caps[i] = caps[i];
    }
    m->sender = sender;
    m->sender_incarnation = sender_incarnation;
    m->sender_handle = sender_handle;
    if (size != 0) {
        memcpy(m->payload, payload, size);
    }
    q->count++;
    return m;
}

uint32_t queue_caps(const struct queue* q) {
    uint32_t n = 0;
    for (uint32_t i = 0; i < q->count; i++) { /* Bound: SYS_CHANNEL_DEPTH */
        n += q->msgs[(q->head + i) % SYS_CHANNEL_DEPTH].ncaps;
    }
    return n;
}

struct message* queue_peek(struct queue* q) {
    return q->count == 0 ? NULL : &q->msgs[q->head];
}

struct message* queue_at(struct queue* q, uint32_t i) {
    if (i >= q->count) {
        bug("queue_at past the queue's count");
    }
    return &q->msgs[(q->head + i) % SYS_CHANNEL_DEPTH];
}

void queue_pop(struct queue* q) {
    locked();
    if (q->count == 0) {
        bug("queue_pop of an empty queue");
    }
    q->head = (q->head + 1) % SYS_CHANNEL_DEPTH;
    q->count--;
}

void queue_pop_last(struct queue* q) {
    locked();
    if (q->count == 0) {
        bug("queue_pop_last of an empty queue");
    }
    q->count--;
}
