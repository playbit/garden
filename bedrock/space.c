/* bedrock/space.c: see bedrock/space.h. Everything read from a cell is untrusted. */
#include "bedrock/space.h"

#include "bedrock/boot.h"
#include "bedrock/cap.h"
#include "bedrock/cell.h"
#include "bedrock/mem.h"
#include "bedrock/print.h"
#include "bedrock/room.h"
#include "bedrock/sha256.h"
#include "bedrock/store.h"
#include "bedrock/bedrock.h"

/* Two kinds of unit (docs/revisions.md 3, "The pool"): block 0 of every
 * space, and its shadows and old revisions, in a small unit, which holds
 * the pages its block holds and no more; every later block in a huge
 * unit, 2 MiB whole, which keeps its pages when it is freed. The names
 * are from when the host backed a huge unit with one huge page
 * (docs/measurements/pool-small-block-zero.md); the host's pages are
 * small in both kinds now (linux/garden.config). The huge units are
 * units_huge, half of what the machine holds at startup and never fewer
 * than the least pool cell/sys.h names, SYS_BLOCK_POOL_LEAST
 * (space_init). The small ones are 512 whatever the machine, as many as
 * the least pool's huge units, so that as many spaces can be mapped as
 * when every block 0 took a huge unit, and no more: a page a cell writes
 * into a small unit's zeros later is backed at the fault and asked of no
 * one (bedrock/room.h), up to 2 MiB a unit, 1 GiB over the 512. Their cost is
 * their level-1 nodes, 20 KiB each, 10 MiB that the host backs as they
 * are used (a small unit's node in its sparse form, a page, and more of
 * them, is a step of its own: docs/store_plan.md 7). */
#define UNITS_LEAST (SYS_BLOCK_POOL_LEAST / SYS_BLOCK_SIZE) /* the huge units, 512 at least */
#define UNITS_SMALL 512
#define NONE        UINT32_MAX
#define PAGE_WORDS  (STORE_PAGES / 64) /* a bit per page of a block */
/* A space's dirty units and backed blocks staged for discard must fit one
 * COMMIT. Discards take no dirty-memory charge, so one slot can reach
 * this transaction bound. A commit naming more blocks across several
 * spaces returns SYS_E_FULL and keeps the working changes. */
#define SPACE_DIRTY_MAX OSTORE_TX_BLOCKS_MAX

/* One block's pages, from a window's first access to the block until no
 * window maps it, or it is evicted, and while it holds dirt. A block's
 * unit is where live windows map it; its shadow holds the committed
 * content once the two part, which the commit diffs against and snapshot
 * windows map; an old revision is a detached shadow or a block's
 * own unit kept for snapshot readers across a discard (docs/snapshots.md 2). */
struct unit {
    uint32_t space;     /* the store's index; NONE when the unit is free */
    uint32_t index;     /* the block in that space */
    uint32_t maps;      /* windows onto it, over every cell */
    uint32_t writers;   /* of those, live windows of a capability with WRITE */
    uint32_t snaps;     /* of those, snapshot windows */
    uint32_t dirt;      /* 1 once a cell stored through a window, until a commit writes it or
                           the space's last capability goes (space_discard), or its last
                           but the replicator's (space_cap_gone) */
    uint32_t charged;   /* while dirt: the slot whose share the unit is charged to, the
                           storing cell's (cell_share); NONE while clean */
    uint32_t snapshot;  /* 1: an old revision, never found for a mapping, never dirty,
                           freed with its last window (docs/kvr.md 2) */
    uint32_t shadow;    /* the unit holding this one's committed content, taken while it
                           was clean (docs/revisions.md 3); NONE when none */
    uint32_t shadow_of; /* for a shadow: the unit it shadows, never found for a mapping,
                           never written; NONE for every other unit */
    uint32_t list;      /* the list it is on, LIST_* below; LIST_NONE free or an old revision */
    uint32_t older;     /* its neighbours there, the one that joined it before this one */
    uint32_t newer;     /* and the one after; NONE at either end */
    uint32_t dirty_at;  /* while dirt: its place in dirty_units; NONE while clean */
    uint32_t left;      /* idle_count + 1 as it was when a window of a busy cell left the
                           unit with its grant still in that cell's VM, which may map
                           the unit's pages until every VM has been idle once more
                           (unit_left, unit_release); 0 for never */
};

/* The lists a unit in use is on, each in the order its units joined it,
 * the oldest first. A kind's blocks: the units found for a mapping, each
 * joined when it was taken for its block, so the order units are taken
 * in, which evictions go in (unit_victim); a shadow that becomes its
 * block's unit joins as the newest (unit_idle). A kind's shadows: those a
 * load that finds no free unit takes first when no window maps them
 * (unit_disposable). An old revision is on neither, and a free unit. */
#define LIST_NONE    0
#define LIST_BLOCKS  1
#define LIST_SHADOWS 2
struct list {
    uint32_t oldest;
    uint32_t newest;
    uint32_t length;
};

/* The pool's tables, the size of the pool, mapped at startup
 * (tables_init): no static array, since Bedrock's static data is memory cells
 * cannot have, the largest pool's for every machine (bedrock/room.h,
 * room_own). Each unit's record; the table that finds a block's unit by
 * its space and index, open addressing with linear probing over 1 <<
 * table_bits entries, at least twice the units so that it is at most half
 * full, each a unit's number or NONE; a bit for each free unit, so that
 * the lowest is found by the word (unit_lowest); and the dirty units, in
 * no order, which a COMMIT looks through for the blocks it writes and the
 * last capability's discard for those it drops, where both walked every
 * unit. 60 bytes and a few a unit, promised whole. And each unit's level-1
 * node, its pages' hashes and places, 20 KiB a unit, in a mapping of its
 * own on the host's small pages: a node is written where its unit is
 * taken, and the room is asked for its pages then, as for the unit's
 * (unit_room), so that the nodes of units never used cost nothing and a
 * recount of Bedrock's own reads none of them. */
static uint32_t units_huge; /* the huge units, then the small: their numbers */
/* A sparse grant may allocate its entire shmem range, even on reads.
 * Reserve the absent bytes once per live unit; mincore releases the
 * reservation as those pages actually become resident. */
static uint32_t             small_owed[UNITS_SMALL];
static uint64_t             pool_owed;
static uint32_t             units_all; /* units_huge + UNITS_SMALL */
static struct unit*         units;
static struct ostore_block* nodes;
static uint32_t*            table;
static uint32_t             table_bits;
static uint64_t*            free_map;
static uint32_t*            dirty_units;
static uint32_t             dirty_count;
static struct list          blocks_list[2];  /* by kind: huge, small */
static struct list          shadows_list[2]; /* likewise */
/* At most one Space capability object names a store record. Its working
 * zero blocks need one bit each and no pool unit. Cleared on last hold. */
#define DISCARD_WORDS (SYS_SPACE_BLOCKS_MAX / 64)
static uint64_t (
    *discards)[DISCARD_WORDS]; /* by object index (bedrock/cap.h, objects_side_table) */

static bool marked(const uint64_t* bits, uint32_t index) {
    return index < SYS_SPACE_BLOCKS_MAX && (bits[index / 64] >> (index % 64)) & 1;
}

static bool block_discarded(uint32_t space, uint32_t index) {
    return store_space_state(space)->discarded
        && marked(discards[store_space_state(space)->object], index);
}

static void discard_forget(uint32_t space, uint32_t index) {
    if (!block_discarded(space, index))
        bedrock_die("bug: unlisted block discard");
    discards[store_space_state(space)->object][index / 64] &= ~(SYS_U64(1) << (index % 64));
    store_space_state(space)->discarded--;
}

static uint8_t*            pool_huge;  /* the huge units, from a block boundary */
static uint8_t*            pool_small; /* the small units, likewise */
static struct ostore_block ram_node;   /* the RAM snapshot's blocks', in turn */
/* Verify a small block here before copying its nonzero pages into its
 * admitted unit. The RAM snapshot also uses this buffer. */
static uint8_t staged[SYS_BLOCK_SIZE];

_Static_assert(
    UNITS_LEAST % 64 == 0 && UNITS_SMALL % 64 == 0, "the free map's kinds are whole words");

/* What the windows' first accesses did (docs/project.md 10), and what the
 * slots held dirty, for the lines at the end of a run. */
static struct {
    uint64_t fills;         /* first accesses, each a block given to a window */
    uint64_t loads;         /* blocks put into a unit, read or zero, for a fill or a snapshot */
    uint64_t fill_ns;       /* the time of the fills under the lock, together */
    uint64_t fill_most;     /* and of the longest */
    uint64_t evictions;     /* clean units taken from their windows for another block */
    uint32_t dirty_most[2]; /* the most units of each kind, huge and small, one slot's cells
                               held dirty at once (cell/sys.h, SYS_DIRTY_SHARE) */
    uint64_t discards;      /* dirty units whose writes went with their space's last capability */
    uint64_t watched;       /* and with only snapshot readers or the replicator left */
    uint64_t settled;       /* windows whose grant waited for their cell's VM, busy in a
                               call the lock was given up for (window_update) */
    uint64_t cleared;       /* small units freed while a busy VM may still map them: cleared
                               in place, their pages not given back (unit_release) */
} fills;

/* The cells whose VM is busy in a call to the host that Bedrock's lock was
 * given up for (bedrock/cell.h, vm_busy; space_vm_busy): while there is one,
 * no page that its VM may still map is taken from under it (unit_release).
 * And the times that count came back to none: at each, every grant a
 * busy cell's window left behind has been settled, so what a unit's left
 * says of an earlier time no longer holds. It may go round: an old mark
 * that reads as this time's has a unit cleared in place for nothing. */
static uint32_t vms_busy;
static uint32_t idle_count;

/* Every entry here runs under Bedrock's lock (docs/m3.md 1): the units and the
 * windows are every cell's. */
static void locked(void) {
    if (!bedrock_locked()) {
        bedrock_die("bug: space state touched without the lock");
    }
}

/* Whether unit u is a small unit, and whether block index takes one. */
static int unit_small(uint32_t u) {
    return u >= units_huge;
}

static uint8_t* unit_pages(uint32_t u) {
    return unit_small(u)
             ? pool_small + (uint64_t)(u - units_huge) * SYS_BLOCK_SIZE
             : pool_huge + (uint64_t)u * SYS_BLOCK_SIZE;
}

#ifdef BEDROCK_RING_TEST
const uint8_t* space_window_pages(const struct window* win) {
    if (win->unit >= units_all)
        return NULL;
    const struct unit* u = &units[win->unit];
    if (!u->maps || u->space != win->space || u->index != win->index)
        return NULL;
    if (win->flags & WINDOW_SNAPSHOT) {
        if (!u->snaps || u->dirt || u->writers || u->shadow != NONE)
            return NULL;
    } else if (u->snapshot || u->shadow_of != NONE || ((win->flags & WINDOW_OPEN) && !u->dirt)) {
        return NULL;
    }
    return unit_pages(win->unit);
}
#endif

/* The units of a kind: the first, and one past the last. */
static uint32_t kind_first(int small) {
    return small ? units_huge : 0;
}

static uint32_t kind_end(int small) {
    return small ? units_all : units_huge;
}

static int block_small(uint32_t index) {
    return index == 0;
}

/* count units of address space from a block boundary: one block more is
 * mapped, so that the units can start on one. A mapping of its own for
 * each kind, since the kernel refuses one mapping larger than the
 * machine's memory (mm/util.c, __vm_enough_memory, OVERCOMMIT_GUESS), and
 * the two kinds together are 2 GiB. */
static uint8_t* pool_map(uint64_t count) {
    uint8_t* host;
    if (vm_alloc_host(count * SYS_BLOCK_SIZE, &host) < 0) {
        bedrock_die("cannot map the block pool");
    }
    return host;
}

static uint64_t align_up(uint64_t n, uint64_t to) {
    return (n + to - 1) & ~(to - 1);
}

/* The pool's tables mapped, for units_all units, every unit free and on
 * no list: the records, the table, the free map and the dirty units in one
 * mapping, promised whole (bedrock/room.h); the nodes in another, promised by
 * the unit (unit_room). */
static void tables_init(void) {
    table_bits = 1;
    while ((SYS_U64(1) << table_bits) < 2 * (uint64_t)units_all) { /* Bound: 31 doublings */
        table_bits++;
    }
    if (table_bits > 30 || units_all % 64 != 0 || units_huge % 64 != 0) {
        bedrock_die(
            "bug: the block pool's units are past the table, or not whole words of a bitmap");
    }
    uint64_t entries = SYS_U64(1) << table_bits;
    uint64_t at_table = align_up((uint64_t)units_all * sizeof(struct unit), 64);
    uint64_t at_free = align_up(at_table + entries * sizeof(uint32_t), 64);
    uint64_t at_dirty = align_up(at_free + (uint64_t)units_all / 64 * sizeof(uint64_t), 64);
    uint64_t size = align_up(at_dirty + (uint64_t)units_all * sizeof(uint32_t), room_page());
    uint64_t nodes_size = align_up((uint64_t)units_all * sizeof(struct ostore_block), room_page());
    uint8_t* base = host_map_zero(size);
    nodes = (struct ostore_block*)(void*)host_map_zero(nodes_size);
    if (base == NULL || nodes == NULL) {
        bedrock_die("cannot map the block pool's tables");
    }
    units = (struct unit*)(void*)base;
    table = (uint32_t*)(void*)(base + at_table);
    free_map = (uint64_t*)(void*)(base + at_free);
    dirty_units = (uint32_t*)(void*)(base + at_dirty);
    room_own(base, size, false);
    for (uint32_t u = 0; u < units_all; u++) { /* Bound: the units */
        units[u].space = NONE;
        units[u].shadow = NONE;
        units[u].shadow_of = NONE;
        units[u].older = NONE;
        units[u].newer = NONE;
        units[u].dirty_at = NONE;
    }
    memset(table, 0xff, entries * sizeof(uint32_t)); /* NONE */
    memset(free_map, 0xff, (uint64_t)units_all / 64 * sizeof(uint64_t));
    for (uint32_t k = 0; k < 2; k++) {
        blocks_list[k] = (struct list){ NONE, NONE, 0 };
        shadows_list[k] = (struct list){ NONE, NONE, 0 };
    }
}

void space_init(void) {
    /* The pool is aligned to 2 MiB, the size of one window.
     *
     * The huge units are half of what the machine holds now, before any
     * cell and before the pool's tables, as init gives a start that names
     * no share a half of it (apps/init.c, START_SHARE_PART), in whole words of the free map
     * and never fewer than the least pool's: 512 on a machine of
     * 2,048 MiB, which holds about 1,780 MiB then, 1,920 on 8,192 MiB,
     * and about 32,700 on one of 128 GiB. Fixed for the run, and given
     * to blocks whether cells want
     * the memory or not: a clean block read once stays until a load
     * evicts it, and a start, a unit of RAM or an object that finds no
     * room does not evict it, since an eviction deletes grants under
     * Bedrock's lock; a free huge unit keeps its pages, so the pool holds what
     * it held at its fullest (docs/project.md 10). */
    discards = objects_side_table(sizeof discards[0]);
    if (discards == NULL) {
        bedrock_die("the host refused the spaces' table of discards");
    }
    uint64_t half = room_now() / 2 / SYS_BLOCK_SIZE / 64 * 64;
    units_huge = half > UNITS_LEAST ? (uint32_t)half : UNITS_LEAST;
    units_all = units_huge + UNITS_SMALL;
    tables_init();
    pool_huge = pool_map(units_huge);
    pool_small = pool_map(UNITS_SMALL);
}

_Static_assert(NONE == UINT32_MAX, "a free window's space and unit are what bedrock/space.h says");
_Static_assert(SYS_CAP_SLOTS <= UINT16_MAX + 1, "a window's cap holds a slot index");

void space_windows_empty(struct window* windows) {
    memset(windows, 0, SYS_SPACE_WINDOWS * sizeof *windows);
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) { /* Bound: a slot's windows */
        windows[w].space = NONE;
        windows[w].unit = NONE;
    }
}

/* ---- Units ------------------------------------------------------------ */

/* The table's entry where a probe for the block begins: the key's
 * Fibonacci hash, the top table_bits bits of its product with 2^64 over
 * the golden ratio, which spreads a space's neighbouring blocks apart
 * (Knuth, TAOCP vol. 3, 6.4). */
static uint32_t table_home(uint32_t space, uint32_t index) {
    uint64_t key = (uint64_t)space << 32 | index;
    return (uint32_t)((key * SYS_U64(0x9E3779B97F4A7C15)) >> (64 - table_bits));
}

/* The block's unit, found by the table, or NONE: the unit live windows
 * map, never a shadow or an old revision. */
static uint32_t unit_find(uint32_t space, uint32_t index) {
    uint32_t mask = (UINT32_C(1) << table_bits) - 1;
    uint32_t i = table_home(space, index);
    for (uint32_t probe = 0; probe <= mask; probe++) { /* Bound: the table, at most half full */
        uint32_t u = table[i];
        if (u == NONE) {
            return NONE;
        }
        if (units[u].space == space && units[u].index == index) {
            return u;
        }
        i = (i + 1) & mask;
    }
    bedrock_die("bug: the block pool's table has no empty entry");
}

/* Unit u, set for its block, in the table: none of the block's before. */
static void table_put(uint32_t u) {
    uint32_t mask = (UINT32_C(1) << table_bits) - 1;
    uint32_t i = table_home(units[u].space, units[u].index);
    for (uint32_t probe = 0; probe <= mask; probe++) { /* Bound: the table, at most half full */
        uint32_t v = table[i];
        if (v == NONE) {
            table[i] = u;
            return;
        }
        if (units[v].space == units[u].space && units[v].index == units[u].index) {
            bedrock_die("bug: a block given a second unit");
        }
        i = (i + 1) & mask;
    }
    bedrock_die("bug: the block pool's table has no empty entry");
}

