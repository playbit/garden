/* bedrock/cell.c: see bedrock/cell.h. The ring protocol is in cell/sys.h and docs/project.md
 * section 4, "Protocol"; the ops in cell/sys.h and docs/m1.md 2.3.
 * Everything read from a cell's RAM is untrusted input: every IPA is bounds
 * checked, every op validated, every unknown value rejected. */
#include "bedrock/mailbox.h"
#include "bedrock/program.h"
#include "cell/assets.h"
#include "cell/namespace.h"
#include "lib/sha256.h"
#include "bedrock/cell.h"
#include "bedrock/clipboard.h"

#include "bedrock/display.h"
#include "bedrock/input.h"
#include "bedrock/inspect.h"
#include "bedrock/vm.h"
#include "bedrock/mem.h"
#include "bedrock/print.h"
#include "bedrock/room.h"
#include "bedrock/space.h"
#include "bedrock/store.h"
#include "bedrock/bedrock.h"
#include "bedrock/time.h"

static void lend_end(struct cell* c);
static void ram_charge_start(struct cell* c); /* "A cell's RAM", below */
static void ram_release(struct cell* c);

/* "Bedrock: cell N: " and what follows. */
static void say(const struct cell* c, const char* what) {
    print_str(BEDROCK_STDERR, "bedrock: cell ");
    print_u64(BEDROCK_STDERR, c->index);
    print_str(BEDROCK_STDERR, ": ");
    print_str(BEDROCK_STDERR, what);
}

/* Save exactly what is flushed to stdout. Zero the unused bytes before
 * they can be read by the Instance inspector, including after slot reuse. */
static void log_chunk(struct cell* c, const uint8_t* bytes, uint32_t size, bool diagnostic) {
    struct sys_log_chunk* chunk = &c->log[c->log_past++ % SYS_LOG_CHUNKS];
    *chunk = (struct sys_log_chunk){
        .time_ns = bedrock_wall_ns(), .size = size, .diagnostic = diagnostic
    };
    memcpy(chunk->text, bytes, size);
}

/* Bedrock diagnostics are trusted strings, bounded here by a chunk. */
static void log_reason(struct cell* c, const char* reason) {
    uint32_t n = 0;
    while (n < sizeof c->log[0].text && reason[n] != 0)
        n++;
    log_chunk(c, (const uint8_t*)reason, n, true);
}

/* The logs of cells whose slots have been given out again. Whoever hears of
 * an end asks for the output after it, and a start may take the slot first.
 * As many as init has watches (apps/init.c, WATCH_MAX): with one program at
 * a time from each of 32 watchers, none loses an output it has yet to read. */
#define LOGS_KEPT 32
struct kept_log {
    uint64_t             incarnation; /* 0: none kept here yet */
    uint64_t             order;       /* later is larger */
    uint64_t             past;
    int64_t              exit_code;
    uint32_t             index;
    bool                 unread;
    struct sys_log_chunk log[SYS_LOG_CHUNKS];
};
static struct kept_log kept_logs[LOGS_KEPT];
static uint64_t        kept_order;

/* Before a start resets c's slot: the last cell's log moves out, in place of
 * the oldest one that was read. With none read it takes the oldest one's
 * place, unless it was read itself. Only a cell started by init, which is
 * what a watch names: its children are its own. */
static void log_keep(const struct cell* c) {
    if (c->state != CELL_FREE) {
        bedrock_die("bug: the log of a cell that has not ended moved out of its slot");
    }
    if (c->incarnation == 0 || c->named || c->unnamed) {
        return;
    }
    struct kept_log* k = &kept_logs[0];
    for (uint32_t i = 1; i < LOGS_KEPT; i++) { /* Bound: the table */
        struct kept_log* e = &kept_logs[i];
        if (e->unread != k->unread ? k->unread : e->order < k->order) {
            k = e;
        }
    }
    if (c->log_read && k->unread) {
        return;
    }
    uint64_t count = c->log_past < SYS_LOG_CHUNKS ? c->log_past : SYS_LOG_CHUNKS;
    k->incarnation = c->incarnation;
    k->order = ++kept_order;
    k->past = c->log_past;
    k->exit_code = c->exit_code;
    k->index = c->index;
    k->unread = !c->log_read;
    memcpy(k->log, c->log, count * sizeof k->log[0]);
}

/* Queue one complete stdout chunk. A WRITE can complete its preceding
 * partial line and then contribute SYS_WRITE_MAX bytes of its own. */
static void cell_out_queue(struct cell* c, const uint8_t* bytes, uint32_t n) {
    if (!bedrock_locked()) {
        bedrock_die("bug: cell output queued without the lock");
    }
    if (c->output_len > sizeof c->output || n > sizeof c->output - c->output_len) {
        bedrock_die("bug: a bounded WRITE overflowed its output queue");
    }
    log_chunk(c, bytes, n, false);
    memcpy(c->output + c->output_len, bytes, n);
    c->output_len += n;
}

/* Copy the bounded queue before letting other threads reach c, then perform
 * all potentially blocking stdout work without the Bedrock lock. The
 * stdout helper keeps complete chunks from different cells from interleaving. */
static int64_t cell_out_drain(struct cell* c) {
    if (!bedrock_locked() || c->output_len > sizeof c->output) {
        bedrock_die("bug: invalid cell output drain");
    }
    if (c->output_len == 0) {
        return 0;
    }
    if (c->borrower != NULL) {
        bedrock_die("bug: stdout drain on a borrowed thread");
    }
    uint8_t  output[sizeof c->output];
    uint32_t n = c->output_len;
    memcpy(output, c->output, n);
    c->output_len = 0;
    cell_handoff_off(); /* this doorbell is no longer served in one lock hold */
    bool init = c == bedrock_init_cell;
    if (init)
        init_stdout_begin();
    bedrock_unlock();
    int64_t r = write_record(BEDROCK_STDOUT, output, n);
    if (init)
        init_stdout_end(); /* shutdown may be waiting with bedrock_lock held */
    bedrock_lock();
    return r < 0 ? SYS_E_IO : 0;
}

/* The cell's stdout, a line at a time (docs/m3.md 1): bytes wait in the
 * cell's buffer until a newline, or until the buffer is full, so that the
 * lines of cells on other threads do not interleave with a line a cell
 * prints in several WRITEs. Bound: n is at most SYS_WRITE_MAX. */
static int64_t cell_out(struct cell* c, const uint8_t* bytes, uint64_t n) {
    if (n > SYS_WRITE_MAX) {
        bedrock_die("bug: an unbounded WRITE reached cell_out");
    }
    for (uint64_t i = 0; i < n; i++) {
        c->line[c->line_len++] = bytes[i];
        if (bytes[i] == '\n' || c->line_len == sizeof c->line) {
            cell_out_queue(c, c->line, c->line_len);
            c->line_len = 0;
        }
    }
    int64_t r = cell_out_drain(c);
    return r < 0 ? r : (int64_t)n;
}

/* Preserve the last partial line in the log before a diagnostic is added.
 * A delivery callback leaves the console write to the cell's own thread. */
static void cell_out_save(struct cell* c) {
    if (c->line_len != 0) {
        cell_out_queue(c, c->line, c->line_len);
        c->line_len = 0;
    }
}

static void cell_out_flush_now(struct cell* c) {
    cell_out_save(c);
    (void)cell_out_drain(c);
}

/* Called after any earlier WRITE and final partial line reach the console. */
static void stop_diagnostic(struct cell* c) {
    if (c->receiver_full) {
        say(c, "no room in its capability table for a message's capabilities: ended\n");
        c->receiver_full = false;
    }
    if (c->fault_reason != NULL) {
        say(c, "terminated: ");
        print_str(BEDROCK_STDERR, c->fault_reason);
        print_str(BEDROCK_STDERR, "\n");
        c->fault_reason = NULL;
    }
}

/* A bad CQ can be discovered by the thread delivering to a running cell.
 * Its own thread stops the task before releasing any of its grants. */
void cell_dead(struct cell* c, const char* why) {
    cell_out_save(c);
    log_reason(c, why);
    if (c->fault_reason == NULL)
        c->fault_reason = why; /* trusted static reason for the first fault */
    if (c == bedrock_init_cell) {
        /* No later stop turn: finish the preceding WRITE and its partial
         * line before the shutdown diagnostic. Keep delivery intact. */
        init_stdout_wait();
        if (c->output_len != 0) {
            (void)write_record(BEDROCK_STDOUT, c->output, c->output_len);
            c->output_len = 0;
        }
        stop_diagnostic(c);
        bedrock_init_dead(); /* a root's init: the restart, or the power off saying which */
        bedrock_exit(BEDROCK_EXIT_CELL_DEAD);
    }
    if (!c->stopping && bedrock_cell_stop(c->index) < 0) {
        bedrock_die("bug: a live cell with a protocol fault could not be stopped");
    }
    c->stopping = 2;
}

/* "Bedrock: <path>: " and what follows, then the end: a binary Bedrock cannot load
 * is a problem of the line it was given. */
static _Noreturn void binary_dead(const char* path, const char* what) {
    print_str(BEDROCK_STDERR, "bedrock: ");
    print_str(BEDROCK_STDERR, path);
    print_str(BEDROCK_STDERR, ": ");
    print_str(BEDROCK_STDERR, what);
    print_str(BEDROCK_STDERR, "\n");
    bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
}

/* The image's blob catalog, or UINT32_MAX: Bedrock's own Memory, which every
 * program whose blobs it holds maps, charged to none of them. Bedrock holds it
 * for the boot, so the index names this object whatever cells drop. */
static uint32_t system_assets = UINT32_MAX;
uint32_t        cell_system_assets(uint64_t* size) {
    system_assets = host_file_load("/system-assets", size, SYS_MEMORY_SIZE_MAX, true);
    if (system_assets != UINT32_MAX)
        object_hold(system_assets, SYS_RIGHT_READ);
    return system_assets;
}

/* The G compiler that init starts for Source's builds, frozen as above. */
uint32_t cell_compiler(uint64_t* size) {
    return host_file_load("/compiler", size, SYS_PROGRAM_SIZE_MAX, false);
}

struct object* cell_asset_charged(uint32_t assets) {
    return assets && assets - 1 != system_assets ? object_at(assets - 1) : NULL;
}

uint32_t cell_image_load(const char* path, uint64_t* size) {
    return host_file_load(path, size, SYS_BOOT_INFO_IPA - SYS_CELL_RAM_IPA, false);
}

uint32_t cell_binary_load(const char* path, uint64_t* size) {
    uint32_t object = cell_image_load(path, size);
    if (!cell_binary_blocks(object, *size, NULL))
        binary_dead(path, "invalid binary size, ISA, runtime digest, shared word or namespaces");
    return object;
}

/* The binary's bytes a start maps from its object rather than copies
 * (cell/sys.h, SYS_BINARY_SHARED): the whole host pages below its shared
 * word, while the object has no writer, which it then never has again (a
 * capability's rights only narrow), on a host whose instruction cache Bedrock
 * can sync from its own address of the pages (vm_code_shareable); else
 * none. */
uint64_t cell_binary_shared(uint32_t binary_object, uint64_t binary_size) {
    const struct object* binary = object_at(binary_object);
    if (binary->kind != SYS_OBJ_MEMORY || binary->writers != 0 || binary_size > binary->size
        || binary_size < SYS_BINARY_SHARED + sizeof(uint64_t) || !vm_code_shareable())
    {
        return 0;
    }
    uint64_t word;
    memcpy(&word, binary->host + SYS_BINARY_SHARED, sizeof word);
    uint64_t bytes = word < binary_size ? word : binary_size;
    return bytes - bytes % room_page();
}

/* Bedrock's view of the binary's shared bytes at the slot's RAM's base: the
 * object's pages, read-only, so that what Bedrock reads of the cell's RAM there
 * is what the cell runs, and a write of Bedrock's there is a fault of Bedrock's,
 * which every op that writes a cell's buffer refuses first
 * (cell_ram_writable). Undone at the cell's end (ram_unshare). */
static int64_t ram_share(
    struct cell* c, uint32_t binary_object, uint64_t shared, struct vm_refusal* why) {
    if (c->ram_shared != 0 || shared % room_page() != 0) {
        bedrock_die("bug: a slot's view shares a binary already, or a part of a page");
    }
    if (shared == 0) {
        return 0;
    }
    const uint8_t* code = object_at(binary_object)->host;
    int64_t        r = vm_view(c->ram, shared, code);
    if (r < 0) {
        *why =
            (struct vm_refusal){ .part = VM_PART_RAM, .call = "mmap of a shared binary", .err = r };
        return -1;
    }
    /* The object's pages may have held another object's code, executed
     * and then rewritten in place: the task's mapping of them is not
     * their first, and Linux syncs the instruction cache only at that. */
    vm_code_sync(code, shared);
    c->ram_shared = shared;
    return 0;
}

/* The slot's own pages back in Bedrock's view, once no task maps the binary's. */
static void ram_unshare(struct cell* c) {
    if (c->ram_shared != 0 && vm_view(c->ram, c->ram_shared, NULL) < 0) {
        bedrock_die("could not map a slot's own RAM back over a shared binary");
    }
    c->ram_shared = 0;
}

/* The start's line: the binary, its bytes, and how many of them it shares. */
void cell_say_binary(const struct cell* c, const char* by) {
    say(c, "");
    print_str(BEDROCK_STDERR, c->path);
    print_str(BEDROCK_STDERR, ", ");
    print_u64(BEDROCK_STDERR, c->binary_size);
    print_str(BEDROCK_STDERR, " bytes at ");
    print_hex(BEDROCK_STDERR, SYS_CELL_RAM_IPA);
    if (c->ram_shared != 0) {
        print_str(BEDROCK_STDERR, ", ");
        print_u64(BEDROCK_STDERR, c->ram_shared);
        print_str(BEDROCK_STDERR, " shared");
    }
    if (by != NULL) {
        print_str(BEDROCK_STDERR, ", ");
        print_str(BEDROCK_STDERR, by);
    } else if (c->starter) {
        const char* what = c->named || c->unnamed ? ", spawned by cell " : ", started by cell ";
        print_str(BEDROCK_STDERR, what);
        print_u64(BEDROCK_STDERR, c->starter - 1);
    }
    print_str(BEDROCK_STDERR, "\n");
}

/* The binary, a Memory object of the pool that a spawn copies too
 * (docs/mailbox.md 6; cell_binary_load), into the slot's RAM: what it does
 * not share. */
static void load_binary(struct cell* c, uint32_t binary_object, uint64_t binary_size) {
    c->binary_object = binary_object;
    c->binary_size = binary_size;
    object_hold(c->binary_object, SYS_RIGHT_READ); /* the cell's own, until it ends (cell_finish) */
    memcpy(
        c->ram + c->ram_shared,
        object_at(c->binary_object)->host + c->ram_shared,
        c->binary_size - c->ram_shared);
    cell_say_binary(c, NULL);
}

/* A name into the cell's own buffer. */
static void copy_name(char* dst, const char* name) {
    for (uint32_t n = 0; n < SYS_BOOT_PATH_MAX; n++) {
        dst[n] = name[n];
        if (!dst[n])
            return;
    }
    bedrock_die("a cell's name does not fit SYS_BOOT_PATH_MAX");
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
    bedrock_die("bug: unknown cell start refusal");
}

/* A fresh sealed task uses the slot's backing. The previous cell's end
 * reaped its task and discarded the backing pages. A failed start leaves
 * an empty slot and never exposes pages of the previous cell. */
static int64_t slot_ram(struct cell* c, struct vm_refusal* why) {
    if (c->vm_made || c->ram_shared != 0) {
        bedrock_die("a free slot still has a running task, or its view shares a binary");
    }
    if (c->ram == NULL && vm_ram_alloc(CELL_RAM_OWN, &c->ram, why) < 0) {
        return -1;
    }
    return 0;
}

static int64_t slot_vm(
    struct cell*             c,
    uint32_t                 blocks,
    uint32_t                 binary_object,
    const struct vm_runtime* runtime,
    struct vm_refusal*       why) {
    uint64_t start = (uint64_t)blocks * SYS_BLOCK_SIZE;
    uint64_t shared = c->ram_shared;
    if (blocks < SYS_RAM_START_LEAST || blocks > SYS_RAM_BLOCKS_MAX || shared >= start) {
        bedrock_die("bug: a start's blocks of RAM out of their range, or within its shared binary");
    }
    /* The start's blocks and the boot state, the parts of RAM a cell has
     * from its start (cell/sys.h, SYS_CELL_RAM_SIZE): the binary, .bss
     * and the pool's first SYS_POOL_MIN, which the cell touches before its
     * main, the binary's shared pages of them from its object, read and
     * execute only (cell/sys.h, SYS_BINARY_SHARED); and the native stack,
     * the CQ, the boot info and the ring. */
    struct vm_region regions[3];
    uint32_t         n = 0;
    if (shared != 0) {
        regions[n++] = (struct vm_region){
            .ipa = SYS_CELL_RAM_IPA,
            .size = shared,
            .host = object_at(binary_object)->host,
            .prot = 5, /* PROT_READ | PROT_EXEC */
        };
    }
    regions[n++] = (struct vm_region){
        .ipa = SYS_CELL_RAM_IPA + shared,
        .size = start - shared,
        .host = c->ram + shared,
        .prot = 7, /* PROT_READ | PROT_WRITE | PROT_EXEC: a binary copied whole runs here */
    };
    regions[n++] = (struct vm_region){
        .ipa = SYS_STACK_BOTTOM,
        .size = SYS_BOOT_END - SYS_STACK_BOTTOM,
        .host = c->ram + (SYS_STACK_BOTTOM - SYS_CELL_RAM_IPA),
        .prot = 3, /* PROT_READ | PROT_WRITE */
    };
    if (vm_make(&c->vm, runtime, regions, n, SYS_CELL_ENTRY_IPA, SYS_BOOT_INFO_IPA, why) < 0) {
        return -1;
    }
    c->vm_made = 1;
    return 0;
}

/* A cell's state as it is before it runs; what belongs to the slot (the
 * backing, the Bedrock thread, its wake word) is left alone. */
