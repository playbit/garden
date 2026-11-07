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
#define MEMSLOT_BASE 2048u /* above the Memory window region's 1024 slots (sv/cell.c) */
#define DIRTY_WORDS  (SYS_BLOCK_SIZE / SYS_PAGE_SIZE / 64)

struct unit {                    /* one block's pages, while a window maps it or it holds dirt */
    uint32_t space;              /* the store's index; NONE when the unit is free */
    uint32_t index;              /* the block in that space */
    uint32_t maps;               /* windows onto it, over every cell */
    uint32_t dirt;               /* 1 when dirty[] has a bit */
    uint64_t dirty[DIRTY_WORDS]; /* pages written through windows since gone */
};

struct window {
    uint32_t unit;     /* NONE when free */
    uint32_t cap;      /* the slot index of the capability that mapped it */
    uint32_t writable; /* the mapping logs writes */
};

static uint8_t*      pool;
static struct unit   units[UNITS];
static struct window windows[SYS_CELLS_MAX][SYS_SPACE_WINDOWS];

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
        if (units[u].space == space && units[u].index == index) {
            return u;
        }
    }
    return NONE;
}

/* The block's pages: the unit it is loaded in, or a free unit with its
 * content read in (zero when it has no revision). NONE with *err set when
 * the pool is full or no revision verifies, the latter reported by the
 * store. */
static uint32_t unit_load(uint32_t space, uint32_t index, int64_t* err) {
    uint32_t u = unit_find(space, index);
    if (u != NONE) {
        return u;
    }
    for (u = 0; u < UNITS && units[u].space != NONE; u++) {}
    if (u == UNITS) {
        *err = SYS_E_FULL;
        return NONE;
    }
    if (store_block_read(space, index, unit_pages(u)) < 0) {
        *err = SYS_E_IO;
        return NONE;
    }
    memset(&units[u], 0, sizeof units[u]);
    units[u].space = space;
    units[u].index = index;
    return u;
}

/* Folds a window's dirty log into its unit; read-only windows have none. */
static void window_collect(struct cell* c, uint32_t w) {
    struct window* win = &windows[c->index][w];
    if (!win->writable) {
        return;
    }
    uint64_t bits[DIRTY_WORDS];
    if (vm_dirty_pages(&c->vm, window_slot(w), bits, sizeof bits) < 0) {
        sv_die("a space window's dirty log is unreadable");
    }
    struct unit* u = &units[win->unit];
    for (uint32_t i = 0; i < DIRTY_WORDS; i++) {
        u->dirty[i] |= bits[i];
        if (bits[i] != 0) {
            u->dirt = 1;
        }
    }
}

/* Unmaps window w of cell c, keeping its writes with the unit; a unit with
 * no window and no dirt is free again. */
static void window_release(struct cell* c, uint32_t w) {
    struct window* win = &windows[c->index][w];
    window_collect(c, w);
    if (vm_unmap(&c->vm, window_slot(w)) < 0) {
        sv_die("cannot unmap a space window");
    }
    struct unit* u = &units[win->unit];
    if (u->maps == 0) {
        sv_die("a window onto a unit nothing maps");
    }
    u->maps--;
    if (u->maps == 0 && !u->dirt) {
        u->space = NONE;
    }
    win->unit = NONE;
    win->cap = 0;
    win->writable = 0;
}

void space_release_cap(struct cell* c, uint32_t cap_index) {
    for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
        if (windows[c->index][w].unit != NONE && windows[c->index][w].cap == cap_index) {
            window_release(c, w);
        }
    }
}