/* Unit u out of the table, its space and index as they were put. The
 * entries after it, up to an empty one, each moved into the hole when its
 * home is not between the hole and itself, so that every entry stays
 * where a probe from its home finds it before an empty one (Knuth, TAOCP
 * vol. 3, 6.4, algorithm R). */
static void table_remove(uint32_t u) {
    uint32_t mask = (UINT32_C(1) << table_bits) - 1;
    uint32_t hole = table_home(units[u].space, units[u].index);
    for (uint32_t probe = 0; table[hole] != u; probe++) { /* Bound: the table */
        if (table[hole] == NONE || probe == mask) {
            bedrock_die("bug: a block's unit not in the block pool's table");
        }
        hole = (hole + 1) & mask;
    }
    uint32_t j = hole;
    for (uint32_t step = 0; step < mask; step++) { /* Bound: the table, at most half full */
        j = (j + 1) & mask;
        uint32_t v = table[j];
        if (v == NONE) {
            break;
        }
        uint32_t home = table_home(units[v].space, units[v].index);
        int      stays = hole <= j ? home > hole && home <= j : home > hole || home <= j;
        if (!stays) {
            table[hole] = v;
            hole = j;
        }
    }
    table[hole] = NONE;
}

static struct list* list_of(uint32_t u, uint32_t list) {
    switch (list) {
        case LIST_BLOCKS:  return &blocks_list[unit_small(u)];
        case LIST_SHADOWS: return &shadows_list[unit_small(u)];
        default:           bedrock_die("bug: a unit's list is none of the pool's");
    }
}

/* Unit u, on no list, the newest of the list of its kind. */
static void list_add(uint32_t u, uint32_t list) {
    if (units[u].list != LIST_NONE) {
        bedrock_die("bug: a unit put on a second list");
    }
    struct list* l = list_of(u, list);
    units[u].list = list;
    units[u].older = l->newest;
    units[u].newer = NONE;
    if (l->newest != NONE) {
        units[l->newest].newer = u;
    } else {
        l->oldest = u;
    }
    l->newest = u;
    l->length++;
}

/* Unit u off the list it is on, if any. */
static void list_remove(uint32_t u) {
    if (units[u].list == LIST_NONE) {
        return;
    }
    struct list* l = list_of(u, units[u].list);
    uint32_t     older = units[u].older;
    uint32_t     newer = units[u].newer;
    if (older != NONE) {
        units[older].newer = newer;
    } else {
        l->oldest = newer;
    }
    if (newer != NONE) {
        units[newer].older = older;
    } else {
        l->newest = older;
    }
    if (l->length == 0) {
        bedrock_die("bug: a list of the block pool shorter than its units");
    }
    l->length--;
    units[u].list = LIST_NONE;
    units[u].older = NONE;
    units[u].newer = NONE;
}

/* Unit u, just set (unit_set) or a shadow no longer, its block's unit:
 * found by its space and index, and the newest of its kind's blocks. */
static void unit_block(uint32_t u) {
    if (units[u].shadow_of != NONE || units[u].snapshot) {
        bedrock_die("bug: a shadow or an old revision made its block's unit");
    }
    table_put(u);
    list_add(u, LIST_BLOCKS);
}

/* Unit u is free: its space NONE, off its list and the table, its bit set
 * in the free map, and a small unit's pages given back to the host, so
 * that a free small unit holds none of the machine's and reads as zero
 * after punching the backing file. A huge unit stays resident and its
 * next owner overwrites it. A task in a deferred revoke may temporarily
 * retain a grant. Keep its unit out of circulation until the revoke
 * completes (unit_left, unit_marked). */
static void unit_pages_held(uint32_t u, uint64_t pages[PAGE_WORDS]);

/* Window win of c is about to leave unit u, by a detach or a split. */
static void unit_left(const struct cell* c, const struct window* win, uint32_t u) {
    /* wait4 has retired every grant once cell_finish clears vm_made. */
    if (c->vm_made && c->vm_busy && (win->flags & WINDOW_SLOT) != 0) {
        units[u].left = idle_count + 1;
    }
}

/* Whether a busy VM may map u's pages still, through a grant a window
 * left behind. */
static int unit_marked(uint32_t u) {
    return vms_busy != 0 && units[u].left == idle_count + 1;
}

static void unit_release(uint32_t u) {
    if (units[u].maps != 0 || units[u].space == NONE || units[u].dirty_at != NONE) {
        bedrock_die("bug: a unit freed while a window maps it, free, or dirty");
    }
    if (units[u].list == LIST_BLOCKS) {
        table_remove(u);
    }
    list_remove(u);
    if (store_space_state(units[u].space)->units == 0) {
        bedrock_die("bug: a space's units below zero");
    }
    store_space_state(units[u].space)->units--;
    units[u].space = NONE;
    free_map[u / 64] |= SYS_U64(1) << (u % 64);
    if (!unit_small(u)) {
        return;
    }
    uint32_t k = u - units_huge;
    if (small_owed[k] > pool_owed) {
        bedrock_die("a sparse unit released more memory than promised");
    }
    pool_owed -= small_owed[k];
    small_owed[k] = 0;
    if (!unit_marked(u)) {
        if (task_discard(unit_pages(u), SYS_BLOCK_SIZE) < 0) {
            bedrock_die("cannot give a small unit's pages back to the host");
        }
        return;
    }
    uint64_t held[PAGE_WORDS];
    unit_pages_held(u, held);
    for (uint32_t i = 0; i < STORE_PAGES; i++) { /* Bound: a block's pages */
        if ((held[i / 64] >> (i % 64) & 1) != 0) {
            memset(unit_pages(u) + (uint64_t)i * SYS_PAGE_SIZE, 0, SYS_PAGE_SIZE);
        }
    }
    fills.cleared++;
}

uint64_t space_owed(void) {
    return pool_owed;
}

uint64_t space_recount(void) {
    locked();
    pool_owed = 0;
    for (uint32_t k = 0; k < UNITS_SMALL; k++) {
        if (small_owed[k] != 0) {
            small_owed[k] = (uint32_t)room_shared_absent(
                unit_pages(units_huge + k), SYS_BLOCK_SIZE);
            pool_owed += small_owed[k];
        }
    }
    return pool_owed;
}

/* The lowest free unit of the kind, or NONE: the first bit set in the
 * kind's words of the free map, but for a small unit that a busy VM may
 * still map, which is nobody's to fill yet (unit_release). Bound: the
 * kind's units, each bit looked at once. */
static uint32_t unit_lowest(int small) {
    for (uint32_t w = kind_first(small) / 64; w < kind_end(small) / 64; w++) {
        for (uint64_t bits = free_map[w]; bits != 0; bits &= bits - 1) {
            uint32_t u = w * 64 + (uint32_t)__builtin_ctzll(bits);
            if (!small || !unit_marked(u)) {
                return u;
            }
        }
    }
    return NONE;
}

/* Linux shmem can allocate a page for a read-only as well as a writable
 * mapping (mm/shmem.c, shmem_fault). Admit all missing pages before the
 * unit is filled or granted, plus the private pages needed for its node. */
static int unit_room(uint32_t u) {
    uint64_t page = room_page();
    uint64_t at = (uint64_t)(uintptr_t)&nodes[u];
    uint64_t from = at & ~(page - 1);
    uint64_t to = align_up(at + sizeof nodes[u], page);
    uint64_t bytes = room_absent((const uint8_t*)(uintptr_t)from, to - from);
    return room_has(bytes + room_shared_absent(unit_pages(u), SYS_BLOCK_SIZE), ROOM_UNIT);
}

/* A free unit of the kind, or NONE: the lowest, when the machine has the
 * memory for it and its node (unit_room). The units ever taken are the
 * lowest, so the lowest free one costs the least. */
static uint32_t unit_free(int small) {
    uint32_t u = unit_lowest(small);
    if (u == NONE) {
        return NONE;
    }
    return unit_room(u) ? u : NONE;
}

/* Unit u's shadow, if it has one, is its shadow no more: free when no
 * window maps it, else an old revision, pinned until its last window goes
 * (docs/snapshots.md decision 4). */
static void unit_detach(uint32_t u) {
    uint32_t s = units[u].shadow;
    if (s == NONE) {
        return;
    }
    if (units[s].shadow_of != u || units[s].dirt || units[s].snapshot || units[s].writers != 0) {
        bedrock_die("bug: a shadow of another unit, or one dirty, pinned or written");
    }
    units[s].shadow_of = NONE;
    units[u].shadow = NONE;
    list_remove(s);
    if (units[s].maps == 0) {
        unit_release(s);
    } else {
        units[s].snapshot = 1;
    }
}

/* Unit u, just set (unit_set), the shadow of unit of: on its kind's list
 * of shadows. */
static void unit_shadow_of(uint32_t u, uint32_t of) {
    units[u].shadow_of = of;
    units[of].shadow = u;
    list_add(u, LIST_SHADOWS);
}

/* What a walk of a list looks for (list_take). */
enum take {
    TAKE_DISPOSABLE, /* a shadow no window maps */
    TAKE_VICTIM,     /* a block's unit that may be evicted, not keep */
};

/* Whether unit u may be evicted (docs/project.md 10): a block's unit that
 * the drive holds as it is, so that the windows that map it can load it
 * again at their next access. Clean: no store since its commit, so a
 * unit with writes not yet committed stays (until they can leave RAM to
 * places no committed state reaches, a later step). No shadow, since a
 * clean unit has one only where a split gave its snapshot windows the
 * copy, which is then the block's content too, and nothing that snapshot
 * windows map, the block's unit or a shadow or an old revision: a
 * snapshot is the revision committed when it was taken, pinned until its
 * holder lets go (docs/kvr.md 2), and the drive keeps no more than a
 * block's current revision (docs/store_plan.md decision 3). And mapped:
 * a clean unit no window maps is free already (unit_idle), and one taken
 * for an op that has not mapped it yet is the op's. */
static int unit_evictable(uint32_t u) {
    const struct unit* x = &units[u];
    return x->space != NONE && x->shadow_of == NONE && !x->snapshot && !x->dirt && x->shadow == NONE
        && x->snaps == 0 && x->maps != 0;
}

/* The first unit of list l, the oldest, that what asks for, or NONE;
 * each unit passed goes to the newest end, so that the next walk begins
 * past it. A unit a walk may not take stays so for a while, dirty until a
 * commit or pinned by a snapshot's window: a walk that left it at the old
 * end would pass it again at every load once no unit is free, every
 * pinned unit of a pool that is half the machine. So a unit is passed
 * once until the walks have gone round the list, and a full turn leaves
 * the order as it was. Bound: the list's length when the walk begins,
 * which a unit passed does not change. */
static uint32_t list_take(struct list* l, enum take what, uint32_t keep) {
    uint32_t length = l->length;
    for (uint32_t n = 0; n < length; n++) {
        uint32_t u = l->oldest;
        if (u == NONE) {
            bedrock_die("bug: a list of the block pool shorter than its length");
        }
        switch (what) {
            case TAKE_DISPOSABLE:
                if (units[u].maps == 0) {
                    return u;
                }
                break;
            case TAKE_VICTIM:
                if (u != keep && unit_evictable(u)) {
                    return u;
                }
                break;
        }
        uint32_t list = units[u].list;
        list_remove(u);
        list_add(u, list);
    }
    return NONE;
}

/* A shadow of the kind that no window maps, or NONE: disposable, since
 * the block it shadows is hashed at its commit instead (docs/revisions.md
 * 3), and so the first unit given up for a block. The oldest of the
 * kind's shadows, one for each dirty unit that had a free unit at its
 * first store, and one for each clean unit split from snapshot windows,
 * past those that snapshot windows map (list_take). */
static uint32_t unit_disposable(int small) {
    return list_take(&shadows_list[small], TAKE_DISPOSABLE, NONE);
}

/* The unit of the kind to evict, or NONE: the evictable one taken longest
 * ago, never keep. First in, first out, since Bedrock sees no access bits: a
 * cell's accesses reach it only at a window's first, and Bedrock receives no
 * record of later hardware accesses (a reference bit sampled by unmapping
 * windows would be an exit per window per sample). What it costs to keep
 * is the kind's list of blocks in the order taken, and the walk of it
 * from the oldest past the units that may not be evicted, the dirty ones,
 * the pinned and keep, each of which goes to the newest end as it is
 * passed (list_take): so a unit that was dirty or pinned counts as taken
 * when the walk last passed it. A loop over more than the pool holds
 * evicts each block before its next turn, as least recently used would. */
static uint32_t unit_victim(int small, uint32_t keep) {
    return list_take(&blocks_list[small], TAKE_VICTIM, keep);
}

static void window_detach(struct cell* c, uint32_t w);
static void window_update(struct cell* c, uint32_t w);

/* Unit u evicted: every window onto it, in every cell, loses its grant,
 * so that the cell's next access there exits and loads the block again
 * (window_fill). Linux retires the old translation before revoke returns.
 * The walk stops at the unit's last window. */
static void unit_evict(uint32_t u) {
    if (!unit_evictable(u)) {
        bedrock_die("bug: an eviction of a unit that may not be evicted");
    }
    for (uint32_t k = 0; k < bedrock_cell_count && units[u].maps != 0; k++) { /* Bound: the slots */
        struct cell* c = bedrock_cell(k);
        for (uint32_t w = 0; w < c->space_window_top; w++) {
            if (c->windows[w].unit == u) {
                window_detach(c, w);
            }
        }
    }
    if (units[u].maps != 0 || units[u].writers != 0) {
        bedrock_die("bug: an evicted unit's windows are not all found");
    }
    unit_release(u);
    fills.evictions++;
}

/* A unit of the kind for a block or a shadow, keep left alone: a free
 * one; else a disposable shadow's (unit_disposable); else a clean block's,
 * evicted. NONE when every unit of the kind is dirty, pinned or keep.
 * The machine's memory decides too (bedrock/room.h): a free unit the machine
 * has no room for is passed over for one given up, a huge unit's pages
 * being in memory still and a small one's going back to the host, after
 * which the room is asked again, a unit given up at a time. */
static uint32_t unit_take(int small, uint32_t keep) {
    for (uint32_t turn = 0; turn <= UNITS_SMALL; turn++) { /* Bound: a turn frees a unit */
        uint32_t u = unit_free(small);
        if (u != NONE) {
            return u;
        }
        u = unit_disposable(small);
        if (u != NONE) {
            unit_detach(units[u].shadow_of);
            if (units[u].space != NONE) {
                bedrock_die("bug: an evicted shadow still in use");
            }
        } else {
            u = unit_victim(small, keep);
            if (u == NONE) {
                return NONE;
            }
            unit_evict(u);
        }
        if (!small) {
            return unit_room(u) ? u : NONE;
        }
    }
    return NONE;
}

/* Unit s, free, taken: its fields a fresh unit's of block index of space,
 * its content written, its bit in the free map clear. No window, no dirt,
 * no shadow, a shadow of nothing, on no list: the caller makes it its
 * block's unit (unit_block) or a shadow (unit_shadow_of). */
static void unit_set(uint32_t s, uint32_t space, uint32_t index) {
    uint64_t bit = SYS_U64(1) << (s % 64);
    if (units[s].space != NONE || units[s].list != LIST_NONE || (free_map[s / 64] & bit) == 0) {
        bedrock_die("bug: a unit taken that is not free, or for no space of the store");
    }
    free_map[s / 64] &= ~bit;
    if (unit_small(s)) {
        uint32_t k = s - units_huge;
        if (small_owed[k] != 0) {
            bedrock_die("a free sparse unit still has a memory promise");
        }
        small_owed[k] = (uint32_t)room_shared_absent(unit_pages(s), SYS_BLOCK_SIZE);
        pool_owed += small_owed[k];
    }
    store_space_state(space)->units++;
    uint32_t left = units[s].left; /* the pages' own, whatever block they hold next */
    memset(&units[s], 0, sizeof units[s]);
    units[s].left = left;
    units[s].space = space;
    units[s].index = index;
    units[s].charged = NONE;
    units[s].shadow = NONE;
    units[s].shadow_of = NONE;
    units[s].older = NONE;
    units[s].newer = NONE;
    units[s].dirty_at = NONE;
}

/* ---- What a slot holds dirty (cell/sys.h, SYS_DIRTY_SHARE) ------------- */

_Static_assert(
    SYS_DIRTY_SHARE >= 1 && SYS_DIRTY_SHARE <= UNITS_LEAST && SYS_DIRTY_SHARE <= UNITS_SMALL,
    "a slot's share of dirty units is at least one and no more than a kind has");

/* The count of a share's that holds dirty units of kind k, unit_small's:
 * dirty[k] (bedrock/cap.h, struct share). */
static enum share_count dirty_count_of(uint32_t k) {
    switch (k) {
        case 0: return SHARE_DIRTY_HUGE;
        case 1: return SHARE_DIRTY_SMALL;
    }
    bedrock_die("bug: a kind of unit neither huge nor small");
}

/* Unit u, clean, dirty from now on: charged to the share of c, the cell
 * whose store found it clean, which has room for it, and counted among its
 * space's dirty units, which have room for it too (dirt_refused), and the
 * pool's. The charge is the slot's and stays with the unit, whoever stores
 * into it next or commits it, and whatever becomes of the cell, until
 * unit_clean. */
static void unit_charge(struct cell* c, uint32_t u) {
    struct share* share = cell_share(c);
    uint32_t      k = (uint32_t)unit_small(u);
    uint32_t*     space = &store_space_state(units[u].space)->dirty;
    if (units[u].dirt || units[u].charged != NONE || share->dirty[k] >= SYS_DIRTY_SHARE
        || *space >= SPACE_DIRTY_MAX || dirty_count >= units_all)
    {
        bedrock_die("bug: dirt charged twice, or past the share or the space's");
    }
    share_add(share, dirty_count_of(k), 1);
    (*space)++;
    units[u].charged = c->charged;
    units[u].dirt = 1;
    units[u].dirty_at = dirty_count;
    dirty_units[dirty_count++] = u;
    if (share->dirty[k] > fills.dirty_most[k]) {
        fills.dirty_most[k] = share->dirty[k];
    }
}

