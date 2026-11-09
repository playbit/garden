/* sv/cell.c: see sv/cell.h. The ring protocol is in cell/sys.h and docs/project.md
 * section 4, "Protocol"; the ops in cell/sys.h and docs/m1.md 2.3.
 * Everything read from a cell's RAM is untrusted input: every IPA is bounds
 * checked, every op validated, every unknown value rejected. */
#include "sv/port.h"
#include "sv/cell.h"

#include "sv/display.h"
#include "sv/input.h"
#include "sv/inspect.h"
#include "sv/vm.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/linux.h"
#include "sv/space.h"
#include "sv/store.h"
#include "sv/sv.h"

/* "sv: cell N: " and what follows. */
static void say(const struct cell* c, const char* what) {
    print_str(SV_STDERR, "sv: cell ");
    print_u64(SV_STDERR, c->index);
    print_str(SV_STDERR, ": ");
    print_str(SV_STDERR, what);
}

/* The cell's stdout, a line at a time (docs/m3.md 1): bytes wait in the
 * cell's buffer until a newline, or until the buffer is full, so that the
 * lines of cells on other threads do not interleave with a line a cell
 * prints in several WRITEs. Bound: n is at most the cell's RAM. */
static int64_t cell_out(struct cell* c, const uint8_t* bytes, uint64_t n) {
    for (uint64_t i = 0; i < n; i++) {
        c->line[c->line_len++] = bytes[i];
        if (bytes[i] == '\n' || c->line_len == sizeof c->line) {
            int64_t r = write_all(SV_STDOUT, c->line, c->line_len);
            c->line_len = 0;
            if (r < 0) {
                return SYS_E_IO;
            }
        }
    }
    return (int64_t)n;
}

/* What the cell printed of a line so far, before sv prints about it. */
static void cell_out_flush(struct cell* c) {
    if (c->line_len != 0) {
        (void)write_all(SV_STDOUT, c->line, c->line_len);
        c->line_len = 0;
    }
}

/* The cell did something it may not do. Registers, then out: a cell's
 * fault ends the run (docs/m1.md 1.2). */
static _Noreturn void cell_dead(struct cell* c, const char* why) {
    cell_out_flush(c);
    say(c, "terminated: ");
    print_str(SV_STDERR, why);
    print_str(SV_STDERR, "\n");
    vm_dump_regs(&c->vm);
    sv_exit(SV_EXIT_CELL_DEAD);
}

