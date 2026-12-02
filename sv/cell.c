/* sv/cell.c: see sv/cell.h. The ring protocol is in cell/sys.h and docs/project.md
 * section 4, "Protocol"; the ops in cell/sys.h and docs/m1.md 2.3.
 * Everything read from a cell's RAM is untrusted input: every IPA is bounds
 * checked, every op validated, every unknown value rejected. */
#include "sv/port.h"
#include "sv/udp.h"
#include "cell/assets.h"
#include "lib/sha256.h"
#include "sv/cell.h"
#include "sv/clipboard.h"

#include "sv/display.h"
#include "sv/input.h"
#include "sv/inspect.h"
#include "sv/vm.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/linux.h"
#include "sv/room.h"
#include "sv/space.h"
#include "sv/store.h"
#include "sv/sv.h"
#include "sv/time.h"

static void ram_charge_start(struct cell* c); /* "A cell's RAM", below */
static void ram_release(struct cell* c);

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

/* A bad CQ can be discovered by the thread delivering to a running cell.
 * Its own thread stops the task before releasing any of its grants. */
void cell_dead(struct cell* c, const char* why) {
    cell_out_flush(c);
    say(c, "terminated: ");
    print_str(SV_STDERR, why);
    print_str(SV_STDERR, "\n");
    if (c == sv_init_cell) {
        sv_init_dead(); /* a root's init: the restart, or the power off saying which */
        sv_exit(SV_EXIT_CELL_DEAD);
    }
    if (!c->stopping && sv_cell_stop(c->index) < 0) {
        sv_die("bug: a live cell with a protocol fault could not be stopped");
    }
    c->stopping = 2;
}

/* "sv: <path>: " and what follows, then the end: a binary sv cannot load
 * is a problem of the line it was given. */
static _Noreturn void binary_dead(const char* path, const char* what) {
    print_str(SV_STDERR, "sv: ");
    print_str(SV_STDERR, path);
    print_str(SV_STDERR, ": ");
    print_str(SV_STDERR, what);
    print_str(SV_STDERR, "\n");
    sv_exit(SV_EXIT_SV_ERROR);
}