/* Unit u's writes committed or discarded: clean, the share it was charged
 * to charged for it no longer, its space's count without it, and out of
 * the pool's dirty units, the last of them taking its place. */
static void unit_clean(uint32_t u) {
    uint32_t at = units[u].dirty_at;
    if (!units[u].dirt || units[u].charged == NONE || at >= dirty_count || dirty_units[at] != u) {
        bedrock_die("bug: a clean unit cleaned, or a dirty one charged to no slot or not listed");
    }
    struct share* share = &bedrock_cell(units[u].charged)->share;
    uint32_t      k = (uint32_t)unit_small(u);
    uint32_t*     space = &store_space_state(units[u].space)->dirty;
    if (share->dirty[k] == 0 || *space == 0) {
        bedrock_die("bug: a share's or a space's dirty units below zero");
    }
    share_sub(share, dirty_count_of(k), 1);
    (*space)--;
    uint32_t last = dirty_units[--dirty_count];
    dirty_units[at] = last;
    units[last].dirty_at = at; /* u's own place when it was the last */
    units[u].charged = NONE;
    units[u].dirt = 0;
    units[u].dirty_at = NONE;
}

/* Whether a page holds nothing but zeros. */
static int page_zero(const uint8_t* p) {
    const uint64_t* w = (const uint64_t*)(const void*)p;
    uint64_t        any = 0;
    for (uint32_t k = 0; k < SYS_PAGE_SIZE / 8; k++) {
        any |= w[k];
    }
    return any == 0;
}

/* Whether a block's bitmap of pages has no bit set. */
static int pages_none(const uint64_t pages[PAGE_WORDS]) {
    uint64_t any = 0;
    for (uint32_t k = 0; k < PAGE_WORDS; k++) {
        any |= pages[k];
    }
    return any == 0;
}

/* The pages of the block at at, a host address on a block's boundary,
 * that the host has a page for (room_present), a bit each, or'ed into
 * pages: the ones that may hold other than zeros. A page it has none for
 * is zero, given back or never written. A small unit's, and a cell's RAM
 * for its snapshot. */
static void pages_present(const uint8_t* at, uint64_t pages[PAGE_WORDS]) {
    uint64_t present[PAGE_WORDS];
    room_present(at, SYS_BLOCK_SIZE, present);
    uint32_t per = (uint32_t)(room_page() / SYS_PAGE_SIZE);
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        uint32_t h = i / per;
        pages[i / 64] |= ((present[h / 64] >> (h % 64)) & 1) << (i % 64);
    }
}

/* The nonzero pages of a unit. For small units, touch only pages the
 * host has already backed. Huge units hold the whole block. */
static void unit_pages_held(uint32_t u, uint64_t pages[PAGE_WORDS]) {
    if (unit_small(u)) {
        memset(pages, 0, PAGE_WORDS * sizeof pages[0]);
        pages_present(unit_pages(u), pages);
    } else {
        memset(pages, 0xff, PAGE_WORDS * sizeof pages[0]);
    }
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        if (((pages[i / 64] >> (i % 64)) & 1) != 0
            && page_zero(unit_pages(u) + (uint64_t)i * SYS_PAGE_SIZE))
        {
            pages[i / 64] &= ~(SYS_U64(1) << (i % 64));
        }
    }
}

/* The pages set in pages copied from src into small unit s, which holds
 * nothing, as unit_release left it: no page of the host's, or pages it
 * cleared in place where it could not give them back. The rest of it
 * stays zero. */
static void unit_fill(uint32_t s, const uint8_t* src, const uint64_t pages[PAGE_WORDS]) {
    uint64_t had[PAGE_WORDS];
    unit_pages_held(s, had);
    if (!pages_none(had)) {
        bedrock_die("bug: a small unit taken with something in it");
    }
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        if (((pages[i / 64] >> (i % 64)) & 1) != 0) {
            uint64_t off = (uint64_t)i * SYS_PAGE_SIZE;
            memcpy(unit_pages(s) + off, src + off, SYS_PAGE_SIZE);
        }
    }
}

/* A small block loads through staging so only its nonzero pages become
 * resident. Admit the whole grant before reading the store. The unit
 * remains free on an I/O error. */
static uint32_t unit_read(uint32_t space, uint32_t index, uint32_t keep, bool zero, int64_t* err) {
    int      small = block_small(index);
    uint32_t u = unit_take(small, keep);
    if (u == NONE) {
        *err = SYS_E_FULL;
        return NONE;
    }
    if (zero) {
        if (!small)
            memset(unit_pages(u), 0, SYS_BLOCK_SIZE);
        return u; /* The old node is needed only if this block is written. */
    }
    uint8_t* data = small ? staged : unit_pages(u);
    if (store_block_read(space, index, data, &nodes[u]) < 0) {
        *err = SYS_E_IO;
        return NONE;
    }
    if (small) {
        uint64_t pages[PAGE_WORDS];
        store_node_pages(&nodes[u], pages);
        unit_fill(u, staged, pages);
    }
    return u;
}

/* The shadow of unit u (docs/revisions.md 3, docs/snapshots.md 2): a unit
 * of its kind with u's pages copied in, the committed content, taken
 * while u is clean; the commit that writes u diffs against it, and
 * snapshot windows map it. From a free unit, or with take from any that
 * unit_take gives but u. A huge unit is copied whole; a small one's pages
 * that are not zero. 0, or SYS_E_FULL. */
static int64_t unit_shadow(uint32_t u, int take) {
    if (units[u].dirt || units[u].shadow != NONE) {
        bedrock_die("bug: a shadow of a dirty or shadowed unit");
    }
    int      small = unit_small(u);
    uint64_t pages[PAGE_WORDS];
    if (small) {
        unit_pages_held(u, pages);
    }
    uint32_t s = take ? unit_take(small, u) : unit_free(small);
    if (s == NONE) {
        return SYS_E_FULL;
    }
    if (small) {
        unit_fill(s, unit_pages(u), pages);
    } else {
        memcpy(unit_pages(s), unit_pages(u), SYS_BLOCK_SIZE);
    }
    /* u is clean, so its node is the committed revision's, which the shadow
     * holds: written here, where the room was asked for it (unit_room). */
    memcpy(&nodes[s], &nodes[u], sizeof nodes[s]);
    unit_set(s, units[u].space, units[u].index);
    unit_shadow_of(s, u);
    return 0;
}

/* The shadow of a dirty unit that got none at its first store, the pool
 * being full then: its committed revision read from the drive into a
 * unit, which is what its node describes. 0, SYS_E_FULL or SYS_E_IO. */
static int64_t unit_shadow_read(uint32_t u) {
    if ((!units[u].dirt && !block_discarded(units[u].space, units[u].index))
        || units[u].shadow != NONE)
    {
        bedrock_die("bug: a shadow read for a clean or shadowed unit");
    }
    int64_t  err = 0;
    uint32_t s = unit_read(units[u].space, units[u].index, u, false, &err);
    if (s == NONE) {
        return err;
    }
    unit_set(s, units[u].space, units[u].index);
    unit_shadow_of(s, u);
    return 0;
}

/* The committed unit of a discarded block may still serve snapshot windows.
 * Take it off the live lookup before a zero view is loaded or published. */
static void unit_pin(uint32_t u) {
    if (units[u].maps == 0 || units[u].maps != units[u].snaps || units[u].dirt
        || units[u].shadow != NONE)
        bedrock_die("bug: preserving a revision with live writes or windows");
    table_remove(u);
    list_remove(u);
    units[u].snapshot = 1;
}

/* The block's pages: the unit it is loaded in, or a unit taken with its
 * content read in (zero when it holds only zeros), keep left alone. NONE
 * with *err set when the pool has no unit for it or it cannot be read
 * here, the latter reported by the store. */
static uint32_t unit_load(
    uint32_t space, uint32_t index, uint32_t keep, bool snapshot, int64_t* err) {
    uint32_t u = unit_find(space, index);
    bool     zero = block_discarded(space, index) && !snapshot;
    if (zero && u != NONE && units[u].snaps) {
        unit_pin(u);
        u = NONE;
    }
    if (u != NONE) {
        return u;
    }
    u = unit_read(space, index, keep, zero, err);
    if (u != NONE) {
        unit_set(u, space, index);
        unit_block(u);
        fills.loads++;
    }
    return u;
}

/* The unit a snapshot window of the block maps (docs/snapshots.md 2): the
 * block's unit itself while it is clean with no writable window and no
 * shadow, since nothing can change it before a writable map, which
 * splits; else its shadow, the committed content, taken now when it has
 * none. A unit never carries both a shadow and snapshot windows, which
 * is what the split requires. NONE with *err as unit_load. */
static uint32_t unit_committed(uint32_t space, uint32_t index, int64_t* err) {
    uint32_t u = unit_load(space, index, NONE, true, err);
    if (u == NONE) {
        return NONE;
    }
    /* With only snapshot windows (including the first map), a pending
     * discard can share the original until a live window needs zeros. */
    bool working_zero = block_discarded(space, index) && units[u].maps != units[u].snaps;
    if (!working_zero && !units[u].dirt && units[u].writers == 0 && units[u].shadow == NONE) {
        return u;
    }
    if (units[u].shadow == NONE) {
        int64_t r = units[u].dirt || working_zero ? unit_shadow_read(u) : unit_shadow(u, 1);
        if (r < 0) {
            *err = r;
            return NONE;
        }
    }
    return units[u].shadow;
}

/* A writable window is about to map unit u while snapshot windows share
 * it (docs/snapshots.md decision 3): u's shadow taken, and every such
 * window, in every cell, moved onto it, read-only as it was, so that
 * u's first store finds the committed content apart already. 0, or
 * SYS_E_FULL. */
static int64_t unit_split(uint32_t u) {
    if (units[u].dirt || units[u].writers != 0 || units[u].shadow != NONE) {
        bedrock_die("bug: snapshot windows on a unit that is dirty, written or shadowed");
    }
    int64_t r = unit_shadow(u, 1);
    if (r < 0) {
        return r;
    }
    uint32_t s = units[u].shadow;
    for (uint32_t k = 0; k < bedrock_cell_count; k++) { /* Bound: the slots, "The walks" below */
        struct cell* c = bedrock_cell(k);
        for (uint32_t w = 0; w < c->space_window_top; w++) {
            struct window* win = &c->windows[w];
            if (win->unit != u || (win->flags & WINDOW_SNAPSHOT) == 0) {
                continue;
            }
            unit_left(c, win, u);
            win->unit = s;
            units[u].maps--;
            units[u].snaps--;
            units[s].maps++;
            units[s].snaps++;
            window_update(c, w); /* onto the shadow, read-only as a snapshot's is */
        }
    }
    if (units[u].snaps != 0) {
        bedrock_die("bug: snapshot windows left on a split unit");
    }
    return 0;
}

/* Unit u's last window went and u is clean. An old revision, or a block's
 * unit with no shadow: free. A block's unit with a shadow: the shadow,
 * which holds the same content, becomes the block's unit, its snapshot
 * windows sharing it, and u is free; the shadow too when nothing maps it.
 * The shadow is then the newest of its kind's blocks, though it was taken
 * when it was made: only snapshot windows map it then, which keep it from
 * eviction (unit_evictable). */
static void unit_idle(uint32_t u) {
    if (units[u].maps != 0 || units[u].dirt || units[u].shadow_of != NONE) {
        bedrock_die("bug: an idle unit that is mapped, dirty or a shadow");
    }
    if (block_discarded(units[u].space, units[u].index))
        unit_detach(u); /* the committed shadow and the live zeros differ */
    uint32_t s = units[u].shadow;
    if (s != NONE) {
        if (units[s].shadow_of != u || units[s].snapshot) {
            bedrock_die("bug: a shadow of another unit, or pinned");
        }
        memcpy(&nodes[s], &nodes[u], sizeof nodes[s]);
        units[s].shadow_of = NONE;
        units[u].shadow = NONE;
        list_remove(s);
        if (units[s].maps == 0) {
            unit_release(s);
            s = NONE;
        }
    }
    unit_release(u); /* out of the table before the shadow is put in it */
    if (s != NONE) {
        unit_block(s);
    }
}

/* Make the kernel grant match the window's current unit and permissions.
 * A task stopped in a large revoke stays stopped until its thread has
 * applied any window changes that other threads made in the meantime. */
static void window_update(struct cell* c, uint32_t w) {
    struct window* win = &c->windows[w];
    if (c->vm_made && c->vm_busy) {
        win->flags |= WINDOW_UNSETTLED;
        c->windows_unsettled = true;
        return;
    }
    win->flags &= (uint16_t)~WINDOW_UNSETTLED;
    if ((win->flags & WINDOW_SLOT) != 0) {
        /* A cell that ended with its windows' grants lost its VM first,
         * and the grants with it (bedrock/cell.c, cell_finish). */
        if (c->vm_made && task_unmap(c->vm.pidfd, win->va, SYS_BLOCK_SIZE) < 0) {
            cell_dead(c, "could not revoke a space window");
        }
        win->flags &= (uint16_t)~WINDOW_SLOT;
    }
    if (win->space == NONE || win->unit == NONE) {
        return;
    }
    if (!c->vm_made) {
        bedrock_die("bug: a space window mapped in a cell whose VM has ended");
    }
    /* linux/task-map.h, GARDEN_TASK_MAP: Linux UAPI asm-generic/mman-common.h,
     * PROT_READ = 1, PROT_WRITE = 2. */
    int writable = (win->flags & WINDOW_OPEN) != 0;
    if (task_map(c->vm.pidfd, win->va, SYS_BLOCK_SIZE, unit_pages(win->unit), writable ? 3 : 1) < 0)
    {
        cell_dead(c, "could not grant a space window");
        return;
    }
    win->flags |= WINDOW_SLOT;
}

void space_vm_busy(struct cell* c, bool busy) {
    locked();
    if (c->vm_busy == busy) {
        bedrock_die("bug: a cell's VM made busy twice, or idle twice");
    }
    c->vm_busy = busy;
    if (busy) {
        vms_busy++;
        return;
    }
    if (vms_busy == 0) {
        bedrock_die("bug: more VMs idle than were busy");
    }
    vms_busy--;
    idle_count += vms_busy == 0; /* c's are settled below, before the lock goes */
    if (!c->windows_unsettled) {
        return;
    }
    c->windows_unsettled = false;
    /* Every window, not only those below space_window_top: one released
     * meanwhile is free and has its grant still. Bound: a slot's windows. */
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
        if ((c->windows[w].flags & WINDOW_UNSETTLED) != 0) {
            window_update(c, w);
            fills.settled++;
        }
    }
}

/* The walks of every cell's windows: a split, an eviction, a commit's
 * close and its REVISIONs look at the windows of every slot in use, each up to
 * the cell's space_window_top (bedrock/cell.h), which window_set raises and
 * window_release lowers: the windows a cell maps, two for most (its heap
 * and its store), where every slot's SYS_SPACE_WINDOWS were 41 KiB to read,
 * 20 MiB a commit with 500 slots. What is left grows with the slots, a
 * slot's entry and its first windows read at each, twice a commit: a
 * slot's entry is about 15 ns with nothing of it cached, on the Mac
 * (docs/measurements/cells-table.md), so some 30 us of a commit beside
 * 500 cells and 0.3 ms beside 5,000, where a commit of one page is
 * 0.2 ms. A list of the windows onto a space would make it the windows
 * there are; not before a machine runs that many cells. */

/* Window w of cell c onto unit u, its grant made: read-only, or
 * writable for a store, which opens it. The unit's counts with it. */
static void window_attach(struct cell* c, uint32_t w, uint32_t u, int writable) {
    struct window* win = &c->windows[w];
    if (win->space == NONE || win->unit != NONE || units[u].space != win->space
        || units[u].index != win->index)
    {
        bedrock_die("bug: a window given a unit while free, onto one, or onto another block");
    }
    win->unit = u;
    if (writable) {
        win->flags |= WINDOW_OPEN;
    }
    units[u].maps++;
    if ((win->flags & WINDOW_SNAPSHOT) != 0) {
        units[u].snaps++;
    } else if ((win->flags & WINDOW_WRITABLE) != 0) {
        units[u].writers++;
    }
    window_update(c, w);
}

/* Window w of cell c without its unit: its grant deleted, the unit's
 * counts without it, the window closed. Its writes stay with the unit; the
 * caller decides what becomes of a unit no window maps. */
static void window_detach(struct cell* c, uint32_t w) {
    struct window* win = &c->windows[w];
    struct unit*   u = &units[win->unit];
    if (u->maps == 0) {
        bedrock_die("a window onto a unit nothing maps");
    }
    u->maps--;
    if ((win->flags & WINDOW_SNAPSHOT) != 0) {
        u->snaps--;
    } else if ((win->flags & WINDOW_WRITABLE) != 0) {
        u->writers--;
    }
    unit_left(c, win, win->unit);
    win->unit = NONE;
    win->flags &= (uint16_t)~WINDOW_OPEN;
    window_update(c, w);
}

/* Window w of cell c free again, keeping its writes with the unit; a unit
 * with no window and no dirt is free again. A window that has no unit has
 * no grant either, but one left unsettled (window_update). */
static void window_release(struct cell* c, uint32_t w) {
    struct window* win = &c->windows[w];
    uint32_t       u = win->unit;
    if (u != NONE) {
        window_detach(c, w);
        if (units[u].maps == 0 && !units[u].dirt && units[u].shadow_of == NONE) {
            unit_idle(u); /* a shadow stays with its block until the commit */
        }
    }
    win->space = NONE;
    win->index = 0;
    win->cap = 0;
    win->flags &= WINDOW_VM; /* the VM's state, which is not the mapping's (bedrock/space.h) */
    if (c->space_keep == w + 1) {
        c->space_keep = 0;
    }
    /* Bound: the cell's windows. */
    while (c->space_window_top != 0 && c->windows[c->space_window_top - 1].space == NONE) {
        c->space_window_top--;
    }
}

