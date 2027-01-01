/* bedrock/space.c: see bedrock/space.h. Everything read from a cell is untrusted. */
#include "bedrock/space.h"

#include "bedrock/boot.h"
#include "bedrock/cap.h"
#include "bedrock/cell.h"
#include "bedrock/host.h"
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
/* A Space's edits and staged discards must fit one COMMIT.
 * A commit naming more blocks across several Spaces returns
 * SYS_E_FULL and keeps the working changes. */
#define SPACE_DIRTY_MAX OSTORE_TX_BLOCKS_MAX

/* One saved leaf per (Space, generation, block) with readers. Only the
 * pin survives eviction. Its optional frame shares the clean queue with
 * live frames, but never enters the live block table. */
struct space_pin {
    struct space_pin*  next;
    uint64_t           generation;
    uint32_t           index, refs, unit;
    struct ostore_pin  saved;
    struct ostore_hold words[OSTORE_PIN_WORDS_MAX];
};

static struct space_pin* pins;
static struct space_pin* pins_free;
static uint32_t          pins_used, pins_max;

/* One resident block, or a disposable copy for diffing a dirty block. */
struct unit {
    uint32_t space;           /* the store's index; NONE when the unit is free */
    uint32_t index;           /* the block in that space */
    uint32_t maps;            /* windows onto it, over every cell */
    uint16_t busy;            /* not to be taken: scratch during victim selection, and the
                                 unit a write is being admitted for (unit_dirty) */
    bool              cached; /* free huge unit with backing left for reuse */
    struct space_pin* pin;    /* reload from this leaf when set */
    uint32_t          shadow; /* the unit holding this one's committed content, taken while it
                                 was clean (docs/revisions.md 3); NONE when none */
    uint32_t shadow_of;       /* for a shadow: the unit it shadows, never found for a mapping,
                                 never written; NONE for every other unit */
    uint32_t list;            /* the list it is on, LIST_* below; LIST_NONE free */
    uint32_t older;           /* its neighbours there, the one that joined it before this one */
    uint32_t newer;           /* and the one after; NONE at either end */
    uint32_t left;            /* idle_count + 1 as it was when a window of a busy cell left the
                                 unit with its grant still in that cell's VM, which may map
                                 the unit's pages until every VM has been idle once more
                                 (unit_left, unit_release); 0 for never */
};

/* Each kind has three queues, oldest first. A live block joins the
 * dirty queue when its frame becomes authoritative and rejoins the
 * reloadable queue after publication. Free units are on none of them. */
#define LIST_NONE    0
#define LIST_BLOCKS  1
#define LIST_SHADOWS 2
#define LIST_DIRTY   3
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
 * the lowest is found by the word. The unit records, table and free
 * map are promised whole. Each unit's level-1 node holds its pages'
 * hashes and places, 20 KiB a unit in a separate mapping. Only when
 * taking a unit do we ask for its node's pages too (unit_room). The
 * nodes of units never used cost nothing and a recount of Bedrock's own
 * reads none of them. */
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
static struct list          dirty_list[2];
static struct list          blocks_list[2];  /* by kind: huge, small */
static struct list          shadows_list[2]; /* likewise */
/* A pending position with an edit is resident dirt or a private leaf.
 * With no edit it is a discard. */
#define BLOCK_WORDS (SYS_SPACE_BLOCKS_MAX / 64)
_Static_assert(SYS_SPACE_BLOCKS_MAX % 64 == 0, "whole words of pending blocks");
static uint64_t (*pending)[BLOCK_WORDS];

static bool marked(const uint64_t* bits, uint32_t index) {
    return index < SYS_SPACE_BLOCKS_MAX && (bits[index / 64] >> (index % 64)) & 1;
}

static bool working(uint32_t space, uint32_t index) {
    const struct store_space_state* state = store_space_state(space);
    return (state->dirty || state->discarded) && marked(pending[state->object], index);
}

/* Distinct level-two paths in this Space, one per 512 blocks. */
static uint32_t groups_of(const uint64_t* bits) {
    uint32_t groups = 0;
    for (uint32_t i = 0; i < BLOCK_WORDS; i += PAGE_WORDS) {
        uint64_t any = 0;
        for (uint32_t j = 0; j < PAGE_WORDS; j++)
            any |= bits[i + j];
        groups += any != 0;
    }
    return groups;
}

static void pending_remove(struct store_space_state* state, uint32_t index) {
    uint64_t* bits = pending[state->object];
    if (!marked(bits, index))
        bedrock_die("bug: removing a block that is not pending");
    bits[index / 64] &= ~(SYS_U64(1) << (index % 64));
}

static uint8_t*            pool_huge;  /* the huge units, from a block boundary */
static uint8_t*            pool_small; /* the small units, likewise */
static struct ostore_block ram_node;   /* the RAM snapshot's blocks', in turn */
/* Verify a small block here before copying its nonzero pages into its
 * admitted unit. The RAM snapshot also uses this buffer. */
static uint8_t staged[SYS_BLOCK_SIZE];

_Static_assert(
    UNITS_LEAST % 64 == 0 && UNITS_SMALL % 64 == 0, "the free map's kinds are whole words");

