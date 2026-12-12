/* bedrock/cap.c: see bedrock/cap.h. */
#include "bedrock/cap.h"

#include "bedrock/host.h"

/* The objects, and the queue of each that is a Channel endpoint: two
 * regions of Bedrock's address space reserved at startup (objects_init), an
 * entry and a queue for every index there is (cell/sys.h,
 * SYS_OBJECT_INDEX_LIMIT), of which the host backs what was written. The
 * table is made a step at a time (objects_grow): the machine's room is
 * asked for the step, and its entries are written free, which has the
 * host back them, so that nothing of the table is owed (bedrock/room.h). An
 * entry never moves: a pointer to an object is good while the object
 * lives. A new object takes the lowest free entry (free_from), so the
 * objects stay at the table's start and the steps past the last of them
 * hold none.
 *
 * A queue is made with its Channel, written whole, which has the host
 * back it (queue_open); whoever makes the Channel asked the room for it
 * (channels_room). Its pages stay when the Channel is freed, kept for the
 * next endpoint at that index: a Channel made where one was freed writes
 * no queue and asks no room. queue_made says so in the entry, in use or
 * free.
 *
 * An object of a cell's is charged to its owner's share of memory for
 * what Bedrock keeps for it (bedrock/cap.h, share_held): its entry and its rows
 * (objects_charge), and for an endpoint its queue (queues_charge),
 * whether the queue was written for it or found kept. A share with no
 * room for them refuses the object, SYS_E_FULL, and nothing else does
 * but the machine's room: there is no count of objects a share may hold.
 * The free entries of a step, and the queues kept, are Bedrock's own until an
 * object takes them.
 *
 * What the table keeps and no object has goes back to the host where the
 * machine's room would refuse for want of it (memory_recount), as the
 * Memory pool's blocks do: the kept queues that no endpoint has
 * (queues_trim), and the whole steps past the last object and the
 * OBJECTS_AHEAD entries after it (table_trim). */
static struct object* objects;
static uint8_t*       queues;      /* a queue every QUEUE_STRIDE bytes, by object index */
static uint32_t       object_made; /* the entries written, in use or free: whole steps */
static uint32_t       object_top;  /* one past the highest entry in use since the table was */
                                   /* last trimmed: what a walk covers */
static uint32_t object_live;       /* the entries in use */
/* The free entries, a bit an index: set for an entry made and free. No
 * word below free_low has a bit set. 128 KiB. */
static uint64_t free_map[SYS_OBJECT_INDEX_LIMIT / 64];
static uint32_t free_low;
static uint32_t queues_kept; /* the queues made whose entry is no endpoint now */
static uint64_t side_bytes;  /* an index's rows of the tables kept by it elsewhere */
static uint64_t message_seq; /* the last sequence number handed out */
/* The endpoints a RECV in a table reaches (reach_unreached): a flag an
 * index, and the reached, each once, in the order found. Tables by object
 * index, as other files keep theirs (objects_side_table). */
static uint8_t*  reached;
static uint32_t* reach_list;
/* The tables by object index, Bedrock's all: a step writes its rows of each. */
enum { SIDE_TABLES_MAX = 8 };
static struct side_table {
    uint8_t* rows;
    uint64_t row; /* bytes an index */
} side_tables[SIDE_TABLES_MAX];
static uint32_t side_table_count;

/* What the table grows by: 256 entries, 42 KiB, with their rows of the
 * tables other files keep by object index (objects_side_table), 110 KiB
 * in all, most of it the spaces' pending blocks (bedrock/space.c). */
#define OBJECT_STEP 256
_Static_assert(SYS_OBJECT_INDEX_LIMIT % OBJECT_STEP == 0, "the steps reach every index there is");
_Static_assert(OBJECT_STEP % 64 == 0, "a step is whole words of the map of free entries");
_Static_assert(OBJECTS_AHEAD <= OBJECT_STEP, "a step makes the entries kept ahead");
/* A queue's place in its region: whole units of SYS_MAP_ALIGN, so that it
 * starts and ends on a host page on every host and its pages go back
 * alone. 128 KiB, of which a queue is the first 69,000 bytes. */
#define QUEUE_STRIDE ((sizeof(struct queue) + SYS_MAP_ALIGN - 1) & ~(uint64_t)(SYS_MAP_ALIGN - 1))

/* The pool of the Memory objects smaller than a block, POOL_SIZE bytes of
 * Bedrock's address space mapped at startup, in units of SYS_MAP_ALIGN, a
 * bit per unit, set while an object has it. A unit that is free holds
 * zero bytes: fresh from the host, or zeroed when its object was freed, so
 * that a new object never shows what another held. An object of a block
 * or more is not in it: it has a mapping of its own (object_create_memory).
 *
 * Address space: the host backs a block of it when an object there is
 * touched, and the machine's room is asked when the object is made. 4 GiB,
 * a size of its own, which the objects smaller than a block fill together
 * before the table does: a MEM_CREATE that finds no run of units there is
 * SYS_E_FULL, on a machine with more memory than that for small objects.
 * Wider than a small machine, so mapped as the host does not count
 * (bedrock/vm.h, vm_alloc_host_wide).
 *
 * A block whose last object went keeps its pages of the host's, cleared
 * in place, for the next object there, and the pool would keep the most
 * it ever held, which at this width is whatever the shares let cells
 * take at once. So the blocks that hold no object go back to the host
 * where the machine's room would refuse for want of them (pool_trim). */
#define POOL_SIZE   (SYS_U64(4) << 30)
#define POOL_UNITS  (POOL_SIZE / SYS_MAP_ALIGN)
#define BLOCK_UNITS (SYS_BLOCK_SIZE / SYS_MAP_ALIGN)
_Static_assert(POOL_UNITS % 64 == 0, "the pool's units fill whole words of the map");
_Static_assert(
    POOL_SIZE % SYS_BLOCK_SIZE == 0, "the pool is whole blocks, each its units' word of the map");
static uint8_t* pool;
static uint64_t pool_taken[POOL_UNITS / 64];

static uint64_t memory_span(const struct object* o) {
    /* Whole mapping units, so the object can be mapped on any host page size. */
    return (o->size + SYS_MAP_ALIGN - 1) & ~(SYS_MAP_ALIGN - 1);
}

/* What a Memory object of span bytes takes of the machine and of its
 * slot's share: its span, from the pool; and for one of a block or more,
 * whole blocks, its mapping being its own and the host backing a block of
 * it at the touch of a byte. */
static uint64_t memory_taken(uint64_t span) {
    return span < SYS_BLOCK_SIZE ? span : (span + SYS_BLOCK_SIZE - 1) & ~(SYS_BLOCK_SIZE - 1);
}

static _Noreturn void bug(const char* what) {
    print_str(BEDROCK_STDERR, "bedrock: bug: ");
    print_str(BEDROCK_STDERR, what);
    print_str(BEDROCK_STDERR, "\n");
    host_exit_group(2);
}

/* Every change to a table or a queue happens under Bedrock's lock (docs/m3.md
 * 1): a message arrives on another cell's thread. */