static void fresh_state(struct cell* c, uint32_t index) {
    if (c->index != index || c->stack == NULL || c->windows == NULL) {
        bedrock_die("bug: a cell in a slot that was not made, or made with another index");
    }
    log_keep(c);
    c->log_past = 0;
    c->log_read = false;
    c->incarnation++; /* a Cell capability to the last cell here is inert now */
    if (c->incarnation == 0) {
        bedrock_die("bug: a slot's incarnation went round to 0, which names any cell (CELL_STOP)");
    }
    c->charged = index; /* its own slot's share; bedrock_cell_spawn names the spawner's */
    if (c->deliver_queued || c->deliver_next != NULL) {
        bedrock_die("bug: a cell made in a slot that a delivery has queued");
    }
    if (c->exit_owed || c->exit_next != NULL) {
        bedrock_die("bug: a cell made in a slot whose last cell's exit is owed to init");
    }
    if (c->space_window_top != 0) {
        bedrock_die("bug: a cell made in a slot whose last cell's space windows are counted still");
    }
    bedrock_cell_state_set(c, CELL_RUNNABLE); /* which refuses a slot whose thread is parked */
    c->stopping = 0;
    c->paused = false; /* the last cell's, ended paused */
    c->pending = 0;
    memset(c->offers, 0, sizeof c->offers);
    c->needs_send_slot = false;
    c->pull_refused = 0;
    c->send_refused = 0;
    c->send_immediate = 0;
    c->parked = 0;
    c->lent = NULL;
    c->borrower = NULL;
    c->owner_slots = 0;
    c->has_owner_exit = false;
    c->loans = 0;
    c->returned_count = 0;
    c->returned_head = 0;
    c->note_head = 0;
    c->note_count = 0;
    c->assets = 0;
    c->page_reply = 0;
    c->client = 0;
    c->group = false;
    c->exit_count = 0;
    c->exit_code = 0;
    c->ready = false;
    c->unnamed = false; /* bedrock_cell_spawn marks an unnamed spawn */
    c->named = false;   /* and a named one */
    c->table[0] = 0;    /* bedrock_cell_spawn's for a named one */
    c->table[1] = 0;
    c->discard = false;              /* cell_set_discard */
    c->one_writer = false;           /* the start's, or the spawner's */
    c->cell_object = CELL_NO_OBJECT; /* bedrock_cell_spawn names it after this */
    if (c->cell_tells != 0 || (c->display_writes | c->input_reads | c->instance_writes) != 0) {
        bedrock_die(
            "bug: a cell made in a slot whose last cell's table still counts Cell events or "
            "holders' slots");
    }
    cap_table_init(&c->caps);
    if (c->ram_blocks != 0 || c->stack_pages != 0) {
        bedrock_die(
            "bug: a cell made in a slot whose last cell's RAM or stack aliases are charged still");
    }
    if (c->ram_owed != 0) {
        bedrock_die("bug: a cell made in a slot whose last cell's RAM is owed still");
    }
    if (c->vm_busy || c->windows_unsettled) {
        bedrock_die(
            "bug: a cell made in a slot whose task mapping is busy, or whose windows are "
            "unsettled");
    }
    if (c->large_maps != 0) {
        bedrock_die(
            "bug: a cell made in a slot whose last cell's large mappings are counted still");
    }
    c->ram_start = 0; /* the start's, after mapping RAM: cell_create and cell_prepare */
    c->ram_next = 0;
    memset(c->ram_whole, 0, sizeof c->ram_whole);
    for (uint32_t e = 0; e < CELL_RAM_EXTENTS; e++) {
        if (c->ram_extent[e] != NULL) {
            bedrock_die("bug: a cell made in a slot whose last cell's RAM has an extent still");
        }
    }
    c->ram_refused = false;
    c->memory_maps = 0;
    c->window_next = SYS_WINDOW_IPA;
    c->snapshot = 0;
    c->tx_unflushed = 0;
    c->committed_pending = 0;
    c->line_len = 0;
    c->output_len = 0;
    c->frame_pending = 0;
    c->frame_pending_ns = 0;
    c->spaces = SPACES_IDLE;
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
        bedrock_die("bug: a start of a binary that is no Memory object, or not within its blocks");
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
        bedrock_die("bug: a cell made in a slot that is not free");
    }
    start_check(binary_object, binary_size, blocks);
    struct cell_asset_manifest manifest;
    if (!cell_assets(object_at(binary_object)->host, binary_size, &manifest) || manifest.count)
        binary_dead(path, "bootstrap binary requires a resource loader");
    copy_name(c->path, path);
    struct vm_refusal why;
    if (slot_ram(c, &why) < 0
        || ram_share(c, binary_object, cell_binary_shared(binary_object, binary_size), &why) < 0
        || slot_vm(c, blocks, binary_object, NULL, &why) < 0)
    {
        vm_refusal_print(&why);
        bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
    }
    fresh_state(c, index);
    c->ram_start = blocks;
    ram_charge_start(c);
    load_binary(c, binary_object, binary_size);
    write_boot_state(c);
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
    print_str(
        BEDROCK_STDERR, "bedrock: a binary is built for a CPU this host is not: it needs HWCAP ");
    print_hex(BEDROCK_STDERR, needs);
    print_str(BEDROCK_STDERR, ", the host has ");
    print_hex(BEDROCK_STDERR, host_isa);
    print_str(BEDROCK_STDERR, " (cell/sys.h, SYS_BINARY_ISA): build it for this host's target\n");
    return false;
}

static bool runtime_matches(const uint8_t* image, const struct vm_runtime* runtime) {
    const uint8_t* id = runtime ? runtime->id : vm_runtime_id;
    return !memcmp(image + SYS_BINARY_RUNTIME, id, sizeof vm_runtime_id)
        && (!runtime || !memcmp(image + SYS_BINARY_ISA, &runtime->isa, sizeof runtime->isa));
}

static uint32_t binary_blocks(
    uint32_t                 binary_object,
    uint64_t                 binary_size,
    uint32_t*                flags,
    bool                     direct,
    const struct vm_runtime* runtime) {
    const struct object* binary = object_at(binary_object);
    if (binary->kind != SYS_OBJ_MEMORY || binary_size < SYS_BINARY_SHARED + sizeof(uint64_t)
        || binary_size > binary->size)
    {
        return 0;
    }
    if (!binary_isa_fits(binary->host) || !runtime_matches(binary->host, runtime)) {
        return 0;
    }
    /* Read the backing object's RAM word once to size the start. */
    uint64_t word;
    memcpy(&word, binary->host + SYS_BINARY_RAM, sizeof word);
    uint64_t                    own = (binary_size + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;
    struct sys_namespace_access access;
    /* The pool's floor past the binary, which the runtime checks too
     * (cell/cell.ld): so a start's blocks hold more than the binary, and
     * more than the pages it shares (slot_vm). And a shared word within the
     * binary (cell/sys.h, SYS_BINARY_SHARED), which a binary built before
     * it had not: its bytes there are instructions. */
    uint64_t shared;
    memcpy(&shared, binary->host + SYS_BINARY_SHARED, sizeof shared);
    if (!cell_namespace_access(binary->host, binary_size, 0, &access, NULL) || word < own
        || word > SYS_RAM_BLOCKS_MAX || word * SYS_BLOCK_SIZE - binary_size < SYS_POOL_MIN
        || shared > binary_size)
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
    return binary_blocks(object, size, flags, true, NULL);
}

uint32_t cell_root_blocks(const struct cell_spawn* d, uint32_t* flags) {
    return binary_blocks(d->binary, d->root->size, flags, true, d->entry.runtime);
}

/* Bound the immutable Memory objects Bedrock holds for boot-enrolled programs. */
static struct program_binary programs[SYS_BOOT_PROGRAMS_MAX];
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

bool cell_program_read(struct program_binary* p, const struct vm_runtime* runtime) {
    p->blocks = binary_blocks(p->object, p->size, NULL, false, runtime);
    if (!p->blocks || p->size < sizeof p->interface)
        return false;
    const uint8_t* image = object_at(p->object)->host;
    memcpy(&p->interface, image + p->size - sizeof p->interface, sizeof p->interface);
    struct cell_asset_manifest manifest;
    if (memcmp(p->interface.magic, SYS_PROGRAM_MAGIC, 8) || p->interface.named > 1
        || (p->interface.direction != SYS_PROGRAM_VALUE
            && (p->interface.direction & ~(SYS_RIGHT_SEND | SYS_RIGHT_RECV)))
        || p->interface.word[SYS_SPAWN_WORD_MAX - 1] || !cell_assets(image, p->size, &manifest))
        return false;
    p->asset_table = manifest.count ? cell_asset_least_size(manifest.count) : 0;
    return true;
}

void cell_program_load(const char* path) {
    if (program_count == SYS_BOOT_PROGRAMS_MAX)
        binary_dead(path, "program catalog full");
    struct program_binary* p = &programs[program_count];
    p->object = cell_image_load(path, &p->size);
    if (!cell_program_read(p, NULL))
        binary_dead(path, "invalid program interface or resource layout");
    if (p->asset_table)
        program_asset_mask |= 1u << program_count;
    if (program_find(p->interface.key.code))
        binary_dead(path, "duplicate program code hash");
    object_hold(p->object, SYS_RIGHT_READ);
    program_count++;
}

/* Admit the private bytes that will run. The backing Memory may still
 * have a writable mapping while Bedrock copies it. Recheck main's reservation
 * as well as the selected row before the slot acquires any authority. */
static bool image_admits(const uint8_t* image, uint64_t size, struct cell_entry entry) {
    struct sys_namespace_access main;
    if (size < SYS_BINARY_SHARED + sizeof(uint64_t) || !runtime_matches(image, entry.runtime)
        || !cell_namespace_access(image, size, 0, &main, NULL)
        || (main.writes & 1u) != (uint32_t)entry.one_writer)
        return false;
    struct sys_namespace_access access = main;
    if (entry.index && !cell_namespace_access(image, size, entry.index, &access, NULL))
        return false;
    return (access.reads & ~1u) == entry.bindings && !(access.writes & ~1u);
}

static bool image_assets_fit(const uint8_t* image, uint64_t size, uint32_t bundle) {
    struct cell_asset_manifest m;
    if (!cell_assets(image, size, &m) || !!m.count != !!bundle)
        return false;
    if (!bundle)
        return true;
    const struct object* assets = object_at(bundle - 1);
    return assets->kind == SYS_OBJ_MEMORY && !assets->writers
        && assets->size >= cell_asset_least_size(m.count);
}

int64_t cell_prepare(
    struct cell*       c,
    uint32_t           index,
    uint32_t           binary_object,
    uint64_t           binary_size,
    uint32_t           blocks,
    struct cell_entry  entry,
    const char*        name,
    const struct cell* parent) {
    if (c->state != CELL_FREE) {
        bedrock_die("bug: a cell prepared in a slot that is not free");
    }
    start_check(binary_object, binary_size, blocks);
    struct vm_refusal why;
    if (slot_ram(c, &why) < 0
        || ram_share(c, binary_object, cell_binary_shared(binary_object, binary_size), &why) < 0)
        return start_refused(cause_of(why.part), why.call, why.err);
    /* The shared bytes are the object's, which has no writer: what Bedrock
     * checks of them in its view is what the cell runs. */
    uint64_t shared = c->ram_shared;
    memcpy(c->ram + shared, object_at(binary_object)->host + shared, binary_size - shared);
    int64_t r = SYS_E_INVALID;
    if (image_assets_fit(c->ram, binary_size, entry.assets)
        && image_admits(c->ram, binary_size, entry))
    {
        r = slot_vm(c, blocks, binary_object, entry.runtime, &why);
        if (r < 0)
            r = start_refused(cause_of(why.part), why.call, why.err);
    }
    if (r < 0) {
        uint64_t copied =
            ((binary_size + SYS_PAGE_SIZE - 1) & ~(uint64_t)(SYS_PAGE_SIZE - 1)) - shared;
        if (copied != 0 && task_discard(c->ram + shared, copied) < 0)
            bedrock_die("could not discard a refused binary copy");
        ram_unshare(c);
        return r;
    }
    /* From here nothing fails, and the cell is written. */
    copy_name(c->path, name);
    fresh_state(c, index);
    c->ram_start = blocks;
    ram_charge_start(c);
    c->binary_object = binary_object;
    c->binary_size = binary_size;
    /* Bedrock's own capability to the binary while the cell lives, released
     * where it ends (cell_finish): a spawn copies from it, whatever the
     * cell that started this one does with its handle. Taken here, after
     * everything the host could refuse. */
    object_hold(binary_object, SYS_RIGHT_READ);
    c->program = entry.selected;
    if (c->program)
        program_acquire(c->program - 1);
    c->starter = parent ? parent->index + 1 : 0;
    write_boot_state(c);
    if (entry.assets) {
        c->assets = entry.assets;
        object_hold(c->assets - 1, SYS_RIGHT_READ); /* outlives a dropped application handle */
        struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
        int64_t               h = cell_cap_give(c, c->assets - 1, SYS_RIGHT_READ);
        if (h < 0)
            bedrock_die("bug: no capability slot for startup resources");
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
        bedrock_die("bug: no slot for a fresh cell's binding");
    boot->binding = (uint64_t)h;
}

void cell_set_discard(struct cell* c) {
    struct sys_boot_info* boot = (struct sys_boot_info*)cell_ram_at(c, SYS_BOOT_INFO_IPA);
    boot->flags |= SYS_CELL_DISCARD;
    c->discard =
        true; /* Bedrock's own record, for the cells it spawns: the boot info is the cell's */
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
        bedrock_die("bug: a cell given a second boot capability");
    }
    struct cap* k = cap_lookup(&c->caps, (uint64_t)handle, SYS_OBJ_CHANNEL);
    if (!k)
        bedrock_die("bug: boot capability is not a channel");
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
    print_str(BEDROCK_STDERR, esr_class_name(f->esr));
    print_str(BEDROCK_STDERR, "\n  esr=");
    print_hex(BEDROCK_STDERR, f->esr);
    print_str(BEDROCK_STDERR, " elr=");
    print_hex(BEDROCK_STDERR, f->elr);
    print_str(BEDROCK_STDERR, " far=");
    print_hex(BEDROCK_STDERR, f->far);
    print_str(BEDROCK_STDERR, " spsr=");
    print_hex(BEDROCK_STDERR, f->spsr);
    print_str(BEDROCK_STDERR, "\n");
    for (uint64_t i = 0; i < 31; i++) {
        print_str(BEDROCK_STDERR, i % 4 == 0 ? "  x" : " x");
        print_u64(BEDROCK_STDERR, i);
        print_str(BEDROCK_STDERR, "=");
        print_hex(BEDROCK_STDERR, f->x[i]);
        if (i % 4 == 3 || i == 30) {
            print_str(BEDROCK_STDERR, "\n");
        }
    }
    print_str(BEDROCK_STDERR, "  sp=");
    print_hex(BEDROCK_STDERR, f->sp);
    print_str(BEDROCK_STDERR, "\n");
}

static void cell_finish(struct cell* c, int64_t code, uint32_t fault);
void        mailbox_discard(void);
static void lend_finish(struct cell* c);

/* EXIT: the summary line; the cell is done and is not run again. Its slots
 * after this one are never served. */
static int64_t op_exit(struct cell* c, const struct sys_slot* s) {
    int64_t  code = (int64_t)s->a;
    uint64_t wall_ns = bedrock_now_ns() - bedrock_start_ns;
    /* EXIT has won. Refuse a later stop and further deliveries through
     * the final stdout drain, diagnostic and reap. */
    c->stopping = 3;
    cell_out_flush_now(c);
    /* EXIT always runs on the owner. As for stdout, keep the cell live
     * while the console drains, before publishing its end. */
    cell_handoff_off();
    bedrock_unlock();
    say(c, "exit ");
    print_i64(BEDROCK_STDERR, code);
    print_str(BEDROCK_STDERR, ": exits=");
    print_u64(BEDROCK_STDERR, c->exit_count);
    print_str(BEDROCK_STDERR, " wall=");
    print_u64(BEDROCK_STDERR, wall_ns / 1000000u);
    print_str(BEDROCK_STDERR, " ms\n");
    if (code < 0 || code > 255) {
        say(c, "exit code out of range, taken as 255\n");
        code = 255;
    }
    bedrock_lock();
    cell_finish(c, code, 0);
    return 0;
}

/* A mapped Memory object with a separate backing extent. Large unmaps can
 * take time proportional to the resident pages and run outside Bedrock's lock. */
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
 * an op: counted (bedrock/cell.h, large_maps), so that a cell's end, every op
 * that takes a capability out of a table and every turn of a lend ask
 * without a walk of the table. */
static int maps_large(const struct cell* c) {
    return c->large_maps != 0;
}

/* One arm per inspector under the Bedrock lock. Walk only armed readers,
 * never the slot table. Unlink before delivery, including when the CQ is
 * full. A dying reader also leaves here, before its slot can be reused. */
static struct cell* inspectors;

static void cells_changed(bool client) {
    struct cell** link = &inspectors;
    for (uint32_t n = 0; *link; n++) {
        if (n == bedrock_cell_count)
            bedrock_die("bug: cycle in CELLS readers");
        struct cell* reader = *link;
        if (reader->state != CELL_DONE && reader->cells == CELLS_CLIENTS && !client) {
            link = &reader->inspect_next;
            continue;
        }
        *link = reader->inspect_next;
        reader->inspect_next = NULL;
        if (reader->state != CELL_DONE) {
            reader->cells = CELLS_PENDING;
            cell_deliver(reader);
        }
    }
}

/* The end of a root started with SYS_CELL_GROUP, under the lock. No cell
 * started later can be charged to this share: a stopping cell is served no
 * further op (serve_range), and a root passes over the slot while one of
 * these lives (bedrock/main.c, slot_share_held). */
static void group_stop(const struct cell* root) {
    if (root->charged != root->index || root->state != CELL_DONE) {
        bedrock_die("bug: a group stopped before its root ended");
    }
    for (uint32_t i = 0; i < bedrock_cell_count; i++) { /* Bound: the slots in use */
        const struct cell* k = bedrock_cell(i);
        if (k != root && k->charged == root->index
            && (k->state == CELL_RUNNABLE || k->state == CELL_WAITING) && !k->stopping
            && bedrock_cell_stop(i) < 0)
        {
            bedrock_die("bug: a live cell of a group refused its stop");
        }
    }
}

/* The cell is done, by EXIT, a fault or a stop (docs/m6.md 5): its windows,
 * its mappings and its capabilities go, so that the slot's next cell starts
 * clean, each capability released under the close rule (docs/mailbox.md
 * 2), the Display and the Input with them. The thread that ran the
 * cell's turn makes the slot free (cell_ended), unless init's queue has no
 * room for the EXITED, which is then owed and the slot kept until it is in
 * the queue (bedrock/main.c, "The exits owed to init"). Done first, so that from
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
        bedrock_die("bug: ending a cell without an idle task");
    }
    cell_handoff_off();
    space_vm_busy(c, true);
    bedrock_unlock();
    vm_reap(&c->vm);
    bedrock_lock();
    /* A delivery can report a stop while the task is being reaped.
     * Finish its output before publishing EXITED. */
    cell_out_flush_now(c);
    stop_diagnostic(c);
    c->stopping = 0;
    bedrock_cell_state_set(c, CELL_DONE);
    if (c->group) {
        group_stop(c);
    }
    if (c == bedrock_replicator_cell) {
        c->spaces = SPACES_IDLE;
        store_replicator_end();
    }
    c->exit_code = code;
    lend_finish(c);
    /* Nothing from this task may access a grant once it is released. */
    vm_destroy(&c->vm);
    c->vm_made = 0;
    space_release_cell(c); /* cap_release discards writes when the last live holder goes */
    space_vm_busy(c, false);
    if (c->snapshot) {
        space_snapshot(c);
    }
    cell_caps_end(c);
    /* Publish only after release. CELL_TAKE tests the same Cell object
     * that posts ENDED to a CQ readable on another core under this lock. */
    cell_notify_ended(c, code);
    cells_changed(c->client);
    c->cells = CELLS_IDLE;
    bedrock_cell_exited(c, code, fault);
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
    cell_out_flush_now(c);
    log_reason(c, esr_class_name(f.esr));
    print_fault(c, &f);
    cell_finish(c, SYS_EXIT_FAULTED, 1);
    return 0;
}

/* MEM_CREATE: a Memory object of a bytes, charged to the cell's share of
 * memory (cell_share, cell_ram_limit), and a capability to it with READ and WRITE
 * (docs/m1.md 2.3). The slot in the table is looked for first: an object made with no
 * slot for its capability would have no holder, and nothing would free it. */
