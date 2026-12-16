/* bedrock/inspect.c: the inspector's records (docs/m6.md 6). The Instance's holder
 * of READ asks about the cells, one cell's capabilities or the store's
 * spaces, and gets fixed records that name Bedrock's objects by index, so that
 * two capabilities to one object can be seen to be one, and the two ends
 * of a Channel to belong together, in any tables: a relation between
 * cells is the asker's to join, and no record here walks the cells for
 * it. Nothing here is a host pointer. */
#include "bedrock/inspect.h"

#include "cell/sys.h"
#include "bedrock/cap.h"
#include "bedrock/cell.h"
#include "bedrock/display.h"
#include "bedrock/mem.h"
#include "bedrock/store.h"
#include "bedrock/bedrock.h"

static uint32_t state_of(const struct cell* c) {
    if (c->paused && (c->state == CELL_RUNNABLE || c->state == CELL_WAITING)) {
        return SYS_CELL_STATE_PAUSED; /* running or in WAIT (cell/sys.h, CELL_PAUSE) */
    }
    switch (c->state) {
        case CELL_RUNNABLE: return SYS_CELL_STATE_RUNNABLE;
        case CELL_WAITING:  return SYS_CELL_STATE_WAITING;
        case CELL_DONE:     return SYS_CELL_STATE_DONE;
        case CELL_FREE:     return SYS_CELL_STATE_FREE;
    }
    bedrock_die("bug: a cell in no state");
}

/* Whether cell k holds the Instance with WRITE: changes what runs. Its
 * count, kept as its slots enter and leave (bedrock/mailbox.c, holder_enter),
 * not a walk of its table. */
static int holds_instance(const struct cell* k) {
    return k->instance_writes != 0;
}

/* The share of memory c's record names (cell/sys.h, struct
 * sys_inspect_cell): a live cell's, the one it is charged to, its own
 * slot's or its spawner's (cell_share); for a slot with no live cell, the
 * slot's own, what is left there of what its cells made. What it holds,
 * the shares that hang from it with it, and its limit in bytes, as every
 * charge to it is asked (bedrock/cap.h, share_held; cell_ram_limit). */
static void share_of(const struct cell* c, struct sys_inspect_cell* r) {
    bool     live = c->state == CELL_RUNNABLE || c->state == CELL_WAITING;
    uint32_t slot = live ? c->charged : c->index;
    if (slot >= bedrock_cell_count) {
        bedrock_die("bug: a cell charged to no slot");
    }
    const struct share* share = &bedrock_cell(slot)->share;
    r->share = slot;
    r->held = share_held(share);
    r->limit = (uint64_t)cell_ram_limit(share) * SYS_BLOCK_SIZE;
}

/* A page's walk is over the slots from start, in use or not, and ends
 * with the buffer or the slots; a record's cost is its own, with the one
 * scan of the cell's own table for the Instance. */
int64_t inspect_cells(uint64_t start, uint8_t* dst, uint64_t size) {
    if (!bedrock_locked()) {
        bedrock_die("bug: an inspection without the lock");
    }
    if (size < sizeof(struct sys_inspect_cell)) {
        return SYS_E_INVALID;
    }
    uint64_t n = 0;
    for (uint64_t i = start;
         i < bedrock_cell_count && (n + 1) * sizeof(struct sys_inspect_cell) <= size;
         i++) { /* Bound: the slots */
        const struct cell* c = bedrock_cell(i);
        if (c->incarnation == 0) {
            continue; /* a slot no cell has run in: with init, those below its own */
        }
        struct sys_inspect_cell r;
        memset(&r, 0, sizeof r);
        r.index = c->index;
        r.state = state_of(c);
        r.code = c->exit_code;
        r.exits = c->exit_count;
        r.incarnation = c->incarnation; /* whole, as CELL_STOP and CELL_PAUSE compare it */
        if (c == bedrock_display_holder) {
            r.flags |= SYS_INSPECT_HOLDS_DISPLAY;
        }
        if (c == bedrock_input_holder) {
            r.flags |= SYS_INSPECT_HOLDS_INPUT;
        }
        if (holds_instance(c)) {
            r.flags |= SYS_INSPECT_HOLDS_INSTANCE;
        }
        if (c == bedrock_replicator_cell) {
            r.flags |= SYS_INSPECT_REPLICATOR;
        }
        if (c->client) {
            r.flags |= SYS_INSPECT_CLIENT;
        }
        if (c->state != CELL_FREE) {
            for (uint64_t j = 0; c->path[j] != 0 && j < sizeof r.name - 1;
                 j++) { /* Bound: the name */
                r.name[j] = c->path[j];
            }
        }
        share_of(c, &r);
        memcpy(dst + n * sizeof r, &r, sizeof r);
        n++;
    }
    return (int64_t)n;
}