void space_release_cell(struct cell* c) {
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
static void random_id(uint64_t id[2]) {
    uint8_t* p = (uint8_t*)id;
    uint64_t got = 0;
    for (uint32_t i = 0; i < 16 && got < 16; i++) {
        int64_t n = linux_getrandom(p + got, 16 - got);
        if (n == -LINUX_EINTR) {
            continue;
        }
        if (n <= 0) {
            sv_die("getrandom failed");
        }
        got += (uint64_t)n;
    }
    if (got != 16 || (id[0] == 0 && id[1] == 0)) {
        sv_die("getrandom did not give 16 bytes");
    }
}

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
    random_id(id);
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

int64_t space_op_open(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    uint64_t id[2] = { s->a, s->b };
    int64_t  space = store_space_find(id);
    if (space < 0) {
        return SYS_E_INVALID;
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

int64_t space_op_map(struct cell* c, const struct sys_slot* s) {
    if ((s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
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
    for (uint64_t i = 0; i < count; i++) {
        int64_t  err = 0;
        uint32_t u = unit_load(space, (uint32_t)(first + i), &err);
        if (u == NONE) {
            for (uint64_t k = 0; k < i; k++) { /* nothing of this call stays */
                window_release(c, w0 + (uint32_t)k);
            }
            return err;
        }
        uint32_t w = w0 + (uint32_t)i;
        if (vm_map(
                &c->vm,
                window_slot(w),
                window_ipa(w),
                SYS_BLOCK_SIZE,
                unit_pages(u),
                writable,
                writable)
            < 0)
        {
            sv_die("cannot map a block into a cell");
        }
        windows[c->index][w].unit = u;
        windows[c->index][w].cap = ci;
        windows[c->index][w].writable = (uint32_t)writable;
        units[u].maps++;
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

/* Pass 1: every window's log onto a unit of these spaces folded into it,
 * in every cell, so that the dirt is known before anything is written. */
static void commit_collect(
    const uint32_t* spaces, uint32_t n, uint32_t* revisions, uint32_t* new_entries) {
    *revisions = 0;
    *new_entries = 0;
    for (uint32_t k = 0; k < sv_cell_count; k++) {
        struct cell* cell = &sv_cells[k];
        for (uint32_t w = 0; w < SYS_SPACE_WINDOWS; w++) {
            const struct window* win = &windows[k][w];
            if (win->unit == NONE || !win->writable) {
                continue;
            }
            uint32_t space = units[win->unit].space;
            for (uint32_t i = 0; i < n; i++) {
                if (spaces[i] == space) {
                    window_collect(cell, w);
                    break;
                }
            }
        }
    }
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
            if (store_tx_write(unit->space, unit->index, unit_pages(u)) < 0) {
                sv_die("store: no room after the room check");
            }
            memset(unit->dirty, 0, sizeof unit->dirty);
            unit->dirt = 0;
            if (unit->maps == 0) {
                unit->space = NONE;
            }
            break;
        }
    }
}

int64_t space_op_commit(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0 || (s->flags & ~(uint32_t)SYS_COMMIT_SYNC) != 0) {
        return SYS_E_INVALID;
    }
    uint32_t spaces[SYS_TX_SPACES_MAX];
    uint32_t n;
    int64_t  r = commit_spaces(c, s, spaces, &n);
    if (r < 0) {
        return r;
    }
    uint32_t revisions;
    uint32_t new_entries;
    commit_collect(spaces, n, &revisions, &new_entries);
    if (!store_tx_room(new_entries, revisions)) {
        return SYS_E_FULL; /* the dirt stays with the units for a later commit */
    }
    commit_write(spaces, n);
    int64_t generation = store_tx_end();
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

void space_heap(struct cell* c, const char* path, int fork) {
    static const char salt[] = "garden heap";
    uint64_t          id[2];
    derived_id(salt, sizeof salt, path, NULL, 0, id);
    int64_t space = store_space_find(id);
    if (space < 0) {
        space = store_space_create(id, 1, 0);
        if (space < 0) {
            sv_die("no room in the store for a heap");
        }
    }
    if (fork) {
        uint64_t fid[2];
        random_id(fid);
        int64_t f = store_space_fork((uint32_t)space, fid);
        if (f < 0) {
            sv_die("no room in the store for a fork of the heap");
        }
        print_str(SV_STDERR, "sv: cell ");
        print_u64(SV_STDERR, c->index);
        print_str(SV_STDERR, ": heap ");
        print_id(id);
        print_str(SV_STDERR, " forked as ");
        print_id(fid);
        print_str(SV_STDERR, "\n");
        space = f;
    }
    int64_t handle = new_handle(c, (uint32_t)space);
    if (handle < 0) {
        sv_die("no room for the heap's handle");
    }
    cell_set_heap(c, handle);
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
        verified += store_block_read((uint32_t)space, i, block) == 0;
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
        if (store_tx_write((uint32_t)space, i, c->ram + (uint64_t)i * SYS_BLOCK_SIZE) < 0) {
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