void space_release_cap(struct cell* c, uint32_t cap_index) {
    locked();
    /* Bound: the windows below the cell's top, every window in use, which
     * window_release lowers as it goes: none at a cell's end, after
     * space_release_cell, however many Space capabilities leave then. */
    for (uint32_t w = 0; w < c->space_window_top; w++) {
        if (c->windows[w].space != NONE && c->windows[w].cap == cap_index) {
            window_release(c, w);
        }
    }
}

void space_release_cell(struct cell* c) {
    locked();
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
        if (c->windows[w].space != NONE) {
            window_release(c, w);
        }
    }
    c->space_keep = 0;
}

/* A space's flags (SYS_SPACE_*). */
static uint64_t space_flags(uint32_t space) {
    uint64_t id[2];
    uint64_t blocks;
    uint64_t generation;
    uint64_t flags;
    store_space_info(space, id, &blocks, &generation, &flags);
    return flags;
}

/* Revoke live grants using GARDEN_TASK_UNMAP (linux/task-map.h).
 * window_detach also records a busy VM's deferred revoke before a unit is reused.
 * Snapshots keep the same pages even if the space's working revision changes. */
static void discard_windows(uint32_t space, const uint64_t bits[DISCARD_WORDS]) {
    for (uint32_t k = 0; k < bedrock_cell_count; k++) {
        struct cell* c = bedrock_cell(k);
        for (uint32_t w = 0; w < c->space_window_top; w++) {
            const struct window* win = &c->windows[w];
            if (win->space == space && win->unit != NONE && !(win->flags & WINDOW_SNAPSHOT)
                && marked(bits, win->index))
                window_detach(c, w);
        }
    }
    for (uint32_t i = 0; i < DISCARD_WORDS; i++) {
        for (uint64_t word = bits[i]; word; word &= word - 1) {
            uint32_t u = unit_find(space, i * 64 + (uint32_t)__builtin_ctzll(word));
            if (u == NONE)
                continue;
            unit_detach(u);
            if (units[u].dirt)
                unit_clean(u);
            if (units[u].maps)
                unit_pin(u);
            else
                unit_release(u);
        }
    }
}

static void discard_abandon(uint32_t space) {
    if (store_space_state(space)->discarded) {
        uint64_t* bits = discards[store_space_state(space)->object];
        discard_windows(space, bits);
        memset(bits, 0, sizeof discards[0]);
        store_space_state(space)->discarded = 0;
    }
}

/* Nothing can map the space now, so what holds it is dirt and the dirty
 * units' shadows: a clean unit goes with its last window (window_release),
 * an old revision with its last snapshot window, and a window needs a
 * capability. Each dirty unit clean and free, its shadow with it; then no
 * unit holds the space, which its count of units says. A walk of the
 * pool's dirty units, from the last, since a unit made clean takes the
 * last one's place: once at the end of every space's last capability, a
 * cell's end among them, where a walk of every unit would grow with the
 * pool. */
void space_discard(uint32_t space) {
    locked();
    if (space >= store_space_end()) {
        bedrock_die("bug: a discard of no space of the store");
    }
    for (uint32_t k = dirty_count; k-- > 0;) { /* Bound: the dirty units */
        uint32_t u = dirty_units[k];
        if (units[u].space != space) {
            continue;
        }
        if (units[u].maps != 0 || units[u].snapshot || units[u].shadow_of != NONE) {
            bedrock_die(
                "bug: a space without a capability has a unit mapped, pinned or a shadow dirty");
        }
        unit_detach(u); /* the shadow free: no window maps it */
        unit_clean(u);
        unit_release(u);
        fills.discards++;
    }
    discard_abandon(space);
    if (store_space_state(space)->units != 0 || store_space_state(space)->dirty != 0) {
        bedrock_die("bug: a unit left of a space without a capability");
    }
}

/* A new space ends at once, so that its id finds nothing from the drop on
 * (docs/store_plan.md 13, decision 24), whatever the walk's place in the
 * list; one being deleted, or one the store has no room to end now, gets
 * a step, which may be its own or another's of the list; the rest after
 * the next flush's end (bedrock/main.c, walk). */
void space_unheld(uint32_t space) {
    locked();
    if (space_flags(space) & SYS_SPACE_NEW) {
        if (store_space_delete(space) == 0) {
            bedrock_flush_due();
            return;
        }
        /* No capability remains. A deferred unlink must not extend an admitted grant. */
        store_space_expire(space);
    }
    if (store_space_listed(space)) {
        if (store_step() > 0)
            bedrock_flush_due();
        else
            bedrock_walk_due(); /* the bounded step may have passed only held records */
    }
}

/* ---- Handles and ids -------------------------------------------------- */

/* Who pays for a handle new_handle makes (bedrock/cap.h, struct cap, charged):
 * the cell, for its own op; for a spawn's heap or store, the spawned
 * cell when the spawn made the space's object, as spawn_room counted it,
 * so that what a spawn costs its spawner's share is what it made; Bedrock, for
 * a start's or init's handles. */
enum handle_payer { PAYER_BEDROCK, PAYER_CELL, PAYER_SPAWN };

/* A handle with rights to a space, through the one object for it, Bedrock's,
 * made when the space has none. SYS_E_FULL with no slot in the table, or
 * no room in the share for a handle the cell pays for, before an object
 * is made that nothing would hold; or with no entry for the object.
 */
static int64_t new_handle(
    struct cell* c, uint32_t space, uint32_t rights, enum handle_payer payer) {
    int64_t r = cell_cap_reserve(c, 1);
    if (r < 0) {
        return r;
    }
    int64_t obj = object_find_space(space);
    bool    pays = payer == PAYER_CELL || (payer == PAYER_SPAWN && obj < 0);
    if (pays && !share_room(cell_share(c), 1)) {
        return SYS_E_FULL;
    }
    if (obj < 0) {
        obj = object_create_space(space);
    }
    if (obj < 0) {
        return obj;
    }
    int64_t h = cap_alloc(&c->caps, (uint32_t)obj, rights);
    if (h < 0) {
        bedrock_die("bug: a capability slot counted free was not");
    }
    object_hold((uint32_t)obj, rights);
    if (pays) {
        cap_charge(cell_share(c), &c->caps.slots[SYS_HANDLE_INDEX((uint64_t)h)]);
    }
    return h;
}

/* 16 random bytes from the kernel, which the entropy device seeded at boot
 * (docs/measurements/m2-step-1-store-device.md). */
static void print_id(const uint64_t id[2]) {
    static const char digits[] = "0123456789abcdef";
    const uint8_t*    b = (const uint8_t*)id;
    char              s[32];
    for (uint32_t i = 0; i < 16; i++) {
        s[2 * i] = digits[b[i] >> 4];
        s[2 * i + 1] = digits[b[i] & 0xf];
    }
    print_bytes(BEDROCK_STDERR, s, sizeof s);
}

/* ---- The ops ---------------------------------------------------------- */

/* Whether the space is being deleted: found by no id, what it owns being
 * shed, so that nothing is made or opened under it. */
static int space_deleting(uint32_t space) {
    return (space_flags(space) & SYS_SPACE_DELETING) != 0;
}

/* The space of an owner's handle: a capability of c's to a space, or NULL
 * (docs/store_plan.md 13, "cell/sys.h"). */
static struct cap* owner_cap(struct cell* c, uint64_t handle) {
    return handle == 0 ? NULL : cap_lookup(&c->caps, handle, SYS_OBJ_SPACE);
}

int64_t space_op_create(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->flags & ~SYS_REPORT_DISK_FULL) || (s->e | s->f) != 0 || s->a == 0
        || s->a > SYS_SPACE_BLOCKS_MAX
        || (s->b != 0 && s->b != SYS_SPACE_SYNCED && s->b != SYS_SPACE_PRIVATE))
    {
        return SYS_E_INVALID;
    }
    struct cap* owner = owner_cap(c, s->d);
    if (owner == NULL) {
        return SYS_E_INVALID;
    }
    if ((owner->rights & SYS_RIGHT_WRITE) == 0) {
        return SYS_E_RIGHTS;
    }
    uint32_t under = object_at(owner->object)->space;
    if (space_deleting(under)) {
        return SYS_E_INVALID;
    }
    if (!cell_ram_writable(c, s->c, 2 * sizeof(uint64_t))) {
        return SYS_E_BOUNDS;
    }
    if (cell_cap_reserve(c, 1) < 0 || !objects_room(cell_share(c), 1)) {
        return SYS_E_FULL; /* before the store has an entry nobody holds */
    }
    uint64_t id[2];
    store_random_id(id);
    int64_t space = store_space_create(
        id, s->a, s->b | SYS_SPACE_DELETABLE, under); /* new: born at a commit */
    if (space == SYS_E_FULL && (s->flags & SYS_REPORT_DISK_FULL) && !store_owned_create_room())
        return SYS_E_DISK_FULL;
    if (space < 0) {
        return space;
    }
    int64_t h = new_handle(
        c,
        (uint32_t)space,
        SYS_RIGHT_READ | SYS_RIGHT_WRITE | (owner->rights & SYS_RIGHT_DELEGATE),
        PAYER_CELL);
    if (h < 0) {
        bedrock_die("no room for a handle after the room check");
    }
    memcpy(cell_ram_at(c, s->c), id, sizeof id);
    return h;
}

/* ---- The exclusion rule (docs/kvr.md 2) ------------------------------ */

/* Whether the replicator has a writable window onto the space. */
static int replicator_writes(uint32_t space) {
    if (bedrock_replicator_cell == NULL) {
        return 0;
    }
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
        const struct window* win = &bedrock_replicator_cell->windows[w];
        if (win->space == space && (win->flags & WINDOW_WRITABLE) != 0) {
            return 1;
        }
    }
    return 0;
}

/* The capabilities in c's table that name the object and have every right
 * of rights, 0 for any. Bound: the slots c's table made. */
static uint32_t caps_to(const struct cell* c, uint32_t obj, uint32_t rights, uint32_t exclude) {
    uint32_t n = 0;
    for (uint32_t i = 1; i < c->caps.top; i++) { /* Bound: the slots c's table made */
        const struct cap* k = &c->caps.slots[i];
        n += k->generation != 0 && k->object == obj && (k->rights & rights) == rights
          && !(k->rights & exclude);
    }
    return n;
}

/* Whether a live cell other than c holds a capability to the space, or
 * one waits in a queued message, which its receiver will hold
 * (docs/mailbox.md 2: in transit counts as held). The space's object
 * counts both, a capability in every table and one in transit, and Bedrock's
 * own hold of a Space bound to a blob table, which a program's cells open
 * (bedrock/cap.h, object_bind), nothing else of Bedrock's (struct object, holds; a
 * cell that ends has dropped its every
 * slot when it is CELL_DONE): another holds it where the count passes c's
 * own capabilities to it. Bound: c's table, the replicator's own, and no
 * other cell's; asked once for each writable map the replicator makes. */
static int held_by_other(const struct cell* c, uint32_t space) {
    int64_t obj = object_find_space(space);
    if (obj < 0) {
        return 0;
    }
    return object_at((uint32_t)obj)->holds > caps_to(c, (uint32_t)obj, 0, 0);
}

/* SPACE_OPEN by the id alone, the replicator's, which watches eligible spaces
 * and writes those no live cell holds (docs/kvr.md 2): READ and WRITE, the
 * boot space READ, since whoever writes it chooses PID 1's Bedrock
 * (bedrock/boot.h). */
static int64_t replicator_open(struct cell* c, const uint64_t id[2]) {
    if (c != bedrock_replicator_cell) {
        return SYS_E_INVALID;
    }
    int64_t space = store_space_find(id);
    if (space < 0 || (space_flags((uint32_t)space) & SYS_SPACE_PRIVATE)) {
        return SYS_E_INVALID;
    }
    uint32_t rights = boot_space_is(id) ? SYS_RIGHT_READ : SYS_RIGHT_READ | SYS_RIGHT_WRITE;
    return new_handle(c, (uint32_t)space, rights | SYS_RIGHT_DELEGATE, PAYER_CELL);
}

static int64_t open_root(struct cell* c, const struct sys_slot* s);

/* Through a handle of the owner, with its rights: no such space and
 * another's are one answer, so that an id tells nothing (docs/store_plan.md
 * 13, decision 23). An ownerless space or a space under an owner being
 * deleted cannot be opened through an owner handle. */
int64_t space_op_open(struct cell* c, const struct sys_slot* s) {
    locked();
    if (s->e || s->f)
        return SYS_E_INVALID;
    if (s->d)
        return open_root(c, s);
    uint64_t id[2] = { s->b, s->c };
    if (s->a == 0) {
        return replicator_open(c, id);
    }
    struct cap* owner = owner_cap(c, s->a);
    if (owner == NULL) {
        return SYS_E_INVALID;
    }
    uint32_t under = object_at(owner->object)->space;
    int64_t  space = store_space_find(id);
    if (space < 0 || store_space_owner((uint32_t)space) != (int64_t)under || space_deleting(under))
    {
        return SYS_E_INVALID;
    }
    if (c != bedrock_replicator_cell && replicator_writes((uint32_t)space)) {
        return SYS_E_BUSY; /* the replicator writes it: no capability meanwhile (docs/kvr.md 2) */
    }
    return new_handle(c, (uint32_t)space, owner->rights, PAYER_CELL);
}

/* Does the capability in slot cap_index map any of blocks [first, first + count)? */
static int cap_maps_any(
    struct cell* c, uint32_t cap_index, uint32_t space, uint64_t first, uint64_t count) {
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
        const struct window* win = &c->windows[w];
        if (win->space == space && win->cap == cap_index && win->index >= first
            && win->index < first + count)
        {
            return 1;
        }
    }
    return 0;
}

/* The first window of the first free run of count windows, or NONE. */
static uint32_t windows_run(struct cell* c, uint64_t count) {
    uint64_t run = 0;
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
        run = c->windows[w].space == NONE ? run + 1 : 0;
        if (run == count) {
            return w + 1 - (uint32_t)count;
        }
    }
    return NONE;
}

/* The unit a window of the block maps: the committed content for a
 * snapshot, the block's unit for a live map, split off from the snapshot
 * windows that share it when the map is writable (docs/snapshots.md 2).
 * NONE with *err as unit_load, or SYS_E_FULL from the split. */
static uint32_t unit_for_window(
    uint32_t space, uint32_t index, int writable, int snapshot, uint32_t keep, int64_t* err) {
    uint32_t u =
        snapshot ? unit_committed(space, index, err) : unit_load(space, index, keep, false, err);
    if (u != NONE && writable && !snapshot && units[u].snaps != 0) {
        *err = unit_split(u);
        if (*err < 0) {
            return NONE;
        }
    }
    return u;
}

/* Window w of cell c, free until now, onto block index of space through
 * the capability in slot ci, with no unit and so no grant: the cell's
 * first access loads the block (window_fill), and its first store opens
 * the window (docs/m2.md 3). */
static void window_set(
    struct cell* c,
    uint32_t     w,
    uint32_t     space,
    uint32_t     index,
    uint32_t     ci,
    int          writable,
    int          snapshot) {
    struct window* win = &c->windows[w];
    if (win->space != NONE || win->unit != NONE) {
        bedrock_die("bug: a window set that is not free");
    }
    win->space = space;
    win->index = index;
    win->cap = (uint16_t)ci;
    win->flags =
        (uint16_t)((win->flags & WINDOW_VM)
                   | (snapshot   ? WINDOW_SNAPSHOT
                      : writable ? WINDOW_WRITABLE
                                 : 0));
    if (w >= c->space_window_top) {
        c->space_window_top = w + 1;
    }
}

int64_t space_op_map(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->e & ~(uint64_t)SYS_SPACE_MAP_SNAPSHOT) != 0) {
        return SYS_E_INVALID;
    }
    int snapshot = s->e != 0; /* the committed revision, read-only, pinned (docs/kvr.md 2) */
    struct cap* cap = cap_lookup(&c->caps, s->a, SYS_OBJ_SPACE);
    if (cap == NULL) {
        return SYS_E_INVALID;
    }
    if ((cap->rights & SYS_RIGHT_SNAPSHOT) && !snapshot)
        return SYS_E_RIGHTS;
    if (!cell_ram_writable(c, s->d, sizeof(struct sys_space_info))) {
        return SYS_E_BOUNDS;
    }
    uint32_t space = object_at(cap->object)->space;
    uint64_t id[2];
    uint64_t blocks;
    uint64_t generation;
    uint64_t flags;
    store_space_info(space, id, &blocks, &generation, &flags);
    uint64_t first = s->b;
    uint64_t count = s->c;
    uint32_t ci = (uint32_t)(cap - c->caps.slots);
    if (count == 0 || first > blocks || count > blocks - first
        || cap_maps_any(c, ci, space, first, count))
    {
        return SYS_E_INVALID;
    }
    uint64_t va = s->f;
    uint64_t span = count * SYS_BLOCK_SIZE; /* count <= space's SYS_SPACE_BLOCKS_MAX */
    bool heap = s->a == c->heap_handle && first < SYS_HEAP_BLOCKS_MAX
             && count <= SYS_HEAP_BLOCKS_MAX - first && va == SYS_HEAP_VA + first * SYS_BLOCK_SIZE;
    bool slots = va >= SYS_SPACE_VA && count <= SYS_SPACE_SLOTS
              && va - SYS_SPACE_VA <= (SYS_SPACE_SLOTS - count) * SYS_BLOCK_SIZE;
    bool extents = va >= SYS_EXTENT_VA && count <= SYS_EXTENT_BLOCKS
                && va - SYS_EXTENT_VA <= (SYS_EXTENT_BLOCKS - count) * SYS_BLOCK_SIZE;
    if ((!heap && !slots && !extents) || va % SYS_BLOCK_SIZE != 0) {
        return SYS_E_INVALID;
    }
    for (uint32_t w = 0; w < c->space_window_top; w++) {
        const struct window* win = &c->windows[w];
        if (win->space != NONE && win->va >= va && win->va - va < span) {
            return SYS_E_INVALID;
        }
    }
    uint32_t w0 = windows_run(c, count);
    if (w0 == NONE) {
        return SYS_E_FULL;
    }
    int writable = (cap->rights & SYS_RIGHT_WRITE) != 0;
    if (writable && !snapshot && c == bedrock_replicator_cell && held_by_other(c, space)) {
        return SYS_E_BUSY; /* a live cell holds it: the replicator writes it later (docs/kvr.md 2)
                            */
    }
    /* A live window loads nothing here: its block is loaded at the cell's
     * first access to it (docs/project.md 10). A snapshot window is
     * loaded now, since it is the revision committed at the map, which a
     * load at a later access would not find once a commit had passed
     * (the drive keeps a block's current revision alone), and
     * pinned, never evicted, until it goes (unit_evictable). */
    for (uint64_t i = 0; i < count; i++) {
        uint32_t w = w0 + (uint32_t)i;
        c->windows[w].va = va + i * SYS_BLOCK_SIZE;
        window_set(c, w, space, (uint32_t)(first + i), ci, writable, snapshot);
        if (!snapshot) {
            continue;
        }
        int64_t  err = 0;
        uint32_t u = unit_for_window(space, (uint32_t)(first + i), 0, 1, NONE, &err);
        if (u == NONE) {
            for (uint64_t k = 0; k <= i; k++) { /* nothing of this call stays */
                window_release(c, w0 + (uint32_t)k);
            }
            return err;
        }
        window_attach(c, w, u, 0);
    }
    struct sys_space_info info = {
        .id = { id[0], id[1] },
        .blocks = blocks,
        .rights = (cap->rights & SYS_RIGHT_SNAPSHOT)
                    ? SYS_RIGHT_READ
                    : cap->rights & (SYS_RIGHT_READ | SYS_RIGHT_WRITE),
        .generation = generation,
        .flags = flags,
    };
    memcpy(cell_ram_at(c, s->d), &info, sizeof info);
    return (int64_t)va;
}

