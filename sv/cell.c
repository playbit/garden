/* sv/cell.c: see sv/cell.h. The ring protocol is in cell/sys.h and idea.md
 * section 4, "Protocol"; the ops in cell/sys.h and docs/m1.md 2.3.
 * Everything read from a cell's RAM is untrusted input: every IPA is bounds
 * checked, every op validated, every unknown value rejected. */
#include "sv/cell.h"

#include "sv/mem.h"
#include "sv/print.h"
#include "sv/linux.h"
#include "sv/sv.h"

/* "sv: cell N: " and what follows. */
static void say(const struct cell* c, const char* what) {
    print_str(SV_STDERR, "sv: cell ");
    print_u64(SV_STDERR, c->index);
    print_str(SV_STDERR, ": ");
    print_str(SV_STDERR, what);
}

/* The cell did something it may not do. Registers, then out: a cell's
 * fault ends the run (docs/m1.md 1.2). */
static _Noreturn void cell_dead(struct cell* c, const char* why) {
    say(c, "terminated: ");
    print_str(SV_STDERR, why);
    print_str(SV_STDERR, "\n");
    vm_dump_regs(&c->vm);
    sv_exit(SV_EXIT_CELL_DEAD);
}

/* Is [ipa, ipa + len) inside the cell's RAM? Overflow-safe. */
static int in_ram(uint64_t ipa, uint64_t len) {
    if (ipa < SYS_CELL_RAM_IPA) {
        return 0;
    }
    uint64_t off = ipa - SYS_CELL_RAM_IPA;
    if (off > SYS_CELL_RAM_SIZE) {
        return 0;
    }
    return len <= SYS_CELL_RAM_SIZE - off;
}

static uint8_t* ram_at(struct cell* c, uint64_t ipa) {
    return c->ram + (ipa - SYS_CELL_RAM_IPA);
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
    struct sys_boot_info* boot = (struct sys_boot_info*)ram_at(c, SYS_BOOT_INFO_IPA);
    boot->magic = SYS_BOOT_MAGIC;
    boot->ram_ipa = SYS_CELL_RAM_IPA;
    boot->ram_size = SYS_CELL_RAM_SIZE;
    boot->ring_ipa = SYS_RING_IPA;
    boot->ring_size = SYS_RING_SIZE;
    boot->doorbell_ipa = SYS_DOORBELL_IPA;
    boot->reserved[0] = 0;
    boot->reserved[1] = 0;
    c->ring = (volatile struct sys_ring*)ram_at(c, SYS_RING_IPA);
    c->ring->magic = SYS_RING_MAGIC;
    c->ring->slot_count = SYS_RING_SLOT_COUNT;
    c->ring->head = 0;
    c->ring->tail = 0;
    c->ring_tail = 0;
}

