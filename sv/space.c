/* sv/space.c: see sv/space.h. Everything read from a cell is untrusted. */
#include "sv/space.h"

#include "sv/boot.h"
#include "sv/cap.h"
#include "sv/cell.h"
#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/room.h"
#include "sv/sha256.h"
#include "sv/store.h"
#include "sv/sv.h"

/* Two kinds of unit (docs/revisions.md 3, "The pool"): block 0 of every
 * space, and its shadows and old revisions, on the host's small pages,
 * where a unit holds the pages its block holds and no more; every later
 * block on a huge page, 2 MiB at once, where a large object is 10 to 40
 * times faster to write than on small pages
 * (docs/measurements/pool-small-block-zero.md). The huge units are
 * units_huge, half of what the machine holds at startup and never fewer
 * than the least pool cell/sys.h names, SYS_BLOCK_POOL_LEAST
 * (space_init). The small ones are 512 whatever the machine, as many as
 * the least pool's huge units, so that as many spaces can be mapped as
 * when every block 0 took a huge unit, and no more: a page a cell writes
 * into a small unit's zeros later is backed at the fault and asked of no
 * one (sv/room.h), up to 2 MiB a unit, 1 GiB over the 512. Their cost is
 * their level-1 nodes, 20 KiB each, 10 MiB that the host backs as they
 * are used (a small unit's node in its sparse form, a page, and more of
 * them, is a step of its own: docs/store_plan.md 7). */
#define UNITS_LEAST  (SYS_BLOCK_POOL_LEAST / SYS_BLOCK_SIZE) /* the huge units, 512 at least */
#define UNITS_SMALL  512
#define NONE         UINT32_MAX
#define PAGE_WORDS   (STORE_PAGES / 64) /* a bit per page of a block */
#define MEMSLOT_BASE CELL_MEMSLOTS_MAX  /* above the Memory mappings' ids (sv/cell.h) */
/* The dirty units of one space at the most, every slot's together: what
 * one COMMIT writes at the most (store_tx_begin), so that a COMMIT that
 * names the space alone can always write every block it has dirty. A
 * slot's own are at most half of it (cell/sys.h, SYS_DIRTY_SHARE), so a
 * space only cells of three slots or more write can reach it. A COMMIT
 * that names several spaces whose dirty blocks are more than it writes
 * is refused with SYS_E_FULL, which leaves them dirty (space_op_commit). */
#define SPACE_DIRTY_MAX OSTORE_TX_BLOCKS_MAX

/* One block's pages, from a window's first access to the block until no
 * window maps it, or it is evicted, and while it holds dirt. A block's
 * unit is where live windows map it; its shadow holds the committed
 * content once the two part, which the commit diffs against and snapshot
 * windows map; an old revision is a shadow that its commit detached, or
 * the discard of its unit's writes under the replicator's watch
 * (space_cap_gone), pinned by its windows (docs/snapshots.md 2). */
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
                           unit with its memslot still in that cell's VM, which may map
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
 * (tables_init): no static array, since sv's static data is memory cells
 * cannot have, the largest pool's for every machine (sv/room.h,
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
 * recount of sv's own reads none of them. */
static uint32_t             units_huge; /* the huge units, then the small: their numbers */
static uint32_t             units_all;  /* units_huge + UNITS_SMALL */
static struct unit*         units;
static struct ostore_block* nodes;
static uint32_t*            table;
static uint32_t             table_bits;
static uint64_t*            free_map;
static uint32_t*            dirty_units;
static uint32_t             dirty_count;
static struct list          blocks_list[2];  /* by kind: huge, small */
static struct list          shadows_list[2]; /* likewise */
/* What each space holds of the pool, by the store's index of it, below its
 * records' count: its units, so that its last capability can check that
 * its discard left none (space_discard), where that was a walk of every
 * unit; and its dirty units, which SPACE_DIRTY_MAX bounds. 128 KiB,
 * whatever the pool. */
static struct {
    uint32_t units;
    uint32_t dirty;
} space_held_units[OSTORE_RECORDS_MAX];

static uint8_t*            pool_huge;  /* the huge units, from a block boundary */
static uint8_t*            pool_small; /* the small units, likewise */
static struct ostore_block ram_node;   /* the RAM snapshot's blocks', in turn */
/* A block read for a small unit, whole, before the room for its pages is
 * asked: its pages that are not zero are then copied into the unit. The
 * RAM snapshot reads a block here for its node before writing it. */
static uint8_t             staged[SYS_BLOCK_SIZE];
static struct ostore_block staged_node;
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
    uint64_t watched;       /* and with its last but the replicator's (space_cap_gone) */
    uint64_t settled;       /* windows whose memslot waited for their cell's VM, busy in a
                               call the lock was given up for (window_memslot_set) */
    uint64_t cleared;       /* small units freed while a busy VM may still map them: cleared
                               in place, their pages not given back (unit_release) */
} fills;

/* The cells whose VM is busy in a call to the host that sv's lock was
 * given up for (sv/cell.h, vm_busy; space_vm_busy): while there is one,
 * no page that its VM may still map is taken from under it (unit_release).
 * And the times that count came back to none: at each, every memslot a
 * busy cell's window left behind has been settled, so what a unit's left
 * says of an earlier time no longer holds. It may go round: an old mark
 * that reads as this time's has a unit cleared in place for nothing. */
static uint32_t vms_busy;
static uint32_t idle_count;

/* Every entry here runs under sv's lock (docs/m3.md 1): the units and the
 * windows are every cell's. */
static void locked(void) {
    if (!sv_locked()) {
        sv_die("bug: space state touched without the lock");
    }
}

/* Whether unit u is on small pages, and whether block index takes one. */
static int unit_small(uint32_t u) {
    return u >= units_huge;
}

static uint8_t* unit_pages(uint32_t u) {
    return unit_small(u)
             ? pool_small + (uint64_t)(u - units_huge) * SYS_BLOCK_SIZE
             : pool_huge + (uint64_t)u * SYS_BLOCK_SIZE;
}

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

static uint64_t window_ipa(uint32_t w) {
    return SYS_SPACE_WINDOW_IPA + (uint64_t)w * SYS_BLOCK_SIZE;
}

static uint32_t window_slot(uint32_t w) {
    return MEMSLOT_BASE + w;
}

/* count units of address space from a block boundary: one block more is
 * mapped, so that the units can start on one. A mapping of its own for
 * each kind, since the kernel refuses one mapping larger than the
 * machine's memory (mm/util.c, __vm_enough_memory, OVERCOMMIT_GUESS), and
 * the two kinds together are 2 GiB. */
static uint8_t* pool_map(uint64_t count) {
    int64_t p = linux_mmap(
        count * SYS_BLOCK_SIZE + SYS_BLOCK_SIZE,
        LINUX_PROT_READ | LINUX_PROT_WRITE,
        LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS,
        -1);
    if (p < 0) {
        sv_die("cannot map the block pool");
    }
    return (uint8_t*)(uintptr_t)(((uint64_t)p + SYS_BLOCK_SIZE - 1) & ~(SYS_BLOCK_SIZE - 1));
}

static uint64_t align_up(uint64_t n, uint64_t to) {
    return (n + to - 1) & ~(to - 1);
}

/* A mapping of size bytes, whole host pages, of private memory that reads
 * as zero; NULL when the host refuses. */
static uint8_t* map_zero(uint64_t size) {
    int64_t p = linux_mmap(
        size, LINUX_PROT_READ | LINUX_PROT_WRITE, LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS, -1);
    return p < 0 ? NULL : (uint8_t*)(uintptr_t)p;
}

/* The pool's tables mapped, for units_all units, every unit free and on
 * no list: the records, the table, the free map and the dirty units in one
 * mapping, promised whole (sv/room.h); the nodes in another, on small
 * pages, promised by the unit (unit_room). */
static void tables_init(void) {
    table_bits = 1;
    while ((SYS_U64(1) << table_bits) < 2 * (uint64_t)units_all) { /* Bound: 31 doublings */
        table_bits++;
    }
    if (table_bits > 30 || units_all % 64 != 0 || units_huge % 64 != 0) {
        sv_die("bug: the block pool's units are past the table, or not whole words of a bitmap");
    }
    uint64_t entries = SYS_U64(1) << table_bits;
    uint64_t at_table = align_up((uint64_t)units_all * sizeof(struct unit), 64);
    uint64_t at_free = align_up(at_table + entries * sizeof(uint32_t), 64);
    uint64_t at_dirty = align_up(at_free + (uint64_t)units_all / 64 * sizeof(uint64_t), 64);
    uint64_t size = align_up(at_dirty + (uint64_t)units_all * sizeof(uint32_t), room_page());
    uint64_t nodes_size = align_up((uint64_t)units_all * sizeof(struct ostore_block), room_page());
    uint8_t* base = map_zero(size);
    nodes = (struct ostore_block*)(void*)map_zero(nodes_size);
    if (base == NULL || nodes == NULL
        || linux_madvise((uint8_t*)nodes, nodes_size, LINUX_MADV_NOHUGEPAGE) < 0)
    {
        sv_die("cannot map the block pool's tables, or put its nodes on small pages");
    }
    units = (struct unit*)(void*)base;
    table = (uint32_t*)(void*)(base + at_table);
    free_map = (uint64_t*)(void*)(base + at_free);
    dirty_units = (uint32_t*)(void*)(base + at_dirty);
    room_own(base, size);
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
    /* A window is one memslot of one block, and KVM maps it with a
     * stage-2 block where the host backs it with a huge page, which it
     * looks for when the low 21 bits of the IPA and the host address agree
     * (Documentation/virt/kvm/api.rst, 4.35 KVM_SET_USER_MEMORY_REGION;
     * arch/arm64/kvm/mmu.c, transparent_hugepage_adjust): so the huge
     * units start on a block boundary. The small units' memslots are the
     * same, onto pages the host backs one at a time, so KVM maps them a
     * page at a time: a stage-2 fault for each page a cell touches
     * first.
     *
     * The huge units are half of what the machine holds now, before any
     * cell and before the pool's tables, as a slot's share is an eighth
     * of it (sv/main.c, cells_limit_set), in whole words of the free map
     * and never fewer than the least pool's: 512 on a machine of
     * 2,048 MiB, which holds about 1,780 MiB then, 1,920 on 8,192 MiB,
     * and about 32,700 on one of 128 GiB. Fixed for the run, and given
     * to blocks whether cells want
     * the memory or not: a clean block read once stays until a load
     * evicts it, and a start, a unit of RAM or an object that finds no
     * room does not evict it, since an eviction deletes memslots under
     * sv's lock; a free huge unit keeps its pages, so the pool holds what
     * it held at its fullest (docs/project.md 10). */
    uint64_t half = room_now() / 2 / SYS_BLOCK_SIZE / 64 * 64;
    units_huge = half > UNITS_LEAST ? (uint32_t)half : UNITS_LEAST;
    units_all = units_huge + UNITS_SMALL;
    tables_init();
    pool_huge = pool_map(units_huge);
    pool_small = pool_map(UNITS_SMALL);
    if (linux_madvise(pool_small, (uint64_t)UNITS_SMALL * SYS_BLOCK_SIZE, LINUX_MADV_NOHUGEPAGE)
        < 0)
    {
        sv_die("cannot put the block pool's small units on small pages");
    }
}