/* A page's walk is over the slots from start, in use or not, and ends
 * with the buffer or the slots the table made. */
int64_t inspect_caps(uint64_t index, uint64_t start, uint8_t* dst, uint64_t size) {
    if (!bedrock_locked()) {
        bedrock_die("bug: an inspection without the lock");
    }
    if (index >= bedrock_cell_count || size < sizeof(struct sys_inspect_cap)) {
        return SYS_E_INVALID;
    }
    const struct cell* c = bedrock_cell(index);
    uint64_t           n = 0;
    for (uint64_t i = start < 1 ? 1 : start;
         i < c->caps.top && (n + 1) * sizeof(struct sys_inspect_cap) <= size;
         i++) { /* Bound: the slots the table made */
        const struct cap* k = &c->caps.slots[i];
        if (k->generation == 0) {
            continue;
        }
        const struct object*   o = object_at(k->object);
        struct sys_inspect_cap r;
        memset(&r, 0, sizeof r);
        r.slot = (uint32_t)i;
        r.kind = o->kind;
        r.rights = k->rights;
        r.loan = k->dormant ? SYS_INSPECT_LENT : k->claim.handle != 0 ? SYS_INSPECT_BORROWED : 0;
        r.object = k->object;
        r.holds = o->holds;
        r.peer = -1;
        switch (o->kind) {
            case SYS_OBJ_MEMORY:
                r.size = o->size;
                r.mapped_ipa = k->mapped_ipa; /* a Space's slot has its REVISION there */
                break;
            case SYS_OBJ_CHANNEL:
                r.size = object_queue(k->object)->count;
                r.peer = o->peer; /* the other endpoint's object, held or not */
                break;
            case SYS_OBJ_SPACE: {
                uint64_t id[2];
                uint64_t generation;
                uint64_t flags;
                store_space_info(o->space, id, &r.size, &generation, &flags);
                break;
            }
            case SYS_OBJ_CELL: r.size = o->cell; break; /* the spawned cell's index */
            default:           break; /* the Display, the Input, the Instance: nothing to size */
        }
        memcpy(dst + n * sizeof r, &r, sizeof r);
        n++;
    }
    return (int64_t)n;
}

/* A page of spaces holds at most this many records, 32 KiB of them, so
 * that Bedrock keeps the page's indices for the walk of the object table: the
 * cell's buffer is never read back. */
#define SPACES_PAGE 512
static uint32_t page_space[SPACES_PAGE]; /* under the lock */

