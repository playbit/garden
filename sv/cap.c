/* sv/cap.c: see sv/cap.h. */
#include "sv/cap.h"

#include "sv/mem.h"
#include "sv/print.h"
#include "sv/linux.h"
#include "sv/room.h"
#include "sv/sv.h"
#include "sv/vm.h"

static struct object objects[SYS_OBJECTS_MAX];
static struct queue  queues[SYS_OBJECTS_MAX]; /* one per object; only endpoints use theirs */
static uint32_t      object_top;  /* one past the highest entry ever in use: what a walk covers */
static uint32_t      object_live; /* the entries in use */
static uint64_t      message_seq; /* the last sequence number handed out */

/* The Memory pool, SYS_MEMORY_POOL_SIZE bytes in units of SYS_MEMSLOT_ALIGN,
 * a bit per unit, set while an object has it. A unit that is free holds
 * zero bytes: fresh from the host, or zeroed when its object was freed, so
 * that a new object never shows what another held. */
#define POOL_UNITS  (SYS_MEMORY_POOL_SIZE / SYS_MEMSLOT_ALIGN)
#define BLOCK_UNITS (SYS_BLOCK_SIZE / SYS_MEMSLOT_ALIGN)
_Static_assert(POOL_UNITS % 64 == 0, "the pool's units fill whole words of the map");
static uint8_t* pool;
static uint64_t pool_taken[POOL_UNITS / 64];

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

/* In use: in its endpoint's list (sv/cap.h, struct receiver). */
static int receiver_used(const struct receiver* r) {
    return r->recv_held != 0 || r->counted;
}

/* ---- The tables' region ---------------------------------------------- */

/* A cell slot's span of the region: room for its slots, then for its
 * records, the slots' 2 MiB being whole host pages on every host, so that
 * the records start on one, and the span whole units of
 * SYS_MEMSLOT_ALIGN, so that the next span does. 5.1 MiB, and the spans
 * of every index there is 648 GiB of address space, which the host would
 * refuse as one mapping larger than the machine's memory
 * (mm/util.c, __vm_enough_memory, OVERCOMMIT_GUESS) were it counted: it
 * backs the pages that tables have grown into and no others, and the
 * room is asked for those (sv/cell.c, cell_cap_grow). */
#define SLOTS_BYTES   ((uint64_t)SYS_CAP_SLOTS * sizeof(struct cap))
#define RECORDS_BYTES ((uint64_t)CAP_RECORDS_MAX * sizeof(struct receiver))
#define SPAN_BYTES \
    ((SLOTS_BYTES + RECORDS_BYTES + SYS_MEMSLOT_ALIGN - 1) & ~(uint64_t)(SYS_MEMSLOT_ALIGN - 1))
_Static_assert(SLOTS_BYTES % SYS_MEMSLOT_ALIGN == 0, "a span's records start on a host page");
static uint8_t* tables;

static void host_refused(const char* what, int64_t err) {
    print_str(SV_STDERR, "sv: ");
    print_str(SV_STDERR, what);
    print_str(SV_STDERR, ": errno ");
    print_u64(SV_STDERR, (uint64_t)-err);
    print_str(SV_STDERR, "\n");
}

int64_t cap_tables_init(void) {
    uint64_t size = (uint64_t)SYS_CELL_INDEX_LIMIT * SPAN_BYTES;
    int64_t  p = linux_mmap(
        size,
        LINUX_PROT_READ | LINUX_PROT_WRITE,
        LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS | LINUX_MAP_NORESERVE,
        -1);
    if (p < 0) {
        host_refused("mmap of the capability tables", p);
        return -1;
    }
    /* With transparent huge pages always (thp_anon=2M:always), the first
     * touch of a 2 MiB range would take a huge page for a step of 10 KiB. */
    int64_t r = linux_madvise((uint8_t*)(uintptr_t)p, size, LINUX_MADV_NOHUGEPAGE);
    if (r < 0) {
        host_refused("madvise of the capability tables", r);
        return -1;
    }
    tables = (uint8_t*)(uintptr_t)p;
    return 0;
}

void cap_table_place(struct cap_table* t, uint32_t index) {
    if (tables == NULL || index >= SYS_CELL_INDEX_LIMIT || t->top != 0) {
        bug("a table placed before the region, past every index, or over a table made");
    }
    uint8_t* span = tables + (uint64_t)index * SPAN_BYTES;
    t->slots = (struct cap*)(void*)span;
    t->records = (struct receiver*)(void*)(span + SLOTS_BYTES);
}

/* The records a table of top slots has (sv/cap.h, CAP_RECORDS_MAX). */
static uint32_t records_made(const struct cap_table* t) {
    return t->top == 0 ? 0 : t->top - 1 + CAP_AHEAD_MAX;
}

/* The slots from from to the top and the records from first to the
 * records made, written free and put on the fronts of their free lists,
 * the lowest index first: what a start or a growth made. Slot 0 is
 * written and never listed. Bound: a step, and CAP_AHEAD_MAX - 1 records
 * more at a start. */
static void step_free(struct cap_table* t, uint32_t from, uint32_t first) {
    for (uint32_t i = t->top; i > from; i--) {
        struct cap* c = &t->slots[i - 1];
        memset(c, 0, sizeof *c);
        if (i - 1 != 0) {
            c->object = t->free_first;
            t->free_first = i - 1;
            t->free++;
        }
    }
    for (uint32_t i = records_made(t); i > first; i--) {
        struct receiver* r = &t->records[i - 1];
        memset(r, 0, sizeof *r);
        r->next = t->receiver_free;
        t->receiver_free = r;
    }
}