int64_t space_op_grow(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->flags & ~SYS_REPORT_DISK_FULL) || (s->c | s->d | s->e | s->f) != 0 || s->b == 0) {
        return SYS_E_INVALID;
    }
    struct cap* cap = cap_lookup(&c->caps, s->a, SYS_OBJ_SPACE);
    if (cap == NULL) {
        return SYS_E_INVALID;
    }
    if ((cap->rights & SYS_RIGHT_WRITE) == 0) {
        return SYS_E_RIGHTS;
    }
    return store_space_grow(object_at(cap->object)->space, s->b, s->flags);
}

/* Check every range and committed leaf before changing a grant or charge.
 * A dirty write over a committed hole only needs to be forgotten. */
int64_t space_op_discard(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->d | s->e | s->f) || !s->c || s->c > SYS_DISCARD_RANGES_MAX)
        return SYS_E_INVALID;
    struct cap* cap = cap_lookup(&c->caps, s->a, SYS_OBJ_SPACE);
    if (!cap)
        return SYS_E_INVALID;
    if (!(cap->rights & SYS_RIGHT_WRITE) || c == bedrock_replicator_cell)
        return SYS_E_RIGHTS;
    if (!cell_in_ram(c, s->b, s->c * sizeof(struct sys_block_range)))
        return SYS_E_BOUNDS;
    uint32_t space = object_at(cap->object)->space;
    uint64_t id[2], blocks, generation, flags;
    store_space_info(space, id, &blocks, &generation, &flags);
    if (flags & SYS_SPACE_DELETING)
        return SYS_E_INVALID;
    uint64_t selected[DISCARD_WORDS] = { 0 }, needed[DISCARD_WORDS] = { 0 };
    if (blocks > SYS_SPACE_BLOCKS_MAX)
        blocks = SYS_SPACE_BLOCKS_MAX;
    uint32_t last = 0, added = 0, removed = 0;
    for (uint32_t i = 0; i < s->c; i++) {
        struct sys_block_range r;
        memcpy(&r, cell_ram_at(c, s->b + (uint64_t)i * sizeof r), sizeof r);
        if (!r.count || r.first < last || r.first >= blocks || r.count > blocks - r.first)
            return SYS_E_INVALID;
        last = r.first + r.count;
        for (uint32_t b = r.first; b < last; b++) {
            if (block_discarded(space, b))
                continue;
            uint64_t pages[PAGE_WORDS];
            if (store_block_pages(space, b, pages) < 0)
                return SYS_E_IO;
            uint64_t bit = SYS_U64(1) << (b % 64);
            uint32_t u = unit_find(space, b);
            if (!pages_none(pages)) {
                needed[b / 64] |= bit;
                if (++added > SPACE_DIRTY_MAX - store_space_state(space)->discarded)
                    return SYS_E_FULL;
            } else if (u == NONE || !units[u].dirt) {
                continue;
            }
            selected[b / 64] |= bit;
            removed += u != NONE && units[u].dirt;
        }
    }
    if (store_space_state(space)->dirty - removed + store_space_state(space)->discarded + added
        > SPACE_DIRTY_MAX)
        return SYS_E_FULL;
    if (!removed && !added)
        return 0;
    discard_windows(space, selected);
    store_space_state(space)->object = cap->object;
    for (uint32_t i = 0; i < DISCARD_WORDS; i++)
        discards[cap->object][i] |= needed[i];
    store_space_state(space)->discarded += added;
    return 0;
}

/* The space's writes not yet committed discarded while capabilities still
 * name it: every dirty unit freed, its shadow an old revision where a
 * snapshot window maps it (unit_detach), as space_discard does at an
 * object's end. Nothing changes when a window maps a dirty unit of it. */
static void space_discard_watched(uint32_t space) {
    for (uint32_t k = 0; k < dirty_count; k++) { /* Bound: the dirty units */
        const struct unit* x = &units[dirty_units[k]];
        if (x->space != space) {
            continue;
        }
        if (x->snapshot || x->shadow_of != NONE) {
            bedrock_die("bug: an old revision or a shadow among the dirty units");
        }
        if (x->maps != 0) {
            return;
        }
    }
    for (uint32_t k = dirty_count;
         k-- > 0;) { /* Bound: the same, from the last, as space_discard */
        uint32_t u = dirty_units[k];
        if (units[u].space != space) {
            continue;
        }
        unit_detach(u);
        unit_clean(u);
        unit_release(u);
        fills.watched++;
    }
    discard_abandon(space);
}

/* Keep uncommitted pages while a live capability outside the replicator
 * can still see them. Snapshot-only handles pin committed revisions and
 * never keep a discarded writer's working copy alive. A message in
 * transit holds its live capability just as a cell does. */
void space_cap_gone(uint32_t object) {
    locked();
    const struct object* o = object_at(object);
    const struct cell*   r = bedrock_replicator_cell;
    if (o->space >= store_space_end()) {
        bedrock_die("bug: a Space object of no space of the store");
    }
    if ((!r && !o->snapshot_holds) || !o->holds
        || !(store_space_state(o->space)->dirty || store_space_state(o->space)->discarded))
    {
        return;
    }
    uint32_t theirs = r ? caps_to(r, object, 0, SYS_RIGHT_SNAPSHOT) : 0;
    if (o->snapshot_holds > o->holds || theirs > o->holds - o->snapshot_holds) {
        bedrock_die("bug: the replicator holds more capabilities to a space than the space counts");
    }
    if (theirs != o->holds - o->snapshot_holds) {
        return; /* a cell holds it, or a message does */
    }
    space_discard_watched(o->space);
}

/* Copy both bounded lists out of cell RAM. Saves the capabilities to
 * consume so their numbers are never fetched from the cell after validation. */
struct commit {
    uint32_t    spaces[SYS_TX_SPACES_MAX + SYS_TX_DELETES_MAX];
    struct cap* consume[SYS_TX_DELETES_MAX];
    uint32_t    count;
    uint32_t    deletes;
    uint32_t    births;
    uint32_t    discarded;
    uint32_t    dirty;
};

static int64_t commit_handles(
    struct cell* c, struct commit* tx, uint64_t ipa, uint32_t count, int deleting, bool unheld) {
    if (count && !cell_in_ram(c, ipa, count * sizeof(int64_t)))
        return SYS_E_BOUNDS;
    for (uint32_t i = 0; i < count; i++) {
        uint64_t h;
        memcpy(&h, cell_ram_at(c, ipa + i * sizeof h), sizeof h);
        struct cap* cap = cap_lookup(&c->caps, h, SYS_OBJ_SPACE);
        if (!cap)
            return SYS_E_INVALID;
        if (!(cap->rights & SYS_RIGHT_WRITE))
            return SYS_E_RIGHTS;
        uint32_t space = object_at(cap->object)->space;
        uint32_t end = tx->count + tx->deletes;
        uint32_t j = 0;
        while (j < end && tx->spaces[j] != space)
            j++;
        if (j < end) {
            if (deleting)
                return SYS_E_INVALID;
            continue; /* publishing twice has always named the space once */
        }
        uint64_t flags = space_flags(space);
        if (flags & SYS_SPACE_DELETING)
            return SYS_E_INVALID;
        if (deleting) {
            if (unheld && object_at(cap->object)->holds != 1)
                return SYS_E_BUSY;
            if (!(flags & SYS_SPACE_DELETABLE)) {
                const struct object* o = object_at(cap->object);
                if (c != bedrock_init_cell || !o->retiring_root || cap->rights != SYS_RIGHT_WRITE)
                    return SYS_E_INVALID;
                if (o->holds != 1)
                    return SYS_E_BUSY;
            }
            tx->consume[tx->deletes++] = cap;
        } else {
            tx->count++;
            tx->discarded += store_space_state(space)->discarded;
            tx->dirty += store_space_state(space)->dirty + store_space_state(space)->discarded;
            tx->births += (flags & SYS_SPACE_NEW) && store_space_owner(space) != STORE_NO_OWNER;
        }
        tx->spaces[end] = space;
    }
    return 0;
}

/* ---- Opening and closing windows (docs/m2.md 3) ----------------------- */

/* Unit u dirty, for a store of cell c's about to land in it: when it is
 * clean, its shadow taken first if it has none, the block as committed,
 * none when no unit of its kind is free, and the commit hashes; and the
 * unit charged to c's share. A unit dirty already is charged already. */
static bool unit_dirty(struct cell* c, uint32_t u) {
    if (units[u].snaps != 0) {
        bedrock_die("bug: a store under snapshot windows"); /* the writable window split them off */
    }
    if (units[u].dirt) {
        return true;
    }
    if (block_discarded(units[u].space, units[u].index)) {
        /* A sparse overwrite must also clear committed pages absent from
         * the new working copy. Keep its old descriptor for the diff. */
        if (units[u].shadow != NONE)
            memcpy(&nodes[u], &nodes[units[u].shadow], sizeof nodes[u]);
        else if (store_block_read(units[u].space, units[u].index, staged, &nodes[u]) < 0)
            return false;
        discard_forget(units[u].space, units[u].index);
    } else if (units[u].shadow == NONE) {
        (void)unit_shadow(u, 0);
    }
    unit_charge(c, u);
    return true;
}

/* Whether a store through window win of cell c is refused: c's share
 * holds SYS_DIRTY_SHARE units of the block's kind dirty already, or the
 * space already has SPACE_DIRTY_MAX dirty and discarded blocks together
 * and this block has no place in the transaction yet.
 * Asked before a load, so that a refused store loads nothing; the table
 * asked for a unit another window loaded only at a full share or space. */
static int dirt_refused(struct cell* c, const struct window* win) {
    if (cell_share(c)->dirty[block_small(win->index)] < SYS_DIRTY_SHARE
        && (store_space_state(win->space)->dirty + store_space_state(win->space)->discarded
                < SPACE_DIRTY_MAX
            || block_discarded(win->space, win->index)))
    {
        return 0;
    }
    uint32_t u = win->unit != NONE ? win->unit : unit_find(win->space, win->index);
    return u == NONE || !units[u].dirt;
}

/* Window w of cell c, writable, with a unit, after a store to it: its
 * block dirty, its grant writable. */
static enum space_access window_open(struct cell* c, uint32_t w) {
    struct window* win = &c->windows[w];
    if (win->unit == NONE || (win->flags & WINDOW_WRITABLE) == 0) {
        bedrock_die("bug: a window opened with no unit, or not writable");
    }
    if ((win->flags & WINDOW_OPEN) != 0) {
        return SPACE_ACCESS_AGAIN; /* The grant may already be writable. */
    }
    if (!unit_dirty(c, win->unit))
        return SPACE_ACCESS_UNREADABLE;
    win->flags |= WINDOW_OPEN;
    window_update(c, w);
    return SPACE_ACCESS_AGAIN;
}

/* The unit cell c's next fill leaves alone: the one the window its last
 * fill gave a unit to maps now, or NONE when that window has none, its
 * unit evicted, or is free (window_release). */
static uint32_t cell_keep(const struct cell* c) {
    if (c->space_keep == 0) {
        return NONE;
    }
    if (c->space_keep > SYS_SPACE_WINDOWS || c->windows[c->space_keep - 1].space == NONE) {
        bedrock_die("bug: a cell's last fill names a window it does not have"); /* window_release */
    }
    return c->windows[c->space_keep - 1].unit;
}

/* The first access to window w of cell c since it was mapped or its unit
 * was evicted (docs/project.md 10): the block's unit found or loaded,
 * split from snapshot windows that share it when the window is writable
 * (unit_for_window; docs/snapshots.md 2 had that at the map), and the
 * grant made, writable with the block dirty when the access is a store,
 * so that a first store is one exit as before. The block's load never
 * evicts the unit of the window the cell's previous fill gave one to
 * (cell_keep): an access across the boundary of two windows faults at
 * each in turn and runs once both have memory, so the second taking the
 * first's unit would have it fault for ever where the pool has one unit
 * to give. The split's shadow may evict it, keeping only the block's own
 * unit (unit_shadow): the first window then faults once more and its load
 * keeps the second's, so the access runs a load later, or the cell ends
 * there when that was the last unit to give. Space grants are non-executable. */
static enum space_access window_fill(struct cell* c, uint32_t w, int store) {
    struct window* win = &c->windows[w];
    uint64_t       start = bedrock_now_ns();
    int            writable = (win->flags & WINDOW_WRITABLE) != 0;
    uint32_t       keep = cell_keep(c);
    int64_t        err = 0;
    uint32_t       u = unit_for_window(win->space, win->index, writable, 0, keep, &err);
    if (u == NONE) {
        return err == SYS_E_IO ? SPACE_ACCESS_UNREADABLE : SPACE_ACCESS_NO_UNIT;
    }
    if (store && !unit_dirty(c, u)) {
        if (units[u].maps == 0)
            unit_idle(u);
        return SPACE_ACCESS_UNREADABLE;
    }
    window_attach(c, w, u, store);
    c->space_keep = w + 1;
    uint64_t ns = bedrock_now_ns() - start;
    fills.fills++;
    fills.fill_ns += ns;
    fills.fill_most = ns > fills.fill_most ? ns : fills.fill_most;
    return SPACE_ACCESS_AGAIN;
}

/* ---- An access that left the cell (docs/m2.md 3, docs/m3.md 4) ---------- */

/* The window that holds ipa, or SYS_SPACE_WINDOWS when none does. */
static uint32_t window_of(const struct cell* c, uint64_t va) {
    uint64_t base = va & ~(SYS_BLOCK_SIZE - 1);
    for (uint32_t w = 0; w < c->space_window_top; w++) {
        if (c->windows[w].space != NONE && c->windows[w].va == base) {
            return w;
        }
    }
    return SYS_SPACE_WINDOWS;
}

/* Bedrock never completes a cell's load or store itself: it gives the window
 * that faulted its memory and the instruction runs again, on the cell's
 * own core, as the one access or the several that it is there. ipa is
 * where the access faulted, not where it starts: an access across the
 * boundary of two windows faults at the first byte of the second when the
 * first has memory, and once for each when neither has, and the two need
 * not be neighbours in IPA. So only the window that holds ipa is looked
 * at, and no length is. */
enum space_access space_store(struct cell* c, uint64_t ipa) {
    locked();
    uint32_t w = window_of(c, ipa);
    if (w == SYS_SPACE_WINDOWS || c->windows[w].space == NONE
        || (c->windows[w].flags & WINDOW_WRITABLE) == 0)
    {
        return SPACE_ACCESS_DEAD;
    }
    if (dirt_refused(c, &c->windows[w])) {
        return SPACE_ACCESS_LIMIT;
    }
    if (c->windows[w].unit == NONE) {
        return window_fill(c, w, 1);
    }
    return window_open(c, w);
}

int64_t space_op_prepare(struct cell* c, const struct sys_slot* s) {
    if ((s->b != 0 && s->b != SYS_RIGHT_READ) || (s->c | s->d | s->e | s->f)
        || s->a % SYS_BLOCK_SIZE)
        return SYS_E_INVALID;
    switch (s->b == SYS_RIGHT_READ ? space_load(c, s->a) : space_store(c, s->a)) {
        case SPACE_ACCESS_AGAIN:      return 0;
        case SPACE_ACCESS_DEAD:       return SYS_E_INVALID;
        case SPACE_ACCESS_NO_UNIT:
        case SPACE_ACCESS_LIMIT:      return SYS_E_FULL;
        case SPACE_ACCESS_UNREADABLE: return SYS_E_IO;
    }
    bedrock_die("space: unknown window preparation outcome");
}

enum space_access space_load(struct cell* c, uint64_t ipa) {
    locked();
    uint32_t w = window_of(c, ipa);
    if (w == SYS_SPACE_WINDOWS || c->windows[w].space == NONE) {
        return SPACE_ACCESS_DEAD;
    }
    if (c->windows[w].unit == NONE) {
        return window_fill(c, w, 0);
    }
    return SPACE_ACCESS_AGAIN;
}

/* The rest of SPACE_ACCESS_LIMIT's line for a store of cell c into a
 * block of space, of the small kind or not: the share that refused it, or
 * the space's transaction bound (dirt_refused). */