static void locked(void) {
    if (!bedrock_locked()) {
        bug("a table changed without the lock");
    }
}

/* In use: in its endpoint's list (bedrock/cap.h, struct receiver). */
static int receiver_used(const struct receiver* r) {
    return r->recv_held != 0 || r->counted;
}

/* ---- The tables' region ---------------------------------------------- */

/* A cell slot's span of the region: room for its slots, then for its
 * records, the slots' 2 MiB being whole host pages on every host, so that
 * the records start on one, and the span whole units of
 * SYS_MAP_ALIGN, so that the next span does. 5.1 MiB, and the spans
 * of every index there is 648 GiB of address space, which the host would
 * refuse as one mapping larger than the machine's memory
 * (mm/util.c, __vm_enough_memory, OVERCOMMIT_GUESS) were it counted: it
 * backs the pages that tables have grown into and no others, and the
 * room is asked for those (bedrock/cell.c, cell_cap_grow). */
#define SLOTS_BYTES   ((uint64_t)SYS_CAP_SLOTS * sizeof(struct cap))
#define RECORDS_BYTES ((uint64_t)CAP_RECORDS_MAX * sizeof(struct receiver))
#define SPAN_BYTES \
    ((SLOTS_BYTES + RECORDS_BYTES + SYS_MAP_ALIGN - 1) & ~(uint64_t)(SYS_MAP_ALIGN - 1))
_Static_assert(SLOTS_BYTES % SYS_MAP_ALIGN == 0, "a span's records start on a host page");
static uint8_t* tables;

static void host_refused(const char* what, int64_t err) {
    print_str(BEDROCK_STDERR, "bedrock: ");
    print_str(BEDROCK_STDERR, what);
    print_str(BEDROCK_STDERR, ": errno ");
    print_u64(BEDROCK_STDERR, (uint64_t)-err);
    print_str(BEDROCK_STDERR, "\n");
}