_Static_assert(NONE == UINT32_MAX, "a free window's space and unit are what sv/space.h says");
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
    sv_die("bug: the block pool's table has no empty entry");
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
            sv_die("bug: a block given a second unit");
        }
        i = (i + 1) & mask;
    }
    sv_die("bug: the block pool's table has no empty entry");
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
            sv_die("bug: a block's unit not in the block pool's table");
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
        default:           sv_die("bug: a unit's list is none of the pool's");
    }
}

/* Unit u, on no list, the newest of the list of its kind. */
static void list_add(uint32_t u, uint32_t list) {
    if (units[u].list != LIST_NONE) {
        sv_die("bug: a unit put on a second list");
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
        sv_die("bug: a list of the block pool shorter than its units");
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
        sv_die("bug: a shadow or an old revision made its block's unit");
    }
    table_put(u);
    list_add(u, LIST_BLOCKS);
}

/* Unit u is free: its space NONE, off its list and the table, its bit set
 * in the free map, and a small unit's pages given back to the host, so
 * that a free small unit holds none of the machine's and reads as zero
 * (LINUX_MADV_DONTNEED, sv/linux.h). No window maps it: a window's
 * release, a commit or an eviction frees a unit once the last window has
 * gone. A huge unit keeps its pages for the next block, which is written
 * over it whole.
 *
 * A window that is gone may have its memslot still, in a VM that is busy
 * (window_memslot_set leaves it for the cell's thread), and to take pages
 * a VM maps the host asks that VM first, which is held for as long as
 * the memslot's slow end takes it (Linux 7.3.3, virt/kvm/kvm_main.c, the
 * MMU notifier's invalidate_range_start; arch/arm64/kvm/mmu.c:2694,
 * kvm_arch_flush_shadow_memslot under the VM's mmu_lock): this thread
 * would wait there for it, under sv's lock, with every cell behind it.
 * So a unit that a busy cell's window left with its memslot in place
 * (unit_left), freed before every VM has been idle again, has its pages
 * cleared where they are, those that hold something, a store to each and
 * no call that asks a VM. It reads as zero all the same and keeps those
 * pages until it is freed again. And it is given to no block until
 * every VM has been idle (unit_lowest): a page of it that a cell only
 * read is the host's zero page, and the store that fills it would be a
 * copy, which asks the VMs as the madvise does (mm/memory.c:4035,
 * wp_page_copy). A block that takes it after that asks the room for all
 * its pages as if the unit held none, which errs to the refusal
 * (unit_fill). Only such a unit: every other goes back to the host as
 * ever, so that an eviction made for the machine's room (unit_take)
 * gives the room what it was made for. */
static void unit_pages_held(uint32_t u, uint64_t pages[PAGE_WORDS]);

/* Window win of c is about to leave unit u, by a detach or a split. */
static void unit_left(const struct cell* c, const struct window* win, uint32_t u) {
    if (c->vm_busy && (win->flags & WINDOW_SLOT) != 0) {
        units[u].left = idle_count + 1;
    }
}

/* Whether a busy VM may map u's pages still, through a memslot a window
 * left behind. */
static int unit_marked(uint32_t u) {
    return vms_busy != 0 && units[u].left == idle_count + 1;
}