/* Window fills, publication and abandonment (docs/project.md 10). */
static struct {
    uint64_t fills;        /* first accesses, each a block given to a window */
    uint64_t loads;        /* blocks put into a unit, read or zero, for a fill */
    uint64_t fill_ns;      /* the time of the fills under the lock, together */
    uint64_t publish_most; /* longest publication under lock, including verification */
    uint64_t fill_most;    /* and of the longest */
    uint64_t evictions;    /* live units taken from their windows */
    uint64_t discards;     /* edits whose writes went with their space's last capability */
    uint64_t watched;      /* and with only snapshot readers or the replicator left */
    uint64_t settled;      /* windows whose grant waited for their cell's VM, busy in a
                              call the lock was given up for (window_update) */
    uint64_t cleared;      /* small units freed while a busy VM may still map them: cleared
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
uint32_t       space_test_limit;
const uint8_t* space_window_pages(const struct window* win) {
    if (win->unit >= units_all)
        return NULL;
    const struct unit* u = &units[win->unit];
    if (!u->maps || u->space != win->space || u->index != win->index)
        return NULL;
    if (win->pin != u->pin || u->shadow_of != NONE
        || (u->pin && (u->pin->unit != win->unit || u->list != LIST_BLOCKS))
        || ((win->flags & WINDOW_OPEN) && u->list != LIST_DIRTY))
        return NULL;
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

/* Map the pool's tables with every unit free and on no list. */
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
    uint64_t size = align_up(at_free + (uint64_t)units_all / 64 * sizeof(uint64_t), room_page());
    uint64_t nodes_size = align_up((uint64_t)units_all * sizeof(struct ostore_block), room_page());
    uint8_t* base = host_map_zero(size);
    nodes = (struct ostore_block*)(void*)host_map_zero(nodes_size);
    if (base == NULL || nodes == NULL) {
        bedrock_die("cannot map the block pool's tables");
    }
    units = (struct unit*)(void*)base;
    table = (uint32_t*)(void*)(base + at_table);
    free_map = (uint64_t*)(void*)(base + at_free);
    room_own(base, size, false);
    for (uint32_t u = 0; u < units_all; u++) { /* Bound: the units */
        units[u].space = NONE;
        units[u].shadow = NONE;
        units[u].shadow_of = NONE;
        units[u].older = NONE;
        units[u].newer = NONE;
    }
    memset(table, 0xff, entries * sizeof(uint32_t)); /* NONE */
    memset(free_map, 0xff, (uint64_t)units_all / 64 * sizeof(uint64_t));
    for (uint32_t k = 0; k < 2; k++) {
        dirty_list[k] = (struct list){ NONE, NONE, 0 };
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
     * and about 32,700 on one of 128 GiB. The number of slots is fixed.
     * A huge unit keeps its pages for reuse until another user needs
     * the memory (space_reclaim, docs/project.md 10). */
    pending = objects_side_table(sizeof pending[0]);
    if (pending == NULL) {
        bedrock_die("the host refused the spaces' table of pending blocks");
    }
    /* At most 1/32 of startup room for saved leaves, enough for two
     * full 2,048-window views on the 2 GiB guest. Backed on demand.
     * The core links individual words, so slots never move. */
    pins_max = (uint32_t)(room_now() / 32 / sizeof *pins);
    pins = (struct space_pin*)(void*)host_map_zero(align_up(pins_max * sizeof *pins, room_page()));
    if (!pins || !pins_max)
        bedrock_die("cannot map the snapshot pins");
    pins_used = 0;
    pins_free = NULL;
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
        case LIST_DIRTY:   return &dirty_list[unit_small(u)];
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

/* Unit u is free: its space NONE, off its list and the table, its bit set
 * in the free map, and a small unit's pages given back to the host, so
 * that a free small unit holds none of the machine's and reads as zero
 * after punching the backing file. A huge unit stays resident and its
 * next owner overwrites it. A task in a deferred revoke may temporarily
 * retain a grant. Keep its unit out of circulation until the revoke
 * completes (unit_left, unit_marked). */
static void unit_pages_held(uint32_t u, uint64_t pages[PAGE_WORDS]);

/* Window win of c is about to leave unit u, by a detach. */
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
    if (units[u].maps != 0 || units[u].space == NONE || units[u].list == LIST_DIRTY) {
        bedrock_die("bug: a unit freed while a window maps it, free, or dirty");
    }
    if (units[u].pin) {
        if (units[u].pin->unit != u)
            bedrock_die("bug: snapshot frame lost its pin");
        units[u].pin->unit = NONE;
        units[u].pin = NULL;
    } else if (units[u].list == LIST_BLOCKS) {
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
        units[u].cached = true;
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

/* Only after the last grant is gone (linux/task-map.inc, garden_unmap).
 * Linux UAPI linux/falloc.h, FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE
 * (bedrock/task_mem.c, task_discard). */
static void unit_discard_pages(uint32_t u) {
    if (unit_small(u) || unit_marked(u) || units[u].space != NONE)
        bedrock_die("bug: giving back a block still in use");
    if (task_discard(unit_pages(u), SYS_BLOCK_SIZE) < 0)
        bedrock_die("cannot give a huge unit's pages back to the host");
    units[u].cached = false;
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
 * kind's words of the free map, but for a unit that a busy VM may
 * still map, which is nobody's to fill yet (unit_release). Bound: the
 * kind's units, each bit looked at once. */
static uint32_t unit_lowest(int small) {
    for (uint32_t w = kind_first(small) / 64; w < kind_end(small) / 64; w++) {
        for (uint64_t bits = free_map[w]; bits != 0; bits &= bits - 1) {
            uint32_t u = w * 64 + (uint32_t)__builtin_ctzll(bits);
            if (!unit_marked(u)) {
                return u;
            }
        }
    }
    return NONE;
}

/* Linux shmem can allocate a page for a read-only as well as a writable
 * mapping (mm/shmem.c, shmem_fault). Admit all missing pages before the
 * unit is filled or granted, plus the private pages needed for its node. */
static int unit_room(uint32_t u, enum room_use use) {
    uint64_t page = room_page();
    uint64_t at = (uint64_t)(uintptr_t)&nodes[u];
    uint64_t from = at & ~(page - 1);
    uint64_t to = align_up(at + sizeof nodes[u], page);
    uint64_t bytes = room_absent((const uint8_t*)(uintptr_t)from, to - from);
    return room_has(bytes + room_shared_absent(unit_pages(u), SYS_BLOCK_SIZE), use);
}

/* Prefer the lowest free unit. After reclamation its pages can be
 * missing while a later free unit still has backing. Try those before
 * evicting a live block or refusing the fault. */
static uint32_t unit_free(int small, enum room_use use) {
#ifdef BEDROCK_RING_TEST
    if (space_test_limit) {
        uint32_t used = 0;
        for (uint32_t u = kind_first(small); u < kind_end(small); u++)
            used += units[u].space != NONE;
        if (used >= space_test_limit)
            return NONE;
    }
#endif
    uint32_t u = unit_lowest(small);
    if (u == NONE || unit_room(u, use))
        return u;
    if (small)
        return NONE;
    /* Every cached huge unit also has backing for its node. */
    for (uint32_t v = u + 1; v < units_huge; v++) {
        if (units[v].cached && !unit_marked(v))
            return unit_room(v, use) ? v : NONE;
    }
    return NONE;
}

static void unit_detach(uint32_t u) {
    uint32_t s = units[u].shadow;
    if (s == NONE)
        return;
    if (units[s].shadow_of != u || units[s].list != LIST_SHADOWS)
        bedrock_die("bug: missing dirty block shadow");
    units[s].shadow_of = NONE;
    units[u].shadow = NONE;
    unit_release(s);
}

/* A staged, committed or abandoned frame no longer owns the write. */
static void unit_reloadable(uint32_t u) {
    if (units[u].list == LIST_DIRTY) {
        unit_detach(u);
        list_remove(u);
        list_add(u, LIST_BLOCKS);
    }
}

/* An unfinished clean fill has neither grants nor dirt. */
static int unit_evictable(uint32_t u) {
    return units[u].maps || units[u].list == LIST_DIRTY;
}

/* Rotate past ineligible units so the next walk resumes after them. */
static uint32_t list_take(struct list* l, uint32_t keep) {
    uint32_t length = l->length;
    for (uint32_t n = 0; n < length; n++) {
        uint32_t u = l->oldest;
        if (u == NONE) {
            bedrock_die("bug: a list of the block pool shorter than its length");
        }
        uint32_t list = units[u].list;
        if (u != keep && !units[u].busy && unit_evictable(u)
            && (list != LIST_DIRTY || !unit_marked(u)))
            return u;
        list_remove(u);
        list_add(u, list);
    }
    return NONE;
}

/* A stopped task cannot retire these grants until the lock is dropped.
 * Walk its windows once each way, independent of the number of victims. */
static void busy_grants(bool mark) {
    for (uint32_t k = 0; k < bedrock_cell_count; k++) {
        const struct cell* c = bedrock_cell(k);
        if (!c->vm_busy || !c->vm_made)
            continue;
        for (uint32_t w = 0; w < c->space_window_top; w++) {
            const struct window* win = &c->windows[w];
            if (win->unit != NONE && (win->flags & WINDOW_SLOT))
                units[win->unit].busy = mark;
        }
    }
}

/* Prefer reloadable frames, then a bounded synchronous spill. If all
 * backing is occupied, a deferred revoke cannot supply the missing frame. */
static uint32_t unit_victim(int small, uint32_t keep) {
    uint32_t u = list_take(&blocks_list[small], keep);
    if (u != NONE || !dirty_list[small].length)
        return u;
    if (!vms_busy)
        return list_take(&dirty_list[small], keep);
    busy_grants(true);
    u = list_take(&dirty_list[small], keep);
    busy_grants(false);
    if (u == NONE && unit_lowest(small) != NONE)
        return list_take(&dirty_list[small], keep);
    return u;
}

static void    window_detach(struct cell* c, uint32_t w);
static int64_t unit_stage(uint32_t u, struct store_edit* edit);

enum { FROZEN = 1, WAITERS = 2, CHECK_CLOSE = 4, CHECK_FAILED = 8 };

/* A peer may discover damage behind the preparation cursor. The
 * publisher will not read payload again. Refuse this freeze even if
 * the frame survives or a later read succeeds. Thaw clears the error. */
static int64_t edit_read(
    uint32_t space, const struct store_edit* e, uint8_t* dst, struct ostore_block* node) {
    if (store_reload(e, dst, node) >= 0)
        return 0;
    struct object* o = object_at(store_space_state(space)->object);
    if (o->freeze)
        o->freeze |= CHECK_FAILED;
    return SYS_E_IO;
}

/* Unit u evicted: every window onto it, in every cell, loses its grant,
 * so that the cell's next access there exits and loads the block again
 * (window_fill). Linux retires the old translation before revoke returns.
 * The walk stops at the unit's last window. */
static int64_t unit_evict(uint32_t u) {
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
    if (units[u].maps != 0) {
        bedrock_die("bug: an evicted unit's windows are not all found");
    }
    /* linux/task-map.inc garden_unmap retires running tasks' translations
     * before returning. A vm_busy task is stopped until space_vm_busy
     * settles its deferred grants. Its backing stays marked meanwhile. */
    if (units[u].list == LIST_DIRTY) {
        uint32_t           space = units[u].space;
        struct store_edit* e = store_edit(space, units[u].index);
        if (!e)
            bedrock_die("bug: no reservation for eviction");
        /* Before losing the frame, check the bytes we will depend on.
         * A frozen writer may already have staged the replacement. It
         * can borrow pages from the base and have pages of its own. */
        if (e->work.rec) {
            if (edit_read(space, e, NULL, NULL) < 0)
                return SYS_E_IO;
        } else {
            e->refresh = true;
            if (unit_stage(u, e) < 0)
                return SYS_E_IO; /* still authoritative, now with no grants */
        }
        unit_reloadable(u);
    }
    unit_release(u);
    fills.evictions++;
    return 0;
}

/* First a free unit, then a disposable shadow and finally a live
 * victim. Keep the preceding fault's frame for a crossing instruction.
 * Clean huge units can hold all the room there is while no small one is
 * left to evict. The last request for a small unit reclaims those that
 * one window alone maps (space_reclaim). */
static uint32_t unit_take(int small, uint32_t keep, int64_t* err) {
    *err = SYS_E_FULL;
    uint32_t spills = 0;
    uint32_t count = kind_end(small) - kind_first(small);
    /* A busy VM can hold every evicted frame of either kind. */
    for (uint32_t turn = 0; turn <= count; turn++) { /* Bound: a turn frees a unit */
        uint32_t u = unit_free(small, ROOM_UNIT);
        if (u != NONE) {
            return u;
        }
        u = shadows_list[small].oldest;
        if (u != NONE) {
            unit_detach(units[u].shadow_of);
            if (units[u].space != NONE) {
                bedrock_die("bug: an evicted shadow still in use");
            }
        } else {
            u = unit_victim(small, keep);
            if (u == NONE || (units[u].list == LIST_DIRTY && ++spills > 2)) {
                break;
            }
            if (unit_evict(u) < 0) {
                *err = SYS_E_IO;
                return NONE;
            }
        }
        if (unit_marked(u))
            continue;
        if (!small) {
            return unit_room(u, ROOM_UNIT) ? u : NONE;
        }
    }
    return small ? unit_free(small, ROOM_SMALL) : NONE;
}

/* Unit s, free, taken: its fields a fresh unit's of block index of space,
 * its content written, its bit in the free map clear. No window, no dirt,
 * no shadow, a shadow of nothing, on no list: the caller makes it its
 * block's unit or a shadow. */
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
    units[s].shadow = NONE;
    units[s].shadow_of = NONE;
    units[s].older = NONE;
    units[s].newer = NONE;
}

/* A new edit replaces a staged zero or adds one pending block. */
static void edit_mark(uint32_t u, uint32_t object) {
    struct store_space_state* state = store_space_state(units[u].space);
    uint32_t                  index = units[u].index;
    if (units[u].list == LIST_DIRTY || index >= SYS_SPACE_BLOCKS_MAX
        || object_at(object)->space != units[u].space)
        bedrock_die("bug: invalid Space edit");
    state->object = object;
    if (marked(pending[object], index)) {
        if (!state->discarded)
            bedrock_die("bug: pending block without data or a discard");
        state->discarded--;
    }
    if (state->dirty + state->discarded >= SPACE_DIRTY_MAX)
        bedrock_die("bug: a Space past its transaction limit");
    pending[object][index / 64] |= SYS_U64(1) << (index % 64);
    state->dirty++;
}

static void edit_clean(uint32_t space, struct store_edit* e) {
    struct store_space_state* state = store_space_state(space);
    if (!state->dirty)
        bedrock_die("bug: no Space edit to clean");
    pending_remove(state, e->index);
    state->dirty--;
    store_forget(space, e);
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

/* All writable grants are closed. Frame lifetime is the caller's choice.
 * A pending discard can leave the frame all zeros over nonzero base pages,
 * so include the base even when there is no shadow. */
static int64_t unit_stage(uint32_t u, struct store_edit* edit) {
    const struct unit* unit = &units[u];
    if (unit->list != LIST_DIRTY || unit->pin)
        bedrock_die("bug: staging a unit without a live write");
    if (edit->refresh) {
        if (store_block_read(unit->space, unit->index, NULL, &nodes[u]) < 0)
            return SYS_E_IO;
        edit->refresh = false;
    }
    const uint8_t* shadow = unit->shadow == NONE ? NULL : unit_pages(unit->shadow);
    uint64_t       held[PAGE_WORDS];
    if (unit_small(u)) {
        store_node_pages(&nodes[u], held);
        pages_present(unit_pages(u), held);
        if (shadow)
            pages_present(shadow, held);
    }
    return store_stage(
        unit->space,
        unit->index,
        unit_pages(u),
        &nodes[u],
        shadow,
        unit_small(u) ? held : NULL,
        edit);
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
static uint32_t unit_read(
    uint32_t space, uint32_t index, uint32_t keep, const struct space_pin* pin, int64_t* err) {
    bool     pending_live = !pin && working(space, index);
    int      small = block_small(index);
    uint32_t u = unit_take(small, keep, err);
    if (u == NONE)
        return NONE;
    struct store_edit* edit = pending_live ? store_edit(space, index) : NULL;
    if (pending_live && !edit) {
        if (!small) {
            memset(unit_pages(u), 0, SYS_BLOCK_SIZE);
            /* Back the admitted node as in unit_shadow. A later write
             * still reads the old node from the store (unit_stage). */
            memset(&nodes[u], 0, sizeof nodes[u]);
        }
        return u;
    }
    uint8_t* data = small ? staged : unit_pages(u);
    int64_t  r = pin  ? store_pin_read(&pin->saved, data, &nodes[u])
               : edit ? edit_read(space, edit, data, &nodes[u])
                      : store_block_read(space, index, data, &nodes[u]);
    if (r < 0) {
        /* Verification can fail after a direct read filled the frame.
         * It is still free, so no unit_release will account for it. */
        if (!small)
            unit_discard_pages(u);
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

/* A first store can save a diff base if a frame is free. Without
 * one, commit hashes the block (docs/revisions.md 3). */
static void unit_shadow(uint32_t u) {
    if (units[u].list == LIST_DIRTY || units[u].shadow != NONE) {
        bedrock_die("bug: a shadow of a dirty or shadowed unit");
    }
    int      small = unit_small(u);
    uint64_t pages[PAGE_WORDS];
    if (small) {
        unit_pages_held(u, pages);
    }
    uint32_t s = unit_free(small, ROOM_UNIT);
    if (s == NONE)
        return;
    if (small) {
        unit_fill(s, unit_pages(u), pages);
    } else {
        memcpy(unit_pages(s), unit_pages(u), SYS_BLOCK_SIZE);
        /* A shadow skips the store read that normally backs its node.
         * Take the pages unit_room admitted now, so reusing this frame
         * under pressure needs no additional memory. */
        memset(&nodes[s], 0, sizeof nodes[s]);
    }
    unit_set(s, units[u].space, units[u].index);
    units[s].shadow_of = u;
    units[u].shadow = s;
    list_add(s, LIST_SHADOWS);
}

static uint32_t unit_load(const struct window* win, uint32_t keep, int64_t* err) {
    struct space_pin* pin = win->pin;
    uint32_t          u = pin ? pin->unit : unit_find(win->space, win->index);
    if (u != NONE)
        return u;
    u = unit_read(win->space, win->index, keep, pin, err);
    if (u == NONE)
        return NONE;
    unit_set(u, win->space, win->index);
    if (pin) {
        pin->unit = u;
        units[u].pin = pin;
    } else {
        table_put(u);
    }
    list_add(u, LIST_BLOCKS);
    fills.loads++;
    return u;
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
     * PROT_READ = 1, PROT_WRITE = 2.
     * Keep the logical open bit until publication or detach. This also
     * covers a stopped task settling its grant during preparation. */
    int writable = (win->flags & WINDOW_OPEN) && !object_at(c->caps.slots[win->cap].object)->freeze;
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

/* The walks of every cell's windows: an eviction, a commit's
 * close and its REVISIONs look at the windows of every slot in use, each up to
 * the cell's space_window_top (bedrock/cell.h), which window_set raises and
 * window_release lowers: the windows a cell maps, two for most (its heap
 * and its store), where every slot's SYS_SPACE_WINDOWS were 41 KiB to read,
 * 20 MiB a commit with 500 slots. What is left grows with the slots, a
 * slot's entry and its first windows read at each, twice for a successful
 * commit without retirements: a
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
        || units[u].index != win->index || win->pin != units[u].pin || (win->pin && writable))
    {
        bedrock_die("bug: a window given a unit while free, onto one, or onto another block");
    }
    win->unit = u;
    if (writable) {
        win->flags |= WINDOW_OPEN;
    }
    units[u].maps++;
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
    unit_left(c, win, win->unit);
    win->unit = NONE;
    win->flags &= (uint16_t)~WINDOW_OPEN;
    window_update(c, w);
}

uint64_t space_capacity(void) {
    return (uint64_t)units_huge * SYS_BLOCK_SIZE;
}

/* A scan of a large blob can leave almost the whole pool resident.
 * Prefer unused backing, then disposable shadows. Walk the windows
 * once for clean blocks with a single grant so the work under the lock
 * is linear. Skip deferred revokes, the last fill of a crossing
 * instruction and the unit whose write is asking for the room. Never
 * spill or change a snapshot's saved leaf. */
bool space_reclaim(uint64_t shortfall) {
    locked();
    if (!shortfall || shortfall > space_capacity())
        return false;
    uint64_t freed = 0;
    for (uint32_t u = 0; u < units_huge && freed < shortfall; u++) {
        if (units[u].cached && !unit_marked(u)) {
            unit_discard_pages(u);
            freed += SYS_BLOCK_SIZE;
        }
    }
    for (uint32_t n = shadows_list[0].length; n && freed < shortfall; n--) {
        uint32_t s = shadows_list[0].oldest;
        unit_detach(units[s].shadow_of);
        if (unit_marked(s)) /* idle_count can wrap onto an old mark */
            continue;
        unit_discard_pages(s);
        freed += SYS_BLOCK_SIZE;
    }
    for (uint32_t k = 0; k < bedrock_cell_count && freed < shortfall; k++) {
        struct cell* c = bedrock_cell(k);
        if (c->vm_busy)
            continue;
        for (uint32_t w = 0; w < c->space_window_top && freed < shortfall; w++) {
            uint32_t u = c->windows[w].unit;
            if (u >= units_huge || units[u].maps != 1 || units[u].list != LIST_BLOCKS
                || c->space_keep == w + 1 || units[u].busy || unit_marked(u))
                continue;
            window_detach(c, w);
            unit_release(u);
            unit_discard_pages(u);
            fills.evictions++;
            freed += SYS_BLOCK_SIZE;
        }
    }
    return freed != 0;
}

/* Map verifies eagerly, even if no frame is available. Every later
 * fill verifies the same leaf again, independent of the current root. */
static int64_t pin_window(struct window* win, uint64_t generation) {
    struct space_pin** head = &store_space_state(win->space)->pins;
    uint32_t           left = pins_used;
    for (struct space_pin* p = *head; p; p = p->next) {
        if (left-- == 0)
            bedrock_die("bug: cycle in snapshot pins");
        if (p->index == win->index && p->generation == generation) {
            if (p->unit == NONE && store_pin_read(&p->saved, NULL, &ram_node) < 0)
                return SYS_E_IO;
            p->refs++;
            win->pin = p;
            return 0;
        }
    }
    if (!pins_free && pins_used == pins_max)
        return SYS_E_FULL;
    struct space_pin* p = pins_free ? pins_free : &pins[pins_used];
    uint64_t          page = room_page();
    uint64_t          at = (uint64_t)(uintptr_t)p;
    uint64_t          from = at & ~(page - 1);
    uint64_t          to = align_up(at + sizeof *p, page);
    if (!room_has(room_absent((const uint8_t*)(uintptr_t)from, to - from), ROOM_STORE))
        return SYS_E_FULL;
    int64_t err = store_pin(win->space, win->index, &p->saved, p->words);
    if (err)
        return err;
    if (pins_free)
        pins_free = p->next;
    else
        pins_used++;
    p->unit = NONE;
    p->index = win->index;
    p->generation = generation;
    p->refs = 1;
    p->next = *head;
    *head = p;
    win->pin = p;
    return 0;
}

static void unpin_window(struct window* win) {
    struct space_pin* p = win->pin;
    win->pin = NULL;
    if (--p->refs)
        return;
    struct space_pin** link = &store_space_state(win->space)->pins;
    for (uint32_t n = 0; *link && *link != p && n < pins_used; n++)
        link = &(*link)->next;
    if (*link != p || p->unit != NONE)
        bedrock_die("bug: missing or still mapped snapshot pin");
    *link = p->next;
    store_unpin(&p->saved);
    p->next = pins_free;
    pins_free = p;
}

/* Window w of cell c free again, keeping its writes with the unit; a unit
 * with no window and no dirt is free again. A window that has no unit has
 * no grant either, but one left unsettled (window_update). */
static void window_release(struct cell* c, uint32_t w) {
    struct window* win = &c->windows[w];
    uint32_t       u = win->unit;
    if (u != NONE) {
        window_detach(c, w);
        if (!units[u].maps && units[u].list != LIST_DIRTY)
            unit_release(u);
    }
    if (win->pin)
        unpin_window(win);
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
static void discard_windows(uint32_t space, const uint64_t bits[BLOCK_WORDS]) {
    for (uint32_t k = 0; k < bedrock_cell_count; k++) {
        struct cell* c = bedrock_cell(k);
        for (uint32_t w = 0; w < c->space_window_top; w++) {
            const struct window* win = &c->windows[w];
            if (win->space == space && win->unit != NONE && !win->pin && marked(bits, win->index))
                window_detach(c, w);
        }
    }
}

/* All selected live grants are gone. Cleaning a dirty unit can clear
 * its bit in bits, so walk a copy of each word. */
static void discard_units(uint32_t space, const uint64_t bits[BLOCK_WORDS]) {
    for (uint32_t i = 0; i < BLOCK_WORDS; i++) {
        for (uint64_t word = bits[i]; word; word &= word - 1) {
            uint32_t           index = i * 64 + (uint32_t)__builtin_ctzll(word);
            uint32_t           u = unit_find(space, index);
            struct store_edit* e = store_edit(space, index);
            if (e)
                edit_clean(space, e);
            if (u == NONE)
                continue;
            unit_reloadable(u);
            unit_release(u);
        }
    }
}

/* Only the raw reader waits for disk relief. Its disposable writer's
 * own abandonment cannot help it repeat the same pull. Suppress just
 * that refund under the lock, not other releases before or during close. */
static uint32_t closing_direct = NONE;

void space_close_direct(struct cell* c, struct cap* k) {
    closing_direct = object_at(k->object)->space;
    cell_cap_close(c, k);
    closing_direct = NONE;
}

/* No live holder outside the replicator remains. A mapped dirty unit
 * still in use by the replicator keeps the entire working set alive. */
static void abandon(uint32_t space, bool watched) {
    struct store_space_state* state = store_space_state(space);
    if (!state->dirty && !state->discarded)
        return;
    uint64_t* bits = pending[state->object];
    if (watched) {
        /* A spill revokes grants but leaves live windows bound. A watch
         * closing beside such a window must not undo its pending write. */
        const struct cell* r = bedrock_replicator_cell;
        for (uint32_t w = 0; r && w < r->space_window_top; w++) {
            const struct window* win = &r->windows[w];
            if (win->space == space && !win->pin && store_edit(space, win->index))
                return;
        }
        if (state->discarded)
            discard_windows(space, bits);
        fills.watched += state->dirty;
    } else {
        fills.discards += state->dirty;
    }
    discard_units(space, bits);
    if (state->dirty)
        bedrock_die("bug: dirty units left after abandonment");
    memset(bits, 0, sizeof pending[0]);
    state->discarded = 0;
    (void)store_paths(space, 0);
    if (closing_direct != space)
        store_refund();
}

void space_discard(uint32_t space) {
    locked();
    abandon(space, false);
    if (store_space_state(space)->units || store_space_state(space)->pins)
        bedrock_die("bug: a unit or pin left of a space without a capability");
}

/* A new space ends at once, so that its id finds nothing from the drop on
 * (docs/store_plan.md 13, decision 24), whatever the walk's place in the
 * list; one being deleted, or one the store has no room to end now, gets
 * a step, which may be its own or another's of the list; the rest after
 * the next flush's end (bedrock/main.c, walk). */
void space_unheld(uint32_t space) {
    locked();
    store_space_unheld(space);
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
    int64_t space = store_try_create(
        id, s->a, s->b | SYS_SPACE_DELETABLE, under); /* new: born at a commit */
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
 * (bedrock/cap.h, object_bind), and the publisher's WRITE until thaw.
 * Another holds it where the count passes c's
 * own capabilities to it. Bound: c's table, the replicator's own, and no
 * other cell's; asked once for each writable map the replicator makes. */
static int held_by_other(const struct cell* c, uint32_t space) {
    int64_t obj = object_find_space(space);
    if (obj < 0) {
        return 0;
    }
    return object_at((uint32_t)obj)->holds > caps_to(c, (uint32_t)obj, 0, 0);
}

/* SPACE_OPEN by the id alone, the replicator's, which reads eligible spaces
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

/* Window w of cell c, free until now, onto block index of space through
 * the capability in slot ci, with no unit and so no grant: the cell's
 * first access loads the block (window_fill), and its first store opens
 * the window (docs/m2.md 3). */
static void window_set(
    struct cell* c, uint32_t w, uint32_t space, uint32_t index, uint32_t ci, int writable) {
    struct window* win = &c->windows[w];
    if (win->space != NONE || win->unit != NONE || win->pin) {
        bedrock_die("bug: a window set that is not free");
    }
    win->space = space;
    win->index = index;
    win->cap = (uint16_t)ci;
    win->flags = (uint16_t)((win->flags & WINDOW_VM) | (writable ? WINDOW_WRITABLE : 0));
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
    /* A store record can be wider than a Space and its pending bitmap. */
    uint64_t limit = blocks < SYS_SPACE_BLOCKS_MAX ? blocks : SYS_SPACE_BLOCKS_MAX;
    if (count == 0 || first > limit || count > limit - first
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
    int writable = !snapshot && (cap->rights & SYS_RIGHT_WRITE);
    if (writable && c == bedrock_replicator_cell) {
        bool busy = held_by_other(c, space);
        store_wait_write(space, busy);
        if (busy)
            return SYS_E_BUSY;
    }
    /* Both kinds can fault in their frame later. Snapshot bindings
     * capture and verify the committed leaf now, under the same lock. */
    for (uint64_t i = 0; i < count; i++) {
        uint32_t w = w0 + (uint32_t)i;
        c->windows[w].va = va + i * SYS_BLOCK_SIZE;
        window_set(c, w, space, (uint32_t)(first + i), ci, writable);
        if (!snapshot) {
            continue;
        }
        int64_t err = pin_window(&c->windows[w], generation);
        if (err) {
            for (uint64_t k = 0; k <= i; k++) { /* nothing of this call stays */
                window_release(c, w0 + (uint32_t)k);
            }
            return err;
        }
        /* A previous reader already loaded this revision. Grant it now
         * without taking a frame or faulting just to attach the window. */
        uint32_t u = c->windows[w].pin->unit;
        if (u != NONE)
            window_attach(c, w, u, 0);
    }
    struct sys_space_info info = {
        .id = { id[0], id[1] },
        .blocks = blocks,
        .rights = snapshot ? SYS_RIGHT_READ : cap->rights & (SYS_RIGHT_READ | SYS_RIGHT_WRITE),
        .generation = generation,
        .flags = flags,
    };
    memcpy(cell_ram_at(c, s->d), &info, sizeof info);
    return (int64_t)va;
}

/* The stopped caller holds the Space capability throughout its op. Its
 * object, in the fixed address reservation in cap.c, cannot be recycled.
 * Sleep on that object without the lock, then resolve the request again. */
static void freeze_wait(struct object* o) {
    o->freeze |= WAITERS;
    uint32_t seen = o->freeze;
    cell_handoff_off();
    bedrock_unlock();
    host_wait(&o->freeze, seen);
    bedrock_lock();
}

static struct cap* mutable_space(struct cell* c, uint64_t handle) {
    uint64_t incarnation = c->incarnation;
    /* One sleep per conflicting freeze. */
    while (c->incarnation == incarnation && !c->stopping) {
        struct cap* cap = cap_lookup(&c->caps, handle, SYS_OBJ_SPACE);
        if (!cap || !(cap->rights & SYS_RIGHT_WRITE))
            return cap;
        struct object* o = object_at(cap->object);
        if (!o->freeze)
            return cap;
        freeze_wait(o);
    }
    return NULL;
}

int64_t space_op_grow(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->flags & ~SYS_REPORT_DISK_FULL) || (s->c | s->d | s->e | s->f) != 0 || s->b == 0) {
        return SYS_E_INVALID;
    }
    struct cap* cap = mutable_space(c, s->a);
    if (cap == NULL) {
        return SYS_E_INVALID;
    }
    if ((cap->rights & SYS_RIGHT_WRITE) == 0) {
        return SYS_E_RIGHTS;
    }
    uint32_t space = object_at(cap->object)->space;
    int64_t  r = store_space_grow(space, s->b);
    if (r == SYS_E_DISK_FULL && s->flags)
        store_refused(space);
    return r;
}

/* Check every range and committed leaf before changing a grant or reservation.
 * A dirty write over a committed hole only needs to be forgotten. */
int64_t space_op_discard(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->d | s->e | s->f) || !s->c || s->c > SYS_DISCARD_RANGES_MAX)
        return SYS_E_INVALID;
    struct cap* cap = mutable_space(c, s->a);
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
    uint64_t selected[BLOCK_WORDS] = { 0 }, needed[BLOCK_WORDS] = { 0 };
    if (blocks > SYS_SPACE_BLOCKS_MAX)
        blocks = SYS_SPACE_BLOCKS_MAX;
    struct ostore_scan scan = { 0 };
    uint32_t           last = 0, added = 0, removed = 0;
    for (uint32_t i = 0; i < s->c; i++) {
        struct sys_block_range r;
        memcpy(&r, cell_ram_at(c, s->b + (uint64_t)i * sizeof r), sizeof r);
        if (!r.count || r.first < last || r.first >= blocks || r.count > blocks - r.first)
            return SYS_E_INVALID;
        last = r.first + r.count;
        for (uint32_t b = r.first; b < last; b++) {
            bool dirty = store_edit(space, b) != NULL;
            if (!dirty && working(space, b))
                continue;
            uint64_t pages[PAGE_WORDS];
            if (store_block_pages(space, b, pages, &scan) < 0)
                return SYS_E_IO;
            uint64_t bit = SYS_U64(1) << (b % 64);
            if (!pages_none(pages)) {
                needed[b / 64] |= bit;
                if (++added > SPACE_DIRTY_MAX - store_space_state(space)->discarded)
                    return SYS_E_FULL;
            } else if (!dirty) {
                continue;
            }
            selected[b / 64] |= bit;
            removed += dirty;
        }
    }
    if (store_space_state(space)->dirty - removed + store_space_state(space)->discarded + added
        > SPACE_DIRTY_MAX)
        return SYS_E_FULL;
    if (!removed && !added)
        return 0;
    uint64_t after[BLOCK_WORDS];
    for (uint32_t i = 0; i < BLOCK_WORDS; i++)
        after[i] = (pending[cap->object][i] & ~selected[i]) | needed[i];
    if (!store_paths(space, groups_of(after)))
        return SYS_E_DISK_FULL;
    discard_windows(space, selected);
    discard_units(space, selected);
    store_space_state(space)->object = cap->object;
    for (uint32_t i = 0; i < BLOCK_WORDS; i++)
        pending[cap->object][i] |= needed[i];
    store_space_state(space)->discarded += added;
    if (removed)
        store_refund();
    return 0;
}

/* Keep uncommitted pages while a live capability outside the replicator
 * can still see them. Snapshot-only handles pin committed revisions and
 * never keep a discarded writer's working copy alive. A message in
 * transit holds its live capability just as a cell does. */
void space_cap_gone(uint32_t object) {
    locked();
    struct object*     o = object_at(object);
    const struct cell* r = bedrock_replicator_cell;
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
    /* Even the replicator can be the preparing caller. Defer the
     * watch-only abandonment test until its edit walk has finished. */
    if (o->freeze)
        o->freeze |= CHECK_CLOSE;
    else
        abandon(o->space, true);
}

/* Each named Space and its object, once. Only the admission pass needs
 * the caller's capabilities. The publisher keeps independent WRITE holds. */
struct commit {
    uint64_t start;
    uint32_t spaces[SYS_TX_SPACES_MAX + SYS_TX_DELETES_MAX];
    uint32_t objects[SYS_TX_SPACES_MAX + SYS_TX_DELETES_MAX];
    uint32_t count;
    uint32_t deletes;
    uint32_t births;
    uint32_t dirty;
};

static int64_t commit_handles(
    struct cell*    c,
    struct commit*  tx,
    const uint64_t* handles,
    uint32_t        count,
    struct cap**    consume,
    bool            unheld) {
    for (uint32_t i = 0; i < count; i++) {
        struct cap* cap = cap_lookup(&c->caps, handles[i], SYS_OBJ_SPACE);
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
            if (consume)
                return SYS_E_INVALID;
            continue; /* publishing twice has always named the space once */
        }
        uint64_t flags = space_flags(space);
        if (flags & SYS_SPACE_DELETING)
            return SYS_E_INVALID;
        if (consume) {
            if (unheld && object_at(cap->object)->holds != 1)
                return SYS_E_BUSY;
            if (!(flags & SYS_SPACE_DELETABLE)) {
                const struct object* o = object_at(cap->object);
                if (c != bedrock_init_cell || !o->retiring_root || cap->rights != SYS_RIGHT_WRITE)
                    return SYS_E_INVALID;
                if (o->holds != 1)
                    return SYS_E_BUSY;
            }
            consume[tx->deletes++] = cap;
        } else {
            tx->count++;
            tx->dirty += store_space_state(space)->dirty + store_space_state(space)->discarded;
            tx->births += (flags & SYS_SPACE_NEW) && store_space_owner(space) != STORE_NO_OWNER;
        }
        tx->spaces[end] = space;
        tx->objects[end] = cap->object;
    }
    return 0;
}

/* ---- Opening and closing windows (docs/m2.md 3) ----------------------- */

static uint32_t cell_keep(const struct cell* c);

/* Stage an ordinary write under disk pressure, even if RAM is
 * plentiful. Leave checked promises and the crossing instruction alone. */
static int64_t make_room(uint32_t keep) {
    for (uint32_t k = 0; k < 2; k++) {
        uint32_t v = dirty_list[k].oldest;
        for (uint32_t n = dirty_list[k].length; n; n--, v = units[v].newer) {
            if (v == keep || !unit_evictable(v))
                continue;
            if (!object_at(store_space_state(units[v].space)->object)->freeze
                && !store_edit(units[v].space, units[v].index)->prepared)
                return unit_evict(v);
        }
    }
    return SYS_E_DISK_FULL;
}

/* A live frame becomes writable only after admission. Reloaded bytes
 * must be compared with the committed node, never their private node. */
static enum space_access unit_dirty(struct cell* c, const struct window* win, uint32_t u) {
    if (units[u].list == LIST_DIRTY)
        return SPACE_ACCESS_AGAIN;
    uint32_t space = units[u].space, index = units[u].index;
    uint32_t object = c->caps.slots[win->cap].object;
    bool     was_pending = working(space, index);
    bool     fresh = !was_pending || !store_edit(space, index);
    if (was_pending && store_block_read(space, index, staged, &ram_node) < 0)
        return SPACE_ACCESS_UNREADABLE;
    uint64_t after[BLOCK_WORDS];
    memcpy(after, pending[object], sizeof after);
    after[index / 64] |= SYS_U64(1) << (index % 64);
    units[u].busy = true; /* the edit's record can reclaim clean units */
    int64_t r = store_try_admit(space, index, groups_of(after));
    units[u].busy = false;
    if (r == SYS_E_IO)
        return SPACE_ACCESS_UNREADABLE;
    if (r == SYS_E_FULL)
        return SPACE_ACCESS_NO_EDIT;
    if (r == SYS_E_DISK_FULL)
        return SPACE_ACCESS_DISK;
    if (r)
        bedrock_die("bug: unknown write admission error");
    if (was_pending)
        memcpy(&nodes[u], &ram_node, sizeof nodes[u]);
    else
        unit_shadow(u);
    if (fresh)
        edit_mark(u, object);
    list_remove(u);
    list_add(u, LIST_DIRTY);
    return SPACE_ACCESS_AGAIN;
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
    enum space_access result = unit_dirty(c, win, win->unit);
    if (result != SPACE_ACCESS_AGAIN)
        return result;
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
 * and the grant made, writable with the block dirty for a store,
 * so that a first store is one exit as before. The block's load never
 * evicts the unit of the window the cell's previous fill gave one to
 * (cell_keep): an access across the boundary of two windows faults at
 * each in turn and runs once both have memory, so the second taking the
 * first's unit would have it fault for ever where the pool has one unit
 * to give. Space grants are non-executable. */
static enum space_access window_fill(struct cell* c, uint32_t w, int store) {
    struct window* win = &c->windows[w];
    uint64_t       start = bedrock_now_ns();
    uint32_t       keep = cell_keep(c);
    int64_t        err = 0;
    uint32_t       u = unit_load(win, keep, &err);
    if (u == NONE) {
        return err == SYS_E_IO ? SPACE_ACCESS_UNREADABLE : SPACE_ACCESS_NO_UNIT;
    }
    enum space_access result = store ? unit_dirty(c, win, u) : SPACE_ACCESS_AGAIN;
    if (result != SPACE_ACCESS_AGAIN) {
        if (units[u].maps == 0)
            unit_release(u);
        return result;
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
static enum space_access try_store(struct cell* c, uint64_t ipa) {
    locked();
    uint64_t incarnation = c->incarnation;
    uint32_t w;
    for (;;) { /* A conflicting commit wakes all writers on release. */
        w = window_of(c, ipa);
        if (w == SYS_SPACE_WINDOWS || !(c->windows[w].flags & WINDOW_WRITABLE))
            return SPACE_ACCESS_DEAD;
        struct object* o = object_at(c->caps.slots[c->windows[w].cap].object);
        if (!o->freeze)
            break;
        freeze_wait(o);
        if (c->incarnation != incarnation || c->stopping)
            return SPACE_ACCESS_DEAD;
    }
    const struct window*            win = &c->windows[w];
    const struct store_space_state* state = store_space_state(win->space);
    if (state->dirty + state->discarded >= SPACE_DIRTY_MAX
        && !marked(pending[state->object], win->index))
    {
        return SPACE_ACCESS_LIMIT;
    }
    if (c->windows[w].unit == NONE) {
        return window_fill(c, w, 1);
    }
    return window_open(c, w);
}

/* Checked and faulting writers get the same local recovery. Spend at
 * most two spill attempts on disk pressure, then use disk_admission's
 * bound. A batch may drop the lock. Resolve the window afresh each time. */
enum space_access space_store(struct cell* c, uint64_t ipa) {
    struct store_pressure pressure = { 0 };
    uint64_t              incarnation = c->incarnation;
    uint32_t              spills = 0;
    for (;;) {
        enum space_access result = try_store(c, ipa);
        if (result != SPACE_ACCESS_DISK)
            return result;
        if (spills < 2) {
            spills++;
            int64_t r = make_room(cell_keep(c));
            if (!r)
                continue;
            if (r == SYS_E_IO)
                return SPACE_ACCESS_UNREADABLE;
            spills = 2;
        }
        if (!store_recover(&pressure))
            return result;
        if (c->incarnation != incarnation || c->stopping)
            return SPACE_ACCESS_DEAD;
    }
}

int64_t space_op_prepare(struct cell* c, const struct sys_slot* s) {
    if ((s->flags & ~SYS_REPORT_DISK_FULL) || (s->flags && s->b)
        || (s->b != 0 && s->b != SYS_RIGHT_READ) || (s->c | s->d | s->e | s->f)
        || s->a % SYS_BLOCK_SIZE)
        return SYS_E_INVALID;
    switch (s->b == SYS_RIGHT_READ ? space_load(c, s->a) : space_store(c, s->a)) {
        case SPACE_ACCESS_AGAIN:
            if (!s->b) {
                struct window* win = &c->windows[window_of(c, s->a)];
                store_edit(win->space, win->index)->prepared = true;
            }
            return 0;
        case SPACE_ACCESS_DISK:
            if (!s->flags)
                return SYS_E_FULL;
            store_refused(c->windows[window_of(c, s->a)].space);
            return SYS_E_DISK_FULL;
        case SPACE_ACCESS_DEAD:       return SYS_E_INVALID;
        case SPACE_ACCESS_NO_UNIT:
        case SPACE_ACCESS_NO_EDIT:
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

static void say_limit(uint32_t space) {
    const struct store_space_state* state = store_space_state(space);
    print_str(BEDROCK_STDERR, " would exceed the Space's COMMIT limit of ");
    print_u64(BEDROCK_STDERR, SPACE_DIRTY_MAX);
    print_str(BEDROCK_STDERR, " blocks (");
    print_u64(BEDROCK_STDERR, state->dirty);
    print_str(BEDROCK_STDERR, " dirty, ");
    print_u64(BEDROCK_STDERR, state->discarded);
    print_str(BEDROCK_STDERR, " staged for discard)\n");
}

/* The rest of SPACE_ACCESS_NO_UNIT's line for a first access of cell c to
 * a block of the small kind or not: what holds the kind's units. A walk of
 * every unit of the kind, once, where the cell ends. */
static void say_no_unit(const struct cell* c, int small) {
    uint32_t dirty = 0;
    uint32_t shadows = 0;
    uint32_t free = 0;
    uint32_t held = 0;  /* free, and no block's while a busy VM may map them (unit_marked) */
    uint32_t clean = 0; /* evictable: the cell's kept one, or ones the room refused */
    uint32_t kept = 0;
    for (uint32_t u = kind_first(small); u < kind_end(small); u++) { /* Bound: the kind */
        if (units[u].space == NONE) {
            free++;
            held += unit_marked(u);
        } else if (units[u].list == LIST_DIRTY) {
            dirty++;
        } else if (unit_evictable(u)) {
            clean++;
            kept += u == cell_keep(c);
        } else {
            shadows++;
        }
    }
    print_str(BEDROCK_STDERR, " found no unit of the block pool to load it into: of the ");
    print_u64(BEDROCK_STDERR, kind_end(small) - kind_first(small));
    print_str(BEDROCK_STDERR, small ? " small units, " : " huge units, ");
    print_u64(BEDROCK_STDERR, dirty);
    print_str(BEDROCK_STDERR, " hold writes not yet committed, ");
    print_u64(BEDROCK_STDERR, shadows);
    print_str(BEDROCK_STDERR, " are shadows, ");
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
            && why != SPACE_ACCESS_NO_EDIT && why != SPACE_ACCESS_DISK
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
        case SPACE_ACCESS_DISK:
            print_str(BEDROCK_STDERR, " needs a rewrite reservation of ");
            print_u64(BEDROCK_STDERR, OSTORE_RUN_PAGES + 2 * OSTORE_NODE_PAGES);
            print_str(BEDROCK_STDERR, " pages plus paths, available pages ");
            print_u64(BEDROCK_STDERR, store_available());
            print_str(BEDROCK_STDERR, "\n");
            return "Space disk reservation refused";
        case SPACE_ACCESS_UNREADABLE:
            print_str(BEDROCK_STDERR, " cannot be read here, which the store said\n");
            return "Space block could not be read";
        case SPACE_ACCESS_NO_EDIT:
            print_str(BEDROCK_STDERR, " needs an edit descriptor, no metadata room\n");
            return "Space edit memory exhausted";
        case SPACE_ACCESS_LIMIT: say_limit(win->space); return "Space commit limit reached";
        case SPACE_ACCESS_NO_UNIT:
            say_no_unit(c, block_small(win->index));
            return "No memory available for the space block";
        case SPACE_ACCESS_AGAIN:
        case SPACE_ACCESS_DEAD:  bedrock_die("bug: a refused access said of no refusal");
    }
    bedrock_die("bug: unknown space access refusal");
}

/* ---- COMMIT ------------------------------------------------------------- */

/* The serving thread owns the caller until this op returns (cell_step,
 * including the borrower check). Stop requests do not drop its handles.
 * Check the whole set before claiming any member. A waiter owns none. */
static struct object* commit_conflict(const struct commit* tx) {
    for (uint32_t i = 0; i < tx->count + tx->deletes; i++) {
        struct object* o = object_at(tx->objects[i]);
        if (o->freeze)
            return o;
    }
    return NULL;
}

/* Linux task-map.inc garden_unmap retires a running task's old grant
 * before return. A busy VM must settle before it can run again. Only
 * surviving open windows need remapping on cancellation. Detach (even
 * eviction followed by a read) and a new mapping both clear OPEN. */
static void commit_grants(const struct commit* tx, uint32_t first) {
    for (uint32_t k = 0; k < bedrock_cell_count; k++) {
        struct cell* c = bedrock_cell(k);
        for (uint32_t w = 0; w < c->space_window_top; w++) {
            struct window* win = &c->windows[w];
            if (!(win->flags & WINDOW_OPEN))
                continue;
            for (uint32_t i = first; i < tx->count + tx->deletes; i++) {
                if (tx->spaces[i] == win->space) {
                    window_update(c, w);
                    break;
                }
            }
        }
    }
}

static void commit_release(const struct commit* tx, bool published) {
    for (uint32_t i = 0; i < tx->count + tx->deletes; i++) {
        struct object* o = object_at(tx->objects[i]);
        uint32_t       flags = o->freeze;
        if (!(flags & FROZEN) || o->space != tx->spaces[i])
            bedrock_die("bug: lost Space freeze");
        o->freeze = 0;
        if (flags & WAITERS)
            host_wake(&o->freeze);
        if (flags & CHECK_CLOSE)
            space_cap_gone(tx->objects[i]);
    }
    /* Retirement unlinks the id but preserves other holders' grants. */
    if (!published || tx->deletes)
        commit_grants(tx, published ? tx->count : 0);
}

/* The arena has fixed addresses. Only insertion, removal or rewriting
 * can invalidate this cursor, all excluded by the Space freeze. Eviction
 * may stage ahead of us. Never carry a unit or a cap across the pause.
 * The first turn also revokes grants, so break after one edit. Then
 * encode or verify up to four blocks (2,048 pages) per turn. A dirty
 * frame left by cancellation can also need one base refresh. */
static int64_t commit_prepare(struct cell* c, const struct commit* tx) {
    uint64_t incarnation = c->incarnation;
    uint32_t visited = 0;
    for (uint32_t i = 0; i < tx->count; i++) {
        uint32_t space = tx->spaces[i];
        for (struct store_edit* e = store_space_state(space)->edits; e; e = e->next) {
            if (visited == tx->dirty)
                bedrock_die("bug: too many edits");
            if (visited++ % 4 == 1) {
                cell_handoff_off();
                bedrock_batch_break();
                if (c->incarnation != incarnation || c->stopping)
                    return SYS_E_INVALID;
            }
            if (!e->work.rec) {
                uint32_t u = unit_find(space, e->index);
                if (u == NONE)
                    bedrock_die("bug: lost resident edit");
                if (unit_stage(u, e) < 0)
                    return SYS_E_IO;
            } else if (edit_read(space, e, NULL, NULL) < 0) {
                return SYS_E_IO;
            }
        }
    }
    return 0;
}

static int64_t commit_write(const struct commit* tx) {
    uint32_t left = tx->dirty;
    for (uint32_t i = 0; i < tx->count; i++) {
        uint32_t                  space = tx->spaces[i];
        struct store_space_state* state = store_space_state(space);
        if (!state->dirty && !state->discarded)
            continue;
        store_tx_space(space);
        struct store_edit* e = state->edits;
        const uint64_t*    bits = pending[state->object];
        for (uint32_t j = 0; j < BLOCK_WORDS; j++) {
            for (uint64_t word = bits[j]; word; word &= word - 1) {
                uint32_t index = j * 64 + (uint32_t)__builtin_ctzll(word);
                if (!left-- || (e && e->index < index))
                    bedrock_die("bug: inconsistent pending blocks");
                if (!e || e->index != index) {
                    if (store_tx_discard(space, index) < 0)
                        return SYS_E_IO;
                    continue;
                }
                if (!e->work.rec)
                    bedrock_die("bug: unstaged replacement");
                uint32_t u = unit_find(space, index);
                if (store_adopt(index, e, u == NONE ? NULL : &nodes[u]) < 0)
                    return SYS_E_IO;
                e = e->next;
            }
        }
        if (e)
            bedrock_die("bug: edit without a pending bit");
    }
    if (left)
        bedrock_die("bug: missing pending blocks");
    return 0;
}

/* Before the plan, or after cancellation erased every mark. Only a
 * still-dirty frame has cached places for read-free resumption. An
 * evicted edit keeps its leaf and promise even if reloaded for reading. */
static void commit_restore(const struct commit* tx) {
    for (uint32_t i = 0; i < tx->count; i++) {
        uint32_t                  space = tx->spaces[i];
        struct store_space_state* state = store_space_state(space);
        uint32_t                  left = state->dirty;
        for (struct store_edit* e = state->edits; e; e = e->next) {
            if (!left--)
                bedrock_die("bug: too many edits");
            uint32_t u = unit_find(space, e->index);
            if (e->work.rec && u != NONE && units[u].list == LIST_DIRTY)
                store_restore(e, &nodes[u]);
        }
    }
    commit_release(tx, false);
}

/* The switch transferred the pages and returned the path tails. Drop
 * rewrite credits and cached shadows without consulting the device. */
static void commit_clean(uint32_t space) {
    struct store_space_state* state = store_space_state(space);
    if (!state->dirty && !state->discarded)
        return;
    state->groups = state->paths = 0;
    uint64_t* bits = pending[state->object];
    for (uint32_t j = 0; j < BLOCK_WORDS; j++) {
        for (uint64_t word = bits[j]; word; word &= word - 1) {
            uint32_t           index = j * 64 + (uint32_t)__builtin_ctzll(word);
            uint32_t           u = unit_find(space, index);
            struct store_edit* e = state->edits;
            if (e && e->index == index) {
                store_consumed(e);
                edit_clean(space, e);
                if (u != NONE)
                    unit_reloadable(u);
            } else {
                if (!state->discarded)
                    bedrock_die("bug: missing discard");
                pending_remove(state, index);
                state->discarded--;
                if (u != NONE)
                    store_zero_node(&nodes[u]);
            }
            if (u != NONE && !units[u].maps)
                unit_release(u);
        }
    }
    if (state->edits || state->dirty || state->discarded)
        bedrock_die("bug: pending data or discard count mismatch");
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
            if (!win->pin && !(win->flags & WINDOW_OPEN)) {
                continue;
            }
            for (uint32_t i = 0; i < n; i++) {
                if (spaces[i] == win->space) {
                    if (win->pin)
                        told |= cell_revision(c, win->cap, generation);
                    else
                        win->flags &= (uint16_t)~WINDOW_OPEN;
                    break;
                }
            }
        }
        if (told) {
            cell_deliver(c);
        }
    }
}

/* A run's fork is anonymous and lives while held. It can publish writes
 * and own spaces during that run, but its record is never born. */
static int needs_birth(uint32_t space) {
    return (space_flags(space) & SYS_SPACE_NEW) && store_space_owner(space) != STORE_NO_OWNER;
}

static int64_t commit_check(
    struct cell*           c,
    const struct sys_slot* s,
    const uint64_t*        handles,
    struct commit*         tx,
    struct cap**           consume) {
    memset(tx, 0, sizeof *tx);
    int64_t r = commit_handles(c, tx, handles, (uint32_t)s->b, NULL, false);
    if (r < 0)
        return r;
    r = commit_handles(
        c, tx, handles + s->b, (uint32_t)s->d, consume, (s->flags & SYS_COMMIT_UNHELD) != 0);
    if (r < 0)
        return r;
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
 * retirement before releasing any hold, since a last close steps the walk. */
static void commit_metadata(const struct commit* tx) {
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
}

/* Only the publisher owns this state past the decision. No pointer
 * into the caller's table, execution slot or stack survives in it. */
static struct commit publisher;

/* Recheck conflicts on each wake. After freeze the same lists must
 * still pass admission. Leave pressure recovery to the thawed caller. */
static int64_t commit_admit(
    struct cell*           c,
    const struct sys_slot* s,
    const uint64_t*        handles,
    struct commit*         tx,
    struct cap**           consume,
    const struct commit*   frozen) {
    uint64_t incarnation = c->incarnation;
    for (;;) {
        if (c->incarnation != incarnation || c->stopping)
            return SYS_E_INVALID;
        int64_t r = commit_check(c, s, handles, tx, consume);
        if (r < 0)
            return r;
        if (frozen) {
            if (memcmp(tx, frozen, sizeof *tx))
                return SYS_E_INVALID;
            for (uint32_t i = 0; i < tx->count; i++) {
                if (object_at(tx->objects[i])->freeze & CHECK_FAILED)
                    return SYS_E_IO;
            }
        } else {
            struct object* busy = commit_conflict(tx);
            if (busy) {
                freeze_wait(busy);
                continue;
            }
        }
        if (tx->dirty > OSTORE_TX_BLOCKS_MAX)
            return SYS_E_FULL;
        return store_commit_room(tx->births, tx->deletes) ? 0 : SYS_E_DISK_FULL;
    }
}

static int64_t commit_attempt(struct cell* c, const struct sys_slot* s, const uint64_t* handles) {
    struct cap*   consume[SYS_TX_DELETES_MAX];
    struct commit attempt;
    int64_t       r = commit_admit(c, s, handles, &attempt, consume, NULL);
    if (r < 0)
        return r;
    for (uint32_t i = 0; i < attempt.count + attempt.deletes; i++)
        object_at(attempt.objects[i])->freeze = FROZEN;
    commit_grants(&attempt, 0);
    r = commit_prepare(c, &attempt);
    struct commit* tx = &publisher;
    if (!r)
        r = commit_admit(c, s, handles, tx, consume, &attempt);
    if (r < 0) {
        commit_restore(&attempt);
        return r;
    }
    tx->start = bedrock_now_ns();
    store_plan_begin();
    r = commit_write(tx);
    bool publish = !r && !c->stopping;
    if (store_decide(publish, tx->births, tx->deletes) < 0 || !publish) {
        (void)store_tx_end();
        commit_restore(tx);
        return c->stopping ? SYS_E_INVALID : SYS_E_IO;
    }
    /* Irreversible. Take the writer holds before consuming a retirement
     * or allowing any of the initiating cell's handles to disappear. */
    for (uint32_t i = 0; i < tx->count + tx->deletes; i++)
        object_hold(tx->objects[i], SYS_RIGHT_WRITE);
    for (uint32_t i = 0; i < tx->deletes; i++)
        cell_cap_close(c, consume[i]);
    if (!(s->flags & SYS_COMMIT_SYNC) && (tx->dirty || tx->births || tx->deletes))
        bedrock_flush_later(c);
    return 0;
}

int64_t space_commit_decide(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->e | s->f)
        || (s->flags & ~(uint32_t)(SYS_COMMIT_SYNC | SYS_COMMIT_UNHELD | SYS_REPORT_DISK_FULL))
        || ((s->flags & SYS_COMMIT_UNHELD) && !s->d) || s->b > SYS_TX_SPACES_MAX
        || s->d > SYS_TX_DELETES_MAX || !(s->b | s->d))
        return SYS_E_INVALID;
    /* Even while the task is stopped, delivery can change ring bytes.
     * Copy both bounded inputs once. Look the handles up again on wake. */
    uint64_t handles[SYS_TX_SPACES_MAX + SYS_TX_DELETES_MAX];
    uint64_t writes = s->b * sizeof handles[0], deletes = s->d * sizeof handles[0];
    if ((writes && !cell_in_ram(c, s->a, writes)) || (deletes && !cell_in_ram(c, s->c, deletes)))
        return SYS_E_BOUNDS;
    if (writes)
        memcpy(handles, cell_ram_at(c, s->a), writes);
    if (deletes)
        memcpy(handles + s->b, cell_ram_at(c, s->c), deletes);

    /* Recover only after releasing every freeze. Keep the copied
     * lists and recheck their handles on each new attempt. */
    struct store_pressure pressure = { 0 };
    uint64_t              incarnation = c->incarnation;
    for (;;) {
        int64_t r = commit_attempt(c, s, handles);
        if (r != SYS_E_DISK_FULL)
            return r;
        if (!store_recover(&pressure))
            return s->flags & SYS_REPORT_DISK_FULL ? SYS_E_DISK_FULL : SYS_E_FULL;
        if (c->incarnation != incarnation || c->stopping)
            return SYS_E_INVALID;
    }
}

int64_t space_publish(void) {
    locked();
    const struct commit* tx = &publisher;
    int64_t              generation = store_tx_end();
    commit_metadata(tx);
    if (!tx->dirty && (tx->births || tx->deletes))
        generation = (int64_t)store_flush_target();
    for (uint32_t i = 0; i < tx->count; i++)
        commit_clean(tx->spaces[i]);
    store_notify();
    revision_notify(tx->spaces, tx->count, (uint64_t)generation);
    commit_release(tx, true);
    for (uint32_t i = 0; i < tx->count + tx->deletes; i++)
        mailbox_release_space(tx->objects[i]);
    store_notify(); /* the publisher may have held the last grant */
    return generation;
}

int64_t space_op_commit(struct cell* c, const struct sys_slot* s) {
    bool    sync = s->flags & SYS_COMMIT_SYNC;
    int64_t r = space_commit_decide(c, s);
    if (r < 0)
        return r;
    int64_t  generation = space_publish();
    uint64_t ns = bedrock_now_ns() - publisher.start;
    if (ns > fills.publish_most)
        fills.publish_most = ns;
    if (sync)
        generation = (int64_t)bedrock_flush_wait();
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
    if (c != bedrock_init_cell)
        return SYS_E_INVALID;
    struct cap* instance = cap_lookup(&c->caps, s->a, SYS_OBJ_INSTANCE);
    if (!instance)
        return SYS_E_INVALID;
    if (!(instance->rights & SYS_RIGHT_WRITE))
        return SYS_E_RIGHTS;
    if (s->d == SYS_SPACE_OPEN_TEMPORARY) {
        if (s->b || s->c)
            return SYS_E_INVALID;
        if (!objects_room(NULL, 1) || cell_cap_reserve(c, 1) < 0)
            return SYS_E_FULL;
        uint64_t id[2];
        store_random_id(id);
        int64_t space = store_space_create(id, 1, SYS_SPACE_NEW, STORE_NO_OWNER);
        /* No start_root bit. Admission leaves this root on the dying list. */
        return space < 0 ? space : new_handle(c, (uint32_t)space, root_rights, PAYER_BEDROCK);
    }
    uint64_t kind = s->d & ~(uint64_t)SYS_SPACE_OPEN_RETIRE;
    if ((kind != SYS_SPACE_OPEN_HEAP && kind != SYS_SPACE_OPEN_DEFAULT_STORE
         && s->d != SYS_SPACE_OPEN_PRIVATE_STORE)
        || !s->c || s->c >= SYS_BOOT_PATH_MAX)
        return SYS_E_INVALID;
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
    if ((h->start_root && h->freeze) || (s->start_root && s->freeze))
        return SYS_E_BUSY;
    if (replicator_writes(h->space) || replicator_writes(s->space))
        return replicator_busy(name);
    uint32_t births = (uint32_t)h->start_root + (uint32_t)s->start_root;
    return store_start_room(births) ? 0 : SYS_E_FULL;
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

/* Count queued grants as well as grants in tables. A replicator grant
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
    uint32_t blocks[2] = { 0, 0 }; /* huge, small */
    uint32_t shadows[2] = { 0, 0 };
    for (uint32_t u = 0; u < units_all; u++) {
        uint32_t k = (uint32_t)unit_small(u);
        if (units[u].space == NONE) {
            continue;
        }
        if (units[u].shadow_of != NONE) {
            shadows[k]++;
        } else {
            blocks[k]++;
        }
    }
    /* What the pool holds of the host's memory, in use or not: a huge
     * unit keeps its backing until pressure, a small one gives it back when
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
    if (fills.discards || fills.watched) {
        print_str(BEDROCK_STDERR, "bedrock: pool: ");
        print_u64(BEDROCK_STDERR, fills.discards);
        print_str(BEDROCK_STDERR, " edits abandoned at last close");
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
        print_str(BEDROCK_STDERR, " units evicted; a first access ");
        print_u64(BEDROCK_STDERR, fills.fills == 0 ? 0 : fills.fill_ns / fills.fills / 1000);
        print_str(BEDROCK_STDERR, " us under the lock on average, the longest ");
        print_u64(BEDROCK_STDERR, fills.fill_most / 1000);
        print_str(BEDROCK_STDERR, " us; longest publication under the lock ");
        print_u64(BEDROCK_STDERR, fills.publish_most / 1000);
        print_str(BEDROCK_STDERR, " us\n");
    }
    if (blocks[0] + blocks[1] + shadows[0] + shadows[1] == 0 && held == 0) {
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
        print_u64(BEDROCK_STDERR, blocks[k]);
        print_str(BEDROCK_STDERR, " hold blocks, ");
        print_u64(BEDROCK_STDERR, shadows[k]);
        print_str(BEDROCK_STDERR, " are shadows");
    }
    print_str(BEDROCK_STDERR, "\n");
}

/* ---- The snapshot (docs/m2.md 1, 5) ----------------------------------- */

/* A snapshot is the first GiB of a cell's RAM, what Bedrock keeps mapped for
 * its slot (bedrock/cell.h, CELL_RAM_OWN), a space of its 512 blocks. A cell
 * whose RAM went past it is not written: a space holds 4 GiB at the most,
 * and nothing restores a snapshot yet. */
#define RAM_BLOCKS (CELL_RAM_OWN / SYS_BLOCK_SIZE)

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
        store_block_pages((uint32_t)space, i, pages, NULL);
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

static int space_held(uint32_t space) {
    const struct store_space_state* state = store_space_state(space);
    int64_t                         object = object_find_space(space);
    return state->dirty || state->discarded || state->units || state->pins
        || (object >= 0 && object_at((uint32_t)object)->freeze);
}

/* The pages of block i of c's RAM that the snapshot writes, a bit each,
 * into held: those the host has a page for in the RAM, and those the
 * drive holds of an earlier snapshot, which a write must turn to zeros
 * where the RAM has none. Whether there is any: a block with neither is
 * zero in both and is left as it is, unread, so that a snapshot costs
 * what the cell touched and not the size of its RAM. */
static int snapshot_held(
    const struct cell* c, uint32_t space, uint32_t i, uint64_t held[PAGE_WORDS]) {
    store_block_pages(space, i, held, NULL);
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

/* The snapshot Space is idle. Admit in descending order so insertion
 * is always at the head. Its edits give the write order and own all the
 * promises, including across growth. The RAM fits one level-two group. */
static uint32_t snapshot_admit(const struct cell* c, uint32_t space) {
    _Static_assert(RAM_BLOCKS <= STORE_PAGES, "one snapshot path");
    uint32_t count = 0;
    for (uint32_t i = RAM_BLOCKS; i > 0; i--) {
        uint64_t held[PAGE_WORDS];
        if (!snapshot_held(c, space, i - 1, held))
            continue;
        if (store_admit(space, i - 1, 1) < 0) {
            struct store_space_state* state = store_space_state(space);
            for (uint32_t j = 0; j < count; j++)
                store_forget(space, state->edits);
            (void)store_paths(space, 0);
            return 0;
        }
        count++;
    }
    if (!count)
        bedrock_die("bug: empty RAM snapshot");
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
    uint32_t count = space < 0 ? 0 : snapshot_admit(c, (uint32_t)space);
    if (!count) {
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
    store_tx_space((uint32_t)space);
    struct store_space_state* state = store_space_state((uint32_t)space);
    for (uint32_t k = 0; k < count; k++) {
        struct store_edit* e = state->edits;
        uint32_t           i = e->index;
        uint64_t           held[PAGE_WORDS];
        (void)snapshot_held(c, (uint32_t)space, i, held);
        const uint8_t* src = c->ram + (uint64_t)i * SYS_BLOCK_SIZE;
        if (store_block_read((uint32_t)space, i, staged, &ram_node) < 0)
            unread++;
        else if (store_stage((uint32_t)space, i, src, &ram_node, NULL, held, e) < 0)
            bedrock_die("bug: RAM snapshot write failed after admission");
        store_forget((uint32_t)space, e);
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
