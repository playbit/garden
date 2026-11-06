/* sv/main.c: the supervisor. idea.md section 4, "sv"; docs/m1.md 1.2.
 *
 *   sv <image.bin>
 *
 * Loads one cell image at SYS_CELL_RAM_IPA, writes the boot info and the
 * ring header, boots one vCPU at the image and serves the ring on every
 * doorbell until the cell exits or dies.
 *
 * As PID 1 of the Garden image it is init: the image path comes from the
 * kernel command line (the kernel passes the words it does not recognise as
 * arguments, key=value words as environment); with share=<tag> in the
 * environment it first mounts that virtio-fs share at /garden. Init never
 * returns: every way out powers the machine off, and the result of a run is
 * what was printed. With no image it says so and powers off. One cell at a
 * time until the scheduler (M1 step 5).
 *
 * Everything read from the cell's RAM is untrusted: every IPA is bounds
 * checked, every op validated, every unknown value rejected.
 *
 * Exit status when not init: the cell's EXIT code (0..255); 1 when the cell
 * faulted, broke the protocol or could not be run; 2 when sv itself could
 * not start.
 */
#include "cell/sys.h"
#include "sv/cap.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/linux.h"
#include "sv/vm.h"

#define EXIT_CELL_DEAD 1
#define EXIT_SV_ERROR  2

static struct vm                 vm;
static uint8_t*                  ram;        /* host view of the cell's RAM */
static volatile struct sys_ring* ring;       /* inside ram, at SYS_RING_IPA */
static uint32_t                  ring_tail;  /* sv's own tail; the cell may not write it */
static uint64_t                  exit_count; /* vCPU exits of every kind */
static uint64_t                  start_ns;
static int                       is_init;                      /* PID 1 of the Garden image */
static struct cap_table          caps;                         /* this cell's capabilities */
static uint32_t                  next_memslot = 1;             /* 0 is RAM; one per MEM_MAP */
static uint64_t                  window_next = SYS_WINDOW_IPA; /* next free IPA in the window */

/* Every way out. Init never returns (the kernel panics if it does): the
 * machine powers off and the result of a run is what was printed. */
static _Noreturn void sv_exit(int64_t code) {
    if (is_init) {
        (void)linux_reboot_power_off();
        print_str(SV_STDERR, "sv: reboot(POWER_OFF) returned\n");
    }
    linux_exit_group(code);
}

static _Noreturn void die(const char* msg) {
    print_str(SV_STDERR, "sv: ");
    print_str(SV_STDERR, msg);
    print_str(SV_STDERR, "\n");
    sv_exit(EXIT_SV_ERROR);
}

/* The cell did something it may not do. Registers, then out. */
static _Noreturn void cell_dead(const char* why) {
    print_str(SV_STDERR, "sv: cell terminated: ");
    print_str(SV_STDERR, why);
    print_str(SV_STDERR, "\n");
    vm_dump_regs(&vm);
    sv_exit(EXIT_CELL_DEAD);
}