static void say_limit(const struct cell* c, uint32_t space, int small) {
    const struct share* share = &bedrock_cell(c->charged)->share;
    if (share->dirty[small] < SYS_DIRTY_SHARE) {
        print_str(
            BEDROCK_STDERR, " is clean, and a store would exceed the space's COMMIT limit of ");
        print_u64(BEDROCK_STDERR, SPACE_DIRTY_MAX);
        print_str(BEDROCK_STDERR, " blocks (");
        print_u64(BEDROCK_STDERR, store_space_state(space)->dirty);
        print_str(BEDROCK_STDERR, " dirty, ");
        print_u64(BEDROCK_STDERR, store_space_state(space)->discarded);
        print_str(BEDROCK_STDERR, " staged for discard)\n");
        return;
    }
    print_str(BEDROCK_STDERR, " is clean, and a store would make one ");
    print_str(BEDROCK_STDERR, small ? "small" : "huge");
    print_str(
        BEDROCK_STDERR,
        " unit more hold writes not yet committed than the share of the cells"
        " charged to slot ");
    print_u64(BEDROCK_STDERR, c->charged);
    print_str(BEDROCK_STDERR, ", SYS_DIRTY_SHARE, ");
    print_u64(BEDROCK_STDERR, SYS_DIRTY_SHARE);
    print_str(BEDROCK_STDERR, " of each kind: they hold ");
    print_u64(BEDROCK_STDERR, share->dirty[0]);
    print_str(BEDROCK_STDERR, " huge and ");
    print_u64(BEDROCK_STDERR, share->dirty[1]);
    print_str(BEDROCK_STDERR, " small\n");
}

/* The rest of SPACE_ACCESS_NO_UNIT's line for a first access of cell c to
 * a block of the small kind or not: what holds the kind's units. A walk of
 * every unit of the kind, once, where the cell ends. */
static void say_no_unit(const struct cell* c, int small) {
    uint32_t dirty = 0;
    uint32_t pinned = 0;
    uint32_t free = 0;
    uint32_t held = 0;  /* free, and no block's while a busy VM may map them (unit_marked) */
    uint32_t clean = 0; /* evictable: the cell's kept one, or ones the room refused */
    uint32_t kept = 0;
    for (uint32_t u = kind_first(small); u < kind_end(small); u++) { /* Bound: the kind */
        if (units[u].space == NONE) {
            free++;
            held += small && unit_marked(u);
        } else if (units[u].dirt) {
            dirty++;
        } else if (unit_evictable(u)) {
            clean++;
            kept += u == cell_keep(c);
        } else {
            pinned++;
        }
    }
    print_str(BEDROCK_STDERR, " found no unit of the block pool to load it into: of the ");
    print_u64(BEDROCK_STDERR, kind_end(small) - kind_first(small));
    print_str(BEDROCK_STDERR, small ? " small units, " : " huge units, ");
    print_u64(BEDROCK_STDERR, dirty);
    print_str(BEDROCK_STDERR, " hold writes not yet committed, ");
    print_u64(BEDROCK_STDERR, pinned);
    print_str(BEDROCK_STDERR, " are pinned by snapshots or are shadows, ");
    print_u64(BEDROCK_STDERR, clean);
    print_str(BEDROCK_STDERR, " are clean, ");
    print_u64(BEDROCK_STDERR, kept);
    print_str(BEDROCK_STDERR, " of them the block of the cell's last first access, ");
    print_u64(BEDROCK_STDERR, free);
    print_str(BEDROCK_STDERR, " are free");
    if (held != 0) {
        print_str(BEDROCK_STDERR, ", ");
        print_u64(BEDROCK_STDERR, held);
        print_str(BEDROCK_STDERR, " of them held back while a VM that may map them is busy");
    }
    if (free != held || clean > kept) {
        print_str(BEDROCK_STDERR, ", and the machine's memory has no room for another");
    }
    print_str(BEDROCK_STDERR, "\n");
}

const char* space_access_say(const struct cell* c, uint64_t ipa, enum space_access why) {
    locked();
    uint32_t w = window_of(c, ipa);
    if (w == SYS_SPACE_WINDOWS || c->windows[w].space == NONE
        || (why != SPACE_ACCESS_NO_UNIT && why != SPACE_ACCESS_UNREADABLE
            && why != SPACE_ACCESS_LIMIT))
    {
        bedrock_die("bug: a refused access said of no window, or not refused");
    }
    const struct window* win = &c->windows[w];
    uint64_t             id[2];
    uint64_t             blocks;
    uint64_t             generation;
    uint64_t             flags;
    store_space_info(win->space, id, &blocks, &generation, &flags);
    print_str(BEDROCK_STDERR, "block ");
    print_u64(BEDROCK_STDERR, win->index);
    print_str(BEDROCK_STDERR, " of space ");
    print_id(id);
    switch (why) {
        case SPACE_ACCESS_UNREADABLE:
            print_str(BEDROCK_STDERR, " cannot be read here, which the store said\n");
            return "Space block could not be read";
        case SPACE_ACCESS_LIMIT:
            say_limit(c, win->space, block_small(win->index));
            return "Space dirty block limit reached";
        case SPACE_ACCESS_NO_UNIT:
            say_no_unit(c, block_small(win->index));
            return "No memory available for the space block";
        case SPACE_ACCESS_AGAIN:
        case SPACE_ACCESS_DEAD:  bedrock_die("bug: a refused access said of no refusal");
    }
    bedrock_die("bug: unknown space access refusal");
}

/* Every open window onto these spaces closes, in every cell, before the
 * blocks are hashed: a cell storing to one on another core then faults
 * into the lock and waits for the commit (docs/m3.md 4), so a revision's
 * bytes are the block's at the close, and the next store is an exit
 * again. A load in the gap between the window's old grant and its new
 * one is what space_load answers. */
static void commit_close(const uint32_t* spaces, uint32_t n) {
    for (uint32_t k = 0; k < bedrock_cell_count; k++) { /* Bound: the slots, "The walks" above */
        struct cell* c = bedrock_cell(k);
        for (uint32_t w = 0; w < c->space_window_top; w++) {
            struct window* win = &c->windows[w];
            if (win->unit == NONE || (win->flags & WINDOW_OPEN) == 0) {
                continue;
            }
            for (uint32_t i = 0; i < n; i++) {
                if (spaces[i] == win->space) {
                    win->flags &= (uint16_t)~WINDOW_OPEN;
                    window_update(c, w);
                    break;
                }
            }
        }
    }
}

/* ---- COMMIT ------------------------------------------------------------- */

/* A dirty block a COMMIT writes: its unit, keyed by its space and its
 * index, so that sorted by the key the transaction's writes come as the
 * store takes them, space by space, each space's blocks in increasing
 * order (store_tx_write). */
struct commit_block {
    uint64_t key;
    uint32_t unit;
    uint32_t unchanged; /* proved equal to the committed block on a low-space retry */
};

static struct commit_block commit_blocks[OSTORE_TX_BLOCKS_MAX]; /* a transaction's at the most */

static void commit_sift(struct commit_block* a, uint32_t root, uint32_t n) {
    for (uint32_t k = 0; k < 32; k++) { /* Bound: the depth of a heap of the list's size */
        uint32_t c = 2 * root + 1;
        if (c >= n) {
            return;
        }
        if (c + 1 < n && a[c + 1].key > a[c].key) {
            c++;
        }
        if (a[root].key >= a[c].key) {
            return;
        }
        struct commit_block x = a[root];
        a[root] = a[c];
        a[c] = x;
        root = c;
    }
}

/* Heapsort by key: no recursion, n log n. */
static void commit_sort(struct commit_block* a, uint32_t n) {
    for (uint32_t i = n / 2; i-- > 0;) {
        commit_sift(a, i, n);
    }
    for (uint32_t end = n; end > 1; end--) {
        struct commit_block x = a[0];
        a[0] = a[end - 1];
        a[end - 1] = x;
        commit_sift(a, 0, end - 1);
    }
}

/* Pass 1: the dirty units of these spaces, the blocks the transaction
 * writes, into commit_blocks in the order the store takes them. Their
 * count, which is the sum of the spaces' counts of dirty units that
 * space_op_commit held to one transaction's before it closed anything. */
static uint32_t commit_list(const uint32_t* spaces, uint32_t n) {
    uint32_t count = 0;
    for (uint32_t k = 0; k < dirty_count; k++) { /* Bound: the dirty units */
        uint32_t u = dirty_units[k];
        if (units[u].space == NONE || !units[u].dirt) {
            bedrock_die("bug: a free or clean unit among the dirty");
        }
        for (uint32_t i = 0; i < n; i++) {
            if (spaces[i] == units[u].space) {
                if (count == OSTORE_TX_BLOCKS_MAX) {
                    bedrock_die("bug: a COMMIT's dirty blocks past its spaces' counts");
                }
                uint64_t key = (uint64_t)units[u].space << 32 | units[u].index;
                commit_blocks[count++] = (struct commit_block){ key, u, 0 };
                break;
            }
        }
    }
    for (uint32_t i = 0; i < n; i++) {
        uint32_t space = spaces[i];
        if (!store_space_state(space)->discarded)
            continue;
        const uint64_t* bits = discards[store_space_state(space)->object];
        for (uint32_t j = 0; j < DISCARD_WORDS; j++) {
            for (uint64_t word = bits[j]; word; word &= word - 1) {
                uint32_t b = j * 64 + (uint32_t)__builtin_ctzll(word);
                if (count == OSTORE_TX_BLOCKS_MAX)
                    bedrock_die("bug: too many blocks in an admitted COMMIT");
                commit_blocks[count++] =
                    (struct commit_block){ (uint64_t)space << 32 | b, NONE, 0 };
            }
        }
    }
    commit_sort(commit_blocks, count);
    return count;
}

/* Classify the current bytes with writable windows closed. A restored
 * block can still be dirty, and an all-zero block needs no data pages. */
enum commit_content { COMMIT_DATA, COMMIT_CLEAR, COMMIT_SAME };

static enum commit_content commit_content(uint32_t u) {
    uint64_t nonzero[PAGE_WORDS], stored[PAGE_WORDS];
    unit_pages_held(u, nonzero);
    store_node_pages(&nodes[u], stored);
    if (pages_none(nonzero))
        return pages_none(stored) ? COMMIT_SAME : COMMIT_CLEAR;
    if (memcmp(nonzero, stored, sizeof stored))
        return COMMIT_DATA;
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        if (!(nonzero[i / 64] & (SYS_U64(1) << (i % 64))))
            continue;
        const uint8_t* page = unit_pages(u) + (uint64_t)i * SYS_PAGE_SIZE;
        uint8_t        hash[SHA256_SIZE];
        sha256(page, SYS_PAGE_SIZE, hash);
        if (memcmp(hash, nodes[u].hash[i], sizeof hash))
            return COMMIT_DATA;
    }
    return COMMIT_SAME;
}

/* A full reservation avoids scanning blocks on the usual path. On a
 * refusal, reserve just the writes needed, including the cleared blocks'
 * ancestors and record changes. Both checks precede any write or cleanup. */
static int64_t commit_begin(const struct commit* tx, struct ostore_tx_size full, bool room) {
    uint32_t count = tx->dirty;
    if (room && (count == 0 || store_tx_begin(full) == 0))
        return 0;
    if (!count)
        return SYS_E_FULL;
    struct ostore_tx_size size = { 0 };
    for (uint32_t k = 0; k < count; k++) {
        uint32_t            u = commit_blocks[k].unit;
        enum commit_content content = u == NONE ? COMMIT_CLEAR : commit_content(u);
        commit_blocks[k].unchanged = content == COMMIT_SAME;
        if (content != COMMIT_SAME)
            store_tx_count(
                &size,
                (uint32_t)(commit_blocks[k].key >> 32),
                (uint32_t)commit_blocks[k].key,
                content == COMMIT_DATA);
    }
    if (size.blocks == 0) {
        /* Submit one unchanged block to advance the generation. Its data,
         * node and record all stay as they were. */
        commit_blocks[0].unchanged = 0;
        uint32_t u = commit_blocks[0].unit;
        store_tx_count(&size, units[u].space, units[u].index, false);
    }
    if (!store_commit_room(size, tx->births, tx->deletes))
        return SYS_E_FULL;
    return store_tx_begin(size);
}

/* Pass 2: every block of the list written, in its order; the room was
 * taken at the begin. A unit nothing maps is free after. */
static void commit_write(uint32_t count) {
    for (uint32_t k = 0; k < count; k++) {
        uint32_t u = commit_blocks[k].unit;
        if (u == NONE) {
            uint32_t space = (uint32_t)(commit_blocks[k].key >> 32);
            uint32_t index = (uint32_t)commit_blocks[k].key;
            store_tx_discard(space, index);
            u = unit_find(space, index);
            if (u != NONE) {
                if (units[u].snaps) {
                    unit_pin(u);
                } else {
                    unit_detach(u);
                    store_zero_node(&nodes[u]);
                }
            }
            discard_forget(space, index);
            continue;
        }
        struct unit* unit = &units[u];
        if (!commit_blocks[k].unchanged) {
            uint32_t s = unit->shadow;
            uint64_t held[PAGE_WORDS]; /* a small unit's: what it or its shadow may hold */
            if (unit_small(u)) {
                /* A write replacing a pending discard may have no shadow
                 * and its live pages began as zeros over committed data. */
                store_node_pages(&nodes[u], held);
                pages_present(unit_pages(u), held);
                if (s != NONE) {
                    pages_present(unit_pages(s), held);
                }
            }
            store_tx_write(
                unit->space,
                unit->index,
                unit_pages(u),
                &nodes[u],
                s == NONE ? NULL : unit_pages(s),
                unit_small(u) ? held : NULL);
        }
        unit_detach(u); /* the shadow freed, or pinned as the old revision */
        unit_clean(u);
        if (unit->maps == 0) {
            unit_release(u);
        }
    }
}

/* Every handle with a snapshot window onto one of these spaces hears that
 * the space committed (docs/kvr.md 2): one REVISION per such handle per
 * cell, naming it, so that a cell holding a watch and a session on one
 * space hears for each, and keys what it does by the handle. A cell's
 * windows are noted first and the cell is delivered to once, so that a
 * handle of two windows is told once (cell_revision). */
static void revision_notify(const uint32_t* spaces, uint32_t n, uint64_t generation) {
    for (uint32_t k = 0; k < bedrock_cell_count; k++) { /* Bound: the slots, "The walks" above */
        struct cell* c = bedrock_cell(k);
        int          told = 0;
        for (uint32_t w = 0; w < c->space_window_top; w++) {
            struct window* win = &c->windows[w];
            if (win->unit == NONE || (win->flags & WINDOW_SNAPSHOT) == 0) {
                continue;
            }
            for (uint32_t i = 0; i < n; i++) {
                if (spaces[i] == win->space) {
                    told |= cell_revision(c, win->cap, generation);
                    break;
                }
            }
        }
        if (told) {
            cell_deliver(c);
        }
    }
}

/* The walk also unlinks descendants outside a cell commit. A watch has a
 * snapshot window. REVISION makes its next open observe the unlink. */
void space_watch_unlinked(uint32_t space) {
    struct cell* c = bedrock_replicator_cell;
    int          told = 0;
    for (uint32_t w = 0; w < c->space_window_top; w++) {
        struct window* win = &c->windows[w];
        if (win->space == space && (win->flags & WINDOW_SNAPSHOT))
            told |= cell_revision(c, win->cap, store_flush_target());
    }
    if (told)
        cell_deliver(c);
}

/* A run's fork is anonymous and lives while held. It can publish writes
 * and own spaces during that run, but its record is never born. */
static int needs_birth(uint32_t space) {
    return (space_flags(space) & SYS_SPACE_NEW) && store_space_owner(space) != STORE_NO_OWNER;
}

static int64_t commit_check(struct cell* c, const struct sys_slot* s, struct commit* tx) {
    memset(tx, 0, sizeof *tx);
    int64_t r = commit_handles(c, tx, s->a, (uint32_t)s->b, 0, false);
    if (r < 0)
        return r;
    r = commit_handles(c, tx, s->c, (uint32_t)s->d, 1, (s->flags & SYS_COMMIT_UNHELD) != 0);
    if (r < 0)
        return r;
    if (tx->dirty > OSTORE_TX_BLOCKS_MAX)
        return SYS_E_FULL;
    for (uint32_t i = 0; i < tx->count; i++) {
        if (!needs_birth(tx->spaces[i]))
            continue;
        uint32_t owner = (uint32_t)store_space_owner(tx->spaces[i]);
        uint64_t flags = space_flags(owner);
        if (flags & SYS_SPACE_DELETING)
            return SYS_E_INVALID;
        if (flags & SYS_SPACE_NEW) {
            int64_t object = object_find_space(owner);
            /* Last close can leave a NEW owner indexed until a flush. */
            if (object < 0 || object_at((uint32_t)object)->start_root)
                return SYS_E_INVALID;
        }
        uint32_t j = 0;
        uint32_t end = tx->count + tx->deletes;
        while (j < end && tx->spaces[j] != owner)
            j++;
        if (j >= tx->count && (j < end || needs_birth(owner)))
            return SYS_E_INVALID;
    }
    return 0;
}

/* All metadata was admitted together. Birth owners first. Mark every
 * retirement before closing any handle, since a last close steps the walk. */
static void commit_metadata(struct cell* c, const struct commit* tx) {
    uint32_t left = tx->births;
    for (uint32_t turn = 0; turn < tx->count && left; turn++) {
        for (uint32_t i = 0; i < tx->count; i++) {
            uint32_t space = tx->spaces[i];
            if (!needs_birth(space) || needs_birth((uint32_t)store_space_owner(space)))
                continue;
            if (store_space_born(space) < 0)
                bedrock_die("store: admitted birth failed");
            left--;
        }
    }
    if (left)
        bedrock_die("store: an admitted birth has no owner");
    for (uint32_t i = 0; i < tx->deletes; i++) {
        if (store_space_delete(tx->spaces[tx->count + i]) < 0)
            bedrock_die("store: admitted unlink failed");
    }
    for (uint32_t i = 0; i < tx->deletes; i++)
        cell_cap_close(c, tx->consume[i]);
}