static uint32_t file_load(const char* path, uint64_t* size, uint64_t max, bool optional) {
    int64_t fd = linux_openat(LINUX_AT_FDCWD, path, LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (optional && fd == -LINUX_ENOENT)
        return UINT32_MAX;
    if (fd < 0) {
        binary_dead(path, "cannot open the binary");
    }
    int64_t end = linux_lseek(fd, 0, LINUX_SEEK_END);
    if (end < 0 || linux_lseek(fd, 0, LINUX_SEEK_SET) != 0) {
        binary_dead(path, "cannot seek in the binary");
    }
    if (end == 0) {
        binary_dead(path, "the binary is empty");
    }
    if ((uint64_t)end > max) {
        binary_dead(path, "file exceeds its boot size limit");
    }
    uint64_t n = (uint64_t)end;
    int64_t  object = object_create_memory(
        (n + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1), OBJECT_OWNER_SV, NULL, 0);
    if (object < 0) {
        sv_die("no room for a binary");
    }
    uint8_t* dst = object_at((uint32_t)object)->host;
    uint64_t got = 0;
    while (got < n) { /* Bound: every turn adds a byte to got <= n, or ends the run */
        int64_t r = linux_read(fd, dst + got, n - got);
        if (r == -LINUX_EINTR) {
            continue;
        }
        if (r <= 0) {
            binary_dead(path, "cannot read the binary");
        }
        got += (uint64_t)r;
    }
    if (linux_close(fd) < 0) {
        binary_dead(path, "cannot close the binary");
    }
    *size = n;
    return (uint32_t)object;
}

uint32_t cell_system_assets(uint64_t* size) {
    return file_load("/system-assets", size, SYS_MEMORY_SIZE_MAX, true);
}

static uint32_t binary_load(const char* path, uint64_t* size) {
    return file_load(path, size, SYS_BOOT_INFO_IPA - SYS_CELL_RAM_IPA, false);
}

uint32_t cell_binary_load(const char* path, uint64_t* size) {
    uint32_t object = binary_load(path, size);
    if (!cell_binary_blocks(object, *size, NULL))
        binary_dead(path, "invalid binary size, ISA word or direct-start namespace requirements");
    return object;
}

/* The binary, a Memory object of the pool that a spawn copies too
 * (docs/mailbox.md 6; cell_binary_load), into the slot's RAM. */
static void load_binary(struct cell* c, uint32_t binary_object, uint64_t binary_size) {
    c->binary_object = binary_object;
    c->binary_size = binary_size;
    object_hold(c->binary_object, SYS_RIGHT_READ); /* the cell's own, until it ends (cell_finish) */
    memcpy(c->ram, object_at(c->binary_object)->host, c->binary_size);
    say(c, "");
    print_str(SV_STDERR, c->path);
    print_str(SV_STDERR, ", ");
    print_u64(SV_STDERR, c->binary_size);
    print_str(SV_STDERR, " bytes at ");
    print_hex(SV_STDERR, SYS_CELL_RAM_IPA);
    print_str(SV_STDERR, "\n");
}

/* A name into the cell's own buffer. */
static void copy_name(char* dst, const char* name) {
    for (uint32_t n = 0; n < SYS_BOOT_PATH_MAX; n++) {
        dst[n] = name[n];
        if (!dst[n])
            return;
    }
    sv_die("a cell's name does not fit SYS_BOOT_PATH_MAX");
}

/* What the cell's cell_init checks (cell/hcall.c). */
static void write_boot_state(struct cell* c) {
    struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
    boot->magic = SYS_BOOT_MAGIC;
    boot->ram_ipa = SYS_CELL_RAM_IPA;
    boot->ram_size = SYS_CELL_RAM_SIZE;
    boot->ring_ipa = SYS_RING_IPA;
    boot->ring_size = SYS_RING_SIZE;
    boot->boot_rights = 0;
    boot->boot_cap = 0; /* cell_set_boot_cap, when there is one */
    boot->heap = 0;     /* cell_set_heap, before the cell runs */
    boot->assets = 0;
    boot->binding = 0;
    boot->store = 0; /* cell_set_store, likewise */
    boot->sync = 0;  /* cell_set_sync, with a replicator */
    boot->entry = 0; /* cell_set_entry, for a spawned cell */
    boot->flags = 0; /* cell_set_discard, for a development start */
    store_identity(boot->identity);
    c->ring = (volatile struct sys_ring*)cell_ram_at(c, SYS_RING_IPA);
    c->ring->magic = SYS_RING_MAGIC;
    c->ring->slot_count = SYS_RING_SLOT_COUNT;
    c->ring->head = 0;
    c->ring->tail = 0;
    c->ring->cq_head = 0;
    c->ring->cq_tail = 0;
    for (uint32_t k = 0; k < SYS_DATA_STACKS_MAX; k++) {
        c->ring->stack_offer[k] = 0;
    }
    c->ring_tail = 0;
    c->cq_head = 0;
}

/* Starts of cells the host refused (docs/m6.md 5): how many for each
 * thing it would not give, and the call and the errno of the last, for the
 * report at the end of a run. */
enum start_cause {
    START_TABLE,  /* the chunk of the cells' table that holds the slot */
    START_THREAD, /* the slot's thread */
    START_RAM,    /* the backing for the slot's RAM */
    START_TASK,   /* the sealed process and its initial grants */
    START_CAUSES,
};
static struct {
    uint64_t    count;
    const char* call;
    int64_t     err;
} start_refusals[START_CAUSES];

/* A start refused for cause by call: counted, and SYS_E_FULL, the result
 * its caller's caller reads. */
static int64_t start_refused(enum start_cause cause, const char* call, int64_t err) {
    start_refusals[cause].count++;
    start_refusals[cause].call = call;
    start_refusals[cause].err = err;
    return SYS_E_FULL;
}

int64_t cell_table_refused(const char* call, int64_t err) {
    return start_refused(START_TABLE, call, err);
}

static enum start_cause cause_of(enum vm_part part) {
    switch (part) {
        case VM_PART_RAM:  return START_RAM;
        case VM_PART_TASK: return START_TASK;
    }
    sv_die("bug: unknown cell start refusal");
}

/* A fresh sealed task uses the slot's backing. The previous cell's end
 * reaped its task and discarded the backing pages. A failed start leaves
 * an empty slot and never exposes pages of the previous cell. */
static int64_t slot_ram(struct cell* c, struct vm_refusal* why) {
    if (c->vm_made) {
        sv_die("a free slot still has a running task");
    }
    if (c->ram == NULL && vm_ram_alloc(CELL_RAM_OWN, &c->ram, why) < 0) {
        return -1;
    }
    return 0;
}

static int64_t slot_vm(struct cell* c, uint32_t blocks, struct vm_refusal* why) {
    if (blocks < SYS_RAM_START_LEAST || blocks > SYS_RAM_BLOCKS_MAX) {
        sv_die("bug: a start's blocks of RAM out of their range");
    }
    /* The start's blocks and the boot state, the two parts of RAM a cell
     * has from its start (cell/sys.h, SYS_CELL_RAM_SIZE): the binary, .bss
     * and the pool's first SYS_POOL_MIN, which the cell touches before its
     * main, and the native stack, the CQ, the boot info and the ring. */
    const struct vm_region regions[2] = {
        {
            .ipa = SYS_CELL_RAM_IPA,
            .size = (uint64_t)blocks * SYS_BLOCK_SIZE,
            .host = c->ram,
        },
        {
            .ipa = SYS_STACK_BOTTOM,
            .size = SYS_BOOT_END - SYS_STACK_BOTTOM,
            .host = c->ram + (SYS_STACK_BOTTOM - SYS_CELL_RAM_IPA),
        },
    };
    if (vm_make(&c->vm, regions, 2, SYS_CELL_ENTRY_IPA, SYS_BOOT_INFO_IPA, why) < 0) {
        return -1;
    }
    c->vm_made = 1;
    return 0;
}

/* A cell's state as it is before it runs; what belongs to the slot (the
 * backing, the supervisor thread, its wake word) is left alone. */
static void fresh_state(struct cell* c, uint32_t index) {
    if (c->index != index || c->stack == NULL || c->windows == NULL) {
        sv_die("bug: a cell in a slot that was not made, or made with another index");
    }
    c->incarnation++; /* a Cell capability to the last cell here is inert now */
    if (c->incarnation == 0) {
        sv_die("bug: a slot's incarnation went round to 0, which names any cell (CELL_STOP)");
    }
    c->charged = index; /* its own slot's share; sv_cell_spawn names the spawner's */
    if (c->deliver_queued || c->deliver_next != NULL) {
        sv_die("bug: a cell made in a slot that a delivery has queued");
    }
    if (c->exit_owed || c->exit_next != NULL) {
        sv_die("bug: a cell made in a slot whose last cell's exit is owed to init");
    }
    if (c->space_window_top != 0) {
        sv_die("bug: a cell made in a slot whose last cell's space windows are counted still");
    }
    sv_cell_state_set(c, CELL_RUNNABLE); /* which refuses a slot whose thread is parked */
    c->stopping = 0;
    c->paused = false; /* the last cell's, ended paused */
    c->pending = 0;
    c->pull_refused = 0;
    c->send_refused = 0;
    c->parked = 0;
    c->lent = NULL;
    c->borrower = NULL;
    c->loans = 0;
    c->returned_count = 0;
    c->returned_head = 0;
    c->note_head = 0;
    c->note_count = 0;
    c->assets = 0;
    c->client = 0;
    c->exit_count = 0;
    c->exit_code = 0;
    c->started = false;
    c->unnamed = false; /* sv_cell_spawn marks an unnamed spawn */
    c->named = false;   /* and a named one */
    c->table[0] = 0;    /* sv_cell_spawn's for a named one */
    c->table[1] = 0;
    c->discard = false;              /* cell_set_discard */
    c->one_writer = false;           /* the start's, or the spawner's */
    c->cell_object = CELL_NO_OBJECT; /* sv_cell_spawn names it after this */
    if (c->cell_tells != 0 || (c->display_writes | c->input_reads | c->system_writes) != 0) {
        sv_die(
            "bug: a cell made in a slot whose last cell's table still counts Cell events or "
            "holders' slots");
    }
    cap_table_init(&c->caps);
    if (c->ram_blocks != 0 || c->stack_pages != 0) {
        sv_die(
            "bug: a cell made in a slot whose last cell's RAM or stack aliases are charged still");
    }
    if (c->ram_owed != 0) {
        sv_die("bug: a cell made in a slot whose last cell's RAM is owed still");
    }
    if (c->vm_busy || c->windows_unsettled) {
        sv_die(
            "bug: a cell made in a slot whose task mapping is busy, or whose windows are "
            "unsettled");
    }
    if (c->large_maps != 0) {
        sv_die("bug: a cell made in a slot whose last cell's large mappings are counted still");
    }
    c->ram_start = 0; /* the start's, after mapping RAM: cell_create and cell_prepare */
    c->ram_next = 0;
    memset(c->ram_whole, 0, sizeof c->ram_whole);
    for (uint32_t e = 0; e < CELL_RAM_EXTENTS; e++) {
        if (c->ram_extent[e] != NULL) {
            sv_die("bug: a cell made in a slot whose last cell's RAM has an extent still");
        }
    }
    c->ram_refused = false;
    c->memory_maps = 0;
    c->window_next = SYS_WINDOW_IPA;
    c->snapshot = 0;
    c->tx_unflushed = 0;
    c->committed_pending = 0;
    c->line_len = 0;
    c->frame_pending = 0;
    c->frame_pending_ns = 0;
    c->revision_first = 0;
    c->revision_last = 0;
    c->input_move_pending = 0;
    c->input_head = 0;
    c->input_tail = 0;
    c->input_dropped = 0;
    memset(c->display_ipa, 0, sizeof c->display_ipa);
}

/* What a start's caller read of the binary (cell_binary_blocks) and passes
 * on, checked where it is used: a Memory object that holds the binary, and
 * blocks that hold it too. */
static void start_check(uint32_t binary_object, uint64_t binary_size, uint32_t blocks) {
    const struct object* binary = object_at(binary_object);
    if (binary->kind != SYS_OBJ_MEMORY || binary_size > binary->size || blocks < SYS_RAM_START_LEAST
        || blocks > SYS_RAM_BLOCKS_MAX || binary_size > (uint64_t)blocks * SYS_BLOCK_SIZE)
    {
        sv_die("bug: a start of a binary that is no Memory object, or not within its blocks");
    }
}

void cell_create(
    struct cell* c,
    uint32_t     index,
    const char*  path,
    uint32_t     binary_object,
    uint64_t     binary_size,
    uint32_t     blocks) {
    if (c->state != CELL_FREE) {
        sv_die("bug: a cell made in a slot that is not free");
    }
    start_check(binary_object, binary_size, blocks);
    struct cell_asset_manifest manifest;
    if (!cell_assets(object_at(binary_object)->host, binary_size, &manifest) || manifest.count)
        binary_dead(path, "bootstrap binary requires a resource loader");
    copy_name(c->path, path);
    struct vm_refusal why;
    if (slot_ram(c, &why) < 0 || slot_vm(c, blocks, &why) < 0) {
        vm_refusal_print(&why);
        sv_exit(SV_EXIT_SV_ERROR);
    }
    fresh_state(c, index);
    c->ram_start = blocks;
    ram_charge_start(c);
    load_binary(c, binary_object, binary_size);
    write_boot_state(c);
}

static bool namespace_access(
    const uint8_t*               binary,
    uint64_t                     size,
    uint64_t                     entry,
    struct sys_namespace_access* access,
    const char**                 names) {
    uint32_t declaration;
    memcpy(&declaration, binary + SYS_BINARY_FLAGS, sizeof declaration);
    declaration &= ~(uint32_t)SYS_BINARY_ASSETS;
    *access = (struct sys_namespace_access){ 0 };
    if (declaration <= SYS_BINARY_ONE_WRITER) {
        access->reads = access->writes = declaration;
        return true;
    }
    uint64_t ipa = declaration;
    if (ipa < SYS_CELL_RAM_IPA || ipa % 4 != 0)
        return false;
    uint64_t                    off = ipa - SYS_CELL_RAM_IPA;
    struct sys_namespace_header header;
    if (off > size || sizeof header > size - off)
        return false;
    memcpy(&header, binary + off, sizeof header);
    off += sizeof header;
    if (header.count < 2 || header.count > SYS_NAMESPACE_SLOTS || entry >= header.entries) {
        return false;
    }
    uint64_t rows = (uint64_t)header.entries * sizeof *access;
    uint64_t name_bytes = (header.count - 1) * SYS_NAMESPACE_NAME;
    if (rows + name_bytes > size - off)
        return false;
    if (names)
        *names = (const char*)(binary + off + rows);
    memcpy(access, binary + off + entry * sizeof *access, sizeof *access);
    uint32_t allowed = UINT32_MAX >> (SYS_NAMESPACE_SLOTS - header.count);
    return !(access->reads & ~allowed) && !(access->writes & ~access->reads);
}

/* The host's AT_HWCAP, the low 32 bits a binary's ISA word is held to. */
static uint32_t host_isa;

void cell_host_isa(uint64_t hwcap) {
    host_isa = (uint32_t)hwcap;
}

/* The binary's ISA word against the host (cell/sys.h, SYS_BINARY_ISA): a
 * binary compiled for instructions this CPU lacks is refused, and said,
 * since the caller's own line knows only that the binary is not one. */
static bool binary_isa_fits(const uint8_t* binary) {
    uint32_t needs;
    memcpy(&needs, binary + SYS_BINARY_ISA, sizeof needs);
    if ((needs & ~host_isa) == 0) {
        return true;
    }
    print_str(SV_STDERR, "sv: a binary is built for a CPU this host is not: it needs HWCAP ");
    print_hex(SV_STDERR, needs);
    print_str(SV_STDERR, ", the host has ");
    print_hex(SV_STDERR, host_isa);
    print_str(SV_STDERR, " (cell/sys.h, SYS_BINARY_ISA): build it for this host's target\n");
    return false;
}

static uint32_t binary_blocks(
    uint32_t binary_object, uint64_t binary_size, uint32_t* flags, bool direct) {
    const struct object* binary = object_at(binary_object);
    if (binary->kind != SYS_OBJ_MEMORY || binary_size < SYS_BINARY_ISA + sizeof(uint32_t)
        || binary_size > binary->size)
    {
        return 0;
    }
    if (!binary_isa_fits(binary->host)) {
        return 0;
    }
    /* Read the backing object's RAM word once to size the start. */
    uint64_t word;
    memcpy(&word, binary->host + SYS_BINARY_RAM, sizeof word);
    uint64_t                    own = (binary_size + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;
    struct sys_namespace_access access;
    if (!namespace_access(binary->host, binary_size, 0, &access, NULL) || word < own
        || word > SYS_RAM_BLOCKS_MAX)
    {
        return 0;
    }
    if (direct && (access.reads & ~1u))
        return 0; /* a direct start supplies no external names */
    if (flags != NULL) {
        *flags = access.writes & SYS_BINARY_ONE_WRITER;
    }
    return word < SYS_RAM_START_LEAST ? SYS_RAM_START_LEAST : (uint32_t)word;
}

uint32_t cell_binary_blocks(uint32_t object, uint64_t size, uint32_t* flags) {
    return binary_blocks(object, size, flags, true);
}

/* Bound the immutable Memory objects sv holds for boot-enrolled programs. */
static struct program_binary programs[SYS_PROGRAMS_MAX];
static uint32_t              program_asset_mask;
uint32_t                     cell_program_asset_mask(void) {
    return program_asset_mask;
}
static uint32_t program_count;

static const struct program_binary* program_find(const uint8_t code[32]) {
    for (uint32_t i = 0; i < program_count; i++)
        if (!memcmp(programs[i].interface.key.code, code, 32))
            return &programs[i];
    return NULL;
}

static bool program_read(struct program_binary* p) {
    p->blocks = binary_blocks(p->object, p->size, NULL, false);
    if (!p->blocks || p->size < sizeof p->interface)
        return false;
    const uint8_t* image = object_at(p->object)->host;
    memcpy(&p->interface, image + p->size - sizeof p->interface, sizeof p->interface);
    struct cell_asset_manifest manifest;
    if (memcmp(p->interface.magic, SYS_PROGRAM_MAGIC, 8) || p->interface.named > 1
        || p->interface.word[SYS_SPAWN_WORD_MAX - 1] || !cell_assets(image, p->size, &manifest))
        return false;
    if (manifest.count)
        p->asset_size = cell_asset_memory_size(manifest.bytes);
    return true;
}

void cell_program_load(const char* path) {
    if (program_count == SYS_BOOT_PROGRAMS_MAX)
        binary_dead(path, "program catalog full");
    struct program_binary* p = &programs[program_count];
    p->object = binary_load(path, &p->size);
    if (!program_read(p))
        binary_dead(path, "invalid program interface or resource layout");
    if (p->asset_size)
        program_asset_mask |= 1u << program_count;
    if (program_find(p->interface.key.code))
        binary_dead(path, "duplicate program code hash");
    object_hold(p->object, SYS_RIGHT_READ);
    program_count++;
}

/* Admit the private bytes that will run. The backing Memory may still
 * have a writable mapping while sv copies it. Recheck main's reservation
 * as well as the selected row before the slot acquires any authority. */
static bool image_admits(const uint8_t* image, uint64_t size, struct cell_entry entry) {
    struct sys_namespace_access main;
    if (!namespace_access(image, size, 0, &main, NULL)
        || (main.writes & 1u) != (uint32_t)entry.one_writer)
        return false;
    struct sys_namespace_access access = main;
    if (entry.index && !namespace_access(image, size, entry.index, &access, NULL))
        return false;
    return (access.reads & ~1u) == entry.bindings && !(access.writes & ~1u);
}

int64_t cell_prepare(
    struct cell*      c,
    uint32_t          index,
    uint32_t          binary_object,
    uint64_t          binary_size,
    uint32_t          blocks,
    struct cell_entry entry,
    const char*       name,
    const char*       by) {
    if (c->state != CELL_FREE) {
        sv_die("bug: a cell prepared in a slot that is not free");
    }
    start_check(binary_object, binary_size, blocks);
    struct vm_refusal why;
    if (slot_ram(c, &why) < 0)
        return start_refused(cause_of(why.part), why.call, why.err);
    memcpy(c->ram, object_at(binary_object)->host, binary_size);
    int64_t                    r = SYS_E_INVALID;
    struct cell_asset_manifest manifest;
    bool                       admitted =
        cell_assets(c->ram, binary_size, &manifest) && !!manifest.count == !!entry.assets;
    if (admitted && entry.assets) {
        const struct object* assets = object_at(entry.assets - 1);
        admitted = assets->kind == SYS_OBJ_MEMORY && !assets->writers
                && assets->size == cell_asset_memory_size(manifest.bytes);
    }
    if (admitted && image_admits(c->ram, binary_size, entry)) {
        r = slot_vm(c, blocks, &why);
        if (r < 0)
            r = start_refused(cause_of(why.part), why.call, why.err);
    }
    if (r < 0) {
        if (task_discard(c->ram, (binary_size + SYS_PAGE_SIZE - 1) & ~(uint64_t)(SYS_PAGE_SIZE - 1))
            < 0)
            sv_die("could not discard a refused binary copy");
        return r;
    }
    /* From here nothing fails, and the cell is written. */
    copy_name(c->path, name);
    fresh_state(c, index);
    c->ram_start = blocks;
    ram_charge_start(c);
    c->binary_object = binary_object;
    c->binary_size = binary_size;
    /* sv's own capability to the binary while the cell lives, released
     * where it ends (cell_finish): a spawn copies from it, whatever the
     * cell that started this one does with its handle. Taken here, after
     * everything the host could refuse. */
    object_hold(binary_object, SYS_RIGHT_READ);
    say(c, "");
    print_str(SV_STDERR, c->path);
    print_str(SV_STDERR, ", ");
    print_u64(SV_STDERR, binary_size);
    print_str(SV_STDERR, " bytes at ");
    print_hex(SV_STDERR, SYS_CELL_RAM_IPA);
    print_str(SV_STDERR, ", ");
    print_str(SV_STDERR, by);
    print_str(SV_STDERR, "\n");
    write_boot_state(c);
    if (entry.assets) {
        c->assets = entry.assets;
        object_hold(c->assets - 1, SYS_RIGHT_READ); /* outlives a dropped application handle */
        struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
        int64_t               h = cell_cap_give(c, c->assets - 1, SYS_RIGHT_READ);
        if (h < 0)
            sv_die("bug: no capability slot for startup resources");
        boot->assets = (uint64_t)h;
    }
    return 0;
}

void cell_set_entry(struct cell* c, uint64_t entry) {
    struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
    boot->entry = entry;
}

void cell_set_binding(struct cell* c, uint32_t object) {
    struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
    int64_t               h = cell_cap_give(c, object, SYS_RIGHT_SNAPSHOT);
    if (h < 0 || boot->binding != 0)
        sv_die("bug: no slot for a fresh cell's binding");
    boot->binding = (uint64_t)h;
}

void cell_set_discard(struct cell* c) {
    struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
    boot->flags |= SYS_CELL_DISCARD;
    c->discard = true; /* sv's own record, for the cells it spawns: the boot info is the cell's */
}

void cell_set_heap(struct cell* c, int64_t handle) {
    struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
    c->heap_handle = (uint64_t)handle;
    boot->heap = (uint64_t)handle;
}

void cell_set_store(struct cell* c, int64_t handle) {
    struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
    c->store_handle = (uint64_t)handle;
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
    struct cap* k = cap_lookup(&c->caps, (uint64_t)handle, SYS_OBJ_CHANNEL);
    if (!k)
        sv_die("bug: boot capability is not a channel");
    boot->boot_rights = k->rights & (SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    boot->boot_cap = (uint64_t)handle;
}

static const char* esr_class_name(uint64_t esr) {
    switch ((esr >> 26) & 0x3f) { /* Arm ARM, ESR_EL1.EC: exceptions from EL0. */
        case 0x00: return "unknown reason";
        case 0x0e: return "illegal execution state";
        case 0x18: return "trapped system register access";
        case 0x20: return "instruction abort, lower EL";
        case 0x22: return "PC alignment fault";
        case 0x24: return "data abort, lower EL";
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

static void           cell_finish(struct cell* c, int64_t code, uint32_t fault);
static void           cap_leave(struct cell* c, struct cap* k);
static void           revision_forget(struct cell* c, struct cap* k);
static void           cap_table_release(struct cell* c);
static void           cap_release(uint32_t object, uint32_t rights);
static void           discard_run(void);
static void           untakeable_discard(void);
static void           untakeable_check(void);
static void           lend_finish(struct cell* c);
static struct object* cell_object_of(const struct cell* c);
static void           cell_tell(struct object* o);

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

/* The Display's frame buffers leave c's window region, when their grants end: when the cell ends,
 * and when its last capability to the Display with WRITE leaves its table, as a Memory object's
 * mapping goes with its capability (cell/sys.h, CAP_DROP). A later DISPLAY_MAP maps them anew. */
static void display_unmap(struct cell* c) {
    for (uint32_t i = 0; i < 2; i++) {
        if (c->display_ipa[i] != 0) {
            /* Task exit also releases both frame buffers (cell_finish). */
            if (c->vm_made && task_unmap(c->vm.pidfd, c->display_ipa[i], display_buffer_size()) < 0)
            {
                cell_dead(c, "could not revoke a frame buffer");
            }
            c->memory_maps--;
            c->display_ipa[i] = 0;
        }
    }
}

/* A mapped Memory object with a separate backing extent. Large unmaps can
 * take time proportional to the resident pages and run outside sv's lock. */
static int mapping_large(const struct cap* k) {
    if (k->generation == 0 || k->mapped_ipa == 0) {
        return 0;
    }
    /* mapped_ipa and unmapped are a Memory capability's: in a slot of
     * another kind the same bytes are that kind's own (struct cap), so
     * the kind is asked before they are believed. */
    const struct object* o = object_at(k->object);
    return o->kind == SYS_OBJ_MEMORY && !k->unmapped && o->mapping != NULL;
}

/* Whether c holds such a mapping, its grant live or revoked ahead of
 * an op: counted (sv/cell.h, large_maps), so that a cell's end, every op
 * that takes a capability out of a table and every turn of a lend ask
 * without a walk of the table. */
static int maps_large(const struct cell* c) {
    return c->large_maps != 0;
}

/* The cell is done, by EXIT, a fault or a stop (docs/m6.md 5): its windows,
 * its mappings and its capabilities go, so that the slot's next cell starts
 * clean, each capability released under the close rule (docs/mailbox.md
 * 2), the Display and the Input with them; init hears EXITED and tells the
 * compositor, the gateway and the replicator; the thread that ran the
 * cell's turn makes the slot free (cell_ended), unless init's queue has no
 * room for the EXITED, which is then owed and the slot kept until it is in
 * the queue (sv/main.c, "The exits owed to init"). Done first, so that from
 * here it takes no message and is owed no event; and a hand-off it is part
 * of ends before anything of its is released, so that no event of the
 * release finds one cell on another's thread. The EXITED last: nothing
 * after it in the turn delivers to init, so a slot whose exit is owed is
 * not made free under the turn that ended its cell (cell_turn checks). */
static void cell_finish(struct cell* c, int64_t code, uint32_t fault) {
    /* Keep the cell live and its backing charged until Linux has retired
     * its page tables. A neighbor can ring while a large task is reaped.
     * Other threads defer this task's grants until its windows are gone. */
    if (!c->vm_made || c->vm_busy) {
        sv_die("bug: ending a cell without an idle task");
    }
    cell_handoff_off();
    space_vm_busy(c, true);
    sv_unlock();
    vm_reap(&c->vm);
    sv_lock();
    sv_cell_state_set(c, CELL_DONE);
    c->exit_code = code;
    lend_finish(c);
    if (c->cell_object != CELL_NO_OBJECT) { /* its spawner's handle, wherever it is now */
        struct object* o = cell_object_of(c);
        o->ended = true;
        o->code = code;
        cell_tell(o);
    }
    /* Nothing from this task may access a grant once it is released. */
    vm_destroy(&c->vm);
    c->vm_made = 0;
    space_release_cell(c); /* cap_release discards writes when the last live holder goes */
    space_vm_busy(c, false);
    if (c->snapshot) {
        space_snapshot(c);
    }
    /* A cell's end is a cold place for a check of the lists of the
     * endpoints it takes from: once an endpoint, by the cell's records,
     * whatever number of its slots name each. Bound: the records made. */
    uint32_t checked = 0;
    for (struct receiver* r = cap_records_first(&c->caps); r != NULL;
         r = cap_records_next(&c->caps, r))
    {
        if (checked++ == c->caps.top - 1 + CAP_AHEAD_MAX) {
            sv_die("bug: a cell's records in use are more than its table made");
        }
        endpoint_check(r->object);
    }
    for (uint32_t i = 1; i < c->caps.top; i++) { /* Bound: the slots the table made */
        struct cap* k = &c->caps.slots[i];
        if (k->generation == 0) {
            continue;
        }
        cell_cap_close(c, k);
    }
    /* No record of the cell's is in an endpoint's list from here. Before
     * the discards below, which free an endpoint nothing holds any more:
     * a record names its endpoint by index, and one the cell was counted
     * ahead by has no slot to keep the entry. Today the only such record
     * is init's of a port's end, whose pair stays for the run, since sv
     * never drops its own end (sv/main.c, give_port): so the order is a
     * precaution today, and endpoint_pair_free checks what it is for. */
    cap_table_release(c);
    if (c->assets)
        cap_release(c->assets - 1, SYS_RIGHT_READ);
    cap_release(c->binary_object, SYS_RIGHT_READ); /* sv's own, taken where the cell was made */
    untakeable_discard();
    discard_run();
    untakeable_check();
    display_unmap(c); /* none left: the last Display capability's leave unmapped them */
    sv_cell_exited(c, code, fault);
}

/* PANIC: the fault record, printed; the cell ends with SYS_EXIT_FAULTED and
 * the run goes on if another cell can (docs/m6.md 5, decision 6). */
static int64_t op_panic(struct cell* c, const struct sys_slot* s) {
    if (!cell_in_ram(c, s->a, SYS_FAULT_SIZE)) {
        cell_dead(c, "PANIC record out of bounds");
        return SYS_E_BOUNDS;
    }
    struct sys_fault f;
    memcpy(&f, cell_ram_at(c, s->a), sizeof f); /* a copy: the cell's memory is untrusted */
    cell_out_flush(c);
    print_fault(c, &f);
    cell_finish(c, SYS_EXIT_FAULTED, 1);
    return 0;
}

/* MEM_CREATE: a Memory object of a bytes, charged to the cell's share of
 * memory (cell_share, cell_ram_limit), and a capability to it with READ and WRITE
 * (docs/m1.md 2.3). The slot in the table is looked for first: an object made with no
 * slot for its capability would have no holder, and nothing would free it. */
static int64_t op_mem_create(struct cell* c, const struct sys_slot* s) {
    if ((s->b | s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    if (s->a == 0 || s->a % SYS_PAGE_SIZE != 0 || s->a > SYS_MEMORY_SIZE_MAX) {
        return SYS_E_INVALID;
    }
    int64_t r = cell_cap_reserve(c, 1);
    if (r < 0) {
        return r;
    }
    int64_t object = object_create_memory(
        s->a, c->charged, cell_share(c), cell_ram_limit(cell_share(c)));
    if (object < 0) {
        return object;
    }
    int64_t h = cell_cap_give(
        c, (uint32_t)object, SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DELEGATE);
    if (h < 0) {
        sv_die("bug: a capability slot counted free was not");
    }
    return h;
}

static uint64_t memory_map_size(const struct object* o) {
    return (o->size + SYS_MAP_ALIGN - 1) & ~(SYS_MAP_ALIGN - 1);
}

/* Preserve the backing offset within a 2 MiB block for large grants, so
 * Linux can use aligned huge-page mappings. The window grows monotonically
 * and returns 0 when the requested mapping would pass its end. */
static uint64_t window_place(const struct cell* c, const uint8_t* host, uint64_t span) {
    const uint64_t end = SYS_WINDOW_IPA + SYS_WINDOW_SIZE;
    uint64_t       ipa = c->window_next;
    if (ipa < SYS_WINDOW_IPA || ipa > end || ipa % SYS_MAP_ALIGN != 0) {
        sv_die("bug: a cell's next window IPA is outside its window region");
    }
    if (span >= SYS_BLOCK_SIZE) {
        /* Unsigned and modulo 2^64, a multiple of the block: the distance
         * up from ipa to the next address with host's offset in a block.
         * Both are multiples of SYS_MAP_ALIGN, so the IPA stays one. */
        ipa += ((uint64_t)(uintptr_t)host - ipa) & (SYS_BLOCK_SIZE - 1);
    }
    /* ipa <= end + SYS_BLOCK_SIZE: no overflow. */
    if (ipa > end || span > end - ipa) {
        return 0;
    }
    return ipa;
}

static int64_t op_mem_copy(struct cell* c, const struct sys_slot* s) {
    if (s->f || (s->e != SYS_RIGHT_READ && s->e != SYS_RIGHT_WRITE) || s->d > SYS_MEM_COPY_MAX)
        return SYS_E_INVALID;
    struct cap* cap = cap_lookup(&c->caps, s->a, SYS_OBJ_MEMORY);
    if (!cap)
        return SYS_E_INVALID;
    if (!(cap->rights & s->e))
        return SYS_E_RIGHTS;
    struct object* o = object_at(cap->object);
    if (s->b > o->size || s->d > o->size - s->b || !cell_in_ram(c, s->c, s->d))
        return SYS_E_BOUNDS;
    uint8_t* buf = cell_ram_at(c, s->c);
    if (s->e == SYS_RIGHT_READ)
        memcpy(buf, o->host + s->b, s->d);
    else
        memcpy(o->host + s->b, buf, s->d);
    return 0;
}

/* MEM_MAP: the object behind a becomes visible at an IPA in the window, as a
 * shared mapping with the capability's rights; size and rights are written at b for
 * the cell runtime. A handle already mapped gets its IPA again. */
static int64_t op_mem_map(struct cell* c, const struct sys_slot* s) {
    if (s->c > SYS_MAP_FROZEN || (s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    struct cap* cap = cap_lookup(&c->caps, s->a, SYS_OBJ_MEMORY);
    if (cap == NULL) {
        return SYS_E_INVALID;
    }
    struct object* o = object_at(cap->object);
    if (s->c == SYS_MAP_FROZEN && o->writers)
        return SYS_E_RIGHTS;
    if (s->b == 0) {
        return (int64_t)o->size; /* Size query leaves the window untouched. */
    }
    if (!cell_in_ram(c, s->b, sizeof(struct sys_mem_info))) {
        return SYS_E_BOUNDS;
    }
    if (cap->mapped_ipa == 0) {
        uint64_t span = (o->size + SYS_MAP_ALIGN - 1) & ~(SYS_MAP_ALIGN - 1);
        uint64_t ipa = window_place(c, o->host, span);
        if (ipa == 0) {
            return SYS_E_FULL;
        }
        if (c->memory_maps == CELL_MEMORY_MAPS_MAX) {
            return SYS_E_FULL;
        }
        /* Linux UAPI asm-generic/mman-common.h: PROT_READ=1, PROT_WRITE=2. */
        int writable = (cap->rights & SYS_RIGHT_WRITE) != 0;
        if (task_map(c->vm.pidfd, ipa, span, o->host, writable ? 3 : 1) < 0) {
            return SYS_E_FULL;
        }
        cap->mapped_ipa = ipa;
        c->memory_maps++;
        c->large_maps += o->mapping != NULL; /* at most the table's slots */
        c->window_next = ipa + span;
    }
    struct sys_mem_info info = {
        .size = o->size, .rights = cap->rights & (SYS_RIGHT_READ | SYS_RIGHT_WRITE)
    };
    memcpy(cell_ram_at(c, s->b), &info, sizeof info);
    return (int64_t)cap->mapped_ipa;
}

/* ---- The hand-off (docs/m3.md 2) ---------------------------------------
 * When a final WAIT parks its cell and that doorbell made exactly one peer
 * runnable, its supervisor thread can serve the peer's next turn directly.
 * Execution stays in the peer's own Linux task. A third party can wake the
 * lender using the borrowed task's eventfd. A hand-off never chains.
 *
 * Only supervisor threads with the same scheduler policy lend. A cell with
 * large mapped objects keeps its own thread because revoke can block in the
 * kernel after dropping sv's lock. A doorbell that releases the lock also
 * releases its deferred wake (cell_handoff_off).
 */
static struct cell* handoff_from;
static struct cell* handoff_to;

/* For the report (cell_report), which is how tests/handoff's runs are
 * checked: counted where a lend begins and where it ends for the reason
 * named, not where the reason arose. */
static struct {
    uint64_t lent;             /* hand-offs taken */
    uint64_t recalled;         /* kicks for an event of the lender's from another thread */
    uint64_t lender_stopped;   /* lends ended by a stop of the lender */
    uint64_t borrowed_stopped; /* and of the cell lent to */
    uint64_t holder_ended;     /* and by one of the two becoming the Display's holder */
    uint64_t holder_refused;   /* hand-offs not taken because one was */
    uint64_t large_ended;      /* lends ended by the borrowed cell's map of a large object */
    uint64_t large_refused;    /* hand-offs not taken because the cell to run maps one */
    uint64_t paused_ended;     /* lends ended by a pause of the cell lent to */
} handoffs;

/* May c's thread run k's task? The two Decisions above. */
static int lend_allowed(const struct cell* c, const struct cell* k) {
    return c != sv_display_holder && k != sv_display_holder;
}

static int lend_large(const struct cell* k) {
    return maps_large(k);
}

/* c became the Display's holder or stopped being it: its thread's policy
 * follows, and the thread of a lend c is part of comes out of the task and
 * looks (lend_turn), unless it is this thread, which looks at its next
 * turn. */
static void holder_changed(struct cell* c) {
    sv_thread_policy(c);
    struct cell* lender = c->lent != NULL ? c : c->borrower;
    if (lender != NULL && sv_thread() != 1 + lender->index) {
        cell_kick(lender->lent);
    }
}

/* ---- A cell's capability table (sv/cap.h, struct cap_table) ----------- */

/* What a slot's share may hold, in bytes, of what share_held counts
 * (sv/cap.h): a cell's table past its first step counts against the same
 * share as the RAM its cells take and the Memory objects they made. */
static uint64_t share_limit(const struct share* share) {
    return (uint64_t)cell_ram_limit(share) * SYS_BLOCK_SIZE;
}

/* For the report: the most slots one table made, and the steps refused. */
static struct {
    uint32_t top;
    uint64_t share; /* steps past their slot's share */
    uint64_t room;  /* steps the machine had no room for */
    uint64_t index; /* reserves of a table at every index there is */
} cap_tables;

/* A step is written as it is made (cap_table_grow), so the host backs its
 * pages at once and nothing of it is owed to the room afterwards (sv/room.h):
 * the room is asked for it, and not told of a promise. */
int64_t cell_cap_grow(struct cell* c, uint32_t n) {
    struct cap_table* t = &c->caps;
    if (n > CAP_STEP || t->free >= n) {
        sv_die("bug: a reserve of more slots than a step, or a growth with the slots free");
    }
    struct share* share = cell_share(c);
    if (t->top == SYS_CAP_SLOTS) {
        cap_tables.index++;
        return SYS_E_FULL;
    }
    if (!cell_share_fits(share, share_limit(share), CAP_STEP_BYTES)) {
        cap_tables.share++;
        return SYS_E_FULL;
    }
    if (!room_has(CAP_STEP_BYTES, ROOM_TABLE)) {
        cap_tables.room++;
        return SYS_E_FULL;
    }
    if (cap_table_grow(t) < 0) {
        sv_die("bug: a table below every index did not grow");
    }
    share->cap_bytes += CAP_STEP_BYTES;
    if (t->top > cap_tables.top) {
        cap_tables.top = t->top;
    }
    if (t->free < n) {
        sv_die("bug: a step grown that holds fewer slots than reserved");
    }
    return 0;
}

/* At c's end, after its every slot left: its table's steps off the share
 * that paid for them, and the table back to its first step. */
static void cap_table_release(struct cell* c) {
    struct share* share = cell_share(c);
    uint64_t      bytes = cap_table_bytes(&c->caps);
    if (share->cap_bytes < bytes) {
        sv_die("bug: a table's steps given back to a share that does not hold them");
    }
    share->cap_bytes -= bytes;
    cap_table_end(&c->caps);
}

/* ---- Capabilities and their holders (docs/mailbox.md 2, 5, 6) ---------- */

/* The holders follow the capabilities (docs/source.md 8): a cell whose
 * table gets the Display with WRITE holds it, its thread on SCHED_FIFO,
 * and one whose table gets the Input with READ gets the records. One
 * capability to the Display has WRITE (CAP_CLONE never gives it); READ
 * to the Input may be cloned, and then the last cell to get one hears.
 * Init is never the Input's holder: it holds the Input only to pass it on
 * and reads no records, so until it has, a record has no holder and is
 * said on the console rather than lost in init's queue. A cell's slots
 * with each of those rights, and with WRITE on the System, are counted
 * as they enter and leave (struct cell, display_writes), so that whether
 * it holds one more, or which other cell holds one, asks no walk of a
 * table, which may be of 65,535 slots. */
static void holder_enter(struct cell* c, uint32_t object, uint32_t rights) {
    uint32_t kind = object_at(object)->kind;
    if (kind == SYS_OBJ_SYSTEM && (rights & SYS_RIGHT_WRITE) != 0) {
        c->system_writes++;
    } else if (kind == SYS_OBJ_DISPLAY && (rights & SYS_RIGHT_WRITE) != 0) {
        c->display_writes++;
        sv_display_holder = c;
        holder_changed(c);
    } else if (kind == SYS_OBJ_INPUT && (rights & SYS_RIGHT_READ) != 0) {
        c->input_reads++;
        if (sv_input_holder != c && c != sv_init_cell) {
            if (sv_input_holder != NULL) {
                input_holder_gone(sv_input_holder);
            }
            sv_input_holder = c;
        }
    }
}

/* Another live cell than c that holds the Display with WRITE, or the
 * Input with READ, never init for the Input; or NULL. Bound: the slots,
 * each its count (holder_enter): where the holder lets go of it. */
static struct cell* holder_find(const struct cell* c, uint32_t kind) {
    for (uint32_t i = 0; i < sv_cell_count; i++) {
        struct cell* o = sv_cell(i);
        if (o == c || (o->state != CELL_RUNNABLE && o->state != CELL_WAITING)) {
            continue;
        }
        if (kind == SYS_OBJ_DISPLAY
                ? o->display_writes != 0
                : o->input_reads != 0 && o != sv_init_cell)
        {
            return o;
        }
    }
    return NULL;
}

/* k leaves c's table. One rule for both objects: when c is the holder and
 * keeps no other slot with the right (WRITE for the Display, READ for the
 * Input), the holder is another live cell that holds the object with it,
 * or none. The Display's buffers leave c's window with its last WRITE, and
 * c's thread policy follows the holder. */
static void holder_leave(struct cell* c, const struct cap* k) {
    uint32_t kind = object_at(k->object)->kind;
    if (kind == SYS_OBJ_SYSTEM && (k->rights & SYS_RIGHT_WRITE) != 0) {
        if (c->system_writes == 0) {
            sv_die("bug: a slot with WRITE on the System leaves a table that counts none");
        }
        c->system_writes--;
    } else if (kind == SYS_OBJ_DISPLAY && (k->rights & SYS_RIGHT_WRITE) != 0) {
        if (c->display_writes == 0) {
            sv_die("bug: a slot with WRITE on the Display leaves a table that counts none");
        }
        /* Even a loan delivered to this cell retires the sender's mappings.
         * The receiver's slot can already exist during immediate delivery. */
        display_unmap(c);
        display_cancel();
        c->frame_pending = 0;
        if (--c->display_writes != 0) {
            return;
        }
        if (sv_display_holder == c) {
            sv_display_holder = holder_find(c, SYS_OBJ_DISPLAY);
            if (sv_display_holder != NULL) {
                holder_changed(sv_display_holder);
            }
        }
        holder_changed(c);
    } else if (kind == SYS_OBJ_INPUT && (k->rights & SYS_RIGHT_READ) != 0) {
        if (c->input_reads == 0) {
            sv_die("bug: a slot with READ on the Input leaves a table that counts none");
        }
        if (--c->input_reads != 0 || sv_input_holder != c) {
            return;
        }
        input_holder_gone(c);
        sv_input_holder = holder_find(c, SYS_OBJ_INPUT);
    }
}

/* A Cell capability enters c's table as handle h, and c holds it
 * (cell/sys.h, SYS_EVENT_STARTED): an event waiting for its holder is c's
 * to take from here, naming h, in the delivery that brought the capability
 * or at c's next doorbell. A capability moves into its new table before it
 * leaves the old one (cell_cap_move, op_spawn, and op_msg_send's offer,
 * which delivers a message to its sender before the handles leave), so the
 * last slot entered holds it, in another table or in the same one. */
static void cell_holder_enter(struct cell* c, uint32_t object, int64_t h) {
    struct object* o = object_at(object);
    if (o->kind != SYS_OBJ_CELL) {
        return;
    }
    if (o->tell && o->holder != OBJECT_NO_HOLDER) {
        sv_cell(o->holder)->cell_tells--; /* entered here before it left there */
    }
    o->holder = c->index;
    o->holder_handle = (uint64_t)h;
    if (o->tell) {
        c->cell_tells++;
    }
}

/* A Cell capability's slot leaves c's table: in transit, dropped, or
 * already in the table it moved to, which holds it then. A Cell capability
 * cannot be cloned (its grant omits DUPLICATE), so the table holds it in this
 * slot alone, but while it moves within the table (a message to the
 * cell's own endpoint): then it entered its new slot first, which holds it
 * and whose handle the object has (cell_holder_enter), and not this one's. */
static void cell_holder_leave(struct cell* c, const struct cap* k) {
    struct object* o = object_at(k->object);
    if (o->kind != SYS_OBJ_CELL || o->holder != c->index
        || o->holder_handle != (uint64_t)cap_handle(&c->caps, k))
    {
        return;
    }
    if (o->tell) {
        if (c->cell_tells == 0) {
            sv_die("bug: a Cell event waiting for a holder that counts none");
        }
        c->cell_tells--;
    }
    o->holder = OBJECT_NO_HOLDER;
    o->holder_handle = 0;
}

/* A capability into the cell's table: a slot naming object with rights,
 * the cell's record of an endpoint it holds with RECV, and the holders.
 * Its handle, or SYS_E_FULL. The record is found, or its place for a new
 * one, by a walk of the endpoint's list (endpoint_enter), as long as the
 * cells that hold RECV on the endpoint: no doorbell of tests/hello's makes
 * one, nor a round trip of tests/ping's, which carries no capability. */
static int64_t cap_enter(struct cell* c, uint32_t object, uint32_t rights) {
    int64_t h = cap_alloc(&c->caps, object, rights);
    if (h > 0) {
        endpoint_enter(&c->caps, &c->caps.slots[SYS_HANDLE_INDEX((uint64_t)h)], c->index);
        holder_enter(c, object, rights);
        cell_holder_enter(c, object, h);
    }
    return h;
}

int64_t cell_cap_give(struct cell* c, uint32_t object, uint32_t rights) {
    int64_t h = cap_enter(c, object, rights);
    if (h > 0) {
        object_hold(object, rights); /* a capability that was not: made, not moved */
    }
    return h;
}

/* A Channel capability with SEND leaves c's table as handle: the TAKEN
 * and CLOSED c is owed for its sends through it, those in its notes and
 * those its pending messages queued at the endpoint's peer will bring,
 * name no handle from now on (0), so that no event names a handle the
 * cell no longer holds, which a later capability may have once the table
 * has gone round its generations (cell/sys.h, SYS_HANDLE). They are still
 * owed, and their seqs say which send (docs/mailbox.md 3). Bound: the
 * notes, then the peer's queue. */
static void sends_forget(struct cell* c, uint64_t handle, uint32_t endpoint) {
    for (uint32_t i = 0; i < c->note_count; i++) { /* Bound: SYS_SENDS_PENDING_MAX */
        struct cell_note* n = &c->notes[(c->note_head + i) % SYS_SENDS_PENDING_MAX];
        if (n->handle == handle) {
            n->handle = 0;
        }
    }
    struct queue* q = object_queue(object_at(endpoint)->peer);
    for (uint32_t i = 0; i < q->count; i++) { /* Bound: SYS_CHANNEL_DEPTH */
        struct message* m = queue_at(q, i);
        if (m->pending && m->sender == c->index && m->sender_incarnation == c->incarnation
            && m->sender_handle == handle)
        {
            m->sender_handle = 0;
        }
    }
}

/* The slot leaves the table: its mappings go, as cell/sys.h says of
 * CAP_DROP, the cell's record of its endpoint with the cell's last slot
 * for it, the handle the record's events name with the slot (sv/cap.c,
 * endpoint_leave), and the holders. The capability itself goes on inside
 * a message or into another table, or the caller releases it. A slot's
 * two words of its kind's own are read by its kind (struct cap). */
static void cap_detach(struct cell* c, struct cap* k) {
    if (object_at(k->object)->kind == SYS_OBJ_CLIPBOARD) {
        clipboard_grant_left(c, (uint64_t)cap_handle(&c->caps, k));
    }
    holder_leave(c, k);
    cell_holder_leave(c, k);
    uint32_t kind = object_at(k->object)->kind;
    if (kind == SYS_OBJ_SPACE) {
        revision_forget(c, k); /* its event goes with it */
        space_release_cap(c, (uint32_t)(k - c->caps.slots));
    } else if (kind == SYS_OBJ_CHANNEL && (k->rights & SYS_RIGHT_SEND) != 0) {
        sends_forget(c, (uint64_t)cap_handle(&c->caps, k), k->object);
    } else if (kind == SYS_OBJ_MEMORY && k->mapped_ipa != 0) {
        /* A large grant can already be revoked, and task exit revokes all. */
        if (!k->unmapped && c->vm_made
            && task_unmap(c->vm.pidfd, k->mapped_ipa, memory_map_size(object_at(k->object))) < 0)
        {
            cell_dead(c, "could not revoke a Memory object");
        }
        c->memory_maps--;
        if (object_at(k->object)->mapping != NULL) {
            if (c->large_maps == 0) {
                sv_die("bug: a large mapping left a cell that counted none");
            }
            c->large_maps--;
        }
    }
    endpoint_leave(&c->caps, k);
    k->mapped_ipa = 0;
    k->unmapped = 0;
}

static void cap_leave(struct cell* c, struct cap* k) {
    cap_detach(c, k);
    cap_drop(&c->caps, k);
}

/* Into the new table before out of the old: for a moment both cells have
 * a record of an endpoint k names with RECV, each in its own table. */
int64_t cell_cap_move(struct cell* from, struct cap* k, struct cell* to) {
    int64_t h = cap_enter(to, k->object, k->rights);
    if (h < 0) {
        sv_die("bug: no room in a fresh table for a moved capability");
    }
    cap_leave(from, k);
    return h;
}

static void deliver_and_wake(struct cell* k);

/* The endpoint peer is closed for receivers: what is queued there is still
 * delivered, and a cell with credits there hears CLOSED once there is
 * nothing to take (deliver_message), each such cell in the order of the
 * indices. A delivery may give a cell a capability, and so change the
 * list: no record is held across one, and the walk goes on by the index
 * of the cell just served, found again in the list. */
static void closed_tell(struct object* peer) {
    struct receiver* r = peer->recv_first;
    /* Bound: every turn's record is of a cell above the last turn's, so
     * the turns are at most the cells, asserted. */
    for (uint32_t turns = 0; r != NULL; turns++) {
        if (turns == sv_cell_count) {
            sv_die("bug: an endpoint's list went on past the cells there are");
        }
        if (r->recv_held == 0 || !r->counted || r->credit == 0) {
            r = r->next; /* nothing ran: the list is as it was */
            continue;
        }
        uint32_t cell = r->cell;
        deliver_and_wake(sv_cell(cell));
        r = endpoint_receiver_from(peer, (uint64_t)cell + 1);
    }
}

/* The endpoints whose queues are to be discarded (docs/mailbox.md 2): a
 * worklist, not recursion, since releasing a queued message's capabilities
 * may close other directions. An endpoint is listed once. */
static uint32_t discard_list[SYS_OBJECTS_MAX];
static uint32_t discard_count;

/* The endpoints that lost their last holder since the last discard_run: a
 * Channel is freed as a pair, once neither end has a holder and both
 * queues are discarded, so not inside cap_release, where a queue may be
 * about to be discarded. An endpoint's holders reach zero once, since a
 * capability is only made from one, so it is listed once. */
static uint32_t unheld_list[SYS_OBJECTS_MAX];
static uint32_t unheld_count;

/* The share charged for an object of that owner; NULL for sv's own. */
static struct share* share_of(uint32_t owner) {
    return owner == OBJECT_OWNER_SV ? NULL : &sv_cell(owner)->share;
}

/* A capability with rights on object is destroyed: the object's count of
 * holders, the endpoint's counts and the close rule (docs/mailbox.md 2;
 * Decision 2 of docs/mailbox.md 13: close by count, drain then CLOSED, no
 * close op), or a Cell's stop (docs/mailbox.md 6): the capability of a
 * cell that has ended, or whose slot runs another cell by now, is inert.
 * An object nothing holds any more is freed, its slot's share charged no
 * longer: here, or for an endpoint in the discard_run that every caller
 * runs after its releases; a space's writes not yet committed go with it
 * (space_discard), and once its object is freed the store's walk may let
 * a new space go (space_unheld). A space still held whose capabilities
 * left are snapshot-only or the replicator's loses those writes too (space_cap_gone). */
static void cap_release(uint32_t object, uint32_t rights) {
    struct object* o = object_at(object);
    if (o->kind == SYS_OBJ_CELL && o->holds == 1 && sv_cell(o->cell)->incarnation == o->incarnation)
    {
        (void)sv_cell_stop(o->cell); /* SYS_E_INVALID once ended: inert */
    }
    uint32_t closed = object_release(object, rights);
    if ((closed & ENDPOINT_NO_SENDERS) != 0) {
        closed_tell(object_at(o->peer));
    }
    if ((closed & ENDPOINT_NO_RECEIVERS) != 0 && !o->discarded) {
        o->discarded = 1; /* closed for senders: nobody can ever take its queue */
        discard_list[discard_count++] = object;
        clipboard_closed(object);
        udp_closed(object);
        port_closed(object); /* a port bound to it reads no further (sv/port.c); a send
                                toward its end is SYS_E_CLOSED from now on, as toward
                                any end sv keeps (sv_holds in sv/main.c) */
    }
    if (!object_unheld(object)) {
        if (o->kind == SYS_OBJ_SPACE) {
            space_cap_gone(object);
        }
        return;
    }
    if (o->kind == SYS_OBJ_CHANNEL) {
        if (unheld_count == SYS_OBJECTS_MAX) {
            sv_die("bug: more endpoints without a holder than there are objects");
        }
        unheld_list[unheld_count++] = object;
    } else {
        uint32_t kind = o->kind;
        uint32_t space = o->space;
        if (kind == SYS_OBJ_SPACE) {
            space_discard(space);
        }
        if (kind == SYS_OBJ_CELL && sv_cell(o->cell)->incarnation == o->incarnation) {
            if (sv_cell(o->cell)->cell_object != object) {
                sv_die("bug: a spawned cell that does not name its Cell object");
            }
            sv_cell(o->cell)->cell_object = CELL_NO_OBJECT; /* freed before its cell ended */
        }
        object_free(object, share_of(o->owner));
        if (kind == SYS_OBJ_SPACE) {
            space_unheld(space); /* no object names the space now: the walk may let it go */
        }
    }
}

/* A reservation keeps the object's original rights alive while the borrower
 * holds a separate, attenuated grant. Only its return claim can reactivate it. */
static void loan_return(const struct loan_claim* claim) {
    if (claim->handle == 0) {
        return;
    }
    struct cell* c = sv_cell(claim->lender);
    if (c->incarnation != claim->incarnation
        || (c->state != CELL_RUNNABLE && c->state != CELL_WAITING))
    {
        return;
    }
    struct cap* k = cap_lookup_reserved(&c->caps, claim->handle);
    if (k == NULL || !k->dormant) {
        return;
    }
    if (c->loans == 0 || c->returned_count == SYS_LOANS_MAX) {
        sv_die("bug: return without a reserved notice");
    }
    c->returned[(c->returned_head + c->returned_count) % SYS_LOANS_MAX] = claim->handle;
    c->returned_count++;
    deliver_and_wake(c);
}

void cell_cap_close(struct cell* c, struct cap* k) {
    uint32_t          object = k->object;
    uint32_t          rights = k->rights;
    struct loan_claim claim = k->claim;
    if (k->dormant) {
        if (object_at(object)->kind == SYS_OBJ_CHANNEL && (rights & SYS_RIGHT_RECV) != 0) {
            object_at(object)->dormant_receivers--;
        }
        /* A returned borrower may be waiting for space on a full CQ. */
        uint64_t handle = (uint64_t)cap_handle(&c->caps, k);
        for (uint32_t i = 0; i < c->returned_count; i++) {
            if (c->returned[(c->returned_head + i) % SYS_LOANS_MAX] == handle) {
                for (uint32_t j = i + 1; j < c->returned_count; j++) {
                    c->returned[(c->returned_head + j - 1) % SYS_LOANS_MAX] =
                        c->returned[(c->returned_head + j) % SYS_LOANS_MAX];
                }
                c->returned_count--;
                break;
            }
        }
        c->loans--;
        cap_drop(&c->caps, k);
    } else {
        cap_leave(c, k);
    }
    cap_release(object, rights);
    loan_return(&claim);
}

static void note_push(const struct message* m, uint32_t kind);

/* Every discard listed, each queue once: a pending sender told CLOSED, the
 * capabilities inside each message released, which may list more. Bound:
 * SYS_OBJECTS_MAX endpoints, SYS_CHANNEL_DEPTH messages each. Decision 11
 * of docs/mailbox.md 13: the cascade is a loop, not recursion. Then the
 * Channels nothing holds are freed: an endpoint listed whose peer has no
 * holder either goes with it, and one whose peer went with it already is
 * passed over; nothing is made in between, so a listed index is still the
 * endpoint's or free. */
static void discard_run(void) {
    while (discard_count != 0) {
        uint32_t      e = discard_list[--discard_count];
        struct queue* q = object_queue(e);
        while (q->count != 0) {
            struct message* m = queue_peek(q);
            if (m->pending) {
                m->pending = 0;
                note_push(m, SYS_EVENT_CLOSED);
            }
            for (uint32_t i = 0; i < m->ncaps; i++) { /* Bound: SYS_MSG_CAPS */
                cap_release(m->caps[i].object, m->caps[i].rights);
                loan_return(&m->caps[i].claim);
            }
            queue_pop(q);
        }
        sv_queue_left(e); /* init's boot queue: what sv owed it goes with its messages */
    }
    while (unheld_count != 0) { /* Bound: SYS_OBJECTS_MAX; a free makes no entry */
        uint32_t e = unheld_list[--unheld_count];
        if (endpoint_unheld(e)) {
            (void)endpoint_pair_free(e, share_of(object_at(e)->owner));
        }
    }
}

/* The queues nothing can ever take are listed for discard (docs/mailbox.md
 * 3; Decision 18 of docs/mailbox.md 13): a capability inside a queued
 * message is held, so two Channels that each hold the other's last RECV
 * in their queues would stay for the run, with all they carry, charged as
 * they were when they were made, and no table leads to them. Where a cell
 * ends, every endpoint that counts a receiver and that no RECV in a
 * cell's table reaches (sv/cap.h, reach_unreached) is discarded as one
 * whose last RECV was dropped; the discard releases what its queue holds,
 * the other queue's RECV with it, and the cascade frees the rest. A cell
 * that parks such a cycle and lives on is charged for it until some cell
 * ends, its own end included. Before discard_run; untakeable_check after. */
static uint32_t untakeable_list[SYS_OBJECTS_MAX];
static uint32_t untakeable_count;

static void untakeable_discard(void) {
    untakeable_count = reach_unreached(untakeable_list);
    for (uint32_t i = 0; i < untakeable_count; i++) { /* Bound: SYS_OBJECTS_MAX */
        if (discard_count == SYS_OBJECTS_MAX) {
            sv_die("bug: more endpoints to discard than there are objects");
        }
        object_at(untakeable_list[i])->discarded = 1;
        discard_list[discard_count++] = untakeable_list[i];
        clipboard_closed(untakeable_list[i]);
        udp_closed(untakeable_list[i]);
        port_closed(untakeable_list[i]);
    }
}

/* What untakeable_discard counted on, checked once discard_run has run:
 * every RECV on a listed endpoint was inside a queue listed with it, so
 * the discards released them all and none counts a receiver any more. One
 * that did would be discarded and still take sends into a queue nothing
 * empties. A listed endpoint that went with its peer is a free entry. */
static void untakeable_check(void) {
    for (uint32_t i = 0; i < untakeable_count; i++) { /* Bound: SYS_OBJECTS_MAX */
        if (endpoint_receiving(untakeable_list[i])) {
            sv_die("bug: an endpoint nothing could take from still counts a receiver");
        }
    }
    untakeable_count = 0;
}

/* ---- Channels (docs/mailbox.md) ---------------------------------------- */

/* CHANNEL_CREATE: two endpoint objects, each the other's peer, with the
 * depth b and rights c and d, each including SEND or RECV.
 * Endpoint 0's handle is the result, endpoint 1's is written at a. */
static int64_t op_channel_create(struct cell* c, const struct sys_slot* s) {
    const uint64_t mask = SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE;
    if ((s->e | s->f) != 0 || s->b > SYS_CHANNEL_DEPTH) {
        return SYS_E_INVALID;
    }
    if ((s->c & (SYS_RIGHT_SEND | SYS_RIGHT_RECV)) == 0 || (s->c & ~mask) != 0
        || (s->d & (SYS_RIGHT_SEND | SYS_RIGHT_RECV)) == 0 || (s->d & ~mask) != 0)
    {
        return SYS_E_INVALID;
    }
    if (!cell_in_ram(c, s->a, sizeof(uint64_t))) {
        return SYS_E_BOUNDS;
    }
    if (objects_room(cell_share(c)) < 2) {
        return SYS_E_FULL;
    }
    int64_t r = cell_cap_reserve(c, 2);
    if (r < 0) {
        return r;
    }
    uint32_t e0;
    uint32_t e1;
    object_create_channel((uint32_t)s->b, c->charged, cell_share(c), &e0, &e1);
    int64_t h0 = cell_cap_give(c, e0, (uint32_t)s->c);
    int64_t h1 = cell_cap_give(c, e1, (uint32_t)s->d);
    if (h0 < 0 || h1 < 0) {
        sv_die("bug: capability slots counted free were not");
    }
    uint64_t v = (uint64_t)h1;
    memcpy(cell_ram_at(c, s->a), &v, sizeof v);
    return h0;
}

/* Is k, whose record of an endpoint r is, a taker of it (docs/mailbox.md
 * 4): live, holding RECV on it, and standing there or with a credit? */
static int taker(const struct receiver* r, const struct cell* k) {
    if (k->state != CELL_RUNNABLE && k->state != CELL_WAITING) {
        return 0;
    }
    if (r->recv_held == 0) {
        return 0; /* counted ahead of a capability that has not come */
    }
    return !r->counted || r->credit != 0;
}

/* The oldest message queued at any endpoint the cell may take from now,
 * and the cell's record of that endpoint; NULL when there is none. The
 * same pass finds in *closed a record of an endpoint the cell pulls from
 * with a credit left, closed for receivers and drained, which is owed
 * CLOSED (docs/mailbox.md 2). One walk per delivered event of the cell's
 * records in use (struct cap_table, records_first), one an endpoint it
 * holds RECV on, as many as the endpoints there are at most: what it
 * costs is the endpoints the cell takes from, and not the capabilities it
 * holds, so that a cell of a full table does not hold sv's lock longer for
 * it, which every other cell's doorbell waits for. Bound: the records
 * made. */
static struct message* oldest_takeable(
    struct cell* c, struct receiver** taker, struct receiver** closed) {
    struct message* best = NULL;
    *taker = NULL;
    *closed = NULL;
    uint32_t made = c->caps.top - 1 + CAP_AHEAD_MAX;
    uint32_t n = 0;
    for (struct receiver* r = cap_records_first(&c->caps); r != NULL;
         r = cap_records_next(&c->caps, r))
    {
        if (n++ == made) {
            sv_die("bug: a cell's records in use are more than its table made");
        }
        if (r->recv_held == 0 || (r->counted && r->credit == 0)) {
            continue; /* counted ahead of a capability that has not come, or no credit */
        }
        struct message* m = queue_peek(object_queue(r->object));
        if (m != NULL) {
            if (best == NULL || m->seq < best->seq) {
                best = m;
                *taker = r;
            }
        } else if (
            *closed == NULL && r->counted && object_at(object_at(r->object)->peer)->senders == 0)
        {
            *closed = r;
        }
    }
    return best;
}

/* A send completed, or its message was discarded (docs/mailbox.md 3): the
 * sender, if it is still the cell that sent, is owed the event, which
 * deliver puts on its CQ as its notes' turn comes. */
static void note_push(const struct message* m, uint32_t kind) {
    if (m->sender >= sv_cell_count) {
        return; /* sv's own message: nobody waits for it */
    }
    struct cell* k = sv_cell(m->sender);
    if (k->incarnation != m->sender_incarnation
        || (k->state != CELL_RUNNABLE && k->state != CELL_WAITING))
    {
        return; /* the sender ended, or its slot runs another cell */
    }
    if (k->note_count == SYS_SENDS_PENDING_MAX) {
        sv_die("bug: a cell owed more notes than it has sends pending");
    }
    struct cell_note* n = &k->notes[(k->note_head + k->note_count) % SYS_SENDS_PENDING_MAX];
    n->kind = kind;
    n->handle = m->sender_handle;
    n->seq = m->seq;
    k->note_count++;
    deliver_and_wake(k);
}

/* A device accepted, or discarded on disconnect, the oldest pending
 * message at its end of a channel. Device messages carry no capabilities. */
void cell_device_complete(struct queue* q, uint32_t kind) {
    struct message* m = queue_peek(q);
    if (m == NULL || !m->pending || m->ncaps != 0) {
        sv_die("bug: no pending device send to complete");
    }
    m->pending = 0;
    queue_pop(q);
    note_push(m, kind); /* queue_pop leaves the message bytes until the next push */
}

/* The oldest message at endpoint e leaves its queue into a taker, and the
 * send it completes is told (docs/mailbox.md 3): with depth 0 the taken
 * message's, else the one now entering the buffer, which the take moved
 * to position depth - 1. Then sv's own pending send, last, since a push
 * reuses the taken message's slot: an EXITED owed to init into the room
 * the take made in init's boot queue (sv/main.c, sv_queue_left), the one
 * place a message leaves a queue for a completion queue. */
static void queue_take(uint32_t e) {
    struct object*  o = object_at(e);
    struct queue*   q = object_queue(e);
    struct message* m = queue_peek(q);
    uint32_t        taken_pending = o->depth == 0 && m->pending;
    m->pending = 0;
    queue_pop(q);
    if (taken_pending) {
        note_push(m, SYS_EVENT_TAKEN); /* m's slot holds its bytes until a push reuses it */
    }
    if (o->depth != 0 && q->count >= o->depth) {
        struct message* b = queue_at(q, o->depth - 1);
        if (b->pending) {
            b->pending = 0;
            note_push(b, SYS_EVENT_TAKEN);
        }
    }
    sv_queue_left(e);
}

/* The next event's page on c's CQ, and a header into it. */
static struct sys_event* cq_entry(struct cell* c) {
    return (struct sys_event*)cell_ram_at(
        c, SYS_CQ_IPA + (uint64_t)(c->cq_head % SYS_CQ_ENTRIES) * SYS_PAGE_SIZE);
}

static void event_header(
    struct sys_event* e, uint64_t endpoint, uint32_t kind, uint64_t seq, uint32_t size) {
    e->endpoint = endpoint;
    e->size = size;
    e->kind = kind;
    e->seq = seq;
    e->ncaps = 0;
    e->reserved = 0;
    memset(e->caps, 0, sizeof e->caps);
}

/* The slot whose REVISION waits, at index i of c's list (struct cell,
 * revision_first): a Space capability's, in use. */
static struct cap* revision_slot(struct cell* c, uint32_t i) {
    struct cap* k = &c->caps.slots[i];
    if (i == 0 || i >= c->caps.top || k->generation == 0 || k->revision == 0
        || object_at(k->object)->kind != SYS_OBJ_SPACE)
    {
        sv_die("bug: a REVISION waits on a slot that is no Space capability's");
    }
    return k;
}

/* The oldest REVISION pending into e, its slot off the list (docs/kvr.md 2). */
static void revision_event(struct cell* c, struct sys_event* e) {
    struct cap* k = revision_slot(c, c->revision_first);
    uint64_t    v[2] = { (uint64_t)cap_handle(&c->caps, k), k->revision };
    event_header(e, 0, SYS_EVENT_REVISION, 0, sizeof v);
    memcpy(e->payload, v, sizeof v);
    c->revision_first = k->revision_next;
    if (c->revision_first == 0) {
        c->revision_last = 0;
    }
    k->revision = 0;
    k->revision_next = 0;
}

/* The Cell object SPAWN made for c, which names c's slot and incarnation
 * for as long as c->cell_object names it (cap_release, fresh_state). */
static struct object* cell_object_of(const struct cell* c) {
    struct object* o = object_at(c->cell_object);
    if (o->kind != SYS_OBJ_CELL || o->cell != c->index || o->incarnation != c->incarnation) {
        sv_die("bug: a cell's Cell object names another cell");
    }
    return o;
}

/* The cell a Cell object names rang STARTED or ended: the holder of its
 * capability is told with one event, however much happened since it last
 * took one (cell_tell_event), and a capability in transit takes the event
 * to the table it enters (cell_holder_enter). A holder that has ended
 * takes nothing (deliver_one). */
static void cell_tell(struct object* o) {
    if (!o->tell) {
        o->tell = true;
        if (o->holder != OBJECT_NO_HOLDER) {
            sv_cell(o->holder)->cell_tells++;
        }
    }
    if (o->holder != OBJECT_NO_HOLDER) {
        deliver_and_wake(sv_cell(o->holder));
    }
}

/* One STARTED or ENDED into e, for the Cell object of the lowest index
 * that c's table holds and that has an event waiting for c: ENDED once
 * its cell has ended, saying whether it had rung STARTED, else STARTED;
 * named by the handle c holds it by, which in the middle of a move within
 * the table is the slot that stays (cell_holder_leave). Found in the
 * object table, whatever c's table holds (sv/cap.c, object_next_told). */
static void cell_tell_event(struct cell* c, struct sys_event* e) {
    int64_t i = object_next_told(c->index);
    if (i < 0) {
        sv_die("bug: a cell counts Cell events its table does not hold");
    }
    struct object* o = object_at((uint32_t)i);
    uint64_t       handle = o->holder_handle;
    if (o->ended) {
        struct sys_ended v = { o->code, o->started ? SYS_ENDED_STARTED : 0 };
        event_header(e, handle, SYS_EVENT_ENDED, 0, sizeof v);
        memcpy(e->payload, &v, sizeof v);
    } else {
        event_header(e, handle, SYS_EVENT_STARTED, 0, 0);
    }
    o->tell = false;
    c->cell_tells--;
}

/* The cell's own events, in their order: COMMITTED (the flush is done),
 * FRAME, REVISION, the STARTED and ENDED of the cells whose Cell
 * capabilities it holds, then the hand's records. 1 when one was written. */
static int deliver_own(struct cell* c, struct sys_event* e) {
    if (c->returned_count != 0) {
        uint64_t    handle = c->returned[c->returned_head];
        struct cap* k = cap_lookup_reserved(&c->caps, handle);
        if (k == NULL || !k->dormant) {
            sv_die("bug: return notice without its reserved handle");
        }
        if (object_at(k->object)->kind == SYS_OBJ_CHANNEL && (k->rights & SYS_RIGHT_RECV) != 0) {
            object_at(k->object)->dormant_receivers--;
        }
        k->dormant = false;
        endpoint_enter(&c->caps, k, c->index);
        holder_enter(c, k->object, k->rights);
        cell_holder_enter(c, k->object, (int64_t)handle);
        c->returned_head = (c->returned_head + 1) % SYS_LOANS_MAX;
        c->returned_count--;
        c->loans--;
        event_header(e, handle, SYS_EVENT_RETURNED, 0, 0);
        return 1;
    }
    if (c->committed_pending != 0) {
        event_header(e, 0, SYS_EVENT_COMMITTED, 0, sizeof(uint64_t));
        memcpy(e->payload, &c->committed_pending, sizeof(uint64_t));
        c->committed_pending = 0;
        return 1;
    }
    if (c->frame_pending != 0) {
        uint64_t v[3] = { c->frame_pending, c->frame_pending_ns, display_mode()->period_ns };
        event_header(e, 0, SYS_EVENT_FRAME, 0, sizeof v);
        memcpy(e->payload, v, sizeof v);
        c->frame_pending = 0;
        return 1;
    }
    if (c->revision_first != 0) {
        revision_event(c, e);
        return 1;
    }
    if (c->cell_tells != 0) {
        cell_tell_event(c, e);
        return 1;
    }
    if (c->input_head != c->input_tail || c->input_move_pending) {
        const struct sys_input* r;
        if (c->input_head != c->input_tail) { /* the queue in order, then the latest move */
            r = &c->input_queue[c->input_tail % SYS_INPUT_QUEUE];
            c->input_tail++;
        } else {
            r = &c->input_move;
            c->input_move_pending = 0;
        }
        event_header(e, 0, SYS_EVENT_INPUT, 0, sizeof *r);
        memcpy(e->payload, r, sizeof *r);
        return 1;
    }
    return 0;
}

/* The oldest TAKEN or CLOSED the cell is owed for a send (docs/mailbox.md
 * 3): the send is no longer pending once the note is on the CQ. */
static int deliver_note(struct cell* c, struct sys_event* e) {
    if (c->note_count == 0) {
        return 0;
    }
    const struct cell_note* n = &c->notes[c->note_head % SYS_SENDS_PENDING_MAX];
    event_header(e, n->handle, n->kind, 0, sizeof(uint64_t));
    memcpy(e->payload, &n->seq, sizeof(uint64_t));
    c->note_head = (c->note_head + 1) % SYS_SENDS_PENDING_MAX;
    c->note_count--;
    if (c->pending == 0) {
        sv_die("bug: a note for a cell with no send pending");
    }
    c->pending--;
    return 1;
}

/* The message at the head of a queue carries more capabilities than the
 * cell's table has free and the table cannot grow by a step for them, at
 * every index or at its share or the machine's room (cell_cap_reserve):
 * the cell ends, as a fault ends it, since it can no longer take what is
 * sent to it; the message stays for another taker or the close
 * (docs/mailbox.md 5). Decision 18 of docs/mailbox.md 13: the cell, not
 * the run, where before B2 one capability a message ended the run through
 * cell_dead; init's end is still the run's, since nothing could start or
 * hear cells after it (docs/source.md 8), and init ends the run when a
 * role cell ends this way. */
static void receiver_full(struct cell* c) {
    cell_out_flush(c);
    say(c, "no room in its capability table for a message's capabilities: ended\n");
    if (c == sv_init_cell) {
        cell_dead(c, "no room in init's capability table");
        return;
    }
    if (sv_cell_stop(c->index) < 0) {
        sv_die("bug: a live cell could not be stopped");
    }
}

/* The oldest message the cell may take: its capabilities into the table
 * (no room for them ends the cell), a credit consumed where the cell
 * pulls, the send it completes told (Decision 4 of docs/mailbox.md 13:
 * taken means on the receiving cell's CQ). With none, CLOSED for an
 * endpoint the cell pulls from with a credit left, closed for receivers
 * and drained, its credits cleared (docs/mailbox.md 2). */
static int deliver_message(struct cell* c, struct sys_event* e) {
    struct receiver* r;
    struct receiver* closed;
    struct message*  m = oldest_takeable(c, &r, &closed);
    if (m == NULL) {
        if (closed == NULL) {
            return 0;
        }
        event_header(e, closed->pull_handle, SYS_EVENT_CLOSED, 0, sizeof(uint64_t));
        memset(e->payload, 0, sizeof(uint64_t));
        closed->credit = 0;
        return 1;
    }
    if (cell_cap_reserve(c, m->ncaps) < 0) {
        receiver_full(c);
        return 0;
    }
    /* The record of the endpoint the message is taken from, good to the
     * end: it goes with the cell's last slot for the endpoint, and nothing
     * here takes a slot from c, nor moves a record, a growth included; the
     * capabilities that enter below enter records of their own, and what
     * the take owes (queue_take) is delivered after this delivery, not
     * inside it (deliver). The event names the record's handle, one of its
     * slots with RECV (struct receiver, pull_handle). */
    uint64_t    endpoint = r->pull_handle;
    struct cap* named = cap_lookup(&c->caps, endpoint, SYS_OBJ_CHANNEL);
    if (named == NULL || named->object != r->object || (named->rights & SYS_RIGHT_RECV) == 0) {
        sv_die("bug: a record's handle names no slot of the cell's with RECV on its endpoint");
    }
    event_header(e, endpoint, SYS_EVENT_MESSAGE, m->seq, (uint32_t)m->size);
    e->ncaps = m->ncaps;
    for (uint32_t i = 0; i < m->ncaps; i++) { /* Bound: SYS_MSG_CAPS */
        int64_t h = cap_enter(c, m->caps[i].object, m->caps[i].rights);
        if (h < 0) {
            sv_die("bug: capability slots counted free were not");
        }
        c->caps.slots[SYS_HANDLE_INDEX((uint64_t)h)].claim = m->caps[i].claim;
        e->caps[i] = (uint64_t)h;
    }
    if (m->size != 0) {
        memcpy(e->payload, m->payload, m->size);
    }
    if (r->counted) {
        if (r->credit == 0) {
            sv_die("bug: a counted cell took a message without a credit");
        }
        r->credit--;
    }
    queue_take(r->object);
    return 1;
}

/* Appends the cell's events to its CQ while it has room (cell/sys.h,
 * "Protocol"): its own, then the notes it is owed, then messages, oldest
 * first, or a CLOSED for an endpoint it pulls from. The cell may be
 * running on another core (docs/m3.md 2): its cq_tail only grows, so one
 * read of it is a safe bound, and the barriers here pair with the
 * runtime's (cell/hcall.c). A cell that has ended gets nothing. */
static void deliver_one(struct cell* c) {
    if (c->state == CELL_DONE || c->state == CELL_FREE || c->stopping) {
        return; /* a cell about to end takes nothing more */
    }
    volatile struct sys_ring* ring = c->ring;
    uint32_t                  tail = ring->cq_tail;
    __asm__ volatile("dmb ishld" ::: "memory"); /* the cell's reads of what it released are done */
    if (c->cq_head - tail > SYS_CQ_ENTRIES) {
        cell_dead(c, "cell moved cq_tail past cq_head");
        return;
    }
    /* Bound: room is at most SYS_CQ_ENTRIES. */
    for (uint32_t room = SYS_CQ_ENTRIES - (c->cq_head - tail); room > 0; room--) {
        struct sys_event* e = cq_entry(c);
        if (!deliver_own(c, e) && !deliver_note(c, e) && !deliver_message(c, e)) {
            break;
        }
        c->cq_head++;
    }
    __asm__ volatile(
        "dmb ish" ::
            : "memory"); /* the entries are in memory before the head says so */
    ring->cq_head = c->cq_head;
    clipboard_resume();
    udp_resume();
    port_resume(); /* a port's queue may have room again (docs/m6.md 2) */
}

/* Asleep in WAIT with an event to show: the cell is runnable, and its
 * thread wakes and finishes the drain (cell_turn). The first cell that
 * a doorbell which may hand off (serve) makes runnable is not woken yet:
 * serve does that at the doorbell's end, or runs the cell itself. A second
 * one makes the doorbell a fan-out: both wake, and so does every later one.
 * Never put off: a cell that lends its thread, which is not asleep and is
 * kicked (cell_wake), and a cell on a borrowed thread, which that thread
 * finds runnable again at its next turn (lend_turn). A paused cell stays
 * in WAIT, its events on its queue, until it is resumed (cell_pause). */
static void wake_if_waiting(struct cell* k) {
    if (k->state != CELL_WAITING || k->paused || k->cq_head == k->ring->cq_tail) {
        return;
    }
    sv_cell_state_set(k, CELL_RUNNABLE);
    if (handoff_from == NULL || k->lent != NULL || k->borrower != NULL) {
        cell_wake(k);
        return;
    }
    if (handoff_to == NULL) {
        handoff_to = k;
        return;
    }
    cell_wake(handoff_to);
    cell_wake(k);
    handoff_to = NULL;
    handoff_from = NULL;
}

void cell_handoff_off(void) {
    if (!sv_locked()) {
        sv_die("bug: a hand-off given up without the lock");
    }
    if (handoff_to != NULL) {
        cell_wake(handoff_to);
    }
    handoff_to = NULL;
    handoff_from = NULL;
}

/* One delivery runs at a time: a take completes a send and so owes
 * another cell a note, perhaps the cell being delivered to, so a delivery
 * asked for while one runs is noted and run after it, a loop, not
 * recursion. The cells asked for meanwhile wait in a queue through struct
 * cell, each in it once however often it is asked for, and are served in
 * the order they were first asked for: what a delivery costs is the cells
 * it reaches, not the cells there are. Bound: every turn takes a message
 * from a queue nothing adds to under the lock but sv, an EXITED it owed
 * init for each message taken from init's boot queue (queue_take), and
 * those are at most the cells. */
static uint32_t     deliver_depth;
static struct cell* deliver_first; /* the queue's oldest, NULL when it is empty */
static struct cell* deliver_last;  /* its newest, which the next one follows */

/* c joins the queue of the delivery that runs, unless it is in it. */
static void deliver_later(struct cell* c) {
    if (!sv_locked()) {
        sv_die("bug: a delivery queued without the lock");
    }
    if (c->deliver_queued) {
        return;
    }
    c->deliver_queued = 1;
    c->deliver_next = NULL;
    if (deliver_last == NULL) {
        deliver_first = c;
    } else {
        deliver_last->deliver_next = c;
    }
    deliver_last = c;
}

static void deliver(struct cell* c) {
    if (!sv_locked()) {
        sv_die("bug: delivery without the lock");
    }
    if (deliver_depth != 0) {
        deliver_later(c);
        return;
    }
    if (deliver_first != NULL || deliver_last != NULL) {
        sv_die("bug: cells queued for a delivery and none runs");
    }
    deliver_depth = 1;
    deliver_one(c);
    while (deliver_first != NULL) {
        struct cell* k = deliver_first;
        deliver_first = k->deliver_next;
        if (deliver_first == NULL) {
            deliver_last = NULL;
        }
        k->deliver_next = NULL;
        k->deliver_queued = 0; /* before its turn, which may ask for it again */
        deliver_one(k);
        wake_if_waiting(k);
    }
    deliver_depth = 0;
}

/* k's events onto its CQ; asleep in WAIT, its thread wakes once it has one. */
static void deliver_and_wake(struct cell* k) {
    if (deliver_depth != 0) {
        deliver_later(k); /* woken by the delivery running */
        return;
    }
    deliver(k);
    wake_if_waiting(k);
}

void cell_deliver(struct cell* c) {
    deliver_and_wake(c);
}

/* The messages queued at endpoint e to its takers, the one after the last
 * served first (docs/mailbox.md 4), until the queue is empty or none can
 * take. */
static void offer(uint32_t e);

void cell_offer(uint32_t endpoint) {
    offer(endpoint);
}

/* The cells with an index lo to hi that hold RECV on the endpoint e, in
 * the order of their indices: each that is a taker is delivered to, and a
 * take moves the cursor to it. A delivery may give a cell a capability, to
 * this endpoint too, and so change the list: no record is held across one,
 * and the walk goes on by the index of the cell just served, found again
 * in the list. A cell that comes to hold the endpoint meanwhile is asked
 * if its index is still ahead, as taker decided at a cell's turn when the
 * walk was of the cells' table. */
static void offer_cells(uint32_t e, uint64_t lo, uint64_t hi) {
    struct object*   o = object_at(e);
    struct queue*    q = object_queue(e);
    struct receiver* r = endpoint_receiver_from(o, lo);
    /* Bound: every turn's record is of a cell above the last turn's, so
     * the turns are at most the cells, asserted. */
    for (uint32_t turns = 0; q->count != 0 && r != NULL && r->cell <= hi; turns++) {
        if (turns == sv_cell_count) {
            sv_die("bug: an offer went on past the cells there are");
        }
        uint32_t     cell = r->cell;
        struct cell* k = sv_cell(cell);
        if (!taker(r, k)) {
            r = r->next; /* nothing ran: the list is as it was */
            continue;
        }
        uint32_t before = q->count;
        deliver_and_wake(k);
        if (q->count != before) {
            o->cursor = cell;
        }
        r = endpoint_receiver_from(o, (uint64_t)cell + 1);
    }
}

static void offer(uint32_t e) {
    /* The cursor as the offer begins: a take moves it, and the walk goes
     * on from where it began, the cells after it first and then those up
     * to it, each once. */
    uint32_t after = object_at(e)->cursor;
    offer_cells(e, (uint64_t)after + 1, UINT32_MAX);
    offer_cells(e, 0, after);
}

/* The e handles at d of a MSG_SEND or a SPAWN, into sent and caps: each
 * valid, none the endpoint sent on nor its peer, where the message lands
 * (a direction's last RECV parked in its own queue would never close it:
 * Decision 18 of docs/mailbox.md 13), no two the same (docs/mailbox.md 3).
 * Their count, or an error, before anything moves: Decision 6, handles
 * move, with their rights as they are. */
static int64_t read_handles(
    struct cell*      c,
    uint64_t          d,
    uint64_t          e,
    const struct cap* ep,
    struct cap**      sent,
    struct msg_cap*   caps) {
    if (e > SYS_MSG_CAPS || (d == 0) != (e == 0)) {
        return SYS_E_INVALID;
    }
    if (e == 0) {
        return 0;
    }
    if (!cell_in_ram(c, d, e * sizeof(struct sys_attachment))) {
        return SYS_E_BOUNDS;
    }
    struct sys_attachment handles[SYS_MSG_CAPS];
    uint32_t              loans = c->loans;
    memcpy(handles, cell_ram_at(c, d), e * sizeof(handles[0])); /* a copy: untrusted */
    for (uint64_t i = 0; i < e; i++) {                          /* Bound: SYS_MSG_CAPS */
        struct cap* k = cap_lookup(&c->caps, handles[i].handle, 0);
        if (k == NULL || k == ep || (ep != NULL && k->object == object_at(ep->object)->peer)) {
            return SYS_E_INVALID;
        }
        for (uint64_t j = 0; j < i; j++) {
            if (sent[j] == k) {
                return SYS_E_INVALID;
            }
        }
        if ((k->rights & SYS_RIGHT_TRANSFER) == 0) {
            return SYS_E_RIGHTS;
        }
        uint32_t rights = handles[i].rights == SYS_RIGHT_SAME ? k->rights : handles[i].rights;
        if ((rights & ~k->rights) != 0 || (rights & ~SYS_RIGHT_DELEGATE) == 0) {
            return SYS_E_RIGHTS;
        }
        uint32_t kind = object_at(k->object)->kind;
        if ((kind == SYS_OBJ_MEMORY || kind == SYS_OBJ_SPACE || kind == SYS_OBJ_DISPLAY)
            && (rights & SYS_RIGHT_READ) == 0)
        {
            return SYS_E_RIGHTS; /* A writable mapping is necessarily readable. */
        }
        sent[i] = k;
        caps[i] = (struct msg_cap){ .object = k->object, .rights = rights };
        switch (handles[i].disposition) {
            case SYS_CAP_MOVE: break;
            case SYS_CAP_LEND:
                if (++loans > SYS_LOANS_MAX) {
                    return SYS_E_FULL;
                }
                caps[i].claim = (struct loan_claim){
                    .lender = c->index, .incarnation = c->incarnation, .handle = handles[i].handle
                };
                caps[i].rights &= ~SYS_RIGHT_DELEGATE;
                break;
            default: return SYS_E_INVALID;
        }
    }
    return (int64_t)e;
}

/* Called under the same lock as delivery after the operation can no longer
 * fail. A loan reserves the original hold; a narrowed move replaces it. */
static void attachment_sent(struct cell* c, struct cap* k, const struct msg_cap* sent) {
    if (sent->claim.handle != 0) {
        object_hold(k->object, sent->rights);
        cap_detach(c, k);
        k->dormant = true;
        c->loans++;
        if (object_at(k->object)->kind == SYS_OBJ_CHANNEL && (k->rights & SYS_RIGHT_RECV) != 0) {
            object_at(k->object)->dormant_receivers++;
        }
    } else {
        uint32_t object = k->object;
        uint32_t rights = k->rights;
        cap_leave(c, k);
        if (rights != sent->rights) {
            object_hold(object, sent->rights);
            cap_release(object, rights);
        }
    }
}

/* MSG_SEND (docs/mailbox.md 3, 5): the payload at b (c bytes) and the e
 * handles at d queue at the peer endpoint and go to its takers; then each
 * handle leaves this cell's table, so that a refused send moves nothing.
 * The result says whether the send completed at once or is pending:
 * Decision 3 of docs/mailbox.md 13, at once when taken during the send or
 * into the buffer, pending until its message enters the buffer; and
 * Decision 14, a full queue is SYS_E_FULL, no ROOM event. */
static int64_t op_msg_send(struct cell* c, const struct sys_slot* s) {
    if (s->f != 0 || (s->flags & ~(uint32_t)SYS_MSG_NOW) != 0) {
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
    if (s->c == 0 ? s->b != 0 : !cell_in_ram(c, s->b, s->c)) {
        return s->c == 0 ? SYS_E_INVALID : SYS_E_BOUNDS;
    }
    struct cap*    sent[SYS_MSG_CAPS];
    struct msg_cap caps[SYS_MSG_CAPS];
    int64_t        n = read_handles(c, s->d, s->e, ep, sent, caps);
    if (n < 0) {
        return n;
    }
    uint32_t       peer = object_at(ep->object)->peer;
    const uint8_t* payload = s->c == 0 ? NULL : cell_ram_at(c, s->b);
    /* A port's end: the bytes go to the Mac (docs/m6.md 2). */
    if (clipboard_peer(peer)) {
        return n == 0 ? clipboard_send(c, s, peer, payload) : SYS_E_INVALID;
    }
    if (udp_peer(peer)) {
        return n == 0 ? udp_send(payload, s->c) : SYS_E_INVALID;
    }
    uint32_t port = port_of_endpoint(peer);
    if (port != PORT_COUNT) {
        if (n != 0 || s->c == 0) {
            return SYS_E_INVALID; /* a capability cannot cross; an empty message says nothing */
        }
        return port_send(port, payload, s->c);
    }
    struct object* o = object_at(peer);
    if (o->receivers == 0) {
        return SYS_E_CLOSED; /* nobody could ever take it (docs/mailbox.md 2) */
    }
    struct queue*   q = object_queue(peer);
    struct message* m = queue_push(
        q, payload, s->c, caps, (uint32_t)n, c->index, c->incarnation, s->a);
    if (m == NULL) {
        return SYS_E_FULL;
    }
    uint64_t seq = m->seq;
    offer(peer);
    int64_t result = 0;
    if (q->count != 0 && queue_at(q, q->count - 1)->seq == seq && q->count - 1 >= o->depth) {
        /* Still queued, past the buffer: pending, unless the sender asked
         * for now or has too many pending already, in which case the
         * message leaves the tail and the handles stay where they are. */
        if ((s->flags & SYS_MSG_NOW) != 0 || c->pending == SYS_SENDS_PENDING_MAX) {
            queue_pop_last(q);
            return SYS_E_FULL;
        }
        m->pending = 1;
        c->pending++;
        result = (int64_t)seq;
    }
    /* The handles leave after the offer, so that a refusal leaves them
     * where they were; a cell that took its own message just now was
     * checked for room with them still here (docs/mailbox.md 5). */
    for (int64_t i = 0; i < n; i++) { /* Bound: SYS_MSG_CAPS */
        attachment_sent(c, sent[i], &caps[i]);
    }
    discard_run();
    return result;
}

/* MSG_RECV (docs/mailbox.md 4): b credits on the endpoint a, the cell
 * counted there from now (Decision 5 of docs/mailbox.md 13: standing by
 * default, counted by opt-in, for good); with SYS_RECV_CANCEL and b = 0,
 * its credits cleared. What the credits let it take is delivered now, so
 * that a WAIT in the same doorbell finds it. */
static int64_t op_msg_recv(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0 || (s->flags & ~(uint32_t)SYS_RECV_CANCEL) != 0) {
        return SYS_E_INVALID;
    }
    struct cap* ep = cap_lookup(&c->caps, s->a, SYS_OBJ_CHANNEL);
    if (ep == NULL) {
        return SYS_E_INVALID;
    }
    if ((ep->rights & SYS_RIGHT_RECV) == 0) {
        return SYS_E_RIGHTS;
    }
    const struct object* o = object_at(ep->object);
    struct receiver*     r = cap_receiver(&c->caps, ep); /* the handle's slot's own: no search */
    if ((s->flags & SYS_RECV_CANCEL) != 0) {
        if (s->b != 0) {
            return SYS_E_INVALID;
        }
        r->counted = 1;
        r->credit = 0;
        r->pull_handle = s->a;
        return 0;
    }
    if (s->b == 0 || s->b > SYS_CQ_ENTRIES) {
        return SYS_E_INVALID;
    }
    if (r->credit + s->b > SYS_CQ_ENTRIES) {
        return SYS_E_INVALID; /* a cell cannot hold more events than its CQ */
    }
    /* Closed for receivers and drained at the pull: nothing will ever
     * come (docs/mailbox.md 2), so the credits become the CLOSED event
     * the delivery below puts on the CQ, which ends a WAIT a pushed pull
     * came with, and the op says so too (Decision 17 of docs/mailbox.md 13). */
    int closed = object_queue(ep->object)->count == 0 && object_at(o->peer)->senders == 0;
    r->counted = 1;
    r->credit += (uint8_t)s->b;
    r->pull_handle = s->a;
    deliver(c);
    /* The record is the cell's still: it goes with the cell's last slot
     * for the endpoint, and only the cell's own ops and its end take a
     * slot of its table, neither of which a delivery runs. */
    return closed ? SYS_E_CLOSED : r->credit;
}

/* CAP_CLONE (docs/mailbox.md 5; Decision 6 of docs/mailbox.md 13): a
 * second handle to a's object with the rights b, a nonzero subset of a's
 * that never includes WRITE, so that an object has one writer at a time;
 * the endpoint's counts grow by them. */
static int64_t op_cap_clone(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0 || s->b == 0) {
        return SYS_E_INVALID;
    }
    struct cap* k = cap_lookup(&c->caps, s->a, 0);
    if (k == NULL) {
        return SYS_E_INVALID;
    }
    if ((k->rights & SYS_RIGHT_DUPLICATE) == 0 || (s->b & ~(uint64_t)k->rights) != 0
        || ((s->b & SYS_RIGHT_WRITE) != 0 && object_at(k->object)->kind != SYS_OBJ_CLIPBOARD)
        || (s->b & ~((uint64_t)SYS_RIGHT_DELEGATE)) == 0)
    {
        return SYS_E_RIGHTS;
    }
    int64_t r = cell_cap_reserve(c, 1); /* k stays where it is: the table never moves */
    if (r < 0) {
        return r;
    }
    return cell_cap_give(c, k->object, (uint32_t)s->b);
}

/* A spawn's word (cell/sys.h, SYS_SPAWN_WORD_MAX), copied from the cell,
 * whose memory is untrusted, into word: 0, or SYS_E_BOUNDS for one not in
 * its RAM and SYS_E_INVALID for one that is empty, has no NUL within the
 * limit or holds a byte that is not a letter, a digit, "-" or "_". */
static int64_t spawn_word(struct cell* c, uint64_t ipa, char* word) {
    if (!cell_in_ram(c, ipa, SYS_SPAWN_WORD_MAX)) {
        return SYS_E_BOUNDS;
    }
    memcpy(word, cell_ram_at(c, ipa), SYS_SPAWN_WORD_MAX);
    uint32_t n = 0;
    while (n < SYS_SPAWN_WORD_MAX && word[n] != 0) { /* Bound: the word */
        char b = word[n];
        if (!((b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '-'
              || b == '_'))
        {
            return SYS_E_INVALID;
        }
        n++;
    }
    return n == 0 || n == SYS_SPAWN_WORD_MAX ? SYS_E_INVALID : 0;
}

static int64_t spawn_binding(struct cell* c, bool named, uint32_t* binding) {
    struct cap* source = cap_lookup(&c->caps, c->store_handle, SYS_OBJ_SPACE);
    uint32_t    need = SYS_RIGHT_READ | SYS_RIGHT_DELEGATE;
    if (!named || !source || (source->rights & need) != need)
        return SYS_E_RIGHTS;
    *binding = source->object;
    return 0;
}

static int64_t spawn_handle(struct cell* c, uint32_t object) {
    int64_t h = cell_cap_give(c, object, SYS_RIGHT_WRITE | SYS_RIGHT_TRANSFER);
    if (h < 0)
        sv_die("bug: a capability slot counted free was not");
    return h;
}

/* Compare names only within the selected row. The image sizes and access
 * masks were validated before the names pointer was returned. */
static int64_t program_bindings(
    struct cell*                       c,
    const struct sys_slot*             s,
    const struct sys_namespace_access* access,
    const char*                        names,
    const char*                        word) {
    if (s->c >= SYS_NAMESPACE_SLOTS || (!s->c != !s->b))
        return SYS_E_INVALID;
    if (s->c && !cell_in_ram(c, s->b, s->c * SYS_NAMESPACE_NAME))
        return SYS_E_BOUNDS;
    uint32_t missing = access->reads & ~1u;
    for (uint32_t i = 0; i < s->c; i++) {
        const char* given = (const char*)cell_ram_at(c, s->b + i * SYS_NAMESPACE_NAME);
        uint32_t    before = missing;
        for (uint32_t j = 1; j < SYS_NAMESPACE_SLOTS; j++) {
            if ((missing & (1u << j))
                && !memcmp(given, names + (j - 1) * SYS_NAMESPACE_NAME, SYS_NAMESPACE_NAME))
            {
                missing &= ~(1u << j);
                break;
            }
        }
        if (before == missing)
            return SYS_E_INVALID;
    }
    uint32_t refused = missing ? missing : (access->writes & ~1u);
    if (refused) {
        const char* name = names + (__builtin_ctz(refused) - 1) * SYS_NAMESPACE_NAME;
        print_str(SV_STDERR, word ? word : "program");
        print_str(SV_STDERR, missing ? " needs " : " writes ");
        char label[SYS_NAMESPACE_NAME + 1] = { 0 };
        memcpy(label, name, SYS_NAMESPACE_NAME);
        print_str(SV_STDERR, label);
        print_str(SV_STDERR, "\n");
        return SYS_E_INVALID;
    }
    return 0;
}

static int64_t op_program_resolve(struct cell* c, const struct sys_slot* s) {
    if (s->b || s->c || s->d || s->e || s->f)
        return SYS_E_INVALID;
    if (!cell_in_ram(c, s->a, sizeof(struct sys_program_key)))
        return SYS_E_BOUNDS;
    struct sys_program_key key;
    memcpy(&key, cell_ram_at(c, s->a), sizeof key);
    const struct program_binary* p = program_find(key.code);
    if (p)
        return memcmp(p->interface.key.boot, key.boot, sizeof key.boot) ? SYS_E_INVALID : 0;
    return sv_request_program(c, &key);
}

static int64_t op_spawn_program(struct cell* c, const struct sys_slot* s) {
    uint64_t direction = s->e & ~(uint64_t)SYS_RIGHT_DELEGATE;
    if (direction != SYS_RIGHT_SEND && direction != SYS_RIGHT_RECV)
        return SYS_E_INVALID;
    if (!cell_in_ram(c, s->a, sizeof(struct sys_program_key)))
        return SYS_E_BOUNDS;
    struct sys_program_key key;
    memcpy(&key, cell_ram_at(c, s->a), sizeof key);
    const struct program_binary* p = program_find(key.code);
    if (!p || memcmp(p->interface.key.boot, key.boot, sizeof key.boot))
        return SYS_E_INVALID;
    if (p->asset_size && !p->assets)
        return p->asset_error ? p->asset_error : SYS_E_RIGHTS;
    struct sys_namespace_access access;
    const char*                 names = NULL;
    if (!namespace_access(object_at(p->object)->host, p->size, 0, &access, &names))
        return SYS_E_INVALID;
    bool        named = p->interface.named || access.reads;
    char        explicit_word[SYS_SPAWN_WORD_MAX];
    const char* word = named ? p->interface.word : NULL;
    if (s->f) {
        if (!named)
            return SYS_E_INVALID;
        int64_t r = spawn_word(c, s->f, explicit_word);
        if (r < 0)
            return r;
        word = explicit_word;
    }
    if (word && !word[0])
        return SYS_E_INVALID;
    int64_t r = program_bindings(c, s, &access, names, word);
    if (r < 0)
        return r;
    uint32_t binding = CELL_NO_OBJECT;
    if (s->c && (r = spawn_binding(c, named, &binding)) < 0)
        return r;
    struct cap* boot = cap_lookup(&c->caps, s->d, SYS_OBJ_CHANNEL);
    if (!boot)
        return SYS_E_INVALID;
    uint32_t need = (uint32_t)s->e | SYS_RIGHT_TRANSFER;
    if ((boot->rights & need) != need)
        return SYS_E_RIGHTS;
    struct msg_cap cap = { .object = boot->object, .rights = (uint32_t)s->e };
    r = cell_cap_reserve(c, 1);
    if (r < 0)
        return r;
    struct cell_entry entry = {
        .bindings = access.reads & ~1u, .one_writer = !!(access.writes & 1u), .program = p
    };
    r = sv_cell_spawn(c, entry, word, binding, NULL, 0, &cap, 1);
    if (r < 0)
        return r;
    int64_t handle = spawn_handle(c, (uint32_t)r); /* before transfer can deliver into c */
    attachment_sent(c, boot, &cap);
    discard_run();
    return handle;
}

/* SPAWN (docs/mailbox.md 6; Decision 9 of docs/mailbox.md 13: no System
 * handle, an entry index, a Cell capability with WRITE and TRANSFER whose drop
 * ends the cell): a cell from this cell's binary with the entry a, its
 * first message the payload and the handles as MSG_SEND takes them, named
 * by the word at f when f is not 0; the handles leave this table for the
 * new cell's, and the Cell capability comes back. */
static int64_t op_spawn(struct cell* c, const struct sys_slot* s) {
    if (s->c > SYS_MSG_MAX) {
        return SYS_E_INVALID;
    }
    if (s->c == 0 ? s->b != 0 : !cell_in_ram(c, s->b, s->c)) {
        return s->c == 0 ? SYS_E_INVALID : SYS_E_BOUNDS;
    }
    char word[SYS_SPAWN_WORD_MAX];
    if (s->f != 0) {
        int64_t w = spawn_word(c, s->f, word);
        if (w < 0) {
            return w;
        }
    }
    struct sys_namespace_access access;
    const struct object*        binary = object_at(c->binary_object);
    if (!namespace_access(binary->host, c->binary_size, s->a, &access, NULL)
        || s->flags != (access.reads & ~1u) || (access.writes & ~1u))
    {
        return SYS_E_INVALID;
    }
    uint32_t binding = CELL_NO_OBJECT;
    if (s->flags) {
        int64_t r = spawn_binding(c, s->f != 0, &binding);
        if (r < 0)
            return r;
    }
    struct cap*    sent[SYS_MSG_CAPS];
    struct msg_cap caps[SYS_MSG_CAPS];
    int64_t        n = read_handles(c, s->d, s->e, NULL, sent, caps);
    if (n < 0) {
        return n;
    }
    int64_t r = cell_cap_reserve(c, 1); /* for the Cell handle */
    if (r < 0) {
        return r;
    }
    const uint8_t* payload = s->c == 0 ? NULL : cell_ram_at(c, s->b);
    int64_t        object = sv_cell_spawn(
        c,
        (struct cell_entry){ .index = s->a, .bindings = s->flags, .one_writer = c->one_writer },
        s->f != 0 ? word : NULL,
        binding,
        payload,
        s->c,
        caps,
        (uint32_t)n);
    if (object < 0) {
        return object;
    }
    int64_t handle = spawn_handle(c, (uint32_t)object);
    /* They entered the new cell's table with its first message, and leave
     * this one now, as in cell_cap_move. */
    for (int64_t i = 0; i < n; i++) { /* Bound: SYS_MSG_CAPS */
        attachment_sent(c, sent[i], &caps[i]);
    }
    discard_run();
    return handle;
}

/* STARTED (cell/sys.h): the cell's start is done. A spawned cell's
 * holder is told (cell_tell). */
static int64_t op_started(struct cell* c, const struct sys_slot* s) {
    if ((s->a | s->b | s->c | s->d | s->e | s->f) != 0 || c->started) {
        return SYS_E_INVALID;
    }
    c->started = true;
    if (c->cell_object != CELL_NO_OBJECT) {
        struct object* o = cell_object_of(c);
        o->started = true;
        cell_tell(o);
    }
    return 0;
}

void cell_program_endpoint(struct cell* c, const struct msg_cap* boot) {
    int64_t h = cap_enter(c, boot->object, boot->rights);
    if (h < 0)
        sv_die("bug: no slot for a spawned program's endpoint");
    cell_set_boot_cap(c, h);
}

void cell_first_message(
    struct cell*          c,
    const uint8_t*        payload,
    uint64_t              size,
    const struct msg_cap* caps,
    uint32_t              ncaps) {
    if (c->cq_head != 0 || size > SYS_MSG_MAX || ncaps > SYS_MSG_CAPS) {
        sv_die("bug: a first message that is not first, or past the limits");
    }
    struct sys_event* e = cq_entry(c);
    event_header(e, 0, SYS_EVENT_MESSAGE, message_seq_next(), (uint32_t)size);
    e->ncaps = ncaps;
    for (uint32_t i = 0; i < ncaps; i++) { /* Bound: SYS_MSG_CAPS */
        int64_t h = cap_enter(c, caps[i].object, caps[i].rights);
        if (h < 0) {
            sv_die("bug: a fresh table with no room for a first message's capabilities");
        }
        c->caps.slots[SYS_HANDLE_INDEX((uint64_t)h)].claim = caps[i].claim;
        e->caps[i] = (uint64_t)h;
    }
    if (size != 0) {
        memcpy(e->payload, payload, size);
    }
    c->cq_head = 1; /* before the cell runs: no barrier to pair with yet */
    c->ring->cq_head = 1;
}

void cell_committed(struct cell* c, uint64_t generation) {
    if (c->state == CELL_DONE || c->state == CELL_FREE) {
        return;
    }
    c->committed_pending = generation;
    deliver_and_wake(c);
}

/* The REVISION pending for the slot k, if one is, leaves the list: the
 * handle is leaving the cell, and an event naming it would name nothing.
 * What keeps the list within a cell's live handles. Bound: the list, at
 * most the slots the table made. */
static void revision_forget(struct cell* c, struct cap* k) {
    if (k->revision == 0) {
        return;
    }
    uint32_t index = (uint32_t)(k - c->caps.slots);
    uint32_t before = 0;
    uint32_t i = c->revision_first;
    for (uint32_t n = 0; i != index; n++) {
        if (i == 0 || n == c->caps.top) {
            sv_die("bug: a slot's REVISION waits on no list of its cell's");
        }
        before = i;
        i = revision_slot(c, i)->revision_next;
    }
    if (before == 0) {
        c->revision_first = k->revision_next;
    } else {
        revision_slot(c, before)->revision_next = k->revision_next;
    }
    if (c->revision_last == index) {
        c->revision_last = before;
    }
    k->revision = 0;
    k->revision_next = 0;
}

int cell_revision(struct cell* c, uint32_t slot, uint64_t generation) {
    if (c->state == CELL_DONE || c->state == CELL_FREE) {
        return 0;
    }
    struct cap* k = &c->caps.slots[slot];
    if (slot == 0 || slot >= c->caps.top || generation == 0 || k->generation == 0
        || object_at(k->object)->kind != SYS_OBJ_SPACE)
    {
        sv_die("bug: a REVISION for a slot that is no Space capability's, or of no generation");
    }
    if (k->revision == generation) {
        return 0; /* noted for another window of the handle's */
    }
    if (k->revision == 0) { /* at the end of the list */
        k->revision_next = 0;
        if (c->revision_last == 0) {
            c->revision_first = slot;
        } else {
            revision_slot(c, c->revision_last)->revision_next = slot;
        }
        c->revision_last = slot;
    }
    k->revision = generation; /* one event, the newest revision */
    return 1;
}

void cell_input(struct cell* c, const struct sys_input* r) {
    if (c->state == CELL_DONE || c->state == CELL_FREE) {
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
    if (c->state == CELL_DONE || c->state == CELL_FREE) {
        return;
    }
    c->frame_pending = frame;
    c->frame_pending_ns = when_ns;
    deliver_and_wake(c);
}

/* WAIT: completes with the number of unread events when the CQ is not
 * empty: 1, with the result set. Otherwise the cell waits: 0, the slot
 * stays pending; unless a MSG_RECV of this doorbell was refused with
 * other than SYS_E_CLOSED, after which a WAIT on an empty CQ completes
 * with SYS_E_INVALID instead (docs/mailbox.md 4, Decision 17 of
 * docs/mailbox.md 13): the pull was pushed with the WAIT and nobody read
 * its result, and a cell parked on a pull it never made would never
 * wake; back in the cell, the runtime's check of its pushed pulls' results
 * at the doorbell's return, or of the WAIT's own result, ends the cell
 * with a fault record. And unless the latest MSG_SEND of this doorbell was
 * refused, after which a WAIT on an empty CQ completes with 0
 * (docs/mailbox.md 3, Decision 19 of docs/mailbox.md 13): a cell that
 * sends and waits for the answer in one doorbell sent nothing, and would
 * wait for an answer nobody owes it; the refusal is in the send's slot. A refused pull comes
 * first: it is a bug in the program, a refused send is not. A bad
 * argument: the error. */
static int64_t op_wait(struct cell* c, const struct sys_slot* s, volatile struct sys_slot* slot) {
    if ((s->a | s->b | s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    uint32_t unread = c->cq_head - c->ring->cq_tail;
    if (unread == 0) {
        if (c->pull_refused) {
            slot->result = SYS_E_INVALID;
            return 1;
        }
        if (c->send_refused) {
            slot->result = 0;
            return 1;
        }
        sv_cell_state_set(c, CELL_WAITING);
        c->parked = 1; /* the rest of this drain is the next turn's to finish (cell_turn) */
        return 0;
    }
    slot->result = (int64_t)unread;
    return 1;
}

/* CAP_DROP: the slot is retired and its mappings go; the handle is refused
 * from now on, until the table goes round (cell/sys.h, SYS_HANDLE). The
 * capability is released under the close rule (docs/mailbox.md 2), and a
 * Cell's drop ends its cell (docs/mailbox.md 6). */
static int64_t op_cap_drop(struct cell* c, const struct sys_slot* s) {
    if ((s->b | s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    struct cap* k = cap_lookup_reserved(&c->caps, s->a);
    if (k == NULL) {
        return SYS_E_INVALID;
    }
    cell_cap_close(c, k);
    discard_run();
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
    if (!cell_in_ram(c, s->b, sizeof(struct sys_display_info))) {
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

/* DISPLAY_MAP: frame buffer b in the window region as a writable grant,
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
    if (!cell_in_ram(c, s->c, sizeof(struct sys_mem_info))) {
        return SYS_E_BOUNDS;
    }
    uint32_t b = (uint32_t)s->b;
    uint64_t span = display_buffer_size();
    if (c->display_ipa[b] == 0) {
        uint64_t ipa = window_place(c, display_buffer(b), span);
        if (ipa == 0) {
            return SYS_E_FULL;
        }
        if (c->memory_maps == CELL_MEMORY_MAPS_MAX) {
            return SYS_E_FULL;
        }
        if (task_map(c->vm.pidfd, ipa, span, display_buffer(b), 3) < 0) {
            return SYS_E_FULL;
        }
        c->display_ipa[b] = ipa;
        c->memory_maps++;
        c->window_next = ipa + span;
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
    if (!cell_in_ram(c, s->b, s->c * sizeof(struct sys_input))) {
        return SYS_E_BOUNDS;
    }
    struct sys_input           records[SYS_INPUT_WRITE_MAX];
    const struct display_mode* mode = display_mode();
    memcpy(records, cell_ram_at(c, s->b), s->c * sizeof records[0]); /* a copy: untrusted */
    for (uint64_t i = 0; i < s->c; i++) { /* Bound: SYS_INPUT_WRITE_MAX */
        const struct sys_input* r = &records[i];
        if (r->paste_ticket != 0 || r->time_ns != 0) {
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

/* A CELL_START's boot or sync handle: 0 for none, else a Channel endpoint
 * of the cell's. */
static int64_t start_handle(struct cell* c, uint64_t handle, struct cap** k) {
    *k = NULL;
    if (handle == 0) {
        return 0;
    }
    *k = cap_lookup(&c->caps, handle, SYS_OBJ_CHANNEL);
    if (*k == NULL) {
        return SYS_E_INVALID;
    }
    return ((*k)->rights & SYS_RIGHT_TRANSFER) != 0 ? 0 : SYS_E_RIGHTS;
}

static int64_t frozen_asset(struct cell* c, uint64_t handle) {
    struct cap* k = cap_lookup(&c->caps, handle, SYS_OBJ_MEMORY);
    if (!k)
        return SYS_E_INVALID;
    uint32_t             need = SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE;
    const struct object* o = object_at(k->object);
    if ((k->rights & need) != need || o->writers || o->holds != 1 || o->owner == OBJECT_OWNER_SV)
        return SYS_E_RIGHTS;
    return (int64_t)k->object + 1;
}

static int64_t program_asset_install(struct cell* c, struct program_binary* p, uint64_t handle) {
    int64_t asset = frozen_asset(c, handle);
    if (asset < 0)
        return asset;
    struct object* o = object_at((uint32_t)asset - 1);
    if (o->size != p->asset_size)
        return SYS_E_BOUNDS;
    struct share* target = cell_share(c);
    if (o->owner != c->charged
        && (target->objects >= SYS_OBJECTS_SHARE
            || !cell_share_fits(
                target,
                (uint64_t)cell_ram_limit(target) * SYS_BLOCK_SIZE,
                object_memory_charge(o))))
        return SYS_E_FULL;
    object_adopt_memory(o, share_of(o->owner), c->charged, target);
    p->assets = (uint32_t)asset;
    object_hold(p->assets - 1, SYS_RIGHT_READ); /* catalog lives for this boot */
    return 0;
}

static int64_t op_program_assets(struct cell* c, const struct sys_slot* s) {
    struct cap* system = cap_lookup(&c->caps, s->a, SYS_OBJ_SYSTEM);
    if (!system || s->b >= program_count || !(program_asset_mask & (1u << s->b)) || s->e || s->f)
        return SYS_E_INVALID;
    if (!(system->rights & SYS_RIGHT_WRITE))
        return SYS_E_RIGHTS;
    struct program_binary* p = &programs[s->b];
    if (!s->c) {
        if (!cell_in_ram(c, s->d, sizeof p->size))
            return SYS_E_BOUNDS;
        if (cell_cap_reserve(c, 1) < 0)
            return SYS_E_FULL;
        memcpy(cell_ram_at(c, s->d), &p->size, sizeof p->size);
        return cell_cap_give(c, p->object, SYS_RIGHT_READ);
    }
    if (s->d || p->assets)
        return SYS_E_INVALID;
    int64_t status = (int64_t)s->c;
    if (status >= SYS_E_CLOSED && status <= SYS_E_INVALID) {
        p->asset_error = (int32_t)status;
        return 0;
    }
    return program_asset_install(c, p, s->c);
}
/* The immutable object is charged to init, retained for this boot. All
 * checks run under the lock before the catalog exposes a new entry. */
static int64_t op_program_publish(struct cell* c, const struct sys_slot* s) {
    struct cap* system = cap_lookup(&c->caps, s->a, SYS_OBJ_SYSTEM);
    if (!system || !(system->rights & SYS_RIGHT_WRITE) || c != sv_init_cell)
        return SYS_E_RIGHTS;
    if (s->f || !cell_in_ram(c, s->d, sizeof(struct sys_program_identity)))
        return SYS_E_INVALID;
    struct sys_program_identity want;
    memcpy(&want, cell_ram_at(c, s->d), sizeof want);
    int64_t frozen = frozen_asset(c, s->b);
    if (frozen < 0)
        return frozen;
    struct program_binary p = { .object = (uint32_t)frozen - 1, .size = s->c };
    if (object_at(p.object)->owner != c->charged || p.size > SYS_PROGRAM_SIZE_MAX
        || !program_read(&p))
        return SYS_E_INVALID;
    uint8_t digest[32];
    sha256(object_at(p.object)->host, p.size, digest);
    if (memcmp(&want.key, &p.interface.key, sizeof want.key) || memcmp(digest, want.binary, 32))
        return SYS_E_INVALID;
    const struct program_binary* old = program_find(want.key.code);
    if (old) {
        if (memcmp(&old->interface.key, &want.key, sizeof want.key) || old->size != p.size
            || memcmp(object_at(old->object)->host, object_at(p.object)->host, p.size))
            return SYS_E_INVALID;
        return old - programs;
    }
    if (program_count == SYS_PROGRAMS_MAX)
        return SYS_E_FULL;
    if (!!s->e != !!p.asset_size)
        return SYS_E_INVALID;
    if (s->e) {
        int64_t r = program_asset_install(c, &p, s->e);
        if (r < 0)
            return r;
    }
    programs[program_count] = p;
    object_hold(p.object, SYS_RIGHT_READ);
    return program_count++;
}

/* Check the size before reading the starter's struct. Resolve every input
 * in its table before the private binary check and the grant moves. */
static int64_t op_cell_start(struct cell* c, const struct sys_slot* s) {
    if (s->c != sizeof(struct sys_cell_start) || (s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    struct cap* sys = cap_lookup(&c->caps, s->a, SYS_OBJ_SYSTEM);
    if (sys == NULL) {
        return SYS_E_INVALID;
    }
    if ((sys->rights & SYS_RIGHT_WRITE) == 0) {
        return SYS_E_RIGHTS;
    }
    if (!cell_in_ram(c, s->b, sizeof(struct sys_cell_start))) {
        return SYS_E_BOUNDS;
    }
    struct sys_cell_start a;
    memcpy(&a, cell_ram_at(c, s->b), sizeof a); /* a copy: the cell's memory is untrusted */
    uint64_t n = 0;
    while (n < sizeof a.name && a.name[n] != 0) { /* Bound: the name */
        n++;
    }
    if (n == 0 || n == sizeof a.name) {
        return SYS_E_INVALID; /* an empty name, or no NUL within the limit */
    }
    if ((a.flags & ~(uint64_t)(SYS_CELL_CLIENT | SYS_CELL_REPLICATOR | SYS_CELL_DISCARD)) != 0
        || (a.slot != SYS_CELL_ANY && a.slot >= SYS_CELL_INDEX_LIMIT) || a.incarnation != 0
        || a.ram_share % SYS_BLOCK_SIZE != 0 || a.ram_share > SYS_CELL_RAM_SIZE)
    {
        return SYS_E_INVALID;
    }
    struct cap* mem = cap_lookup(&c->caps, a.binary, SYS_OBJ_MEMORY);
    if (mem == NULL) {
        return SYS_E_INVALID;
    }
    if ((mem->rights & SYS_RIGHT_READ) == 0) {
        return SYS_E_RIGHTS;
    }
    if (a.size == 0 || a.size > object_at(mem->object)->size) {
        return SYS_E_INVALID;
    }
    struct cap* boot;
    struct cap* sync;
    int64_t     checked = start_handle(c, a.boot, &boot);
    if (checked < 0) {
        return checked;
    }
    checked = start_handle(c, a.sync, &sync);
    if (checked < 0) {
        return checked;
    }
    if (boot != NULL && sync != NULL && boot->object == sync->object) {
        return SYS_E_INVALID;
    }
    struct cap* heap = cap_lookup(&c->caps, a.heap, SYS_OBJ_SPACE);
    struct cap* store = cap_lookup(&c->caps, a.store, SYS_OBJ_SPACE);
    if (!heap || !store || heap->object == store->object)
        return SYS_E_INVALID;
    uint32_t need = SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DELEGATE;
    if ((heap->rights & store->rights & need) != need
        || ((heap->rights | store->rights) & SYS_RIGHT_SNAPSHOT))
        return SYS_E_RIGHTS;
    uint32_t assets = 0;
    if (s->d) {
        int64_t asset = frozen_asset(c, s->d);
        if (asset < 0)
            return asset;
        assets = (uint32_t)asset;
    }
    int64_t r = sv_cell_start(c, mem->object, &a, boot, sync, heap, store, assets);
    if (r >= 0) { /* the out field, in the range checked above */
        uint64_t incarnation = sv_cell((uint64_t)r)->incarnation;
        memcpy(
            cell_ram_at(c, s->b + offsetof(struct sys_cell_start, incarnation)),
            &incarnation,
            sizeof incarnation);
    }
    return r;
}

/* Whether the cell in slot index is of incarnation, 0 being any: what the
 * System's holder names a cell by, from the inspector's record, so that a
 * stop or a pause asked from a record never reaches a cell that started in
 * the slot after it (cell/sys.h, CELL_STOP). The slot's count is whole and
 * from 1 once a cell ran there; a slot no cell ran in is no running cell,
 * whatever is asked. */
static bool cell_is(uint64_t index, uint64_t incarnation) {
    if (index >= sv_cell_count) {
        return false;
    }
    return incarnation == 0 || sv_cell(index)->incarnation == incarnation;
}

/* CELL_STOP (docs/m6.md 5): by the System's holder of WRITE, of the cell
 * in slot b if it is of incarnation c, or of any with c = 0. */
static int64_t op_cell_stop(struct cell* c, const struct sys_slot* s) {
    if ((s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    struct cap* sys = cap_lookup(&c->caps, s->a, SYS_OBJ_SYSTEM);
    if (sys == NULL) {
        return SYS_E_INVALID;
    }
    if ((sys->rights & SYS_RIGHT_WRITE) == 0) {
        return SYS_E_RIGHTS;
    }
    if (!cell_is(s->b, s->c)) {
        return SYS_E_INVALID; /* no such slot, or the cell named ended: the slot's is another */
    }
    return sv_cell_stop(s->b);
}

/* k paused or resumed (cell/sys.h, "Pausing a cell"), by another cell
 * that may end it. Paused, a runnable cell is kicked as a stop kicks it
 * (sv_cell_stop): out of vm_run on whichever thread serves it, its
 * own or a borrower's, which gives it back (lend_turn), and its own
 * thread parks it (cell_thread); a waiting one stays in WAIT
 * (wake_if_waiting). Resumed, the kick is taken back, a stop's never
 * being among them, and the cell runs; a waiting one with events is
 * woken as an event would have woken it, which may hand it the
 * resumer's thread (serve). */
static int64_t cell_pause(struct cell* k, bool pause) {
    if ((k->state != CELL_RUNNABLE && k->state != CELL_WAITING) || k->stopping) {
        return SYS_E_INVALID; /* not running, or about to end */
    }
    if (k->paused == pause) {
        return 1;
    }
    k->paused = pause;
    if (!pause) {
        say(k, "resumed\n");
    } else if (k->borrower != NULL || k->lent != NULL) { /* the hand-off: which side */
        say(k,
            k->borrower != NULL
                ? "paused while running on cell "
                : "paused in WAIT, lent to cell ");
        print_u64(SV_STDERR, k->borrower != NULL ? k->borrower->index : k->lent->index);
        print_str(SV_STDERR, k->borrower != NULL ? "'s thread\n" : "\n");
    } else {
        say(k, k->state == CELL_RUNNABLE ? "paused while running\n" : "paused in WAIT\n");
    }
    if (pause) {
        if (k->state == CELL_RUNNABLE) {
            cell_kick(k);
        }
        if (k->pause_parked) {
            sv_die("bug: a cell parked for a pause it was not under");
        }
        return 0;
    }
    if (k->pause_parked) {
        sv_cell_park(k, false); /* runnable from here, for the deadlock rule */
    }
    if (k->borrower == NULL) {
        /* The pause's kick, which stays on a cell that parked in WAIT
         * after it too; on a borrowed thread the lend's turn takes it
         * back (lend_turn), and the kicks it may hold besides are for
         * that thread. */
        vm_unkick(&k->vm);
    }
    if (k->state == CELL_RUNNABLE) {
        cell_wake(k);
    } else {
        wake_if_waiting(k);
    }
    if (k->paused || k->pause_parked) {
        sv_die("bug: a resumed cell still paused");
    }
    return 0;
}

/* CELL_PAUSE: by the holder of the cell's Cell capability, or the System's
 * holder of WRITE by index and incarnation d, 0 for any, init's own cell
 * refused as CELL_STOP refuses it; never by the cell itself. */
static int64_t op_cell_pause(struct cell* c, const struct sys_slot* s) {
    if ((s->e | s->f) != 0 || (s->c != SYS_PAUSE && s->c != SYS_RESUME)) {
        return SYS_E_INVALID;
    }
    struct cap* h = cap_lookup(&c->caps, s->a, 0);
    if (h == NULL) {
        return SYS_E_INVALID;
    }
    const struct object* o = object_at(h->object);
    struct cell*         k;
    if (o->kind == SYS_OBJ_SYSTEM) {
        if ((h->rights & SYS_RIGHT_WRITE) == 0) {
            return SYS_E_RIGHTS;
        }
        if (!cell_is(s->b, s->d) || sv_cell(s->b) == sv_init_cell) {
            return SYS_E_INVALID; /* the cell named ended: the slot's is another (CELL_STOP) */
        }
        k = sv_cell(s->b);
    } else if (o->kind == SYS_OBJ_CELL) {
        if ((h->rights & SYS_RIGHT_WRITE) == 0) {
            return SYS_E_RIGHTS;
        }
        if ((s->b | s->d) != 0 || sv_cell(o->cell)->incarnation != o->incarnation) {
            return SYS_E_INVALID; /* the capability of a cell that ended is inert */
        }
        k = sv_cell(o->cell);
    } else {
        return SYS_E_INVALID;
    }
    if (k == c) {
        return SYS_E_INVALID;
    }
    return cell_pause(k, s->c == SYS_PAUSE);
}

/* INSPECT (docs/m6.md 6): the records of what d names, into the cell's
 * buffer at b, by the System's holder of READ. */
static int64_t op_inspect(struct cell* c, const struct sys_slot* s) {
    if (s->f != 0 && s->d != SYS_INSPECT_CAPS) {
        return SYS_E_INVALID;
    }
    struct cap* k = cap_lookup(&c->caps, s->a, SYS_OBJ_SYSTEM);
    if (k == NULL) {
        return SYS_E_INVALID;
    }
    if ((k->rights & SYS_RIGHT_READ) == 0) {
        return SYS_E_RIGHTS;
    }
    if (s->c == 0 || !cell_in_ram(c, s->b, s->c)) {
        return SYS_E_BOUNDS;
    }
    uint8_t* dst = cell_ram_at(c, s->b);
    switch (s->d) {
        case SYS_INSPECT_CELLS:   return inspect_cells(s->e, dst, s->c);
        case SYS_INSPECT_CAPS:    return inspect_caps(s->e, s->f, dst, s->c);
        case SYS_INSPECT_SPACES:  return inspect_spaces(s->e, dst, s->c);
        case SYS_INSPECT_DISPLAY: return inspect_display(s->e, dst, s->c);
        default:                  return SYS_E_INVALID;
    }
}

/* HALT (docs/m6.md 2): the run ends now, as when every cell has exited,
 * by the System's holder of WRITE; with SYS_HALT_RESTART, sv restarts and
 * boots the boot space (sv/boot.h). Does not return. */
static int64_t op_halt(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0 || (s->b & ~(uint64_t)SYS_HALT_RESTART) != 0) {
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
    say(c, s->b != 0 ? "halt, restart\n" : "halt\n");
    sv_halt(s->b != 0);
}

/* ---- A large mapping's end, ahead of its op ------------------------------
 * A large revoke walks the task's page tables. CAP_DROP, MSG_SEND and
 * SPAWN revoke the named grants outside the lock before moving capabilities.
 * An op that refuses the move restores any grant whose capability stayed.
 * While vm_busy is set, other cells' changes to this task's space windows
 * wait for reconciliation on this thread before the task can run again.
 * The cell is stopped for all three steps.
 */
struct ahead {
    struct cap* cap[SYS_MSG_CAPS + 1];
    uint64_t    generation[SYS_MSG_CAPS + 1];
    uint32_t    count;
};

/* The capability handle names, noted when its mapping is to end ahead. A
 * handle named twice is noted once; the op refuses it. */
static void ahead_note(struct cell* c, uint64_t handle, struct ahead* a) {
    struct cap* k = cap_lookup(&c->caps, handle, SYS_OBJ_MEMORY);
    if (k == NULL || !mapping_large(k)) {
        return;
    }
    for (uint32_t i = 0; i < a->count; i++) { /* Bound: SYS_MSG_CAPS */
        if (a->cap[i] == k) {
            return;
        }
    }
    a->cap[a->count] = k;
    a->generation[a->count] = k->generation;
    a->count++;
}

/* Part 1. The handles are read as the op reads them, from the cell's
 * memory, which is untrusted: what is wrong with them is the op's to
 * say, and a handle the cell changes between this read and the op's is a
 * mapping deleted in the hold, as before, or one made again after it. */
static void mappings_ahead(struct cell* c, const struct sys_slot* s, struct ahead* a) {
    a->count = 0;
    if (s->op == SYS_OP_CAP_DROP) {
        if ((s->b | s->c | s->d | s->e | s->f) == 0) {
            ahead_note(c, s->a, a);
        }
    } else if (s->e != 0) {
        struct cap* ep = NULL;
        if (s->op == SYS_OP_MSG_SEND) {
            ep = cap_lookup(&c->caps, s->a, SYS_OBJ_CHANNEL);
            if (ep == NULL || (ep->rights & SYS_RIGHT_SEND) == 0 || s->f != 0
                || (s->flags & ~(uint32_t)SYS_MSG_NOW) != 0)
            {
                return;
            }
        }
        if (s->c > SYS_MSG_MAX || (s->c == 0 ? s->b != 0 : !cell_in_ram(c, s->b, s->c))) {
            return;
        }
        struct cap*    sent[SYS_MSG_CAPS];
        struct msg_cap caps[SYS_MSG_CAPS];
        int64_t        n = read_handles(c, s->d, s->e, ep, sent, caps);
        for (int64_t i = 0; i < n; i++) { /* negative: invalid attachment, revoke nothing */
            ahead_note(c, (uint64_t)cap_handle(&c->caps, sent[i]), a);
        }
    }
    if (a->count == 0) {
        return;
    }
    if (c->vm_busy || !c->vm_made) {
        sv_die("bug: a mapping's end ahead of its op in a cell with no task, or a busy one");
    }
    cell_handoff_off(); /* the doorbell is not served in one hold of the lock */
    space_vm_busy(c, true);
    for (uint32_t i = 0; i < a->count; i++) { /* Bound: SYS_MSG_CAPS */
        struct cap* k = a->cap[i];
        uint64_t    addr = k->mapped_ipa;
        uint64_t    size = memory_map_size(object_at(k->object));
        sv_unlock();
        int64_t r = task_unmap(c->vm.pidfd, addr, size);
        sv_lock();
        if (r < 0) {
            cell_dead(c, "could not revoke a Memory object");
        }
        /* A slot in use changes only by the cell's own ops and its end,
         * and the cell is in this doorbell. Another cell's send may put
         * capabilities into free slots meanwhile and grow the table by a
         * step, which moves no slot (sv/cap.h, struct cap_table). */
        if (k->generation != a->generation[i] || k->mapped_ipa != addr || k->unmapped) {
            sv_die("bug: a capability changed while its mapping ended");
        }
        k->unmapped = 1;
    }
    space_vm_busy(c, false); /* and its windows settled */
}

/* Part 3: restore the grant, of each capability the op left in the table. */
static void mappings_back(struct cell* c, const struct ahead* a) {
    for (uint32_t i = 0; i < a->count; i++) { /* Bound: SYS_MSG_CAPS */
        struct cap* k = a->cap[i];
        if (k->generation != a->generation[i] || !k->unmapped) {
            continue; /* it left with the op, which gave its id back (cap_leave) */
        }
        k->unmapped = 0;
        const struct object* o = object_at(k->object);
        uint64_t             span = (o->size + SYS_MAP_ALIGN - 1) & ~(SYS_MAP_ALIGN - 1);
        int                  writable = (k->rights & SYS_RIGHT_WRITE) != 0;
        if (task_map(c->vm.pidfd, k->mapped_ipa, span, o->host, writable ? 3 : 1) < 0) {
            cell_dead(c, "could not restore a Memory object grant");
        }
    }
}

/* CAP_DROP, MSG_SEND and SPAWN, each between the two, for a cell that
 * has such a mapping (dispatch): most have none, and their ops are
 * served as they always were, with no handle looked up twice. */
static int64_t op_leaving(struct cell* c, const struct sys_slot* s) {
    struct ahead a;
    mappings_ahead(c, s, &a);
    if (c->stopping) {
        return SYS_E_FULL;
    }
    int64_t r;
    switch (s->op) {
        case SYS_OP_MSG_SEND: r = op_msg_send(c, s); break;
        case SYS_OP_SPAWN:    r = op_spawn(c, s); break;
        case SYS_OP_CAP_DROP: r = op_cap_drop(c, s); break;
        default:              sv_die("bug: an op that takes no capability out of a table");
    }
    if (a.count != 0 && c->state != CELL_DONE) {
        mappings_back(c, &a);
    }
    return r;
}

/* Every op defines a subset of a..f; the rest must be zero (cell/sys.h). */
/* Stack aliases can only name this cell's committed RAM and the usable
 * half of a single data stack. Its guard, launcher and grants are disjoint. */
static int64_t stack_mapping(struct cell* c, const struct sys_slot* s);
static int64_t space_unmap_handle(struct cell* c, const struct sys_slot* s) {
    if (s->b | s->c | s->d | s->e | s->f)
        return SYS_E_INVALID;
    struct cap* cap = cap_lookup(&c->caps, s->a, SYS_OBJ_SPACE);
    if (cap == NULL)
        return SYS_E_INVALID;
    space_release_cap(c, (uint32_t)(cap - c->caps.slots));
    return 0;
}

static int64_t op_random(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0 || s->b == 0 || s->b > SYS_RANDOM_MAX) {
        return SYS_E_INVALID;
    }
    if (!cell_in_ram(c, s->a, s->b)) {
        return SYS_E_BOUNDS;
    }
    /* The kernel generator was initialized when sv made the store IDs. */
    int64_t got = linux_getrandom(cell_ram_at(c, s->a), s->b);
    return got == (int64_t)s->b ? 0 : SYS_E_IO;
}

static int64_t dispatch(struct cell* c, const struct sys_slot* s) {
    if (s->flags != 0 && s->op != SYS_OP_COMMIT && s->op != SYS_OP_MSG_SEND
        && s->op != SYS_OP_MSG_RECV && s->op != SYS_OP_SPAWN) { /* those check their own */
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
            if (!cell_in_ram(c, s->a, s->b)) {
                return SYS_E_BOUNDS;
            }
            return cell_out(c, cell_ram_at(c, s->a), s->b);
        case SYS_OP_EXIT:
            if ((s->b | s->c | s->d | s->e | s->f) != 0) {
                return SYS_E_INVALID;
            }
            return op_exit(c, s);
        case SYS_OP_RANDOM: return op_random(c, s);
        case SYS_OP_CLOCK:
            if ((s->a | s->b | s->c | s->d | s->e | s->f) != 0) {
                return SYS_E_INVALID;
            }
            return (int64_t)sv_now_ns();
        case SYS_OP_TIME:
            if ((s->b | s->c | s->d | s->e | s->f) != 0) {
                return SYS_E_INVALID;
            }
            if (s->a != 0) {
                if (!cell_in_ram(c, s->a, sizeof(struct sys_zone))) {
                    return SYS_E_BOUNDS;
                }
                struct sys_zone zone;
                time_zone(&zone);
                memcpy(cell_ram_at(c, s->a), &zone, sizeof zone);
            }
            return (int64_t)sv_wall_ns();
        case SYS_OP_PANIC:
            if ((s->b | s->c | s->d | s->e | s->f) != 0) {
                cell_dead(c, "PANIC with nonzero unused arguments");
                return SYS_E_INVALID;
            }
            return op_panic(c, s);
        case SYS_OP_MEM_CREATE:      return op_mem_create(c, s);
        case SYS_OP_MEM_COPY:        return op_mem_copy(c, s);
        case SYS_OP_MEM_MAP:         return op_mem_map(c, s);
        case SYS_OP_CLIPBOARD_OPEN:  return clipboard_open(c, s);
        case SYS_OP_CHANNEL_CREATE:  return op_channel_create(c, s);
        case SYS_OP_MSG_SEND:        return maps_large(c) ? op_leaving(c, s) : op_msg_send(c, s);
        case SYS_OP_MSG_RECV:        return op_msg_recv(c, s);
        case SYS_OP_CAP_CLONE:       return op_cap_clone(c, s);
        case SYS_OP_SPAWN_PROG:      return op_spawn_program(c, s);
        case SYS_OP_SPAWN:           return maps_large(c) ? op_leaving(c, s) : op_spawn(c, s);
        case SYS_OP_STARTED:         return op_started(c, s);
        case SYS_OP_CAP_DROP:        return maps_large(c) ? op_leaving(c, s) : op_cap_drop(c, s);
        case SYS_OP_SPACE_CREATE:    return space_op_create(c, s);
        case SYS_OP_SPACE_OPEN:      return space_op_open(c, s);
        case SYS_OP_STACK_MAP:
        case SYS_OP_STACK_UNMAP:     return stack_mapping(c, s);
        case SYS_OP_SPACE_UNMAP:     return space_unmap_handle(c, s);
        case SYS_OP_SPACE_MAP:       return space_op_map(c, s);
        case SYS_OP_SPACE_DISCARD:   return space_op_discard(c, s);
        case SYS_OP_SPACE_PREPARE:   return space_op_prepare(c, s);
        case SYS_OP_SPACE_GROW:      return space_op_grow(c, s);
        case SYS_OP_COMMIT:          return space_op_commit(c, s);
        case SYS_OP_DISPLAY_INFO:    return op_display_info(c, s);
        case SYS_OP_DISPLAY_MAP:     return op_display_map(c, s);
        case SYS_OP_DISPLAY_PRESENT: return op_display_present(c, s);
        case SYS_OP_HALT:            return op_halt(c, s);
        case SYS_OP_INPUT_WRITE:     return op_input_write(c, s);
        case SYS_OP_PROGRAM_RESOLVE: return op_program_resolve(c, s);
        case SYS_OP_PROGRAM_PUBLISH: return op_program_publish(c, s);
        case SYS_OP_PROGRAM_ASSETS:  return op_program_assets(c, s);
        case SYS_OP_CELL_START:      return op_cell_start(c, s);
        case SYS_OP_CELL_STOP:       return op_cell_stop(c, s);
        case SYS_OP_CELL_PAUSE:      return op_cell_pause(c, s);
        case SYS_OP_INSPECT:         return op_inspect(c, s);
        default:                     return SYS_E_UNSUPPORTED;
    }
}

static uint32_t ring_next(uint32_t pos) {
    return (pos + 1 == SYS_RING_SLOT_COUNT) ? 0 : pos + 1;
}

/* Serves the pending slots in order and publishes the tail. The task is
 * stopped while this runs, so the ring cannot change under us; each slot is
 * still copied out before validation. Serving stops at a WAIT with an empty
 * CQ (the cell waits, tail at that slot) and after an EXIT (the cell is
 * done). Two callers, and the slots of one drain are what "the same
 * doorbell" means to pull_refused and send_refused: the doorbell message
 * (cell_drain), and the thread that runs a cell runnable again after its
 * WAIT parked, which finishes the doorbell's drain (cell_turn). */
static void serve_slots(struct cell* c) {
    volatile struct sys_ring* ring = c->ring;
    uint32_t                  head = ring->head;
    if (head >= SYS_RING_SLOT_COUNT) {
        cell_dead(c, "ring head out of range");
        return;
    }
    if (ring->tail != c->ring_tail) {
        cell_dead(c, "cell wrote ring tail");
        return;
    }
    if (ring->cq_head != c->cq_head) {
        cell_dead(c, "cell wrote cq_head");
        return;
    }
    deliver(c); /* the cell may have released CQ entries since its last doorbell */
    c->pull_refused = 0;
    c->send_refused = 0;
    uint32_t pos = c->ring_tail;
    uint32_t n = head >= pos ? head - pos : head + SYS_RING_SLOT_COUNT - pos;
    for (uint32_t i = 0; i < n && !c->stopping; i++) {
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
            if (s.op == SYS_OP_MSG_RECV && slot->result < 0 && slot->result != SYS_E_CLOSED) {
                c->pull_refused = 1; /* a WAIT after it in this doorbell does not park (op_wait) */
            }
            if (s.op == SYS_OP_MSG_SEND) {
                /* Nor after this one refused; a send taken after it and
                 * before the WAIT has the cell wait again (op_wait). */
                c->send_refused = slot->result < 0;
            }
        }
        pos = ring_next(pos);
        if (c->state == CELL_DONE) {
            break;
        }
    }
    c->ring_tail = pos;
    ring->tail = pos;
    __asm__ volatile("dmb ish" ::: "memory"); /* results and tail before the task resumes */
}

/* Is the last slot c has pending a WAIT, the only way a doorbell can end
 * with its cell parked? Asked before the slots are served, of a ring that
 * is untrusted: an answer the serving then contradicts costs a wake put
 * off to the doorbell's end, or a hand-off not taken, and nothing else. */
static int ends_in_wait(const struct cell* c) {
    uint32_t head = c->ring->head;
    if (head >= SYS_RING_SLOT_COUNT || head == c->ring_tail) {
        return 0; /* serve_slots ends the cell for the first */
    }
    volatile const struct sys_slot* last =
        &c->ring->slots[head == 0 ? SYS_RING_SLOT_COUNT - 1 : head - 1];
    return last->op == SYS_OP_WAIT && last->flags == 0;
}

/* A doorbell, or the rest of one that stopped at a WAIT: the slots served,
 * and then the hand-off ("The hand-off" above). The one cell the slots
 * made runnable, if they left c parked in WAIT, runs on this thread from
 * here: c lends, and the thread's loop turns on that cell's task
 * (cell_thread, lend_turn). In every other case that cell's own thread is
 * woken, later than where it became runnable by the slots between that
 * one and the WAIT; it could not have run before now, since finishing its
 * own WAIT takes the lock this thread holds. A cell on a borrowed thread
 * lends nothing. */
static void serve(struct cell* c) {
    if (!sv_locked()) {
        sv_die("bug: a drain without the lock");
    }
    if (handoff_from != NULL || handoff_to != NULL) {
        sv_die("bug: a drain inside a drain");
    }
    if (c->lent != NULL) {
        sv_die("bug: a drain for a cell whose thread is lent");
    }
    handoff_from = c->borrower == NULL && ends_in_wait(c) ? c : NULL;
    serve_slots(c);
    struct cell* k = handoff_to;
    handoff_from = NULL;
    handoff_to = NULL;
    if (k == NULL) {
        return;
    }
    if (k->state != CELL_RUNNABLE || k->lent != NULL || k->borrower != NULL) {
        sv_die("bug: a cell whose wake was put off is not asleep and runnable");
    }
    if (c->state != CELL_WAITING || c->stopping || k->stopping || k->paused) {
        cell_wake(k); /* paused by a slot after the one that woke it: its thread parks it */
        return;
    }
    if (!lend_allowed(c, k)) {
        handoffs.holder_refused++;
        cell_wake(k);
        return;
    }
    if (lend_large(k)) {
        handoffs.large_refused++;
        cell_wake(k);
        return;
    }
    if (sv_thread() != 1 + c->index) {
        sv_die("bug: a thread lent by another");
    }
    c->lent = k;
    k->borrower = c;
    handoffs.lent++;
}

/* The doorbell: something must be pending. */
static void cell_drain(struct cell* c) {
    if (c->ring->head == c->ring_tail) {
        cell_dead(c, "doorbell with nothing pending");
        return;
    }
    serve(c);
}

/* ---- A cell's RAM, committed a unit at a time (cell/sys.h, SYS_CELL_RAM_SIZE) */

/* What a cell's RAM costs the machine, past the start's count of its first
 * SYS_RAM_START_LEAST blocks (sv/main.c, start_memory): every block it
 * holds after them, its start's and those of the units committed at a
 * first touch, is charged to its slot's share, cell_ram_limit blocks,
 * with the steps of its cells' capability tables (cell_cap_grow), and
 * promised to the machine's room whole when committed, owed until the
 * host backs it (sv/room.h). A start the share or the room cannot hold is
 * SYS_E_FULL to whoever asked; a first touch is refused to the cell
 * (ram_refuse). Its end gives them back. */
uint32_t cell_ram_share;

static struct {
    uint64_t starts; /* starts whose blocks would pass their slot's share */
    uint64_t share;  /* first touches past their slot's share */
    uint64_t room;   /* first touches the machine had no room for */
    uint64_t host;   /* first touches whose mapping the host refused */
    uint64_t guard;  /* touches of the guard below a native stack */
    uint64_t stray;  /* first touches of a unit that is not the next */
} ram_refusals;

/* How far a cell's RAM went past its first GiB, the most of the run, for
 * its last lines: the units committed at first touches, their bytes, and
 * the extents of sv's memory beyond the slot's own. */
static struct {
    uint32_t units;
    uint64_t bytes;
    uint32_t extents;
} ram_most;

/* The units of a cell's RAM are committed in order (cell/sys.h,
 * SYS_CELL_RAM_SIZE): the start's blocks, units 0 to ram_start, then one
 * at a time, each the unit after the last, the boot state's block stepped
 * over. So what is committed is every unit below ram_next but that block,
 * and no table says it. */
/* bytes of c's RAM promised whole: owed by sv until the host backs them
 * (sv/room.h), and c's part of that sum until its end (ram_release). */
static void ram_promise(struct cell* c, uint64_t bytes) {
    c->ram_owed += bytes;
    room_ram_promise(bytes);
}

static uint32_t ram_unit_after(uint32_t u) {
    const uint32_t boot = SYS_RAM_BLOCKS_MAX; /* the boot state's block is unit 511 */
    return u + 1 == boot ? boot + 1 : u + 1;
}

static bool ram_is_whole(const struct cell* c, uint32_t u) {
    return ((c->ram_whole[u / 64] >> (u % 64)) & 1) != 0;
}

/* The extent of RAM that holds the byte at offset from its base: 0 is the
 * first GiB, the slot's own mapping, which it keeps from cell to cell; e
 * from 1 on is the offsets from 2^(e-1) GiB to 2^e GiB, the last ending
 * with RAM, a mapping of its own each, made at the cell's first commit in
 * it and unmapped at its end. A slot cannot keep the whole range mapped:
 * 511 GiB a slot is 500 slots of a process's 256 TiB. A unit lies in one
 * extent, the units' doublings being the extents' from 2 GiB on, and a
 * cell that holds n bytes has less than 2n of sv's addresses in extents. */
static uint32_t ram_extent_of(uint64_t offset) {
    uint64_t gib = offset >> 30;
    return gib == 0 ? 0 : 64 - (uint32_t)__builtin_clzll(gib);
}

static uint64_t ram_extent_base(uint32_t e) {
    return e == 0 ? 0 : SYS_U64(0x40000000) << (e - 1);
}

static uint64_t ram_extent_size(uint32_t e) {
    uint64_t size = e == 0 ? CELL_RAM_OWN : SYS_U64(0x40000000) << (e - 1);
    uint64_t left = SYS_CELL_RAM_SIZE - ram_extent_base(e);
    return size < left ? size : left;
}
_Static_assert(
    (SYS_U64(0x40000000) << (CELL_RAM_EXTENTS - 2)) < SYS_CELL_RAM_SIZE
        && (SYS_U64(0x40000000) << (CELL_RAM_EXTENTS - 1)) >= SYS_CELL_RAM_SIZE,
    "the extents are RAM's first GiB and its doublings to RAM's end");

/* sv's address of unit u of c's RAM, which is committed, or whose extent
 * ram_access has just mapped. */
static uint8_t* ram_unit_host(const struct cell* c, uint32_t u) {
    uint64_t off = sys_ram_unit_offset(u);
    uint32_t e = ram_extent_of(off);
    if (e == 0) {
        return c->ram + off;
    }
    if (e >= CELL_RAM_EXTENTS || c->ram_extent[e] == NULL) {
        sv_die("bug: a unit of a cell's RAM in an extent that is not mapped");
    }
    return c->ram_extent[e] + (off - ram_extent_base(e));
}

/* Once, at sv's start: the unit table as sv uses it (cell/sys.h,
 * SYS_RAM_UNITS), whose unit number indexes ram_whole. Every unit begins where the one before it
 * ended, at a multiple of its size, and is found again from its first byte and its last; the last
 * ends RAM; and each lies in one extent of sv's memory, the extents being RAM, end to end. The
 * constants' own assertions are static; these are of the three functions. Bound: SYS_RAM_UNITS. */
void cell_ram_check(void) {
    uint64_t end = 0;
    for (uint32_t u = 0; u < SYS_RAM_UNITS; u++) {
        uint64_t off = sys_ram_unit_offset(u);
        uint64_t size = sys_ram_unit_size(u);
        if (off != end || size == 0 || off % size != 0 || size % SYS_BLOCK_SIZE != 0
            || sys_ram_unit_of(off) != u || sys_ram_unit_of(off + size - 1) != u
            || ram_extent_of(off) != ram_extent_of(off + size - 1)
            || ram_extent_of(off) >= CELL_RAM_EXTENTS)
        {
            sv_die("bug: the units of a cell's RAM are not its range, end to end");
        }
        end = off + size;
    }
    uint64_t extents = 0;
    for (uint32_t e = 0; e < CELL_RAM_EXTENTS; e++) {
        if (ram_extent_base(e) != extents || ram_extent_of(extents) != e) {
            sv_die("bug: the extents of a cell's RAM are not its range, end to end");
        }
        extents += ram_extent_size(e);
    }
    if (end != SYS_CELL_RAM_SIZE || extents != SYS_CELL_RAM_SIZE
        || sys_ram_unit_of(SYS_CELL_RAM_SIZE - 1) != SYS_RAM_UNITS - 1)
    {
        sv_die("bug: the units or the extents of a cell's RAM do not end where it does");
    }
}

uint32_t cell_ram_limit(const struct share* share) {
    return share->ram_named != 0 ? share->ram_named : cell_ram_share;
}

int64_t cell_ram_start_room(
    uint32_t            blocks,
    const struct share* share,
    uint32_t            limit,
    uint64_t            startup_charge,
    uint64_t*           bytes) {
    uint32_t past = blocks > SYS_RAM_START_LEAST ? blocks - SYS_RAM_START_LEAST : 0;
    uint64_t want = (uint64_t)past * SYS_BLOCK_SIZE;
    uint64_t most = (uint64_t)limit * SYS_BLOCK_SIZE;
    if (want > most || startup_charge > most - want
        || (share != NULL && !cell_share_fits(share, most, want + startup_charge)))
    {
        ram_refusals.starts++;
        return SYS_E_FULL;
    }
    *bytes = want;
    return 0;
}

/* A start's blocks past the first two, charged to the slot's share, its
 * own until a spawn moves them (cell_ram_recharge), and promised: what
 * start_memory asked the room for. And where the units committed at a
 * first touch begin: after the start's. */
static void ram_charge_start(struct cell* c) {
    if (c->ram_start < SYS_RAM_START_LEAST || c->ram_start > SYS_RAM_BLOCKS_MAX) {
        sv_die("bug: a start's blocks of RAM out of their range");
    }
    c->ram_next = ram_unit_after(c->ram_start - 1);
    c->ram_blocks = c->ram_start - SYS_RAM_START_LEAST;
    cell_share(c)->ram += c->ram_blocks;
    ram_promise(c, (uint64_t)c->ram_blocks * SYS_BLOCK_SIZE);
}

void cell_ram_recharge(struct cell* c, struct share* from, struct share* to) {
    uint64_t cap_bytes = cap_table_bytes(&c->caps);
    if (from->ram < c->ram_blocks || from->stack_pages < c->stack_pages
        || from->cap_bytes < cap_bytes)
    {
        sv_die("bug: a cell's RAM, stack aliases or table moved off a share that does not hold it");
    }
    from->ram -= c->ram_blocks;
    to->ram += c->ram_blocks;
    from->stack_pages -= c->stack_pages;
    to->stack_pages += c->stack_pages;
    from->cap_bytes -= cap_bytes;
    to->cap_bytes += cap_bytes;
}

/* What the units of c past its first two blocks lack of the host's pages,
 * a unit found whole marked so and not read again: it loses no page while
 * the cell lives (sv/cell.h, ram_whole). Bound: SYS_RAM_UNITS, and the
 * pagemap read of every unit not yet whole, 1.2 us for each 2 MiB of it.
 * A pool that fills the pages it takes leaves its last unit or two, and
 * the binary's .bss its untouched blocks. A program that touches a page
 * here and there in each large unit leaves them all, and a recount then
 * reads all of its RAM: 3 ms for a cell of 5 GiB and 25 to 41 for one of
 * 64, under sv's lock, where a cell of 1 GiB was 0.6 at the most. Debt,
 * named in docs/measurements/ram-end.md: a recount runs only where the
 * sums say no, at the machine's room's edge. For the recount alone: a
 * cell's end reads nothing (ram_release). */
static uint64_t ram_absent(struct cell* c) {
    uint64_t absent = 0;
    for (uint32_t u = SYS_RAM_START_LEAST; u < c->ram_next; u = ram_unit_after(u)) {
        if (ram_is_whole(c, u)) {
            continue;
        }
        uint64_t lacks = room_shared_absent(ram_unit_host(c, u), sys_ram_unit_size(u));
        if (lacks == 0) {
            c->ram_whole[u / 64] |= UINT64_C(1) << (u % 64);
        }
        absent += lacks;
    }
    return absent;
}

/* The kernel counted the aliases in a trim, or the cell's exit removed all of them. */
static void stack_release(struct cell* c, uint32_t pages) {
    struct share* share = cell_share(c);
    if (pages > c->stack_pages || c->stack_pages > share->stack_pages) {
        sv_die("bug: released stack aliases exceed the cell's or its share's charge");
    }
    room_ram_release(pages * STACK_TABLE_ROOM);
    c->stack_pages -= pages;
    share->stack_pages -= pages;
}

/* linux/task-map.h, GARDEN_TASK_UNMAP: the kernel reports only the aliases
 * removed, including when this usable range contains holes. */
static int64_t stack_revoke(struct cell* c, uint64_t va, uint64_t size) {
    int64_t pages = task_unmap(c->vm.pidfd, va, size);
    if (pages < 0) {
        cell_dead(c, "could not revoke a stack grant");
        return SYS_E_FULL;
    }
    if ((uint64_t)pages > size / SYS_PAGE_SIZE) {
        sv_die("bug: stack trim removed more pages than the range holds");
    }
    stack_release(c, (uint32_t)pages);
    return 0;
}

bool cell_share_fits(const struct share* share, uint64_t limit, uint64_t bytes) {
    if (bytes > limit) {
        return false;
    }
    uint64_t keep = limit - bytes;
    uint64_t held = share_held(share);
    if (held <= keep) {
        return true;
    }
    if (held - share->stack_pages * STACK_ALIAS_CHARGE > keep) {
        return false; /* freeing every alias still leaves too little */
    }
    for (uint32_t i = 0; i < sv_cell_count; i++) {
        struct cell* c = sv_cell(i);
        /* vm_run and reaping access vm outside the lock. A stopped owner
         * can neither advance an offer nor start reusing a stack until we
         * publish the eviction and release the lock. */
        if (!c->stack_pages || cell_share(c) != share || c->in_task || c->vm_busy || c->stopping
            || !c->vm_made || !c->vm.stopped)
        {
            continue;
        }
        for (uint32_t k = 0; k < SYS_DATA_STACKS_MAX; k++) {
            uint32_t offer = __atomic_load_n(&c->ring->stack_offer[k], __ATOMIC_ACQUIRE);
            if (!offer || offer > SYS_DATA_STACK_SIZE / SYS_PAGE_SIZE) {
                continue; /* closed, already evicted, or an invalid cell-supplied boundary */
            }
            uint64_t first = (uint64_t)(offer - 1) * SYS_PAGE_SIZE;
            uint64_t base = SYS_DATA_STACK_VA + (uint64_t)k * SYS_DATA_STACK_STRIDE;
            if (stack_revoke(c, base + first, SYS_DATA_STACK_SIZE - first) < 0) {
                break;
            }
            __atomic_store_n(&c->ring->stack_offer[k], offer | SYS_STACK_EVICTED, __ATOMIC_RELEASE);
            if (share_held(share) <= keep) {
                return true;
            }
        }
    }
    return false;
}

/* At c's end, before its pages go: its blocks off its slot's share, and
 * off what sv owes the part of that sum which is this cell's (ram_owed):
 * every unit's promise since the last recount, and before it what the
 * recount found its units to lack. Decision: kept with the cell, and not
 * read from the host here, as it was: the read is of every unit not found
 * whole, which at the end of a cell that touched its RAM here and there
 * is all of its range, 0.6 ms a GiB under sv's lock, 39 to 40 ms of the
 * 45 a cell of 64 GiB of range took to end
 * (docs/measurements/ram-end.md). It is also the whole of the cell's
 * part, where the read left in the sum what the cell had been promised
 * and had since touched, until the next recount. Then the extents it had
 * go back to the host, pages and addresses, once this hold of the lock
 * ends (sv/main.c, sv_unmap_later): the slot keeps the first GiB's
 * alone. */
static void ram_release(struct cell* c) {
    stack_release(c, c->stack_pages);
    if (c->ram_blocks != 0) {
        room_ram_release(c->ram_owed);
        c->ram_owed = 0;
        struct share* share = cell_share(c);
        if (share->ram < c->ram_blocks) {
            sv_die("bug: a cell's RAM given back to a share that does not hold it");
        }
        share->ram -= c->ram_blocks;
        c->ram_blocks = 0;
    }
    for (uint32_t e = 1; e < CELL_RAM_EXTENTS; e++) {
        if (c->ram_extent[e] != NULL) {
            sv_unmap_later(c->ram_extent_map[e], ram_extent_size(e));
            c->ram_extent[e] = NULL;
            c->ram_extent_map[e] = NULL;
        }
    }
    c->ram_start = 0;
    c->ram_next = 0;
}

uint64_t cell_ram_recount(void) {
    uint64_t owed = 0;
    for (uint32_t i = 0; i < sv_cell_count; i++) { /* Bound: the slots */
        struct cell* c = sv_cell_slot(i);
        owed += c->stack_pages * STACK_TABLE_ROOM;
        if (c->ram_blocks != 0) {
            c->ram_owed = ram_absent(c); /* its part of the sum the caller sets */
            owed += c->ram_owed;
        } else if (c->ram_owed != 0) {
            sv_die("bug: a cell that holds no block of RAM is owed some");
        }
    }
    return owed;
}

/* An op's buffer is in RAM's first GiB: static data, which ends below the
 * boot state's block (cell/sys.h, SYS_BOOT_END), or the native stack. RAM
 * past it is the page pool's, whose pages a program holds by a data
 * stack's address, never by RAM's. */
int cell_in_ram(const struct cell* c, uint64_t ipa, uint64_t len) {
    if (ipa < SYS_CELL_RAM_IPA || ipa - SYS_CELL_RAM_IPA > CELL_RAM_OWN
        || len > CELL_RAM_OWN - (ipa - SYS_CELL_RAM_IPA))
    {
        return 0;
    }
    if (len == 0 || ipa >= SYS_STACK_BOTTOM) {
        return 1; /* nothing, or inside the boot state, which runs to the first GiB's end */
    }
    if (ipa + len > SYS_BOOT_BLOCK_IPA) {
        return 0; /* it reaches the guard below the native stack */
    }
    /* Blocks below the boot state's, units of their own numbers: every
     * one below ram_next is committed. */
    return (ipa + len - 1 - SYS_CELL_RAM_IPA) / SYS_BLOCK_SIZE < c->ram_next;
}

/* The end of c at an access to its RAM, with the reason and the
 * reported address. The other cells continue. */
static void ram_end(struct cell* c, const struct vm_exit* e, const char* why) {
    cell_out_flush(c);
    say(c, e->is_write ? "ended at a store to " : "ended at a load from ");
    print_hex(SV_STDERR, e->addr);
    print_str(SV_STDERR, ": ");
    print_str(SV_STDERR, why);
    print_str(SV_STDERR, "\n");
    cell_finish(c, SYS_EXIT_FAULTED, 1);
}

static const char ram_past_share[] = "past its slot's share of ";

/* Tell the runtime a reported fault cannot be resolved, so it can print
 * its saved context. A second uncommitted RAM fault ends the task here. */
static void ram_refuse(struct cell* c, const struct vm_exit* e, const char* why) {
    cell_out_flush(c);
    say(c, e->is_write ? "refused a store to " : "refused a load from ");
    print_hex(SV_STDERR, e->addr);
    print_str(SV_STDERR, ": ");
    print_str(SV_STDERR, why);
    if (why == ram_past_share) {
        const struct share* share = cell_share(c);
        print_u64(SV_STDERR, (uint64_t)cell_ram_limit(share) * (SYS_BLOCK_SIZE >> 20));
        print_str(SV_STDERR, " MiB past its first 4 MiB");
        if (share->bytes != 0) { /* the share is theirs too (sv/cap.h, share_held) */
            print_str(SV_STDERR, ", ");
            print_u64(SV_STDERR, share->bytes >> 20);
            print_str(SV_STDERR, " MiB of it its Memory objects'");
        }
    }
    print_str(SV_STDERR, "\n");
    c->ram_refused = true;
    vm_deny_fault(&c->vm);
}

/* The host memory of unit u, which is not committed yet: the slot's own
 * for the first GiB, else its extent's, mapped here when u is the first
 * unit the cell commits in it. NULL when the host refuses the mapping. */
static uint8_t* ram_unit_memory(struct cell* c, uint32_t u) {
    uint32_t e = ram_extent_of(sys_ram_unit_offset(u));
    if (e != 0 && c->ram_extent[e] == NULL) {
        uint8_t* host;
        uint8_t* map;
        if (vm_extent_alloc(ram_extent_size(e), &host, &map) < 0) {
            return NULL;
        }
        c->ram_extent[e] = host;
        c->ram_extent_map[e] = map;
    }
    return ram_unit_host(c, u);
}

/* The request begins on an aligned page in a single committed RAM unit.
 * Clamp at the end of that unit: adjacent extents need not be contiguous
 * in sv, and the runtime may ask just before the reserved boot block. */
static int64_t stack_grant(struct cell* c, uint64_t va, uint64_t backing, uint64_t pages) {
    if (backing < SYS_CELL_RAM_IPA || backing >= SYS_CELL_RAM_END
        || (backing >= SYS_BOOT_BLOCK_IPA && backing < SYS_BOOT_END))
    {
        return SYS_E_BOUNDS;
    }
    uint64_t ram = backing - SYS_CELL_RAM_IPA;
    uint32_t u = sys_ram_unit_of(ram);
    if (u >= c->ram_next) {
        return SYS_E_BOUNDS;
    }
    uint64_t offset = ram - sys_ram_unit_offset(u);
    uint64_t left = (sys_ram_unit_size(u) - offset) / SYS_PAGE_SIZE;
    if (pages > left) {
        pages = left;
    }
    /* Charge every granted page, including the untouched tail. Keep the
     * single faulting page available when the machine cannot fit a batch. */
    struct share* share = cell_share(c);
    uint64_t      limit = share_limit(share);
    if (!cell_share_fits(share, limit, STACK_ALIAS_CHARGE)) {
        return SYS_E_FULL;
    }
    uint64_t available = (limit - share_held(share)) / STACK_ALIAS_CHARGE;
    if (pages > available) {
        pages = available;
    }
    pages = room_up_to(STACK_ALIAS_CHARGE, pages * STACK_ALIAS_CHARGE, ROOM_STACK)
          / STACK_ALIAS_CHARGE;
    if (!pages) {
        return SYS_E_FULL;
    }
    /* Linux mmap(2), MAP_POPULATE, and mm/shmem.c:shmem_fault. The
     * shared mapping has no populate flag; Linux services accesses to
     * the admitted span without another Garden fault event. */
    int64_t r = task_map(c->vm.pidfd, va, pages * SYS_PAGE_SIZE, ram_unit_host(c, u) + offset, 3);
    if (r != 0) {
        return r == -LINUX_ENOMEM ? SYS_E_FULL : SYS_E_INVALID;
    }
    c->stack_pages += (uint32_t)pages;
    share->stack_pages += pages;
    room_ram_promise(pages * STACK_TABLE_ROOM);
    return (int64_t)pages;
}

static int64_t stack_mapping(struct cell* c, const struct sys_slot* s) {
    bool map = s->op == SYS_OP_STACK_MAP;
    if ((s->d | s->e | s->f) || s->a < SYS_DATA_STACK_VA || (s->a | s->b) % SYS_PAGE_SIZE
        || (map ? s->c == 0 || s->c > SYS_STACK_GRANT_PAGES : s->c != 0))
    {
        return SYS_E_INVALID;
    }
    uint64_t delta = s->a - SYS_DATA_STACK_VA;
    uint64_t offset = delta % SYS_DATA_STACK_STRIDE;
    uint64_t size = map ? s->c * SYS_PAGE_SIZE : s->b;
    if (delta / SYS_DATA_STACK_STRIDE >= SYS_DATA_STACKS_MAX || offset >= SYS_DATA_STACK_SIZE
        || !size || size > SYS_DATA_STACK_SIZE - offset)
    {
        return SYS_E_BOUNDS;
    }
    if (map) {
        return stack_grant(c, s->a, s->b, s->c);
    }
    return stack_revoke(c, s->a, size);
}

/* A cell may request the next uncommitted unit of RAM. A repeated request
 * for an existing grant is harmless. The native stack guard stays unmapped. */
static void ram_access(struct cell* c, const struct vm_exit* e) {
    if (e->addr >= SYS_STACK_BOTTOM && e->addr < SYS_BOOT_END) {
        return; /* a reported fault is an untrusted request */
    }
    if (c->ram_refused) {
        ram_end(c, e, "a touch of RAM after one refused");
        return;
    }
    if (e->addr >= SYS_BOOT_BLOCK_IPA && e->addr < SYS_STACK_BOTTOM) {
        ram_refusals.guard++;
        ram_refuse(c, e, "the guard below the native stack");
        return;
    }
    uint32_t u = sys_ram_unit_of(e->addr - SYS_CELL_RAM_IPA);
    if (u < c->ram_next) {
        return;
    }
    if (u != c->ram_next) {
        ram_refusals.stray++;
        ram_refuse(c, e, "not the unit after the last its RAM has: a stray access");
        return;
    }
    uint64_t      size = sys_ram_unit_size(u);
    uint32_t      blocks = (uint32_t)(size / SYS_BLOCK_SIZE);
    struct share* share = cell_share(c);
    if (!cell_share_fits(share, share_limit(share), size)) {
        ram_refusals.share++;
        ram_refuse(c, e, ram_past_share);
        return;
    }
    if (!room_has(size, ROOM_RAM)) {
        ram_refusals.room++;
        ram_refuse(c, e, "the machine has no room for a unit more");
        return;
    }
    uint8_t* host = ram_unit_memory(c, u);
    if (host == NULL) {
        ram_refusals.host++;
        ram_refuse(c, e, "the host refused the extent a mapping");
        return;
    }
    uint64_t ipa = SYS_CELL_RAM_IPA + sys_ram_unit_offset(u);
    if (task_map(c->vm.pidfd, ipa, size, host, 3) < 0) {
        ram_refusals.host++;
        ram_refuse(c, e, "the host refused the cell RAM mapping");
        return;
    }
    c->ram_next = ram_unit_after(u);
    c->ram_blocks += blocks;
    share->ram += blocks;
    ram_promise(c, size);
    if (ipa >= SYS_BOOT_END) {
        /* The units since the start's: those below ram_next but its
         * blocks' and the boot state's, which this unit is past. */
        uint32_t units = c->ram_next - c->ram_start - 1;
        uint64_t bytes =
            (uint64_t)(c->ram_blocks - (c->ram_start - SYS_RAM_START_LEAST)) * SYS_BLOCK_SIZE;
        if (bytes > ram_most.bytes) {
            ram_most.units = units;
            ram_most.bytes = bytes;
            ram_most.extents = ram_extent_of(ipa - SYS_CELL_RAM_IPA);
        }
    }
}

/* A reported fault requests a RAM unit or space window. If sv grants it,
 * Linux restores the original signal context and the instruction retries
 * in the cell. Failure to load, verify or charge a block ends that cell. */
static void cell_access(struct cell* c, const struct vm_exit* e) {
    if (e->addr >= SYS_CELL_RAM_IPA && e->addr < SYS_CELL_RAM_END) {
        ram_access(c, e);
        return;
    }
    enum space_access r = e->is_write ? space_store(c, e->addr) : space_load(c, e->addr);
    switch (r) {
        case SPACE_ACCESS_AGAIN:      return;
        case SPACE_ACCESS_NO_UNIT:
        case SPACE_ACCESS_UNREADABLE:
        case SPACE_ACCESS_LIMIT:
            cell_out_flush(c);
            say(c, e->is_write ? "ended at a store to " : "ended at a load from ");
            print_hex(SV_STDERR, e->addr);
            print_str(SV_STDERR, ": ");
            space_access_say(c, e->addr, r);
            cell_finish(c, SYS_EXIT_FAULTED, 1);
            return;
        case SPACE_ACCESS_DEAD: break;
    }
    /* The runtime may supply a language fault handler or a fault record. */
    vm_deny_fault(&c->vm);
}

/* A fault or reuse of a stack can occur with a batch pending. Service only
 * the runtime's request in the fault slot, with the ordinary checks. */
static void cell_fault_call(struct cell* c) {
    struct sys_slot* slot = (void*)cell_ram_at(c, SYS_FAULT_SLOT_IPA);
    struct sys_slot  s = *slot; /* the task is stopped and the address is fixed */
    if (s.op != SYS_OP_SPACE_MAP && s.op != SYS_OP_SPACE_GROW && s.op != SYS_OP_WRITE
        && s.op != SYS_OP_PANIC && s.op != SYS_OP_STACK_MAP && s.op != SYS_OP_STACK_UNMAP)
    {
        slot->result = SYS_E_INVALID;
        return;
    }
    int64_t result = dispatch(c, &s);
    if (c->state != CELL_DONE) {
        slot->result = result;
    }
}

/* One supervisor thread resumes the task and awaits its next event outside
 * the lock. vm_run stops or reaps the task before dispatch under the lock.
 * Ownership of its next turn may pass between threads only at that point. */
static void cell_run(struct cell* c) {
    c->in_task = true;
    sv_unlock();
    struct vm_exit e;
    vm_run(&c->vm, &e);
    sv_lock();
    c->in_task = false;
    c->exit_count++;
    if (c->stopping) {
        return; /* A stop raced this event. The cell's thread owns its teardown. */
    }
    switch (e.kind) {
        case VM_EXIT_DOORBELL:   cell_drain(c); break;
        case VM_EXIT_FAULT:      cell_access(c, &e); break;
        case VM_EXIT_FAULT_CALL: cell_fault_call(c); break;
        case VM_EXIT_INTR:
            /* A kick can precede the doorbell even after the cell has
             * advanced head. Only a doorbell authorizes a new drain. */
            break;
        case VM_EXIT_FAILED: cell_finish(c, SYS_EXIT_FAULTED, 1); break;
    }
}

/* The turn that ended c is over, cell_finish having run in it: the run
 * goes on without the cell, or ends here; and the slot is free, in the
 * hold of the lock that put the cell's EXITED in init's queue. Unless the
 * queue had no room: the EXITED is owed, and the slot stays done until
 * sv_queue_left has put it there and makes the slot free (sv/main.c, "The
 * exits owed to init"). The slot's thread sleeps either way. */
static void cell_ended(struct cell* c) {
    if (c->state != CELL_DONE) {
        sv_die("bug: the end of a turn that did not end its cell");
    }
    sv_cell_stopped();
    /* The task has ended and all of its mappings are gone. */
    ram_release(c);
    if (task_discard(c->ram, CELL_RAM_OWN) < 0) {
        sv_die("madvise of an ended cell's RAM failed (CONFIG_ADVISE_SYSCALLS?)");
    }
    if (!c->exit_owed) {
        sv_cell_state_set(c, CELL_FREE);
    }
}

/* One turn of a runnable cell on the calling thread, its own or one that
 * borrowed it. A cell woken by an event first finishes the drain that
 * stopped at its WAIT: the event is there now, or it waits again. That
 * and the doorbell message are the only drains (cell/sys.h, "Protocol"):
 * a cell that left for another reason, a store to a closed space window,
 * a load from the doorbell page or a kick, runs again with its pending
 * slots as it pushed them, so that the slots of a doorbell are served
 * together (op_wait). A cell the turn ended, by EXIT or a fault, leaves
 * its slot free in the same hold of the lock that showed its end to the
 * others (a CLOSED, init's EXITED), whichever thread ran it, so that a
 * start into the slot by whoever heard is not refused; its own thread
 * sleeps on, as on any free slot (cell_ended, which keeps the slot when
 * the EXITED is owed). */
static void cell_turn(struct cell* c) {
    if (c->parked) {
        c->parked = 0; /* before the drain: its WAIT may park the cell again */
        /* The WAIT is at the tail unless the head moved since, which
         * the stopped cell cannot do but an op of that drain can for
         * it, its out-pointer aimed at the ring's header: the cell's
         * memory, so checked, and a resume with no WAIT served would
         * hand the cell a result nobody wrote. */
        if (c->ring->head == c->ring_tail) {
            cell_dead(c, "ring head moved under a WAIT");
            return;
        }
        serve(c);
    } else {
        cell_run(c);
    }
    if (c->state == CELL_FREE) {
        /* sv_queue_left frees the slot of an exit owed, and nothing takes
         * from init's queue between a cell's end and its turn's (cell_finish) */
        sv_die("bug: a slot made free under the turn that ended its cell");
    }
    if (c->state == CELL_DONE) {
        cell_ended(c);
    }
}

/* The thread sleeps until c's wake counter moves from what it is now, read
 * under the lock, so that a wake between the read and the sleep is not
 * lost (docs/m3.md 2). */
static void cell_sleep(struct cell* c) {
    uint32_t seen = c->wake;
    sv_unlock();
    (void)linux_futex_wait(&c->wake, seen); /* 0, -EAGAIN or -EINTR: woken, or never asleep */
    sv_lock();
}

/* c's thread stops running the task of the cell it lent itself to, whose
 * own thread runs it from here: woken when the cell is runnable, or is to
 * stop. When it waits, that thread is asleep as it should be and the
 * cell's next event wakes it; when it ended, this thread frees its slot (cell_turn) and that
 * thread sleeps on. A kick that took the task out of this thread's hands
 * is taken back, unless the cell is to stop: its own thread ends it, and
 * the kick stays for what is left of the task's life, as any stop's. */
static void lend_end(struct cell* c) {
    struct cell* k = c->lent;
    if (k == NULL || k->borrower != c || k->lent != NULL || c->borrower != NULL) {
        sv_die("bug: a lend's two cells do not name each other");
    }
    if (sv_thread() != 1 + c->index) {
        sv_die("bug: a lend ended by a thread that is not the lender's"); /* it may be in vm_run */
    }
    c->lent = NULL;
    k->borrower = NULL;
    if (!k->stopping) {
        vm_unkick(&k->vm);
    } else if (k->state == CELL_WAITING) {
        /* Stopped and then parked, in one hold of the lock: by a slot of
         * the doorbell whose WAIT parked it, or by another thread while
         * that doorbell waited for the lock. No event comes for a cell
         * that is to stop, so its thread is woken to end it, and it is
         * runnable from here, as a waiting cell's stop makes it
         * (sv_cell_stop), for the deadlock rule. */
        sv_cell_state_set(k, CELL_RUNNABLE);
    }
    if (k->state == CELL_RUNNABLE) {
        cell_wake(k);
    }
}

/* c ended (cell_finish): a lend it is part of ends with it. A cell that
 * lends waits, so what ended it is a stop. */
static void lend_finish(struct cell* c) {
    if (c->lent != NULL) {
        handoffs.lender_stopped++;
        lend_end(c);
    }
    if (c->borrower != NULL) {
        lend_end(c->borrower);
    }
}

/* One turn of c's thread while it is lent to k: it runs k as k's own
 * thread would, for as long as c waits, k can run, neither is to stop
 * (c's own stop is seen before this, at the top of its thread's loop), k
 * is not paused (c may be: it waits either way, cell/sys.h) and
 * the two may share a thread. Each is looked at again here every turn,
 * under the lock, and whoever changes one from another thread kicks this
 * one out of vm_run (cell_wake, cell_kick, holder_changed), so the lend
 * ends within one exit of its reason. A kick left with no reason, by a
 * holder that came and went, is taken back before k runs. */
static void lend_turn(struct cell* c) {
    struct cell* k = c->lent;
    if (k->stopping) {
        handoffs.borrowed_stopped++;
        lend_end(c);
        return;
    }
    if (k->paused) {
        handoffs.paused_ended++; /* k's own thread parks it (cell_thread) */
        lend_end(c);
        return;
    }
    if (c->state != CELL_WAITING || k->state != CELL_RUNNABLE) {
        lend_end(c); /* an event for c, or k waits or ended: each on its own thread again */
        return;
    }
    if (!lend_allowed(c, k)) {
        handoffs.holder_ended++;
        lend_end(c);
        return;
    }
    if (lend_large(k)) {
        handoffs.large_ended++; /* mapped in k's last doorbell, on this thread */
        lend_end(c);
        return;
    }
    vm_unkick(&k->vm);
    cell_turn(k);
}

/* The cell's thread (docs/m3.md 1, 2): the lock is held except around
 * vm_run and the sleep of a WAIT. The thread runs its own cell, sleeps
 * while that cell waits or the slot is free, and in between may run the
 * cell its own cell's last doorbell woke (the hand-off, lend_turn), while
 * the thread of a cell so run sleeps: the first thing it looks at, since
 * every other state of its cell is the borrower's to act on. */
static _Noreturn void cell_thread(struct cell* c) {
    sv_lock();
    /* Bound: each turn is one vm_run, one drain or one sleep; the thread
     * is the slot's, and sleeps while the slot is free (docs/m6.md 5). */
    for (;;) {
        if (c->borrower != NULL) {
            cell_sleep(
                c); /* woken when the lend ends with the cell runnable or to stop (lend_end) */
            continue;
        }
        if (c->stopping && (c->state == CELL_RUNNABLE || c->state == CELL_WAITING)) {
            uint32_t fault = c->stopping == 2;
            c->stopping = 0;
            if (!fault) {
                cell_out_flush(c);
                say(c, "stopped\n");
            }
            cell_finish(c, fault ? SYS_EXIT_FAULTED : SYS_EXIT_STOPPED, fault);
            cell_ended(c);
            continue;
        }
        if (c->lent != NULL) {
            lend_turn(c);
            continue;
        }
        if (c->state == CELL_DONE && !c->exit_owed) {
            sv_die("bug: a cell done whose slot the end of its turn left neither free nor owed");
        }
        if (c->state != CELL_RUNNABLE) { /* waiting, free, or done with its exit owed */
            if (c->state == CELL_WAITING) {
                sv_cell_stopped(); /* a flush due begins now; a deadlock ends the run */
            }
            if (c->state != CELL_RUNNABLE) {
                cell_sleep(c);
            }
            continue;
        }
        if (c->paused) {
            /* CELL_PAUSE: out of vm_run by its kick, or never in it. The
             * thread sleeps, counted as one whose cell cannot run, until a
             * resume or a stop clears the count and wakes it (cell_pause,
             * sv_cell_stop); woken for another reason, it sleeps again. */
            if (!c->pause_parked) {
                sv_cell_park(c, true);
            }
            sv_cell_stopped(); /* a deadlock ends the run */
            cell_sleep(c);
            continue;
        }
        cell_turn(c);
    }
}

static void cell_thread_entry(void* arg) {
    cell_thread(arg);
}

int64_t cell_thread_start(struct cell* c) {
    if (c->stack == NULL || (uint64_t)(uintptr_t)c->stack % 16 != 0) {
        sv_die("bug: a thread for a slot with no stack, or one not aligned");
    }
    if (c->has_thread) {
        sv_die("bug: a second thread for a slot");
    }
    uint64_t flags = LINUX_CLONE_VM | LINUX_CLONE_FS | LINUX_CLONE_FILES | LINUX_CLONE_SIGHAND
                   | LINUX_CLONE_THREAD | LINUX_CLONE_SYSVSEM | LINUX_CLONE_SETTLS;
    int64_t  r = -LINUX_ENOMEM;
    if (!vm_refuse()) {
        r = linux_clone_thread(
            flags, c->stack + CELL_THREAD_STACK_SIZE, 1 + c->index, cell_thread_entry, c);
    }
    if (r < 0) {
        return start_refused(START_THREAD, "clone", r);
    }
    c->tid = r;
    c->has_thread = 1;
    return 0;
}

void cell_wake(struct cell* c) {
    if (!sv_locked()) {
        sv_die("bug: a wake without the lock");
    }
    if (c->lent != NULL) {
        /* Not asleep: in the task of the cell it lent itself to, about to
         * enter it, or back from it and after the lock. Out of it, unless
         * this is that thread, which sees its cell's state at its next
         * turn (lend_turn). */
        if (sv_thread() != 1 + c->index) {
            if (!c->stopping) {
                handoffs.recalled++;
            }
            cell_kick(c->lent);
        }
        return;
    }
    c->wake++;
    if (linux_futex_wake(&c->wake, 1) < 0) {
        sv_die("futex wake failed");
    }
}

void cell_kick(struct cell* c) {
    if (!sv_locked()) {
        sv_die("bug: a kick without the lock");
    }
    vm_kick(&c->vm);
}

/* Report the count and last failing call for every part of a start. */
static void refusals_report(void) {
    static const char* const names[START_CAUSES] = {
        "the table", "a thread", "RAM", "a cell task"
    };
    const char* sep = "sv: starts the host refused: ";
    for (uint32_t i = 0; i < START_CAUSES; i++) { /* Bound: the causes */
        if (start_refusals[i].count == 0) {
            continue;
        }
        print_str(SV_STDERR, sep);
        print_u64(SV_STDERR, start_refusals[i].count);
        print_str(SV_STDERR, " for ");
        print_str(SV_STDERR, names[i]);
        print_str(SV_STDERR, " (");
        print_str(SV_STDERR, start_refusals[i].call);
        print_str(SV_STDERR, ", errno ");
        print_i64(SV_STDERR, -start_refusals[i].err);
        print_str(SV_STDERR, ")");
        sep = ", ";
    }
    if (sep[0] == ',') {
        print_str(SV_STDERR, "\n");
    }
}

void cell_report(void) {
    refusals_report();
    if (cap_tables.top > CAP_STEP || (cap_tables.share | cap_tables.room | cap_tables.index) != 0) {
        print_str(SV_STDERR, "sv: capability tables: the largest made ");
        print_u64(SV_STDERR, cap_tables.top);
        print_str(SV_STDERR, " slots; steps refused: ");
        print_u64(SV_STDERR, cap_tables.share);
        print_str(SV_STDERR, " past a slot's share, ");
        print_u64(SV_STDERR, cap_tables.room);
        print_str(SV_STDERR, " the machine had no room for, ");
        print_u64(SV_STDERR, cap_tables.index);
        print_str(SV_STDERR, " past every index\n");
    }
    if ((ram_refusals.starts | ram_refusals.share | ram_refusals.room | ram_refusals.host
         | ram_refusals.guard | ram_refusals.stray)
        != 0)
    {
        print_str(SV_STDERR, "sv: RAM refused: ");
        print_u64(SV_STDERR, ram_refusals.starts);
        print_str(SV_STDERR, " starts and ");
        print_u64(SV_STDERR, ram_refusals.share);
        print_str(SV_STDERR, " units past their slot's share, ");
        print_u64(SV_STDERR, (uint64_t)cell_ram_share * (SYS_BLOCK_SIZE >> 20));
        print_str(SV_STDERR, " MiB where its start named none, ");
        print_u64(SV_STDERR, ram_refusals.room);
        print_str(SV_STDERR, " units the machine had no room for, ");
        print_u64(SV_STDERR, ram_refusals.host);
        print_str(SV_STDERR, " the host refused a mapping, ");
        print_u64(SV_STDERR, ram_refusals.guard);
        print_str(SV_STDERR, " touches of a guard below a native stack, ");
        print_u64(SV_STDERR, ram_refusals.stray);
        print_str(SV_STDERR, " stray accesses\n");
    }
    if (ram_most.bytes != 0) {
        print_str(SV_STDERR, "sv: RAM past a cell's first GiB: at the most ");
        print_u64(SV_STDERR, ram_most.units);
        print_str(SV_STDERR, " units committed at a cell's first touches, ");
        print_u64(SV_STDERR, ram_most.bytes >> 20);
        print_str(SV_STDERR, " MiB, in ");
        print_u64(SV_STDERR, ram_most.extents);
        print_str(SV_STDERR, " extents of sv's memory beyond its slot's\n");
    }
    if (handoffs.lent == 0 && handoffs.holder_refused == 0 && handoffs.large_refused == 0) {
        return;
    }
    print_str(SV_STDERR, "sv: hand-offs: ");
    print_u64(SV_STDERR, handoffs.lent);
    print_str(SV_STDERR, " taken, ");
    print_u64(SV_STDERR, handoffs.recalled);
    print_str(SV_STDERR, " recalled for an event, ");
    print_u64(SV_STDERR, handoffs.lender_stopped);
    print_str(SV_STDERR, " ended by the lender's stop, ");
    print_u64(SV_STDERR, handoffs.borrowed_stopped);
    print_str(SV_STDERR, " by the borrowed cell's, ");
    print_u64(SV_STDERR, handoffs.holder_ended);
    print_str(SV_STDERR, " by the Display's holder; ");
    print_u64(SV_STDERR, handoffs.holder_refused);
    print_str(SV_STDERR, " refused for the holder");
    if (handoffs.large_refused + handoffs.large_ended != 0) {
        print_str(SV_STDERR, "; ");
        print_u64(SV_STDERR, handoffs.large_refused);
        print_str(SV_STDERR, " refused and ");
        print_u64(SV_STDERR, handoffs.large_ended);
        print_str(SV_STDERR, " ended for a cell that maps a large Memory object");
    }
    if (handoffs.paused_ended != 0) {
        print_str(SV_STDERR, "; ");
        print_u64(SV_STDERR, handoffs.paused_ended);
        print_str(SV_STDERR, " ended by a pause of the borrowed cell");
    }
    print_str(SV_STDERR, "\n");
}