static void unit_release(uint32_t u) {
    if (units[u].maps != 0 || units[u].space == NONE || units[u].dirty_at != NONE) {
        sv_die("bug: a unit freed while a window maps it, free, or dirty");
    }
    if (units[u].list == LIST_BLOCKS) {
        table_remove(u);
    }
    list_remove(u);
    if (space_held_units[units[u].space].units == 0) {
        sv_die("bug: a space's units below zero");
    }
    space_held_units[units[u].space].units--;
    units[u].space = NONE;
    free_map[u / 64] |= SYS_U64(1) << (u % 64);
    if (!unit_small(u)) {
        return;
    }
    if (!unit_marked(u)) {
        if (linux_madvise(unit_pages(u), SYS_BLOCK_SIZE, LINUX_MADV_DONTNEED) < 0) {
            sv_die("cannot give a small unit's pages back to the host");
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

/* What the host pages holding the pages set in pages take of the machine,
 * in bytes: a host page for every one that holds a page of them. */
static uint64_t pages_bytes(const uint64_t pages[PAGE_WORDS]) {
    uint64_t host = room_page();
    uint32_t per = (uint32_t)(host / SYS_PAGE_SIZE); /* store pages a host page */
    uint64_t bytes = 0;
    for (uint32_t i = 0; i < STORE_PAGES; i += per) {
        uint32_t any = 0;
        for (uint32_t k = i; k < i + per; k++) {
            any |= (uint32_t)(pages[k / 64] >> (k % 64)) & 1;
        }
        bytes += any ? host : 0;
    }
    return bytes;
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

/* What taking unit u, a free one or one just given up, takes of the
 * host's memory beside bytes, which a caller counted for a small unit:
 * its node's pages that are not in memory, and a huge unit's own (sv/room.h,
 * room_absent). A unit's pages and its node are written where it is
 * taken, so they are promised there and owed nowhere. A huge unit is
 * written whole, a block read in or copied; a node is written whole, the
 * block's or its unit's; and a huge unit and a node that were taken before
 * are in memory still, since nothing gives their pages back. A node's
 * pages are the host pages it lies in, which on a host of larger pages it
 * shares with its neighbours, so that one may be counted for both. A
 * small unit is zero when free and holds nothing, or pages cleared in
 * place (unit_release), and is given only the pages of its block that are
 * not zero: bytes, which is what it takes, or more than it takes where
 * the unit kept cleared pages, which errs to the refusal. Nothing is read
 * from the host's page state that the room's recount inside room_has
 * changes: it gives back no unit's and no node's pages. */
static int unit_room(uint32_t u, uint64_t bytes) {
    uint64_t page = room_page();
    uint64_t at = (uint64_t)(uintptr_t)&nodes[u];
    uint64_t from = at & ~(page - 1);
    uint64_t to = align_up(at + sizeof nodes[u], page);
    bytes += room_absent((const uint8_t*)(uintptr_t)from, to - from);
    if (!unit_small(u)) {
        bytes += room_absent(unit_pages(u), SYS_BLOCK_SIZE);
    }
    return room_has(bytes, ROOM_UNIT);
}

/* A free unit of the kind, or NONE: the lowest, when the machine has the
 * memory for it and its node (unit_room). The units ever taken are the
 * lowest, so the lowest free one costs the least. bytes is a small unit's
 * pages that are not zero, which the caller counted; 0 for a huge one. */
static uint32_t unit_free(int small, uint64_t bytes) {
    uint32_t u = unit_lowest(small);
    if (u == NONE) {
        return NONE;
    }
    return unit_room(u, small ? bytes : 0) ? u : NONE;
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
        sv_die("bug: a shadow of another unit, or one dirty, pinned or written");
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
            sv_die("bug: a list of the block pool shorter than its length");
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
 * ago, never keep. First in, first out, since sv sees no access bits: a
 * cell's accesses reach it only at a window's first, and KVM gives no
 * account of the stage-2 entries' (a reference bit sampled by unmapping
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
static void window_memslot_set(struct cell* c, uint32_t w);

/* Unit u evicted: every window onto it, in every cell, loses its memslot,
 * so that the cell's next access there exits and loads the block again
 * (window_fill), and u is free. A memslot deleted under a running vCPU is
 * gone for it when the call returns (Documentation/virt/kvm/api.rst,
 * 4.35 KVM_SET_USER_MEMORY_REGION: deleting a slot), as the commit's
 * close relies on (commit_close). The walk stops at the unit's last
 * window. */
static void unit_evict(uint32_t u) {
    if (!unit_evictable(u)) {
        sv_die("bug: an eviction of a unit that may not be evicted");
    }
    for (uint32_t k = 0; k < sv_cell_count && units[u].maps != 0; k++) { /* Bound: the slots */
        struct cell* c = sv_cell(k);
        for (uint32_t w = 0; w < c->space_window_top; w++) {
            if (c->windows[w].unit == u) {
                window_detach(c, w);
            }
        }
    }
    if (units[u].maps != 0 || units[u].writers != 0) {
        sv_die("bug: an evicted unit's windows are not all found");
    }
    unit_release(u);
    fills.evictions++;
}

/* A unit of the kind for a block or a shadow, keep left alone: a free
 * one; else a disposable shadow's (unit_disposable); else a clean block's,
 * evicted. NONE when every unit of the kind is dirty, pinned or keep.
 * The machine's memory decides too (sv/room.h): a free unit the machine
 * has no room for is passed over for one given up, a huge unit's pages
 * being in memory still and a small one's going back to the host, after
 * which the room is asked again, a unit given up at a time. */
static uint32_t unit_take(int small, uint64_t bytes, uint32_t keep) {
    for (uint32_t turn = 0; turn <= UNITS_SMALL; turn++) { /* Bound: a turn frees a unit */
        uint32_t u = unit_free(small, bytes);
        if (u != NONE) {
            return u;
        }
        u = unit_disposable(small);
        if (u != NONE) {
            unit_detach(units[u].shadow_of);
            if (units[u].space != NONE) {
                sv_die("bug: an evicted shadow still in use");
            }
        } else {
            u = unit_victim(small, keep);
            if (u == NONE) {
                return NONE;
            }
            unit_evict(u);
        }
        if (!small) {
            return unit_room(u, 0) ? u : NONE;
        }
    }
    return NONE;
}

/* Whether unit_take could find a unit of the kind, the machine's memory
 * aside: one free, a shadow no window maps, or one to evict. Asked before
 * a small block is read, so that a full pool refuses before 2 MiB is read
 * and verified under the lock, as it did when the unit came first. It
 * says yes of a unit to evict that a busy cell's window maps, which the
 * eviction then leaves for nobody until the VMs are idle (unit_release):
 * unit_take evicts the next, and may find none. */
static int unit_takeable(int small, uint32_t keep) {
    return unit_lowest(small) != NONE || unit_disposable(small) != NONE
        || unit_victim(small, keep) != NONE;
}

/* Unit s, free, taken: its fields a fresh unit's of block index of space,
 * its content written, its bit in the free map clear. No window, no dirt,
 * no shadow, a shadow of nothing, on no list: the caller makes it its
 * block's unit (unit_block) or a shadow (unit_shadow_of). */
static void unit_set(uint32_t s, uint32_t space, uint32_t index) {
    uint64_t bit = SYS_U64(1) << (s % 64);
    if (units[s].space != NONE || units[s].list != LIST_NONE || (free_map[s / 64] & bit) == 0
        || space >= OSTORE_RECORDS_MAX)
    {
        sv_die("bug: a unit taken that is not free, or for no space of the store");
    }
    free_map[s / 64] &= ~bit;
    space_held_units[space].units++;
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

/* Unit u, clean, dirty from now on: charged to the share of c, the cell
 * whose store found it clean, which has room for it, and counted among its
 * space's dirty units, which have room for it too (dirt_refused), and the
 * pool's. The charge is the slot's and stays with the unit, whoever stores
 * into it next or commits it, and whatever becomes of the cell, until
 * unit_clean. */
static void unit_charge(struct cell* c, uint32_t u) {
    struct share* share = cell_share(c);
    uint32_t      k = (uint32_t)unit_small(u);
    uint32_t*     space = &space_held_units[units[u].space].dirty;
    if (units[u].dirt || units[u].charged != NONE || share->dirty[k] >= SYS_DIRTY_SHARE
        || *space >= SPACE_DIRTY_MAX || dirty_count >= units_all)
    {
        sv_die("bug: dirt charged twice, or past the share or the space's");
    }
    share->dirty[k]++;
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
        sv_die("bug: a clean unit cleaned, or a dirty one charged to no slot or not listed");
    }
    struct share* share = &sv_cell(units[u].charged)->share;
    uint32_t      k = (uint32_t)unit_small(u);
    uint32_t*     space = &space_held_units[units[u].space].dirty;
    if (share->dirty[k] == 0 || *space == 0) {
        sv_die("bug: a share's or a space's dirty units below zero");
    }
    share->dirty[k]--;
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

/* The pages of small unit u that are not zero, a bit each: of those the
 * host has a page for, the ones that are not zero, since a page a cell
 * only read is the host's zero page. */
static void unit_pages_held(uint32_t u, uint64_t pages[PAGE_WORDS]) {
    memset(pages, 0, PAGE_WORDS * sizeof pages[0]);
    pages_present(unit_pages(u), pages);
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
        sv_die("bug: a small unit taken with something in it");
    }
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        if (((pages[i / 64] >> (i % 64)) & 1) != 0) {
            uint64_t off = (uint64_t)i * SYS_PAGE_SIZE;
            memcpy(unit_pages(s) + off, src + off, SYS_PAGE_SIZE);
        }
    }
}

/* The block's committed revision in a unit of its kind that unit_take
 * gives, keep left alone: read straight into a huge unit, which is
 * written whole, or for a small one read into staged first and its pages
 * that are not zero copied, once the machine has the room for them. The
 * unit's fields are the caller's to set. NONE with *err SYS_E_FULL or
 * SYS_E_IO, the latter when the block cannot be read here, reported by
 * the store; a unit taken stays free then. */
static uint32_t unit_read(uint32_t space, uint32_t index, uint32_t keep, int64_t* err) {
    if (!block_small(index)) {
        uint32_t u = unit_take(0, 0, keep);
        if (u == NONE) {
            *err = SYS_E_FULL;
            return NONE;
        }
        if (store_block_read(space, index, unit_pages(u), &nodes[u]) < 0) {
            *err = SYS_E_IO;
            return NONE;
        }
        return u;
    }
    if (!unit_takeable(1, keep)) {
        *err = SYS_E_FULL;
        return NONE;
    }
    if (store_block_read(space, index, staged, &staged_node) < 0) {
        *err = SYS_E_IO;
        return NONE;
    }
    uint64_t pages[PAGE_WORDS];
    store_node_pages(&staged_node, pages);
    uint32_t u = unit_take(1, pages_bytes(pages), keep);
    if (u == NONE) {
        *err = SYS_E_FULL;
        return NONE;
    }
    unit_fill(u, staged, pages);
    memcpy(&nodes[u], &staged_node, sizeof nodes[u]);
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
        sv_die("bug: a shadow of a dirty or shadowed unit");
    }
    int      small = unit_small(u);
    uint64_t pages[PAGE_WORDS];
    uint64_t bytes = 0;
    if (small) {
        unit_pages_held(u, pages);
        bytes = pages_bytes(pages);
    }
    uint32_t s = take ? unit_take(small, bytes, u) : unit_free(small, bytes);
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
    if (!units[u].dirt || units[u].shadow != NONE) {
        sv_die("bug: a shadow read for a clean or shadowed unit");
    }
    int64_t  err = 0;
    uint32_t s = unit_read(units[u].space, units[u].index, u, &err);
    if (s == NONE) {
        return err;
    }
    unit_set(s, units[u].space, units[u].index);
    unit_shadow_of(s, u);
    return 0;
}

/* The block's pages: the unit it is loaded in, or a unit taken with its
 * content read in (zero when it holds only zeros), keep left alone. NONE
 * with *err set when the pool has no unit for it or it cannot be read
 * here, the latter reported by the store. */
static uint32_t unit_load(uint32_t space, uint32_t index, uint32_t keep, int64_t* err) {
    uint32_t u = unit_find(space, index);
    if (u != NONE) {
        return u;
    }
    u = unit_read(space, index, keep, err);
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
    uint32_t u = unit_load(space, index, NONE, err);
    if (u == NONE) {
        return NONE;
    }
    if (!units[u].dirt && units[u].writers == 0 && units[u].shadow == NONE) {
        return u;
    }
    if (units[u].shadow == NONE) {
        int64_t r = units[u].dirt ? unit_shadow_read(u) : unit_shadow(u, 1);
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
        sv_die("bug: snapshot windows on a unit that is dirty, written or shadowed");
    }
    int64_t r = unit_shadow(u, 1);
    if (r < 0) {
        return r;
    }
    uint32_t s = units[u].shadow;
    for (uint32_t k = 0; k < sv_cell_count; k++) { /* Bound: the slots, "The walks" below */
        struct cell* c = sv_cell(k);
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
            window_memslot_set(c, w); /* onto the shadow, read-only as a snapshot's is */
        }
    }
    if (units[u].snaps != 0) {
        sv_die("bug: snapshot windows left on a split unit");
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
        sv_die("bug: an idle unit that is mapped, dirty or a shadow");
    }
    uint32_t s = units[u].shadow;
    if (s != NONE) {
        if (units[s].shadow_of != u || units[s].snapshot) {
            sv_die("bug: a shadow of another unit, or pinned");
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

/* The memslot of window w of cell c, made what the window's record says:
 * none while the window has no unit, else one of the block onto its unit's
 * pages, writable while the window is open. Made anew: the host changes
 * neither a slot's read-only flag nor its memory in place (sv/kvm_abi.h),
 * so what the VM has under the window's id (WINDOW_SLOT) is deleted
 * first.
 *
 * Not while the cell's VM is busy (sv/cell.h, vm_busy): the thread that
 * serves the cell is in a call to the host on that VM with sv's lock
 * given up, a memslot's slow end, and a second call would wait in the
 * host for the first, under the lock, with every cell behind it. The
 * window is left unsettled, and that thread settles it once it has the
 * lock again (space_vm_busy), before the cell runs: the cell is in
 * its doorbell until then and touches no window, so nobody sees the
 * memslot the record no longer describes. What the record says is done,
 * the unit's counts and its windows: only the host's part waits. */
static void window_memslot_set(struct cell* c, uint32_t w) {
    struct window* win = &c->windows[w];
    if (c->vm_busy) {
        win->flags |= WINDOW_UNSETTLED;
        c->windows_unsettled = true;
        return;
    }
    win->flags &= (uint16_t)~WINDOW_UNSETTLED;
    if ((win->flags & WINDOW_SLOT) != 0) {
        /* A cell that ended with its windows' memslots lost its VM first,
         * and the memslots with it (sv/cell.c, cell_finish). */
        if (c->vm_made && vm_unmap(&c->vm, window_slot(w)) < 0) {
            sv_die("cannot unmap a space window");
        }
        win->flags &= (uint16_t)~WINDOW_SLOT;
    }
    if (win->space == NONE || win->unit == NONE) {
        return;
    }
    if (!c->vm_made) {
        sv_die("bug: a space window mapped in a cell whose VM has ended");
    }
    int writable = (win->flags & WINDOW_OPEN) != 0;
    if (vm_map(
            &c->vm, window_slot(w), window_ipa(w), SYS_BLOCK_SIZE, unit_pages(win->unit), writable)
        < 0)
    {
        sv_die("cannot map a block into a cell");
    }
    win->flags |= WINDOW_SLOT;
}

void space_vm_busy(struct cell* c, bool busy) {
    locked();
    if (c->vm_busy == busy) {
        sv_die("bug: a cell's VM made busy twice, or idle twice");
    }
    c->vm_busy = busy;
    if (busy) {
        vms_busy++;
        return;
    }
    if (vms_busy == 0) {
        sv_die("bug: more VMs idle than were busy");
    }
    vms_busy--;
    idle_count += vms_busy == 0; /* c's are settled below, before the lock goes */
    if (!c->windows_unsettled) {
        return;
    }
    c->windows_unsettled = false;
    /* Every window, not only those below space_window_top: one released
     * meanwhile is free and has its memslot still. Bound: a slot's windows. */
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
        if ((c->windows[w].flags & WINDOW_UNSETTLED) != 0) {
            window_memslot_set(c, w);
            fills.settled++;
        }
    }
}

/* The walks of every cell's windows: a split, an eviction, a commit's
 * close and its REVISIONs look at the windows of every slot in use, each up to
 * the cell's space_window_top (sv/cell.h), which window_set raises and
 * window_release lowers: the windows a cell maps, two for most (its heap
 * and its store), where every slot's SYS_SPACE_WINDOWS were 41 KiB to read,
 * 20 MiB a commit with 500 slots. What is left grows with the slots, a
 * slot's entry and its first windows read at each, twice a commit: a
 * slot's entry is about 15 ns with nothing of it cached, on the Mac
 * (docs/measurements/cells-table.md), so some 30 us of a commit beside
 * 500 cells and 0.3 ms beside 5,000, where a commit of one page is
 * 0.2 ms. A list of the windows onto a space would make it the windows
 * there are; not before a machine runs that many cells. */

/* Window w of cell c onto unit u, its memslot made: read-only, or
 * writable for a store, which opens it. The unit's counts with it. */
static void window_attach(struct cell* c, uint32_t w, uint32_t u, int writable) {
    struct window* win = &c->windows[w];
    if (win->space == NONE || win->unit != NONE || units[u].space != win->space
        || units[u].index != win->index)
    {
        sv_die("bug: a window given a unit while free, onto one, or onto another block");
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
    window_memslot_set(c, w);
}

/* Window w of cell c without its unit: its memslot deleted, the unit's
 * counts without it, the window closed. Its writes stay with the unit; the
 * caller decides what becomes of a unit no window maps. */
static void window_detach(struct cell* c, uint32_t w) {
    struct window* win = &c->windows[w];
    struct unit*   u = &units[win->unit];
    if (u->maps == 0) {
        sv_die("a window onto a unit nothing maps");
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
    window_memslot_set(c, w);
}

/* Window w of cell c free again, keeping its writes with the unit; a unit
 * with no window and no dirt is free again. A window that has no unit has
 * no memslot either, but one left unsettled (window_memslot_set). */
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
    win->flags &= WINDOW_VM; /* the VM's state, which is not the mapping's (sv/space.h) */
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

uint32_t space_memslots(const struct cell* c) {
    locked();
    uint32_t n = 0;
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) { /* Bound: a slot's windows */
        n += (c->windows[w].flags & WINDOW_SLOT) != 0;
    }
    return n;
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
    if (space >= OSTORE_RECORDS_MAX) {
        sv_die("bug: a discard of no space of the store");
    }
    for (uint32_t k = dirty_count; k-- > 0;) { /* Bound: the dirty units */
        uint32_t u = dirty_units[k];
        if (units[u].space != space) {
            continue;
        }
        if (units[u].maps != 0 || units[u].snapshot || units[u].shadow_of != NONE) {
            sv_die("bug: a space without a capability has a unit mapped, pinned or a shadow dirty");
        }
        unit_detach(u); /* the shadow free: no window maps it */
        unit_clean(u);
        unit_release(u);
        fills.discards++;
    }
    if (space_held_units[space].units != 0 || space_held_units[space].dirty != 0) {
        sv_die("bug: a unit left of a space without a capability");
    }
}

/* A new space ends at once, so that its id finds nothing from the drop on
 * (docs/store_plan.md 13, decision 24), whatever the walk's place in the
 * list; one being deleted, or one the store has no room to end now, gets
 * a step, which may be its own or another's of the list; the rest after
 * the next flush's end (sv/main.c, walk). */
void space_unheld(uint32_t space) {
    locked();
    if ((space_flags(space) & SYS_SPACE_NEW) != 0 && store_space_end_new(space) == 0) {
        sv_flush_due(); /* the record it changed */
        return;
    }
    if (store_space_listed(space) && store_step() > 0) {
        sv_flush_due();
    }
}

/* ---- Handles and ids -------------------------------------------------- */

/* A handle with rights to a space, through the one object for it, made
 * when the space has none: charged to the cell's share for a cell's own op,
 * to no slot (own 0) for the heap and the default store sv gives a cell
 * at its start. SYS_E_FULL with no slot in the table, before an object is
 * made that nothing would hold, or with no room for the object. */
static int64_t new_handle(struct cell* c, uint32_t space, uint32_t rights, int own) {
    int64_t r = cell_cap_reserve(c, 1);
    if (r < 0) {
        return r;
    }
    int64_t obj = object_find_space(space);
    if (obj < 0) {
        obj = own ? object_create_space(space, c->charged, cell_share(c))
                  : object_create_space(space, OBJECT_OWNER_SV, NULL);
    }
    if (obj < 0) {
        return obj;
    }
    int64_t h = cap_alloc(&c->caps, (uint32_t)obj, rights);
    if (h < 0) {
        sv_die("bug: a capability slot counted free was not");
    }
    object_hold((uint32_t)obj, rights);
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
    if (write_all(SV_STDERR, s, sizeof s) < 0) {
        sv_exit(SV_EXIT_SV_ERROR);
    }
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
    if ((s->e | s->f) != 0 || s->a == 0 || s->a > SYS_SPACE_BLOCKS_MAX
        || (s->b & ~(uint64_t)SYS_SPACE_SYNCED) != 0)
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
    if (!cell_in_ram(c, s->c, 2 * sizeof(uint64_t))) {
        return SYS_E_BOUNDS;
    }
    if (objects_room(cell_share(c)) == 0 || cell_cap_reserve(c, 1) < 0) {
        return SYS_E_FULL; /* before the store has an entry nobody holds */
    }
    uint64_t id[2];
    store_random_id(id);
    int64_t space = store_space_create(id, s->a, s->b, under); /* new: born at a commit */
    if (space < 0) {
        return space;
    }
    int64_t h = new_handle(c, (uint32_t)space, SYS_RIGHT_READ | SYS_RIGHT_WRITE, 1);
    if (h < 0) {
        sv_die("no room for a handle after the room check");
    }
    memcpy(cell_ram_at(c, s->c), id, sizeof id);
    return h;
}

/* ---- The exclusion rule (docs/kvr.md 2) ------------------------------ */

/* Whether the replicator has a writable window onto the space. */
static int replicator_writes(uint32_t space) {
    if (sv_replicator_cell == NULL) {
        return 0;
    }
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
        const struct window* win = &sv_replicator_cell->windows[w];
        if (win->space == space && (win->flags & WINDOW_WRITABLE) != 0) {
            return 1;
        }
    }
    return 0;
}

/* The capabilities in c's table that name the object and have every right
 * of rights, 0 for any. Bound: the slots c's table made. */
static uint32_t caps_to(const struct cell* c, uint32_t obj, uint32_t rights) {
    uint32_t n = 0;
    for (uint32_t i = 1; i < c->caps.top; i++) { /* Bound: the slots c's table made */
        const struct cap* k = &c->caps.slots[i];
        n += k->generation != 0 && k->object == obj && (k->rights & rights) == rights;
    }
    return n;
}

/* Whether a live cell other than c holds a capability to the space, or
 * one waits in a queued message, which its receiver will hold
 * (docs/mailbox.md 2: in transit counts as held). The space's object
 * counts both, a capability in every table and one in transit, nothing of
 * sv's own (struct object, holds; a cell that ends has dropped its every
 * slot when it is CELL_DONE): another holds it where the count passes c's
 * own capabilities to it. Bound: c's table, the replicator's own, and no
 * other cell's; asked once for each writable map the replicator makes. */
static int held_by_other(const struct cell* c, uint32_t space) {
    int64_t obj = object_find_space(space);
    if (obj < 0) {
        return 0;
    }
    return object_at((uint32_t)obj)->holds > caps_to(c, (uint32_t)obj, 0);
}

/* SPACE_OPEN by the id alone, the replicator's, which watches every space
 * and writes those no live cell holds (docs/kvr.md 2): READ and WRITE, the
 * boot space READ, since whoever writes it chooses PID 1's sv
 * (sv/boot.h). */
static int64_t replicator_open(struct cell* c, const uint64_t id[2]) {
    if (c != sv_replicator_cell) {
        return SYS_E_INVALID;
    }
    int64_t space = store_space_find(id);
    if (space < 0) {
        return SYS_E_INVALID;
    }
    uint32_t rights = boot_space_is(id) ? SYS_RIGHT_READ : SYS_RIGHT_READ | SYS_RIGHT_WRITE;
    return new_handle(c, (uint32_t)space, rights, 1);
}

/* Through a handle of the owner, with its rights: no such space and
 * another's are one answer, so that an id tells nothing (docs/store_plan.md
 * 13, decision 23). A space sv made has no owner and is opened by nobody;
 * one under an owner being deleted is as if gone. */
int64_t space_op_open(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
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
    if (c != sv_replicator_cell && replicator_writes((uint32_t)space)) {
        return SYS_E_BUSY; /* the replicator writes it: no capability meanwhile (docs/kvr.md 2) */
    }
    return new_handle(c, (uint32_t)space, owner->rights & (SYS_RIGHT_READ | SYS_RIGHT_WRITE), 1);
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
    uint32_t u = snapshot ? unit_committed(space, index, err) : unit_load(space, index, keep, err);
    if (u != NONE && writable && !snapshot && units[u].snaps != 0) {
        *err = unit_split(u);
        if (*err < 0) {
            return NONE;
        }
    }
    return u;
}

/* Window w of cell c, free until now, onto block index of space through
 * the capability in slot ci, with no unit and so no memslot: the cell's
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
        sv_die("bug: a window set that is not free");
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
    if (s->f != 0 || (s->e & ~(uint64_t)SYS_SPACE_MAP_SNAPSHOT) != 0) {
        return SYS_E_INVALID;
    }
    int snapshot = s->e != 0; /* the committed revision, read-only, pinned (docs/kvr.md 2) */
    struct cap* cap = cap_lookup(&c->caps, s->a, SYS_OBJ_SPACE);
    if (cap == NULL) {
        return SYS_E_INVALID;
    }
    if (!cell_in_ram(c, s->d, sizeof(struct sys_space_info))) {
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
    uint32_t w0 = windows_run(c, count);
    if (w0 == NONE) {
        return SYS_E_FULL;
    }
    int writable = (cap->rights & SYS_RIGHT_WRITE) != 0;
    if (writable && !snapshot && c == sv_replicator_cell && held_by_other(c, space)) {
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
        .rights = cap->rights,
        .generation = generation,
        .flags = flags,
    };
    memcpy(cell_ram_at(c, s->d), &info, sizeof info);
    return (int64_t)window_ipa(w0);
}

int64_t space_op_grow(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->c | s->d | s->e | s->f) != 0 || s->b == 0) {
        return SYS_E_INVALID;
    }
    struct cap* cap = cap_lookup(&c->caps, s->a, SYS_OBJ_SPACE);
    if (cap == NULL) {
        return SYS_E_INVALID;
    }
    if ((cap->rights & SYS_RIGHT_WRITE) == 0) {
        return SYS_E_RIGHTS;
    }
    return store_space_grow(object_at(cap->object)->space, s->b);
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
            sv_die("bug: an old revision or a shadow among the dirty units");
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
}

/* A capability to the Space object was destroyed and others remain. When
 * they are all the replicator's, no cell is left that holds the space,
 * and what was left uncommitted in it goes, as it goes with a space's
 * last capability (docs/m6.md decision 5): the replicator's watch of a
 * store is a capability it keeps, and without this a store it watches
 * would keep a dead cell's writes for the next cell started on it. The
 * dirt is a cell's, or the replicator's own of a pull that ended in an
 * error, which it closes without a commit: it writes a space only while
 * no other cell holds a capability to it, and commits what it keeps
 * before it closes the handle it wrote through (docs/kvr.md 2). A unit
 * a window still maps is left, and the space with it. A Space object's
 * holds are capabilities in tables and in messages, none of sv's own
 * (held_by_other), so they are all the replicator's when its table has
 * as many. A watch whose block lost its dirt stays on the shadow, the
 * committed block, as an old revision, with no REVISION since nothing
 * was committed: a small unit pinned until the store's next commit
 * (docs/snapshots.md 2). Bound: the slots the replicator's table made,
 * each time a capability to a space that holds dirt is destroyed while
 * a replicator runs and others remain: a cell that ended with writes
 * not committed, and a second handle to a space being written that is
 * closed, a cell's or the replicator's. No walk for a space with no
 * dirt. */
void space_cap_gone(uint32_t object) {
    locked();
    const struct object* o = object_at(object);
    const struct cell*   r = sv_replicator_cell;
    if (o->space >= OSTORE_RECORDS_MAX) {
        sv_die("bug: a Space object of no space of the store");
    }
    if (r == NULL || o->holds == 0 || space_held_units[o->space].dirty == 0) {
        return;
    }
    uint32_t theirs = caps_to(r, object, 0);
    if (theirs > o->holds) {
        sv_die("bug: the replicator holds more capabilities to a space than the space counts");
    }
    if (theirs != o->holds) {
        return; /* a cell holds it, or a message does */
    }
    space_discard_watched(o->space);
}

/* The spaces a COMMIT names, each once: their count in *n, or an error. */
static int64_t commit_spaces(
    struct cell* c, const struct sys_slot* s, uint32_t* spaces, uint32_t* n) {
    uint64_t count = s->b;
    if (count == 0 || count > SYS_TX_SPACES_MAX) {
        return SYS_E_INVALID;
    }
    if (!cell_in_ram(c, s->a, count * sizeof(int64_t))) {
        return SYS_E_BOUNDS;
    }
    *n = 0;
    for (uint64_t i = 0; i < count; i++) {
        int64_t h;
        memcpy(&h, cell_ram_at(c, s->a + i * sizeof h), sizeof h);
        struct cap* cap = cap_lookup(&c->caps, (uint64_t)h, SYS_OBJ_SPACE);
        if (cap == NULL) {
            return SYS_E_INVALID;
        }
        if ((cap->rights & SYS_RIGHT_WRITE) == 0) {
            return SYS_E_RIGHTS;
        }
        uint32_t space = object_at(cap->object)->space;
        uint32_t k = 0;
        while (k < *n && spaces[k] != space) {
            k++;
        }
        if (k == *n) {
            spaces[(*n)++] = space;
        }
    }
    return 0;
}

/* ---- Opening and closing windows (docs/m2.md 3) ----------------------- */

/* Unit u dirty, for a store of cell c's about to land in it: when it is
 * clean, its shadow taken first if it has none, the block as committed,
 * none when no unit of its kind is free, and the commit hashes; and the
 * unit charged to c's share. A unit dirty already is charged already. */
static void unit_dirty(struct cell* c, uint32_t u) {
    if (units[u].snaps != 0) {
        sv_die("bug: a store under snapshot windows"); /* the writable window split them off */
    }
    if (units[u].dirt) {
        return;
    }
    if (units[u].shadow == NONE) {
        (void)unit_shadow(u, 0);
    }
    unit_charge(c, u);
}

/* Whether a store through window win of cell c is refused: c's share
 * holds SYS_DIRTY_SHARE units of the block's kind dirty already, or the
 * block's space SPACE_DIRTY_MAX of both kinds, every slot's, and the store
 * would make one more, the block's unit being clean or not loaded yet.
 * Asked before a load, so that a refused store loads nothing; the table
 * asked for a unit another window loaded only at a full share or space. */
static int dirt_refused(struct cell* c, const struct window* win) {
    if (cell_share(c)->dirty[block_small(win->index)] < SYS_DIRTY_SHARE
        && space_held_units[win->space].dirty < SPACE_DIRTY_MAX)
    {
        return 0;
    }
    uint32_t u = win->unit != NONE ? win->unit : unit_find(win->space, win->index);
    return u == NONE || !units[u].dirt;
}

/* Window w of cell c, writable, with a unit, after a store to it: its
 * block dirty, its memslot writable. */
static void window_open(struct cell* c, uint32_t w) {
    struct window* win = &c->windows[w];
    if (win->unit == NONE || (win->flags & WINDOW_WRITABLE) == 0) {
        sv_die("bug: a window opened with no unit, or not writable");
    }
    if ((win->flags & WINDOW_OPEN) != 0) {
        /* An open window is a writable memslot, and only the cell's own
         * thread opens one: a commit that remaps it leaves it closed
         * before the lock is released. */
        sv_die("bug: a store left the cell at an open window");
    }
    unit_dirty(c, win->unit);
    win->flags |= WINDOW_OPEN;
    window_memslot_set(c, w);
}

/* The unit cell c's next fill leaves alone: the one the window its last
 * fill gave a unit to maps now, or NONE when that window has none, its
 * unit evicted, or is free (window_release). */
static uint32_t cell_keep(const struct cell* c) {
    if (c->space_keep == 0) {
        return NONE;
    }
    if (c->space_keep > SYS_SPACE_WINDOWS || c->windows[c->space_keep - 1].space == NONE) {
        sv_die("bug: a cell's last fill names a window it does not have"); /* window_release */
    }
    return c->windows[c->space_keep - 1].unit;
}

/* The first access to window w of cell c since it was mapped or its unit
 * was evicted (docs/project.md 10): the block's unit found or loaded,
 * split from snapshot windows that share it when the window is writable
 * (unit_for_window; docs/snapshots.md 2 had that at the map), and the
 * memslot made, writable with the block dirty when the access is a store,
 * so that a first store is one exit as before. The block's load never
 * evicts the unit of the window the cell's previous fill gave one to
 * (cell_keep): an access across the boundary of two windows faults at
 * each in turn and runs once both have memory, so the second taking the
 * first's unit would have it fault for ever where the pool has one unit
 * to give. The split's shadow may evict it, keeping only the block's own
 * unit (unit_shadow): the first window then faults once more and its load
 * keeps the second's, so the access runs a load later, or the cell ends
 * there when that was the last unit to give. Only a data access gets
 * here: the runtime maps windows non-executable (cell/mmu_space.c), and
 * for a fetch from one that a cell's own tables make executable KVM
 * injects an instruction abort into the cell, which ends it with its own
 * fault record (arch/arm64/kvm/mmu.c, kvm_handle_guest_abort, ENOEXEC);
 * KVM skips a cache maintenance instruction to an IPA with no memslot,
 * which then has nothing in the pool to maintain (arch/arm64/kvm/mmu.c,
 * kvm_handle_guest_abort). */
static enum space_access window_fill(struct cell* c, uint32_t w, int store) {
    struct window* win = &c->windows[w];
    uint64_t       start = sv_now_ns();
    int            writable = (win->flags & WINDOW_WRITABLE) != 0;
    uint32_t       keep = cell_keep(c);
    int64_t        err = 0;
    uint32_t       u = unit_for_window(win->space, win->index, writable, 0, keep, &err);
    if (u == NONE) {
        return err == SYS_E_IO ? SPACE_ACCESS_UNREADABLE : SPACE_ACCESS_NO_UNIT;
    }
    if (store) {
        unit_dirty(c, u);
    }
    window_attach(c, w, u, store);
    c->space_keep = w + 1;
    uint64_t ns = sv_now_ns() - start;
    fills.fills++;
    fills.fill_ns += ns;
    fills.fill_most = ns > fills.fill_most ? ns : fills.fill_most;
    return SPACE_ACCESS_AGAIN;
}

/* ---- An access that left the cell (docs/m2.md 3, docs/m3.md 4) ---------- */

/* The window that holds ipa, or SYS_SPACE_WINDOWS when none does. */
static uint32_t window_of(uint64_t ipa) {
    if (ipa < SYS_SPACE_WINDOW_IPA
        || ipa - SYS_SPACE_WINDOW_IPA >= (uint64_t)SYS_SPACE_WINDOWS * SYS_BLOCK_SIZE)
    {
        return SYS_SPACE_WINDOWS;
    }
    return (uint32_t)((ipa - SYS_SPACE_WINDOW_IPA) / SYS_BLOCK_SIZE);
}

/* sv never completes a cell's load or store itself: it gives the window
 * that faulted its memory and the instruction runs again, on the cell's
 * own core, as the one access or the several that it is there. ipa is
 * where the access faulted, not where it starts: an access across the
 * boundary of two windows faults at the first byte of the second when the
 * first has memory, and once for each when neither has, and the two need
 * not be neighbours in IPA. So only the window that holds ipa is looked
 * at, and no length is. */
enum space_access space_store(struct cell* c, uint64_t ipa) {
    locked();
    uint32_t w = window_of(ipa);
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
    window_open(c, w);
    return SPACE_ACCESS_AGAIN;
}

enum space_access space_load(struct cell* c, uint64_t ipa) {
    locked();
    uint32_t w = window_of(ipa);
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
 * the space's dirt (dirt_refused). */
static void say_limit(const struct cell* c, uint32_t space, int small) {
    const struct share* share = &sv_cell(c->charged)->share;
    if (share->dirty[small] < SYS_DIRTY_SHARE) {
        print_str(
            SV_STDERR,
            " is clean, and a store would make one unit more of the space hold writes not yet "
            "committed, every slot's cells' together, than one COMMIT writes, ");
        print_u64(SV_STDERR, SPACE_DIRTY_MAX);
        print_str(SV_STDERR, ": they hold ");
        print_u64(SV_STDERR, space_held_units[space].dirty);
        print_str(SV_STDERR, "\n");
        return;
    }
    print_str(SV_STDERR, " is clean, and a store would make one ");
    print_str(SV_STDERR, small ? "small" : "huge");
    print_str(
        SV_STDERR,
        " unit more hold writes not yet committed than the share of the cells"
        " charged to slot ");
    print_u64(SV_STDERR, c->charged);
    print_str(SV_STDERR, ", SYS_DIRTY_SHARE, ");
    print_u64(SV_STDERR, SYS_DIRTY_SHARE);
    print_str(SV_STDERR, " of each kind: they hold ");
    print_u64(SV_STDERR, share->dirty[0]);
    print_str(SV_STDERR, " huge and ");
    print_u64(SV_STDERR, share->dirty[1]);
    print_str(SV_STDERR, " small\n");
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
    print_str(SV_STDERR, " found no unit of the block pool to load it into: of the ");
    print_u64(SV_STDERR, kind_end(small) - kind_first(small));
    print_str(SV_STDERR, small ? " small units, " : " huge units, ");
    print_u64(SV_STDERR, dirty);
    print_str(SV_STDERR, " hold writes not yet committed, ");
    print_u64(SV_STDERR, pinned);
    print_str(SV_STDERR, " are pinned by snapshots or are shadows, ");
    print_u64(SV_STDERR, clean);
    print_str(SV_STDERR, " are clean, ");
    print_u64(SV_STDERR, kept);
    print_str(SV_STDERR, " of them the block of the cell's last first access, ");
    print_u64(SV_STDERR, free);
    print_str(SV_STDERR, " are free");
    if (held != 0) {
        print_str(SV_STDERR, ", ");
        print_u64(SV_STDERR, held);
        print_str(SV_STDERR, " of them held back while a VM that may map them is busy");
    }
    if (free != held || clean > kept) {
        print_str(SV_STDERR, ", and the machine's memory has no room for another");
    }
    print_str(SV_STDERR, "\n");
}

void space_access_say(const struct cell* c, uint64_t ipa, enum space_access why) {
    locked();
    uint32_t w = window_of(ipa);
    if (w == SYS_SPACE_WINDOWS || c->windows[w].space == NONE
        || (why != SPACE_ACCESS_NO_UNIT && why != SPACE_ACCESS_UNREADABLE
            && why != SPACE_ACCESS_LIMIT))
    {
        sv_die("bug: a refused access said of no window, or not refused");
    }
    const struct window* win = &c->windows[w];
    uint64_t             id[2];
    uint64_t             blocks;
    uint64_t             generation;
    uint64_t             flags;
    store_space_info(win->space, id, &blocks, &generation, &flags);
    print_str(SV_STDERR, "block ");
    print_u64(SV_STDERR, win->index);
    print_str(SV_STDERR, " of space ");
    print_id(id);
    switch (why) {
        case SPACE_ACCESS_UNREADABLE:
            print_str(SV_STDERR, " cannot be read here, which the store said\n");
            return;
        case SPACE_ACCESS_LIMIT:   say_limit(c, win->space, block_small(win->index)); return;
        case SPACE_ACCESS_NO_UNIT: say_no_unit(c, block_small(win->index)); return;
        case SPACE_ACCESS_AGAIN:
        case SPACE_ACCESS_DEAD:    sv_die("bug: a refused access said of no refusal");
    }
}

/* Every open window onto these spaces closes, in every cell, before the
 * blocks are hashed: a cell storing to one on another core then faults
 * into the lock and waits for the commit (docs/m3.md 4), so a revision's
 * bytes are the block's at the close, and the next store is an exit
 * again. A load in the gap between the window's old memslot and its new
 * one is what space_load answers. */
static void commit_close(const uint32_t* spaces, uint32_t n) {
    for (uint32_t k = 0; k < sv_cell_count; k++) { /* Bound: the slots, "The walks" above */
        struct cell* c = sv_cell(k);
        for (uint32_t w = 0; w < c->space_window_top; w++) {
            struct window* win = &c->windows[w];
            if (win->unit == NONE || (win->flags & WINDOW_OPEN) == 0) {
                continue;
            }
            for (uint32_t i = 0; i < n; i++) {
                if (spaces[i] == win->space) {
                    win->flags &= (uint16_t)~WINDOW_OPEN;
                    window_memslot_set(c, w);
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
    uint32_t zero;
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
            sv_die("bug: a free or clean unit among the dirty");
        }
        for (uint32_t i = 0; i < n; i++) {
            if (spaces[i] == units[u].space) {
                if (count == OSTORE_TX_BLOCKS_MAX) {
                    sv_die("bug: a COMMIT's dirty blocks past its spaces' counts");
                }
                uint64_t key = (uint64_t)units[u].space << 32 | units[u].index;
                commit_blocks[count++] = (struct commit_block){ key, u, 0 };
                break;
            }
        }
    }
    commit_sort(commit_blocks, count);
    return count;
}

/* Pass 2: every block of the list written, in its order; the room was
 * taken at the begin. A unit nothing maps is free after. */
static void commit_write(uint32_t count) {
    for (uint32_t k = 0; k < count; k++) {
        uint32_t     u = commit_blocks[k].unit;
        struct unit* unit = &units[u];
        uint32_t     s = unit->shadow;
        uint64_t     held[PAGE_WORDS]; /* a small unit's: what it or its shadow may hold */
        if (unit_small(u)) {
            memset(held, 0, sizeof held);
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
    for (uint32_t k = 0; k < sv_cell_count; k++) { /* Bound: the slots, "The walks" above */
        struct cell* c = sv_cell(k);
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

/* Each new space among the commit's is born with it, so its owner must
 * exist by then: born already, or new and born by the same commit, whose
 * own owner is held to the same rule. One under an owner that would never
 * be born would go with that owner (docs/store_plan.md 13, decision 31):
 * SYS_E_INVALID before anything is written. So is one whose owner is
 * being deleted, which sheds it, and a space being deleted itself, which
 * a cell holds in 3b only when it was shed so, still new: its commit
 * would return a generation for an object that is gone once let go of.
 * Bound: the commit's spaces, squared. */
static int64_t commit_owners(const uint32_t* spaces, uint32_t n) {
    for (uint32_t i = 0; i < n; i++) {
        uint64_t own = space_flags(spaces[i]);
        if ((own & SYS_SPACE_DELETING) != 0) {
            return SYS_E_INVALID;
        }
        if ((own & SYS_SPACE_NEW) == 0) {
            continue;
        }
        int64_t owner = store_space_owner(spaces[i]);
        if (owner < 0) {
            sv_die("bug: a new space with no owner");
        }
        uint64_t flags = space_flags((uint32_t)owner);
        if ((flags & SYS_SPACE_DELETING) != 0) {
            return SYS_E_INVALID;
        }
        if ((flags & SYS_SPACE_NEW) == 0) {
            continue;
        }
        uint32_t k = 0;
        while (k < n && spaces[k] != (uint32_t)owner) {
            k++;
        }
        if (k == n) {
            return SYS_E_INVALID;
        }
    }
    return 0;
}

/* Whether the space is new and its owner is born, which commit_owners
 * made true of every new space of a commit or of its owner among them. */
static int birth_due(uint32_t space) {
    if ((space_flags(space) & SYS_SPACE_NEW) == 0) {
        return 0;
    }
    int64_t owner = store_space_owner(space);
    return owner < 0 || (space_flags((uint32_t)owner) & SYS_SPACE_NEW) == 0;
}

/* Pass 3: each new space among the commit's exists from now on, under the
 * hold of the lock its transaction had, so that one flush makes both
 * durable (docs/store_plan.md 13), an owner before what it owns, in turns
 * of the commit's spaces until a turn births none: an owner chain among
 * them is at most n long. The births: their count, or SYS_E_FULL. A birth
 * is admitted against the store's floor, below the reserve a transaction
 * left free at its end, by more than the records of every space a commit
 * names can be owed (lib/ostore.c, "What the next flush owes"), so after a
 * transaction it has room. In a commit that wrote no block it may not, on
 * a device under 2 GiB filled to the floor: those that had room are born,
 * owners first, so that none is born under one that is not, and the
 * commit is refused as full, which the next flush's end cures; one made
 * again is born once. */
static int64_t commit_births(const uint32_t* spaces, uint32_t n, int wrote) {
    int64_t born = 0;
    int     full = 0;
    for (uint32_t turn = 0; turn < n && !full; turn++) {
        int64_t before = born;
        for (uint32_t i = 0; i < n && !full; i++) {
            if (!birth_due(spaces[i])) {
                continue;
            }
            if (store_space_born(spaces[i]) < 0) {
                if (wrote) {
                    sv_die(
                        "bug: a birth after a transaction found no room above the store's floor");
                }
                full = 1;
                continue;
            }
            born++;
        }
        if (born == before) {
            break;
        }
    }
    for (uint32_t i = 0; i < n && !full; i++) {
        if ((space_flags(spaces[i]) & SYS_SPACE_NEW) != 0) {
            sv_die("bug: a new space of a commit left unborn"); /* commit_owners admitted it */
        }
    }
    if (full) {
        if (born != 0) {
            sv_flush_due(); /* the records that changed; the refused commit has no event */
        }
        return SYS_E_FULL;
    }
    return born;
}

int64_t space_op_commit(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->c | s->d | s->e | s->f) != 0 || (s->flags & ~(uint32_t)SYS_COMMIT_SYNC) != 0) {
        return SYS_E_INVALID;
    }
    uint32_t spaces[SYS_TX_SPACES_MAX];
    uint32_t n;
    int64_t  r = commit_spaces(c, s, spaces, &n);
    if (r == 0) {
        r = commit_owners(spaces, n);
    }
    if (r < 0) {
        return r;
    }
    /* What the transaction would write, by the spaces' counts: more than
     * one COMMIT writes is refused before anything is closed or written,
     * the dirt left with its units. Each space alone is within it
     * (SPACE_DIRTY_MAX), so a COMMIT of fewer of them can succeed. */
    uint64_t dirty = 0;
    for (uint32_t i = 0; i < n; i++) { /* Bound: SYS_TX_SPACES_MAX */
        dirty += space_held_units[spaces[i]].dirty;
    }
    if (dirty > OSTORE_TX_BLOCKS_MAX) {
        return SYS_E_FULL;
    }
    commit_close(spaces, n); /* first: nothing writes the blocks from here on */
    uint32_t revisions = commit_list(spaces, n);
    if (revisions != dirty) {
        sv_die("bug: a COMMIT's dirty blocks are not its spaces' counts");
    }
    if (revisions != 0 && store_tx_begin(revisions) < 0) {
        return SYS_E_FULL; /* the dirt stays with the units; the next store opens again */
    }
    commit_write(revisions);
    int64_t generation = store_tx_end();
    int64_t born = commit_births(spaces, n, revisions != 0);
    if (born < 0) {
        return born; /* no block was written */
    }
    if (revisions == 0 && born != 0) {
        /* No transaction: the births are durable with the next flush to
         * begin, whose generation a COMMITTED at or past is what the cell
         * goes by, where the current one may be a flush's already. */
        generation = (int64_t)store_flush_target();
    }
    revision_notify(spaces, n, (uint64_t)generation);
    if ((s->flags & SYS_COMMIT_SYNC) != 0) {
        /* On the drive before the doorbell returns. Last: the wait lets
         * go of the lock, and nothing of this commit is looked at after. */
        generation = (int64_t)sv_flush_wait();
    } else if (revisions != 0 || born != 0) {
        sv_flush_later(c); /* written; the flush and the event follow */
    }
    return generation;
}

/* ---- The heap --------------------------------------------------------- */

/* An id the next boot derives again: the first 16 bytes of the SHA-256 of
 * salt (with its NUL), the binary path and extra_size bytes of extra.
 * Guessable, which gives nothing since the store's step 3: the space has
 * no owner, and no cell but the replicator opens it by its id
 * (docs/store_plan.md 13). */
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
        sv_die("a binary path too long for a derived id");
    }
    if (extra_size != 0) {
        memcpy(in + n, extra, extra_size);
        n += extra_size;
    }
    uint8_t h[SHA256_SIZE];
    sha256(in, n, h);
    memcpy(id, h, 2 * sizeof(uint64_t));
}

/* The heap and the default store of the binary or label a cell was
 * started under, each derived from the name under a salt of its own. */
#define BOOT_HEAP  0
#define BOOT_STORE 1

/* The id of the space of that kind under the name: the one derivation
 * every boot, every spawn and every check share. */
static void boot_space_id(const char* path, int kind, uint64_t id[2]) {
    static const char heap_salt[] = "garden heap";
    static const char store_salt[] = "garden store";
    switch (kind) {
        case BOOT_HEAP:  derived_id(heap_salt, sizeof heap_salt, path, NULL, 0, id); return;
        case BOOT_STORE: derived_id(store_salt, sizeof store_salt, path, NULL, 0, id); return;
        default:         sv_die("bug: a boot space of no kind");
    }
}

/* A named spawn's table (docs/mailbox.md 6): an id chained from the cell
 * the chain of names began at, a started one, through every word since,
 * never a string of the names. A started parent's key is derived from its
 * start's name under a salt of its own, a named parent's key is its own
 * table's id, and the child's table is derived from the word and that
 * key, 16 bytes after the word, so that the input says where the word
 * ends. So no start's name reaches a table, and no table another: a
 * started "P.m" spawning "x" and the "m" of a started "P" spawning "x"
 * are two tables, though sv's lines name both "P.m.x". Two Gardens that
 * start a program under one name derive its cells' tables alike, which
 * the replicator pairs by id (docs/kvr.md decision 7). */
void space_table_id(const char* start, const uint64_t parent[2], const char* word, uint64_t id[2]) {
    static const char root_salt[] = "garden table root";
    static const char table_salt[] = "garden spawned table";
    uint64_t          key[2];
    if (parent != NULL) {
        key[0] = parent[0];
        key[1] = parent[1];
    } else {
        derived_id(root_salt, sizeof root_salt, start, NULL, 0, key);
    }
    derived_id(table_salt, sizeof table_salt, word, key, sizeof key, id);
}

/* The store's index of that space, or -1 when the store has none yet. */
static int64_t boot_space_find(const char* path, int kind) {
    locked();
    uint64_t id[2];
    boot_space_id(path, kind, id);
    return store_space_find(id);
}

/* The same of the default store of the name, or of the table when table
 * is not NULL. */
static int64_t boot_store_find(const char* path, const uint64_t table[2]) {
    locked();
    return table != NULL ? store_space_find(table) : boot_space_find(path, BOOT_STORE);
}

/* A space a cell gets at its start under the id: the heap, the default
 * store or a spawned cell's table, created with one block when the store
 * does not have it, under owner, STORE_NO_OWNER for the heap and the
 * default store, and born at once, since sv makes it and no cell's commit
 * names it (docs/store_plan.md 13): the room for both was asked
 * (space_boot_room), and a create leaves the reserve free, which is more
 * than a birth needs; with fork, a copy-on-write fork under a new id,
 * printed. The handle, READ and WRITE. With own, its Space object, when
 * the handle is its first, is charged to the cell's share, as a
 * SPACE_CREATE's is (cell/sys.h, SYS_OBJECTS_SHARE); else it is sv's. */
static int64_t boot_space_at(
    struct cell*   c,
    const uint64_t id[2],
    const char*    what,
    int            fork,
    int            own,
    int64_t        owner,
    uint32_t       rights) {
    locked();
    int64_t space = store_space_find(id);
    if (space < 0) {
        space = store_space_create(id, 1, 0, owner);
        if (space < 0) {
            sv_die("no room in the store for a cell's heap, default store or table");
        }
        if (owner != STORE_NO_OWNER && store_space_born((uint32_t)space) < 0) {
            sv_die("bug: no room for the birth of a table the store had room for");
        }
    }
    if (fork) {
        uint64_t fid[2];
        store_random_id(fid);
        int64_t f = store_space_fork((uint32_t)space, fid);
        if (f < 0) {
            /* A space and its forks are one family, and nothing deletes a
             * fork until docs/store_plan.md step 3. */
            _Static_assert(OSTORE_FAMILY_MAX == 16, "the message names the family's limit");
            sv_die(
                "no room in the store for a fork of a cell's heap or default store: a space "
                "and its forks are at most 16 and nothing deletes a fork yet, or the store "
                "holds as many spaces as it can, or is full to its reserve");
        }
        print_str(SV_STDERR, "sv: cell ");
        print_u64(SV_STDERR, c->index);
        print_str(SV_STDERR, ": ");
        print_str(SV_STDERR, what);
        print_str(SV_STDERR, " ");
        print_id(id);
        print_str(SV_STDERR, " forked as ");
        print_id(fid);
        print_str(SV_STDERR, "\n");
        space = f;
    }
    int64_t handle = new_handle(c, (uint32_t)space, rights, own);
    if (handle < 0) {
        sv_die("no room for the handle of a cell's heap, default store or table");
    }
    return handle;
}

static int64_t boot_space(struct cell* c, const char* path, int kind, int fork) {
    uint64_t id[2];
    boot_space_id(path, kind, id);
    return boot_space_at(
        c,
        id,
        kind == BOOT_HEAP ? "heap" : "store",
        fork,
        0,
        STORE_NO_OWNER,
        SYS_RIGHT_READ | SYS_RIGHT_WRITE);
}

/* Whether the space at index space, -1 for one not in the store yet,
 * has no Space object now, which its next handle makes. */
static uint32_t space_objectless(int64_t space) {
    return space < 0 || object_find_space((uint32_t)space) < 0;
}

/* The objects sv makes for itself at a start, charged to no slot: the
 * heap of the binary at path and, when table is NULL, its default store,
 * each when it has none now, as under fork= where only the forks have
 * objects (docs/mailbox.md 6). */
uint32_t space_boot_objects(const char* path, const uint64_t table[2]) {
    locked();
    uint32_t n = space_objectless(boot_space_find(path, BOOT_HEAP));
    if (table == NULL) {
        n += space_objectless(boot_space_find(path, BOOT_STORE));
    }
    return n;
}

uint32_t space_table_objects(const uint64_t table[2]) {
    locked();
    return space_objectless(store_space_find(table));
}

int space_boot_room(const char* path, const uint64_t table[2]) {
    locked();
    uint64_t ids[4];
    uint32_t n = 0;
    boot_space_id(path, BOOT_HEAP, ids);
    n += store_space_find(ids) < 0;
    if (table != NULL) {
        ids[2 * n] = table[0];
        ids[2 * n + 1] = table[1];
    } else {
        boot_space_id(path, BOOT_STORE, ids + 2 * n);
    }
    uint32_t last = store_space_find(ids + 2 * n) < 0;
    n += last;
    return store_space_room(ids, n, table != NULL ? last : 0); /* a table is made under an owner */
}

/* What the heap of the binary at path takes of the machine before the
 * cell's main: its block 0, whose header the runtime reads at start
 * (cell/heap.c), when no unit holds it: the pages of it that are not zero,
 * by its node on the drive (store_block_pages), nothing for a heap not
 * made yet or never committed. Its later blocks are loaded at their
 * first access, each into a huge unit that the machine has room for or
 * one evicted from a clean block (unit_take), so a start does not ask for
 * them, and a heap larger than the pool starts. What a start asks the
 * machine for with the cell's own (sv/main.c, start_memory). */
uint64_t space_boot_fresh(const char* path) {
    locked();
    int64_t space = boot_space_find(path, BOOT_HEAP);
    if (space < 0 || unit_find((uint32_t)space, 0) != NONE) {
        return 0; /* boot_space makes a heap of one block, of zeros */
    }
    uint64_t pages[PAGE_WORDS];
    store_block_pages((uint32_t)space, 0, pages);
    return pages_bytes(pages);
}

/* A start's and a spawn's check: the replicator writes the heap of the
 * binary at path, or its default store or the table (docs/kvr.md 2). */
int space_boot_busy(const char* path, const uint64_t table[2]) {
    locked();
    int64_t h = boot_space_find(path, BOOT_HEAP);
    int64_t s = boot_store_find(path, table);
    return (h >= 0 && replicator_writes((uint32_t)h)) || (s >= 0 && replicator_writes((uint32_t)s));
}

/* The replicator's capabilities with WRITE to the space object obj: those
 * its SPACE_OPEN gave it, which it maps writably only while no other cell
 * holds the space (docs/kvr.md 2). Bound: the replicator's table. */
static uint32_t replicator_writers(uint32_t obj) {
    if (sv_replicator_cell == NULL) {
        return 0;
    }
    return caps_to(sv_replicator_cell, obj, SYS_RIGHT_WRITE);
}

/* A start's check of the one writer of a store (cell/sys.h,
 * SYS_BINARY_ONE_WRITER): the space's object counts the capabilities with
 * WRITE to it, in every table and in transit (struct object, writers),
 * and a cell that ends has dropped every slot by the time it is
 * CELL_DONE, so another holds it where the count passes the replicator's
 * own. The program's own cell holds the only one a start gave: the cells
 * it spawns without a word get the store READ alone
 * (space_default_store_read), so that its end, which init hears after its
 * slots are dropped, is the store's release. A store not in the store
 * yet, or with no object, nobody holds. */
int space_store_held(const char* path) {
    locked();
    int64_t space = boot_space_find(path, BOOT_STORE);
    if (space < 0) {
        return 0;
    }
    int64_t obj = object_find_space((uint32_t)space);
    if (obj < 0) {
        return 0;
    }
    const struct object* o = object_at((uint32_t)obj);
    uint32_t             own = replicator_writers((uint32_t)obj);
    if (own > o->writers) {
        sv_die("bug: the replicator holds more capabilities with WRITE than a space counts");
    }
    return o->writers > own;
}

/* Whether the cell's table holds a capability with WRITE to the object.
 * Bound: the slots its table made. */
static bool cell_writes(const struct cell* c, uint32_t obj) {
    return caps_to(c, obj, SYS_RIGHT_WRITE) != 0;
}

/* Whether the cell was started under the name: neither spawned with a
 * word nor without one, its name compared to its NUL. */
static bool started_under(const struct cell* c, const char* path) {
    if (c->named || c->unnamed) {
        return false;
    }
    uint32_t n = 0;
    while (n < SYS_BOOT_PATH_MAX - 1 && c->heap_name[n] == path[n] && path[n] != 0) {
        n++; /* Bound: a name's bytes, SYS_BOOT_PATH_MAX with its NUL */
    }
    return c->heap_name[n] == path[n];
}

int64_t space_store_holder(const char* path) {
    locked();
    int64_t space = boot_space_find(path, BOOT_STORE);
    int64_t obj = space < 0 ? -1 : object_find_space((uint32_t)space);
    if (obj < 0) {
        return -1;
    }
    for (uint32_t i = 0; i < sv_cell_count; i++) { /* Bound: the slots, each name compared */
        const struct cell* c = sv_cell(i);
        bool               live = c->state == CELL_RUNNABLE || c->state == CELL_WAITING;
        if (live && started_under(c, path) && cell_writes(c, (uint32_t)obj)) {
            return (int64_t)i;
        }
    }
    return -1;
}

void space_heap(struct cell* c, const char* path, int fork) {
    cell_set_heap(c, boot_space(c, path, BOOT_HEAP, fork));
}

void space_default_store(struct cell* c, const char* path, int fork) {
    cell_set_store(c, boot_space(c, path, BOOT_STORE, fork));
}

void space_default_store_read(struct cell* c, const char* path) {
    uint64_t id[2];
    boot_space_id(path, BOOT_STORE, id);
    cell_set_store(c, boot_space_at(c, id, "store", 0, 0, STORE_NO_OWNER, SYS_RIGHT_READ));
}

void space_table(struct cell* c, const struct cell* parent, const uint64_t table[2]) {
    int64_t owner = boot_store_find(parent->heap_name, parent->named ? parent->table : NULL);
    if (owner < 0) {
        sv_die("bug: a spawner with no store for its spawn's table to be made under");
    }
    cell_set_store(
        c, boot_space_at(c, table, "table", 0, 1, owner, SYS_RIGHT_READ | SYS_RIGHT_WRITE));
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
    uint64_t absent = room_absent(pool_huge, (uint64_t)units_huge * SYS_BLOCK_SIZE)
                    + room_absent(pool_small, (uint64_t)UNITS_SMALL * SYS_BLOCK_SIZE);
    uint64_t held = (uint64_t)units_all * SYS_BLOCK_SIZE - absent;
    if (fills.settled + fills.cleared != 0) {
        print_str(SV_STDERR, "sv: pool: ");
        print_u64(SV_STDERR, fills.settled);
        print_str(
            SV_STDERR,
            " windows changed while their cell's VM was busy with a mapping's end, and were "
            "settled after it");
        if (fills.cleared != 0) {
            print_str(SV_STDERR, "; ");
            print_u64(SV_STDERR, fills.cleared);
            print_str(
                SV_STDERR,
                " small units freed while a busy VM might map them were cleared in place");
        }
        print_str(SV_STDERR, "\n");
    }
    if (fills.dirty_most[0] + fills.dirty_most[1] != 0) {
        print_str(SV_STDERR, "sv: pool: writes not yet committed: at most ");
        print_u64(SV_STDERR, fills.dirty_most[0]);
        print_str(SV_STDERR, " huge and ");
        print_u64(SV_STDERR, fills.dirty_most[1]);
        print_str(SV_STDERR, " small units held dirty by one slot's cells at once, of ");
        print_u64(SV_STDERR, SYS_DIRTY_SHARE);
        print_str(SV_STDERR, " of each kind; ");
        print_u64(SV_STDERR, fills.discards);
        print_str(SV_STDERR, " dirty units discarded with their space's last capability");
        if (fills.watched != 0) {
            print_str(SV_STDERR, " and ");
            print_u64(SV_STDERR, fills.watched);
            print_str(SV_STDERR, " with the last but the replicator's");
        }
        print_str(SV_STDERR, "\n");
    }
    if (fills.fills != 0 || fills.evictions != 0) {
        print_str(SV_STDERR, "sv: pool: ");
        print_u64(SV_STDERR, fills.fills);
        print_str(SV_STDERR, " first accesses gave a window its block, ");
        print_u64(SV_STDERR, fills.loads);
        print_str(SV_STDERR, " blocks were loaded into a unit, ");
        print_u64(SV_STDERR, fills.evictions);
        print_str(SV_STDERR, " clean units evicted; a first access ");
        print_u64(SV_STDERR, fills.fills == 0 ? 0 : fills.fill_ns / fills.fills / 1000);
        print_str(SV_STDERR, " us under the lock on average, the longest ");
        print_u64(SV_STDERR, fills.fill_most / 1000);
        print_str(SV_STDERR, " us\n");
    }
    if (live[0] + live[1] + shadows[0] + shadows[1] + pinned[0] + pinned[1] == 0 && held == 0) {
        return;
    }
    static const char* const kind[2] = { " huge units ", " small units " };
    const uint32_t           count[2] = { units_huge, UNITS_SMALL };
    print_str(SV_STDERR, "sv: pool: ");
    print_u64(SV_STDERR, held >> 10);
    print_str(SV_STDERR, " KiB of the host's");
    for (uint32_t k = 0; k < 2; k++) {
        print_str(SV_STDERR, "; of ");
        print_u64(SV_STDERR, count[k]);
        print_str(SV_STDERR, kind[k]);
        print_u64(SV_STDERR, live[k]);
        print_str(SV_STDERR, " hold blocks, ");
        print_u64(SV_STDERR, shadows[k]);
        print_str(SV_STDERR, " are shadows, ");
        print_u64(SV_STDERR, pinned[k]);
        print_str(SV_STDERR, " old revisions pinned");
    }
    print_str(SV_STDERR, "\n");
}

/* ---- The snapshot (docs/m2.md 1, 5) ----------------------------------- */

/* A snapshot is the first GiB of a cell's RAM, what sv keeps mapped for
 * its slot (sv/cell.h, CELL_RAM_OWN), a space of its 512 blocks. A cell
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
    print_str(SV_STDERR, "sv: cell ");
    print_u64(SV_STDERR, c->index);
    print_str(SV_STDERR, ": snapshot ");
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
        print_str(SV_STDERR, ": none yet\n");
        return;
    }
    uint64_t sid[2];
    uint64_t blocks;
    uint64_t generation;
    uint64_t flags;
    store_space_info((uint32_t)space, sid, &blocks, &generation, &flags);
    if (blocks != RAM_BLOCKS) { /* grown by the replicator, the one cell that opens it by id */
        print_str(SV_STDERR, ": ");
        print_u64(SV_STDERR, blocks);
        print_str(SV_STDERR, " blocks where a snapshot has ");
        print_u64(SV_STDERR, RAM_BLOCKS);
        print_str(SV_STDERR, ", not read\n");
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
    print_str(SV_STDERR, ": ");
    print_u64(SV_STDERR, verified);
    print_str(SV_STDERR, " of the ");
    print_u64(SV_STDERR, held);
    print_str(SV_STDERR, " blocks that hold pages verify, the other ");
    print_u64(SV_STDERR, RAM_BLOCKS - held);
    print_str(SV_STDERR, " are zeros, from generation ");
    print_u64(SV_STDERR, generation);
    print_str(SV_STDERR, "\n");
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
    print_str(SV_STDERR, ": ");
    print_u64(SV_STDERR, blocks);
    print_str(SV_STDERR, " blocks where a snapshot has ");
    print_u64(SV_STDERR, RAM_BLOCKS);
    print_str(SV_STDERR, ", not taken\n");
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
        sv_die("bug: a cell's RAM with no page of its binary or its boot state");
    }
    return count;
}

void space_snapshot(struct cell* c) {
    locked();
    uint64_t start_ns = sv_now_ns();
    uint64_t id[2];
    snapshot_id(c, id);
    if (c->ram_next > RAM_BLOCKS) {
        say_snapshot(c, id);
        print_str(SV_STDERR, ": its RAM went past its first GiB, not taken\n");
        return;
    }
    int64_t space = store_space_find(id);
    /* The snapshot is written behind the pool: a unit of the space, which
     * the replicator may hold, opening it by its id, would keep the node it was
     * loaded with, show what the block held before and, at its cell's
     * next COMMIT, be written against a node the block no longer has. */
    if (space >= 0 && space_held((uint32_t)space)) {
        say_snapshot(c, id);
        print_str(SV_STDERR, ": a cell holds blocks of it, not taken\n");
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
    if (space < 0 || store_tx_begin(count) < 0) {
        say_snapshot(c, id);
        print_str(SV_STDERR, ": no room in the store, not taken\n");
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
    uint64_t generation = sv_flush();
    say_snapshot(c, id);
    print_str(SV_STDERR, ": ");
    print_u64(SV_STDERR, count - unread);
    print_str(SV_STDERR, " blocks written, the other ");
    print_u64(SV_STDERR, RAM_BLOCKS - count);
    print_str(SV_STDERR, " zeros in RAM and on the drive, at generation ");
    print_u64(SV_STDERR, generation);
    print_str(SV_STDERR, ", in ");
    print_u64(SV_STDERR, (sv_now_ns() - start_ns) / 1000000u);
    print_str(SV_STDERR, " ms\n");
}