void cell_create(struct cell* c, uint32_t index, const char* path) {
    memset(c, 0, sizeof *c);
    c->index = index;
    c->path = path;
    c->state = CELL_RUNNABLE;
    c->next_memslot = 1;
    c->window_next = SYS_WINDOW_IPA;
    cap_table_init(&c->caps);
    if (vm_create(&c->vm) < 0) {
        sv_exit(SV_EXIT_SV_ERROR);
    }
    if (vm_map_ram(&c->vm, SYS_CELL_RAM_IPA, SYS_CELL_RAM_SIZE, &c->ram) < 0) {
        sv_exit(SV_EXIT_SV_ERROR);
    }
    load_image(c);
    write_boot_state(c);
    if (vm_vcpu_create(&c->vm) < 0) {
        sv_exit(SV_EXIT_SV_ERROR);
    }
    if (vm_set_entry(&c->vm, SYS_CELL_ENTRY_IPA, SYS_BOOT_INFO_IPA) < 0) {
        sv_exit(SV_EXIT_SV_ERROR);
    }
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

/* EXIT: the summary line; the cell is done and is not run again. Its slots
 * after this one are never served. */
static int64_t op_exit(struct cell* c, const struct sys_slot* s) {
    int64_t  code = (int64_t)s->a;
    uint64_t wall_ns = sv_now_ns() - sv_start_ns;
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
    c->state = CELL_DONE;
    c->exit_code = code;
    return 0;
}

static _Noreturn void op_panic(struct cell* c, const struct sys_slot* s) {
    if (!in_ram(s->a, SYS_FAULT_SIZE)) {
        cell_dead(c, "PANIC record out of bounds");
    }
    struct sys_fault f;
    memcpy(&f, ram_at(c, s->a), sizeof f); /* a copy: the cell's memory is untrusted */
    print_fault(c, &f);
    sv_exit(SV_EXIT_CELL_DEAD);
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
    if (!in_ram(s->b, sizeof(struct sys_mem_info))) {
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
        c->window_next += span;
        c->next_memslot++;
    }
    struct sys_mem_info info = { .size = o->size, .rights = cap->rights };
    memcpy(ram_at(c, s->b), &info, sizeof info);
    return (int64_t)cap->mapped_ipa;
}

/* WAIT's arguments: 0 when the cell may stop on this slot, else the error
 * the slot completes with at once. No Channel exists yet (M1 step 6), so
 * only "any endpoint" is accepted, and nothing will ever arrive. */
static int64_t op_wait_check(const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    if (s->a != 0) {
        return SYS_E_INVALID;
    }
    if (!in_ram(s->b, sizeof(struct sys_event))) {
        return SYS_E_BOUNDS;
    }
    return 0;
}

/* Every op defines a subset of a..f; the rest must be zero (cell/sys.h). */
static int64_t dispatch(struct cell* c, const struct sys_slot* s) {
    if (s->flags != 0) {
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
            if (!in_ram(s->a, s->b)) {
                return SYS_E_BOUNDS;
            }
            if (write_all(SV_STDOUT, ram_at(c, s->a), s->b) < 0) {
                return SYS_E_IO;
            }
            return (int64_t)s->b;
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
        case SYS_OP_PANIC:
            if ((s->b | s->c | s->d | s->e | s->f) != 0) {
                cell_dead(c, "PANIC with nonzero unused arguments");
            }
            op_panic(c, s);
        case SYS_OP_MEM_CREATE: return op_mem_create(c, s);
        case SYS_OP_MEM_MAP:    return op_mem_map(c, s);
        default:                return SYS_E_UNSUPPORTED;
    }
}

static uint32_t ring_next(uint32_t pos) {
    return (pos + 1 == SYS_RING_SLOT_COUNT) ? 0 : pos + 1;
}

/* The doorbell: serve the pending slots in order, then publish tail. The
 * vCPU is stopped while this runs, so the ring cannot change under us; each
 * slot is still copied out before validation. Serving stops at a WAIT whose
 * arguments are good (the cell stops with its tail at that slot) and after
 * an EXIT (the cell is done). */
static void cell_drain(struct cell* c) {
    volatile struct sys_ring* ring = c->ring;
    uint32_t                  head = ring->head;
    if (head >= SYS_RING_SLOT_COUNT) {
        cell_dead(c, "ring head out of range");
    }
    if (ring->tail != c->ring_tail) {
        cell_dead(c, "cell wrote ring tail");
    }
    uint32_t tail = c->ring_tail;
    uint32_t n = head >= tail ? head - tail : head + SYS_RING_SLOT_COUNT - tail;
    if (n == 0) {
        cell_dead(c, "doorbell with nothing pending");
    }
    uint32_t pos = tail;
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
            int64_t err = op_wait_check(&s);
            if (err == 0) {
                c->state = CELL_WAITING; /* this slot completes when a message arrives */
                break;
            }
            slot->result = err;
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

void cell_run(struct cell* c) {
    /* Bound: each iteration is one KVM_RUN; it ends at the first timer tick
     * (VM_EXIT_INTR), WAIT or EXIT. A cell that only computes runs until the
     * tick. */
    for (;;) {
        struct vm_exit e;
        vm_run(&c->vm, &e);
        c->exit_count++;
        switch (e.kind) {
            case VM_EXIT_MMIO:
                if (e.addr >= SYS_DOORBELL_IPA && e.addr < SYS_DOORBELL_IPA + SYS_DOORBELL_SIZE) {
                    if (e.is_write) {
                        cell_drain(c);
                        if (c->state != CELL_RUNNABLE) {
                            return;
                        }
                    }
                    break; /* a load from the doorbell page reads as zero */
                }
                say(c, "MMIO ");
                print_str(SV_STDERR, e.is_write ? "store" : "load");
                print_str(SV_STDERR, " at ");
                print_hex(SV_STDERR, e.addr);
                print_str(SV_STDERR, " len ");
                print_u64(SV_STDERR, e.len);
                print_str(SV_STDERR, "\n");
                if (e.addr >= SYS_WINDOW_IPA && e.addr < c->window_next) {
                    cell_dead(c, "write to a read-only mapping");
                }
                cell_dead(c, "access outside RAM, the doorbell and the mappings");
            case VM_EXIT_INTR:         return; /* the timeslice is over */
            case VM_EXIT_SYSTEM_EVENT: cell_dead(c, "system event");
            case VM_EXIT_FAILED:       cell_dead(c, "the vCPU could not be run");
        }
    }
}