static void load_image(struct cell* c) {
    int64_t fd = linux_openat(LINUX_AT_FDCWD, c->path, LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (fd < 0) {
        say(c, "cannot open ");
        print_str(SV_STDERR, c->path);
        print_str(SV_STDERR, "\n");
        sv_exit(SV_EXIT_SV_ERROR);
    }
    /* The image must stay below the boot info page; .bss and the stack live
     * above the image and are the linker script's problem (cell/cell.ld). */
    const uint64_t max = SYS_BOOT_INFO_IPA - SYS_CELL_RAM_IPA;
    uint64_t       n = 0;
    /* Bound: every iteration adds at least one byte to n <= max or stops. */
    while (n < max) {
        int64_t r = linux_read(fd, c->ram + n, max - n);
        if (r == -LINUX_EINTR) {
            continue;
        }
        if (r < 0) {
            say(c, "cannot read the image\n");
            sv_exit(SV_EXIT_SV_ERROR);
        }
        if (r == 0) {
            break;
        }
        n += (uint64_t)r;
    }
    if (n == max) {
        uint8_t probe;
        if (linux_read(fd, &probe, 1) != 0) {
            say(c, "the image does not fit below the boot info page\n");
            sv_exit(SV_EXIT_SV_ERROR);
        }
    }
    if (n == 0) {
        say(c, "the image is empty\n");
        sv_exit(SV_EXIT_SV_ERROR);
    }
    say(c, "");
    print_str(SV_STDERR, c->path);
    print_str(SV_STDERR, ", ");
    print_u64(SV_STDERR, n);
    print_str(SV_STDERR, " bytes at ");
    print_hex(SV_STDERR, SYS_CELL_RAM_IPA);
    print_str(SV_STDERR, "\n");
}

/* What the cell's cell_init checks (cell/hcall.c). */
static void write_boot_state(struct cell* c) {
    struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
    boot->magic = SYS_BOOT_MAGIC;
    boot->ram_ipa = SYS_CELL_RAM_IPA;
    boot->ram_size = SYS_CELL_RAM_SIZE;
    boot->ring_ipa = SYS_RING_IPA;
    boot->ring_size = SYS_RING_SIZE;
    boot->doorbell_ipa = SYS_DOORBELL_IPA;
    boot->boot_cap = 0; /* cell_set_boot_cap, when there is one */
    boot->heap = 0;     /* cell_set_heap, before the cell runs */
    boot->store = 0;    /* cell_set_store, likewise */
    boot->sync = 0;     /* cell_set_sync, with a replicator */
    store_identity(boot->identity);
    c->ring = (volatile struct sys_ring*)cell_ram_at(c, SYS_RING_IPA);
    c->ring->magic = SYS_RING_MAGIC;
    c->ring->slot_count = SYS_RING_SLOT_COUNT;
    c->ring->head = 0;
    c->ring->tail = 0;
    c->ring->cq_head = 0;
    c->ring->cq_tail = 0;
    c->ring_tail = 0;
    c->cq_head = 0;
}

/* The slot's VM, RAM and vCPU, once. */
static void make_vm(struct cell* c) {
    if (vm_create(&c->vm) < 0) {
        sv_exit(SV_EXIT_SV_ERROR);
    }
    if (vm_map_ram(&c->vm, SYS_CELL_RAM_IPA, SYS_CELL_RAM_SIZE, &c->ram) < 0) {
        sv_exit(SV_EXIT_SV_ERROR);
    }
    if (vm_vcpu_create(&c->vm) < 0) {
        sv_exit(SV_EXIT_SV_ERROR);
    }
    c->vm_made = 1;
}

/* A cell's state as it is before it runs; what belongs to the slot (the
 * VM, the RAM, the thread, its wake word) is left alone. */
static void fresh_state(struct cell* c, uint32_t index) {
    c->index = index;
    c->state = CELL_RUNNABLE;
    c->stopping = 0;
    c->client = 0;
    c->exit_count = 0;
    c->exit_code = 0;
    cap_table_init(&c->caps);
    c->next_memslot = 1;
    c->window_next = SYS_WINDOW_IPA;
    c->snapshot = 0;
    c->tx_unflushed = 0;
    c->committed_pending = 0;
    c->line_len = 0;
    c->frame_pending = 0;
    c->frame_pending_ns = 0;
    c->revision_count = 0;
    c->input_move_pending = 0;
    c->input_head = 0;
    c->input_tail = 0;
    c->input_dropped = 0;
    memset(c->display_ipa, 0, sizeof c->display_ipa);
    memset(c->display_memslot, 0, sizeof c->display_memslot);
}

void cell_create(struct cell* c, uint32_t index, const char* path) {
    memset(c, 0, sizeof *c);
    c->path = path;
    fresh_state(c, index);
    make_vm(c);
    load_image(c);
    write_boot_state(c);
    if (vm_set_entry(&c->vm, SYS_CELL_ENTRY_IPA, SYS_BOOT_INFO_IPA) < 0) {
        sv_exit(SV_EXIT_SV_ERROR);
    }
}

int64_t cell_prepare(
    struct cell* c, uint32_t index, const uint8_t* image, uint64_t size, const char* name) {
    if (size == 0 || size > SYS_BOOT_INFO_IPA - SYS_CELL_RAM_IPA) {
        return SYS_E_INVALID; /* as load_image refuses: below the boot info page */
    }
    uint64_t n = 0;
    while (name[n] != 0) { /* Bound: the caller checked the NUL within SYS_BOOT_PATH_MAX */
        c->name[n] = name[n];
        n++;
    }
    c->name[n] = 0;
    c->path = c->name;
    fresh_state(c, index);
    if (!c->vm_made) {
        make_vm(c);
    } else {
        /* The last cell's VM goes and a new one takes the slot's RAM, as a
         * first boot does (sv/vm.h, vm_destroy). The RAM's pages go first:
         * the next cell's touches fault in zero pages, and a memset of 64
         * MiB would take 30 ms. */
        int64_t r = linux_madvise(c->ram, SYS_CELL_RAM_SIZE, LINUX_MADV_DONTNEED);
        if (r < 0) {
            print_str(SV_STDERR, "sv: madvise failed: errno ");
            print_u64(SV_STDERR, (uint64_t)-r);
            print_str(SV_STDERR, "\n");
            sv_die("madvise of a slot's RAM failed (CONFIG_ADVISE_SYSCALLS?)");
        }
        if (vm_destroy(&c->vm) < 0 || vm_create(&c->vm) < 0
            || vm_map(&c->vm, 0, SYS_CELL_RAM_IPA, SYS_CELL_RAM_SIZE, c->ram, 1) < 0
            || vm_vcpu_create(&c->vm) < 0)
        {
            sv_exit(SV_EXIT_SV_ERROR);
        }
    }
    memcpy(c->ram, image, size);
    say(c, "");
    print_str(SV_STDERR, c->path);
    print_str(SV_STDERR, ", ");
    print_u64(SV_STDERR, size);
    print_str(SV_STDERR, " bytes at ");
    print_hex(SV_STDERR, SYS_CELL_RAM_IPA);
    print_str(SV_STDERR, ", started by the gateway\n");
    write_boot_state(c);
    if (vm_set_entry(&c->vm, SYS_CELL_ENTRY_IPA, SYS_BOOT_INFO_IPA) < 0) {
        sv_exit(SV_EXIT_SV_ERROR);
    }
    return 0;
}

void cell_set_heap(struct cell* c, int64_t handle) {
    struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
    boot->heap = (uint64_t)handle;
}

void cell_set_store(struct cell* c, int64_t handle) {
    struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
    boot->store = (uint64_t)handle;
}

void cell_set_sync(struct cell* c, int64_t handle) {
    struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
    boot->sync = (uint64_t)handle;
}

void cell_set_boot_cap(struct cell* c, int64_t handle) {
    struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
    if (boot->boot_cap != 0) {
        sv_die("bug: a cell given a second boot capability");
    }
    boot->boot_cap = (uint64_t)handle;
}

static const char* esr_class_name(uint64_t esr) {
    switch ((esr >> 26) & 0x3f) { /* ESR_EL1.EC */
        case 0x00: return "unknown reason";
        case 0x0e: return "illegal execution state";
        case 0x18: return "trapped system register access";
        case 0x21: return "instruction abort, current EL";
        case 0x22: return "PC alignment fault";
        case 0x25: return "data abort, current EL";
        case 0x26: return "SP alignment fault";
        case 0x2f: return "SError";
        case 0x3c: return "BRK instruction";
        default:   return "other";
    }
}

static void print_fault(const struct cell* c, const struct sys_fault* f) {
    say(c, "fault: ");
    print_str(SV_STDERR, esr_class_name(f->esr));
    print_str(SV_STDERR, "\n  esr=");
    print_hex(SV_STDERR, f->esr);
    print_str(SV_STDERR, " elr=");
    print_hex(SV_STDERR, f->elr);
    print_str(SV_STDERR, " far=");
    print_hex(SV_STDERR, f->far);
    print_str(SV_STDERR, " spsr=");
    print_hex(SV_STDERR, f->spsr);
    print_str(SV_STDERR, "\n");
    for (uint64_t i = 0; i < 31; i++) {
        print_str(SV_STDERR, i % 4 == 0 ? "  x" : " x");
        print_u64(SV_STDERR, i);
        print_str(SV_STDERR, "=");
        print_hex(SV_STDERR, f->x[i]);
        if (i % 4 == 3 || i == 30) {
            print_str(SV_STDERR, "\n");
        }
    }
    print_str(SV_STDERR, "  sp=");
    print_hex(SV_STDERR, f->sp);
    print_str(SV_STDERR, "\n");
}

static void client_gone(struct cell* c);
static void cell_finish(struct cell* c, int64_t code, uint32_t fault);

/* EXIT: the summary line; the cell is done and is not run again. Its slots
 * after this one are never served. */
static int64_t op_exit(struct cell* c, const struct sys_slot* s) {
    int64_t  code = (int64_t)s->a;
    uint64_t wall_ns = sv_now_ns() - sv_start_ns;
    cell_out_flush(c);
    say(c, "exit ");
    print_i64(SV_STDERR, code);
    print_str(SV_STDERR, ": exits=");
    print_u64(SV_STDERR, c->exit_count);
    print_str(SV_STDERR, " wall=");
    print_u64(SV_STDERR, wall_ns / 1000000u);
    print_str(SV_STDERR, " ms\n");
    if (code < 0 || code > 255) {
        say(c, "exit code out of range, taken as 255\n");
        code = 255;
    }
    cell_finish(c, code, 0);
    return 0;
}

/* The cell is done, by EXIT, a fault or a stop (docs/m6.md 5): its windows,
 * its mappings and its capabilities go, so that the slot's next cell starts
 * clean; the compositor hears GONE if it was a client, the gateway EXITED;
 * the slot's thread makes it free (cell_thread). */
static void cell_finish(struct cell* c, int64_t code, uint32_t fault) {
    port_unbind(c);        /* a port it held reads no further (sv/port.c) */
    space_release_cell(c); /* its windows go; uncommitted writes stay with their blocks */
    if (c->snapshot) {
        space_snapshot(c);
    }
    for (uint32_t i = 1; i < SYS_CAP_SLOTS; i++) { /* Bound: the table */
        struct cap* k = &c->caps.slots[i];
        if (k->generation == 0) {
            continue;
        }
        if (object_at(k->object)->kind == SYS_OBJ_MEMORY && k->mapped_ipa != 0) {
            if (vm_unmap(&c->vm, k->memslot) < 0) {
                sv_die("cannot unmap a done cell's Memory object");
            }
        }
        cap_drop(k);
    }
    for (uint32_t i = 0; i < 2; i++) { /* the Display's buffers, if it held them */
        if (c->display_ipa[i] != 0 && vm_unmap(&c->vm, c->display_memslot[i]) < 0) {
            sv_die("cannot unmap a done cell's frame buffer");
        }
    }
    c->state = CELL_DONE;
    c->exit_code = code;
    if (c->client) {
        client_gone(c); /* the compositor drops its subtree (docs/m4.md 3) */
    }
    sv_cell_exited(c, code, fault);
}

/* PANIC: the fault record, printed; the cell ends with SYS_EXIT_FAULTED and
 * the run goes on if another cell can (docs/m6.md 5, decision 6). */
static int64_t op_panic(struct cell* c, const struct sys_slot* s) {
    if (!cell_in_ram(s->a, SYS_FAULT_SIZE)) {
        cell_dead(c, "PANIC record out of bounds");
    }
    struct sys_fault f;
    memcpy(&f, cell_ram_at(c, s->a), sizeof f); /* a copy: the cell's memory is untrusted */
    cell_out_flush(c);
    print_fault(c, &f);
    cell_finish(c, SYS_EXIT_FAULTED, 1);
    return 0;
}

/* MEM_CREATE: a Memory object of a bytes from the pool, and a capability to
 * it with READ and WRITE (docs/m1.md 2.3). */
static int64_t op_mem_create(struct cell* c, const struct sys_slot* s) {
    if ((s->b | s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    if (s->a == 0 || s->a % SYS_PAGE_SIZE != 0 || s->a > SYS_MEMORY_POOL_SIZE) {
        return SYS_E_INVALID;
    }
    int64_t object = object_create_memory(s->a);
    if (object < 0) {
        return object;
    }
    return cap_alloc(&c->caps, (uint32_t)object, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
}

/* MEM_MAP: the object behind a becomes visible at an IPA in the window, as a
 * memslot with the capability's rights; size and rights are written at b for
 * the cell runtime. A handle already mapped gets its IPA again. */
static int64_t op_mem_map(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    struct cap* cap = cap_lookup(&c->caps, s->a, SYS_OBJ_MEMORY);
    if (cap == NULL) {
        return SYS_E_INVALID;
    }
    if (!cell_in_ram(s->b, sizeof(struct sys_mem_info))) {
        return SYS_E_BOUNDS;
    }
    struct object* o = object_at(cap->object);
    if (cap->mapped_ipa == 0) {
        uint64_t span = (o->size + SYS_MEMSLOT_ALIGN - 1) & ~(SYS_MEMSLOT_ALIGN - 1);
        if (span > SYS_WINDOW_IPA + SYS_WINDOW_SIZE - c->window_next) {
            return SYS_E_FULL;
        }
        int writable = (cap->rights & SYS_RIGHT_WRITE) != 0;
        if (vm_map(&c->vm, c->next_memslot, c->window_next, span, o->host, writable) < 0) {
            sv_die("cannot map a Memory object into a cell");
        }
        cap->mapped_ipa = c->window_next;
        cap->memslot = c->next_memslot;
        c->window_next += span;
        c->next_memslot++;
    }
    struct sys_mem_info info = { .size = o->size, .rights = cap->rights };
    memcpy(cell_ram_at(c, s->b), &info, sizeof info);
    return (int64_t)cap->mapped_ipa;
}

/* ---- Channels (docs/m1.md 2.2, 2.3) ----------------------------------- */

/* CHANNEL_CREATE: two endpoint objects, each the other's peer; the cell
 * holds both with SEND and RECV. Endpoint 0's handle is the result,
 * endpoint 1's is written at a. */
static int64_t op_channel_create(struct cell* c, const struct sys_slot* s) {
    if ((s->b | s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    if (!cell_in_ram(s->a, sizeof(uint64_t))) {
        return SYS_E_BOUNDS;
    }
    if (cap_free_count(&c->caps) < 2 || objects_free_count() < 2) {
        return SYS_E_FULL;
    }
    uint32_t e0;
    uint32_t e1;
    object_create_channel(&e0, &e1);
    int64_t h0 = cap_alloc(&c->caps, e0, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    int64_t h1 = cap_alloc(&c->caps, e1, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    if (h0 < 0 || h1 < 0) {
        sv_die("bug: capability slots counted free were not");
    }
    uint64_t v = (uint64_t)h1;
    memcpy(cell_ram_at(c, s->a), &v, sizeof v);
    return h0;
}

/* Does the cell hold RECV on endpoint object? */
static int cell_holds_recv(const struct cell* c, uint32_t object) {
    for (uint32_t i = 1; i < SYS_CAP_SLOTS; i++) {
        const struct cap* k = &c->caps.slots[i];
        if (k->generation != 0 && k->object == object && (k->rights & SYS_RIGHT_RECV) != 0) {
            return 1;
        }
    }
    return 0;
}

/* The oldest message queued at any endpoint the cell holds RECV on, and
 * the slot it holds that endpoint through (the first in table order when
 * two name it). NULL when there is none. */
static struct message* oldest_queued(struct cell* c, struct cap** holder) {
    struct message* best = NULL;
    *holder = NULL;
    for (uint32_t i = 1; i < SYS_CAP_SLOTS; i++) {
        struct cap* k = &c->caps.slots[i];
        if (k->generation == 0 || (k->rights & SYS_RIGHT_RECV) == 0
            || object_at(k->object)->kind != SYS_OBJ_CHANNEL)
        {
            continue;
        }
        struct message* m = queue_peek(object_queue(k->object));
        if (m != NULL && (best == NULL || m->seq < best->seq)) {
            best = m;
            *holder = k;
        }
    }
    return best;
}

/* Appends the cell's events to its CQ while it has room (cell/sys.h,
 * "Protocol"): the COMMITTED event it is owed, then queued messages,
 * oldest first. The cell may be running on another core (docs/m3.md 2):
 * its cq_tail only grows, so one read of it is a safe bound, and the
 * barriers here pair with the runtime's (cell/hcall.c). A capability that
 * came along gets a slot here; a full table ends the cell. */
/* The oldest REVISION pending into e, the rest moving up (docs/kvr.md 2). */
static void revision_event(struct cell* c, struct sys_event* e) {
    uint64_t v[2] = { c->revision_handle[0], c->revision_generation[0] };
    e->endpoint = 0;
    e->cap = 0;
    e->size = sizeof v;
    e->kind = SYS_EVENT_REVISION;
    e->seq = 0;
    memcpy(e->payload, v, sizeof v);
    c->revision_count--;
    for (uint32_t i = 0; i < c->revision_count; i++) { /* Bound: the table */
        c->revision_handle[i] = c->revision_handle[i + 1];
        c->revision_generation[i] = c->revision_generation[i + 1];
    }
}

static void deliver(struct cell* c) {
    if (!sv_locked()) {
        sv_die("bug: delivery without the lock");
    }
    volatile struct sys_ring* ring = c->ring;
    uint32_t                  tail = ring->cq_tail;
    __asm__ volatile("dmb ishld" ::: "memory"); /* the cell's reads of what it released are done */
    if (c->cq_head - tail > SYS_CQ_ENTRIES) {
        cell_dead(c, "cell moved cq_tail past cq_head");
    }
    /* Bound: room is at most SYS_CQ_ENTRIES. */
    for (uint32_t room = SYS_CQ_ENTRIES - (c->cq_head - tail); room > 0; room--) {
        struct sys_event* e = (struct sys_event*)cell_ram_at(
            c, SYS_CQ_IPA + (uint64_t)(c->cq_head % SYS_CQ_ENTRIES) * SYS_PAGE_SIZE);
        if (c->committed_pending != 0) { /* before any message: the flush is done */
            e->endpoint = 0;
            e->cap = 0;
            e->size = sizeof(uint64_t);
            e->kind = SYS_EVENT_COMMITTED;
            e->seq = 0;
            memcpy(e->payload, &c->committed_pending, sizeof(uint64_t));
            c->committed_pending = 0;
            c->cq_head++;
            continue;
        }
        if (c->frame_pending != 0) { /* after a COMMITTED one, before any message */
            uint64_t v[3] = { c->frame_pending, c->frame_pending_ns, display_mode()->period_ns };
            e->endpoint = 0;
            e->cap = 0;
            e->size = sizeof v;
            e->kind = SYS_EVENT_FRAME;
            e->seq = 0;
            memcpy(e->payload, v, sizeof v);
            c->frame_pending = 0;
            c->cq_head++;
            continue;
        }
        if (c->revision_count != 0) { /* a space's new revision, before the hand and the apps */
            revision_event(c, e);
            c->cq_head++;
            continue;
        }
        if (c->input_head != c->input_tail
            || c->input_move_pending) { /* the hand, before the apps */
            const struct sys_input* r;
            if (c->input_head != c->input_tail) { /* the queue in order, then the latest move */
                r = &c->input_queue[c->input_tail % SYS_INPUT_QUEUE];
                c->input_tail++;
            } else {
                r = &c->input_move;
                c->input_move_pending = 0;
            }
            e->endpoint = 0;
            e->cap = 0;
            e->size = sizeof *r;
            e->kind = SYS_EVENT_INPUT;
            e->seq = 0;
            memcpy(e->payload, r, sizeof *r);
            c->cq_head++;
            continue;
        }
        struct cap*     holder;
        struct message* m = oldest_queued(c, &holder);
        if (m == NULL) {
            break;
        }
        uint64_t cap = 0;
        if (m->cap_rights != 0) {
            int64_t h = cap_alloc(&c->caps, m->cap_object, m->cap_rights);
            if (h < 0) {
                cell_dead(c, "capability table full while receiving a capability");
            }
            cap = (uint64_t)h;
        }
        e->endpoint = (uint64_t)cap_handle(&c->caps, holder);
        e->cap = cap;
        e->size = (uint32_t)m->size;
        e->kind = SYS_EVENT_MESSAGE;
        e->seq = m->seq;
        if (m->size != 0) {
            memcpy(e->payload, m->payload, m->size);
        }
        queue_pop(object_queue(holder->object));
        c->cq_head++;
    }
    __asm__ volatile(
        "dmb ish" ::
            : "memory"); /* the entries are in memory before the head says so */
    ring->cq_head = c->cq_head;
    port_resume(c); /* a port's queue it holds may have room again (docs/m6.md 2) */
}

/* k's events onto its CQ; asleep in WAIT, its thread wakes once it has one. */
static void deliver_and_wake(struct cell* k) {
    deliver(k);
    if (k->state == CELL_WAITING && k->cq_head != k->ring->cq_tail) {
        k->state = CELL_RUNNABLE; /* its thread finishes the drain (cell_thread) */
        k->wake++;
        if (linux_futex_wake(&k->wake, 1) < 0) {
            sv_die("futex wake failed");
        }
    }
}

void cell_deliver(struct cell* c) {
    deliver_and_wake(c);
}

/* MSG_SEND: the payload at b (c bytes) and, with d, a copy of that
 * capability with the rights e names (a nonzero subset of what the sender
 * holds: rights never grow) queue at the peer endpoint, and go on to the
 * CQ of every cell holding RECV on it that has room. A holder stopped in
 * WAIT becomes runnable and completes it when it is run next. */
static int64_t op_msg_send(struct cell* c, const struct sys_slot* s) {
    if (s->f != 0) {
        return SYS_E_INVALID;
    }
    struct cap* ep = cap_lookup(&c->caps, s->a, SYS_OBJ_CHANNEL);
    if (ep == NULL) {
        return SYS_E_INVALID;
    }
    if ((ep->rights & SYS_RIGHT_SEND) == 0) {
        return SYS_E_RIGHTS;
    }
    if (s->c > SYS_MSG_MAX) {
        return SYS_E_INVALID;
    }
    if (s->c == 0 ? s->b != 0 : !cell_in_ram(s->b, s->c)) {
        return s->c == 0 ? SYS_E_INVALID : SYS_E_BOUNDS;
    }
    uint32_t cap_object = 0;
    uint32_t cap_rights = 0;
    if (s->d != 0) {
        struct cap* sent = cap_lookup(&c->caps, s->d, 0);
        if (sent == NULL) {
            return SYS_E_INVALID;
        }
        if (s->e == 0 || (s->e & ~(uint64_t)sent->rights) != 0) {
            return SYS_E_RIGHTS;
        }
        cap_object = sent->object;
        cap_rights = (uint32_t)s->e;
    } else if (s->e != 0) {
        return SYS_E_INVALID;
    }
    uint32_t       peer = object_at(ep->object)->peer;
    const uint8_t* payload = s->c == 0 ? NULL : cell_ram_at(c, s->b);
    /* A port's end: the bytes go to the Mac (docs/m6.md 2). */
    uint32_t port = port_of_endpoint(peer);
    if (port != PORT_COUNT) {
        if (cap_rights != 0 || s->c == 0) {
            return SYS_E_INVALID; /* a capability cannot cross; an empty message says nothing */
        }
        return port_send(port, payload, s->c);
    }
    if (queue_push(object_queue(peer), payload, s->c, cap_object, cap_rights) < 0) {
        return SYS_E_FULL;
    }
    for (uint32_t i = 0; i < sv_cell_count; i++) {
        struct cell* k = &sv_cells[i];
        if (cell_holds_recv(k, peer)) {
            deliver_and_wake(k);
        }
    }
    return 0;
}

/* A GONE message with c's index on the compositor's boot endpoint, and the
 * compositor woken for it. A full queue is a bug: it holds 16 and a run
 * has at most SYS_CELLS_MAX cells. */
static void client_gone(struct cell* c) {
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYS_BOOT_GONE;
    m.cell = c->index;
    if (queue_push(object_queue(sv_compositor_endpoint), (const uint8_t*)&m, sizeof m, 0, 0) < 0) {
        sv_die("bug: no room on the compositor's boot endpoint for a GONE message");
    }
    deliver_and_wake(sv_display_holder);
}

void cell_committed(struct cell* c, uint64_t generation) {
    if (c->state == CELL_DONE) {
        return;
    }
    c->committed_pending = generation;
    deliver_and_wake(c);
}

void cell_revision(struct cell* c, uint64_t handle, uint64_t generation) {
    if (c->state == CELL_DONE) {
        return;
    }
    for (uint32_t i = 0; i < c->revision_count; i++) { /* Bound: the table */
        if (c->revision_handle[i] == handle) {
            c->revision_generation[i] = generation; /* one event, the newest revision */
            deliver_and_wake(c);
            return;
        }
    }
    if (c->revision_count == SYS_CAP_SLOTS) {
        sv_die("bug: more REVISION events pending than a cell has handles");
    }
    c->revision_handle[c->revision_count] = handle;
    c->revision_generation[c->revision_count] = generation;
    c->revision_count++;
    deliver_and_wake(c);
}

void cell_input(struct cell* c, const struct sys_input* r) {
    if (c->state == CELL_DONE) {
        return;
    }
    if (r->kind == SYS_INPUT_MOVE) {
        c->input_move = *r;
        c->input_move_pending = 1;
    } else {
        if (c->input_head - c->input_tail == SYS_INPUT_QUEUE) {
            c->input_tail++; /* the oldest goes: the holder is too slow */
            c->input_dropped++;
        }
        c->input_queue[c->input_head % SYS_INPUT_QUEUE] = *r;
        c->input_head++;
    }
    deliver_and_wake(c);
}

uint64_t cell_input_dropped(const struct cell* c) {
    return c->input_dropped;
}

void cell_frame(struct cell* c, uint64_t frame, uint64_t when_ns) {
    if (c->state == CELL_DONE) {
        return;
    }
    c->frame_pending = frame;
    c->frame_pending_ns = when_ns;
    deliver_and_wake(c);
}

/* WAIT: completes with the number of unread events when the CQ is not
 * empty: 1, with the result set. Otherwise the cell waits: 0, the slot
 * stays pending. A bad argument: the error. */
static int64_t op_wait(struct cell* c, const struct sys_slot* s, volatile struct sys_slot* slot) {
    if ((s->a | s->b | s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    uint32_t unread = c->cq_head - c->ring->cq_tail;
    if (unread == 0) {
        c->state = CELL_WAITING;
        return 0;
    }
    slot->result = (int64_t)unread;
    return 1;
}

/* CAP_DROP: the slot is retired; the handle is invalid from now on. A
 * Memory mapping made from it stays (nothing is unmapped in M1). */
static int64_t op_cap_drop(struct cell* c, const struct sys_slot* s) {
    if ((s->b | s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    struct cap* k = cap_lookup(&c->caps, s->a, 0);
    if (k == NULL) {
        return SYS_E_INVALID;
    }
    /* Its mappings go with it: the cell's entries pointing at them fault
     * from now on, as cell/sys.h says. */
    if (object_at(k->object)->kind == SYS_OBJ_SPACE) {
        space_release_cap(c, (uint32_t)(k - c->caps.slots));
    } else if (k->mapped_ipa != 0) {
        if (vm_unmap(&c->vm, k->memslot) < 0) {
            sv_die("cannot unmap a Memory object");
        }
    }
    cap_drop(k);
    return 0;
}

/* ---- The Display (docs/m4.md 2) ---------------------------------------- */

/* DISPLAY_INFO: the mode and the last frame shown, at b. */
static int64_t op_display_info(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    if (cap_lookup(&c->caps, s->a, SYS_OBJ_DISPLAY) == NULL) {
        return SYS_E_INVALID;
    }
    if (!cell_in_ram(s->b, sizeof(struct sys_display_info))) {
        return SYS_E_BOUNDS;
    }
    const struct display_mode* m = display_mode();
    struct sys_display_info    info;
    memset(&info, 0, sizeof info);
    info.w = m->w;
    info.h = m->h;
    info.pitch = m->pitch;
    info.format = SYS_DISPLAY_XRGB8888;
    info.period_ns = m->period_ns;
    info.frame = display_frame(&info.frame_ns);
    memcpy(cell_ram_at(c, s->b), &info, sizeof info);
    return 0;
}

/* DISPLAY_MAP: frame buffer b in the window region as a writable memslot,
 * the way MEM_MAP maps a Memory object; its size and rights at c. */
static int64_t op_display_map(struct cell* c, const struct sys_slot* s) {
    if ((s->d | s->e | s->f) != 0 || s->b > 1) {
        return SYS_E_INVALID;
    }
    struct cap* cap = cap_lookup(&c->caps, s->a, SYS_OBJ_DISPLAY);
    if (cap == NULL) {
        return SYS_E_INVALID;
    }
    if ((cap->rights & SYS_RIGHT_WRITE) == 0) {
        return SYS_E_RIGHTS;
    }
    if (!cell_in_ram(s->c, sizeof(struct sys_mem_info))) {
        return SYS_E_BOUNDS;
    }
    uint32_t b = (uint32_t)s->b;
    uint64_t span = display_buffer_size();
    if (c->display_ipa[b] == 0) {
        if (span > SYS_WINDOW_IPA + SYS_WINDOW_SIZE - c->window_next) {
            return SYS_E_FULL;
        }
        if (vm_map(&c->vm, c->next_memslot, c->window_next, span, display_buffer(b), 1) < 0) {
            sv_die("cannot map a frame buffer into a cell");
        }
        c->display_ipa[b] = c->window_next;
        c->display_memslot[b] = c->next_memslot;
        c->window_next += span;
        c->next_memslot++;
    }
    struct sys_mem_info info = { .size = span, .rights = SYS_RIGHT_READ | SYS_RIGHT_WRITE };
    memcpy(cell_ram_at(c, s->c), &info, sizeof info);
    return (int64_t)c->display_ipa[b];
}

/* DISPLAY_PRESENT: buffer b at the next vblank; one present in flight. */
static int64_t op_display_present(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0 || s->b > 1) {
        return SYS_E_INVALID;
    }
    struct cap* cap = cap_lookup(&c->caps, s->a, SYS_OBJ_DISPLAY);
    if (cap == NULL) {
        return SYS_E_INVALID;
    }
    if ((cap->rights & SYS_RIGHT_WRITE) == 0) {
        return SYS_E_RIGHTS;
    }
    if (display_busy()) {
        return SYS_E_FULL;
    }
    return (int64_t)display_present((uint32_t)s->b);
}

/* INPUT_WRITE (docs/m6.md 4): c records at b, each checked whole before
 * any is taken, so that a bad one refuses them all; then each in order,
 * stamped with the clock, a move setting the pointer and the rest taking
 * it, to the Input's holder as a device's would go. */
static int64_t op_input_write(struct cell* c, const struct sys_slot* s) {
    if ((s->d | s->e | s->f) != 0 || s->c == 0 || s->c > SYS_INPUT_WRITE_MAX) {
        return SYS_E_INVALID;
    }
    struct cap* k = cap_lookup(&c->caps, s->a, SYS_OBJ_INPUT);
    if (k == NULL) {
        return SYS_E_INVALID;
    }
    if ((k->rights & SYS_RIGHT_WRITE) == 0) {
        return SYS_E_RIGHTS;
    }
    if (!cell_in_ram(s->b, s->c * sizeof(struct sys_input))) {
        return SYS_E_BOUNDS;
    }
    struct sys_input           records[SYS_INPUT_WRITE_MAX];
    const struct display_mode* mode = display_mode();
    memcpy(records, cell_ram_at(c, s->b), s->c * sizeof records[0]); /* a copy: untrusted */
    for (uint64_t i = 0; i < s->c; i++) { /* Bound: SYS_INPUT_WRITE_MAX */
        const struct sys_input* r = &records[i];
        if (r->reserved != 0 || r->time_ns != 0) {
            return SYS_E_INVALID;
        }
        switch (r->kind) {
            case SYS_INPUT_MOVE:
                if (r->code != 0 || r->value != 0 || r->x < 0 || r->y < 0
                    || r->x >= (int32_t)mode->w || r->y >= (int32_t)mode->h)
                {
                    return SYS_E_INVALID;
                }
                break;
            case SYS_INPUT_BUTTON:
                if (r->code < SYS_BUTTON_LEFT || r->code > SYS_BUTTON_RIGHT
                    || (r->value != 0 && r->value != 1))
                {
                    return SYS_E_INVALID;
                }
                break;
            case SYS_INPUT_WHEEL:
                if (r->code > 1 || r->value == 0) {
                    return SYS_E_INVALID;
                }
                break;
            case SYS_INPUT_KEY:
                if (r->code == 0 || r->code > 0x2ff || r->value < 0 || r->value > 2) {
                    return SYS_E_INVALID;
                }
                break;
            default: return SYS_E_INVALID;
        }
    }
    for (uint64_t i = 0; i < s->c; i++) { /* Bound: SYS_INPUT_WRITE_MAX */
        struct sys_input* r = &records[i];
        if (r->kind == SYS_INPUT_MOVE) {
            input_pointer_set(r->x, r->y);
        } else {
            input_pointer(&r->x, &r->y);
        }
        r->time_ns = sv_now_ns();
        input_inject(r);
    }
    return (int64_t)s->c;
}

/* CELL_START (docs/m6.md 5): the image in a Memory object the cell holds
 * with READ, its name copied out of the cell's RAM a byte at a time up to
 * the NUL, each checked; sv_cell_start does the rest. */
static int64_t op_cell_start(struct cell* c, const struct sys_slot* s) {
    if (s->f != 0 || (s->e & ~(uint64_t)SYS_CELL_CLIENT) != 0) {
        return SYS_E_INVALID;
    }
    struct cap* sys = cap_lookup(&c->caps, s->a, SYS_OBJ_SYSTEM);
    struct cap* mem = cap_lookup(&c->caps, s->b, SYS_OBJ_MEMORY);
    if (sys == NULL || mem == NULL) {
        return SYS_E_INVALID;
    }
    if ((sys->rights & SYS_RIGHT_WRITE) == 0 || (mem->rights & SYS_RIGHT_READ) == 0) {
        return SYS_E_RIGHTS;
    }
    struct object* image = object_at(mem->object);
    if (s->c == 0 || s->c > image->size) {
        return SYS_E_INVALID;
    }
    char name[SYS_BOOT_PATH_MAX];
    for (uint64_t i = 0;; i++) { /* Bound: SYS_BOOT_PATH_MAX bytes, each inside RAM */
        if (i == sizeof name) {
            return SYS_E_INVALID; /* no NUL within the limit */
        }
        if (!cell_in_ram(s->d + i, 1)) {
            return SYS_E_BOUNDS;
        }
        name[i] = (char)*cell_ram_at(c, s->d + i);
        if (name[i] == 0) {
            if (i == 0) {
                return SYS_E_INVALID; /* an empty name */
            }
            break;
        }
    }
    return sv_cell_start(image->host, s->c, name, (uint32_t)s->e);
}

/* CELL_STOP (docs/m6.md 5): by the System's holder of WRITE. */
static int64_t op_cell_stop(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    struct cap* sys = cap_lookup(&c->caps, s->a, SYS_OBJ_SYSTEM);
    if (sys == NULL) {
        return SYS_E_INVALID;
    }
    if ((sys->rights & SYS_RIGHT_WRITE) == 0) {
        return SYS_E_RIGHTS;
    }
    return sv_cell_stop(s->b);
}

/* INSPECT (docs/m6.md 6): the records of what d names, into the cell's
 * buffer at b, by the System's holder of READ. */
static int64_t op_inspect(struct cell* c, const struct sys_slot* s) {
    if (s->f != 0) {
        return SYS_E_INVALID;
    }
    struct cap* k = cap_lookup(&c->caps, s->a, SYS_OBJ_SYSTEM);
    if (k == NULL) {
        return SYS_E_INVALID;
    }
    if ((k->rights & SYS_RIGHT_READ) == 0) {
        return SYS_E_RIGHTS;
    }
    if (s->c == 0 || !cell_in_ram(s->b, s->c)) {
        return SYS_E_BOUNDS;
    }
    uint8_t* dst = cell_ram_at(c, s->b);
    switch (s->d) {
        case SYS_INSPECT_CELLS:  return s->e != 0 ? SYS_E_INVALID : inspect_cells(dst, s->c);
        case SYS_INSPECT_CAPS:   return inspect_caps(s->e, dst, s->c);
        case SYS_INSPECT_SPACES: return s->e != 0 ? SYS_E_INVALID : inspect_spaces(dst, s->c);
        default:                 return SYS_E_INVALID;
    }
}

/* HALT (docs/m6.md 2): the run ends now, as when every cell has exited,
 * by the gateway's word. Does not return. */
static int64_t op_halt(struct cell* c, const struct sys_slot* s) {
    if ((s->b | s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    struct cap* k = cap_lookup(&c->caps, s->a, SYS_OBJ_SYSTEM);
    if (k == NULL) {
        return SYS_E_INVALID;
    }
    if ((k->rights & SYS_RIGHT_WRITE) == 0) {
        return SYS_E_RIGHTS;
    }
    cell_out_flush(c);
    say(c, "halt\n");
    sv_halt();
}

/* Every op defines a subset of a..f; the rest must be zero (cell/sys.h). */
static int64_t dispatch(struct cell* c, const struct sys_slot* s) {
    if (s->flags != 0 && s->op != SYS_OP_COMMIT) { /* COMMIT checks its own */
        return SYS_E_INVALID;
    }
    switch (s->op) {
        case SYS_OP_NOP:
            if ((s->a | s->b | s->c | s->d | s->e | s->f) != 0) {
                return SYS_E_INVALID;
            }
            return 0;
        case SYS_OP_WRITE:
            if ((s->c | s->d | s->e | s->f) != 0) {
                return SYS_E_INVALID;
            }
            if (!cell_in_ram(s->a, s->b)) {
                return SYS_E_BOUNDS;
            }
            return cell_out(c, cell_ram_at(c, s->a), s->b);
        case SYS_OP_EXIT:
            if ((s->b | s->c | s->d | s->e | s->f) != 0) {
                return SYS_E_INVALID;
            }
            return op_exit(c, s);
        case SYS_OP_CLOCK:
            if ((s->a | s->b | s->c | s->d | s->e | s->f) != 0) {
                return SYS_E_INVALID;
            }
            return (int64_t)sv_now_ns();
        case SYS_OP_TIME:
            if ((s->a | s->b | s->c | s->d | s->e | s->f) != 0) {
                return SYS_E_INVALID;
            }
            return (int64_t)sv_wall_ns();
        case SYS_OP_PANIC:
            if ((s->b | s->c | s->d | s->e | s->f) != 0) {
                cell_dead(c, "PANIC with nonzero unused arguments");
            }
            return op_panic(c, s);
        case SYS_OP_MEM_CREATE:      return op_mem_create(c, s);
        case SYS_OP_MEM_MAP:         return op_mem_map(c, s);
        case SYS_OP_CHANNEL_CREATE:  return op_channel_create(c, s);
        case SYS_OP_MSG_SEND:        return op_msg_send(c, s);
        case SYS_OP_CAP_DROP:        return op_cap_drop(c, s);
        case SYS_OP_SPACE_CREATE:    return space_op_create(c, s);
        case SYS_OP_SPACE_OPEN:      return space_op_open(c, s);
        case SYS_OP_SPACE_MAP:       return space_op_map(c, s);
        case SYS_OP_SPACE_GROW:      return space_op_grow(c, s);
        case SYS_OP_COMMIT:          return space_op_commit(c, s);
        case SYS_OP_DISPLAY_INFO:    return op_display_info(c, s);
        case SYS_OP_DISPLAY_MAP:     return op_display_map(c, s);
        case SYS_OP_DISPLAY_PRESENT: return op_display_present(c, s);
        case SYS_OP_HALT:            return op_halt(c, s);
        case SYS_OP_INPUT_WRITE:     return op_input_write(c, s);
        case SYS_OP_CELL_START:      return op_cell_start(c, s);
        case SYS_OP_CELL_STOP:       return op_cell_stop(c, s);
        case SYS_OP_INSPECT:         return op_inspect(c, s);
        default:                     return SYS_E_UNSUPPORTED;
    }
}

static uint32_t ring_next(uint32_t pos) {
    return (pos + 1 == SYS_RING_SLOT_COUNT) ? 0 : pos + 1;
}

/* Serves the pending slots in order and publishes the tail. The vCPU is
 * stopped while this runs, so the ring cannot change under us; each slot is
 * still copied out before validation. Serving stops at a WAIT with an empty
 * CQ (the cell waits, tail at that slot) and after an EXIT (the cell is
 * done). */
static void serve(struct cell* c) {
    if (!sv_locked()) {
        sv_die("bug: a drain without the lock");
    }
    volatile struct sys_ring* ring = c->ring;
    uint32_t                  head = ring->head;
    if (head >= SYS_RING_SLOT_COUNT) {
        cell_dead(c, "ring head out of range");
    }
    if (ring->tail != c->ring_tail) {
        cell_dead(c, "cell wrote ring tail");
    }
    if (ring->cq_head != c->cq_head) {
        cell_dead(c, "cell wrote cq_head");
    }
    deliver(c); /* the cell may have released CQ entries since its last doorbell */
    uint32_t pos = c->ring_tail;
    uint32_t n = head >= pos ? head - pos : head + SYS_RING_SLOT_COUNT - pos;
    for (uint32_t i = 0; i < n; i++) {
        volatile struct sys_slot* slot = &ring->slots[pos];
        struct sys_slot           s;
        s.op = slot->op;
        s.flags = slot->flags;
        s.a = slot->a;
        s.b = slot->b;
        s.c = slot->c;
        s.d = slot->d;
        s.e = slot->e;
        s.f = slot->f;
        s.result = 0;
        if (s.op == SYS_OP_WAIT && s.flags == 0) {
            int64_t r = op_wait(c, &s, slot);
            if (r == 0) {
                break; /* waiting: this slot completes when an event arrives */
            }
            if (r < 0) {
                slot->result = r;
            }
        } else {
            slot->result = dispatch(c, &s);
        }
        pos = ring_next(pos);
        if (c->state == CELL_DONE) {
            break;
        }
    }
    c->ring_tail = pos;
    ring->tail = pos;
    __asm__ volatile("dmb ish" ::: "memory"); /* results and tail before the vCPU resumes */
}

/* The doorbell: something must be pending. */
static void cell_drain(struct cell* c) {
    if (c->ring->head == c->ring_tail) {
        cell_dead(c, "doorbell with nothing pending");
    }
    serve(c);
}

/* An access, outside the doorbell, to an IPA with no memory the cell may
 * access that way: a store to a space window closed by sv (docs/m2.md 3),
 * which opens and the cell goes on; a load from a window of its own that
 * another cell's commit was remapping at that moment (docs/m3.md 4), which
 * completes from the block's pages now that the lock is ours; or the
 * cell's death. data is the store's bytes when the host decoded it, NULL
 * when the access runs again. */
static void cell_access(struct cell* c, const struct vm_exit* e, const uint8_t* data) {
    if (e->is_write) {
        if (space_store(c, e->addr, data, data == NULL ? 0 : e->len) == 0) {
            return;
        }
    } else if (e->kind == VM_EXIT_FAULT) {
        if (space_load(c, e->addr, NULL, 0) == 0) {
            return; /* the window is mapped again: the load runs again */
        }
    } else {
        uint8_t bytes[8];
        if (space_load(c, e->addr, bytes, e->len) == 0) {
            vm_load_reply(&c->vm, bytes, e->len);
            return;
        }
    }
    say(c, e->kind == VM_EXIT_MMIO ? "MMIO " : "data abort, not decoded, ");
    print_str(SV_STDERR, e->is_write ? "store" : "load");
    print_str(SV_STDERR, " at ");
    print_hex(SV_STDERR, e->addr);
    if (e->kind == VM_EXIT_MMIO) {
        print_str(SV_STDERR, " len ");
        print_u64(SV_STDERR, e->len);
    }
    print_str(SV_STDERR, "\n");
    if (e->is_write && e->addr >= SYS_WINDOW_IPA && e->addr < c->window_next) {
        cell_dead(c, "write to a read-only mapping");
    }
    if (e->is_write && e->addr >= SYS_SPACE_WINDOW_IPA
        && e->addr - SYS_SPACE_WINDOW_IPA < (uint64_t)SYS_SPACE_WINDOWS * SYS_BLOCK_SIZE)
    {
        cell_dead(c, "write to a space window the cell may not write");
    }
    cell_dead(c, "access outside RAM, the doorbell and the mappings");
}

/* The cell's thread (docs/m3.md 1, 2): the lock is held except around
 * KVM_RUN and the sleep of a WAIT. A cell woken by an event first finishes
 * the drain that stopped at its WAIT: the event is there now, or it sleeps
 * again. The wake counter is read under the lock and handed to the futex,
 * so a wake between the read and the sleep is not lost. */
static _Noreturn void cell_thread(struct cell* c) {
    sv_lock();
    /* Bound: each turn is one KVM_RUN or one sleep; the thread is the
     * slot's, and sleeps while the slot is free (docs/m6.md 5). */
    for (;;) {
        if (c->stopping && (c->state == CELL_RUNNABLE || c->state == CELL_WAITING)) {
            c->stopping = 0; /* CELL_STOP: as an exit, by the gateway's word */
            cell_out_flush(c);
            say(c, "stopped\n");
            cell_finish(c, SYS_EXIT_STOPPED, 0);
        }
        if (c->state == CELL_RUNNABLE && c->ring->head != c->ring_tail) {
            serve(c);
        }
        if (c->state == CELL_DONE) {
            sv_cell_stopped(); /* the run goes on without this cell, or ends here */
            c->state = CELL_FREE;
            continue;
        }
        if (c->state == CELL_WAITING || c->state == CELL_FREE) {
            uint32_t seen = c->wake;
            if (c->state == CELL_WAITING) {
                sv_cell_stopped(); /* a due flush may wake this cell; a deadlock ends the run */
            }
            if (c->state == CELL_WAITING || c->state == CELL_FREE) {
                sv_unlock();
                (void)linux_futex_wait(&c->wake, seen); /* 0 or -EAGAIN: woken, or never asleep */
                sv_lock();
            }
            continue;
        }
        sv_unlock();
        struct vm_exit e;
        vm_run(&c->vm, &e);
        sv_lock();
        c->exit_count++;
        switch (e.kind) {
            case VM_EXIT_MMIO:
                if (e.addr >= SYS_DOORBELL_IPA && e.addr < SYS_DOORBELL_IPA + SYS_DOORBELL_SIZE) {
                    if (e.is_write) {
                        cell_drain(c);
                    }
                    break; /* a load from the doorbell page reads as zero */
                }
                cell_access(c, &e, e.data);
                break;
            case VM_EXIT_FAULT:        cell_access(c, &e, NULL); break;
            case VM_EXIT_INTR:         break; /* a stop's kick, seen at the top; else run again */
            case VM_EXIT_SYSTEM_EVENT: cell_dead(c, "system event");
            case VM_EXIT_FAILED:       cell_dead(c, "the vCPU could not be run");
        }
    }
}

static void cell_thread_entry(void* arg) {
    cell_thread(arg);
}

/* 64 KiB each: sv keeps its big buffers static, and its deepest path, a
 * commit through the store, uses a few KiB of stack. */
#define THREAD_STACK_SIZE 65536
static uint8_t thread_stacks[SYS_CELLS_MAX][THREAD_STACK_SIZE] __attribute__((aligned(16)));

void cell_thread_start(struct cell* c) {
    uint64_t flags = LINUX_CLONE_VM | LINUX_CLONE_FS | LINUX_CLONE_FILES | LINUX_CLONE_SIGHAND
                   | LINUX_CLONE_THREAD | LINUX_CLONE_SYSVSEM | LINUX_CLONE_SETTLS;
    int64_t  r = linux_clone_thread(
        flags, thread_stacks[c->index] + THREAD_STACK_SIZE, 1 + c->index, cell_thread_entry, c);
    if (r < 0) {
        sv_die("clone failed");
    }
    c->tid = r;
    c->has_thread = 1;
}

void cell_wake(struct cell* c) {
    if (!sv_locked()) {
        sv_die("bug: a wake without the lock");
    }
    c->wake++;
    if (linux_futex_wake(&c->wake, 1) < 0) {
        sv_die("futex wake failed");
    }
}