int64_t space_op_commit(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->e | s->f)
        || (s->flags & ~(uint32_t)(SYS_COMMIT_SYNC | SYS_COMMIT_UNHELD | SYS_REPORT_DISK_FULL))
        || ((s->flags & SYS_COMMIT_UNHELD) && !s->d) || s->b > SYS_TX_SPACES_MAX
        || s->d > SYS_TX_DELETES_MAX || !(s->b | s->d))
        return SYS_E_INVALID;
    struct commit         tx;
    struct ostore_tx_size full;
    bool                  room = false;
    for (unsigned attempt = 0; attempt < 2; attempt++) {
        int64_t r = commit_check(c, s, &tx);
        if (r < 0)
            return r;
        full = ostore_tx_full(tx.dirty);
        full.data -= tx.discarded;
        full.nodes -= tx.discarded; /* a discarded leaf allocates no node */
        room = store_commit_room(full, tx.births, tx.deletes);
        if (room || attempt)
            break;
        (void)bedrock_flush_wait(); /* releases the lock: validate both lists again */
    }
    commit_close(tx.spaces, tx.count);
    uint32_t revisions = commit_list(tx.spaces, tx.count);
    if (revisions != tx.dirty)
        bedrock_die("bug: COMMIT dirty count changed under the lock");
    if (commit_begin(&tx, full, room) < 0)
        return s->flags & SYS_REPORT_DISK_FULL ? SYS_E_DISK_FULL : SYS_E_FULL;
    commit_write(revisions);
    int64_t generation = store_tx_end();
    commit_metadata(c, &tx);
    if (!revisions && (tx.births || tx.deletes))
        generation = (int64_t)store_flush_target();
    revision_notify(tx.spaces, tx.count, (uint64_t)generation);
    if (s->flags & SYS_COMMIT_SYNC)
        generation = (int64_t)bedrock_flush_wait();
    else if (revisions || tx.births || tx.deletes)
        bedrock_flush_later(c);
    return generation;
}

/* ---- The heap --------------------------------------------------------- */

/* An id the next boot derives again: the first 16 bytes of the SHA-256 of
 * salt (with its NUL), the binary path and extra_size bytes of extra.
 * An id alone grants no access. Ordinary cells open an owned space through
 * a handle to its owner (docs/store_plan.md 13). */
static void derived_id(
    const char* salt,
    uint64_t    salt_size,
    const char* path,
    const void* extra,
    uint64_t    extra_size,
    uint64_t    id[2]) {
    uint8_t  in[4096];
    uint64_t n = salt_size;
    memcpy(in, salt, n);
    uint64_t i = 0;
    while (n < sizeof in - extra_size && path[i] != 0) {
        in[n++] = (uint8_t)path[i++];
    }
    if (path[i] != 0) {
        bedrock_die("a binary path too long for a derived id");
    }
    if (extra_size != 0) {
        memcpy(in + n, extra, extra_size);
        n += extra_size;
    }
    uint8_t h[SHA256_SIZE];
    sha256(in, n, h);
    memcpy(id, h, 2 * sizeof(uint64_t));
}

/* The id of the space of that kind under the name: the one derivation
 * every boot, every spawn and every check share. */
static void boot_space_id(const char* path, int kind, uint64_t id[2]) {
    static const char heap_salt[] = "garden heap";
    static const char store_salt[] = "garden store";
    static const char private_salt[] = "garden private store";
    switch (kind) {
        case SYS_SPACE_OPEN_HEAP:
            derived_id(heap_salt, sizeof heap_salt, path, NULL, 0, id);
            return;
        case SYS_SPACE_OPEN_DEFAULT_STORE:
            derived_id(store_salt, sizeof store_salt, path, NULL, 0, id);
            return;
        case SYS_SPACE_OPEN_PRIVATE_STORE:
            derived_id(private_salt, sizeof private_salt, path, NULL, 0, id);
            return;
        default: bedrock_die("bug: a boot space of no kind");
    }
}

static void table_root(const char* name, uint64_t id[2]) {
    static const char salt[] = "garden table root";
    derived_id(salt, sizeof salt, name, NULL, 0, id);
}

void space_table_id(const uint64_t parent[2], const char* word, uint64_t id[2]) {
    static const char salt[] = "garden spawned table";
    derived_id(salt, sizeof salt, word, parent, 2 * sizeof(uint64_t), id);
}

static const uint32_t root_rights = SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DELEGATE;

static int64_t replicator_busy(const char* name) {
    print_str(BEDROCK_STDERR, "bedrock: ");
    print_str(BEDROCK_STDERR, name);
    print_str(
        BEDROCK_STDERR,
        ": not started: the replicator writes its heap or store for a moment: ask again "
        "(docs/kvr.md 2)\n");
    return SYS_E_BUSY;
}

/* Resolve a label-derived root under the lock. The boot starter has no
 * cell table. Its roots are born immediately, init's at a successful start. */
static int64_t label_space(struct cell* init, const char* name, int kind) {
    uint64_t privacy = kind == SYS_SPACE_OPEN_PRIVATE_STORE ? SYS_SPACE_PRIVATE : 0;
    uint64_t id[2];
    boot_space_id(name, kind, id);
    if (!(id[0] | id[1]) || boot_space_is(id))
        return SYS_E_INVALID;
    /* Unlink and create can each need one flush. A wait can release the
     * lock: look up the id, object and room again before each attempt. */
    for (uint32_t attempt = 0; attempt < 3; attempt++) {
        int64_t space = store_space_lookup(id);
        int64_t object = space < 0 ? -1 : object_find_space((uint32_t)space);
        int64_t r = 0;
        if (space >= 0) {
            uint64_t flags = space_flags((uint32_t)space);
            if (store_space_owner((uint32_t)space) != STORE_NO_OWNER
                || (flags & SYS_SPACE_PRIVATE) != privacy)
                return SYS_E_INVALID;
            if (flags & SYS_SPACE_NEW) {
                if (object >= 0)
                    return object_at((uint32_t)object)->start_root ? SYS_E_BUSY : SYS_E_INVALID;
                r = store_space_delete((uint32_t)space);
                if (r == 0) {
                    bedrock_flush_due();
                    space = -1;
                }
            } else if (init && replicator_writes((uint32_t)space)) {
                return replicator_busy(name);
            }
        }
        if (r == 0) {
            if (init && ((object < 0 && !objects_room(NULL, 1)) || cell_cap_reserve(init, 1) < 0))
                return SYS_E_FULL;
            if (space >= 0)
                return space;
            r = store_space_create(id, 1, (init ? SYS_SPACE_NEW : 0) | privacy, STORE_NO_OWNER);
        }
        if (r != SYS_E_FULL || attempt == 2 || store_flush_target() == store_flushed())
            return r;
        if (init)
            (void)bedrock_flush_wait();
        else
            (void)store_flush(); /* before the flush thread starts */
    }
    bedrock_die("bug: label lookup exceeded its flush bound");
}

/* Only the booted init selects ownerless records by label. Check the full
 * index before creation: anonymous forks and pending roots occupy ids. */
static int64_t open_root(struct cell* c, const struct sys_slot* s) {
    uint64_t kind = s->d & ~(uint64_t)SYS_SPACE_OPEN_RETIRE;
    if (c != bedrock_init_cell
        || (kind != SYS_SPACE_OPEN_HEAP && kind != SYS_SPACE_OPEN_DEFAULT_STORE
            && s->d != SYS_SPACE_OPEN_PRIVATE_STORE)
        || !s->c || s->c >= SYS_BOOT_PATH_MAX)
        return SYS_E_INVALID;
    struct cap* instance = cap_lookup(&c->caps, s->a, SYS_OBJ_INSTANCE);
    if (!instance)
        return SYS_E_INVALID;
    if (!(instance->rights & SYS_RIGHT_WRITE))
        return SYS_E_RIGHTS;
    if (!cell_in_ram(c, s->b, s->c))
        return SYS_E_BOUNDS;
    char name[SYS_BOOT_PATH_MAX];
    memcpy(name, cell_ram_at(c, s->b), s->c);
    for (uint32_t i = 0; i < s->c; i++)
        if (!name[i])
            return SYS_E_INVALID;
    name[s->c] = 0;
    if (s->d & SYS_SPACE_OPEN_RETIRE) {
        uint64_t id[2];
        boot_space_id(name, (int)kind, id);
        int64_t space = store_space_find(id);
        if (space < 0 || boot_space_is(id) || store_space_owner((uint32_t)space) != STORE_NO_OWNER
            || (space_flags((uint32_t)space) & (SYS_SPACE_NEW | SYS_SPACE_PRIVATE)))
            return SYS_E_INVALID;
        if (object_find_space((uint32_t)space) >= 0)
            return SYS_E_BUSY;
        int64_t h = new_handle(c, (uint32_t)space, SYS_RIGHT_WRITE, PAYER_BEDROCK);
        if (h >= 0)
            object_at(cap_lookup(&c->caps, (uint64_t)h, SYS_OBJ_SPACE)->object)->retiring_root =
                true;
        return h;
    }
    int64_t space = label_space(c, name, (int)kind);
    if (space < 0)
        return space;
    int64_t h = new_handle(c, (uint32_t)space, root_rights, PAYER_BEDROCK);
    if (h < 0)
        bedrock_die("bug: no room for a preflighted start root");
    struct object* o = object_at(cap_lookup(&c->caps, (uint64_t)h, SYS_OBJ_SPACE)->object);
    o->start_root = (space_flags((uint32_t)space) & SYS_SPACE_NEW) != 0;
    if (s->d == SYS_SPACE_OPEN_DEFAULT_STORE) {
        table_root(name, o->table_root);
        o->labelled_store = true;
    }
    return h;
}

static struct space_grant grant_for(uint32_t space, uint32_t rights) {
    return (struct space_grant){ space, rights, store_space_incarnation(space) };
}

int64_t space_start_check(uint32_t heap, uint32_t store, const char* name) {
    const struct object* h = object_at(heap);
    const struct object* s = object_at(store);
    if (space_deleting(h->space) || space_deleting(s->space))
        return SYS_E_INVALID;
    if (replicator_writes(h->space) || replicator_writes(s->space))
        return replicator_busy(name);
    uint32_t births = (uint32_t)h->start_root + (uint32_t)s->start_root;
    return store_commit_room((struct ostore_tx_size){ 0 }, births, 0) ? 0 : SYS_E_FULL;
}

static void start_birth(struct object* o) {
    if (o->start_root) {
        if (store_space_born(o->space) < 0)
            bedrock_die("store: no room for an admitted start root birth");
        o->start_root = false;
        bedrock_flush_due();
    }
}

void space_start_move(struct cell* parent, struct cell* c, struct cap* heap, struct cap* store) {
    struct object* h = object_at(heap->object);
    struct object* s = object_at(store->object);
    start_birth(h);
    start_birth(s);
    c->program_heap = grant_for(h->space, heap->rights);
    c->program_store = grant_for(s->space, store->rights);
    c->spawn_owner = c->program_store;
    c->original_chain =
        s->labelled_store && !memcmp(s->table_root, c->spawn_root, sizeof c->spawn_root);
    cell_set_heap(c, cell_cap_move(parent, heap, c));
    cell_set_store(c, cell_cap_move(parent, store, c));
}

/* The store's index of that space, or -1 when the store has none yet. */
static int64_t boot_space_find(const char* path, int kind) {
    locked();
    uint64_t id[2];
    boot_space_id(path, kind, id);
    return store_space_find(id);
}

uint64_t space_heap_fresh(int64_t space) {
    return space >= 0 && unit_find((uint32_t)space, 0) != NONE ? 0 : SYS_BLOCK_SIZE;
}

int64_t space_boot_heap_find(const char* path) {
    return boot_space_find(path, SYS_SPACE_OPEN_HEAP);
}

/* The replicator's capabilities with WRITE to the space object obj: those
 * its SPACE_OPEN gave it, which it maps writably only while no other cell
 * holds the space (docs/kvr.md 2). Bound: the replicator's table. */
static uint32_t replicator_writers(uint32_t obj) {
    if (bedrock_replicator_cell == NULL) {
        return 0;
    }
    return caps_to(bedrock_replicator_cell, obj, SYS_RIGHT_WRITE, 0);
}

/* The bare starter's store. An absent record or object has no writers. */
int64_t space_default_store_object(const char* path) {
    int64_t space = boot_space_find(path, SYS_SPACE_OPEN_DEFAULT_STORE);
    return space < 0 ? -1 : object_find_space((uint32_t)space);
}

static bool cell_writes(const struct cell* c, uint32_t obj, const struct cap* incoming) {
    return caps_to(c, obj, SYS_RIGHT_WRITE, 0) > (uint32_t)(incoming != NULL);
}

/* Count queued grants as well as grants in tables. A replicator watch
 * is allowed. Only a refusal needs to find a holder for the console. */
bool space_has_writer(
    uint32_t obj, const struct cell* starter, const struct cap* incoming, int64_t* holder) {
    locked();
    const struct object* o = object_at(obj);
    uint32_t watches = replicator_writers(obj) + (incoming && starter != bedrock_replicator_cell);
    if (o->kind != SYS_OBJ_SPACE || watches > o->writers)
        bedrock_die("bug: inconsistent Space writer count");
    *holder = -1;
    if (o->writers == watches)
        return false;
    for (uint32_t i = 0; i < bedrock_cell_count; i++) { /* Bound: the live cells' tables */
        const struct cell* c = bedrock_cell(i);
        if (c != bedrock_replicator_cell && (c->state == CELL_RUNNABLE || c->state == CELL_WAITING)
            && cell_writes(c, obj, c == starter ? incoming : NULL))
        {
            *holder = i;
            break;
        }
    }
    return true;
}

/* Before any cell runs the image supplies its first cells' data. Keep the
 * original grants for descendants when the bare line forks the live pair. */
static int64_t boot_grant(
    struct cell* c, const char* path, int kind, int fork, struct space_grant* original) {
    int64_t space = label_space(NULL, path, kind);
    if (space == SYS_E_INVALID || space == SYS_E_BUSY)
        bedrock_die("a boot data id belongs to another space");
    if (space < 0)
        bedrock_die("no room for a boot space");
    *original = grant_for((uint32_t)space, root_rights);
    if (fork) {
        uint64_t fid[2];
        store_random_id(fid);
        space = store_space_fork((uint32_t)space, fid);
        if (space < 0)
            bedrock_die("no room in the store or clone family for a temporary fork");
        print_str(BEDROCK_STDERR, "bedrock: cell ");
        print_u64(BEDROCK_STDERR, c->index);
        print_str(BEDROCK_STDERR, kind == SYS_SPACE_OPEN_HEAP ? ": heap " : ": store ");
        uint64_t id[2];
        boot_space_id(path, kind, id);
        print_id(id);
        print_str(BEDROCK_STDERR, " forked as ");
        print_id(fid);
        print_str(BEDROCK_STDERR, "\n");
    }
    int64_t h = new_handle(c, (uint32_t)space, root_rights, PAYER_BEDROCK);
    if (h < 0)
        bedrock_die("no handle for a boot space");
    return h;
}

void space_heap(struct cell* c, const char* path, int fork) {
    cell_set_heap(c, boot_grant(c, path, SYS_SPACE_OPEN_HEAP, fork, &c->program_heap));
    table_root(path, c->spawn_root);
}

void space_default_store(struct cell* c, const char* path, int fork) {
    cell_set_store(c, boot_grant(c, path, SYS_SPACE_OPEN_DEFAULT_STORE, fork, &c->program_store));
    c->spawn_owner = c->program_store;
    c->original_chain = true;
    int64_t original = object_find_space(c->program_store.space);
    if (original >= 0) {
        struct object* o = object_at((uint32_t)original);
        memcpy(o->table_root, c->spawn_root, sizeof o->table_root);
        o->labelled_store = true;
    }
}

/* Record an existing grant, even if its original handle has moved. */
static int64_t select_grant(struct spawn_space* out, struct space_grant grant) {
    if (!grant.rights || grant.incarnation != store_space_incarnation(grant.space)
        || !store_space_used(grant.space) || space_deleting(grant.space))
        return SYS_E_INVALID;
    out->index = grant.space;
    out->rights = grant.rights;
    out->charged = store_space_owner(grant.space) != STORE_NO_OWNER;
    return 0;
}

/* A derived child. A missing owner (-1) will be created by this spawn
 * before the child. It cannot own any existing record. */
static int64_t select_child(
    struct spawn_space* out, const uint64_t id[2], int64_t owner, bool original_table) {
    if (!(id[0] | id[1]) || boot_space_is(id))
        return SYS_E_INVALID;
    memcpy(out->id, id, sizeof out->id);
    out->index = store_space_lookup(id);
    out->rights = root_rights;
    out->charged = true;
    if (out->index >= 0) {
        uint32_t space = (uint32_t)out->index;
        int64_t  actual = store_space_owner(space);
        if (owner < 0)
            return SYS_E_INVALID;
        if (actual == owner)
            return 0;
        uint64_t flags = space_flags(space);
        if (!original_table || actual != STORE_NO_OWNER
            || (flags & (SYS_SPACE_NEW | SYS_SPACE_DELETING | SYS_SPACE_PRIVATE)))
            return SYS_E_INVALID;
    } else if (owner >= 0 && (space_flags((uint32_t)owner) & (SYS_SPACE_NEW | SYS_SPACE_DELETING)))
    {
        return SYS_E_INVALID; /* a durable child must have a born owner */
    }
    return 0;
}

/* An absent record or one without a live Space needs one table entry. */
static uint32_t space_table_objects(int64_t space) {
    return space < 0 || object_find_space((uint32_t)space) < 0;
}