void cap_table_init(struct cap_table* t) {
    if (t->slots == NULL) {
        bug("a table made before it was placed");
    }
    uint32_t made = records_made(t);
    for (uint32_t i = 0; i < made; i++) { /* Bound: the records made */
        if (receiver_used(&t->records[i])) {
            bug("a table made anew with a record an endpoint lists");
        }
    }
    t->top = CAP_STEP;
    t->free = 0;
    t->free_first = 0;
    t->ahead = 0;
    t->records_first = 0;
    t->next_generation = 1;
    t->receiver_free = NULL;
    step_free(t, 0, 0); /* every slot free: generation 0 */
}

int64_t cap_table_grow(struct cap_table* t) {
    locked();
    if (t->top == 0 || t->top % CAP_STEP != 0 || t->top > SYS_CAP_SLOTS) {
        bug("a table grown that was not made, or is no whole steps");
    }
    if (t->top == SYS_CAP_SLOTS) {
        return SYS_E_FULL; /* every index a handle has */
    }
    uint32_t from = t->top;
    uint32_t first = records_made(t);
    t->top += CAP_STEP;
    step_free(t, from, first);
    return 0;
}

uint64_t cap_table_bytes(const struct cap_table* t) {
    return t->top <= CAP_STEP ? 0 : (uint64_t)(t->top - CAP_STEP) / CAP_STEP * CAP_STEP_BYTES;
}

/* The index of a slot of t, by the addresses as numbers, since a pointer
 * into another array, which is the bug looked for, does not compare or
 * subtract in C (C11 6.5.6, 6.5.8). */
static uint32_t slot_index(const struct cap_table* t, const struct cap* c) {
    uintptr_t a = (uintptr_t)c;
    uintptr_t lo = (uintptr_t)t->slots;
    if (a < lo || (a - lo) % sizeof *c != 0 || (a - lo) / sizeof *c >= t->top) {
        bug("a slot that is not one of its table's");
    }
    return (uint32_t)((a - lo) / sizeof *c);
}

int64_t cap_alloc(struct cap_table* t, uint32_t object, uint32_t rights) {
    locked();
    if (object >= SYS_OBJECTS_MAX || objects[object].kind == 0) {
        bug("cap_alloc of an object that does not exist");
    }
    if (rights == 0) {
        bug("cap_alloc with no rights");
    }
    if (t->next_generation == 0 || t->next_generation > SYS_HANDLE_GENERATION_MAX) {
        bug("a table's next generation is none a handle has");
    }
    /* A reserve before the op made sure of a free slot (cell_cap_reserve). */
    uint32_t i = t->free_first;
    if (t->free == 0 || i == 0 || i >= t->top) {
        bug("cap_alloc with no free slot reserved");
    }
    struct cap* c = &t->slots[i];
    if (c->generation != 0 || c->object >= t->top || (c->object == 0) != (t->free == 1)) {
        bug("a table's free list holds a slot in use, or ends where its count does not");
    }
    t->free_first = c->object;
    t->free--;
    /* The table's generations go round, 0 being none (cell/sys.h, SYS_HANDLE). */
    c->generation = t->next_generation;
    t->next_generation =
        t->next_generation == SYS_HANDLE_GENERATION_MAX ? 1 : t->next_generation + 1;
    c->object = object;
    c->rights = rights;
    c->mapped_ipa = 0;
    c->memslot = 0;
    c->receiver = 0; /* endpoint_enter's */
    int64_t handle = (int64_t)SYS_HANDLE(c->generation, (uint64_t)i);
    if (handle <= 0) {
        bug("handle is not positive");
    }
    return handle;
}

