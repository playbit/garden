/* sv/space.c: see sv/space.h. Everything read from a cell is untrusted. */
#include "sv/space.h"

#include "sv/cap.h"
#include "sv/cell.h"
#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/sha256.h"
#include "sv/store.h"
#include "sv/sv.h"

#define UNITS        (SYS_BLOCK_POOL_SIZE / SYS_BLOCK_SIZE)
#define NONE         UINT32_MAX
#define MEMSLOT_BASE CELL_MEMSLOTS_MAX /* above the Memory mappings' ids (sv/cell.h) */

/* One block's pages, while a window maps it or it holds dirt. A block's
 * unit is where live windows map it; its shadow holds the committed
 * content once the two part, which the commit diffs against and snapshot
 * windows map; an old revision is a shadow its commit detached, pinned by
 * its windows (docs/snapshots.md 2). */
struct unit {
    uint32_t space;     /* the store's index; NONE when the unit is free */
    uint32_t index;     /* the block in that space */
    uint32_t maps;      /* windows onto it, over every cell */
    uint32_t writers;   /* of those, live windows of a capability with WRITE */
    uint32_t snaps;     /* of those, snapshot windows */
    uint32_t dirt;      /* 1 once a cell stored through a window, until a commit writes it */
    uint32_t snapshot;  /* 1: an old revision, never found for a mapping, never dirty,
                           freed with its last window (docs/kvr.md 2) */
    uint32_t shadow;    /* the unit holding this one's committed content, taken while it
                           was clean (docs/revisions.md 3); NONE when none */
    uint32_t shadow_of; /* for a shadow: the unit it shadows, never found for a mapping,
                           never written; NONE for every other unit */
};

struct window {
    uint32_t unit;     /* NONE when free */
    uint32_t cap;      /* the slot index of the capability that mapped it */
    uint32_t writable; /* the capability has WRITE: a store opens the window */
    uint32_t open;     /* 1 while the memslot is writable: a store came, no commit since */
    uint32_t snapshot; /* 1: a snapshot window, read-only whatever the rights, onto the
                          block's committed content (docs/snapshots.md 2) */
};

static uint8_t*              pool;
static struct unit           units[UNITS];
static struct store_manifest manifests[UNITS]; /* each unit's revision, by the page */
static struct store_manifest ram_manifest;     /* the RAM snapshot's blocks, in turn */
static struct window         windows[SYS_CELLS_MAX][SYS_SPACE_WINDOWS];

/* Every entry here runs under sv's lock (docs/m3.md 1): the units and the
 * windows are every cell's. */
static void locked(void) {
    if (!sv_locked()) {
        sv_die("bug: space state touched without the lock");
    }
}

static uint8_t* unit_pages(uint32_t u) {
    return pool + (uint64_t)u * SYS_BLOCK_SIZE;
}

static uint64_t window_ipa(uint32_t w) {
    return SYS_SPACE_WINDOW_IPA + (uint64_t)w * SYS_BLOCK_SIZE;
}

static uint32_t window_slot(uint32_t w) {
    return MEMSLOT_BASE + w;
}

void space_init(void) {
    /* One block more than the pool, so that it can start on a block boundary:
     * a window is one memslot of one block, and the host can then back it
     * with a block mapping of its own. */
    int64_t p = linux_mmap(
        SYS_BLOCK_POOL_SIZE + SYS_BLOCK_SIZE,
        LINUX_PROT_READ | LINUX_PROT_WRITE,
        LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS,
        -1);
    if (p < 0) {
        sv_die("cannot map the block pool");
    }
    pool = (uint8_t*)(uintptr_t)(((uint64_t)p + SYS_BLOCK_SIZE - 1) & ~(SYS_BLOCK_SIZE - 1));
    for (uint32_t u = 0; u < UNITS; u++) {
        units[u].space = NONE;
        units[u].shadow = NONE;
        units[u].shadow_of = NONE;
    }
    for (uint32_t k = 0; k < SYS_CELLS_MAX; k++) {
        for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
            windows[k][w].unit = NONE;
        }
    }
}

/* ---- Units ------------------------------------------------------------ */

static uint32_t unit_find(uint32_t space, uint32_t index) {
    for (uint32_t u = 0; u < UNITS; u++) {
        if (units[u].space == space && units[u].index == index && !units[u].snapshot
            && units[u].shadow_of == NONE)
        {
            return u;
        }
    }
    return NONE;
}

/* A free unit, or NONE. */
static uint32_t unit_free(void) {
    uint32_t u;
    for (u = 0; u < UNITS && units[u].space != NONE; u++) {}
    return u == UNITS ? NONE : u;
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
    if (units[s].maps == 0) {
        units[s].space = NONE;
    } else {
        units[s].snapshot = 1;
    }
}