int64_t cap_tables_init(void) {
    uint64_t size = (uint64_t)SYS_CELL_INDEX_LIMIT * SPAN_BYTES;
    int64_t  p = host_reserve(size);
    if (p < 0) {
        host_refused("mmap of the capability tables", p);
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

/* The records a table of top slots has (bedrock/cap.h, CAP_RECORDS_MAX). */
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
    if (object >= object_made || objects[object].kind == 0) {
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
    c->unmapped = 0;
    c->receiver = 0; /* endpoint_enter's */
    int64_t handle = (int64_t)SYS_HANDLE(c->generation, (uint64_t)i);
    if (handle <= 0) {
        bug("handle is not positive");
    }
    return handle;
}

struct cap* cap_lookup_reserved(struct cap_table* t, uint64_t handle) {
    uint64_t index = SYS_HANDLE_INDEX(handle);
    uint64_t generation = SYS_HANDLE_GENERATION(handle);
    if ((handle >> 63) != 0 || index == 0 || index >= t->top || generation == 0) {
        return NULL;
    }
    struct cap* c = &t->slots[index];
    if (c->generation != generation) {
        return NULL; /* free, or retired and reallocated since */
    }
    return c;
}

struct cap* cap_lookup(struct cap_table* t, uint64_t handle, uint32_t kind) {
    struct cap* c = cap_lookup_reserved(t, handle);
    if (c == NULL || c->dormant || (kind != 0 && objects[c->object].kind != kind)) {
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
    if (c->charged) {
        bug("cap_drop of a slot whose charge was not given back"); /* cap_uncharge first */
    }
    if (c->room) {
        bug("cap_drop of a slot that waits for room"); /* bedrock/mailbox.c, waiter_forget, first */
    }
    /* The next allocation of this slot gets the table's next generation.
     * The builtin, which the compiler writes inline, since Bedrock is built
     * with -fno-builtin and a call costs a drop a few percent. */
    __builtin_memset(c, 0, sizeof *c);
    c->object = t->free_first;
    t->free_first = index;
    t->free++;
}

int64_t objects_init(void) {
    if (vm_alloc_host(POOL_SIZE, &pool) < 0) {
        return -1;
    }
    if ((uint64_t)(uintptr_t)pool % SYS_BLOCK_SIZE != 0) {
        bug("the pool does not start on a block"); /* pool_take counts on it */
    }
    memset(pool_taken, 0, sizeof pool_taken);
    int64_t table = host_reserve((uint64_t)SYS_OBJECT_INDEX_LIMIT * sizeof(struct object));
    int64_t queue = host_reserve((uint64_t)SYS_OBJECT_INDEX_LIMIT * QUEUE_STRIDE);
    if (table < 0 || queue < 0) {
        host_refused("mmap of the object table or its queues", table < 0 ? table : queue);
        return -1;
    }
    objects = (struct object*)(uintptr_t)table;
    queues = (uint8_t*)(uintptr_t)queue;
    if ((uint64_t)(uintptr_t)queues % room_page() != 0) {
        bug("the queues do not start on a host page"); /* queues_trim counts on it */
    }
    object_made = 0;
    object_top = 0;
    object_live = 0;
    memset(free_map, 0, sizeof free_map);
    free_low = 0;
    queues_kept = 0;
    side_bytes = 0;
    side_table_count = 0;
    reached = objects_side_table(sizeof reached[0]);
    reach_list = objects_side_table(sizeof reach_list[0]);
    return reached != NULL && reach_list != NULL ? 0 : -1;
}

void* objects_side_table(uint64_t row) {
    if (objects == NULL || object_made != 0 || row == 0 || side_table_count == SIDE_TABLES_MAX) {
        bug("a table by object index made before the object table, after its first step, or one "
            "more than SIDE_TABLES_MAX");
    }
    int64_t p = host_reserve((uint64_t)SYS_OBJECT_INDEX_LIMIT * row);
    if (p < 0) {
        host_refused("mmap of a table by object index", p);
        return NULL;
    }
    side_tables[side_table_count++] = (struct side_table){ (uint8_t*)(uintptr_t)p, row };
    side_bytes += row;
    return (void*)(uintptr_t)p;
}

/* ---- The pool's units ------------------------------------------------- */

static int unit_taken(uint64_t u) {
    return (pool_taken[u / 64] >> (u % 64) & 1) != 0;
}

/* The first run of units free units, first fit: its first unit, or -1.
 * Less than a block: a run begins at any unit. Bound: the pool's units,
 * 65,536, a word of the map at a time where every unit of it is taken. */
static int64_t pool_find(uint64_t units) {
    if (units == 0 || units >= BLOCK_UNITS) {
        bug("pool_find of no unit, or of a block or more");
    }
    uint64_t run = 0;
    for (uint64_t u = 0; u < POOL_UNITS; u++) {
        if (u % 64 == 0 && pool_taken[u / 64] == ~(uint64_t)0) {
            run = 0; /* a word of the map with no free unit: over it at once */
            u += 63;
            continue;
        }
        if (unit_taken(u)) {
            run = 0;
            continue;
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

/* What an object in the free run would add to what Bedrock has promised of
 * the host's memory: the bytes the host has no page for in the blocks of
 * the run that no object holds a unit of yet, one block or two. By the
 * block, as when a block was one huge page of the host's and the touch of
 * one byte took the whole of it: on small pages that is more than an
 * object smaller than a block takes, and it is counted once a block. A
 * block that holds an object already is promised already
 * (memory_owed), and one whose last object was cleared in place
 * (pool_give) is in memory still, until pool_trim gives it back: neither
 * adds. Bound: the run's blocks. */
static uint64_t pool_fresh(uint64_t first, uint64_t units) {
    uint64_t fresh = 0;
    for (uint64_t b = first / BLOCK_UNITS; b <= (first + units - 1) / BLOCK_UNITS; b++) {
        if (!block_held(b)) {
            fresh += room_shared_absent(pool + b * SYS_BLOCK_SIZE, SYS_BLOCK_SIZE);
        }
    }
    return fresh;
}

/* The pool's owed bytes as a sum (memory_owed), and the blocks holding an
 * object that a recount found whole: those lose no page while they hold
 * one (pool_trim gives back only a block that holds none, and bedrock/cell.h
 * says why the host takes none), so no recount asks again until the
 * block is free. And the sum of what the objects of a block or more are
 * owed (struct object, owed). */
static uint64_t pool_owed;
static uint64_t large_owed;
static uint64_t pool_whole[POOL_UNITS / BLOCK_UNITS / 64 + 1];
static bool     pool_kept;  /* a block lost its last object since pool_trim: it may hold pages */
static uint64_t pool_trims; /* the times pool_trim ran past that flag, for who read pages before */

static int block_whole(uint64_t b) {
    return (pool_whole[b / 64] >> (b % 64) & 1) != 0;
}

uint64_t memory_owed(void) {
    locked();
    return pool_owed + large_owed;
}

/* The blocks of the pool that hold no object go back to the host, which
 * gives zero pages at the next touch (LINUX_MADV_DONTNEED on private
 * anonymous memory, madvise(2)), so a free unit is zero still. Whole
 * blocks, as when a block was one huge page of the host's. Nothing
 * where no block lost its last object since the last time; else a call
 * to the host for each run of such blocks, one for a pool that holds
 * nothing. On the Mac the first call is 17 to 36 us, each further run
 * under 1 us beside one cell and 4 to 5 us beside a hundred, and a block
 * that goes back 1.0 to 1.4 us: 1.2 ms under the lock for the 1.7 GiB
 * that eight slots' objects left (docs/measurements/memory-large.md).
 * Bound: the pool's blocks, 2,048, each looked at once. */
static void pool_trim(void) {
    const uint64_t blocks = POOL_UNITS / BLOCK_UNITS;
    uint64_t       b = 0;
    if (!pool_kept) {
        return;
    }
    pool_kept = false;
    pool_trims++;
    while (b < blocks) {
        if (block_held(b)) {
            b++;
            continue;
        }
        uint64_t first = b;
        while (b < blocks && !block_held(b)) {
            b++;
        }
        uint64_t size = (b - first) * SYS_BLOCK_SIZE;
        if (task_discard(pool + first * SYS_BLOCK_SIZE, size) < 0) {
            bug("madvise of the Memory pool's blocks that hold no object failed");
        }
    }
}

static void queues_trim(void);
static void table_trim(void);

uint64_t memory_recount(void) {
    locked();
    /* First what the pool and the object table keep and no object has:
     * the count is asked where the sums say the machine has no room, and
     * the available memory is read after it (bedrock/room.c, room_has). The
     * queues before the table: a step given back holds no kept queue. */
    pool_trim();
    queues_trim();
    table_trim();
    uint64_t owed = 0;
    for (uint64_t b = 0; b < POOL_UNITS / BLOCK_UNITS; b++) { /* Bound: the pool's blocks */
        if (!block_held(b) || block_whole(b)) {
            continue;
        }
        uint64_t absent = room_shared_absent(pool + b * SYS_BLOCK_SIZE, SYS_BLOCK_SIZE);
        if (absent == 0) {
            pool_whole[b / 64] |= (uint64_t)1 << (b % 64);
        }
        owed += absent;
    }
    pool_owed = owed;
    /* Each large object's part, read for all of the object unless it was
     * found whole: 1.2 us for each 2 MiB, so 39 ms for one of 64 GiB a
     * cell has not filled, under the lock, where the sums say no. The
     * debt a cell's RAM has too (bedrock/cell.c, ram_absent). Bound: the table. */
    uint64_t large = 0;
    for (uint32_t i = 0; i < object_top; i++) {
        struct object* o = &objects[i];
        if (o->kind != SYS_OBJ_MEMORY || o->mapping == NULL || o->whole) {
            continue;
        }
        o->owed = room_shared_absent(o->host, memory_taken(memory_span(o)));
        o->whole = o->owed == 0;
        large += o->owed;
    }
    large_owed = large;
    return pool_owed + large_owed;
}

/* The units back, zero: cleared here, so that the block under them,
 * which other objects may share, keeps its pages, and keeps them for the
 * next object when none does (pool_trim says until when). Nothing maps
 * the units: a mapping goes with its capability, and none is left. */
static void pool_give(uint64_t first, uint64_t units) {
    if (units == 0 || units >= BLOCK_UNITS || first >= POOL_UNITS || units > POOL_UNITS - first) {
        bug("pool_give outside the pool, or of a block or more");
    }
    for (uint64_t k = first; k < first + units; k++) { /* Bound: less than a block's units */
        if (!unit_taken(k)) {
            bug("pool_give of a unit that was free");
        }
        pool_taken[k / 64] &= ~((uint64_t)1 << (k % 64));
    }
    /* A block that holds no object now leaves the sum with what it lacks,
     * read before the units are cleared, which touches them: the sum
     * stays no less than what is owed. */
    for (uint64_t b = first / BLOCK_UNITS; b <= (first + units - 1) / BLOCK_UNITS; b++) {
        if (block_held(b)) {
            continue; /* Bound: the run's blocks, one or two */
        }
        uint64_t absent =
            block_whole(b) ? 0 : room_shared_absent(pool + b * SYS_BLOCK_SIZE, SYS_BLOCK_SIZE);
        if (absent > pool_owed) {
            bug("the Memory pool's owed sum below a block it held");
        }
        pool_owed -= absent;
        pool_whole[b / 64] &= ~((uint64_t)1 << (b % 64));
        pool_kept = true; /* the clearing below leaves it its pages */
    }
    memset(pool + first * SYS_MAP_ALIGN, 0, units * SYS_MAP_ALIGN);
}

/* ---- Shares ----------------------------------------------------------- */

/* A count of a share's: its field, 32 bits in narrow or 64 in wide, the
 * other NULL, and what a bug's message calls it. */
struct share_field {
    uint32_t*   narrow;
    uint64_t*   wide;
    const char* name;
};

static _Noreturn void share_bug(const char* name, const char* what) {
    print_str(BEDROCK_STDERR, "bedrock: bug: a share's ");
    print_str(BEDROCK_STDERR, name);
    print_str(BEDROCK_STDERR, what);
    print_str(BEDROCK_STDERR, "\n");
    host_exit_group(2);
}

static struct share_field field32(uint32_t* count, const char* name) {
    return (struct share_field){ count, NULL, name };
}

static struct share_field field64(uint64_t* count, const char* name) {
    return (struct share_field){ NULL, count, name };
}

/* The field of share that counts what (bedrock/cap.h, struct share). */
static struct share_field share_field(struct share* share, enum share_count what) {
    if (share == NULL) {
        bug("a count changed on no share");
    }
    switch (what) {
        case SHARE_BYTES:       return field64(&share->bytes, "bytes");
        case SHARE_OBJECTS:     return field32(&share->objects, "objects");
        case SHARE_QUEUES:      return field32(&share->queues, "queues");
        case SHARE_DIRTY_HUGE:  return field32(&share->dirty[0], "huge dirty units");
        case SHARE_DIRTY_SMALL: return field32(&share->dirty[1], "small dirty units");
        case SHARE_CELLS:       return field32(&share->cells, "live cells");
        case SHARE_RAM:         return field32(&share->ram, "blocks of RAM");
        case SHARE_CAP_BYTES:   return field64(&share->cap_bytes, "table bytes");
        case SHARE_STACK_PAGES: return field64(&share->stack_pages, "stack aliases");
    }
    bug("a share's count of no kind");
}

/* What one of what weighs in share_held, in bytes: n of it are n times
 * that. objects_charge and queues_charge are linear, and fixed once any
 * share holds an object: side_bytes grows only before the table's first
 * step (objects_side_table), and a queue's pages are the host's page
 * size. The dirty units are not in share_held, and nest in no chain. */
static uint64_t share_weight(enum share_count what) {
    switch (what) {
        case SHARE_BYTES:       return 1;
        case SHARE_OBJECTS:     return objects_charge(1);
        case SHARE_QUEUES:      return queues_charge(1);
        case SHARE_DIRTY_HUGE:
        case SHARE_DIRTY_SMALL: return 0;
        case SHARE_CELLS:       return BEDROCK_CELL_RAM;
        case SHARE_RAM:         return SYS_BLOCK_SIZE;
        case SHARE_CAP_BYTES:   return 1;
        case SHARE_STACK_PAGES: return STACK_ALIAS_CHARGE;
    }
    bug("a share's count of no kind");
}

/* bytes more, or fewer, in below of first and each share above it.
 * Bound: SYS_SHARE_DEPTH_MAX shares, past which a chain is Bedrock's bug. */
static void chain_add(struct share* first, uint64_t bytes) {
    struct share* s = first;
    for (uint32_t i = 0; s != NULL; i++, s = s->parent) {
        if (i == SYS_SHARE_DEPTH_MAX || bytes > UINT64_MAX - s->below) {
            bug("a share's chain past SYS_SHARE_DEPTH_MAX, or its below past its width");
        }
        s->below += bytes;
    }
}

/* A share that holds nothing hangs from nothing (bedrock/cap.h, share_add):
 * after a count of its, or below, comes down, so that a slot no cell is
 * charged to keeps no chain for its next start to walk. */
static void share_unhang_empty(struct share* share) {
    if (share_held(share) == 0) {
        share->parent = NULL;
    }
}

/* Each share emptied on the way hangs free, the next up read first: the
 * bytes come off every share of the chain as it was. */
static void chain_sub(struct share* first, uint64_t bytes) {
    struct share* s = first;
    for (uint32_t i = 0; s != NULL; i++) {
        if (i == SYS_SHARE_DEPTH_MAX || bytes > s->below) {
            bug("a share's chain past SYS_SHARE_DEPTH_MAX, or its below below zero");
        }
        s->below -= bytes;
        struct share* next = s->parent;
        share_unhang_empty(s);
        s = next;
    }
}

/* n of what in bytes, for share's chain: 0 for a share that hangs from
 * none, which asks no weight. */
static uint64_t chain_bytes(const struct share* share, enum share_count what, uint64_t n) {
    if (share->parent == NULL || n == 0) {
        return 0;
    }
    uint64_t weight = share_weight(what);
    if (weight != 0 && n > UINT64_MAX / weight) {
        bug("a share's count past what its chain can hold");
    }
    return n * weight;
}

void share_add(struct share* share, enum share_count what, uint64_t n) {
    struct share_field f = share_field(share, what);
    if (f.narrow != NULL) {
        if (n > UINT32_MAX - *f.narrow) {
            share_bug(f.name, " past its width");
        }
        *f.narrow = (uint32_t)(*f.narrow + n);
    } else {
        if (n > UINT64_MAX - *f.wide) {
            share_bug(f.name, " past its width");
        }
        *f.wide += n;
    }
    chain_add(share->parent, chain_bytes(share, what, n));
}

void share_sub(struct share* share, enum share_count what, uint64_t n) {
    struct share_field f = share_field(share, what);
    if (f.narrow != NULL) {
        if (n > *f.narrow) {
            share_bug(f.name, " below zero");
        }
        *f.narrow = (uint32_t)(*f.narrow - n);
    } else {
        if (n > *f.wide) {
            share_bug(f.name, " below zero");
        }
        *f.wide -= n;
    }
    chain_sub(share->parent, chain_bytes(share, what, n));
    share_unhang_empty(share);
}

void share_move(struct share* from, struct share* to, enum share_count what, uint64_t n) {
    share_sub(from, what, n);
    share_add(to, what, n);
}

void share_limit_set(struct share* share, uint32_t limit) {
    if (share == NULL) {
        bug("a limit set on no share");
    }
    share->limit = limit;
}

uint32_t share_depth(const struct share* share) {
    uint32_t depth = 0;
    for (const struct share* s = share; s != NULL; s = s->parent) {
        if (depth == SYS_SHARE_DEPTH_MAX) {
            bug("a share's chain past SYS_SHARE_DEPTH_MAX");
        }
        depth++;
    }
    return depth;
}

void share_parent_set(struct share* share, struct share* parent) {
    if (share == NULL) {
        bug("a parent set on no share");
    }
    uint32_t depth = 0;
    for (const struct share* s = parent; s != NULL; s = s->parent) {
        if (s == share || depth + 1 == SYS_SHARE_DEPTH_MAX) {
            bug("a share hung under itself, or past SYS_SHARE_DEPTH_MAX");
        }
        depth++;
    }
    uint64_t held = share_held(share);
    chain_sub(share->parent, held);
    share->parent = parent;
    chain_add(parent, held);
}

uint64_t share_chain_left(const struct share* first) {
    uint64_t left = UINT64_MAX;
    uint32_t i = 0;
    for (const struct share* s = first; s != NULL; s = s->parent, i++) {
        if (i == SYS_SHARE_DEPTH_MAX) {
            bug("a share's chain past SYS_SHARE_DEPTH_MAX");
        }
        uint64_t limit = (uint64_t)cell_ram_limit(s) * SYS_BLOCK_SIZE;
        uint64_t held = share_held(s);
        uint64_t room = held < limit ? limit - held : 0;
        left = room < left ? room : left;
    }
    return left;
}

bool share_chain_fits(const struct share* first, uint64_t bytes) {
    return bytes <= share_chain_left(first);
}

/* ---- Objects ---------------------------------------------------------- */

static void share_check(uint32_t owner, const struct share* share) {
    if ((owner == OBJECT_OWNER_BEDROCK) != (share == NULL)) {
        bug("an object's owner and its share do not agree");
    }
    if (share != NULL && share->queues > share->objects) {
        bug("a share with more queues than objects");
    }
}

uint64_t objects_charge(uint32_t n) {
    return n * (sizeof(struct object) + side_bytes);
}

/* Whether share, NULL for Bedrock's own, has room for bytes more of what it
 * holds (bedrock/cap.h, share_held), under its limit and each limit up its
 * chain (share_chain_fits). It asks the machine's room nothing. */
static bool share_fits(const struct share* share, uint64_t bytes) {
    return share == NULL
        || cell_share_fits(share, (uint64_t)cell_ram_limit(share) * SYS_BLOCK_SIZE, bytes);
}

int share_room(const struct share* share, uint32_t n) {
    locked();
    if (share == NULL) {
        bug("the room of no share asked");
    }
    return share_fits(share, objects_charge(n));
}

/* A step more of the table, where the machine has room for it and an
 * index is left: its entries written zero, which is free, and its rows of
 * the tables by object index written zero, so that the host backs now all
 * of what the room was asked for. The room may count again, which trims
 * the table (table_trim): object_made is read after it. Bound: a step,
 * and SIDE_TABLES_MAX. */
static void objects_grow(void) {
    locked();
    uint64_t step = OBJECT_STEP * (sizeof(struct object) + side_bytes);
    if (object_made == SYS_OBJECT_INDEX_LIMIT || !room_has(step, ROOM_OBJECTS)) {
        return;
    }
    memset(&objects[object_made], 0, OBJECT_STEP * sizeof objects[0]);
    for (uint32_t t = 0; t < side_table_count; t++) {
        const struct side_table* side = &side_tables[t];
        memset(side->rows + object_made * side->row, 0, OBJECT_STEP * side->row);
    }
    memset(&free_map[object_made / 64], 0xff, OBJECT_STEP / 8);
    object_made += OBJECT_STEP;
}

uint32_t objects_free(void) {
    return object_made - object_live;
}

int objects_room(const struct share* share, uint32_t n) {
    if (n == 0 || n > OBJECTS_AHEAD) {
        bug("objects_room of no object, or of more than a trim keeps free");
    }
    if (!share_fits(share, objects_charge(n))) {
        return 0;
    }
    if (objects_free() < OBJECTS_AHEAD) {
        objects_grow();
    }
    /* No more than OBJECTS_AHEAD, what a trim keeps: the answer holds
     * until the objects are made. */
    return objects_free() >= n;
}

/* The lowest free entry at or past from, object_made where there is
 * none. Bound: the table's words of the map. */
static uint32_t free_from(uint32_t from) {
    uint32_t w = from / 64;
    uint64_t mask = ~UINT64_C(0) << (from % 64);
    if (w < free_low) {
        w = free_low;
        mask = ~UINT64_C(0);
    }
    for (; w < object_made / 64; w++) {
        uint64_t bits = free_map[w] & mask;
        if (bits != 0) {
            return w * 64 + (uint32_t)__builtin_ctzll(bits);
        }
        mask = ~UINT64_C(0);
    }
    return object_made;
}

uint32_t objects_made(void) {
    return object_made;
}

/* The host's pages of a queue. */
static uint64_t queue_bytes(void) {
    uint64_t page = room_page();
    return (sizeof(struct queue) + page - 1) & ~(page - 1);
}

uint64_t queues_charge(uint32_t n) {
    return n == 0 ? 0 : n * queue_bytes(); /* a share with none asks no page size */
}

static struct queue* queue_of(uint32_t index) {
    return (struct queue*)(void*)(queues + (uint64_t)index * QUEUE_STRIDE);
}

/* The queues that the two entries a Channel made now takes, the lowest
 * two free, do not have kept; the caller found room for two objects. */
static uint32_t queues_lacking(void) {
    uint32_t first = free_from(0);
    uint32_t second = free_from(first + 1);
    if (second >= object_made) {
        bug("queues_lacking without two free entries, not checked by the caller");
    }
    return (uint32_t)!objects[first].queue_made + (uint32_t)!objects[second].queue_made;
}

int channels_room(const struct share* share) {
    if (!share_fits(share, objects_charge(2) + queues_charge(2)) || !objects_room(NULL, 2)) {
        return 0;
    }
    uint32_t lacking = queues_lacking();
    if (lacking == 0) {
        return 1;
    }
    if (!room_has(lacking * queue_bytes(), ROOM_OBJECTS)) {
        return 0;
    }
    /* The room may have counted again, and the count begins by giving the
     * kept queues back (queues_trim), these two entries' among them: asked
     * again then, once, for what they lack now, nothing being left to
     * give back. */
    uint32_t now = queues_lacking();
    return now == lacking || room_has(now * queue_bytes(), ROOM_OBJECTS);
}

/* A free entry as an object of kind, zero but for it, its owner and
 * whether a queue is kept at its index, with no holder, charged to the
 * share; the caller checked the room (objects_room). It asks the room
 * nothing itself: an ask may count again (memory_recount), and a caller
 * is between its own sums and the object they are for. */
static struct object* object_new(uint32_t kind, uint32_t owner, struct share* share) {
    locked();
    share_check(owner, share);
    if (objects_free() == 0) {
        bug("object_new without room, not checked by the caller");
    }
    uint32_t i = free_from(0);
    if (i >= object_made || objects[i].kind != 0) {
        bug("the object table's map of free entries has none, or one in use");
    }
    free_map[i / 64] &= ~(UINT64_C(1) << (i % 64));
    free_low = i / 64;
    struct object* o = &objects[i];
    o->kind = kind;
    o->owner = owner;
    if (share != NULL) {
        share_add(share, SHARE_OBJECTS, 1);
        /* queue_open makes it, or finds it kept */
        share_add(share, SHARE_QUEUES, kind == SYS_OBJ_CHANNEL);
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
        uint32_t queues = o->kind == SYS_OBJ_CHANNEL;
        if (share->objects == 0 || share->queues < queues) {
            bug("a share's objects or queues below zero");
        }
        share_sub(share, SHARE_OBJECTS, 1);
        share_sub(share, SHARE_QUEUES, queues);
    }
    bool queue = o->queue_made;
    queues_kept += queue && o->kind == SYS_OBJ_CHANNEL; /* its endpoint leaves it */
    uint32_t i = (uint32_t)(o - objects);
    memset(o, 0, sizeof *o);
    o->queue_made = queue;
    free_map[i / 64] |= UINT64_C(1) << (i % 64);
    if (i / 64 < free_low) {
        free_low = i / 64;
    }
    object_live--;
}

static int64_t object_index(const struct object* o) {
    return (int64_t)(o - objects);
}

/* The queue of a new endpoint, empty. One kept at its index is the
 * endpoint's as it is, whatever its messages hold: nothing reads past a
 * queue's count or a message's size. Else it is written whole, which has
 * the host back its pages now, the room asked by the caller
 * (channels_room). */
static void queue_open(struct object* e) {
    struct queue* q = queue_of((uint32_t)object_index(e));
    if (!e->queue_made) {
        memset(q, 0, sizeof *q);
        e->queue_made = true;
        return;
    }
    if (queues_kept == 0) {
        bug("a kept queue that the count of them does not hold");
    }
    queues_kept--;
    if (q->room_slot != 0) {
        bug("a kept queue that a slot still waits for room at"); /* its SEND kept the pair */
    }
    q->head = 0;
    q->count = 0;
}

/* The kept queues go back to the host, which gives zero pages at the next
 * touch (madvise(2), MADV_DONTNEED on private anonymous memory): every
 * queue made whose entry is no endpoint, free or another kind's. Nothing
 * where there is none. Bound: the table, a call to the host for each. */
static void queues_trim(void) {
    if (queues_kept == 0) {
        return;
    }
    for (uint32_t i = 0; i < object_made; i++) {
        struct object* o = &objects[i];
        if (!o->queue_made || o->kind == SYS_OBJ_CHANNEL) {
            continue;
        }
        if (host_discard(queue_of(i), queue_bytes()) < 0) {
            bug("the host refused a kept queue's pages back");
        }
        o->queue_made = false;
        queues_kept--;
    }
    if (queues_kept != 0) {
        bug("the count of kept queues is not the table's");
    }
}

/* The host's pages of a region by object index that lie wholly past byte
 * from, to the page that holds byte to - 1, go back to the host: nothing
 * is written past to, and the region starts on a page. */
static void rows_discard(uint8_t* region, uint64_t from, uint64_t to) {
    uint64_t page = room_page();
    from = (from + page - 1) & ~(page - 1);
    to = (to + page - 1) & ~(page - 1);
    if (from < to && host_discard(region + from, to - from) < 0) {
        bug("the host refused the object table's pages back");
    }
}

/* The table's whole steps past its last object and the OBJECTS_AHEAD
 * entries after it go back to the host, with their rows of the tables by
 * object index: the entries objects_room said there is room for stay,
 * whatever the room is asked between the answer and the objects. Called
 * after queues_trim, so no entry given back has a queue. Bound: the
 * table's words of the map, and SIDE_TABLES_MAX. */
static void table_trim(void) {
    uint32_t words = object_made / 64;
    while (words > 0 && free_map[words - 1] == ~UINT64_C(0)) {
        words--;
    }
    object_top = words == 0 ? 0 : words * 64 - (uint32_t)__builtin_clzll(~free_map[words - 1]);
    uint32_t keep = (object_top + OBJECTS_AHEAD + OBJECT_STEP - 1) / OBJECT_STEP * OBJECT_STEP;
    if (keep >= object_made) {
        return;
    }
    rows_discard((uint8_t*)objects, keep * sizeof objects[0], object_made * sizeof objects[0]);
    for (uint32_t t = 0; t < side_table_count; t++) {
        const struct side_table* side = &side_tables[t];
        rows_discard(side->rows, keep * side->row, object_made * side->row);
    }
    memset(&free_map[keep / 64], 0, (object_made - keep) / 8);
    object_made = keep;
}

/* A run of units of the pool for a new object, taken, with what its
 * blocks lack of the host's pages asked of the machine's room and added
 * to the owed sum: its first unit, or -1 where the pool has no run or
 * the machine no room, with nothing taken. */
static int64_t pool_object(uint64_t units) {
    int64_t first = pool_find(units);
    if (first < 0) {
        return -1;
    }
    /* The pool's units are address space, and the host's pages come
     * when the object is touched, which Bedrock does not see: no object
     * where the machine has no room for all of it now (bedrock/room.h). */
    uint64_t fresh = pool_fresh((uint64_t)first, units);
    uint64_t trims = pool_trims;
    if (!room_has(fresh, ROOM_MEMORY)) {
        return -1;
    }
    if (pool_trims != trims) {
        /* The room counted again, and the count began by giving the
         * pool's blocks that hold no object back to the host
         * (pool_trim): this run's too, the units not being taken yet,
         * and a block of them that the host had backed in part lacks
         * more now than was read. Read again and asked for again, once: nothing
         * is left to give back, so the second asking gives nothing back. */
        trims = pool_trims;
        fresh = pool_fresh((uint64_t)first, units);
        if (!room_has(fresh, ROOM_MEMORY)) {
            return -1;
        }
        if (pool_trims != trims) {
            bug("the Memory pool gave blocks back twice while one object of it was made");
        }
    }
    pool_take((uint64_t)first, units);
    pool_owed += fresh; /* the blocks it is the first in, as they are */
    return first;
}

uint64_t object_memory_charge(const struct object* o) {
    return memory_taken(memory_span(o));
}

void object_adopt_memory(struct object* o, struct share* from, uint32_t owner, struct share* to) {
    locked();
    share_check(o->owner, from);
    share_check(owner, to);
    if (o->kind != SYS_OBJ_MEMORY || o->writers || !from || !to || !o->holds)
        bug("adoption requires private frozen startup Memory");
    if (from == to)
        return;
    uint64_t bytes = object_memory_charge(o);
    if (!from->objects || from->bytes < bytes)
        bug("startup Memory charged to a share that does not hold it");
    share_move(from, to, SHARE_OBJECTS, 1);
    share_move(from, to, SHARE_BYTES, bytes);
    o->owner = owner;
}

int64_t object_create_memory(uint64_t size, uint32_t owner, struct share* share) {
    locked();
    share_check(owner, share);
    if (size == 0 || size % SYS_PAGE_SIZE != 0 || size > SYS_MEMORY_SIZE_MAX) {
        bug("object_create_memory size not checked by the caller");
    }
    uint64_t span = (size + SYS_MAP_ALIGN - 1) & ~(SYS_MAP_ALIGN - 1);
    uint64_t taken = memory_taken(span);
    /* The slot's share of memory, which its cells' RAM and their tables
     * are charged to as well (bedrock/cap.h, share_held), for the object and
     * its entry together; then the entry. No overflow: a limit is at most
     * SYS_CELL_RAM_SIZE in blocks. */
    if (!share_fits(share, taken + objects_charge(1)) || !objects_room(NULL, 1)) {
        return SYS_E_FULL;
    }
    uint8_t* host;
    uint8_t* mapping = NULL;
    if (span >= SYS_BLOCK_SIZE) {
        /* A mapping of its own, new from the host. */
        if (!room_has(taken, ROOM_MEMORY)) {
            return SYS_E_FULL;
        }
        if (vm_extent_alloc(taken, &host, &mapping) < 0) {
            return SYS_E_FULL; /* the host has no mapping to give: nothing was made */
        }
        large_owed += taken;
    } else {
        int64_t first = pool_object(span / SYS_MAP_ALIGN);
        if (first < 0) {
            return SYS_E_FULL;
        }
        host = pool + (uint64_t)first * SYS_MAP_ALIGN;
    }
    struct object* o = object_new(SYS_OBJ_MEMORY, owner, share);
    o->size = size;
    o->host = host;
    o->mapping = mapping;
    o->owed = mapping != NULL ? taken : 0;
    o->whole = false;
    if (share != NULL) {
        share_add(share, SHARE_BYTES, taken);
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

int64_t object_create_space(uint32_t space) {
    if (!objects_room(NULL, 1)) {
        return SYS_E_FULL;
    }
    struct object* o = object_new(SYS_OBJ_SPACE, OBJECT_OWNER_BEDROCK, NULL);
    o->space = space;
    return object_index(o);
}

void share_pay(struct share* share, uint32_t n) {
    locked();
    if (share == NULL || n > UINT32_MAX - share->objects) {
        bug("a charge to no share, or more objects than a count holds");
    }
    share_add(share, SHARE_OBJECTS, n);
}

void share_repay(struct share* share, uint32_t n) {
    locked();
    if (share == NULL || share->objects - share->queues < n) {
        bug("a share's objects below zero, or below its endpoints");
    }
    share_sub(share, SHARE_OBJECTS, n);
}

void cap_charge(struct share* share, struct cap* k) {
    if (k->generation == 0 || k->charged || objects[k->object].kind != SYS_OBJ_SPACE) {
        bug("a charge for a free slot, one charged already, or one that is not a Space");
    }
    share_pay(share, 1);
    k->charged = true;
}

void cap_uncharge(struct share* share, struct cap* k) {
    if (k->charged) {
        share_repay(share, 1);
        k->charged = false;
    }
}

/* One of Bedrock's own singletons: the Display, the Input, the Instance. */
static int64_t object_create_own(uint32_t kind) {
    if (!objects_room(NULL, 1)) {
        return SYS_E_FULL;
    }
    return object_index(object_new(kind, OBJECT_OWNER_BEDROCK, NULL));
}

int64_t object_create_display(void) {
    return object_create_own(SYS_OBJ_DISPLAY);
}

int64_t object_create_clipboard(void) {
    return object_create_own(SYS_OBJ_CLIPBOARD);
}

int64_t object_create_instance(void) {
    return object_create_own(SYS_OBJ_INSTANCE);
}

int64_t object_create_input(void) {
    return object_create_own(SYS_OBJ_INPUT);
}

int64_t object_create_cell(
    uint32_t cell, uint64_t incarnation, uint32_t owner, struct share* share) {
    if (!objects_room(share, 1)) {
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
    if (objects_free() < 2) {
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
    queue_open(e0);
    queue_open(e1);
    *endpoint0 = (uint32_t)object_index(e0);
    *endpoint1 = (uint32_t)object_index(e1);
}

void objects_report(void) {
    uint64_t units = 0;
    for (uint64_t u = 0; u < POOL_UNITS; u++) { /* Bound: the pool's units */
        units += (uint64_t)unit_taken(u);
    }
    uint64_t large = 0;
    for (uint32_t i = 0; i < object_top; i++) { /* Bound: the table */
        if (objects[i].kind == SYS_OBJ_MEMORY && objects[i].mapping != NULL) {
            large += memory_taken(memory_span(&objects[i]));
        }
    }
    print_str(BEDROCK_STDERR, "bedrock: objects: ");
    print_u64(BEDROCK_STDERR, object_live);
    print_str(BEDROCK_STDERR, " in use of ");
    print_u64(BEDROCK_STDERR, object_made);
    print_str(BEDROCK_STDERR, " made, ");
    print_u64(BEDROCK_STDERR, units * (SYS_MAP_ALIGN / 1024));
    print_str(BEDROCK_STDERR, " KiB of the Memory pool and ");
    print_u64(BEDROCK_STDERR, large / 1024);
    print_str(BEDROCK_STDERR, " KiB in Memory objects of a block or more\n");
}

struct object* object_at(uint32_t index) {
    if (index >= object_made || objects[index].kind == 0) {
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
        uint64_t taken = memory_taken(span);
        if (o->mapping != NULL) {
            /* Its part off the sum, as kept, and its mapping back to the
             * host, pages and addresses, once this hold of the lock ends
             * (bedrock_unmap_later): nothing is read, and nothing of the
             * object is left to clear. */
            if (o->owed > large_owed) {
                bug("the large objects' owed sum below an object's part");
            }
            large_owed -= o->owed;
            bedrock_unmap_later(o->mapping, taken);
        } else {
            pool_give((uint64_t)(o->host - pool) / SYS_MAP_ALIGN, span / SYS_MAP_ALIGN);
        }
        if (share != NULL) {
            if (share->bytes < taken) {
                bug("a share's bytes below zero");
            }
            share_sub(share, SHARE_BYTES, taken);
        }
    }
    entry_free(o, share);
}

int endpoint_unheld(uint32_t index) {
    locked();
    if (index >= object_made) {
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
    if (queue_of(endpoint)->count != 0 || queue_of(e->peer)->count != 0) {
        bug("a Channel freed with a message queued"); /* each was discarded with its receivers */
    }
    entry_free(p, share);
    entry_free(e, share);
    return 1;
}

/* The objects bound to each blob table: a list for a Memory, named by the
 * Memory's bound field, for as long as the Memory lives. A list with no
 * object is free. Its objects are one each of the payer's share once a
 * share takes the table (object_bound_adopt), and of none while its
 * binder writes it, when Bedrock lends the room for them (object_bind). */
static struct {
    uint32_t count;
    uint32_t payer; /* the slot that pays for the objects, OBJECT_OWNER_BEDROCK for none yet */
    uint32_t object[SYS_ASSET_OBJECTS_MAX];
} bound_lists[SYS_ASSET_TABLES_MAX];

/* The objects bound to tables no share pays for yet. Bound:
 * SYS_ASSET_TABLES_MAX lists. */
static uint32_t bound_lent(void) {
    uint32_t lent = 0;
    for (uint32_t i = 0; i < SYS_ASSET_TABLES_MAX; i++) {
        if (bound_lists[i].count != 0 && bound_lists[i].payer == OBJECT_OWNER_BEDROCK) {
            lent += bound_lists[i].count;
        }
    }
    return lent;
}

int64_t object_bind(uint32_t memory, const uint32_t* objects, uint32_t count) {
    locked();
    struct object* o = object_at(memory);
    if (o->kind != SYS_OBJ_MEMORY || count == 0 || count > SYS_ASSET_OBJECTS_MAX) {
        bug("object_bind of no Memory or of no list");
    }
    uint32_t list = o->bound;
    if (list != 0
        && (list > SYS_ASSET_TABLES_MAX || bound_lists[list - 1].count == 0
            || bound_lists[list - 1].payer != OBJECT_OWNER_BEDROCK))
    {
        bug("object_bind to a Memory whose list is not live, or is paid for");
    }
    for (uint32_t i = 0; list == 0 && i < SYS_ASSET_TABLES_MAX; i++) {
        if (bound_lists[i].count == 0) {
            list = i + 1;
        }
    }
    if (list == 0) {
        return SYS_E_FULL;
    }
    uint32_t had = bound_lists[list - 1].count; /* 0 for a free list */
    if (count > SYS_ASSET_OBJECTS_MAX - had) {
        return SYS_E_INVALID;
    }
    if (count > SYS_ASSET_OBJECTS_MAX - bound_lent()) {
        return SYS_E_FULL; /* Bedrock lends room for one table's objects at a time */
    }
    bound_lists[list - 1].payer = OBJECT_OWNER_BEDROCK;
    for (uint32_t j = 0; j < count; j++) { /* Bound: SYS_ASSET_OBJECTS_MAX */
        bound_lists[list - 1].object[had + j] = objects[j];
        object_hold(objects[j], bound_rights(objects[j]));
    }
    bound_lists[list - 1].count = had + count;
    o->bound = list;
    return 0;
}

int64_t object_bound(uint32_t memory, uint64_t index) {
    locked();
    const struct object* o = object_at(memory);
    if (o->kind != SYS_OBJ_MEMORY || o->bound == 0 || index >= bound_lists[o->bound - 1].count) {
        return SYS_E_INVALID;
    }
    return bound_lists[o->bound - 1].object[index];
}

uint32_t object_bound_count(uint32_t memory, uint32_t* payer) {
    locked();
    const struct object* o = object_at(memory);
    *payer = OBJECT_OWNER_BEDROCK;
    if (o->kind != SYS_OBJ_MEMORY || o->bound == 0) {
        return 0;
    }
    *payer = bound_lists[o->bound - 1].payer;
    return bound_lists[o->bound - 1].count;
}

void object_bound_adopt(uint32_t memory, struct share* from, uint32_t owner, struct share* to) {
    locked();
    share_check(owner, to);
    const struct object* o = object_at(memory);
    if (o->kind != SYS_OBJ_MEMORY || o->bound == 0 || o->writers || to == NULL) {
        bug("object_bound_adopt of no frozen table's list");
    }
    uint32_t list = o->bound - 1;
    share_check(bound_lists[list].payer, from);
    if (from == to) {
        return;
    }
    uint32_t count = bound_lists[list].count;
    if (from != NULL) {
        share_repay(from, count);
    }
    share_pay(to, count);
    bound_lists[list].payer = owner;
}

uint32_t object_unbind(uint32_t bound, uint32_t* objects, uint32_t* payer) {
    locked();
    if (bound == 0 || bound > SYS_ASSET_TABLES_MAX || bound_lists[bound - 1].count == 0) {
        bug("object_unbind of no list");
    }
    uint32_t count = bound_lists[bound - 1].count;
    memcpy(objects, bound_lists[bound - 1].object, count * sizeof objects[0]);
    *payer = bound_lists[bound - 1].payer;
    bound_lists[bound - 1].count = 0;
    bound_lists[bound - 1].payer = OBJECT_OWNER_BEDROCK;
    return count;
}

struct queue* object_queue(uint32_t index) {
    if (index >= object_made || objects[index].kind != SYS_OBJ_CHANNEL) {
        bug("object_queue of something that is not an endpoint");
    }
    return queue_of(index);
}

void object_hold(uint32_t object, uint32_t rights) {
    locked();
    struct object* o = object_at(object);
    if (rights == 0 || o->holds == UINT32_MAX) {
        bug("a capability with no rights, or more capabilities than a count holds");
    }
    o->holds++;
    if (o->kind == SYS_OBJ_SPACE && (rights & SYS_RIGHT_SNAPSHOT))
        o->snapshot_holds++;
    if ((o->kind == SYS_OBJ_SPACE || o->kind == SYS_OBJ_MEMORY) && (rights & SYS_RIGHT_WRITE) != 0)
    {
        o->writers++; /* at most holds, which did not pass UINT32_MAX */
    }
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
    if (o->kind == SYS_OBJ_SPACE && (rights & SYS_RIGHT_SNAPSHOT)) {
        if (!o->snapshot_holds)
            bug("a space's snapshot holders below zero");
        o->snapshot_holds--;
    }
    if ((o->kind == SYS_OBJ_SPACE || o->kind == SYS_OBJ_MEMORY) && (rights & SYS_RIGHT_WRITE) != 0)
    {
        if (o->writers == 0) {
            bug("object capabilities with WRITE below zero");
        }
        o->writers--;
    }
    if (o->writers > o->holds) {
        bug("more capabilities with WRITE than capabilities");
    }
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

/* ---- The records of the cells that hold RECV (bedrock/cap.h, struct receiver) */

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
    k->scoped_pull = false;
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
        /* A counted runtime owns its pulls by handle. An unopened alias
         * has no reader yet and must not consume a later send in its place. */
        if (k->scoped_pull)
            r->credit = 0;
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
 * (host_discard). */
static void pages_give_back(void* array, uint64_t keep, uint64_t used) {
    uint64_t page = room_page();
    uint64_t from = (keep + page - 1) & ~(page - 1);
    uint64_t to = (used + page - 1) & ~(page - 1);
    if (to > from && host_discard((uint8_t*)array + from, to - from) < 0) {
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

static uint32_t reach_count;

static void reach_root(uint32_t object, uint32_t rights) {
    if (object_at(object)->kind != SYS_OBJ_CHANNEL || (rights & SYS_RIGHT_RECV) == 0
        || reached[object])
    {
        return;
    }
    if (reach_count == object_top) {
        bug("more endpoints reached than there are objects");
    }
    reached[object] = 1;
    reach_list[reach_count++] = object;
}

/* Every endpoint a cell's table holds RECV on is a root: one whose list has
 * a record that holds a slot, a record counting its cell's slots with RECV
 * on the endpoint (bedrock/cap.h, struct receiver; endpoint_check). What the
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
        if (o->dormant_receivers != 0) {
            reach_root(e, SYS_RIGHT_RECV);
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
    memset(reached, 0, object_top * sizeof reached[0]);
    reach_count = 0;
    reach_tables();
    /* Bound: an endpoint is listed once, so the table's turns, each
     * over a queue of SYS_CHANNEL_DEPTH messages of SYS_MSG_CAPS. */
    for (uint32_t at = 0; at < reach_count; at++) {
        const struct queue* q = queue_of(reach_list[at]);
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
    if (index >= object_made) {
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
    m->size = (uint32_t)size;        /* at most SYS_MSG_MAX, checked above */
    m->payer = OBJECT_OWNER_BEDROCK; /* a cell's send names its own (op_msg_send) */
    m->ncaps = ncaps;
    m->pending = 0;
    for (uint32_t i = 0; i < ncaps; i++) { /* Bound: SYS_MSG_CAPS */
        m->caps[i] = caps[i];
    }
    m->sender = sender;
    m->sender_incarnation = sender_incarnation;
    m->sender_handle = sender_handle;
    m->then_pull = 0;
    m->then_object = 0;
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