struct cap* cap_lookup(struct cap_table* t, uint64_t handle, uint32_t kind) {
    uint64_t index = SYS_HANDLE_INDEX(handle);
    uint64_t generation = SYS_HANDLE_GENERATION(handle);
    if ((handle >> 63) != 0 || index == 0 || index >= t->top || generation == 0) {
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
    uint32_t index = slot_index(t, c);
    if (index == 0 || c->generation == 0) {
        bug("cap_handle of a slot that is not in use");
    }
    return (int64_t)SYS_HANDLE(c->generation, (uint64_t)index);
}

void cap_drop(struct cap_table* t, struct cap* c) {
    locked();
    uint32_t index = slot_index(t, c);
    if (index == 0 || c->generation == 0) {
        bug("cap_drop of a free slot");
    }
    if (c->receiver != 0) {
        bug("cap_drop of a slot whose record was not left"); /* endpoint_leave first */
    }
    /* The next allocation of this slot gets the table's next generation.
     * The builtin, which the compiler writes inline, since sv is built
     * with -fno-builtin and a call costs a drop a few percent. */
    __builtin_memset(c, 0, sizeof *c);
    c->object = t->free_first;
    t->free_first = index;
    t->free++;
}

int64_t objects_init(void) {
    if (vm_alloc_host(SYS_MEMORY_POOL_SIZE, &pool) < 0) {
        return -1;
    }
    if ((uint64_t)(uintptr_t)pool % SYS_BLOCK_SIZE != 0) {
        bug("the pool does not start on a block"); /* pool_take counts on it */
    }
    memset(pool_taken, 0, sizeof pool_taken);
    object_top = 0;
    object_live = 0;
    return 0;
}

/* ---- The pool's units ------------------------------------------------- */

static int unit_taken(uint64_t u) {
    return (pool_taken[u / 64] >> (u % 64) & 1) != 0;
}

/* The first run of units free units, first fit: its first unit, or -1.
 * An object of a block or more starts on a block of the pool, whose
 * start is one of the host's: every whole block of the object is then a
 * 2 MiB page of the host's, which KVM maps as one stage-2 block where the
 * object's IPA agrees (sv/cell.c, window_place). A smaller object holds no
 * block and starts at any unit. Bound: the pool's units. */
static int64_t pool_find(uint64_t units, int on_block) {
    if (units == 0 || units > POOL_UNITS) {
        bug("pool_find of no unit, or of more than the pool");
    }
    uint64_t run = 0;
    for (uint64_t u = 0; u < POOL_UNITS; u++) {
        if (unit_taken(u)) {
            run = 0;
            continue;
        }
        if (run == 0 && on_block && u % BLOCK_UNITS != 0) {
            continue; /* a run of a block or more starts on a block */
        }
        if (++run < units) {
            continue;
        }
        return (int64_t)(u + 1 - units);
    }
    return -1;
}

/* The run pool_find found is an object's. Bound: the pool's units. */
static void pool_take(uint64_t first, uint64_t units) {
    for (uint64_t k = first; k < first + units; k++) {
        if (unit_taken(k)) {
            bug("pool_take of a unit that is taken");
        }
        pool_taken[k / 64] |= (uint64_t)1 << (k % 64);
    }
}

/* Does an object hold a unit of the pool's block b? The block's bits of
 * the map are in one word. */
_Static_assert(BLOCK_UNITS < 64 && 64 % BLOCK_UNITS == 0, "a block's units are in one word");
static int block_held(uint64_t b) {
    uint64_t first = b * BLOCK_UNITS;
    uint64_t mask = ((uint64_t)1 << BLOCK_UNITS) - 1;
    return (pool_taken[first / 64] >> (first % 64) & mask) != 0;
}

/* What an object in the free run would add to what sv has promised of
 * the host's memory: the bytes the host has no page for in the blocks of
 * the run that no object holds a unit of yet. By the block, the host's
 * 2 MiB page (thp_anon=2M:always): the touch of one byte of a block
 * takes the whole of it when the host has such a page to give. A block
 * that holds an object already is promised already (memory_owed), and
 * one whose last small object was cleared in place (pool_give) is in
 * memory still: neither adds. Bound: the run's blocks. */
static uint64_t pool_fresh(uint64_t first, uint64_t units) {
    uint64_t fresh = 0;
    for (uint64_t b = first / BLOCK_UNITS; b <= (first + units - 1) / BLOCK_UNITS; b++) {
        if (!block_held(b)) {
            fresh += room_absent(pool + b * SYS_BLOCK_SIZE, SYS_BLOCK_SIZE);
        }
    }
    return fresh;
}

/* The Memory pool's owed bytes as a sum (memory_owed), and the blocks
 * holding an object that a recount found whole: those lose no page while
 * they hold one (pool_give drops a block's pages only once it holds
 * none, and sv/cell.h says why the host does not), so no recount asks
 * again until the block is free. */
static uint64_t pool_owed;
static uint64_t pool_whole[POOL_UNITS / BLOCK_UNITS / 64 + 1];

static int block_whole(uint64_t b) {
    return (pool_whole[b / 64] >> (b % 64) & 1) != 0;
}

uint64_t memory_owed(void) {
    locked();
    return pool_owed;
}

uint64_t memory_recount(void) {
    locked();
    uint64_t owed = 0;
    for (uint64_t b = 0; b < POOL_UNITS / BLOCK_UNITS; b++) { /* Bound: the pool's blocks */
        if (!block_held(b) || block_whole(b)) {
            continue;
        }
        uint64_t absent = room_absent(pool + b * SYS_BLOCK_SIZE, SYS_BLOCK_SIZE);
        if (absent == 0) {
            pool_whole[b / 64] |= (uint64_t)1 << (b % 64);
        }
        owed += absent;
    }
    pool_owed = owed;
    return owed;
}

/* The units back, zero. The whole blocks of a run that starts on one go
 * back to the host, which gives zero pages at the next touch
 * (LINUX_MADV_DONTNEED on private anonymous memory, madvise(2)); the rest,
 * a run of less than a block or the units past a larger run's last whole
 * block, is cleared here, so that the host's 2 MiB page under it, which
 * other objects may share, stays whole. Nothing maps the units: a mapping
 * goes with its capability, and none is left. */
static void pool_give(uint64_t first, uint64_t units) {
    if (units == 0 || first >= POOL_UNITS || units > POOL_UNITS - first) {
        bug("pool_give outside the pool");
    }
    uint8_t* host = pool + first * SYS_MEMSLOT_ALIGN;
    uint64_t span = units * SYS_MEMSLOT_ALIGN;
    uint64_t whole = first % BLOCK_UNITS == 0 ? span & ~(SYS_BLOCK_SIZE - 1) : 0;
    if (span >= SYS_BLOCK_SIZE && whole == 0) {
        bug("an object of a block or more that does not start on a block");
    }
    for (uint64_t k = first; k < first + units; k++) { /* Bound: the pool's units */
        if (!unit_taken(k)) {
            bug("pool_give of a unit that was free");
        }
        pool_taken[k / 64] &= ~((uint64_t)1 << (k % 64));
    }
    /* A block that holds no object now leaves the sum with what it lacks,
     * read before its pages go: the sum stays no less than what is owed. */
    for (uint64_t b = first / BLOCK_UNITS; b <= (first + units - 1) / BLOCK_UNITS; b++) {
        if (block_held(b)) {
            continue; /* Bound: the run's blocks */
        }
        uint64_t absent =
            block_whole(b) ? 0 : room_absent(pool + b * SYS_BLOCK_SIZE, SYS_BLOCK_SIZE);
        if (absent > pool_owed) {
            bug("the Memory pool's owed sum below a block it held");
        }
        pool_owed -= absent;
        pool_whole[b / 64] &= ~((uint64_t)1 << (b % 64));
    }
    if (whole != 0 && linux_madvise(host, whole, LINUX_MADV_DONTNEED) < 0) {
        bug("madvise of a freed Memory object failed");
    }
    if (span != whole) {
        memset(host + whole, 0, span - whole);
    }
}

/* ---- Objects ---------------------------------------------------------- */

static void share_check(uint32_t owner, const struct share* share) {
    if ((owner == OBJECT_OWNER_SV) != (share == NULL)) {
        bug("an object's owner and its share do not agree");
    }
    if (share != NULL && (share->bytes > SYS_MEMORY_SHARE || share->objects > SYS_OBJECTS_SHARE)) {
        bug("a slot charged past its share");
    }
}

uint32_t objects_room(const struct share* share) {
    uint32_t room = SYS_OBJECTS_MAX - object_live;
    if (share != NULL && SYS_OBJECTS_SHARE - share->objects < room) {
        room = SYS_OBJECTS_SHARE - share->objects;
    }
    return room;
}

/* A free entry as an object of kind, zero but for it and its owner, with
 * no holder, charged to the share; the caller checked the room. Bound:
 * the table. */
static struct object* object_new(uint32_t kind, uint32_t owner, struct share* share) {
    locked();
    share_check(owner, share);
    if (objects_room(share) == 0) {
        bug("object_new without room, not checked by the caller");
    }
    uint32_t i = 0;
    while (i < SYS_OBJECTS_MAX && objects[i].kind != 0) {
        i++;
    }
    if (i == SYS_OBJECTS_MAX) {
        bug("the object table's count of entries in use is not the table's");
    }
    struct object* o = &objects[i];
    memset(o, 0, sizeof *o);
    o->kind = kind;
    o->owner = owner;
    if (share != NULL) {
        share->objects++;
    }
    object_live++;
    if (i >= object_top) {
        object_top = i + 1;
    }
    return o;
}

/* The entry is free and the share charged for it no longer. */
static void entry_free(struct object* o, struct share* share) {
    locked();
    share_check(o->owner, share);
    if (o->kind == 0 || o->holds != 0 || object_live == 0) {
        bug("an object freed that is free already, or that a capability names");
    }
    if (share != NULL) {
        if (share->objects == 0) {
            bug("a share's objects below zero");
        }
        share->objects--;
    }
    memset(o, 0, sizeof *o);
    object_live--;
}

static int64_t object_index(const struct object* o) {
    return (int64_t)(o - objects);
}

static uint64_t memory_span(const struct object* o) {
    /* Whole memslot units, so the object can be mapped on any host page size. */
    return (o->size + SYS_MEMSLOT_ALIGN - 1) & ~(SYS_MEMSLOT_ALIGN - 1);
}

int64_t object_create_memory(uint64_t size, uint32_t owner, struct share* share) {
    locked();
    share_check(owner, share);
    if (size == 0 || size % SYS_PAGE_SIZE != 0 || size > SYS_MEMORY_POOL_SIZE) {
        bug("object_create_memory size not checked by the caller");
    }
    uint64_t span = (size + SYS_MEMSLOT_ALIGN - 1) & ~(SYS_MEMSLOT_ALIGN - 1);
    if (objects_room(share) == 0) {
        return SYS_E_FULL;
    }
    if (share != NULL && span > SYS_MEMORY_SHARE - share->bytes) {
        return SYS_E_FULL; /* the slot's share of the pool (cell/sys.h) */
    }
    int64_t first = pool_find(span / SYS_MEMSLOT_ALIGN, span >= SYS_BLOCK_SIZE);
    if (first < 0) {
        return SYS_E_FULL;
    }
    /* The pool's units are address space, and the host's pages come when
     * the object is touched, which sv does not see: no object where the
     * machine has no room for all of it now (sv/room.h). */
    uint64_t fresh = pool_fresh((uint64_t)first, span / SYS_MEMSLOT_ALIGN);
    if (!room_has(fresh, ROOM_MEMORY)) {
        return SYS_E_FULL;
    }
    pool_take((uint64_t)first, span / SYS_MEMSLOT_ALIGN);
    pool_owed += fresh; /* the blocks it is the first in, as they are */
    struct object* o = object_new(SYS_OBJ_MEMORY, owner, share);
    o->size = size;
    o->host = pool + (uint64_t)first * SYS_MEMSLOT_ALIGN;
    if (share != NULL) {
        share->bytes += span;
    }
    return object_index(o);
}

int64_t object_find_space(uint32_t space) {
    for (uint32_t i = 0; i < object_top; i++) { /* Bound: the table */
        if (objects[i].kind == SYS_OBJ_SPACE && objects[i].space == space) {
            return (int64_t)i;
        }
    }
    return -1;
}

int64_t object_next_told(uint32_t holder) {
    for (uint32_t i = 0; i < object_top; i++) { /* Bound: the table */
        const struct object* o = &objects[i];
        if (o->kind == SYS_OBJ_CELL && o->tell && o->holder == holder) {
            return (int64_t)i;
        }
    }
    return -1;
}

int64_t object_next_space(uint32_t from) {
    for (uint32_t i = from; i < object_top; i++) { /* Bound: the table */
        if (objects[i].kind == SYS_OBJ_SPACE) {
            return (int64_t)i;
        }
    }
    return -1;
}

int64_t object_create_space(uint32_t space, uint32_t owner, struct share* share) {
    if (objects_room(share) == 0) {
        return SYS_E_FULL;
    }
    struct object* o = object_new(SYS_OBJ_SPACE, owner, share);
    o->space = space;
    return object_index(o);
}

/* One of sv's own singletons: the Display, the Input, the System. */
static int64_t object_create_own(uint32_t kind) {
    if (objects_room(NULL) == 0) {
        return SYS_E_FULL;
    }
    return object_index(object_new(kind, OBJECT_OWNER_SV, NULL));
}

int64_t object_create_display(void) {
    return object_create_own(SYS_OBJ_DISPLAY);
}

int64_t object_create_system(void) {
    return object_create_own(SYS_OBJ_SYSTEM);
}

int64_t object_create_input(void) {
    return object_create_own(SYS_OBJ_INPUT);
}

int64_t object_create_cell(
    uint32_t cell, uint64_t incarnation, uint32_t owner, struct share* share) {
    if (objects_room(share) == 0) {
        return SYS_E_FULL;
    }
    struct object* o = object_new(SYS_OBJ_CELL, owner, share);
    o->cell = cell;
    o->incarnation = incarnation;
    o->holder = OBJECT_NO_HOLDER; /* until cap_enter puts it in the spawner's table */
    return object_index(o);
}

void object_create_channel(
    uint32_t depth, uint32_t owner, struct share* share, uint32_t* endpoint0, uint32_t* endpoint1) {
    locked();
    if (objects_room(share) < 2) {
        bug("object_create_channel without room, not checked by the caller");
    }
    if (depth > SYS_CHANNEL_DEPTH) {
        bug("object_create_channel depth not checked by the caller");
    }
    struct object* e0 = object_new(SYS_OBJ_CHANNEL, owner, share);
    struct object* e1 = object_new(SYS_OBJ_CHANNEL, owner, share);
    e0->peer = (uint32_t)object_index(e1);
    e0->depth = depth;
    e1->peer = (uint32_t)object_index(e0);
    e1->depth = depth;
    memset(&queues[object_index(e0)], 0, sizeof queues[0]);
    memset(&queues[object_index(e1)], 0, sizeof queues[0]);
    *endpoint0 = (uint32_t)object_index(e0);
    *endpoint1 = (uint32_t)object_index(e1);
}

void objects_report(void) {
    uint64_t units = 0;
    for (uint64_t u = 0; u < POOL_UNITS; u++) { /* Bound: the pool's units */
        units += (uint64_t)unit_taken(u);
    }
    print_str(SV_STDERR, "sv: objects: ");
    print_u64(SV_STDERR, object_live);
    print_str(SV_STDERR, " of ");
    print_u64(SV_STDERR, SYS_OBJECTS_MAX);
    print_str(SV_STDERR, " in use, ");
    print_u64(SV_STDERR, units * (SYS_MEMSLOT_ALIGN / 1024));
    print_str(SV_STDERR, " KiB of the Memory pool\n");
}

struct object* object_at(uint32_t index) {
    if (index >= SYS_OBJECTS_MAX || objects[index].kind == 0) {
        bug("object_at with no such object");
    }
    return &objects[index];
}

int object_unheld(uint32_t object) {
    return object_at(object)->holds == 0;
}

void object_free(uint32_t object, struct share* share) {
    locked();
    struct object* o = object_at(object);
    if (o->kind == SYS_OBJ_CHANNEL) {
        bug("object_free of an endpoint, which goes with its peer");
    }
    share_check(o->owner, share);
    if (o->holds != 0) {
        bug("object_free of an object a capability names");
    }
    if (o->kind == SYS_OBJ_MEMORY) {
        uint64_t span = memory_span(o);
        pool_give((uint64_t)(o->host - pool) / SYS_MEMSLOT_ALIGN, span / SYS_MEMSLOT_ALIGN);
        if (share != NULL) {
            if (share->bytes < span) {
                bug("a share's bytes below zero");
            }
            share->bytes -= span;
        }
    }
    entry_free(o, share);
}

int endpoint_unheld(uint32_t index) {
    locked();
    if (index >= SYS_OBJECTS_MAX) {
        bug("endpoint_unheld past the table");
    }
    return objects[index].kind == SYS_OBJ_CHANNEL && objects[index].holds == 0;
}

int endpoint_pair_free(uint32_t endpoint, struct share* share) {
    locked();
    struct object* e = object_at(endpoint);
    if (e->kind != SYS_OBJ_CHANNEL || e->holds != 0) {
        bug("endpoint_pair_free of no endpoint, or of one a capability names");
    }
    struct object* p = object_at(e->peer);
    if (p->kind != SYS_OBJ_CHANNEL || p->peer != endpoint || p->owner != e->owner) {
        bug("an endpoint whose peer is not its peer");
    }
    if (p->holds != 0) {
        return 0; /* the pair goes when its other end has no holder either */
    }
    if (e->senders != 0 || e->receivers != 0 || p->senders != 0 || p->receivers != 0) {
        bug("an endpoint with no holder that counts a sender or a receiver");
    }
    if (e->recv_count != 0 || e->recv_first != NULL || p->recv_count != 0 || p->recv_first != NULL)
    {
        /* A record names its endpoint by index: none may outlive the entry. */
        bug("an endpoint freed that a cell's record still lists");
    }
    if (queues[endpoint].count != 0 || queues[e->peer].count != 0) {
        bug("a Channel freed with a message queued"); /* each was discarded with its receivers */
    }
    entry_free(p, share);
    entry_free(e, share);
    return 1;
}

struct queue* object_queue(uint32_t index) {
    if (index >= SYS_OBJECTS_MAX || objects[index].kind != SYS_OBJ_CHANNEL) {
        bug("object_queue of something that is not an endpoint");
    }
    return &queues[index];
}

void object_hold(uint32_t object, uint32_t rights) {
    locked();
    struct object* o = object_at(object);
    if (rights == 0 || o->holds == UINT32_MAX) {
        bug("a capability with no rights, or more capabilities than a count holds");
    }
    o->holds++;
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

uint32_t object_release(uint32_t object, uint32_t rights) {
    locked();
    struct object* o = object_at(object);
    if (o->holds == 0) {
        bug("an object's holders below zero");
    }
    o->holds--;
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

/* ---- The records of the cells that hold RECV (sv/cap.h, struct receiver) */

/* The first record of o's list whose cell is from or above, or NULL, and
 * in *before the one before it, NULL when it is the first: a walk of the
 * list from its first, which checks the order it relies on to stop. */
static struct receiver* receiver_place(
    const struct object* o, uint64_t from, struct receiver** before) {
    struct receiver* prev = NULL;
    struct receiver* r = o->recv_first;
    uint32_t         passed = 0;
    while (r != NULL && r->cell < from) { /* Bound: the list's records, o->recv_count */
        if (passed++ == o->recv_count) {
            bug("an endpoint's list is longer than its count");
        }
        if (r->next != NULL && r->next->cell <= r->cell) {
            bug("an endpoint's list out of the order of its cells");
        }
        prev = r;
        r = r->next;
    }
    *before = prev;
    return r;
}

struct receiver* endpoint_receiver_from(const struct object* o, uint64_t from) {
    struct receiver* before;
    return receiver_place(o, from, &before);
}

/* cell's record of the endpoint o, made if it has none: zero, a standing
 * cell that holds no slot yet, which the caller makes one in use, at its
 * place in o's list. A free record is there by what CAP_RECORDS_MAX says;
 * none is a bug. */
static struct receiver* receiver_make(
    struct object* o, uint32_t object, struct cap_table* t, uint32_t cell) {
    struct receiver* before;
    struct receiver* at = receiver_place(o, cell, &before);
    if (at != NULL && at->cell == cell) {
        /* Whether the record is one of t's: by the addresses as numbers,
         * since two pointers into different arrays, which is the bug
         * looked for, do not compare in C (C11 6.5.8). */
        uintptr_t a = (uintptr_t)at;
        uintptr_t lo = (uintptr_t)&t->records[0];
        uintptr_t hi = (uintptr_t)&t->records[records_made(t)];
        if (a < lo || a >= hi || at->object != object || !receiver_used(at)) {
            bug("an endpoint lists for a cell a record that is not the cell's of it");
        }
        return at;
    }
    struct receiver* r = t->receiver_free;
    if (r == NULL) {
        bug("a table with no free record for a slot");
    }
    if (receiver_used(r) || r->prev != NULL) {
        bug("a record in use on a table's free list");
    }
    t->receiver_free = r->next;
    r->object = object;
    r->cell = cell;
    r->prev = before;
    r->next = at;
    if (before != NULL) {
        before->next = r;
    } else {
        o->recv_first = r;
    }
    if (at != NULL) {
        at->prev = r;
    }
    o->recv_count++;
    if ((before != NULL && before->cell >= cell) || (at != NULL && at->cell <= cell)) {
        bug("a record entered an endpoint's list out of the order of its cells");
    }
    /* At the front of the cell's records in use. */
    uint32_t index = 1 + (uint32_t)(r - t->records);
    r->cell_prev = 0;
    r->cell_next = t->records_first;
    if (t->records_first != 0) {
        t->records[t->records_first - 1].cell_prev = index;
    }
    t->records_first = index;
    return r;
}

/* r leaves o's list and its cell's and is free again: zero, so that the
 * cell is standing if it ever holds the endpoint again. */
static void receiver_drop(struct object* o, struct cap_table* t, struct receiver* r) {
    if (o->recv_count == 0 || (r->prev != NULL ? r->prev->next : o->recv_first) != r
        || (r->next != NULL && r->next->prev != r))
    {
        bug("an endpoint's list does not hold a record it is to lose");
    }
    uint32_t index = 1 + (uint32_t)(r - t->records);
    uint32_t made = records_made(t);
    if (r->slots != 0 || r->cell_next > made || r->cell_prev > made
        || (r->cell_prev != 0 ? t->records[r->cell_prev - 1].cell_next : t->records_first) != index
        || (r->cell_next != 0 && t->records[r->cell_next - 1].cell_prev != index))
    {
        bug("a record to lose that names a slot, or that its cell's list does not hold");
    }
    if (r->cell_prev != 0) {
        t->records[r->cell_prev - 1].cell_next = r->cell_next;
    } else {
        t->records_first = r->cell_next;
    }
    if (r->cell_next != 0) {
        t->records[r->cell_next - 1].cell_prev = r->cell_prev;
    }
    if (r->prev != NULL) {
        r->prev->next = r->next;
    } else {
        o->recv_first = r->next;
    }
    if (r->next != NULL) {
        r->next->prev = r->prev;
    }
    o->recv_count--;
    memset(r, 0, sizeof *r);
    r->next = t->receiver_free;
    t->receiver_free = r;
}

struct receiver* cap_receiver(struct cap_table* t, const struct cap* k) {
    if (k->receiver == 0 || k->receiver > records_made(t)) {
        bug("a slot with RECV on an endpoint names no record");
    }
    struct receiver* r = &t->records[k->receiver - 1];
    if (r->object != k->object || r->recv_held == 0) {
        bug("a slot's record is not its endpoint's, or holds no slot");
    }
    return r;
}

void endpoint_enter(struct cap_table* t, struct cap* k, uint32_t cell) {
    locked();
    if (k->generation == 0 || k->receiver != 0) {
        bug("endpoint_enter of a free slot, or of one that has its record");
    }
    struct object* o = object_at(k->object);
    if (o->kind != SYS_OBJ_CHANNEL || (k->rights & SYS_RIGHT_RECV) == 0) {
        return;
    }
    struct receiver* r = receiver_make(o, k->object, t, cell);
    if (r->recv_held == 0 && r->counted) {
        /* Counted ahead (endpoint_count_ahead): the capability arrived. */
        if (t->ahead == 0) {
            bug("a record counted ahead that the table did not count");
        }
        t->ahead--;
    }
    if (r->recv_held == SYS_CAP_SLOTS - 1) {
        bug("endpoint_enter: more RECV slots than a table has");
    }
    r->recv_held++;
    k->receiver = 1 + (uint32_t)(r - t->records);
    /* At the front of the record's slots; the first names the events of a
     * cell that stands (struct receiver, pull_handle). */
    uint32_t index = slot_index(t, k);
    k->recv_prev = 0;
    k->recv_next = r->slots;
    if (r->slots != 0) {
        t->slots[r->slots].recv_prev = index;
    }
    r->slots = index;
    if (r->pull_handle == 0) {
        r->pull_handle = SYS_HANDLE(k->generation, (uint64_t)index);
    }
}

void endpoint_leave(struct cap_table* t, struct cap* k) {
    locked();
    struct object* o = object_at(k->object);
    if (o->kind != SYS_OBJ_CHANNEL || (k->rights & SYS_RIGHT_RECV) == 0) {
        if (k->receiver != 0) {
            bug("a slot that is not an endpoint's with RECV names a record");
        }
        return;
    }
    struct receiver* r = cap_receiver(t, k);
    uint32_t         index = slot_index(t, k);
    if (k->recv_next >= t->top || k->recv_prev >= t->top
        || (k->recv_prev != 0 ? t->slots[k->recv_prev].recv_next : r->slots) != index
        || (k->recv_next != 0 && t->slots[k->recv_next].recv_prev != index))
    {
        bug("a slot with RECV that its record's list does not hold");
    }
    if (k->recv_prev != 0) {
        t->slots[k->recv_prev].recv_next = k->recv_next;
    } else {
        r->slots = k->recv_next;
    }
    if (k->recv_next != 0) {
        t->slots[k->recv_next].recv_prev = k->recv_prev;
    }
    k->recv_next = 0;
    k->recv_prev = 0;
    k->receiver = 0;
    /* The events named this slot: another of the record's names them from
     * now on, so that no event names a handle the cell no longer holds
     * (docs/mailbox.md 4); with none the record goes below. */
    if (r->pull_handle == SYS_HANDLE(k->generation, (uint64_t)index)) {
        r->pull_handle =
            r->slots == 0 ? 0 : SYS_HANDLE(t->slots[r->slots].generation, (uint64_t)r->slots);
    }
    if (--r->recv_held == 0) {
        /* The record goes, and with it counted, the credits and the
         * handle: standing again, if the cell ever holds a slot again. */
        receiver_drop(o, t, r);
    }
}

void endpoint_count_ahead(uint32_t object, struct cap_table* t, uint32_t cell) {
    locked();
    struct object* o = object_at(object);
    if (o->kind != SYS_OBJ_CHANNEL || o->receivers != 0 || o->recv_count != 0
        || o->recv_first != NULL)
    {
        bug("endpoint_count_ahead: not an endpoint nobody holds yet");
    }
    if (t->ahead == CAP_AHEAD_MAX) {
        bug("endpoint_count_ahead: more than a table has records for");
    }
    receiver_make(o, object, t, cell)->counted = 1;
    t->ahead++;
}

void endpoint_check(uint32_t object) {
    const struct object* o = object_at(object);
    if (o->kind != SYS_OBJ_CHANNEL) {
        return;
    }
    const struct receiver* prev = NULL;
    uint32_t               n = 0;
    for (const struct receiver* r = o->recv_first; r != NULL; r = r->next) {
        if (n++ == o->recv_count) { /* Bound: the list's records, o->recv_count */
            bug("an endpoint's list is longer than its count");
        }
        if (r->prev != prev || r->object != object || !receiver_used(r)
            || (prev != NULL && prev->cell >= r->cell))
        {
            bug("an endpoint's list holds a record that is not in use, not its own or out of "
                "order");
        }
        prev = r;
    }
    if (n != o->recv_count) {
        bug("an endpoint's list is shorter than its count");
    }
}

/* The host's pages of the bytes of an array from keep to used, past the
 * page that byte keep is on, given back: they read as zero next time
 * (LINUX_MADV_DONTNEED, sv/linux.h). */
static void pages_give_back(void* array, uint64_t keep, uint64_t used) {
    uint64_t page = room_page();
    uint64_t from = (keep + page - 1) & ~(page - 1);
    uint64_t to = (used + page - 1) & ~(page - 1);
    if (to > from && linux_madvise((uint8_t*)array + from, to - from, LINUX_MADV_DONTNEED) < 0) {
        bug("the host refused a capability table's pages back");
    }
}

void cap_table_end(struct cap_table* t) {
    locked();
    uint32_t free = 0;
    for (uint32_t i = 1; i < t->top; i++) { /* Bound: the slots made */
        free += t->slots[i].generation == 0;
    }
    if (free != t->top - 1 || t->free != free) {
        bug("a cell ended with a slot in use");
    }
    uint32_t made = records_made(t);
    for (uint32_t i = 0; i < made; i++) { /* Bound: the records made */
        struct receiver* r = &t->records[i];
        if (r->recv_held != 0) {
            bug("a cell ended with a record that holds a slot");
        }
        if (r->counted) { /* counted ahead, and the capability never came */
            if (t->ahead == 0) {
                bug("a record counted ahead that the table did not count");
            }
            t->ahead--;
            receiver_drop(object_at(r->object), t, r);
        }
    }
    uint32_t listed = 0;
    for (const struct receiver* r = t->receiver_free; r != NULL; r = r->next) {
        if (listed++ == made) { /* Bound: the records made */
            bug("a table's free list is longer than its records");
        }
    }
    if (listed != made || t->ahead != 0 || t->records_first != 0) {
        bug("a cell ended with a record that is neither free nor in use");
    }
    /* The first step stays, for the slot's next cell, whose start writes it
     * anew (cap_table_init); nothing is on the lists until then. */
    pages_give_back(
        t->slots, (uint64_t)CAP_STEP * sizeof(struct cap), (uint64_t)t->top * sizeof(struct cap));
    pages_give_back(
        t->records,
        (uint64_t)(CAP_STEP - 1 + CAP_AHEAD_MAX) * sizeof(struct receiver),
        (uint64_t)made * sizeof(struct receiver));
    t->top = CAP_STEP;
    t->free = 0;
    t->free_first = 0;
    t->receiver_free = NULL;
}

static uint8_t  reached[SYS_OBJECTS_MAX];
static uint32_t reach_list[SYS_OBJECTS_MAX]; /* the reached, each once, in the order found */
static uint32_t reach_count;

static void reach_root(uint32_t object, uint32_t rights) {
    if (object_at(object)->kind != SYS_OBJ_CHANNEL || (rights & SYS_RIGHT_RECV) == 0
        || reached[object])
    {
        return;
    }
    if (reach_count == SYS_OBJECTS_MAX) {
        bug("more endpoints reached than there are objects");
    }
    reached[object] = 1;
    reach_list[reach_count++] = object;
}

/* Every endpoint a cell's table holds RECV on is a root: one whose list has
 * a record that holds a slot, a record counting its cell's slots with RECV
 * on the endpoint (sv/cap.h, struct receiver; endpoint_check). What the
 * walk costs is the object table, whatever the cells there are: it is made
 * where a cell ends, and a walk of every cell's table there was the cells
 * times their tables. Bound: the table, and each list up to its first
 * record that holds a slot; the ones before it were counted ahead of a
 * capability, CAP_AHEAD_MAX a cell at the most. */
static void reach_tables(void) {
    for (uint32_t e = 0; e < object_top; e++) {
        const struct object* o = &objects[e];
        if (o->kind != SYS_OBJ_CHANNEL) {
            continue;
        }
        uint32_t seen = 0;
        for (const struct receiver* r = o->recv_first; r != NULL; r = r->next) {
            if (seen++ == o->recv_count) {
                bug("an endpoint's list is longer than its count");
            }
            if (r->recv_held != 0) {
                reach_root(e, SYS_RIGHT_RECV);
                break;
            }
        }
    }
}

uint32_t reach_unreached(uint32_t* out) {
    locked();
    memset(reached, 0, sizeof reached);
    reach_count = 0;
    reach_tables();
    /* Bound: an endpoint is listed once, so SYS_OBJECTS_MAX turns, each
     * over a queue of SYS_CHANNEL_DEPTH messages of SYS_MSG_CAPS. */
    for (uint32_t at = 0; at < reach_count; at++) {
        const struct queue* q = &queues[reach_list[at]];
        for (uint32_t i = 0; i < q->count; i++) {
            const struct message* m = &q->msgs[(q->head + i) % SYS_CHANNEL_DEPTH];
            for (uint32_t k = 0; k < m->ncaps; k++) {
                reach_root(m->caps[k].object, m->caps[k].rights);
            }
        }
    }
    uint32_t n = 0;
    for (uint32_t e = 0; e < object_top; e++) { /* Bound: the table */
        const struct object* o = &objects[e];
        if (o->kind == SYS_OBJ_CHANNEL && o->receivers != 0 && !o->discarded && !reached[e]) {
            out[n++] = e;
        }
    }
    return n;
}

int endpoint_receiving(uint32_t index) {
    locked();
    if (index >= SYS_OBJECTS_MAX) {
        bug("endpoint_receiving past the table");
    }
    return objects[index].kind == SYS_OBJ_CHANNEL && objects[index].receivers != 0;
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