/* A unit for a mapping: a free one, or a shadow's that no window maps,
 * since such a shadow is disposable (the block it shadows is hashed at
 * its commit instead) and a mapping is not: the pool holds as many
 * mappings as it did before shadows. NONE when every unit is mapped or
 * dirty. */
static uint32_t unit_take(void) {
    uint32_t u = unit_free();
    if (u != NONE) {
        return u;
    }
    for (u = 0; u < UNITS; u++) {
        if (units[u].shadow_of != NONE && units[u].maps == 0) {
            unit_detach(units[u].shadow_of);
            if (units[u].space != NONE) {
                sv_die("bug: an evicted shadow still in use");
            }
            return u;
        }
    }
    return NONE;
}

/* The shadow of unit u (docs/revisions.md 3, docs/snapshots.md 2): a unit
 * with u's pages copied in, the committed content, taken while u is
 * clean; the commit that writes u diffs against it, and snapshot windows
 * map it. From a free unit, or with take from one a mapping may have. 0,
 * or SYS_E_FULL. */
static int64_t unit_shadow(uint32_t u, int take) {
    if (units[u].dirt || units[u].shadow != NONE) {
        sv_die("bug: a shadow of a dirty or shadowed unit");
    }
    uint32_t s = take ? unit_take() : unit_free();
    if (s == NONE) {
        return SYS_E_FULL;
    }
    memcpy(unit_pages(s), unit_pages(u), SYS_BLOCK_SIZE);
    memset(&units[s], 0, sizeof units[s]);
    units[s].space = units[u].space;
    units[s].index = units[u].index;
    units[s].shadow = NONE;
    units[s].shadow_of = u;
    units[u].shadow = s;
    return 0;
}

/* The shadow of a dirty unit that got none at its first store, the pool
 * being full then: its committed revision read from the drive into a
 * unit, which is what its manifest describes. 0, SYS_E_FULL or SYS_E_IO. */
static int64_t unit_shadow_read(uint32_t u) {
    if (!units[u].dirt || units[u].shadow != NONE) {
        sv_die("bug: a shadow read for a clean or shadowed unit");
    }
    uint32_t s = unit_take();
    if (s == NONE) {
        return SYS_E_FULL;
    }
    if (store_block_read(units[u].space, units[u].index, unit_pages(s), &manifests[s]) < 0) {
        return SYS_E_IO; /* s stays free */
    }
    memset(&units[s], 0, sizeof units[s]);
    units[s].space = units[u].space;
    units[s].index = units[u].index;
    units[s].shadow = NONE;
    units[s].shadow_of = u;
    units[u].shadow = s;
    return 0;
}

/* The block's pages: the unit it is loaded in, or a unit taken with its
 * content read in (zero when it has no revision). NONE with *err set when
 * the pool is full or no revision verifies, the latter reported by the
 * store. */
static uint32_t unit_load(uint32_t space, uint32_t index, int64_t* err) {
    uint32_t u = unit_find(space, index);
    if (u != NONE) {
        return u;
    }
    u = unit_take();
    if (u == NONE) {
        *err = SYS_E_FULL;
        return NONE;
    }
    if (store_block_read(space, index, unit_pages(u), &manifests[u]) < 0) {
        *err = SYS_E_IO;
        return NONE;
    }
    memset(&units[u], 0, sizeof units[u]);
    units[u].space = space;
    units[u].index = index;
    units[u].shadow = NONE;
    units[u].shadow_of = NONE;
    return u;
}

/* The unit a snapshot window of the block maps (docs/snapshots.md 2): the
 * block's unit itself while it is clean with no writable window and no
 * shadow, since nothing can change it before a writable map, which
 * splits; else its shadow, the committed content, taken now when it has
 * none. A unit never carries both a shadow and snapshot windows, which
 * is what the split requires. NONE with *err as unit_load. */