static int64_t spawn_room(const struct spawn_data* data, const struct share* share) {
    if (data->heap.index >= 0 && data->heap.index == data->store.index)
        return SYS_E_INVALID;
    uint64_t                  ids[4];
    uint32_t                  missing = 0, objects = 1, charged = 1; /* the Cell object */
    const struct spawn_space* spaces[] = { &data->heap, &data->store };
    for (uint32_t i = 0; i < 2; i++) {
        const struct spawn_space* s = spaces[i];
        if (s->index < 0) {
            memcpy(ids + missing * 2, s->id, sizeof s->id);
            missing++;
        }
        if (space_table_objects(s->index)) {
            objects++;
            charged += s->charged;
        }
        if (s->index >= 0 && replicator_writes((uint32_t)s->index))
            return SYS_E_BUSY;
    }
    if (missing == 2 && !memcmp(ids, ids + 2, 2 * sizeof(uint64_t)))
        return SYS_E_INVALID;
    return share_room(share, charged) && objects_room(NULL, objects)
                && store_space_room(ids, missing, missing)
             ? 0
             : SYS_E_FULL;
}

/* Resolve both spaces before allocating a child. For a new program the
 * table (if named) owns the heap. Otherwise the heap owns the default store. */
int64_t space_spawn_check(
    struct cell*       parent,
    const uint64_t     table[2],
    const char*        program,
    bool               one_writer,
    struct spawn_data* data) {
    memset(data, 0, sizeof *data);
    int64_t r;
    if (table || program) {
        struct spawn_space owner;
        r = select_grant(&owner, parent->spawn_owner);
        if (r < 0)
            return r;
        data->owner = owner.index;
    }
    if (table) {
        r = select_child(&data->store, table, data->owner, parent->original_chain);
        if (r < 0)
            return r;
        if (table_live(table))
            return SYS_E_BUSY;
    }
    if (program) {
        uint64_t id[2];
        boot_space_id(program, SYS_SPACE_OPEN_HEAP, id);
        r = select_child(&data->heap, id, table ? data->store.index : data->owner, false);
        boot_space_id(program, SYS_SPACE_OPEN_DEFAULT_STORE, data->default_id);
    } else {
        r = select_grant(&data->heap, parent->program_heap);
        memcpy(data->default_id, parent->default_id, sizeof data->default_id);
    }
    if (r < 0)
        return r;
    if (!table) {
        if (program || !parent->program_store.rights)
            r = select_child(&data->store, data->default_id, data->heap.index, false);
        else
            r = select_grant(&data->store, parent->program_store);
        if (r < 0)
            return r;
        if (one_writer)
            data->store.rights &= ~(uint32_t)SYS_RIGHT_WRITE;
    }
    return spawn_room(data, cell_share(parent));
}

static int64_t spawn_install(struct cell* c, struct spawn_space* space, int64_t owner) {
    if (space->index < 0) {
        space->index = store_space_create(space->id, 1, 0, owner);
        if (space->index < 0 || store_space_born((uint32_t)space->index) < 0)
            bedrock_die("store: cannot create an admitted spawn space");
    }
    int64_t handle = new_handle(
        c, (uint32_t)space->index, space->rights, space->charged ? PAYER_SPAWN : PAYER_BEDROCK);
    if (handle < 0)
        bedrock_die("bug: no handle for an admitted spawn space");
    return handle;
}

void space_spawn(
    struct cell* c, const struct cell* parent, struct spawn_data* data, const char* program) {
    c->original_chain = c->named && parent->original_chain;
    if (c->named)
        cell_set_store(c, spawn_install(c, &data->store, data->owner));
    cell_set_heap(c, spawn_install(c, &data->heap, c->named ? data->store.index : data->owner));
    if (!c->named)
        cell_set_store(c, spawn_install(c, &data->store, data->heap.index));
    c->program_heap = grant_for((uint32_t)data->heap.index, data->heap.rights);
    c->spawn_owner = grant_for((uint32_t)data->store.index, data->store.rights);
    if (c->named)
        c->program_store = program ? (struct space_grant){ 0 } : parent->program_store;
    else
        c->program_store = c->spawn_owner;
    memcpy(c->default_id, data->default_id, sizeof c->default_id);
    if (program)
        table_root(program, c->spawn_root);
    else
        memcpy(c->spawn_root, parent->spawn_root, sizeof c->spawn_root);
}

void space_report(void) {
    locked();
    uint32_t live[2] = { 0, 0 }; /* huge, small */
    uint32_t shadows[2] = { 0, 0 };
    uint32_t pinned[2] = { 0, 0 };
    for (uint32_t u = 0; u < units_all; u++) {
        uint32_t k = (uint32_t)unit_small(u);
        if (units[u].space == NONE) {
            continue;
        }
        if (units[u].shadow_of != NONE) {
            shadows[k]++;
        } else if (units[u].snapshot) {
            pinned[k]++;
        } else {
            live[k]++;
        }
    }
    /* What the pool holds of the host's memory, in use or not: a huge
     * unit's pages are kept once written, a small one's given back when
     * it is freed. */
    uint64_t absent = room_shared_absent(pool_huge, (uint64_t)units_huge * SYS_BLOCK_SIZE)
                    + room_shared_absent(pool_small, (uint64_t)UNITS_SMALL * SYS_BLOCK_SIZE);
    uint64_t held = (uint64_t)units_all * SYS_BLOCK_SIZE - absent;
    if (fills.settled + fills.cleared != 0) {
        print_str(BEDROCK_STDERR, "bedrock: pool: ");
        print_u64(BEDROCK_STDERR, fills.settled);
        print_str(
            BEDROCK_STDERR,
            " windows changed while their cell's VM was busy with a mapping's end, and were "
            "settled after it");
        if (fills.cleared != 0) {
            print_str(BEDROCK_STDERR, "; ");
            print_u64(BEDROCK_STDERR, fills.cleared);
            print_str(
                BEDROCK_STDERR,
                " small units freed while a busy VM might map them were cleared in place");
        }
        print_str(BEDROCK_STDERR, "\n");
    }
    if (fills.dirty_most[0] + fills.dirty_most[1] != 0) {
        print_str(BEDROCK_STDERR, "bedrock: pool: writes not yet committed: at most ");
        print_u64(BEDROCK_STDERR, fills.dirty_most[0]);
        print_str(BEDROCK_STDERR, " huge and ");
        print_u64(BEDROCK_STDERR, fills.dirty_most[1]);
        print_str(BEDROCK_STDERR, " small units held dirty by one slot's cells at once, of ");
        print_u64(BEDROCK_STDERR, SYS_DIRTY_SHARE);
        print_str(BEDROCK_STDERR, " of each kind; ");
        print_u64(BEDROCK_STDERR, fills.discards);
        print_str(BEDROCK_STDERR, " dirty units discarded with their space's last capability");
        if (fills.watched != 0) {
            print_str(BEDROCK_STDERR, " and ");
            print_u64(BEDROCK_STDERR, fills.watched);
            print_str(BEDROCK_STDERR, " with only snapshot readers or the replicator left");
        }
        print_str(BEDROCK_STDERR, "\n");
    }
    if (fills.fills != 0 || fills.evictions != 0) {
        print_str(BEDROCK_STDERR, "bedrock: pool: ");
        print_u64(BEDROCK_STDERR, fills.fills);
        print_str(BEDROCK_STDERR, " first accesses gave a window its block, ");
        print_u64(BEDROCK_STDERR, fills.loads);
        print_str(BEDROCK_STDERR, " blocks were loaded into a unit, ");
        print_u64(BEDROCK_STDERR, fills.evictions);
        print_str(BEDROCK_STDERR, " clean units evicted; a first access ");
        print_u64(BEDROCK_STDERR, fills.fills == 0 ? 0 : fills.fill_ns / fills.fills / 1000);
        print_str(BEDROCK_STDERR, " us under the lock on average, the longest ");
        print_u64(BEDROCK_STDERR, fills.fill_most / 1000);
        print_str(BEDROCK_STDERR, " us\n");
    }
    if (live[0] + live[1] + shadows[0] + shadows[1] + pinned[0] + pinned[1] == 0 && held == 0) {
        return;
    }
    static const char* const kind[2] = { " huge units ", " small units " };
    const uint32_t           count[2] = { units_huge, UNITS_SMALL };
    print_str(BEDROCK_STDERR, "bedrock: pool: ");
    print_u64(BEDROCK_STDERR, held >> 10);
    print_str(BEDROCK_STDERR, " KiB of the host's");
    for (uint32_t k = 0; k < 2; k++) {
        print_str(BEDROCK_STDERR, "; of ");
        print_u64(BEDROCK_STDERR, count[k]);
        print_str(BEDROCK_STDERR, kind[k]);
        print_u64(BEDROCK_STDERR, live[k]);
        print_str(BEDROCK_STDERR, " hold blocks, ");
        print_u64(BEDROCK_STDERR, shadows[k]);
        print_str(BEDROCK_STDERR, " are shadows, ");
        print_u64(BEDROCK_STDERR, pinned[k]);
        print_str(BEDROCK_STDERR, " old revisions pinned");
    }
    print_str(BEDROCK_STDERR, "\n");
}

/* ---- The snapshot (docs/m2.md 1, 5) ----------------------------------- */

/* A snapshot is the first GiB of a cell's RAM, what Bedrock keeps mapped for
 * its slot (bedrock/cell.h, CELL_RAM_OWN), a space of its 512 blocks. A cell
 * whose RAM went past it is not written: a space holds 4 GiB at the most,
 * and nothing restores a snapshot yet. */
#define RAM_BLOCKS (CELL_RAM_OWN / SYS_BLOCK_SIZE)
_Static_assert(RAM_BLOCKS % 64 == 0, "a bit per block of RAM fills whole words (space_snapshot)");

/* The id of the space a cell's RAM is: from the binary path and the cell's
 * index, so that the next boot with snapshot= finds it. */
static void snapshot_id(const struct cell* c, uint64_t id[2]) {
    static const char salt[] = "garden snapshot";
    uint32_t          index = c->index;
    derived_id(salt, sizeof salt, c->path, &index, sizeof index, id);
}

static void say_snapshot(const struct cell* c, const uint64_t id[2]) {
    print_str(BEDROCK_STDERR, "bedrock: cell ");
    print_u64(BEDROCK_STDERR, c->index);
    print_str(BEDROCK_STDERR, ": snapshot ");
    print_id(id);
}

void space_snapshot_check(struct cell* c) {
    locked();
    static uint8_t block[SYS_BLOCK_SIZE]; /* read into, hashed, dropped */
    uint64_t       id[2];
    snapshot_id(c, id);
    int64_t space = store_space_find(id);
    say_snapshot(c, id);
    if (space < 0) {
        print_str(BEDROCK_STDERR, ": none yet\n");
        return;
    }
    uint64_t sid[2];
    uint64_t blocks;
    uint64_t generation;
    uint64_t flags;
    store_space_info((uint32_t)space, sid, &blocks, &generation, &flags);
    if (blocks != RAM_BLOCKS) { /* grown by the replicator, the one cell that opens it by id */
        print_str(BEDROCK_STDERR, ": ");
        print_u64(BEDROCK_STDERR, blocks);
        print_str(BEDROCK_STDERR, " blocks where a snapshot has ");
        print_u64(BEDROCK_STDERR, RAM_BLOCKS);
        print_str(BEDROCK_STDERR, ", not read\n");
        return;
    }
    /* The blocks the drive holds a page of: the rest are zeros, which
     * space_snapshot left unwritten and a read would only memset. */
    uint32_t held = 0;
    uint32_t verified = 0;
    for (uint32_t i = 0; i < RAM_BLOCKS; i++) { /* failures are reported by the store */
        uint64_t pages[PAGE_WORDS];
        store_block_pages((uint32_t)space, i, pages);
        if (pages_none(pages)) {
            continue;
        }
        held++;
        verified += store_block_read((uint32_t)space, i, block, &ram_node) == 0;
    }
    print_str(BEDROCK_STDERR, ": ");
    print_u64(BEDROCK_STDERR, verified);
    print_str(BEDROCK_STDERR, " of the ");
    print_u64(BEDROCK_STDERR, held);
    print_str(BEDROCK_STDERR, " blocks that hold pages verify, the other ");
    print_u64(BEDROCK_STDERR, RAM_BLOCKS - held);
    print_str(BEDROCK_STDERR, " are zeros, from generation ");
    print_u64(BEDROCK_STDERR, generation);
    print_str(BEDROCK_STDERR, "\n");
}

/* Whether a unit holds a block of the space for a window or for writes
 * not yet committed. An old revision is not one: it is never written. */
static int space_held(uint32_t space) {
    for (uint32_t u = 0; u < units_all; u++) { /* Bound: the units; a snapshot's alone */
        if (units[u].space == space && !units[u].snapshot) {
            return 1;
        }
    }
    return 0;
}

/* The pages of block i of c's RAM that the snapshot writes, a bit each,
 * into held: those the host has a page for in the RAM, and those the
 * drive holds of an earlier snapshot, which a write must turn to zeros
 * where the RAM has none. Whether there is any: a block with neither is
 * zero in both and is left as it is, unread, so that a snapshot costs
 * what the cell touched and not the size of its RAM. */
static int snapshot_held(
    const struct cell* c, uint32_t space, uint32_t i, uint64_t held[PAGE_WORDS]) {
    store_block_pages(space, i, held);
    pages_present(c->ram + (uint64_t)i * SYS_BLOCK_SIZE, held);
    return !pages_none(held);
}

/* Whether space, found or made for c's snapshot, has RAM's blocks: one the
 * replicator grew by its id, or one written when RAM was smaller, whose blocks
 * end before RAM's, is not taken, as the check does not read it. */
static int snapshot_sized(const struct cell* c, const uint64_t id[2], uint32_t space) {
    uint64_t sid[2];
    uint64_t blocks;
    uint64_t generation;
    uint64_t flags;
    store_space_info(space, sid, &blocks, &generation, &flags);
    if (blocks == RAM_BLOCKS) {
        return 1;
    }
    say_snapshot(c, id);
    print_str(BEDROCK_STDERR, ": ");
    print_u64(BEDROCK_STDERR, blocks);
    print_str(BEDROCK_STDERR, " blocks where a snapshot has ");
    print_u64(BEDROCK_STDERR, RAM_BLOCKS);
    print_str(BEDROCK_STDERR, ", not taken\n");
    return 0;
}

/* The blocks of c's RAM the snapshot writes, a bit each in write, and
 * their count: at least the binary's first block and the boot state's. */
static uint32_t snapshot_blocks(const struct cell* c, uint32_t space, uint64_t write[]) {
    uint32_t count = 0;
    for (uint32_t i = 0; i < RAM_BLOCKS; i++) {
        uint64_t held[PAGE_WORDS];
        if (snapshot_held(c, space, i, held)) {
            write[i / 64] |= SYS_U64(1) << (i % 64);
            count++;
        }
    }
    if (count == 0) {
        bedrock_die("bug: a cell's RAM with no page of its binary or its boot state");
    }
    return count;
}

void space_snapshot(struct cell* c) {
    locked();
    uint64_t start_ns = bedrock_now_ns();
    uint64_t id[2];
    snapshot_id(c, id);
    if (c->ram_next > RAM_BLOCKS) {
        say_snapshot(c, id);
        print_str(BEDROCK_STDERR, ": its RAM went past its first GiB, not taken\n");
        return;
    }
    int64_t space = store_space_find(id);
    /* The snapshot is written behind the pool: a unit of the space, which
     * the replicator may hold, opening it by its id, would keep the node it was
     * loaded with, show what the block held before and, at its cell's
     * next COMMIT, be written against a node the block no longer has. */
    if (space >= 0 && space_held((uint32_t)space)) {
        say_snapshot(c, id);
        print_str(BEDROCK_STDERR, ": a cell holds blocks of it, not taken\n");
        return;
    }
    if (space < 0) {
        space = store_space_create(id, RAM_BLOCKS, 0, STORE_NO_OWNER);
    }
    if (space >= 0 && !snapshot_sized(c, id, (uint32_t)space)) {
        return;
    }
    uint64_t write[RAM_BLOCKS / 64] = { 0 }; /* a bit per block that has pages */
    uint32_t count = space < 0 ? 0 : snapshot_blocks(c, (uint32_t)space, write);
    if (space < 0 || store_tx_begin(ostore_tx_full(count)) < 0) {
        say_snapshot(c, id);
        print_str(BEDROCK_STDERR, ": no room in the store, not taken\n");
        return;
    }
    /* Each such block, through the transaction a COMMIT takes: the pages
     * are the cell's RAM, the host's view of it, written against the
     * block's node as the drive has it, which a read of the block gives;
     * the read of a block of this object between the transaction's writes
     * of the blocks before it sees the tree before the transaction, which
     * is the block's (lib/ostore.h). A block that cannot be read is not
     * written, the store having said why. */
    uint32_t unread = 0;
    for (uint32_t i = 0; i < RAM_BLOCKS; i++) {
        if (((write[i / 64] >> (i % 64)) & 1) == 0) {
            continue;
        }
        uint64_t held[PAGE_WORDS];
        (void)snapshot_held(c, (uint32_t)space, i, held);
        if (store_block_read((uint32_t)space, i, staged, &ram_node) < 0) {
            unread++;
            continue;
        }
        store_tx_write(
            (uint32_t)space, i, c->ram + (uint64_t)i * SYS_BLOCK_SIZE, &ram_node, NULL, held);
    }
    (void)store_tx_end();
    uint64_t generation = bedrock_flush();
    say_snapshot(c, id);
    print_str(BEDROCK_STDERR, ": ");
    print_u64(BEDROCK_STDERR, count - unread);
    print_str(BEDROCK_STDERR, " blocks written, the other ");
    print_u64(BEDROCK_STDERR, RAM_BLOCKS - count);
    print_str(BEDROCK_STDERR, " zeros in RAM and on the drive, at generation ");
    print_u64(BEDROCK_STDERR, generation);
    print_str(BEDROCK_STDERR, ", in ");
    print_u64(BEDROCK_STDERR, (bedrock_now_ns() - start_ns) / 1000000u);
    print_str(BEDROCK_STDERR, " ms\n");
}