static int64_t op_mem_create(struct cell* c, const struct sys_slot* s, uint64_t* retry) {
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
    int64_t object = object_try_memory(s->a, c->charged, cell_share(c), retry);
    if (object < 0) {
        return object;
    }
    int64_t h = cell_cap_give(
        c, (uint32_t)object, SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DELEGATE);
    if (h < 0) {
        bedrock_die("bug: a capability slot counted free was not");
    }
    return h;
}

/* Preserve the backing offset within a 2 MiB block for large grants, so
 * Linux can use aligned huge-page mappings. The window grows monotonically
 * and returns 0 when the requested mapping would pass its end. */
static uint64_t window_place(const struct cell* c, const uint8_t* host, uint64_t span) {
    const uint64_t end = SYS_WINDOW_IPA + SYS_WINDOW_SIZE;
    uint64_t       ipa = c->window_next;
    if (ipa < SYS_WINDOW_IPA || ipa > end || ipa % SYS_MAP_ALIGN != 0) {
        bedrock_die("bug: a cell's next window IPA is outside its window region");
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
    if (s->b > o->size || s->d > o->size - s->b
        || !(
            s->e == SYS_RIGHT_READ ? cell_ram_writable(c, s->c, s->d) : cell_in_ram(c, s->c, s->d)))
        return SYS_E_BOUNDS;
    uint8_t* buf = cell_ram_at(c, s->c);
    if (s->e == SYS_RIGHT_READ)
        memcpy(buf, o->host + s->b, s->d);
    else
        memcpy(o->host + s->b, buf, s->d);
    return 0;
}

/* Memory and Display windows, including a Memory grant restored after
 * a refused move. Linux UAPI asm-generic/mman-common.h: PROT_READ=1,
 * PROT_WRITE=2. All three paths already hold a readable capability. */
static int64_t window_grant(
    const struct cell* c, const struct cap* k, uint64_t ipa, uint64_t span, const uint8_t* host) {
    int prot = (k->rights & SYS_RIGHT_WRITE) ? 3 : 1;
    return task_map(c->vm.pidfd, ipa, span, host, prot);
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
    if (!cell_ram_writable(c, s->b, sizeof(struct sys_mem_info))) {
        return SYS_E_BOUNDS;
    }
    if (cap->mapped_ipa == 0) {
        uint64_t span = memory_map_size(o);
        uint64_t ipa = window_place(c, o->host, span);
        if (ipa == 0) {
            return SYS_E_FULL;
        }
        if (c->memory_maps == CELL_MEMORY_MAPS_MAX) {
            return SYS_E_FULL;
        }
        if (window_grant(c, cap, ipa, span, o->host) < 0) {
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
 * When a WAIT parks its cell at the end of a doorbell (possibly before
 * a trailing CLOCK) and that doorbell made exactly one peer runnable,
 * its Bedrock thread can serve the peer's next turn directly.
 * Execution stays in the peer's own Linux task. A third party can wake the
 * lender using the borrowed task's eventfd. A hand-off never chains.
 *
 * Only Bedrock threads with the same scheduler policy lend. A cell with
 * large mapped objects keeps its own thread because revoke can block in the
 * kernel after dropping Bedrock's lock. A doorbell that releases the lock also
 * releases its deferred wake (cell_handoff_off). A cell whose WAIT has a
 * deadline lends too: its thread, inside the borrowed cell's task, stops
 * that task at the deadline as a kick would (cell_run, vm_run), and the
 * lend ends there (lend_turn), its own WAIT served again on that thread.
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
    uint64_t timed_ended;      /* lends ended at the deadline of the lender's WAIT */
} handoffs;

/* May c's thread run k's task? The two Decisions above. */
static int lend_allowed(const struct cell* c, const struct cell* k) {
    return c != bedrock_display_holder && k != bedrock_display_holder;
}

static int lend_large(const struct cell* k) {
    return maps_large(k);
}

/* c lends its thread: that thread out of the task of the cell it lent
 * itself to, unless this is that thread, which sees c's state at its next
 * turn (lend_turn). Whether it was kicked. Under the lock. */
static bool lend_kick(struct cell* c) {
    if (c->lent == NULL) {
        bedrock_die("bug: a lend's kick for a cell that does not lend");
    }
    if (bedrock_thread() == 1 + c->index) {
        return false;
    }
    cell_kick(c->lent);
    return true;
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
void cell_wake_if_waiting(struct cell* k) {
    if (k->state != CELL_WAITING || k->paused || k->page_reply) {
        return;
    }
    uint32_t before = k->wait_after ? (uint32_t)(k->wait_after - 1) : k->ring->cq_tail;
    if (k->cq_head == before) {
        return;
    }
    bedrock_cell_state_set(k, CELL_RUNNABLE);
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
    if (!bedrock_locked()) {
        bedrock_die("bug: a hand-off given up without the lock");
    }
    if (handoff_to != NULL) {
        cell_wake(handoff_to);
    }
    handoff_to = NULL;
    handoff_from = NULL;
}

/* ---- The flush and its waiters (docs/m3.md 3) --------------------------- */

/* A flush began: the transactions without SYNC so far are its own. No
 * cell has CELL_TX_FLUSH here: the flush before this one has ended. A
 * walk of every slot, as cell_flush_ended's is: twice 7 us of a flush beside
 * 500 slots (cells_count_check has the measure), where a flush is two
 * syncs of the drive, a millisecond and more. */
void cell_flush_took(void) {
    for (uint32_t i = 0; i < bedrock_cell_count; i++) {
        struct cell* c = bedrock_cell(i);
        if (c->tx_unflushed == CELL_TX_NEXT) {
            c->tx_unflushed = CELL_TX_FLUSH;
        } else if (c->tx_unflushed != 0) {
            bedrock_die("bug: a flush began before the one before it told its cells");
        }
    }
}

/* A flush ended with generation on the drive: every cell with a
 * transaction without SYNC of the kinds in which (CELL_TX_*) gets one
 * COMMITTED event, and the commits that wait for the drive look again
 * (bedrock_flush_wait). A cell that also committed after the flush began
 * hears of that at the end of the next one. */
void cell_flush_ended(uint64_t generation, uint32_t which) {
    for (uint32_t i = 0; i < bedrock_cell_count; i++) {
        struct cell* c = bedrock_cell(i);
        if ((c->tx_unflushed & which) != 0) {
            c->tx_unflushed &= ~which;
            cell_committed(c, generation);
        }
    }
}

uint64_t bedrock_flush_wait(void) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a wait for the drive without the lock");
    }
    uint64_t target = store_flush_target();
    /* Bound: each turn is one sleep that a flush's end ends, and the flush
     * after the one in flight holds everything committed by now. */
    while (store_flushed() < target) {
        uint32_t seen = bedrock_flush_request();
        cell_handoff_off(); /* the doorbell is not served in one hold of the lock */
        bedrock_unlock();
        bedrock_flush_sleep(seen);
        bedrock_lock();
    }
    return target;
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
void cell_receiver_full(struct cell* c) {
    cell_out_save(c);
    c->receiver_full = true;
    if (c == bedrock_init_cell) {
        cell_dead(c, "no room in init's capability table");
        return;
    }
    if (bedrock_cell_stop(c->index) < 0) {
        bedrock_die("bug: a live cell could not be stopped");
    }
}

/* ---- A cell's capability table (bedrock/cap.h, struct cap_table) ----------- */

/* What a slot's share may hold, in bytes, of what share_held counts
 * (bedrock/cap.h): a cell's table past its first step counts against the same
 * share as the RAM its cells take and the Memory objects they made. */
static uint64_t share_limit(const struct share* share) {
    return (uint64_t)cell_ram_limit(share) * SYS_BLOCK_SIZE;
}

/* For the report: the most slots one table made, and the steps refused. */
static struct {
    uint32_t top;
    uint64_t share; /* steps past their slot's share, or a share it hangs from */
    uint64_t room;  /* steps the machine had no room for */
    uint64_t index; /* reserves of a table at every index there is */
} cap_tables;

/* A step is written as it is made (cap_table_grow), so the host backs its
 * pages at once and nothing of it is owed to the room afterwards (bedrock/room.h):
 * the room is asked for it, and not told of a promise. */
int64_t cell_cap_grow(struct cell* c, uint32_t n) {
    struct cap_table* t = &c->caps;
    if (n > CAP_STEP || t->free >= n) {
        bedrock_die("bug: a reserve of more slots than a step, or a growth with the slots free");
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
        bedrock_die("bug: a table below every index did not grow");
    }
    share_add(share, SHARE_CAP_BYTES, CAP_STEP_BYTES);
    if (t->top > cap_tables.top) {
        cap_tables.top = t->top;
    }
    if (t->free < n) {
        bedrock_die("bug: a step grown that holds fewer slots than reserved");
    }
    return 0;
}

/* CAP_CLONE (docs/mailbox.md 5): check the full 64-bit request before
 * narrowing to the rights of a capability. A Space's live READ may be
 * weakened to SNAPSHOT. Only a Clipboard may duplicate WRITE. */
static int64_t clone_rights(uint32_t kind, const struct cap* k, const struct sys_slot* s) {
    uint32_t allowed = k->rights;
    if (kind == SYS_OBJ_SPACE && ((allowed | s->b) & SYS_RIGHT_SNAPSHOT)) {
        if (!(allowed & (SYS_RIGHT_READ | SYS_RIGHT_SNAPSHOT)))
            return SYS_E_RIGHTS;
        allowed = (allowed & SYS_RIGHT_DELEGATE) | SYS_RIGHT_SNAPSHOT;
    }
    if ((k->rights & SYS_RIGHT_DUPLICATE) == 0 || (s->b & ~(uint64_t)allowed) != 0
        || ((s->b & SYS_RIGHT_WRITE) != 0 && kind != SYS_OBJ_CLIPBOARD)
        || (s->b & ~((uint64_t)SYS_RIGHT_DELEGATE)) == 0)
    {
        return SYS_E_RIGHTS;
    }
    return 0;
}

static int64_t op_cap_clone(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0 || s->b == 0) {
        return SYS_E_INVALID;
    }
    struct cap* k = cap_lookup(&c->caps, s->a, 0);
    if (k == NULL) {
        return SYS_E_INVALID;
    }
    uint32_t kind = object_at(k->object)->kind;
    int64_t  r = clone_rights(kind, k, s);
#ifdef BEDROCK_RING_TEST
    host_clone_decision(kind, k->rights, s->b, r == 0);
#endif
    if (r != 0) {
        return r;
    }
    r = cell_cap_reserve(c, 1); /* k stays where it is: the table never moves */
    if (r < 0) {
        return r;
    }
    /* A Space capability is one object of the cell's share (bedrock/cap.h, struct cap). */
    if (kind == SYS_OBJ_SPACE && !share_room(cell_share(c), 1)) {
        return SYS_E_FULL;
    }
    int64_t h = cell_cap_give(c, k->object, (uint32_t)s->b);
    if (h > 0 && kind == SYS_OBJ_SPACE) {
        cap_charge(cell_share(c), &c->caps.slots[SYS_HANDLE_INDEX((uint64_t)h)]);
    }
    return h;
}

/* A spawn's word (cell/sys.h, SYS_SPAWN_WORD_MAX) in a copy of the cell's
 * memory, SYS_SPAWN_WORD_MAX bytes: 0, or SYS_E_INVALID for one that is
 * empty, has no NUL within the limit or holds a byte that is not a
 * letter, a digit, "-" or "_". */
static int64_t word_check(const char* word) {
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

/* CELL_FORK's word, copied from the cell, whose memory is untrusted, into
 * word: word_check's result, or SYS_E_BOUNDS for one not in its RAM. */
static int64_t spawn_word(struct cell* c, uint64_t ipa, char* word) {
    if (!cell_in_ram(c, ipa, SYS_SPAWN_WORD_MAX)) {
        return SYS_E_BOUNDS;
    }
    memcpy(word, cell_ram_at(c, ipa), SYS_SPAWN_WORD_MAX);
    return word_check(word);
}

static int64_t spawn_binding(struct cell* c, bool named, uint32_t* binding) {
    struct cap* source = cap_lookup(&c->caps, c->store_handle, SYS_OBJ_SPACE);
    uint32_t    need = SYS_RIGHT_READ | SYS_RIGHT_DELEGATE;
    if (!named || !source || (source->rights & need) != need)
        return SYS_E_RIGHTS;
    *binding = source->object;
    return 0;
}

/* Both FORK and SPAWN reach here only on admission, under the same
 * lock as group_stop, before the new task can run. A retry, CHECK or
 * refusal never joins. Charge the final share, not the execution slot. */
static int64_t spawn_handle(struct cell* c, uint32_t object) {
    struct object* o = object_at(object);
    struct cell*   child = bedrock_cell(o->cell);
    struct share*  share = cell_share(child);
    if (child->group) {
        if (child->charged != child->index || share->group_pending || share->group_owner)
            bedrock_die("bug: starting over a live group");
        o->group = true;
        share->group_owner = object + 1;
        share->group_pending = 1;
    } else if (share->group_pending) {
        if (share->group_pending >= SYS_CELL_INDEX_LIMIT || c->stopping)
            bedrock_die("bug: admitting a child to a full or stopping group");
        share->group_pending++;
    }
    int64_t h = cell_cap_give(c, object, SYS_RIGHT_WRITE | SYS_RIGHT_TRANSFER);
    if (h < 0)
        bedrock_die("bug: a capability slot counted free was not");
    return h;
}

/* Compare names only within the selected row. The image sizes and access
 * masks were validated before the names pointer was returned. */
static int64_t program_bindings(
    struct cell*                       c,
    uint64_t                           given_ipa,
    uint64_t                           given_count,
    const struct sys_namespace_access* access,
    const char*                        names,
    const char*                        word) {
    if (given_count >= SYS_NAMESPACE_SLOTS || (!given_count != !given_ipa))
        return SYS_E_INVALID;
    if (given_count && !cell_in_ram(c, given_ipa, given_count * SYS_NAMESPACE_NAME))
        return SYS_E_BOUNDS;
    uint32_t missing = access->reads & ~1u;
    for (uint32_t i = 0; i < given_count; i++) { /* Bound: SYS_NAMESPACE_SLOTS */
        const char* given = (const char*)cell_ram_at(c, given_ipa + i * SYS_NAMESPACE_NAME);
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
        print_str(BEDROCK_STDERR, word ? word : "program");
        print_str(BEDROCK_STDERR, missing ? " needs " : " writes ");
        char label[SYS_NAMESPACE_NAME + 1] = { 0 };
        memcpy(label, name, SYS_NAMESPACE_NAME);
        print_str(BEDROCK_STDERR, label);
        print_str(BEDROCK_STDERR, "\n");
        return SYS_E_INVALID;
    }
    return 0;
}

static int64_t op_program_resolve(struct cell* c, const struct sys_slot* s) {
    if (s->b != SYS_OBJ_PROGRAM || s->c || s->d || s->e || s->f)
        return SYS_E_INVALID;
    if (!cell_in_ram(c, s->a, sizeof(struct sys_program_key)))
        return SYS_E_BOUNDS;
    struct sys_program_key key;
    memcpy(&key, cell_ram_at(c, s->a), sizeof key);
    if (c->program || !bedrock_init_cell)
        return SYS_E_INVALID; /* selected and bare starts are final */
    const struct program_binary* p = program_find(key.code);
    if (p)
        return memcmp(p->interface.key.boot, key.boot, sizeof key.boot) ? SYS_E_INVALID : 0;
    return bedrock_request_program(c, &key);
}

/* CELL_FORK (docs/mailbox.md 6; Decision 9 of docs/mailbox.md 13: no Instance
 * handle, an entry index, a Cell capability with WRITE and TRANSFER whose drop
 * ends the cell): a cell from this cell's binary with the entry a, its
 * first message the payload and the handles as MSG_SEND takes them, named
 * by the word at f when f is not 0; the handles leave this table for the
 * new cell's, and the Cell capability comes back. */
static int64_t op_cell_fork(struct cell* c, const struct sys_slot* s, uint64_t* retry) {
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
    if (!cell_namespace_access(binary->host, c->binary_size, s->a, &access, NULL)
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
    /* Paid for before the spawn's own objects are counted (spawn_room): the
     * new cell holds the Space ones on this cell's share. */
    uint32_t cost = attachments_cost(sent, caps, (uint64_t)n);
    share_pay(cell_share(c), cost); /* read_handles found the room */
    struct cell_spawn d = {
        .retry = retry,
        .entry = { .runtime = c->vm.runtime,
                   .selected = c->program,
                   .index = s->a,
                   .bindings = s->flags,
                   .one_writer = c->one_writer },
        .word = s->f != 0 ? word : NULL,
        .binding = binding,
        .payload = s->c == 0 ? NULL : cell_ram_at(c, s->b),
        .size = s->c,
        .caps = caps,
        .ncaps = (uint32_t)n,
    };
    int64_t object = bedrock_cell_spawn(c, &d);
    if (object < 0) {
        share_repay(cell_share(c), cost);
        return object;
    }
    int64_t handle = spawn_handle(c, (uint32_t)object);
    /* They entered the new cell's table with its first message, and leave
     * this one now, as in cell_cap_move. */
    for (int64_t i = 0; i < n; i++) { /* Bound: SYS_MSG_CAPS */
        attachment_sent(c, sent[i], &caps[i]);
    }
    /* Delivery can charge the parent's share. Finish the admitted
     * spawn and its transfers first, here and in CELL_SPAWN. */
    mailbox_discard();
    cells_changed(false);
    return handle;
}

/* WAIT: completes with the number of unread events once the queue meets
 * the caller's condition: nonempty, or a head different from its reading.
 * Otherwise the cell waits: 0, the slot
 * stays pending; unless a MSG_RECV of this doorbell was refused with
 * other than SYS_E_CLOSED, after which a WAIT completes
 * with SYS_E_INVALID instead (docs/mailbox.md 4, Decision 17 of
 * docs/mailbox.md 13): the pull was pushed with the WAIT and nobody read
 * its result, and a cell parked on a pull it never made would never
 * wake; back in the cell, the runtime's check of its pushed pulls' results
 * at the doorbell's return, or of the WAIT's own result, ends the cell
 * with a fault record. And unless the latest MSG_SEND of this doorbell was
 * refused, after which a WAIT completes with 0
 * (docs/mailbox.md 3, Decision 19 of docs/mailbox.md 13): a cell that
 * sends and waits for the answer in one doorbell sent nothing, and would
 * wait for an answer nobody owes it; the refusal is in the send's slot. A refused pull comes
 * first: it is a bug in the program, a refused send is not. And unless
 * the clock has reached the deadline in a, after which a WAIT completes
 * with 0 as well: at once for a deadline already reached,
 * and for one reached while the cell was parked when its thread, which
 * slept or ran the cell it lent itself to no later (cell_step,
 * cell_wake_by, lend_turn), has the drain served again from this slot
 * (cell_turn). The clock is read only for a WAIT that has
 * a deadline and no event. A bad argument: the error. */
static int64_t op_wait(struct cell* c, const struct sys_slot* s, volatile struct sys_slot* slot) {
    if (s->b > (uint64_t)UINT32_MAX + 1 || (s->c | s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    /* A handle retired earlier in this doorbell can have freed a wait
     * without a completion to trigger delivery (waiter_forget). */
    if (c->needs_send_slot && c->pending < SYS_SENDS_PENDING_MAX)
        mailbox_deliver(c);
    uint32_t tail = c->ring->cq_tail;
    uint32_t unread = c->cq_head - tail;
    uint32_t before = s->b ? (uint32_t)(s->b - 1) : tail;
    if (c->cq_head == before) {
        if (c->pull_refused) {
            slot->result = SYS_E_INVALID;
            return 1;
        }
        if (c->send_refused || (s->a != 0 && bedrock_now_ns() >= s->a)) {
            slot->result = 0;
            return 1;
        }
        if (unread == SYS_CQ_ENTRIES) {
            return SYS_E_FULL;
        }
        bedrock_cell_state_set(c, CELL_WAITING);
        c->parked = 1; /* the rest of this drain is the next turn's to finish (cell_turn) */
        c->wait_until = s->a;
        c->wait_after = s->b;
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
    if (c == bedrock_replicator_cell && (k->rights & SYS_RIGHT_WRITE)
        && object_at(k->object)->kind == SYS_OBJ_SPACE)
        space_close_direct(c, k);
    else
        cell_cap_close(c, k);
    mailbox_discard();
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
    if (!cell_ram_writable(c, s->b, sizeof(struct sys_display_info))) {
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
    if (!cell_ram_writable(c, s->c, sizeof(struct sys_mem_info))) {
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
        if (window_grant(c, cap, ipa, span, display_buffer(b)) < 0) {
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

/* The sole Input reader can describe the focus, without injecting input.
 * Check IEEE 754 bits in integer registers. Both signs of zero are valid. */
static int64_t op_input_caret(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0)
        return SYS_E_INVALID;
    struct cap* k = cap_lookup(&c->caps, s->a, SYS_OBJ_INPUT);
    if (k == NULL)
        return SYS_E_INVALID;
    if ((k->rights & SYS_RIGHT_READ) == 0 || c != bedrock_input_holder)
        return SYS_E_RIGHTS;
    struct sys_input_caret report;
    if (!cell_in_ram(c, s->b, sizeof report))
        return SYS_E_BOUNDS;
    memcpy(&report, cell_ram_at(c, s->b), sizeof report);
    if (report.field > 3 || (report.field != 0 && report.generation == 0))
        return SYS_E_INVALID;
    uint32_t coordinates[4];
    memcpy(coordinates, &report.x, sizeof coordinates);
    for (uint32_t i = 0; i < 4; i++) {
        if (coordinates[i] > 0x3f800000u && coordinates[i] != 0x80000000u)
            return SYS_E_INVALID;
    }
    input_caret(&report);
    return 0;
}

/* INPUT_WRITE (docs/m6.md 4): c records at b, each checked whole before
 * any is taken, so that a bad one refuses them all; then each in order,
 * stamped with the clock, a move setting the pointer and the rest taking
 * it, to the Input's holder as a device's would go. A button says that it
 * was written, since a holder may want a person for what it does. */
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
    static struct sys_input records[SYS_INPUT_WRITE_MAX]; /* the Bedrock lock serializes writes */
    const struct display_mode* mode = display_mode();
    memcpy(records, cell_ram_at(c, s->b), s->c * sizeof records[0]); /* a copy: untrusted */
    for (uint64_t i = 0; i < s->c; i++) { /* Bound: SYS_INPUT_WRITE_MAX */
        const struct sys_input* r = &records[i];
        if ((r->kind != SYS_INPUT_WHEEL && r->paste_ticket != 0) || r->time_ns != 0
            || (r->kind == SYS_INPUT_COMPOSITION ? !input_mark_valid(r) : !input_key_valid(r)))
        {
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
                if (r->code > SYS_WHEEL_SKY || r->wheel_phase > SYS_WHEEL_MOMENTUM
                    || (r->code >= SYS_WHEEL_PAN
                        && (!r->wheel_phase || r->wheel_phase == SYS_WHEEL_MOMENTUM))
                    || (r->value == 0 && r->wheel_phase != SYS_WHEEL_BEGIN
                        && r->wheel_phase != SYS_WHEEL_END && r->wheel_phase != SYS_WHEEL_CANCEL))
                {
                    return SYS_E_INVALID;
                }
                break;
            case SYS_INPUT_TOUCH:
                /* A writer owns one virtual panel, never a physical slot. */
                if (r->code || r->value || r->x || r->y)
                    return SYS_E_INVALID;
                for (uint32_t j = 0; j < SYS_TOUCH_SLOTS; j++) {
                    const struct sys_touch* p = &r->touches[j];
                    if ((uint32_t)p->x >= mode->w || (uint32_t)p->y >= mode->h
                        || (!p->id && (p->x || p->y)))
                        return SYS_E_INVALID;
                }
                break;
            case SYS_INPUT_COMPOSITION: break;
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
        if (r->kind == SYS_INPUT_BUTTON) {
            r->button_flags = SYS_BUTTON_WRITTEN;
        }
        r->time_ns = bedrock_now_ns();
        input_inject(r);
    }
    return (int64_t)s->c;
}

static int64_t frozen_asset(struct cell* c, uint64_t handle) {
    struct cap* k = cap_lookup(&c->caps, handle, SYS_OBJ_MEMORY);
    if (!k)
        return SYS_E_INVALID;
    uint32_t             need = SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE;
    const struct object* o = object_at(k->object);
    if ((k->rights & need) != need || o->writers || o->holds != 1
        || o->owner == OBJECT_OWNER_BEDROCK)
        return SYS_E_RIGHTS;
    return (int64_t)k->object + 1;
}

/* One plus the Memory a program's blobs are in: the image's catalog, or a
 * frozen blob table that only handle names. */
static int64_t asset_object(struct cell* c, uint64_t handle) {
    struct cap* k = cap_lookup(&c->caps, handle, SYS_OBJ_MEMORY);
    if (k && k->object == system_assets)
        return (k->rights & SYS_RIGHT_READ) ? (int64_t)k->object + 1 : SYS_E_RIGHTS;
    return frozen_asset(c, handle);
}

int64_t cell_program_asset_install(struct cell* c, struct program_binary* p, uint64_t handle) {
    int64_t asset = asset_object(c, handle);
    if (asset < 0)
        return asset;
    struct object* o = object_at((uint32_t)asset - 1);
    if (o->size < p->asset_table)
        return SYS_E_BOUNDS;
    if (cell_asset_charged((uint32_t)asset)) {
        /* The table and the objects bound to it are the catalog owner's for
         * the boot: from no share, as while it was written, or from the
         * slot of a cell started with it that has ended. */
        struct share* target = cell_share(c);
        bool          moves = o->owner != c->charged;
        uint32_t      payer;
        uint32_t      bound = object_bound_count((uint32_t)asset - 1, &payer);
        uint32_t      paid = payer != c->charged ? bound : 0;
        /* One question of the share for all that moves onto it: the
         * table's bytes and entry, and an object for each it binds. */
        if (!cell_share_fits(
                target,
                share_limit(target),
                objects_charge((uint32_t)moves + paid) + (moves ? object_memory_charge(o) : 0)))
            return SYS_E_FULL;
        object_adopt_memory(o, share_of(o->owner), c->charged, target);
        if (bound != 0)
            object_bound_adopt((uint32_t)asset - 1, share_of(payer), c->charged, target);
    }
    p->assets = (uint32_t)asset;
    object_hold(p->assets - 1, SYS_RIGHT_READ); /* catalog lives for this boot */
    return 0;
}

/* A cell opens a bound Space or catalog with READ. A pager stays behind
 * ASSET_PAGE and its binder sponsors the one-shot reply channels. */
static int64_t bindable(struct cell* c, uint64_t handle) {
    struct cap* k = cap_lookup(&c->caps, handle, SYS_OBJ_SPACE);
    if (!k) {
        k = cap_lookup(&c->caps, handle, SYS_OBJ_CHANNEL);
        if (k) {
            const struct object* pager = object_at(k->object);
            if (!(k->rights & SYS_RIGHT_SEND) || pager->owner != c->charged)
                return SYS_E_RIGHTS;
            return pager->depth ? (int64_t)k->object : SYS_E_INVALID;
        }
        k = cap_lookup(&c->caps, handle, SYS_OBJ_MEMORY);
        if (!k)
            return SYS_E_INVALID;
        if (k->object != system_assets) {
            /* Init can already delegate these bytes. Restrict a retained
             * catalog to one frozen, init-funded leaf. No nested bindings. */
            const struct object* o = object_at(k->object);
            if (c != bedrock_init_cell || o->owner != c->charged || o->bound
                || !(k->rights & SYS_RIGHT_TRANSFER) || frozen_asset(c, handle) < 0)
                return SYS_E_RIGHTS;
        }
    }
    return (k->rights & SYS_RIGHT_READ) ? (int64_t)k->object : SYS_E_RIGHTS;
}

/* One plus the blob table a binder is writing: a Memory of its, with WRITE
 * and no other capability, which only a frozen copy of starts a cell. */
static int64_t written_asset(struct cell* c, uint64_t handle) {
    struct cap* k = cap_lookup(&c->caps, handle, SYS_OBJ_MEMORY);
    if (!k)
        return SYS_E_INVALID;
    const struct object* o = object_at(k->object);
    if (!(k->rights & SYS_RIGHT_WRITE) || o->holds != 1 || o->owner == OBJECT_OWNER_BEDROCK)
        return SYS_E_RIGHTS;
    return (int64_t)k->object + 1;
}

static int64_t op_assets_bind(struct cell* c, const struct sys_slot* s) {
    struct cap* instance = cap_lookup(&c->caps, s->a, SYS_OBJ_INSTANCE);
    if (!instance || !s->d || s->d > SYS_ASSET_OBJECTS_MAX || s->e || s->f
        || !cell_in_ram(c, s->c, s->d * sizeof(uint64_t)))
        return SYS_E_INVALID;
    if (!(instance->rights & SYS_RIGHT_WRITE))
        return SYS_E_RIGHTS;
    int64_t table = written_asset(c, s->b);
    if (table < 0)
        return table;
    static uint32_t objects[SYS_ASSET_OBJECTS_MAX]; /* under the lock, as every op is */
    for (uint32_t i = 0; i < s->d; i++) {           /* Bound: SYS_ASSET_OBJECTS_MAX */
        uint64_t handle;
        memcpy(&handle, cell_ram_at(c, s->c + i * sizeof handle), sizeof handle);
        int64_t object = bindable(c, handle);
        if (object < 0)
            return object;
        objects[i] = (uint32_t)object;
    }
    return object_bind((uint32_t)table - 1, objects, (uint32_t)s->d);
}

static int64_t op_asset_open(struct cell* c, const struct sys_slot* s) {
    struct cap* k = cap_lookup(&c->caps, s->a, SYS_OBJ_MEMORY);
    if (!k || s->c || s->d || s->e || s->f)
        return SYS_E_INVALID;
    if (!(k->rights & SYS_RIGHT_READ))
        return SYS_E_RIGHTS;
    int64_t object = object_bound(k->object, s->b);
    if (object < 0)
        return object;
    if (object_at((uint32_t)object)->kind == SYS_OBJ_CHANNEL)
        return SYS_E_RIGHTS; /* usable only through ASSET_PAGE */
    if (cell_cap_reserve(c, 1) < 0)
        return SYS_E_FULL;
    return cell_cap_give(c, (uint32_t)object, SYS_RIGHT_READ);
}

static int64_t op_program_assets(struct cell* c, const struct sys_slot* s) {
    struct cap* instance = cap_lookup(&c->caps, s->a, SYS_OBJ_INSTANCE);
    if (!instance || s->b >= program_count || !(program_asset_mask & (1u << s->b)) || s->e || s->f)
        return SYS_E_INVALID;
    if (!(instance->rights & SYS_RIGHT_WRITE))
        return SYS_E_RIGHTS;
    struct program_binary* p = &programs[s->b];
    if (!s->c) {
        if (!cell_ram_writable(c, s->d, sizeof p->size))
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
    return cell_program_asset_install(c, p, s->c);
}

/* CELL_SPAWN's boot and sync, attachments as MSG_SEND's (check_handles),
 * each a move of a Channel endpoint or no handle at all, the two not one
 * object: how many there are, boot first, with the capabilities in sent
 * and what enters the new table in caps; or the error. Nothing moves. */
static int64_t spawn_endpoints(
    struct cell* c, const struct sys_cell_spawn* a, struct cap** sent, struct msg_cap* caps) {
    struct sys_attachment at[2];
    uint64_t              n = 0;
    if (a->boot.handle != 0) {
        at[n++] = a->boot;
    } else if (a->boot.rights != 0 || a->boot.disposition != 0) {
        return SYS_E_INVALID;
    }
    if (a->sync.handle != 0) {
        at[n++] = a->sync;
    } else if (a->sync.rights != 0 || a->sync.disposition != 0) {
        return SYS_E_INVALID;
    }
    for (uint64_t i = 0; i < n; i++) { /* Bound: 2 */
        if (at[i].disposition != SYS_CAP_MOVE) {
            return SYS_E_INVALID; /* a loan would end with a cell that never had the claim */
        }
    }
    int64_t r = check_handles(c, at, n, NULL, sent, caps);
    if (r < 0) {
        return r;
    }
    for (uint64_t i = 0; i < n; i++) { /* Bound: 2 */
        if (object_at(caps[i].object)->kind != SYS_OBJ_CHANNEL) {
            return SYS_E_INVALID;
        }
    }
    if (n == 2 && caps[0].object == caps[1].object) {
        return SYS_E_INVALID;
    }
    return (int64_t)n;
}

/* Validate the prepared or boot entry, bindings, name and presence of an argument.
 * op_cell_spawn checks the actual value for children and roots alike. */
static int64_t child_read(
    struct cell*                 c,
    const struct sys_cell_spawn* a,
    char*                        word,
    struct cell_spawn*           d,
    struct program_binary*       selected) {
    if (a->flags || a->size || a->assets || a->sync.handle || a->heap || a->store
        || a->spawn_root[0] || a->spawn_root[1] || a->slot != SYS_CELL_ANY || a->ram_share)
    {
        return SYS_E_RIGHTS;
    }
    const struct program_binary* p;
    uint32_t                     entry = 0;
    if (a->binary || c->program) {
        int64_t found = program_lookup(c, a, selected);
        if (found < 0)
            return found;
        entry = (uint32_t)found + 1;
        p = selected;
    } else {
        if (!bedrock_init_cell)
            return SYS_E_INVALID;
        p = program_find(a->key.code);
        if (!p)
            return SYS_E_NO_PROGRAM;
    }
    if (memcmp(p->interface.key.boot, a->key.boot, sizeof a->key.boot))
        return SYS_E_INVALID;
    if (p->asset_table && !p->assets)
        return p->asset_error ? p->asset_error : SYS_E_RIGHTS;
    struct sys_namespace_access access;
    const char*                 names = NULL;
    if (!cell_namespace_access(object_at(p->object)->host, p->size, 0, &access, &names))
        return SYS_E_INVALID;
    bool named = p->interface.named || access.reads;
    d->word = named ? p->interface.word : NULL;
    if (a->name[0] != 0) {
        memcpy(word, a->name, SYS_SPAWN_WORD_MAX);
        if (!named || word_check(word) < 0)
            return SYS_E_INVALID;
        d->word = word;
    }
    if (d->word && !d->word[0])
        return SYS_E_INVALID;
    int64_t r = program_bindings(c, a->names, a->names_count, &access, names, d->word);
    if (r < 0)
        return r;
    d->binding = CELL_NO_OBJECT;
    if (a->names_count && (r = spawn_binding(c, named, &d->binding)) < 0)
        return r;
    if (a->boot.handle || a->boot.rights || a->boot.disposition || a->sync.rights
        || a->sync.disposition || !!a->payload != !!p->interface.direction)
        return SYS_E_INVALID;
    d->entry = (struct cell_entry){
        .bindings = access.reads & ~1u,
        .one_writer = !!(access.writes & 1u),
        .program = p,
        .selected = entry
    };
    return 0;
}

/* Only the private request copy receives the selected size. A Program
 * supplies all executable inputs. The caller supplies the argument type. */
static int64_t root_binary(
    struct cell* c, struct sys_cell_spawn* a, struct cell_spawn* d, struct program_binary* p) {
    static const struct sys_program_key no_key;
    struct cap*                         k = cap_lookup(&c->caps, a->binary, 0);
    if (!k)
        return SYS_E_INVALID;
    const struct object* o = object_at(k->object);
    if (o->kind == SYS_OBJ_MEMORY) {
        if (memcmp(&a->key, &no_key, sizeof no_key))
            return SYS_E_INVALID;
        if (!(k->rights & SYS_RIGHT_READ))
            return SYS_E_RIGHTS;
        if (!a->size || a->size > o->size)
            return SYS_E_INVALID;
        d->binary = k->object;
        if (c == bedrock_init_cell) {
            int64_t choice = bedrock_boot_program(d->binary, a->size);
            if (choice < 0)
                return SYS_E_INVALID;
            d->entry.selected = (uint32_t)choice;
        }
        return 0;
    }
    if (o->kind != SYS_OBJ_PROGRAM || a->size || a->assets || a->boot.handle)
        return SYS_E_INVALID;
    int64_t found = program_lookup(c, a, p);
    if (found < 0)
        return found;
    if (memcmp(a->key.boot, p->interface.key.boot, 32) || !!a->payload != !!p->interface.direction)
        return SYS_E_INVALID;
    d->entry.program = p;
    d->entry.selected = (uint32_t)found + 1;
    d->entry.assets = p->assets;
    d->binary = p->object;
    a->size = p->size;
    return 0;
}

/* A root's arguments (the fields marked R) into d: the Instance with
 * WRITE, then every input resolved in the caller's table before the
 * private binary check and any move. How many endpoints leave the caller's
 * table, 0 to 2, or the error. A child's field set is SYS_E_INVALID. */
static int64_t root_read(
    struct cell*           c,
    struct sys_cell_spawn* a,
    struct cap**           sent,
    struct msg_cap*        caps,
    struct cell_spawn*     d,
    struct program_binary* selected) {
    struct cap* instance = cap_lookup(&c->caps, a->instance, SYS_OBJ_INSTANCE);
    if (instance == NULL)
        return SYS_E_INVALID;
    if ((instance->rights & SYS_RIGHT_WRITE) == 0)
        return SYS_E_RIGHTS;
    uint64_t flags =
        SYS_CELL_CLIENT | SYS_CELL_REPLICATOR | SYS_CELL_DISCARD | SYS_CELL_CHECK | SYS_CELL_GROUP;
    if (a->names || a->names_count || a->name[0] == 0 || (a->flags & ~flags) != 0
        || (a->slot != SYS_CELL_ANY && a->slot >= SYS_CELL_INDEX_LIMIT)
        || a->ram_share % SYS_BLOCK_SIZE != 0 || a->ram_share > SYS_CELL_RAM_SIZE)
    {
        return SYS_E_INVALID;
    }
    int64_t r = root_binary(c, a, d, selected);
    if (r < 0)
        return r;
    int64_t n = spawn_endpoints(c, a, sent, caps);
    if (n < 0)
        return n;
    d->boot = a->boot.handle != 0 ? &caps[0] : NULL;
    d->sync = a->sync.handle != 0 ? &caps[n - 1] : NULL;
    d->heap = cap_lookup(&c->caps, a->heap, SYS_OBJ_SPACE);
    d->store = cap_lookup(&c->caps, a->store, SYS_OBJ_SPACE);
    if (!d->heap || !d->store || d->heap->object == d->store->object)
        return SYS_E_INVALID;
    uint32_t need = SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DELEGATE;
    if ((d->heap->rights & d->store->rights & need) != need
        || ((d->heap->rights | d->store->rights) & SYS_RIGHT_SNAPSHOT))
        return SYS_E_RIGHTS;
    if (a->assets) {
        int64_t asset = asset_object(c, a->assets);
        if (asset < 0)
            return asset;
        d->entry.assets = (uint32_t)asset;
    }
    d->root = a;
    return n;
}

/* The artifact is exactly the preimage of SYS_BINARY_RUNTIME. Check
 * the immutable bytes before CHECK can authorize retiring a live label.
 * Export addresses are little-endian and unaligned in this format. */
int64_t cell_runtime_read(struct cell* c, uint64_t handle, uint64_t size, struct vm_runtime* out) {
    struct cap* cap = cap_lookup(&c->caps, handle, SYS_OBJ_MEMORY);
    if (!cap || size <= SYS_RUNTIME_HEADER || size > SYS_RUNTIME_MAX)
        return SYS_E_INVALID;
    const struct object* o = object_at(cap->object);
    if (!(cap->rights & SYS_RIGHT_READ) || o->writers)
        return SYS_E_RIGHTS;
    /* A complete Arm instruction at each export. Trailing read-only
     * data may end on any byte (cell/runtime/runtime.ld.S). */
    if (size > o->size || size < SYS_RUNTIME_HEADER + 4)
        return SYS_E_INVALID;
    static const char names[3][7] = { "memcmp", "memcpy", "memset" };
    uint64_t          addresses[3];
    _Static_assert(
        sizeof SYS_RUNTIME_TAG + sizeof out->isa + sizeof names + sizeof addresses
            == SYS_RUNTIME_HEADER,
        "runtime header layout");
    const uint8_t* p = o->host;
    if (memcmp(p, SYS_RUNTIME_TAG, sizeof SYS_RUNTIME_TAG))
        return SYS_E_INVALID;
    p += sizeof SYS_RUNTIME_TAG;
    memcpy(&out->isa, p, sizeof out->isa);
    p += sizeof out->isa;
    if (out->isa & ~host_isa)
        return SYS_E_INVALID;
    out->size = (uint32_t)(size - SYS_RUNTIME_HEADER);
    for (uint32_t i = 0; i < 3; i++) {
        if (memcmp(p, names[i], sizeof names[i]))
            return SYS_E_INVALID;
        p += sizeof names[i];
        memcpy(&addresses[i], p, sizeof addresses[i]);
        p += sizeof addresses[i];
        if (addresses[i] % 4 || addresses[i] - SYS_RUNTIME_IPA > out->size - 4)
            return SYS_E_INVALID;
        for (uint32_t j = 0; j < i; j++)
            if (addresses[j] == addresses[i])
                return SYS_E_INVALID;
    }
    out->code = p;
    sha256(o->host, size, out->id);
    if (!memcmp(out->id, vm_runtime_id, sizeof out->id))
        return SYS_E_INVALID; /* The embedded page always has a single backing. */
    return vm_runtime_room(out->id) ? 0 : SYS_E_FULL;
}

/* An Image checked its artifact against the digest and ISA its binary
 * names, and holds both frozen objects through this admission. */
static const struct vm_runtime* program_runtime(
    const struct program_binary* p, struct vm_runtime* out) {
    if (!p->runtime)
        return NULL;
    const uint8_t* image = object_at(p->object)->host;
    memcpy(out->id, image + SYS_BINARY_RUNTIME, sizeof out->id);
    memcpy(&out->isa, image + SYS_BINARY_ISA, sizeof out->isa);
    out->code = object_at(p->runtime - 1)->host + SYS_RUNTIME_HEADER;
    out->size = p->runtime_size - SYS_RUNTIME_HEADER;
    return out;
}

/* SYS_CELL_CHECK: what a root's spawn would be refused for before a slot
 * is chosen, of its image, its blobs and its share of RAM, the one it
 * names or its spawner's own limit (bedrock/main.c, root_admit). */
static int64_t root_check(struct cell* c, const struct cell_spawn* d) {
    const struct sys_cell_spawn* a = d->root;
    uint32_t                     blocks = cell_root_blocks(d, NULL);
    if (!blocks || !image_assets_fit(object_at(d->binary)->host, a->size, d->entry.assets))
        return SYS_E_INVALID;
    uint32_t limit =
        a->ram_share ? (uint32_t)(a->ram_share / SYS_BLOCK_SIZE) : cell_ram_limit(cell_share(c));
    uint64_t bytes;
    return cell_ram_start_room(blocks, NULL, NULL, limit, bedrock_root_charge(d), &bytes);
}

/* One Channel value. Validate all moves before any of them takes effect.
 * A composite's internal layout belongs to its receiving program. */
static int64_t spawn_argument(
    struct cell*                 c,
    const struct sys_cell_spawn* a,
    struct cell_spawn*           d,
    struct cap**                 sent,
    struct msg_cap*              caps) {
    if (a->bytes > SYS_MSG_MAX || !cell_in_ram(c, a->payload, a->bytes ? a->bytes : 1))
        return SYS_E_INVALID;
    int64_t n = read_handles(c, a->caps, a->ncaps, NULL, sent, caps);
    if (n < 0)
        return n;
    for (int64_t i = 0; i < n; i++) {
        /* The exact Program is borrowed, even on success. A distinct
         * handle to the same entry may travel as part of the argument. */
        if (a->binary && sent[i] == cap_lookup(&c->caps, a->binary, SYS_OBJ_PROGRAM))
            return SYS_E_INVALID;
        /* A root has its own share. Never transfer a Space charge across shares
         * or consume a handle also used by the admission itself. */
        if (caps[i].claim.handle || (d->sync && caps[i].object == d->sync->object)
            || (a->instance
                && (object_at(caps[i].object)->kind == SYS_OBJ_SPACE || caps[i].object == d->binary
                    || (d->entry.assets && caps[i].object == d->entry.assets - 1)
                    || sent[i] == cap_lookup(&c->caps, a->instance, SYS_OBJ_INSTANCE))))
            return SYS_E_INVALID;
    }
    uint32_t dir = d->entry.program ? d->entry.program->interface.direction : SYS_PROGRAM_VALUE;
    if (dir != SYS_PROGRAM_VALUE) {
        if (a->bytes != 8 || n != 1 || object_at(caps[0].object)->kind != SYS_OBJ_CHANNEL)
            return SYS_E_INVALID;
        /* A raw Mailbox names a port. A typed end names exactly one direction. */
        uint32_t ends = caps[0].rights & (SYS_RIGHT_SEND | SYS_RIGHT_RECV);
        if (!ends || (ends & dir) != ends)
            return SYS_E_INVALID;
    }
    d->payload = cell_ram_at(c, a->payload);
    d->size = a->bytes;
    d->caps = caps;
    d->ncaps = (uint32_t)n;
    return n;
}

/* CELL_SPAWN (cell/sys.h; docs/m6.md 5, docs/mailbox.md 6): a cell of
 * another program, a child under the caller or, with the Instance and
 * WRITE, a root under the instance. Check the size before reading the
 * caller's struct, and resolve every input in its table before the
 * private binary check and any move (bedrock_cell_spawn). Then the Cell handle,
 * before a transfer can deliver into the caller, the endpoints out of its
 * table, and the two out fields, in the range checked writable above. */
static int64_t op_cell_spawn(struct cell* c, const struct sys_slot* s, uint64_t* retry) {
    if (s->b != sizeof(struct sys_cell_spawn) || !!s->c != !!s->d || s->e || s->f) {
        return SYS_E_INVALID;
    }
    if (!cell_ram_writable(c, s->a, sizeof(struct sys_cell_spawn))) {
        return SYS_E_BOUNDS;
    }
    struct sys_cell_spawn a;
    memcpy(&a, cell_ram_at(c, s->a), sizeof a); /* a copy: the cell's memory is untrusted */
    uint64_t length = 0;
    while (length < sizeof a.name && a.name[length] != 0) { /* Bound: the name */
        length++;
    }
    if (a.index != 0 || a.incarnation != 0 || length == sizeof a.name) {
        return SYS_E_INVALID; /* an out field set, or a name with no NUL within the limit */
    }
    char              word[SYS_SPAWN_WORD_MAX];
    struct cap*       sent[SYS_MSG_CAPS + 1]; /* the argument plus a root's sync endpoint */
    struct msg_cap    caps[SYS_MSG_CAPS + 1];
    struct cell_spawn d;
    memset(&d, 0, sizeof d);
    struct program_binary selected;
    int64_t               n = a.instance == 0 ? child_read(c, &a, word, &d, &selected)
                                              : root_read(c, &a, sent, caps, &d, &selected);
    if (n < 0) {
        return n;
    }
    if (a.payload) {
        if (d.boot)
            return SYS_E_INVALID;
        int64_t count = spawn_argument(c, &a, &d, sent + n, caps + n);
        if (count < 0)
            return count;
        n += count;
    } else if (a.bytes || a.caps || a.ncaps)
        return SYS_E_INVALID;
    struct vm_runtime runtime = { 0 };
    if (s->c) {
        if (c != bedrock_init_cell || !a.instance)
            return SYS_E_RIGHTS;
        if (d.entry.selected)
            return SYS_E_INVALID;
        int64_t r = cell_runtime_read(c, s->c, s->d, &runtime);
        if (r < 0)
            return r;
        d.entry.runtime = &runtime;
    } else if (d.entry.program) {
        d.entry.runtime = program_runtime(d.entry.program, &runtime);
        /* Before init retires the cell that this one replaces. */
        if (d.entry.runtime && !vm_runtime_room(runtime.id))
            return SYS_E_FULL;
    }
    if (a.flags & SYS_CELL_CHECK) {
        return root_check(c, &d);
    }
    int64_t r = cell_cap_reserve(c, 1); /* for the Cell handle */
    if (r < 0) {
        return r;
    }
    d.retry = retry;
    uint32_t cost = d.root ? 0 : attachments_cost(sent, caps, d.ncaps);
    share_pay(cell_share(c), cost);
    int64_t object = bedrock_cell_spawn(c, &d);
    if (object < 0) {
        share_repay(cell_share(c), cost);
        return object;
    }
    /* index, then incarnation: the new cell's, from its Cell object. */
    uint64_t out[2] = {
        object_at((uint32_t)object)->cell, object_at((uint32_t)object)->incarnation
    };
    int64_t handle = spawn_handle(c, (uint32_t)object);
    for (int64_t i = 0; i < n; i++) { /* Bound: SYS_MSG_CAPS + 1 */
        attachment_sent(c, sent[i], &caps[i]);
    }
    _Static_assert(
        offsetof(struct sys_cell_spawn, incarnation)
            == offsetof(struct sys_cell_spawn, index) + sizeof(uint64_t),
        "CELL_SPAWN's two out fields are adjacent, index first");
    memcpy(cell_ram_at(c, s->a + offsetof(struct sys_cell_spawn, index)), out, sizeof out);
    mailbox_discard();
    cells_changed(bedrock_cell(out[0])->client);
    return handle;
}

/* Whether the cell in slot index is of incarnation, 0 being any: what the
 * Instance's holder names a cell by, from the inspector's record, so that a
 * stop or a pause asked from a record never reaches a cell that started in
 * the slot after it (cell/sys.h, CELL_STOP). The slot's count is whole and
 * from 1 once a cell ran there; a slot no cell ran in is no running cell,
 * whatever is asked. */
static bool cell_is(uint64_t index, uint64_t incarnation) {
    if (index >= bedrock_cell_count) {
        return false;
    }
    return incarnation == 0 || bedrock_cell(index)->incarnation == incarnation;
}

/* CELL_STOP (docs/m6.md 5): by the Instance's holder of WRITE, of the cell
 * in slot b if it is of incarnation c, or of any with c = 0. */
static int64_t op_cell_stop(struct cell* c, const struct sys_slot* s) {
    if ((s->d | s->e | s->f) != 0) {
        return SYS_E_INVALID;
    }
    struct cap* instance = cap_lookup(&c->caps, s->a, SYS_OBJ_INSTANCE);
    if (instance == NULL) {
        return SYS_E_INVALID;
    }
    if ((instance->rights & SYS_RIGHT_WRITE) == 0) {
        return SYS_E_RIGHTS;
    }
    if (!cell_is(s->b, s->c)) {
        return SYS_E_INVALID; /* no such slot, or the cell named ended: the slot's is another */
    }
    return bedrock_cell_stop(s->b);
}

/* k paused or resumed (cell/sys.h, "Pausing a cell"), by another cell
 * that may end it. Paused, a runnable cell is kicked as a stop kicks it
 * (bedrock_cell_stop): out of vm_run on whichever thread serves it, its
 * own or a borrower's, which gives it back (lend_turn), and its own
 * thread parks it (cell_step); a waiting one stays in WAIT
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
        print_u64(BEDROCK_STDERR, k->borrower != NULL ? k->borrower->index : k->lent->index);
        print_str(BEDROCK_STDERR, k->borrower != NULL ? "'s thread\n" : "\n");
    } else {
        say(k, k->state == CELL_RUNNABLE ? "paused while running\n" : "paused in WAIT\n");
    }
    if (pause) {
        if (k->state == CELL_RUNNABLE) {
            cell_kick(k);
        }
        if (k->pause_parked) {
            bedrock_die("bug: a cell parked for a pause it was not under");
        }
        return 0;
    }
    if (k->pause_parked) {
        bedrock_cell_park(k, false); /* runnable from here, for the deadlock rule */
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
        cell_wake_if_waiting(k);
        if (k->state == CELL_WAITING && k->wait_until != 0) {
            /* Its thread sleeps, or runs the cell it lent itself to, with no
             * deadline while the cell is paused (cell_wake_by, cell_run):
             * until this one from here, or it finds it reached. Out of that
             * task for it, which recalls nothing: the lend ends at the
             * deadline (lend_turn). */
            if (k->lent != NULL) {
                (void)lend_kick(k);
            } else {
                cell_wake(k);
            }
        }
    }
    if (k->paused || k->pause_parked) {
        bedrock_die("bug: a resumed cell still paused");
    }
    return 0;
}

/* CELL_PAUSE: by the holder of the cell's Cell capability, or the Instance's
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
    if (o->kind == SYS_OBJ_INSTANCE) {
        if ((h->rights & SYS_RIGHT_WRITE) == 0) {
            return SYS_E_RIGHTS;
        }
        if (!cell_is(s->b, s->d) || bedrock_cell(s->b) == bedrock_init_cell) {
            return SYS_E_INVALID; /* the cell named ended: the slot's is another (CELL_STOP) */
        }
        k = bedrock_cell(s->b);
    } else if (o->kind == SYS_OBJ_CELL) {
        if ((h->rights & SYS_RIGHT_WRITE) == 0) {
            return SYS_E_RIGHTS;
        }
        if ((s->b | s->d) != 0 || bedrock_cell(o->cell)->incarnation != o->incarnation) {
            return SYS_E_INVALID; /* the capability of a cell that ended is inert */
        }
        k = bedrock_cell(o->cell);
    } else {
        return SYS_E_INVALID;
    }
    if (k == c) {
        return SYS_E_INVALID;
    }
    int64_t result = cell_pause(k, s->c == SYS_PAUSE);
    if (result == 0)
        cells_changed(k->client);
    return result;
}

/* The header and the most recent of a log's chunks, oldest first. */
static int64_t log_copy(
    struct sys_log_header h, const struct sys_log_chunk* log, uint8_t* dst, uint64_t size) {
    uint64_t count = h.past < SYS_LOG_CHUNKS ? h.past : SYS_LOG_CHUNKS;
    uint64_t bytes = sizeof h + count * sizeof *log;
    if (size < bytes)
        return SYS_E_FULL;
    memcpy(dst, &h, sizeof h);
    for (uint64_t i = 0; i < count; i++) {
        const struct sys_log_chunk* chunk = &log[(h.past - count + i) % SYS_LOG_CHUNKS];
        memcpy(dst + sizeof h + i * sizeof *chunk, chunk, sizeof *chunk);
    }
    return (int64_t)bytes;
}

/* Snapshot the most recent console output while holding the same lock as
 * WRITE, from the cell's slot or, once another has that, from kept_logs. */
static int64_t inspect_log(uint64_t index, uint64_t incarnation, uint8_t* dst, uint64_t size) {
    if (index >= bedrock_cell_count || incarnation == 0)
        return SYS_E_INVALID;
    struct cell* c = bedrock_cell(index);
    if (c->incarnation == incarnation) {
        bool    ended = c->state == CELL_DONE || c->state == CELL_FREE;
        int64_t n = log_copy(
            (struct sys_log_header){ c->log_past, ended ? c->exit_code : SYS_LOG_LIVE },
            c->log,
            dst,
            size);
        c->log_read |= ended && n >= 0;
        return n;
    }
    for (uint32_t i = 0; i < LOGS_KEPT; i++) { /* Bound: the table */
        struct kept_log* k = &kept_logs[i];
        if (k->incarnation == incarnation && k->index == index) {
            int64_t n = log_copy(
                (struct sys_log_header){ k->past, k->exit_code }, k->log, dst, size);
            k->unread &= n < 0;
            return n;
        }
    }
    return SYS_E_INVALID;
}

/* INSTANCE_INSPECT (docs/m6.md 6): the records of what d names, into the cell's
 * buffer at b, by the Instance's holder of READ. */
static int64_t op_instance_inspect(struct cell* c, const struct sys_slot* s) {
    bool arm = s->d == SYS_INSPECT_SPACES && s->f == SYS_INSPECT_ARM_SPACES && !s->e
            && c == bedrock_replicator_cell;
    bool cells = s->d == SYS_INSPECT_CELLS && !s->e
              && (s->f == SYS_INSPECT_ARM_CELLS || s->f == SYS_INSPECT_ARM_CLIENTS);
    bool disk = s->d == SYS_INSPECT_ADMISSION && c == bedrock_replicator_cell;
    if (s->f && !arm && !cells && !disk && s->d != SYS_INSPECT_CAPS && s->d != SYS_INSPECT_LOG)
        return SYS_E_INVALID;
    struct cap* k = cap_lookup(&c->caps, s->a, SYS_OBJ_INSTANCE);
    if (k == NULL) {
        return SYS_E_INVALID;
    }
    if ((k->rights & SYS_RIGHT_READ) == 0) {
        return SYS_E_RIGHTS;
    }
    if (s->c == 0 || !cell_ram_writable(c, s->b, s->c)) {
        return SYS_E_BOUNDS;
    }
    if (disk)
        return store_arm_disk((uint64_t[2]){ s->e, s->f });
    uint8_t* dst = cell_ram_at(c, s->b);
    switch (s->d) {
        case SYS_INSPECT_LOG:   return inspect_log(s->e, s->f, dst, s->c);
        case SYS_INSPECT_CELLS: {
            int64_t n = inspect_cells(s->e, dst, s->c);
            if (n >= 0 && cells && c->cells != CELLS_PENDING) {
                if (c->cells == CELLS_IDLE) {
                    c->inspect_next = inspectors;
                    inspectors = c;
                }
                c->cells = s->f == SYS_INSPECT_ARM_CELLS ? CELLS_ALL : CELLS_CLIENTS;
            }
            return n;
        }
        case SYS_INSPECT_CAPS:   return inspect_caps(s->e, s->f, dst, s->c);
        case SYS_INSPECT_SPACES: {
            int64_t n = inspect_spaces(s->e, dst, s->c, c == bedrock_replicator_cell);
            if (n >= 0 && arm && c->spaces == SPACES_IDLE)
                c->spaces = SPACES_ARMED;
            return n;
        }
        case SYS_INSPECT_DISPLAY: return inspect_display(s->e, dst, s->c);
        default:                  return SYS_E_INVALID;
    }
}

/* INSTANCE_HALT (docs/m6.md 2): the run ends now, as when every cell has exited,
 * by the Instance's holder of WRITE; with SYS_HALT_RESTART, Bedrock restarts and
 * boots the boot space (bedrock/boot.h). Does not return. */
static int64_t op_instance_halt(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0 || (s->b & ~(uint64_t)SYS_HALT_RESTART) != 0) {
        return SYS_E_INVALID;
    }
    struct cap* k = cap_lookup(&c->caps, s->a, SYS_OBJ_INSTANCE);
    if (k == NULL) {
        return SYS_E_INVALID;
    }
    if ((k->rights & SYS_RIGHT_WRITE) == 0) {
        return SYS_E_RIGHTS;
    }
    cell_out_flush_now(c);
    say(c, s->b != 0 ? "halt, restart\n" : "halt\n");
    bedrock_halt(s->b != 0);
}

/* ---- A large mapping's end, ahead of its op ------------------------------
 * A large revoke walks the task's page tables. CAP_DROP, MSG_SEND and
 * CELL_FORK revoke the named grants outside the lock before moving capabilities.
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
            const uint32_t flags = SYS_MSG_NOW | SYS_MSG_ROOM;
            if (ep == NULL || (ep->rights & SYS_RIGHT_SEND) == 0 || s->f != 0
                || ((s->flags & ~flags) != 0 && s->flags != (SYS_MSG_OFFER | SYS_MSG_ROOM)))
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
        bedrock_die("bug: a mapping's end ahead of its op in a cell with no task, or a busy one");
    }
    cell_handoff_off(); /* the doorbell is not served in one hold of the lock */
    space_vm_busy(c, true);
    for (uint32_t i = 0; i < a->count; i++) { /* Bound: SYS_MSG_CAPS */
        struct cap* k = a->cap[i];
        uint64_t    addr = k->mapped_ipa;
        uint64_t    size = memory_map_size(object_at(k->object));
        bedrock_unlock();
        int64_t r = task_unmap(c->vm.pidfd, addr, size);
        bedrock_lock();
        if (r < 0) {
            cell_dead(c, "could not revoke a Memory object");
        }
        /* A slot in use changes only by the cell's own ops and its end,
         * and the cell is in this doorbell. Another cell's send may put
         * capabilities into free slots meanwhile and grow the table by a
         * step, which moves no slot (bedrock/cap.h, struct cap_table). */
        if (k->generation != a->generation[i] || k->mapped_ipa != addr || k->unmapped) {
            bedrock_die("bug: a capability changed while its mapping ended");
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
        const struct object* o = object_at(k->object);
        if (window_grant(c, k, k->mapped_ipa, memory_map_size(o), o->host) < 0) {
            cell_dead(c, "could not restore a Memory object grant");
            continue; /* still revoked until the stopping cell releases the slot */
        }
        k->unmapped = 0;
    }
}

/* CAP_DROP, MSG_SEND and CELL_FORK, each between the two, for a cell that
 * has such a mapping (dispatch): most have none, and their ops are
 * served as they always were, with no handle looked up twice. */
static int64_t op_leaving(struct cell* c, const struct sys_slot* s, uint64_t* retry) {
    struct ahead a;
    mappings_ahead(c, s, &a);
    if (c->stopping) {
        return SYS_E_FULL;
    }
    int64_t r;
    switch (s->op) {
        case SYS_OP_MSG_SEND:  r = op_msg_send(c, s); break;
        case SYS_OP_CELL_FORK: r = op_cell_fork(c, s, retry); break;
        case SYS_OP_CAP_DROP:  r = op_cap_drop(c, s); break;
        default:               bedrock_die("bug: an op that takes no capability out of a table");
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
    if (!cell_ram_writable(c, s->a, s->b)) {
        return SYS_E_BOUNDS;
    }
    int64_t got = host_random(cell_ram_at(c, s->a), s->b);
    return got == (int64_t)s->b ? 0 : SYS_E_IO;
}

/* Retry the entire slot after any unlock. Keep physical refusals
 * distinct until the cell's choice of error at the boundary. */
static int64_t disk_admission(struct cell* c, const struct sys_slot* s) {
    struct store_pressure pressure = { 0 };
    for (;;) {
        int64_t r;
        switch (s->op) {
            case SYS_OP_SPACE_CREATE:  r = space_op_create(c, s); break;
            case SYS_OP_SPACE_GROW:    r = space_op_grow(c, s); break;
            case SYS_OP_SPACE_DISCARD: r = space_op_discard(c, s); break;
            default:                   bedrock_die("bug: unexpected disk admission op");
        }
        if (r != SYS_E_DISK_FULL)
            return r;
        if (!store_recover(&pressure))
            return s->flags & SYS_REPORT_DISK_FULL ? SYS_E_DISK_FULL : SYS_E_FULL;
        if (c->stopping)
            return SYS_E_INVALID;
    }
}

/* Unwind the whole op before reclaiming: attachment charges repaid,
 * grants restored, no slot selected. Recheck rights and shares after
 * the break. A second shortage is a real refusal. */
static int64_t memory_admission(struct cell* c, const struct sys_slot* s) {
    uint64_t retry = 0;
    uint64_t incarnation = c->incarnation;
    for (unsigned attempt = 0; attempt < 2; attempt++) {
        int64_t r;
        switch (s->op) {
            case SYS_OP_MEM_CREATE: r = op_mem_create(c, s, &retry); break;
            case SYS_OP_CELL_SPAWN: r = op_cell_spawn(c, s, &retry); break;
            case SYS_OP_CELL_FORK:
                r = maps_large(c) ? op_leaving(c, s, &retry) : op_cell_fork(c, s, &retry);
                break;
            default: bedrock_die("bug: unexpected memory admission op");
        }
        if (r != SYS_E_FULL || !retry || attempt || c->stopping)
            return r;
        room_recover(c, retry);
        if (c->incarnation != incarnation || c->stopping)
            return SYS_E_INVALID;
    }
    bedrock_die("bug: repeated memory admission");
}

static int64_t dispatch(struct cell* c, const struct sys_slot* s) {
    if (s->flags != 0 && s->op != SYS_OP_SPACE_PREPARE && s->op != SYS_OP_SPACE_CREATE
        && s->op != SYS_OP_SPACE_GROW && s->op != SYS_OP_COMMIT && s->op != SYS_OP_MSG_SEND
        && s->op != SYS_OP_MSG_RECV && s->op != SYS_OP_CELL_FORK) { /* those check their own */
        return SYS_E_INVALID;
    }
    switch (s->op) {
        case SYS_OP_NOP:
            if ((s->a | s->b | s->c | s->d | s->e | s->f) != 0) {
                return SYS_E_INVALID;
            }
            return 0;
        case SYS_OP_WRITE:
            if ((s->c | s->d | s->e | s->f) != 0 || s->b > SYS_WRITE_MAX) {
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
            return (int64_t)bedrock_now_ns();
        case SYS_OP_TIME:
            if ((s->b | s->c | s->d | s->e | s->f) != 0) {
                return SYS_E_INVALID;
            }
            if (s->a != 0) {
                if (!cell_ram_writable(c, s->a, sizeof(struct sys_zone))) {
                    return SYS_E_BOUNDS;
                }
                struct sys_zone zone;
                time_zone(&zone);
                memcpy(cell_ram_at(c, s->a), &zone, sizeof zone);
            }
            return (int64_t)bedrock_wall_ns();
        case SYS_OP_PANIC:
            if ((s->b | s->c | s->d | s->e | s->f) != 0) {
                cell_dead(c, "PANIC with nonzero unused arguments");
                return SYS_E_INVALID;
            }
            return op_panic(c, s);
        case SYS_OP_MEM_CREATE:
        case SYS_OP_CELL_FORK:
        case SYS_OP_CELL_SPAWN:     return memory_admission(c, s);
        case SYS_OP_MEM_COPY:       return op_mem_copy(c, s);
        case SYS_OP_MEM_MAP:        return op_mem_map(c, s);
        case SYS_OP_CLIPBOARD_OPEN: return clipboard_open(c, s);
        case SYS_OP_CHANNEL_CREATE: return op_channel_create(c, s);
        case SYS_OP_MSG_SEND:     return maps_large(c) ? op_leaving(c, s, NULL) : op_msg_send(c, s);
        case SYS_OP_MSG_RECV:     return op_msg_recv(c, s);
        case SYS_OP_MSG_WITHDRAW: return op_msg_withdraw(c, s);
        case SYS_OP_CAP_CLONE:    return op_cap_clone(c, s);
        case SYS_OP_CELL_READY:   return op_cell_ready(c, s);
        case SYS_OP_CELL_TAKE:    return op_cell_take(c, s);
        case SYS_OP_CAP_DROP:     return maps_large(c) ? op_leaving(c, s, NULL) : op_cap_drop(c, s);
        case SYS_OP_SPACE_CREATE:
        case SYS_OP_SPACE_GROW:
        case SYS_OP_SPACE_DISCARD:    return disk_admission(c, s);
        case SYS_OP_COMMIT:           return space_op_commit(c, s);
        case SYS_OP_SPACE_OPEN:       return space_op_open(c, s);
        case SYS_OP_STACK_MAP:
        case SYS_OP_STACK_UNMAP:      return stack_mapping(c, s);
        case SYS_OP_SPACE_UNMAP:      return space_unmap_handle(c, s);
        case SYS_OP_SPACE_MAP:        return space_op_map(c, s);
        case SYS_OP_SPACE_PREPARE:    return space_op_prepare(c, s);
        case SYS_OP_DISPLAY_INFO:     return op_display_info(c, s);
        case SYS_OP_DISPLAY_MAP:      return op_display_map(c, s);
        case SYS_OP_DISPLAY_PRESENT:  return op_display_present(c, s);
        case SYS_OP_INSTANCE_HALT:    return op_instance_halt(c, s);
        case SYS_OP_INPUT_CARET:      return op_input_caret(c, s);
        case SYS_OP_INPUT_WRITE:      return op_input_write(c, s);
        case SYS_OP_PROGRAM_RESOLVE:  return op_program_resolve(c, s);
        case SYS_OP_PROGRAM_IMAGE:
        case SYS_OP_PROGRAM_SELECT:   return op_program_prepare(c, s);
        case SYS_OP_PROGRAM_ASSETS:   return op_program_assets(c, s);
        case SYS_OP_ASSETS_BIND:      return op_assets_bind(c, s);
        case SYS_OP_ASSET_OPEN:       return op_asset_open(c, s);
        case SYS_OP_CELL_STOP:        return op_cell_stop(c, s);
        case SYS_OP_CELL_PAUSE:       return op_cell_pause(c, s);
        case SYS_OP_INSTANCE_INSPECT: return op_instance_inspect(c, s);
        default:                      return SYS_E_UNSUPPORTED;
    }
}

static uint32_t ring_next(uint32_t pos) {
    return (pos + 1 == SYS_RING_SLOT_COUNT) ? 0 : pos + 1;
}

static void serve_range(struct cell* c, uint32_t n) {
    volatile struct sys_ring* ring = c->ring;
    uint32_t                  pos = c->ring_tail;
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
        /* Console output, executable verification and memory reclamation
         * can keep a lender past its deadline. Leave the slot and the
         * rest to the owner. Its next step continues the same
         * count even if a preceding op wrote into the ring header. */
        if (c->borrower != NULL
            && (s.op == SYS_OP_WRITE || s.op == SYS_OP_EXIT || s.op == SYS_OP_PANIC
                || s.op == SYS_OP_INSTANCE_HALT || s.op == SYS_OP_PROGRAM_IMAGE
                || s.op == SYS_OP_MEM_CREATE || s.op == SYS_OP_CELL_FORK
                || s.op == SYS_OP_CELL_SPAWN))
        {
            c->owner_slots = n - i;
            lend_end(c->borrower);
            break;
        }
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
                c->send_immediate = slot->result == 0;
            }
        }
        host_check_grants();
        pos = ring_next(pos);
        if (c->state == CELL_DONE) {
            break;
        }
    }
    c->ring_tail = pos;
    ring->tail = pos;
    __asm__ volatile("dmb ish" ::: "memory"); /* results and tail before the task resumes */
}

/* Serves the pending slots in order and publishes the tail. The task is
 * stopped while this runs, so the ring cannot change under us; each slot is
 * still copied out before validation. Serving stops at a WAIT whose event
 * condition is unmet (the cell waits, tail at that slot) and after an EXIT
 * (the cell is done). Two callers: the doorbell message (cell_drain), which starts a
 * doorbell and clears what pull_refused, send_refused, send_immediate
 * say of the one before, and the thread that runs a cell
 * runnable again after its WAIT parked, which finishes the doorbell's
 * drain (cell_turn) and keeps them: a send before that WAIT and a
 * SYS_RECV_IF_SENT pull after it are the same doorbell's. (A WAIT parks
 * only with both refusals 0, so those two are 0 at a resume either way.) */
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
    mailbox_deliver(c); /* the cell may have released CQ entries since its last doorbell */
    uint32_t pos = c->ring_tail;
    uint32_t n = head >= pos ? head - pos : head + SYS_RING_SLOT_COUNT - pos;
    serve_range(c, n);
}

/* Look for a final WAIT, allowing the scheduler's CLOCK after it. That
 * reading runs only after the WAIT completes. This is a hint from an
 * untrusted ring. A wrong answer costs at most a wake put
 * off to the doorbell's end, or a hand-off not taken, and nothing else. */
static int ends_in_wait(const struct cell* c) {
    uint32_t head = c->ring->head;
    if (head >= SYS_RING_SLOT_COUNT || head == c->ring_tail) {
        return 0; /* serve_slots ends the cell for the first */
    }
    uint32_t                        pos = head == 0 ? SYS_RING_SLOT_COUNT - 1 : head - 1;
    volatile const struct sys_slot* last = &c->ring->slots[pos];
    if (last->op == SYS_OP_CLOCK && pos != c->ring_tail) {
        last = &c->ring->slots[pos == 0 ? SYS_RING_SLOT_COUNT - 1 : pos - 1];
    }
    return last->op == SYS_OP_WAIT && last->flags == 0;
}

/* A doorbell, or the rest of one that stopped at a WAIT: the slots served,
 * and then the hand-off ("The hand-off" above). The one cell the slots
 * made runnable, if they left c parked in WAIT, runs on this thread from
 * here: c lends, and the thread's loop turns on that cell's task
 * (cell_step, lend_turn). In every other case that cell's own thread is
 * woken, later than where it became runnable by the slots between that
 * one and the WAIT; it could not have run before now, since finishing its
 * own WAIT takes the lock this thread holds. A cell on a borrowed thread
 * lends nothing. */
static void serve(struct cell* c) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a drain without the lock");
    }
    if (handoff_from != NULL || handoff_to != NULL) {
        bedrock_die("bug: a drain inside a drain");
    }
    if (c->lent != NULL) {
        bedrock_die("bug: a drain for a cell whose thread is lent");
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
        bedrock_die("bug: a cell whose wake was put off is not asleep and runnable");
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
    if (bedrock_thread() != 1 + c->index) {
        bedrock_die("bug: a thread lent by another");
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
    c->pull_refused = 0; /* a new doorbell (serve_slots) */
    c->send_refused = 0;
    c->send_immediate = 0;
    serve(c);
}

/* ---- A cell's RAM, committed a unit at a time (cell/sys.h, SYS_CELL_RAM_SIZE) */

/* What a cell's RAM costs the machine, past the start's count of its first
 * SYS_RAM_START_LEAST blocks (bedrock/main.c, start_memory): every block it
 * holds after them, its start's and those of the units committed at a
 * first touch, is charged to its slot's share, cell_ram_limit blocks,
 * what its start gave (struct share, limit), with the steps of its cells' capability tables
 * (cell_cap_grow), and promised to the machine's room whole when committed, owed until the host
 * backs it (bedrock/room.h). A start the share or the room cannot hold is SYS_E_FULL to whoever
 * asked; a first touch is refused to the cell (ram_refuse). Its end gives them back. */

static struct {
    uint64_t starts; /* starts whose blocks would pass their slot's share or one up its chain */
    uint64_t share;  /* first touches past their slot's share, or a share it hangs from */
    uint64_t room;   /* first touches the machine had no room for */
    uint64_t host;   /* first touches whose mapping the host refused */
    uint64_t guard;  /* touches of the guard below a native stack */
    uint64_t stray;  /* first touches of a unit that is not the next */
    uint64_t code;   /* stores into a binary's shared pages */
} ram_refusals;

/* How far a cell's RAM went past its first GiB, the most of the run, for
 * its last lines: the units committed at first touches, their bytes, and
 * the extents of Bedrock's memory beyond the slot's own. */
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
/* bytes of c's RAM promised whole: owed by Bedrock until the host backs them
 * (bedrock/room.h), and c's part of that sum until its end (ram_release). */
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
 * cell that holds n bytes has less than 2n of Bedrock's addresses in extents. */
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

/* Bedrock's address of unit u of c's RAM, which is committed, or whose extent
 * ram_access has just mapped. */
static uint8_t* ram_unit_host(const struct cell* c, uint32_t u) {
    uint64_t off = sys_ram_unit_offset(u);
    uint32_t e = ram_extent_of(off);
    if (e == 0) {
        return c->ram + off;
    }
    if (e >= CELL_RAM_EXTENTS || c->ram_extent[e] == NULL) {
        bedrock_die("bug: a unit of a cell's RAM in an extent that is not mapped");
    }
    return c->ram_extent[e] + (off - ram_extent_base(e));
}

/* Once, at Bedrock's start: the unit table as Bedrock uses it (cell/sys.h,
 * SYS_RAM_UNITS), whose unit number indexes ram_whole. Every unit begins where the one before it
 * ended, at a multiple of its size, and is found again from its first byte and its last; the last
 * ends RAM; and each lies in one extent of Bedrock's memory, the extents being RAM, end to end. The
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
            bedrock_die("bug: the units of a cell's RAM are not its range, end to end");
        }
        end = off + size;
    }
    uint64_t extents = 0;
    for (uint32_t e = 0; e < CELL_RAM_EXTENTS; e++) {
        if (ram_extent_base(e) != extents || ram_extent_of(extents) != e) {
            bedrock_die("bug: the extents of a cell's RAM are not its range, end to end");
        }
        extents += ram_extent_size(e);
    }
    if (end != SYS_CELL_RAM_SIZE || extents != SYS_CELL_RAM_SIZE
        || sys_ram_unit_of(SYS_CELL_RAM_SIZE - 1) != SYS_RAM_UNITS - 1)
    {
        bedrock_die("bug: the units or the extents of a cell's RAM do not end where it does");
    }
}

uint32_t cell_ram_limit(const struct share* share) {
    return share->limit;
}

static bool share_own_fits(const struct share* share, uint64_t limit, uint64_t bytes);

int64_t cell_ram_start_room(
    uint32_t            blocks,
    const struct share* share,
    const struct share* above,
    uint32_t            limit,
    uint64_t            startup_charge,
    uint64_t*           bytes) {
    uint32_t past = blocks > SYS_RAM_START_LEAST ? blocks - SYS_RAM_START_LEAST : 0;
    uint64_t want = (uint64_t)past * SYS_BLOCK_SIZE;
    uint64_t most = (uint64_t)limit * SYS_BLOCK_SIZE;
    /* The cell itself is BEDROCK_CELL_RAM of the share while it lives (bedrock/cap.h,
     * share_held), counted there once it is live (bedrock_cell_state_set). No
     * overflow: the caller's charges are objects' and a blob table's. */
    startup_charge += BEDROCK_CELL_RAM;
    if (want > most || startup_charge > most - want
        || (share != NULL && !share_own_fits(share, most, want + startup_charge))
        || !share_chain_fits(above, want + startup_charge))
    {
        ram_refusals.starts++;
        return SYS_E_FULL;
    }
    *bytes = want;
    return 0;
}

/* A start's blocks past the first, charged to the slot's share, its
 * own until a spawn moves them (cell_ram_recharge), and promised: what
 * start_memory asked the room for. And where the units committed at a
 * first touch begin: after the start's. */
static void ram_charge_start(struct cell* c) {
    if (c->ram_start < SYS_RAM_START_LEAST || c->ram_start > SYS_RAM_BLOCKS_MAX) {
        bedrock_die("bug: a start's blocks of RAM out of their range");
    }
    c->ram_next = ram_unit_after(c->ram_start - 1);
    c->ram_blocks = c->ram_start - SYS_RAM_START_LEAST;
    share_add(cell_share(c), SHARE_RAM, c->ram_blocks);
    ram_promise(c, (uint64_t)c->ram_blocks * SYS_BLOCK_SIZE);
}

void cell_ram_recharge(struct cell* c, struct share* from, struct share* to) {
    uint64_t cap_bytes = cap_table_bytes(&c->caps);
    if (from->ram < c->ram_blocks || from->stack_pages < c->stack_pages
        || from->stack_tables < c->stack_tables || from->cap_bytes < cap_bytes)
    {
        bedrock_die(
            "bug: a cell's RAM, stack aliases or table moved off a share that does not hold it");
    }
    share_move(from, to, SHARE_RAM, c->ram_blocks);
    share_move(from, to, SHARE_STACK_PAGES, c->stack_pages);
    share_move(from, to, SHARE_STACK_TABLES, c->stack_tables);
    share_move(from, to, SHARE_CAP_BYTES, cap_bytes);
}

/* What the units of c past its first block lack of the host's pages,
 * a unit found whole marked so and not read again: it loses no page while
 * the cell lives (bedrock/cell.h, ram_whole). Bound: SYS_RAM_UNITS, and the
 * pagemap read of every unit not yet whole, 1.2 us for each 2 MiB of it.
 * A pool that fills the pages it takes leaves its last unit or two, and
 * the binary's .bss its untouched blocks. A program that touches a page
 * here and there in each large unit leaves them all, and a recount then
 * reads all of its RAM: 3 ms for a cell of 5 GiB and 25 to 41 for one of
 * 64, under Bedrock's lock, where a cell of 1 GiB was 0.6 at the most. Debt,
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

/* A stack's half is what one middle page table maps. A stack fills from the
 * start of its first half, and from that of its second too where a buffer's
 * elements keep slices (cell/stack.c), so each half has an end of its own. */
#define TABLE_ENTRIES (SYS_PAGE_SIZE / sizeof(uint64_t))
#define HALF_SIZE     (TABLE_ENTRIES * SYS_BLOCK_SIZE)
#define HALF_PAGES    (HALF_SIZE / SYS_PAGE_SIZE)
_Static_assert(
    SYS_BLOCK_SIZE == TABLE_ENTRIES * SYS_PAGE_SIZE && SYS_DATA_STACK_SIZE == 2 * HALF_SIZE
        && SYS_DATA_STACK_VA % HALF_SIZE == 0 && SYS_DATA_STACK_STRIDE % HALF_SIZE == 0,
    "no two halves share a lowest or a middle table");
_Static_assert(
    SYS_DATA_STACK_VA / (TABLE_ENTRIES * HALF_SIZE)
        == (SYS_DATA_STACK_VA + SYS_DATA_STACKS_MAX * SYS_DATA_STACK_STRIDE - 1)
               / (TABLE_ENTRIES * HALF_SIZE),
    "all stacks share the table under the root");

static uint32_t stack_half_of(uint64_t va) {
    uint64_t in = va - SYS_DATA_STACK_VA;
    return (uint32_t)(2 * (in / SYS_DATA_STACK_STRIDE) + in % SYS_DATA_STACK_STRIDE / HALF_SIZE);
}

/* The most page tables a half can need under the one that all stacks share:
 * its middle one, and a lowest one for each 2 MiB below end, but no more
 * than it has aliases (arm64, 48-bit VA, 4 KiB granule; Linux
 * arch/arm64/include/asm/pgtable-hwdef.h). For a half full from its start
 * that is what it needs. Linux frees a table with the last mapping in its
 * range (mm/memory.c, free_pgtables). */
static uint32_t half_tables(struct stack_half h) {
    uint32_t lowest = (uint32_t)((h.end + TABLE_ENTRIES - 1) / TABLE_ENTRIES);
    return (h.pages < lowest ? h.pages : lowest) + (h.pages != 0);
}

/* What half i holds from here on, charged to the cell's share, its tables
 * promised to it by the machine too. */
static void half_charge(struct cell* c, uint32_t i, struct stack_half now) {
    struct share* share = cell_share(c);
    uint32_t      pages = c->stack_pages, tables = c->stack_tables;
    c->stack_pages = pages - c->halves[i].pages + now.pages;
    c->stack_tables = tables - half_tables(c->halves[i]) - (pages != 0) + half_tables(now)
                    + (c->stack_pages != 0);
    c->halves[i] = now;
    if (c->stack_pages >= pages) {
        share_add(share, SHARE_STACK_PAGES, c->stack_pages - pages);
    } else {
        share_sub(share, SHARE_STACK_PAGES, pages - c->stack_pages);
    }
    if (c->stack_tables >= tables) {
        share_add(share, SHARE_STACK_TABLES, c->stack_tables - tables);
        room_ram_promise((c->stack_tables - tables) * STACK_TABLE_ROOM);
    } else {
        share_sub(share, SHARE_STACK_TABLES, tables - c->stack_tables);
        room_ram_release((tables - c->stack_tables) * STACK_TABLE_ROOM);
    }
}

/* h with pages more from its page first. */
static struct stack_half half_grown(struct stack_half h, uint32_t first, uint32_t pages) {
    h.pages += pages;
    h.end = first + pages > h.end ? first + pages : h.end;
    return h;
}

/* The bytes that those pages of half i would add to the cell's charge. */
static uint64_t half_cost(const struct cell* c, uint32_t i, uint32_t first, uint32_t pages) {
    struct stack_half h = c->halves[i];
    uint32_t          tables =
        half_tables(half_grown(h, first, pages)) - half_tables(h) + (c->stack_pages == 0);
    return pages * STACK_RECORD_ROOM + tables * STACK_TABLE_ROOM;
}

/* How many of the pages fit in room bytes: a prefix with the tables of all
 * of them, or the first alone, or none. */
static uint32_t half_fit(
    const struct cell* c, uint32_t i, uint32_t first, uint32_t pages, uint64_t room) {
    uint64_t tables = half_cost(c, i, first, pages) - pages * STACK_RECORD_ROOM;
    if (room >= tables + STACK_RECORD_ROOM) {
        uint64_t fit = (room - tables) / STACK_RECORD_ROOM;
        return fit < pages ? (uint32_t)fit : pages;
    }
    return room >= half_cost(c, i, first, 1);
}

/* linux/task-map.h, GARDEN_TASK_UNMAP: the kernel reports only the aliases
 * removed, including when this usable range contains holes. The range is in
 * one stack: each half that has aliases is a call of its own, so that the
 * kernel's count is the half's. */
static int64_t stack_revoke(struct cell* c, uint64_t va, uint64_t size) {
    for (uint64_t at = va; at < va + size;) { /* Bound: a stack's two halves */
        uint64_t          start = at - at % HALF_SIZE;
        uint64_t          end = start + HALF_SIZE < va + size ? start + HALF_SIZE : va + size;
        uint32_t          first = (uint32_t)((at - start) / SYS_PAGE_SIZE);
        uint32_t          last = (uint32_t)((end - start) / SYS_PAGE_SIZE);
        uint32_t          i = stack_half_of(at);
        struct stack_half h = c->halves[i];
        int64_t           pages = h.pages != 0 ? task_unmap(c->vm.pidfd, at, end - at) : 0;
        if (pages < 0) {
            cell_dead(c, "could not revoke a stack grant");
            return SYS_E_FULL;
        }
        if (pages > last - first || pages > h.pages) {
            bedrock_die("bug: stack trim removed more pages than the range or its half holds");
        }
        if (pages != 0) {
            h.pages -= (uint32_t)pages;
            if (h.pages == 0) {
                h.end = 0;
            } else if (h.end <= last && h.end > first) {
                h.end = first;
            }
            half_charge(c, i, h);
        }
        at = end;
    }
    return 0;
}

/* Whether bytes more fit share itself at limit, its cells' idle stack
 * aliases reclaimed if that makes room. What the shares below it hold
 * (struct share, below) is in held, and stays: their aliases are theirs
 * to reclaim, so freeing share's own leaves at least below. */
static bool share_own_fits(const struct share* share, uint64_t limit, uint64_t bytes) {
    if (bytes > limit) {
        return false;
    }
    uint64_t keep = limit - bytes;
    uint64_t held = share_held(share);
    if (held <= keep) {
        return true;
    }
    if (held - share_stacks_held(share) > keep) {
        return false; /* freeing every alias still leaves too little */
    }
    for (uint32_t i = 0; i < bedrock_cell_count; i++) {
        struct cell* c = bedrock_cell(i);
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

/* share's room and its chain's in one check of its own: an alias of
 * share's freed comes off share_held of share and of each share above
 * it alike, so that bytes fit both once share_held + bytes is within
 * the lesser of limit and held + the chain's room (share_chain_left),
 * both taken before any alias is freed. No chain check after it, which
 * that one implies, and share's aliases go only to make room for both.
 * Known limit: a share above that is full frees no alias of the other
 * shares hanging from it, so that a chain full of theirs refuses. */
bool cell_share_fits(const struct share* share, uint64_t limit, uint64_t bytes) {
    uint64_t held = share_held(share);
    uint64_t above = share_chain_left(share->parent); /* UINT64_MAX for none */
    uint64_t chain = above > UINT64_MAX - held ? UINT64_MAX : held + above;
    return share_own_fits(share, chain < limit ? chain : limit, bytes);
}

/* At c's end, before its pages go: its blocks off its slot's share, and
 * off what Bedrock owes the part of that sum which is this cell's (ram_owed):
 * every unit's promise since the last recount, and before it what the
 * recount found its units to lack. Decision: kept with the cell, and not
 * read from the host here, as it was: the read is of every unit not found
 * whole, which at the end of a cell that touched its RAM here and there
 * is all of its range, 0.6 ms a GiB under Bedrock's lock, 39 to 40 ms of the
 * 45 a cell of 64 GiB of range took to end
 * (docs/measurements/ram-end.md). It is also the whole of the cell's
 * part, where the read left in the sum what the cell had been promised
 * and had since touched, until the next recount. Then the extents it had
 * go back to the host, pages and addresses, once this hold of the lock
 * ends (bedrock/main.c, bedrock_unmap_later): the slot keeps the first GiB's
 * alone. */
static void ram_release(struct cell* c) {
    for (uint32_t i = 0; i < 2 * SYS_DATA_STACKS_MAX; i++) {
        if (c->halves[i].pages != 0) {
            half_charge(c, i, (struct stack_half){ 0, 0 });
        }
    }
    if (c->ram_blocks != 0) {
        room_ram_release(c->ram_owed);
        c->ram_owed = 0;
        struct share* share = cell_share(c);
        if (share->ram < c->ram_blocks) {
            bedrock_die("bug: a cell's RAM given back to a share that does not hold it");
        }
        share_sub(share, SHARE_RAM, c->ram_blocks);
        c->ram_blocks = 0;
    }
    for (uint32_t e = 1; e < CELL_RAM_EXTENTS; e++) {
        if (c->ram_extent[e] != NULL) {
            bedrock_unmap_later(c->ram_extent_map[e], ram_extent_size(e));
            c->ram_extent[e] = NULL;
            c->ram_extent_map[e] = NULL;
        }
    }
    c->ram_start = 0;
    c->ram_next = 0;
}

uint64_t cell_ram_recount(void) {
    uint64_t owed = 0;
    for (uint32_t i = 0; i < bedrock_cell_count; i++) { /* Bound: the slots */
        struct cell* c = bedrock_cell_slot(i);
        owed += c->stack_tables * STACK_TABLE_ROOM;
        if (c->ram_blocks != 0) {
            c->ram_owed = ram_absent(c); /* its part of the sum the caller sets */
            owed += c->ram_owed;
        } else if (c->ram_owed != 0) {
            bedrock_die("bug: a cell that holds no block of RAM is owed some");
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

int cell_ram_writable(const struct cell* c, uint64_t ipa, uint64_t len) {
    return cell_in_ram(c, ipa, len) && (len == 0 || ipa - SYS_CELL_RAM_IPA >= c->ram_shared);
}

/* The end of c at an access to its RAM, with the reason and the
 * reported address. The other cells continue. */
static void ram_end(struct cell* c, const struct vm_exit* e, const char* why) {
    cell_out_flush_now(c);
    log_reason(c, why);
    say(c, e->is_write ? "ended at a store to " : "ended at a load from ");
    print_hex(BEDROCK_STDERR, e->addr);
    print_str(BEDROCK_STDERR, ": ");
    print_str(BEDROCK_STDERR, why);
    print_str(BEDROCK_STDERR, "\n");
    cell_finish(c, SYS_EXIT_FAULTED, 1);
}

static const char ram_past_share[] = "past its slot's share of ";

/* Tell the runtime a reported fault cannot be resolved, so it can print
 * its saved context. A second uncommitted RAM fault ends the task here. */
static void ram_refuse(struct cell* c, const struct vm_exit* e, const char* why) {
    cell_out_flush_now(c);
    log_reason(c, why == ram_past_share ? "Cell memory limit reached" : why);
    say(c, e->is_write ? "refused a store to " : "refused a load from ");
    print_hex(BEDROCK_STDERR, e->addr);
    print_str(BEDROCK_STDERR, ": ");
    print_str(BEDROCK_STDERR, why);
    if (why == ram_past_share) {
        const struct share* share = cell_share(c);
        print_u64(BEDROCK_STDERR, (uint64_t)cell_ram_limit(share) * (SYS_BLOCK_SIZE >> 20));
        print_str(BEDROCK_STDERR, " MiB past its first " CELL_RAM_HEAD);
        if (share->bytes != 0) { /* the share is theirs too (bedrock/cap.h, share_held) */
            print_str(BEDROCK_STDERR, ", ");
            print_u64(BEDROCK_STDERR, share->bytes >> 20);
            print_str(BEDROCK_STDERR, " MiB of it its Memory objects'");
        }
        if (share->parent != NULL) { /* or the chain's (cell_share_fits) */
            print_str(BEDROCK_STDERR, ", or a share it hangs from");
        }
    }
    print_str(BEDROCK_STDERR, "\n");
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
 * in Bedrock, and the runtime may ask just before the reserved boot block.
 * And at the end of the stack's half, which is counted on its own. */
static int64_t stack_grant(struct cell* c, uint64_t va, uint64_t backing, uint64_t pages) {
    if (backing < SYS_CELL_RAM_IPA || backing >= SYS_CELL_RAM_END
        || (backing >= SYS_BOOT_BLOCK_IPA && backing < SYS_BOOT_END)
        || backing - SYS_CELL_RAM_IPA < c->ram_shared) /* the binary's, not the slot's */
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
    uint32_t      i = stack_half_of(va);
    uint32_t      first = (uint32_t)(va % HALF_SIZE / SYS_PAGE_SIZE);
    if (pages > HALF_PAGES - first) {
        pages = HALF_PAGES - first;
    }
    uint64_t room;
    uint32_t fit;
    do {
        if (!cell_share_fits(share, limit, half_cost(c, i, first, 1))) {
            return SYS_E_FULL;
        }
        room = limit - share_held(share);
        uint64_t above = share_chain_left(share->parent); /* the shares it hangs from */
        fit = half_fit(c, i, first, (uint32_t)pages, above < room ? above : room);
        /* Making room can evict pages of this very half, which its cell may
         * have offered, and the page then costs more than was asked for.
         * Bound: only an eviction gets here, and each uses up an offer. */
    } while (!fit);
    pages = fit;
    room = room_up_to(
        half_cost(c, i, first, 1), half_cost(c, i, first, (uint32_t)pages), ROOM_STACK);
    pages = half_fit(c, i, first, (uint32_t)pages, room);
    if (!pages) {
        return SYS_E_FULL;
    }
    /* Linux mmap(2), MAP_POPULATE, and mm/shmem.c:shmem_fault. The
     * shared mapping has no populate flag; Linux services accesses to
     * the admitted span without another Garden fault event. */
    int64_t r = task_map(c->vm.pidfd, va, pages * SYS_PAGE_SIZE, ram_unit_host(c, u) + offset, 3);
    if (r != 0) {
        return r == TASK_E_NOMEM ? SYS_E_FULL : SYS_E_INVALID;
    }
    half_charge(c, i, half_grown(c->halves[i], first, (uint32_t)pages));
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
    /* A store into the binary's shared pages, which the task maps read
     * and execute only, faults whether its page's entry is old or young
     * (cell/hcall.c, resolve_fault), and no grant resolves it: the
     * runtime prints its fault record and the cell ends. */
    if (e->is_write && e->addr - SYS_CELL_RAM_IPA < c->ram_shared) {
        ram_refusals.code++;
        ram_refuse(c, e, "its binary's code, which no cell writes (cell/sys.h, SYS_BINARY_SHARED)");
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
    uint64_t retry = 0;
    if (!room_try(size, ROOM_RAM, &retry)) {
        uint64_t incarnation = c->incarnation;
        if (retry)
            room_recover(c, retry);
        if (c->incarnation != incarnation || c->stopping)
            return;
        share = cell_share(c);
        if (!cell_share_fits(share, share_limit(share), size)) {
            ram_refusals.share++;
            ram_refuse(c, e, ram_past_share);
            return;
        }
        if (!retry || !room_try(size, ROOM_RAM, &retry)) {
            ram_refusals.room++;
            ram_refuse(c, e, "the machine has no room for a unit more");
            return;
        }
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
    share_add(share, SHARE_RAM, blocks);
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

/* A reported fault requests a RAM unit or space window. If Bedrock grants it,
 * Linux restores the original signal context and the instruction retries
 * in the cell. Failure to load, verify or admit a block ends that cell. */
static void cell_access(struct cell* c, const struct vm_exit* e) {
    if (e->addr >= SYS_CELL_RAM_IPA && e->addr < SYS_CELL_RAM_END) {
        ram_access(c, e);
        return;
    }
    /* A scan can fault on the next block and win the lock again
     * before a woken peer runs. Give a waiter a turn while the task
     * is stopped, before choosing a window or granting its frame. */
    bedrock_batch_break();
    if (c->stopping)
        return;
    enum space_access r = e->is_write ? space_store(c, e->addr) : space_load(c, e->addr);
    switch (r) {
        case SPACE_ACCESS_AGAIN:      return;
        case SPACE_ACCESS_DISK:
        case SPACE_ACCESS_NO_EDIT:
        case SPACE_ACCESS_NO_UNIT:
        case SPACE_ACCESS_UNREADABLE:
        case SPACE_ACCESS_LIMIT:
            cell_out_flush_now(c);
            say(c, e->is_write ? "ended at a store to " : "ended at a load from ");
            print_hex(BEDROCK_STDERR, e->addr);
            print_str(BEDROCK_STDERR, ": ");
            log_reason(c, space_access_say(c, e->addr, r));
            cell_finish(c, SYS_EXIT_FAULTED, 1);
            return;
        case SPACE_ACCESS_DEAD: break;
    }
    /* The runtime may supply a language fault handler or a fault record. */
    vm_deny_fault(&c->vm);
}

/* Whether the fault slot may carry s. A SPACE_OPEN there is by id under
 * an owner, an extent the runtime opens at its first touch
 * (cell/space.c, cell_extent_fault), and no other form: init's by label
 * can wait for a flush outside the lock. A CAP_DROP there is of a Space
 * capability alone, the extent closed to open another: a Memory
 * object's revoke walks the task's page tables outside the lock
 * (op_leaving), which a doorbell serves and a fault's call does not. */
static bool fault_op(struct cell* c, const struct sys_slot* s) {
    switch (s->op) {
        case SYS_OP_SPACE_OPEN:    return s->a != 0 && s->d == 0;
        case SYS_OP_SPACE_PREPARE: return s->b == SYS_RIGHT_READ;
        case SYS_OP_SPACE_MAP:
        case SYS_OP_SPACE_GROW:
        case SYS_OP_WRITE:
        case SYS_OP_PANIC:
        case SYS_OP_STACK_MAP:
        case SYS_OP_STACK_UNMAP:   return true;
        case SYS_OP_CAP_DROP:      return cap_lookup(&c->caps, s->a, SYS_OBJ_SPACE) != NULL;
        default:                   return false;
    }
}

/* A fault or reuse of a stack can occur with a batch pending. Service only
 * the runtime's request in the fault slot, with the ordinary checks. */
static void cell_fault_call(struct cell* c) {
    struct sys_slot* slot = (void*)cell_ram_at(c, SYS_FAULT_SLOT_IPA);
    struct sys_slot  s = *slot; /* the task is stopped and the address is fixed */
    if (s.op == SYS_OP_ASSET_PAGE) {
        slot->result = mailbox_page_request(c, &s);
        return;
    }
    if (!fault_op(c, &s)) {
        slot->result = SYS_E_INVALID;
        return;
    }
    int64_t result = dispatch(c, &s);
    if (c->state != CELL_DONE) {
        slot->result = result;
    }
}

static void cell_handle_exit(struct cell* c, const struct vm_exit* e) {
    switch (e->kind) {
        case VM_EXIT_DOORBELL:   cell_drain(c); break;
        case VM_EXIT_FAULT:      cell_access(c, e); break;
        case VM_EXIT_FAULT_CALL: cell_fault_call(c); break;
        case VM_EXIT_INTR:
            /* A kick can precede the doorbell even after the cell has
             * advanced head. Only a doorbell authorizes a new drain. */
            break;
        case VM_EXIT_FAILED:
            cell_out_flush_now(c);
            log_reason(c, "Cell task ended unexpectedly");
            cell_finish(c, SYS_EXIT_FAULTED, 1);
            break;
    }
}

/* One Bedrock thread resumes the task and awaits its next event outside
 * the lock. vm_run stops or reaps the task before dispatch under the lock.
 * Ownership of its next turn may pass between threads only at that point.
 * A borrowed thread stops the task no later than its lender's deadline,
 * which its lend's turn ends the lend at (lend_turn). */
static void cell_run(struct cell* c) {
    uint64_t until = c->borrower != NULL ? cell_wake_by(c->borrower) : 0;
    c->in_task = true;
    bedrock_unlock();
    struct vm_exit e;
    vm_run(&c->vm, &e, until);
    bedrock_lock();
    c->in_task = false;
    c->exit_count++;
    if (c->stopping) {
        return; /* A stop raced this event. The cell's thread owns its teardown. */
    }
    if (c->borrower != NULL && e.kind != VM_EXIT_INTR && e.kind != VM_EXIT_DOORBELL) {
        /* Fault calls can WRITE or PANIC, and a fault can flush a partial
         * line. The owner handles the actual exit before resuming the task. */
        c->owner_exit = e;
        c->has_owner_exit = true;
        lend_end(c->borrower);
        return;
    }
    cell_handle_exit(c, &e);
}

/* The turn that ended c is over, cell_finish having run in it: the run
 * goes on without the cell, or ends here; and the slot is free, in the
 * hold of the lock that put the cell's EXITED in init's queue. Unless the
 * queue had no room: the EXITED is owed, and the slot stays done until
 * bedrock_queue_left has put it there and makes the slot free (bedrock/main.c, "The
 * exits owed to init"). The slot's thread sleeps either way. */
static void cell_ended(struct cell* c) {
    if (c->state != CELL_DONE) {
        bedrock_die("bug: the end of a turn that did not end its cell");
    }
    struct share* share = cell_share(c);
    if (!share->group_pending)
        bedrock_cell_stopped();
    /* The task has ended and all of its mappings are gone. */
    ram_release(c);
    ram_unshare(c);
    if (task_discard(c->ram, CELL_RAM_OWN) < 0) {
        bedrock_die("madvise of an ended cell's RAM failed (CONFIG_ADVISE_SYSCALLS?)");
    }
    if (share->group_pending) {
        cell_group_release(c);
        bedrock_cell_stopped(); /* the last release may wake the only waiter */
    }
    if (!c->exit_owed) {
        bedrock_cell_state_set(c, CELL_FREE);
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
    if (c->owner_slots != 0) {
        uint32_t n = c->owner_slots;
        c->owner_slots = 0;
        serve_range(c, n);
    } else if (c->has_owner_exit) {
        c->has_owner_exit = false;
        cell_handle_exit(c, &c->owner_exit);
    } else if (c->page_reply) {
        mailbox_page_finish(c);
    } else if (c->parked) {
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
    /* A completed WRITE has drained its queue. In particular we must not
     * unlock between cell_finish publishing EXITED and cell_ended. */
    if (c->state == CELL_DONE && c->output_len != 0) {
        bedrock_die("bug: an ended cell has output queued");
    }
    if (c->state == CELL_FREE) {
        /* bedrock_queue_left frees the slot of an exit owed, and nothing takes
         * from init's queue between a cell's end and its turn's (cell_finish) */
        bedrock_die("bug: a slot made free under the turn that ended its cell");
    }
    if (c->state == CELL_DONE) {
        cell_ended(c);
    }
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
        bedrock_die("bug: a lend's two cells do not name each other");
    }
    if (bedrock_thread() != 1 + c->index) {
        bedrock_die(
            "bug: a lend ended by a thread that is not the lender's"); /* it may be in vm_run */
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
         * (bedrock_cell_stop), for the deadlock rule. */
        bedrock_cell_state_set(k, CELL_RUNNABLE);
    }
    if (k->state == CELL_RUNNABLE || (k->state == CELL_WAITING && k->wait_until != 0)) {
        /* Parked on this thread at a WAIT with a deadline: its own thread,
         * asleep since before the WAIT, sleeps again until then (cell_wake_by). */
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
 * is not paused (c may be: it waits either way, cell/sys.h), the two may
 * share a thread and the clock has not reached the deadline of c's WAIT.
 * Each is looked at again here every turn, under the lock, and whoever
 * changes one from another thread kicks this one out of vm_run
 * (cell_wake, cell_kick, holder_changed), so the lend ends within one exit
 * of its reason; the deadline is this thread's own, which takes it out of
 * vm_run there (cell_run). A kick left with no reason, by a holder that
 * came and went, is taken back before k runs. */
static void lend_turn(struct cell* c) {
    struct cell* k = c->lent;
    if (k->stopping) {
        handoffs.borrowed_stopped++;
        lend_end(c);
        return;
    }
    if (k->paused) {
        handoffs.paused_ended++; /* k's own thread parks it (cell_step) */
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
    uint64_t until = cell_wake_by(c);
    if (until != 0 && bedrock_now_ns() >= until) {
        handoffs.timed_ended++; /* c's next step completes its WAIT (cell_step) */
        lend_end(c);
        return;
    }
    vm_unkick(&k->vm);
    cell_turn(k);
}

/* One step of the slot's thread (docs/m3.md 1, 2), under the lock, which
 * it gives up around vm_run, output drains and start and exit lines. True when the
 * thread is to sleep until c's wake moves (cell_wake). The thread runs its
 * own cell, sleeps while that cell waits or the slot is free, and in between
 * may run the cell its own cell's last doorbell woke (the hand-off,
 * lend_turn), while the thread of a cell so run sleeps: the first thing it looks at, since
 * every other state of its cell is the borrower's to act on. Called for
 * good by the slot's thread (bedrock/host.c, host_thread_start), and by the
 * host test in place of one (bedrock/test/ring_test.c). */
bool cell_step(struct cell* c) {
    if (c->borrower != NULL) {
        return true; /* woken when the lend ends with the cell runnable or to stop (lend_end) */
    }
    if (c->starter) {
        /* The start is fully installed. Only this thread can run or end
         * the new cell, and its binary and origin stay fixed. Process a
         * stop or pause that arrived during the write before running it. */
        bedrock_unlock();
        cell_say_binary(c, NULL);
        bedrock_lock();
        c->starter = 0;
    }
    if (c->stopping && (c->state == CELL_RUNNABLE || c->state == CELL_WAITING)) {
        lend_finish(c); /* free the peer before flushing the lender's own last line */
        cell_out_flush_now(c);
        stop_diagnostic(c);
        uint32_t fault = c->stopping == 2;
        if (!fault)
            say(c, "stopped\n");
        cell_finish(c, fault ? SYS_EXIT_FAULTED : SYS_EXIT_STOPPED, fault);
        cell_ended(c);
        return false;
    }
    if (c->lent != NULL) {
        lend_turn(c);
        return false;
    }
    if (c->state == CELL_DONE && !c->exit_owed) {
        bedrock_die("bug: a cell done whose slot the end of its turn left neither free nor owed");
    }
    if (c->state == CELL_WAITING) {
        uint64_t until = cell_wake_by(c);
        if (until != 0 && bedrock_now_ns() >= until) {
            /* The deadline of its WAIT: runnable as an event makes it, and
             * the drain served again from that slot completes it, with 0
             * unless an event came after all (op_wait). */
            bedrock_cell_state_set(c, CELL_RUNNABLE);
        }
    }
    if (c->state != CELL_RUNNABLE) { /* waiting, free, or done with its exit owed */
        if (c->state == CELL_WAITING) {
            bedrock_cell_stopped(); /* a flush due begins now; a deadlock ends the run */
        }
        return c->state != CELL_RUNNABLE;
    }
    if (c->paused) {
        /* CELL_PAUSE: out of vm_run by its kick, or never in it. The
         * thread sleeps, counted as one whose cell cannot run, until a
         * resume or a stop clears the count and wakes it (cell_pause,
         * bedrock_cell_stop); woken for another reason, it sleeps again. */
        if (!c->pause_parked) {
            bedrock_cell_park(c, true);
        }
        bedrock_cell_stopped(); /* a deadlock ends the run */
        return true;
    }
    cell_turn(c);
    return false;
}

uint64_t cell_wake_by(const struct cell* c) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a cell's deadline read without the lock");
    }
    if (c->state != CELL_WAITING || c->paused || c->wait_until == 0) {
        return 0;
    }
    return c->wait_until;
}

bool cell_timed_any(void) {
    for (uint32_t i = 0; i < bedrock_cell_count; i++) { /* Bound: the slots */
        if (cell_wake_by(bedrock_cell(i)) != 0) {
            return true;
        }
    }
    return false;
}

int64_t cell_thread_start(struct cell* c) {
    if (c->stack == NULL || (uint64_t)(uintptr_t)c->stack % 16 != 0) {
        bedrock_die("bug: a thread for a slot with no stack, or one not aligned");
    }
    if (c->has_thread) {
        bedrock_die("bug: a second thread for a slot");
    }
    int64_t r = host_thread_start(c);
    if (r < 0) {
        return start_refused(START_THREAD, "clone", r);
    }
    c->tid = r;
    c->has_thread = 1;
    return 0;
}

void cell_wake(struct cell* c) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a wake without the lock");
    }
    if (c->lent != NULL) {
        /* Not asleep: in the task of the cell it lent itself to, about to
         * enter it, or back from it and after the lock. Out of it. */
        if (lend_kick(c) && !c->stopping) {
            handoffs.recalled++;
        }
        return;
    }
    c->wake++;
    host_wake(&c->wake);
}

void cell_kick(struct cell* c) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a kick without the lock");
    }
    vm_kick(&c->vm);
}

/* Report the count and last failing call for every part of a start. */
static void refusals_report(void) {
    static const char* const names[START_CAUSES] = {
        "the table", "a thread", "RAM", "a cell task"
    };
    const char* sep = "bedrock: starts the host refused: ";
    for (uint32_t i = 0; i < START_CAUSES; i++) { /* Bound: the causes */
        if (start_refusals[i].count == 0) {
            continue;
        }
        print_str(BEDROCK_STDERR, sep);
        print_u64(BEDROCK_STDERR, start_refusals[i].count);
        print_str(BEDROCK_STDERR, " for ");
        print_str(BEDROCK_STDERR, names[i]);
        print_str(BEDROCK_STDERR, " (");
        print_str(BEDROCK_STDERR, start_refusals[i].call);
        print_str(BEDROCK_STDERR, ", errno ");
        print_i64(BEDROCK_STDERR, -start_refusals[i].err);
        print_str(BEDROCK_STDERR, ")");
        sep = ", ";
    }
    if (sep[0] == ',') {
        print_str(BEDROCK_STDERR, "\n");
    }
}

void cell_report(void) {
    refusals_report();
    if (cap_tables.top > CAP_STEP || (cap_tables.share | cap_tables.room | cap_tables.index) != 0) {
        print_str(BEDROCK_STDERR, "bedrock: capability tables: the largest made ");
        print_u64(BEDROCK_STDERR, cap_tables.top);
        print_str(BEDROCK_STDERR, " slots; steps refused: ");
        print_u64(BEDROCK_STDERR, cap_tables.share);
        print_str(BEDROCK_STDERR, " past a slot's share or one it hangs from, ");
        print_u64(BEDROCK_STDERR, cap_tables.room);
        print_str(BEDROCK_STDERR, " the machine had no room for, ");
        print_u64(BEDROCK_STDERR, cap_tables.index);
        print_str(BEDROCK_STDERR, " past every index\n");
    }
    if ((ram_refusals.starts | ram_refusals.share | ram_refusals.room | ram_refusals.host
         | ram_refusals.guard | ram_refusals.stray | ram_refusals.code)
        != 0)
    {
        print_str(BEDROCK_STDERR, "bedrock: RAM refused: ");
        print_u64(BEDROCK_STDERR, ram_refusals.starts);
        print_str(BEDROCK_STDERR, " starts and ");
        print_u64(BEDROCK_STDERR, ram_refusals.share);
        print_str(BEDROCK_STDERR, " units past their slot's share or one it hangs from, ");
        print_u64(BEDROCK_STDERR, ram_refusals.room);
        print_str(BEDROCK_STDERR, " units the machine had no room for, ");
        print_u64(BEDROCK_STDERR, ram_refusals.host);
        print_str(BEDROCK_STDERR, " the host refused a mapping, ");
        print_u64(BEDROCK_STDERR, ram_refusals.guard);
        print_str(BEDROCK_STDERR, " touches of a guard below a native stack, ");
        print_u64(BEDROCK_STDERR, ram_refusals.stray);
        print_str(BEDROCK_STDERR, " stray accesses, ");
        print_u64(BEDROCK_STDERR, ram_refusals.code);
        print_str(BEDROCK_STDERR, " stores into a binary's shared code\n");
    }
    if (ram_most.bytes != 0) {
        print_str(BEDROCK_STDERR, "bedrock: RAM past a cell's first GiB: at the most ");
        print_u64(BEDROCK_STDERR, ram_most.units);
        print_str(BEDROCK_STDERR, " units committed at a cell's first touches, ");
        print_u64(BEDROCK_STDERR, ram_most.bytes >> 20);
        print_str(BEDROCK_STDERR, " MiB, in ");
        print_u64(BEDROCK_STDERR, ram_most.extents);
        print_str(BEDROCK_STDERR, " extents of Bedrock's memory beyond its slot's\n");
    }
    if (handoffs.lent == 0 && handoffs.holder_refused == 0 && handoffs.large_refused == 0) {
        return;
    }
    print_str(BEDROCK_STDERR, "bedrock: hand-offs: ");
    print_u64(BEDROCK_STDERR, handoffs.lent);
    print_str(BEDROCK_STDERR, " taken, ");
    print_u64(BEDROCK_STDERR, handoffs.recalled);
    print_str(BEDROCK_STDERR, " recalled for an event, ");
    print_u64(BEDROCK_STDERR, handoffs.lender_stopped);
    print_str(BEDROCK_STDERR, " ended by the lender's stop, ");
    print_u64(BEDROCK_STDERR, handoffs.borrowed_stopped);
    print_str(BEDROCK_STDERR, " by the borrowed cell's, ");
    print_u64(BEDROCK_STDERR, handoffs.holder_ended);
    print_str(BEDROCK_STDERR, " by the Display's holder; ");
    print_u64(BEDROCK_STDERR, handoffs.holder_refused);
    print_str(BEDROCK_STDERR, " refused for the holder");
    if (handoffs.large_refused + handoffs.large_ended != 0) {
        print_str(BEDROCK_STDERR, "; ");
        print_u64(BEDROCK_STDERR, handoffs.large_refused);
        print_str(BEDROCK_STDERR, " refused and ");
        print_u64(BEDROCK_STDERR, handoffs.large_ended);
        print_str(BEDROCK_STDERR, " ended for a cell that maps a large Memory object");
    }
    if (handoffs.paused_ended != 0) {
        print_str(BEDROCK_STDERR, "; ");
        print_u64(BEDROCK_STDERR, handoffs.paused_ended);
        print_str(BEDROCK_STDERR, " ended by a pause of the borrowed cell");
    }
    if (handoffs.timed_ended != 0) {
        print_str(BEDROCK_STDERR, "; ");
        print_u64(BEDROCK_STDERR, handoffs.timed_ended);
        print_str(BEDROCK_STDERR, " ended at the deadline of the lender's WAIT");
    }
    print_str(BEDROCK_STDERR, "\n");
}