static uint32_t unit_committed(uint32_t space, uint32_t index, int64_t* err) {
    uint32_t u = unit_load(space, index, err);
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
    for (uint32_t k = 0; k < sv_cell_count; k++) {
        for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
            struct window* win = &windows[k][w];
            if (win->unit != u || !win->snapshot) {
                continue;
            }
            struct cell* c = &sv_cells[k];
            if (vm_unmap(&c->vm, window_slot(w)) < 0
                || vm_map(&c->vm, window_slot(w), window_ipa(w), SYS_BLOCK_SIZE, unit_pages(s), 0)
                       < 0)
            {
                sv_die("cannot move a snapshot window onto the shadow");
            }
            win->unit = s;
            units[u].maps--;
            units[u].snaps--;
            units[s].maps++;
            units[s].snaps++;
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
 * windows sharing it, and u is free; the shadow too when nothing maps it. */
static void unit_idle(uint32_t u) {
    if (units[u].maps != 0 || units[u].dirt || units[u].shadow_of != NONE) {
        sv_die("bug: an idle unit that is mapped, dirty or a shadow");
    }
    uint32_t s = units[u].shadow;
    if (s != NONE) {
        if (units[s].shadow_of != u || units[s].snapshot) {
            sv_die("bug: a shadow of another unit, or pinned");
        }
        memcpy(&manifests[s], &manifests[u], sizeof manifests[s]);
        units[s].shadow_of = NONE;
        units[u].shadow = NONE;
        if (units[s].maps == 0) {
            units[s].space = NONE;
        }
    }
    units[u].space = NONE;
}

/* Window w of cell c as a memslot, read-only or writable, made anew: the
 * host does not change a slot's read-only flag in place (sv/kvm_abi.h). */
static void window_remap(struct cell* c, uint32_t w, int writable) {
    uint8_t* pages = unit_pages(windows[c->index][w].unit);
    if (vm_unmap(&c->vm, window_slot(w)) < 0
        || vm_map(&c->vm, window_slot(w), window_ipa(w), SYS_BLOCK_SIZE, pages, writable) < 0)
    {
        sv_die("cannot remap a space window");
    }
}

/* Unmaps window w of cell c, keeping its writes with the unit; a unit with
 * no window and no dirt is free again. */
static void window_release(struct cell* c, uint32_t w) {
    struct window* win = &windows[c->index][w];
    if (vm_unmap(&c->vm, window_slot(w)) < 0) {
        sv_die("cannot unmap a space window");
    }
    struct unit* u = &units[win->unit];
    if (u->maps == 0) {
        sv_die("a window onto a unit nothing maps");
    }
    u->maps--;
    if (win->snapshot) {
        u->snaps--;
    } else if (win->writable) {
        u->writers--;
    }
    if (u->maps == 0 && !u->dirt && u->shadow_of == NONE) {
        unit_idle(win->unit); /* a shadow stays with its block until the commit */
    }
    win->unit = NONE;
    win->cap = 0;
    win->writable = 0;
    win->open = 0;
    win->snapshot = 0;
}

void space_release_cap(struct cell* c, uint32_t cap_index) {
    locked();
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
        if (windows[c->index][w].unit != NONE && windows[c->index][w].cap == cap_index) {
            window_release(c, w);
        }
    }
}

void space_release_cell(struct cell* c) {
    locked();
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
        if (windows[c->index][w].unit != NONE) {
            window_release(c, w);
        }
    }
}

/* ---- Handles and ids -------------------------------------------------- */

/* A handle with READ and WRITE to a space, through the one object for it. */
static int64_t new_handle(struct cell* c, uint32_t space) {
    int64_t obj = object_find_space(space);
    if (obj < 0) {
        obj = object_create_space(space);
    }
    if (obj < 0) {
        return obj;
    }
    return cap_alloc(&c->caps, (uint32_t)obj, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
}

/* 16 random bytes from the kernel, which the entropy device seeded at boot
 * (docs/measurements.md, M2 step 1). */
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

int64_t space_op_create(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->d | s->e | s->f) != 0 || s->a == 0 || s->a > SYS_SPACE_BLOCKS_MAX
        || (s->b & ~(uint64_t)SYS_SPACE_SYNCED) != 0)
    {
        return SYS_E_INVALID;
    }
    if (!cell_in_ram(s->c, 2 * sizeof(uint64_t))) {
        return SYS_E_BOUNDS;
    }
    if (cap_free_count(&c->caps) == 0 || objects_free_count() == 0) {
        return SYS_E_FULL; /* before the store has an entry nobody holds */
    }
    uint64_t id[2];
    store_random_id(id);
    int64_t space = store_space_create(id, s->a, s->b);
    if (space < 0) {
        return space;
    }
    int64_t h = new_handle(c, (uint32_t)space);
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
    uint32_t k = sv_replicator_cell->index;
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
        struct window* win = &windows[k][w];
        if (win->unit != NONE && win->writable && units[win->unit].space == space) {
            return 1;
        }
    }
    return 0;
}

/* Whether a live cell other than c holds a capability to the space, or
 * one waits in a queued message, which its receiver will hold
 * (docs/mailbox.md 2: in transit counts as held). */
static int held_by_other(const struct cell* c, uint32_t space) {
    int64_t obj = object_find_space(space);
    if (obj < 0) {
        return 0;
    }
    if (object_in_transit((uint32_t)obj)) {
        return 1;
    }
    for (uint32_t k = 0; k < sv_cell_count; k++) {
        const struct cell* o = &sv_cells[k];
        if (o == c || o->state == CELL_FREE || o->state == CELL_DONE) {
            continue;
        }
        for (uint32_t i = 1; i < SYS_CAP_SLOTS; i++) { /* Bound: the table */
            if (o->caps.slots[i].generation != 0 && o->caps.slots[i].object == (uint32_t)obj) {
                return 1;
            }
        }
    }
    return 0;
}