static uint64_t now_ns(void) {
    struct linux_timespec ts;
    int64_t               r = linux_clock_gettime(LINUX_CLOCK_MONOTONIC, &ts);
    if (r < 0) {
        die("clock_gettime failed");
    }
    return (uint64_t)ts.sec * 1000000000u + (uint64_t)ts.nsec;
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

static uint8_t* ram_at(uint64_t ipa) {
    return ram + (ipa - SYS_CELL_RAM_IPA);
}

static void load_image(const char* path) {
    int64_t fd = linux_openat(LINUX_AT_FDCWD, path, LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (fd < 0) {
        die("cannot open the image");
    }
    /* The image must stay below the boot info page; .bss and the stack live
     * above the image and are the linker script's problem (cell/cell.ld). */
    const uint64_t max = SYS_BOOT_INFO_IPA - SYS_CELL_RAM_IPA;
    uint64_t       n = 0;
    /* Bound: every iteration adds at least one byte to n <= max or stops. */
    while (n < max) {
        int64_t r = linux_read(fd, ram + n, max - n);
        if (r == -LINUX_EINTR) {
            continue;
        }
        if (r < 0) {
            die("cannot read the image");
        }
        if (r == 0) {
            break;
        }
        n += (uint64_t)r;
    }
    if (n == max) {
        uint8_t probe;
        if (linux_read(fd, &probe, 1) != 0) {
            die("the image does not fit below the boot info page");
        }
    }
    if (n == 0) {
        die("the image is empty");
    }
    print_str(SV_STDERR, "sv: loaded ");
    print_u64(SV_STDERR, n);
    print_str(SV_STDERR, " bytes at ");
    print_hex(SV_STDERR, SYS_CELL_RAM_IPA);
    print_str(SV_STDERR, "\n");
}

/* What the cell's cell_init checks (cell/hcall.c). */
static void write_boot_state(void) {
    struct sys_boot_info* boot = (struct sys_boot_info*)ram_at(SYS_BOOT_INFO_IPA);
    boot->magic = SYS_BOOT_MAGIC;
    boot->ram_ipa = SYS_CELL_RAM_IPA;
    boot->ram_size = SYS_CELL_RAM_SIZE;
    boot->ring_ipa = SYS_RING_IPA;
    boot->ring_size = SYS_RING_SIZE;
    boot->doorbell_ipa = SYS_DOORBELL_IPA;
    boot->reserved[0] = 0;
    boot->reserved[1] = 0;
    ring = (volatile struct sys_ring*)ram_at(SYS_RING_IPA);
    ring->magic = SYS_RING_MAGIC;
    ring->slot_count = SYS_RING_SLOT_COUNT;
    ring->head = 0;
    ring->tail = 0;
    ring_tail = 0;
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

static void print_fault(const struct sys_fault* f) {
    print_str(SV_STDERR, "sv: cell fault: ");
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

static _Noreturn void op_exit(const struct sys_slot* s) {
    int64_t  code = (int64_t)s->a;
    uint64_t wall_ns = now_ns() - start_ns;
    print_str(SV_STDERR, "sv: cell exit ");
    print_i64(SV_STDERR, code);
    print_str(SV_STDERR, ": exits=");
    print_u64(SV_STDERR, exit_count);
    print_str(SV_STDERR, " wall=");
    print_u64(SV_STDERR, wall_ns / 1000000u);
    print_str(SV_STDERR, " ms\n");
    if (code < 0 || code > 255) {
        print_str(SV_STDERR, "sv: exit code out of range, exiting 255\n");
        sv_exit(255);
    }
    sv_exit(code);
}

static _Noreturn void op_panic(const struct sys_slot* s) {
    if (!in_ram(s->a, SYS_FAULT_SIZE)) {
        cell_dead("PANIC record out of bounds");
    }
    struct sys_fault f;
    memcpy(&f, ram_at(s->a), sizeof f); /* a copy: the cell's memory is untrusted */
    print_fault(&f);
    sv_exit(EXIT_CELL_DEAD);
}

/* MEM_CREATE: a Memory object of a pages from the pool, and a capability to
 * it with READ and WRITE (docs/m1.md 2.3). */
static int64_t op_mem_create(const struct sys_slot* s) {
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
    return cap_alloc(&caps, (uint32_t)object, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
}

/* MEM_MAP: the object behind a becomes visible at an IPA in the window, as a
 * memslot with the capability's rights; size and rights are written at b for
 * the cell runtime. A handle already mapped gets its IPA again. */
static int64_t op_mem_map(const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    struct cap* c = cap_lookup(&caps, s->a, SYS_OBJ_MEMORY);
    if (c == NULL) {
        return SYS_E_INVALID;
    }
    if (!in_ram(s->b, sizeof(struct sys_mem_info))) {
        return SYS_E_BOUNDS;
    }
    struct object* o = object_at(c->object);
    if (c->mapped_ipa == 0) {
        uint64_t span = (o->size + SYS_MEMSLOT_ALIGN - 1) & ~(SYS_MEMSLOT_ALIGN - 1);
        if (span > SYS_WINDOW_IPA + SYS_WINDOW_SIZE - window_next) {
            return SYS_E_FULL;
        }
        int writable = (c->rights & SYS_RIGHT_WRITE) != 0;
        if (vm_map(&vm, next_memslot, window_next, span, o->host, writable) < 0) {
            die("cannot map a Memory object into the cell");
        }
        c->mapped_ipa = window_next;
        window_next += span;
        next_memslot++;
    }
    struct sys_mem_info info = { .size = o->size, .rights = c->rights };
    memcpy(ram_at(s->b), &info, sizeof info);
    return (int64_t)c->mapped_ipa;
}

/* Every op defines a subset of a..f; the rest must be zero (cell/sys.h). */
static int64_t dispatch(const struct sys_slot* s) {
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
            if (write_all(SV_STDOUT, ram_at(s->a), s->b) < 0) {
                return SYS_E_IO;
            }
            return (int64_t)s->b;
        case SYS_OP_EXIT:
            if ((s->b | s->c | s->d | s->e | s->f) != 0) {
                return SYS_E_INVALID;
            }
            op_exit(s);
        case SYS_OP_CLOCK:
            if ((s->a | s->b | s->c | s->d | s->e | s->f) != 0) {
                return SYS_E_INVALID;
            }
            return (int64_t)now_ns();
        case SYS_OP_PANIC:
            if ((s->b | s->c | s->d | s->e | s->f) != 0) {
                cell_dead("PANIC with nonzero unused arguments");
            }
            op_panic(s);
        case SYS_OP_MEM_CREATE: return op_mem_create(s);
        case SYS_OP_MEM_MAP:    return op_mem_map(s);
        default:                return SYS_E_UNSUPPORTED;
    }
}

/* The doorbell: serve every pending slot, then publish tail. The vCPU is
 * stopped while this runs, so the ring cannot change under us; each slot is
 * still copied out before validation. */
static void drain(void) {
    uint32_t head = ring->head;
    if (head >= SYS_RING_SLOT_COUNT) {
        cell_dead("ring head out of range");
    }
    if (ring->tail != ring_tail) {
        cell_dead("cell wrote ring tail");
    }
    uint32_t n = head >= ring_tail ? head - ring_tail : head + SYS_RING_SLOT_COUNT - ring_tail;
    if (n == 0) {
        cell_dead("doorbell with nothing pending");
    }
    uint32_t pos = ring_tail;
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
        slot->result = dispatch(&s);
        pos = (pos + 1 == SYS_RING_SLOT_COUNT) ? 0 : pos + 1;
    }
    ring_tail = head;
    ring->tail = head;
    __asm__ volatile("dmb ish" ::: "memory"); /* results and tail before the vCPU resumes */
}

/* share=<tag> in init's environment: mount that virtio-fs share at /garden
 * (a directory the initramfs carries) before any image is opened, so that
 * images can come from the shared repository (docs/m1.md 1.2, 1.3). */
static void mount_share(const char** envp) {
    static const char key[] = "share=";
    /* Bound: the kernel gives init at most a few dozen variables; 64 is a
     * cap, the NULL is the real end. */
    for (uint64_t i = 0; i < 64 && envp[i] != NULL; i++) {
        const char* e = envp[i];
        uint64_t    k = 0;
        while (k < sizeof key - 1 && e[k] == key[k]) {
            k++;
        }
        if (k != sizeof key - 1) {
            continue;
        }
        const char* tag = e + k;
        if (linux_mount(tag, "/garden", "virtiofs", 0, NULL) < 0) {
            die("cannot mount the share at /garden");
        }
        print_str(SV_STDERR, "sv: mounted share ");
        print_str(SV_STDERR, tag);
        print_str(SV_STDERR, " at /garden\n");
        return;
    }
}

_Noreturn void sv_main(uint64_t* initial_sp);

_Noreturn void sv_main(uint64_t* initial_sp) {
    uint64_t     argc = initial_sp[0];
    const char** argv = (const char**)(initial_sp + 1);
    const char** envp = argv + argc + 1; /* after argv's NULL */
    is_init = linux_getpid() == 1;
    if (is_init) {
        mount_share(envp);
        if (argc == 1) {
            print_str(SV_STDERR, "sv: init: boot ok, no cell image given, powering off\n");
            sv_exit(0);
        }
    }
    if (argc != 2) {
        die(is_init ? "one image at a time until the scheduler (M1 step 5)"
                    : "usage: sv <image.bin>");
    }
    if (vm_create(&vm) < 0) {
        sv_exit(EXIT_SV_ERROR);
    }
    if (vm_map_ram(&vm, SYS_CELL_RAM_IPA, SYS_CELL_RAM_SIZE, &ram) < 0) {
        sv_exit(EXIT_SV_ERROR);
    }
    if (objects_init() < 0) {
        sv_exit(EXIT_SV_ERROR);
    }
    cap_table_init(&caps);
    load_image(argv[1]);
    write_boot_state();
    if (vm_vcpu_create(&vm) < 0) {
        sv_exit(EXIT_SV_ERROR);
    }
    if (vm_set_entry(&vm, SYS_CELL_ENTRY_IPA, SYS_BOOT_INFO_IPA) < 0) {
        sv_exit(EXIT_SV_ERROR);
    }
    start_ns = now_ns();
    /* The one unbounded loop: it ends when the cell exits or dies. */
    for (;;) {
        struct vm_exit e;
        vm_run(&vm, &e);
        exit_count++;
        switch (e.kind) {
            case VM_EXIT_MMIO:
                if (e.addr >= SYS_DOORBELL_IPA && e.addr < SYS_DOORBELL_IPA + SYS_DOORBELL_SIZE) {
                    if (e.is_write) {
                        drain();
                    }
                    break; /* a load from the doorbell page reads as zero */
                }
                print_str(SV_STDERR, "sv: MMIO ");
                print_str(SV_STDERR, e.is_write ? "store" : "load");
                print_str(SV_STDERR, " at ");
                print_hex(SV_STDERR, e.addr);
                print_str(SV_STDERR, " len ");
                print_u64(SV_STDERR, e.len);
                print_str(SV_STDERR, "\n");
                if (e.addr >= SYS_WINDOW_IPA && e.addr < window_next) {
                    cell_dead("write to a read-only mapping");
                }
                cell_dead("access outside RAM, the doorbell and the mappings");
            case VM_EXIT_INTR:         break;
            case VM_EXIT_SYSTEM_EVENT: cell_dead("system event");
            case VM_EXIT_FAILED:       cell_dead("the vCPU could not be run");
        }
    }
}
