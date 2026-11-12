/* sv/inspect.c: the inspector's records (docs/m6.md 6). The System's holder
 * of READ asks about the cells, one cell's capabilities or the store's
 * spaces, and gets fixed records that name sv's objects by index, so that
 * two capabilities to one object can be seen to be one. Nothing here is
 * a host pointer. */
#include "sv/inspect.h"

#include "cell/sys.h"
#include "sv/cap.h"
#include "sv/cell.h"
#include "sv/display.h"
#include "sv/mem.h"
#include "sv/store.h"
#include "sv/sv.h"

static uint32_t state_of(const struct cell* c) {
    switch (c->state) {
        case CELL_RUNNABLE: return SYS_CELL_STATE_RUNNABLE;
        case CELL_WAITING:  return SYS_CELL_STATE_WAITING;
        case CELL_DONE:     return SYS_CELL_STATE_DONE;
        case CELL_FREE:     return SYS_CELL_STATE_FREE;
    }
    sv_die("bug: a cell in no state");
}

/* Whether cell k holds a capability to object, with any rights. */
static int holds(const struct cell* k, uint32_t object) {
    for (uint32_t i = 1; i < SYS_CAP_SLOTS; i++) { /* Bound: the table */
        if (k->caps.slots[i].generation != 0 && k->caps.slots[i].object == object) {
            return 1;
        }
    }
    return 0;
}

/* Whether cell k holds the System with WRITE: changes what runs. */
static int holds_system(const struct cell* k) {
    for (uint32_t i = 1; i < SYS_CAP_SLOTS; i++) { /* Bound: the table */
        const struct cap* c = &k->caps.slots[i];
        if (c->generation != 0 && object_at(c->object)->kind == SYS_OBJ_SYSTEM
            && (c->rights & SYS_RIGHT_WRITE) != 0)
        {
            return 1;
        }
    }
    return 0;
}

int64_t inspect_cells(uint8_t* dst, uint64_t size) {
    if (!sv_locked()) {
        sv_die("bug: an inspection without the lock");
    }
    if (size < sizeof(struct sys_inspect_cell)) {
        return SYS_E_INVALID;
    }
    uint64_t n = 0;
    for (uint32_t i = 0; i < sv_cell_count && (n + 1) * sizeof(struct sys_inspect_cell) <= size;
         i++) { /* Bound: the slots */
        const struct cell* c = sv_cell(i);
        if (c->incarnation == 0) {
            continue; /* a slot no cell has run in: with init, those below its own */
        }
        struct sys_inspect_cell r;
        memset(&r, 0, sizeof r);
        r.index = c->index;
        r.state = state_of(c);
        r.code = c->exit_code;
        r.exits = c->exit_count;
        if (c == sv_display_holder) {
            r.flags |= SYS_INSPECT_HOLDS_DISPLAY;
        }
        if (c == sv_input_holder) {
            r.flags |= SYS_INSPECT_HOLDS_INPUT;
        }
        if (holds_system(c)) {
            r.flags |= SYS_INSPECT_HOLDS_SYSTEM;
        }
        if (c == sv_replicator_cell) {
            r.flags |= SYS_INSPECT_REPLICATOR;
        }
        if (c->client) {
            r.flags |= SYS_INSPECT_CLIENT;
        }
        if (c->state != CELL_FREE && c->path != NULL) {
            for (uint64_t j = 0; c->path[j] != 0 && j < sizeof r.name - 1;
                 j++) { /* Bound: the name */
                r.name[j] = c->path[j];
            }
        }
        memcpy(dst + n * sizeof r, &r, sizeof r);
        n++;
    }
    return (int64_t)n;
}

int64_t inspect_caps(uint64_t index, uint8_t* dst, uint64_t size) {
    if (!sv_locked()) {
        sv_die("bug: an inspection without the lock");
    }
    if (index >= sv_cell_count || size < sizeof(struct sys_inspect_cap)) {
        return SYS_E_INVALID;
    }
    const struct cell* c = sv_cell(index);
    uint64_t           n = 0;
    for (uint32_t i = 1; i < SYS_CAP_SLOTS && (n + 1) * sizeof(struct sys_inspect_cap) <= size;
         i++) { /* Bound: the table */
        const struct cap* k = &c->caps.slots[i];
        if (k->generation == 0) {
            continue;
        }
        const struct object*   o = object_at(k->object);
        struct sys_inspect_cap r;
        memset(&r, 0, sizeof r);
        r.slot = i;
        r.kind = o->kind;
        r.rights = k->rights;
        r.object = k->object;
        r.mapped_ipa = k->mapped_ipa;
        r.peer = -1;
        switch (o->kind) {
            case SYS_OBJ_MEMORY: r.size = o->size; break;
            case SYS_OBJ_CHANNEL:
                r.size = object_queue(k->object)->count;
                for (uint32_t j = 0; j < sv_cell_count; j++) { /* Bound: the slots */
                    if (sv_cell(j)->state != CELL_FREE && holds(sv_cell(j), o->peer)) {
                        r.peer = (int64_t)j;
                        break;
                    }
                }
                break;
            case SYS_OBJ_SPACE: {
                uint64_t id[2];
                uint64_t generation;
                uint64_t flags;
                store_space_info(o->space, id, &r.size, &generation, &flags);
                break;
            }
            case SYS_OBJ_CELL: r.size = o->cell; break; /* the spawned cell's index */
            default:           break; /* the Display, the Input, the System: nothing to size */
        }
        memcpy(dst + n * sizeof r, &r, sizeof r);
        n++;
    }
    return (int64_t)n;
}

int64_t inspect_spaces(uint8_t* dst, uint64_t size) {
    if (!sv_locked()) {
        sv_die("bug: an inspection without the lock");
    }
    if (size < sizeof(struct sys_inspect_space)) {
        return SYS_E_INVALID;
    }
    uint32_t count = store_space_count();
    uint64_t n = 0;
    for (uint32_t s = 0; s < count && (n + 1) * sizeof(struct sys_inspect_space) <= size;
         s++) { /* Bound: the store's spaces */
        struct sys_inspect_space r;
        memset(&r, 0, sizeof r);
        store_space_info(s, r.id, &r.blocks, &r.generation, &r.flags);
        int64_t obj = object_find_space(s);
        if (obj >= 0) {
            for (uint32_t j = 0; j < sv_cell_count; j++) { /* Bound: the slots */
                if (sv_cell(j)->state != CELL_FREE && holds(sv_cell(j), (uint32_t)obj)) {
                    r.open_by |= (uint64_t)1 << j;
                }
            }
        }
        memcpy(dst + n * sizeof r, &r, sizeof r);
        n++;
    }
    return (int64_t)n;
}

/* The rows are the buffer's own bytes: nothing here knows a colour. The
 * holder may be drawing in the buffer as it is read, when it presents
 * from one buffer alone; a holder that swaps two leaves the one it
 * presented last alone until its next present, and the lock keeps that
 * present out. */
int64_t inspect_display(uint64_t rectangle, uint8_t* dst, uint64_t size) {
    if (!sv_locked()) {
        sv_die("bug: an inspection without the lock");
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
        sv_die("bug: a frame presented from no buffer, or a pitch of less than a row");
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