int64_t space_op_open(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    uint64_t id[2] = { s->a, s->b };
    int64_t  space = store_space_find(id);
    if (space < 0) {
        return SYS_E_INVALID;
    }
    if (c != sv_replicator_cell && replicator_writes((uint32_t)space)) {
        return SYS_E_BUSY; /* the replicator writes it: no capability meanwhile (docs/kvr.md 2) */
    }
    return new_handle(c, (uint32_t)space);
}

/* Does the capability in slot cap_index map any of blocks [first, first + count)? */
static int cap_maps_any(
    struct cell* c, uint32_t cap_index, uint32_t space, uint64_t first, uint64_t count) {
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
        const struct window* win = &windows[c->index][w];
        if (win->unit == NONE || win->cap != cap_index) {
            continue;
        }
        const struct unit* u = &units[win->unit];
        if (u->space == space && u->index >= first && u->index < first + count) {
            return 1;
        }
    }
    return 0;
}

/* The first window of the first free run of count windows, or NONE. */
static uint32_t windows_run(struct cell* c, uint64_t count) {
    uint64_t run = 0;
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
        run = windows[c->index][w].unit == NONE ? run + 1 : 0;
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
    uint32_t space, uint32_t index, int writable, int snapshot, int64_t* err) {
    uint32_t u = snapshot ? unit_committed(space, index, err) : unit_load(space, index, err);
    if (u != NONE && writable && !snapshot && units[u].snaps != 0) {
        *err = unit_split(u);
        if (*err < 0) {
            return NONE;
        }
    }
    return u;
}

/* Window w of cell c onto unit u, read-only whatever the rights: the first
 * store opens it (docs/m2.md 3). The unit's counts with it. */