/* The position of space in the page's indices, which increase, or -1. */
static int64_t page_find(uint32_t space, uint64_t n) {
    uint64_t lo = 0;
    uint64_t hi = n;
    while (lo < hi) { /* Bound: log2(SPACES_PAGE) + 1 halvings */
        uint64_t mid = lo + (hi - lo) / 2;
        if (page_space[mid] < space) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return lo < n && page_space[lo] == space ? (int64_t)lo : -1;
}

/* The store's records in use from index start on, each with its owner's id
 * and no object, then one walk of the object table for the Space objects,
 * which says of each record in the page whose object it is and how many
 * capabilities name it: a page costs its records and that walk, and no
 * cell is looked at. A record given back (docs/store_plan.md 13) is
 * passed, so the next page starts past the last record's index. */
int64_t inspect_spaces(uint64_t start, uint8_t* dst, uint64_t size, bool raw) {
    if (!bedrock_locked()) {
        bedrock_die("bug: an inspection without the lock");
    }
    struct sys_inspect_space r;
    uint64_t                 held[SPACES_PAGE / 64] = { 0 };
    if (size < sizeof r) {
        return SYS_E_INVALID;
    }
    uint32_t end = store_space_end();
    uint64_t n = 0;
    for (uint64_t s = start; s < end && n < SPACES_PAGE && (n + 1) * sizeof r <= size;
         s++) { /* Bound: the store's records */
        if (!store_space_used((uint32_t)s)) {
            continue;
        }
        uint64_t flags;
        memset(&r, 0, sizeof r);
        store_space_info((uint32_t)s, r.id, &r.blocks, &r.generation, &flags);
        r.flags = (uint32_t)flags;
        r.index = (uint32_t)s;
        r.object = SYS_INSPECT_NO_OBJECT;
        int64_t owner = store_space_owner((uint32_t)s);
        if (owner >= 0) {
            uint64_t blocks;
            uint64_t generation;
            store_space_info((uint32_t)owner, r.owner, &blocks, &generation, &flags);
        }
        memcpy(dst + n * sizeof r, &r, sizeof r);
        page_space[n++] = (uint32_t)s;
    }
    for (int64_t o = object_next_space(0); n != 0 && o >= 0;
         o = object_next_space((uint32_t)o + 1)) { /* Bound: the object table */
        const struct object* b = object_at((uint32_t)o);
        int64_t              at = page_find(b->space, n);
        if (at < 0) {
            continue; /* a space of another page */
        }
        if (b->holds)
            held[at / 64] |= UINT64_C(1) << (at % 64);
        /* The two words written over, never read back: the buffer is the cell's. */
        uint8_t* p = dst + (uint64_t)at * sizeof r;
        uint32_t object = (uint32_t)o;
        memcpy(p + offsetof(struct sys_inspect_space, object), &object, sizeof object);
        memcpy(p + offsetof(struct sys_inspect_space, holds), &b->holds, sizeof b->holds);
    }
    /* Only the raw reader consumes a wait. A grant reacquired before
     * this page keeps it armed even if the old object was recycled. */
    if (raw) {
        for (uint64_t i = 0; i < n; i++) {
            if (held[i / 64] & (UINT64_C(1) << (i % 64)))
                continue;
            struct store_space_state* state = store_space_state(page_space[i]);
            if (state->write_wait)
                state->write_wait = 0;
        }
    }
    return (int64_t)n;
}

/* The rows are the buffer's own bytes: nothing here knows a colour. The
 * holder may be drawing in the buffer as it is read, when it presents
 * from one buffer alone; a holder that swaps two leaves the one it
 * presented last alone until its next present, and the lock keeps that
 * present out. */
int64_t inspect_display(uint64_t rectangle, uint8_t* dst, uint64_t size) {
    if (!bedrock_locked()) {
        bedrock_die("bug: an inspection without the lock");
    }
    struct sys_inspect_display r;
    if (size < sizeof r) {
        return SYS_E_INVALID;
    }
    const struct display_mode* m = display_mode();
    uint32_t                   x = (uint32_t)(rectangle & 0xffff);
    uint32_t                   y = (uint32_t)(rectangle >> 16 & 0xffff);
    uint32_t                   w = (uint32_t)(rectangle >> 32 & 0xffff);
    uint32_t                   rows = (uint32_t)(rectangle >> 48);
    if (rectangle != 0 && (w == 0 || rows == 0 || x + w > m->w || y + rows > m->h)) {
        return SYS_E_INVALID;
    }
    const uint8_t* pixels;
    memset(&r, 0, sizeof r);
    r.w = m->w;
    r.h = m->h;
    r.frame = display_presented(&pixels);
    if (r.frame == 0) {
        rows = 0; /* nothing was presented: the header alone */
    }
    if ((r.frame != 0 && pixels == NULL) || (uint64_t)m->pitch < (uint64_t)m->w * 4) {
        bedrock_die("bug: a frame presented from no buffer, or a pitch of less than a row");
    }
    uint64_t row = (uint64_t)w * 4;
    if (rows != 0 && (size - sizeof r) / row < rows) {
        return SYS_E_FULL;
    }
    memcpy(dst, &r, sizeof r);
    for (uint32_t k = 0; k < rows; k++) { /* Bound: the display's rows */
        memcpy(
            dst + sizeof r + k * row, pixels + (uint64_t)(y + k) * m->pitch + (uint64_t)x * 4, row);
    }
    return rows;
}
