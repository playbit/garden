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
static uint64_t      pool_used;   /* bytes handed out, a multiple of SYS_MEMSLOT_ALIGN */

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
    pool_used = 0;
    object_count = 0;
    return 0;
}

int64_t object_create_memory(uint64_t size) {
    locked();
    if (size == 0 || size % SYS_PAGE_SIZE != 0) {
        bug("object_create_memory size not checked by the caller");
    }
    /* Whole memslot units, so the object can be mapped on any host page size. */
    uint64_t span = (size + SYS_MEMSLOT_ALIGN - 1) & ~(SYS_MEMSLOT_ALIGN - 1);
    if (object_count == SYS_OBJECTS_MAX || span > SYS_MEMORY_POOL_SIZE - pool_used) {
        return SYS_E_FULL;
    }
    struct object* o = &objects[object_count];
    o->kind = SYS_OBJ_MEMORY;
    o->peer = 0;
    o->size = size;
    o->host = pool + pool_used;
    pool_used += span;
    return (int64_t)object_count++;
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
    locked();
    if (object_count == SYS_OBJECTS_MAX) {
        return SYS_E_FULL;
    }
    struct object* o = &objects[object_count];
    memset(o, 0, sizeof *o);
    o->kind = SYS_OBJ_SPACE;
    o->space = space;
    return (int64_t)object_count++;
}

int64_t object_create_display(void) {
    locked();
    if (object_count == SYS_OBJECTS_MAX) {
        return SYS_E_FULL;
    }
    struct object* o = &objects[object_count];
    memset(o, 0, sizeof *o);
    o->kind = SYS_OBJ_DISPLAY;
    return (int64_t)object_count++;
}

int64_t object_create_system(void) {
    locked();
    if (object_count == SYS_OBJECTS_MAX) {
        return SYS_E_FULL;
    }
    struct object* o = &objects[object_count];
    memset(o, 0, sizeof *o);
    o->kind = SYS_OBJ_SYSTEM;
    return (int64_t)object_count++;
}

int64_t object_create_input(void) {
    locked();
    if (object_count == SYS_OBJECTS_MAX) {
        return SYS_E_FULL;
    }
    struct object* o = &objects[object_count];
    memset(o, 0, sizeof *o);
    o->kind = SYS_OBJ_INPUT;
    return (int64_t)object_count++;
}

uint32_t objects_free_count(void) {
    return SYS_OBJECTS_MAX - object_count;
}

void object_create_channel(uint32_t* endpoint0, uint32_t* endpoint1) {
    locked();
    if (objects_free_count() < 2) {
        bug("object_create_channel without room, not checked by the caller");
    }
    uint32_t e0 = object_count++;
    uint32_t e1 = object_count++;
    objects[e0].kind = SYS_OBJ_CHANNEL;
    objects[e0].peer = e1;
    objects[e0].size = 0;
    objects[e0].host = NULL;
    objects[e1].kind = SYS_OBJ_CHANNEL;
    objects[e1].peer = e0;
    objects[e1].size = 0;
    objects[e1].host = NULL;
    memset(&queues[e0], 0, sizeof queues[e0]);
    memset(&queues[e1], 0, sizeof queues[e1]);
    *endpoint0 = e0;
    *endpoint1 = e1;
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

int64_t queue_push(
    struct queue*  q,
    const uint8_t* payload,
    uint64_t       size,
    uint32_t       cap_object,
    uint32_t       cap_rights) {
    locked();
    if (size > SYS_MSG_MAX) {
        bug("queue_push of more than SYS_MSG_MAX, not checked by the caller");
    }
    if (q->count == SYS_CHANNEL_DEPTH) {
        return -1;
    }
    struct message* m = &q->msgs[(q->head + q->count) % SYS_CHANNEL_DEPTH];
    m->seq = ++message_seq;
    m->size = size;
    m->cap_object = cap_object;
    m->cap_rights = cap_rights;
    memcpy(m->payload, payload, size);
    q->count++;
    return 0;
}

struct message* queue_peek(struct queue* q) {
    return q->count == 0 ? NULL : &q->msgs[q->head];
}

void queue_pop(struct queue* q) {
    locked();
    if (q->count == 0) {
        bug("queue_pop of an empty queue");
    }
    q->head = (q->head + 1) % SYS_CHANNEL_DEPTH;
    q->count--;
}