static void window_set(
    struct cell* c, uint32_t w, uint32_t u, uint32_t ci, int writable, int snapshot) {
    if (vm_map(&c->vm, window_slot(w), window_ipa(w), SYS_BLOCK_SIZE, unit_pages(u), 0) < 0) {
        sv_die("cannot map a block into a cell");
    }
    windows[c->index][w].unit = u;
    windows[c->index][w].cap = ci;
    windows[c->index][w].writable = (uint32_t)(writable && !snapshot);
    windows[c->index][w].open = 0;
    windows[c->index][w].snapshot = (uint32_t)snapshot;
    units[u].maps++;
    if (snapshot) {
        units[u].snaps++;
    } else if (writable) {
        units[u].writers++;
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
    if (!cell_in_ram(s->d, sizeof(struct sys_space_info))) {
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
    for (uint64_t i = 0; i < count; i++) {
        int64_t  err = 0;
        uint32_t u = unit_for_window(space, (uint32_t)(first + i), writable, snapshot, &err);
        if (u == NONE) {
            for (uint64_t k = 0; k < i; k++) { /* nothing of this call stays */
                window_release(c, w0 + (uint32_t)k);
            }
            return err;
        }
        window_set(c, w0 + (uint32_t)i, u, ci, writable, snapshot);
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

/* The spaces a COMMIT names, each once: their count in *n, or an error. */
static int64_t commit_spaces(
    struct cell* c, const struct sys_slot* s, uint32_t* spaces, uint32_t* n) {
    uint64_t count = s->b;
    if (count == 0 || count > SYS_TX_SPACES_MAX) {
        return SYS_E_INVALID;
    }
    if (!cell_in_ram(s->a, count * sizeof(int64_t))) {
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

/* Window w of cell c after a store to it: its block dirty, its memslot
 * writable. -1 when the window is not one the cell may write. */
static int64_t window_open(struct cell* c, uint32_t w) {
    struct window* win = &windows[c->index][w];
    if (win->unit == NONE || !win->writable) {
        return -1;
    }
    if (win->open) {
        return 0; /* the other window of a store across a window boundary */
    }
    uint32_t u = win->unit;
    if (units[u].snaps != 0) {
        sv_die("bug: a store under snapshot windows"); /* the writable map split them off */
    }
    if (!units[u].dirt && units[u].shadow == NONE) {
        (void)unit_shadow(u, 0); /* before the store lands: the block as committed; none
                                    when the pool is full, and the commit hashes */
    }
    units[u].dirt = 1;
    window_remap(c, w, 1);
    win->open = 1;
    return 0;
}

/* ---- A decoded access, completed (docs/m2.md 3, docs/m3.md 4) ---------- */

/* 1 when sv completes a decoded access of len bytes at ipa as one load or
 * one store: a byte, or 2, 4 or 8 bytes at an address aligned to as many,
 * which is what a core does as one (Arm ARM B2.2.1, "Requirements for
 * single-copy atomicity"). Cells on other cores have the block open and
 * run while sv completes the access, so in parts a load could return half
 * of a word that another cell stores at that moment, and a store could be
 * loaded half done. An access that starts at ipa then lies in one window,
 * and a window's IPA and its unit's pages are both aligned to a block, so
 * its address in the pool is aligned as the IPA is. Any other access is
 * unaligned (one in two windows always is), and the architecture makes no
 * one access of it either: no cell can rely on it being whole on its own
 * core, and sv completes it a byte at a time.
 *
 * Open (docs/m3.md 4), and as it was before sv completed anything as one:
 * across a window boundary ipa is not always the access's first byte.
 * When only the second window faults, the host reports that window's
 * first byte with the whole register, which sv cannot tell from an
 * aligned access there; and sv takes the next window in IPA for the next
 * in the cell's addresses, which a cell that maps in pieces need not
 * have. Such an access is completed at the wrong bytes of the cell's own
 * windows, or ends the cell when the next window in IPA is none it maps
 * or may write. */
static int access_whole(uint64_t ipa, uint32_t len) {
    return (len == 1 || len == 2 || len == 4 || len == 8) && ipa % len == 0;
}

/* The pool's byte that cell c's window shows at ipa: an IPA in a window
 * with a unit, which the caller checked. */
static uint8_t* window_at(struct cell* c, uint64_t ipa) {
    uint64_t off = ipa - SYS_SPACE_WINDOW_IPA;
    return unit_pages(windows[c->index][off / SYS_BLOCK_SIZE].unit) + off % SYS_BLOCK_SIZE;
}

/* The pool's bytes as words of a cell's program, which stores to them as
 * whatever type it likes: these alias every type, as a byte does. */
typedef uint16_t __attribute__((may_alias)) word16;
typedef uint32_t __attribute__((may_alias)) word32;
typedef uint64_t __attribute__((may_alias)) word64;

/* One store of data's len bytes, in memory order, to p: len is 1, 2, 4 or
 * 8 and p is aligned to it (access_whole). Sequentially consistent, which
 * is a store-release here: the exit does not say whether the cell's
 * instruction was one, and an atomic store in a cell's program is, which
 * the host decodes as it does a plain store. */
static void store_whole(uint8_t* p, const uint8_t* data, uint32_t len) {
    if ((uintptr_t)p % len != 0) {
        sv_die("bug: a whole store to an unaligned address");
    }
    uint16_t v2;
    uint32_t v4;
    uint64_t v8;
    switch (len) {
        case 1: __atomic_store_n(p, data[0], __ATOMIC_SEQ_CST); break;
        case 2:
            memcpy(&v2, data, sizeof v2);
            __atomic_store_n((word16*)(void*)p, v2, __ATOMIC_SEQ_CST);
            break;
        case 4:
            memcpy(&v4, data, sizeof v4);
            __atomic_store_n((word32*)(void*)p, v4, __ATOMIC_SEQ_CST);
            break;
        case 8:
            memcpy(&v8, data, sizeof v8);
            __atomic_store_n((word64*)(void*)p, v8, __ATOMIC_SEQ_CST);
            break;
        default: sv_die("bug: a whole store of no register's width");
    }
}

/* One load of len bytes from p into data, in memory order, with len and p
 * as store_whole has them. Sequentially consistent, a load-acquire, for
 * the same reason: the cell runtime's load of a heap header word is one
 * (cell/heap.c), and the host decodes it as it does a plain load. */
static void load_whole(const uint8_t* p, uint8_t* data, uint32_t len) {
    if ((uintptr_t)p % len != 0) {
        sv_die("bug: a whole load from an unaligned address");
    }
    uint16_t v2;
    uint32_t v4;
    uint64_t v8;
    switch (len) {
        case 1: data[0] = __atomic_load_n(p, __ATOMIC_SEQ_CST); break;
        case 2:
            v2 = __atomic_load_n((const word16*)(const void*)p, __ATOMIC_SEQ_CST);
            memcpy(data, &v2, sizeof v2);
            break;
        case 4:
            v4 = __atomic_load_n((const word32*)(const void*)p, __ATOMIC_SEQ_CST);
            memcpy(data, &v4, sizeof v4);
            break;
        case 8:
            v8 = __atomic_load_n((const word64*)(const void*)p, __ATOMIC_SEQ_CST);
            memcpy(data, &v8, sizeof v8);
            break;
        default: sv_die("bug: a whole load of no register's width");
    }
}

int64_t space_store(struct cell* c, uint64_t ipa, const uint8_t* data, uint32_t len) {
    locked();
    if (len > 8) {
        sv_die("a decoded store wider than a register");
    }
    uint64_t last = len == 0 ? ipa : ipa + len - 1;
    if (ipa < SYS_SPACE_WINDOW_IPA
        || last - SYS_SPACE_WINDOW_IPA >= (uint64_t)SYS_SPACE_WINDOWS * SYS_BLOCK_SIZE)
    {
        return -1;
    }
    uint32_t w0 = (uint32_t)((ipa - SYS_SPACE_WINDOW_IPA) / SYS_BLOCK_SIZE);
    uint32_t w1 = (uint32_t)((last - SYS_SPACE_WINDOW_IPA) / SYS_BLOCK_SIZE);
    for (uint32_t w = w0; w <= w1; w++) { /* one window, two for a store across a boundary */
        if (window_open(c, w) < 0) {
            return -1;
        }
    }
    if (access_whole(ipa, len)) {
        store_whole(window_at(c, ipa), data, len);
        return 0;
    }
    for (uint32_t i = 0; i < len; i++) { /* a byte at a time: see access_whole */
        *window_at(c, ipa + i) = data[i];
    }
    return 0;
}

int64_t space_load(struct cell* c, uint64_t ipa, uint8_t* data, uint32_t len) {
    locked();
    if (len > 8) {
        sv_die("a decoded load wider than a register");
    }
    uint64_t last = len == 0 ? ipa : ipa + len - 1;
    if (ipa < SYS_SPACE_WINDOW_IPA
        || last - SYS_SPACE_WINDOW_IPA >= (uint64_t)SYS_SPACE_WINDOWS * SYS_BLOCK_SIZE)
    {
        return -1;
    }
    uint32_t w0 = (uint32_t)((ipa - SYS_SPACE_WINDOW_IPA) / SYS_BLOCK_SIZE);
    uint32_t w1 = (uint32_t)((last - SYS_SPACE_WINDOW_IPA) / SYS_BLOCK_SIZE);
    for (uint32_t w = w0; w <= w1; w++) { /* one window, two for a load across a boundary */
        if (windows[c->index][w].unit == NONE) {
            return -1;
        }
    }
    if (access_whole(ipa, len)) {
        load_whole(window_at(c, ipa), data, len);
        return 0;
    }
    for (uint32_t i = 0; i < len; i++) { /* a byte at a time: see access_whole */
        data[i] = *window_at(c, ipa + i);
    }
    return 0;
}

/* Every open window onto these spaces closes, in every cell, before the
 * blocks are hashed: a cell storing to one on another core then faults
 * into the lock and waits for the commit (docs/m3.md 4), so a revision's
 * bytes are the block's at the close, and the next store is an exit
 * again. The gap between the window's old memslot and its new one is
 * what space_load serves. */
static void commit_close(const uint32_t* spaces, uint32_t n) {
    for (uint32_t k = 0; k < sv_cell_count; k++) {
        for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
            struct window* win = &windows[k][w];
            if (win->unit == NONE || !win->open) {
                continue;
            }
            uint32_t space = units[win->unit].space;
            for (uint32_t i = 0; i < n; i++) {
                if (spaces[i] == space) {
                    window_remap(&sv_cells[k], w, 0);
                    win->open = 0;
                    break;
                }
            }
        }
    }
}

/* ---- COMMIT ------------------------------------------------------------- */

/* Pass 1: the dirty units of these spaces: the revisions the transaction
 * writes, and how many of them are a block's first. */
static void commit_count(
    const uint32_t* spaces, uint32_t n, uint32_t* revisions, uint32_t* new_entries) {
    *revisions = 0;
    *new_entries = 0;
    for (uint32_t u = 0; u < UNITS; u++) {
        if (units[u].space == NONE || !units[u].dirt) {
            continue;
        }
        for (uint32_t i = 0; i < n; i++) {
            if (spaces[i] == units[u].space) {
                (*revisions)++;
                *new_entries += !store_block_has(units[u].space, units[u].index);
                break;
            }
        }
    }
}

/* Pass 2: a revision for every dirty unit of these spaces; the room was
 * checked, so a refusal here is a bug. A unit nothing maps is free after. */
static void commit_write(const uint32_t* spaces, uint32_t n) {
    for (uint32_t u = 0; u < UNITS; u++) {
        struct unit* unit = &units[u];
        if (unit->space == NONE || !unit->dirt) {
            continue;
        }
        for (uint32_t i = 0; i < n; i++) {
            if (spaces[i] != unit->space) {
                continue;
            }
            uint32_t s = unit->shadow;
            if (store_tx_write(
                    unit->space,
                    unit->index,
                    unit_pages(u),
                    &manifests[u],
                    s == NONE ? NULL : unit_pages(s))
                < 0)
            {
                sv_die("store: no room after the room check");
            }
            unit_detach(u); /* the shadow freed, or pinned as the old revision */
            unit->dirt = 0;
            if (unit->maps == 0) {
                unit->space = NONE;
            }
            break;
        }
    }
}

/* Every handle with a snapshot window onto one of these spaces hears that
 * the space committed (docs/kvr.md 2): one REVISION per such handle per
 * cell, naming it, so that a cell holding a watch and a session on one
 * space hears for each, and keys what it does by the handle. */
static void revision_notify(const uint32_t* spaces, uint32_t n, uint64_t generation) {
    _Static_assert(SYS_CAP_SLOTS % 64 == 0, "a bit per capability slot, in whole words");
    for (uint32_t k = 0; k < sv_cell_count; k++) {
        struct cell* c = &sv_cells[k];
        uint64_t     told[SYS_CAP_SLOTS / 64] = { 0 }; /* a bit per capability: told once */
        for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
            struct window* win = &windows[k][w];
            if (win->unit == NONE || !win->snapshot) {
                continue;
            }
            uint32_t ci = win->cap;
            if ((told[ci / 64] & (SYS_U64(1) << (ci % 64))) != 0) {
                continue;
            }
            for (uint32_t i = 0; i < n; i++) {
                if (spaces[i] == units[win->unit].space) {
                    told[ci / 64] |= SYS_U64(1) << (ci % 64);
                    cell_revision(
                        c, (uint64_t)cap_handle(&c->caps, &c->caps.slots[ci]), generation);
                    break;
                }
            }
        }
    }
}

int64_t space_op_commit(struct cell* c, const struct sys_slot* s) {
    locked();
    if ((s->c | s->d | s->e | s->f) != 0 || (s->flags & ~(uint32_t)SYS_COMMIT_SYNC) != 0) {
        return SYS_E_INVALID;
    }
    uint32_t spaces[SYS_TX_SPACES_MAX];
    uint32_t n;
    int64_t  r = commit_spaces(c, s, spaces, &n);
    if (r < 0) {
        return r;
    }
    commit_close(spaces, n); /* first: nothing writes the blocks from here on */
    uint32_t revisions;
    uint32_t new_entries;
    commit_count(spaces, n, &revisions, &new_entries);
    if (!store_tx_room(new_entries, revisions)) {
        return SYS_E_FULL; /* the dirt stays with the units; the next store opens again */
    }
    commit_write(spaces, n);
    int64_t generation = store_tx_end();
    revision_notify(spaces, n, (uint64_t)generation);
    if ((s->flags & SYS_COMMIT_SYNC) != 0) {
        generation = (int64_t)sv_flush(); /* on the drive before the doorbell returns */
    } else if (revisions != 0) {
        sv_flush_later(c); /* written; the flush and the event follow */
    }
    return generation;
}

/* ---- The heap --------------------------------------------------------- */

/* An id the next boot derives again: the first 16 bytes of the SHA-256 of
 * salt (with its NUL), the image path and extra_size bytes of extra.
 * Guessable, which is M2's open-by-id authority and nothing more
 * (docs/m2.md 1). */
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
        sv_die("an image path too long for a derived id");
    }
    if (extra_size != 0) {
        memcpy(in + n, extra, extra_size);
        n += extra_size;
    }
    uint8_t h[SHA256_SIZE];
    sha256(in, n, h);
    memcpy(id, h, 2 * sizeof(uint64_t));
}

/* The id of the heap (store 0) or the default store (1) of the image at
 * path: the one derivation every boot and every check share. */
static void boot_space_id(const char* path, int store, uint64_t id[2]) {
    static const char heap_salt[] = "garden heap";
    static const char store_salt[] = "garden store";
    if (store) {
        derived_id(store_salt, sizeof store_salt, path, NULL, 0, id);
    } else {
        derived_id(heap_salt, sizeof heap_salt, path, NULL, 0, id);
    }
}

/* The store's index of that space, or -1 when the store has none yet. */
static int64_t boot_space_find(const char* path, int store) {
    locked();
    uint64_t id[2];
    boot_space_id(path, store, id);
    return store_space_find(id);
}

/* A space a cell gets at spawn under the image's name: the heap (store 0)
 * or the default store (1), its id derived from the path, created with
 * one block when the store does not have it; with fork, a copy-on-write
 * fork under a new id, printed. The handle, READ and WRITE. */
static int64_t boot_space(struct cell* c, const char* path, int store, int fork) {
    locked();
    const char* what = store ? "store" : "heap";
    uint64_t    id[2];
    boot_space_id(path, store, id);
    int64_t space = store_space_find(id);
    if (space < 0) {
        space = store_space_create(id, 1, 0);
        if (space < 0) {
            sv_die("no room in the store for a cell's heap or default store");
        }
    }
    if (fork) {
        uint64_t fid[2];
        store_random_id(fid);
        int64_t f = store_space_fork((uint32_t)space, fid);
        if (f < 0) {
            sv_die("no room in the store for a fork of a cell's heap or default store");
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
    int64_t handle = new_handle(c, (uint32_t)space);
    if (handle < 0) {
        sv_die("no room for the handle of a cell's heap or default store");
    }
    return handle;
}

/* The objects the heap and the default store of the image at path still
 * need: a space not in the store yet, or one without an object, as under
 * fork= where only the forks have objects (docs/mailbox.md 6). */
uint32_t space_boot_objects(const char* path) {
    locked();
    uint32_t n = 0;
    for (int store = 0; store < 2; store++) { /* the heap, then the default store */
        int64_t space = boot_space_find(path, store);
        if (space < 0 || object_find_space((uint32_t)space) < 0) {
            n++;
        }
    }
    return n;
}

uint32_t space_boot_spaces(const char* path) {
    locked();
    uint32_t n = 0;
    for (int store = 0; store < 2; store++) { /* the heap, then the default store */
        if (boot_space_find(path, store) < 0) {
            n++;
        }
    }
    return n;
}

/* sv_cell_start's check: the replicator writes the heap or the default
 * store of the image at path (docs/kvr.md 2). */
int space_boot_busy(const char* path) {
    locked();
    int64_t heap = boot_space_find(path, 0);
    int64_t store = boot_space_find(path, 1);
    return (heap >= 0 && replicator_writes((uint32_t)heap))
        || (store >= 0 && replicator_writes((uint32_t)store));
}

void space_heap(struct cell* c, const char* path, int fork) {
    cell_set_heap(c, boot_space(c, path, 0, fork));
}

void space_default_store(struct cell* c, const char* path, int fork) {
    cell_set_store(c, boot_space(c, path, 1, fork));
}

void space_report(void) {
    locked();
    uint32_t live = 0;
    uint32_t shadows = 0;
    uint32_t pinned = 0;
    for (uint32_t u = 0; u < UNITS; u++) {
        if (units[u].space == NONE) {
            continue;
        }
        if (units[u].shadow_of != NONE) {
            shadows++;
        } else if (units[u].snapshot) {
            pinned++;
        } else {
            live++;
        }
    }
    if (live + shadows + pinned == 0) {
        return;
    }
    print_str(SV_STDERR, "sv: pool: ");
    print_u64(SV_STDERR, live);
    print_str(SV_STDERR, " units hold blocks, ");
    print_u64(SV_STDERR, shadows);
    print_str(SV_STDERR, " are shadows, ");
    print_u64(SV_STDERR, pinned);
    print_str(SV_STDERR, " old revisions pinned, of ");
    print_u64(SV_STDERR, UNITS);
    print_str(SV_STDERR, "\n");
}

/* ---- The snapshot (docs/m2.md 1, 5) ----------------------------------- */

#define RAM_BLOCKS (SYS_CELL_RAM_SIZE / SYS_BLOCK_SIZE)

/* The id of the space a cell's RAM is: from the image path and the cell's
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
    if (blocks != RAM_BLOCKS) {
        sv_die("a snapshot space of the wrong size");
    }
    uint32_t verified = 0;
    for (uint32_t i = 0; i < RAM_BLOCKS; i++) { /* failures are reported by the store */
        verified += store_block_read((uint32_t)space, i, block, &ram_manifest) == 0;
    }
    print_str(SV_STDERR, ": ");
    print_u64(SV_STDERR, verified);
    print_str(SV_STDERR, " of ");
    print_u64(SV_STDERR, RAM_BLOCKS);
    print_str(SV_STDERR, " blocks verify, from generation ");
    print_u64(SV_STDERR, generation);
    print_str(SV_STDERR, "\n");
}

void space_snapshot(struct cell* c) {
    locked();
    uint64_t start_ns = sv_now_ns();
    uint64_t id[2];
    snapshot_id(c, id);
    int64_t space = store_space_find(id);
    if (space < 0) {
        space = store_space_create(id, RAM_BLOCKS, 0);
    }
    uint32_t new_entries = 0;
    if (space >= 0) {
        for (uint32_t i = 0; i < RAM_BLOCKS; i++) {
            new_entries += !store_block_has((uint32_t)space, i);
        }
    }
    if (space < 0 || !store_tx_room(new_entries, RAM_BLOCKS)) {
        say_snapshot(c, id);
        print_str(SV_STDERR, ": no room in the store, not taken\n");
        return;
    }
    /* Every block, through the transaction a COMMIT takes: the pages are
     * the cell's RAM, the host's view of it. */
    for (uint32_t i = 0; i < RAM_BLOCKS; i++) {
        if (store_tx_write((uint32_t)space, i, c->ram + (uint64_t)i * SYS_BLOCK_SIZE, NULL, NULL)
            < 0)
        {
            sv_die("store: no room after the room check");
        }
    }
    (void)store_tx_end();
    uint64_t generation = sv_flush();
    say_snapshot(c, id);
    print_str(SV_STDERR, ": ");
    print_u64(SV_STDERR, RAM_BLOCKS);
    print_str(SV_STDERR, " blocks on the drive at generation ");
    print_u64(SV_STDERR, generation);
    print_str(SV_STDERR, ", in ");
    print_u64(SV_STDERR, (sv_now_ns() - start_ns) / 1000000u);
    print_str(SV_STDERR, " ms\n");
}
