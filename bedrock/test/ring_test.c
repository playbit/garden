/* A2 through A5, docs/bedrock_plan.md. The ring and mailbox (bedrock/cell.c and bedrock/mailbox.c)
 * and the capability table, Space pool and store run here on the Mac under ASan and UBSan, over a
 * model of the shell and the host, driven by a byte string.
 *
 * The world is CELLS slots. A run boots cells 0 and 1 from one binary and
 * gives them the root capabilities (boot), again whenever no cell is
 * left; the rest start by CELL_SPAWN and CELL_FORK. A slot keeps its first GiB
 * of RAM. Later extents belong to one incarnation. Only granted units
 * can be read or written. The threads are steps taken one at a time,
 * in the order the bytes say: a step serves the exit of the task the thread was inside and goes
 * on, as the real loop does in that hold of the lock, until the thread
 * sleeps or is at a task's door, and the task runs while other threads
 * step (thread_step). When the core drops the lock within a step,
 * schedule_peer can run another thread before the caller continues.
 *
 * In a separate boot, mailbox_trace reads the same bytes as sends, pulls
 * and CQ releases. It submits one slot at a time and checks the result,
 * each taker's ordered payloads and moved handles, and each sender's
 * published and deferred completions against its own history after every op.
 *
 * The grant trace lends and moves mapped handles, with a peer's doorbell
 * inside a large revoke and a reap. The RAM trace walks committed units
 * over the boot block, aliases high pages on a stack and reuses the slot.
 * The Space trace follows a live
 * writer and a pinned revision across eviction, commit, discard, close
 * and eviction over a buffer-backed store. Check the grants against the
 * live cells after each ring slot as well as at the end of each step.
 *
 * The mixed ring run reads its bytes in order; past the end every byte is 0 and the
 * run ends at the next step. A boot takes one byte first, at the run's
 * start and at each boot again (boot). A step is:
 *
 *   byte 0   the slot whose thread steps (% CELLS), or the next after it
 *            that is not asleep. Bits 2..7: at 63 the next byte arms a
 *            refusal by the host (% 8, + 1 refusable calls from now); at
 *            62 it is how often (% 8) the other cells' tasks write memory
 *            they share with Bedrock while the step runs (other_tasks); at 61,
 *            and when every thread is asleep, the step is the main
 *            thread's and the next byte an event no cell's op made
 *            (device_event). At 60 take one step of the flush worker,
 *            beginning a flush or completing the one in flight.
 *   then     nothing more for a thread that was not inside a task (one
 *            woken, which goes on to a task's door or back to sleep);
 *            for a task on a thread lent by a cell whose WAIT has a
 *            deadline, a byte first: one time in four the task ran past
 *            that deadline, where the thread stopped it (vm_run), having
 *            done nothing; else what the task did before it left (task_runs): the low
 *            nibble of a byte selects a
 *            doorbell (0..9, 12..15; 9 a longer batch, 15 one that ends
 *            in a WAIT; 1 + bits 4..5 slots), a fault (10), a call from the
 *            fault slot (11), a batch whose own op writes the ring's head
 *            back to the WAIT it parks at (12, on a second byte below 24,
 *            else a doorbell), the task's end (13, on a second byte below
 *            32) or a doorbell after a write to the ring's header (14, on
 *            a second byte below 32)
 *   a slot   a byte selects the op (ops[]), then the op's arguments take
 *            what they need (make_op): handles are chosen from the
 *            cell's table by kind, buffers lie in a scratch area of its
 *            RAM; a last byte below 40 replaces one field by a hostile
 *            value (hostile)
 *   unlock   at a revoke, reap, output drain, flush wait or borrowed
 *            task: one byte. Bit 2 schedules a peer, bits 0..1 select
 *            its thread or the next eligible one. The peer reads its
 *            task bytes as above. No further peer inside its step.
 *
 * After every step: each object's counts of holders, senders, receivers,
 * writers and snapshot holders are those of the capabilities in the
 * tables, in the queues and of Bedrock's own. Only the Instance, Clipboard
 * and Spaces can have more than one active WRITE handle. Every
 * endpoint's list of receivers is whole
 * (endpoint_check) and no record's credit is past the CQ; no object is
 * live that the count does not reach. A cell that rang with a ring
 * cell/sys.h does not allow (a head out of range or at the tail, a tail or
 * a cq_head that is not Bedrock's, more unread events than the CQ holds) was
 * ended for it. No wake is lost and no pause uncounted: the thread of a
 * cell that can run, is to stop or lends its thread is not asleep, and a
 * thread asleep for its cell's pause is counted so (threads_check). At a
 * run's end every cell is stopped and the world must be empty: no object,
 * no promise, no charge on any share.
 *
 * A failure is a check here, a message through bedrock_die or the core's own
 * checks, or a sanitizer's report. No bytes of a cell's may reach one.
 * gmake fuzz writes a failing input under _build/fuzz. Replay one with
 * `_build/ringtest <file>`, which also shows what Bedrock printed.
 * `_build/ringtest seeds <dir>` writes the build's streams as files, a
 * fuzzer's first corpus (gmake fuzz). `_build/ringtest --clones [file]`
 * prints the clone decisions in each seed once or in one replay file
 * for the Lean comparison (gmake conform).
 *
 * What the model leaves out, so no run reaches the code behind it: the
 * flush timer, reclamation thread, ports, UDP, clipboard, the inspector's
 * records, the program catalog (CELL_SPAWN, PROGRAM_ASSETS), init and its
 * EXITED messages. Outside the directed
 * recalls, a missing kick may go unseen because a thread here always
 * steps again. A named cell's
 * table and the one-writer rule are the spaces' and the shell's, and not
 * modelled. The model's starts and spawns are its own, smaller than
 * bedrock/main.c's.
 *
 * A run's answer is a hash, FNV-1a-64, of the scheduled peers, results in each
 * slot, a pending send's seq relative to the run's first, and of each
 * cell's state, RAM frontier and count of events after each mixed step. The mailbox
 * trace checks the contents directly. A build runs SEEDS streams of
 * STREAM bytes twice each and prints the hash of their answers.
 */
#define _DEFAULT_SOURCE  1
#define _DARWIN_C_SOURCE 1
#include "bedrock/boot.h"
#include "bedrock/cell.h"
#include "bedrock/clipboard.h"
#include "bedrock/display.h"
#include "bedrock/host.h"
#include "bedrock/input.h"
#include "bedrock/inspect.h"
#include "bedrock/mailbox.h"
#include "bedrock/port.h"
#include "bedrock/print.h"
#include "bedrock/room.h"
#include "bedrock/space.h"
#include "bedrock/store.h"
#include "bedrock/bedrock.h"
#include "bedrock/test/host.h"
#include "bedrock/time.h"
#include "bedrock/udp.h"

#include <errno.h>
#include <inttypes.h>
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#ifndef RING_FUZZ
    #include <pthread.h>
#endif

enum {
    CELLS = 4,    /* the slots, all of the table's first chunk that exist */
    STEPS = 4096, /* a run's most steps */
    GRANTS = SYS_RAM_UNITS + 1024 + SYS_SPACE_WINDOWS,
    OBJECTS = 4096,
    EXTENTS = OBJECTS + CELLS * CELL_RAM_EXTENTS,
    SHARED = 16,      /* the capabilities a step's other tasks may write through */
    SHARE_BLOCKS = 8, /* a boot cell's share of memory, and its roots' that name none */
    IMAGE = 0x8000,   /* a binary's bytes, two 16 KiB host pages */
    SEEDS = 32,       /* the streams a build runs */
    STREAM = 16384,   /* and their bytes */
    NO_THREAD = UINT32_MAX,
};
/* Where a task keeps what its ops point at: inside a start's first
 * block, past the binary. */
#define SCRATCH_IPA  (SYS_CELL_RAM_IPA + 0x100000)
#define SCRATCH_SIZE UINT64_C(0x80000)

struct grant {
    uint64_t       va, size;
    const uint8_t* host;
    int            prot;
    uint64_t       handle; /* the handle that authorized this window */
};
/* A capability through which a running task may write a Memory object. */
struct shared {
    uint32_t cell, slot;
    uint64_t generation, incarnation;
};

static struct bedrock_slot slots[CELLS];
static struct {
    const uint8_t* bytes;
    size_t         size, at;
    uint32_t       seed;
    uint32_t       prng;
    uint32_t       thread;        /* the slot whose thread steps */
    bool           asleep[CELLS]; /* a thread asleep on its wake word, as it was */
    uint32_t       seen[CELLS];
    uint64_t       until[CELLS];   /* and the deadline it sleeps no later than, 0 for none */
    bool           threads[CELLS]; /* the threads the host made */
    uint32_t       task[CELLS];    /* 1 + the cell whose task a thread is inside; 0: none */
    bool           entering;       /* a thread goes on from a step to its task's door */
    uint32_t       wait_at[CELLS]; /* 1 + the slot of the WAIT a cell is parked at; 0: none */
    bool           mailbox;        /* a single prepared mailbox op in vm_run */
    struct vm_exit fault;          /* next fault in a directed trace */
    bool           fault_door;     /* the next modeled door is the dedicated fault call */
    bool           at_until;       /* a trace's task in vm_run runs to the deadline it is given */
    uint32_t       port_eof;       /* 1 + the endpoint owed an EOF, 0 for none */
    bool           booting;        /* in boot, where the host refuses nothing */
    uint32_t       runnable, waiting, parked;
    uint64_t       clock;
    uint64_t       promised; /* room_ram_promise less room_ram_release */
    jmp_buf        halted;
    jmp_buf        peer_halted;
    bool           peer, halt;
    uint32_t       mixed_ram;   /* successful grants above the boot block */
    uint32_t       mixed_peers; /* peer steps chosen by the input */
    uint32_t       scheduled;   /* 1 + a prepared peer in the flush trace */
    uint32_t       flush_count;
    uint64_t       flushing; /* generation taken by the flush in progress */
    uint32_t       binary;   /* the fixture's image, Bedrock's own */
    uint64_t       binary_size;
    struct object* objects; /* the core's table, from an entry's address */
    uint64_t       next_id; /* deterministic store and Space identities */
    uint64_t       seq_base;
    uint64_t       hash;
    uint64_t       scratch; /* the next free byte of the running task's scratch area */
    struct cell*   rang;    /* the cell that rang in this step with a ring out of protocol */
    uint32_t       writes;  /* what the other tasks still write in this step */
    uint32_t       nshared;
    struct shared  shared[SHARED];
    uint32_t       unmap_at;      /* run peer_op during this large revoke */
    bool           stop_on_write; /* stop slot 1 inside preparation */
    uint64_t       device_reads;
    bool           damage_after_write;
    uint64_t       corrupt_node[2];
    bool           corrupt_reads;      /* damage both node copies in the read buffer */
    bool           expect_deferred;    /* the peer changes a grant on the stopped VM */
    int64_t        reap_result;        /* expected refusal of peer_op during reap */
    uint64_t       incarnation[CELLS]; /* the task made in each slot */

    uint32_t        nextents;
    struct sys_slot peer_op;
    uint32_t        ngrants[CELLS];
    struct grant    grants[CELLS][GRANTS];
    struct extent {
        uint8_t*     base;
        uint64_t     size;
        struct cell* owner;
        uint64_t     incarnation;
    } extents[EXTENTS];
} m;

#ifndef RING_FUZZ
/* The deterministic stdout case blocks the production serializer at its
 * write seam, after cell_out_drain has released bedrock_lock. */
static struct {
    pthread_mutex_t mutex;
    pthread_cond_t  changed;
    bool            block, entered, resume, waiting;
    uint32_t        wakes;
    uint64_t        bytes;
} stdout_case = {
    .mutex = PTHREAD_MUTEX_INITIALIZER,
    .changed = PTHREAD_COND_INITIALIZER,
};
static struct {
    bool     active, init;
    unsigned step;
} final_output;
#endif

static _Noreturn void fail(const char* what, int line) {
    fprintf(stderr, "ringtest: seed %u, byte %zu, line %d: %s\n", m.seed, m.at, line, what);
    abort();
}

/* A check of bedrock/cap.c's own failed: where the run was. */
static void core_failed(void) {
    fprintf(stderr, "ringtest: seed %u, byte %zu: a check of the core's failed\n", m.seed, m.at);
}
#define CHECK(expr) ((expr) ? (void)0 : fail(#expr, __LINE__))

/* The arguments and answer of the core's rights check, after lookup
 * but before a clone needs room. Keep the seed and byte for replay. */
static bool trace_clones;

void host_clone_decision(uint32_t kind, uint32_t held, uint64_t requested, bool allowed) {
    if (trace_clones)
        CHECK(
            printf(
                "%u %zu %u %u %" PRIu64 " %u\n",
                m.seed,
                m.at,
                kind,
                held,
                requested,
                (unsigned)allowed)
            > 0);
}

static uint8_t next(void) {
    return m.at < m.size ? m.bytes[m.at++] : 0;
}

static uint64_t next64(void) {
    uint64_t v = 0;
    for (unsigned i = 0; i < 8; i++)
        v |= (uint64_t)next() << (8 * i);
    return v;
}

static uint32_t rnd(void) {
    m.prng ^= m.prng << 13;
    m.prng ^= m.prng >> 17;
    m.prng ^= m.prng << 5;
    return m.prng;
}

static bool live(const struct cell* c) {
    return c->state == CELL_RUNNABLE || c->state == CELL_WAITING;
}

/* ---- bedrock/main.c's part: the table, the states, starts and stops ---------- */

uint64_t             bedrock_start_ns;
struct bedrock_slot* bedrock_chunks[BEDROCK_CHUNKS_MAX];
uint32_t             bedrock_cell_count;
struct cell*         bedrock_display_holder;
struct cell*         bedrock_input_holder;
struct cell*         bedrock_replicator_cell;
struct cell*         bedrock_init_cell; /* NULL: the bare form, where nobody hears an exit */

_Noreturn void bedrock_die(const char* msg) {
    fprintf(stderr, "bedrock: %s\n", msg);
    fail("bedrock_die", 0);
}

_Noreturn void bedrock_exit(int64_t code) {
#ifndef RING_FUZZ
    if (final_output.active && final_output.init) {
        CHECK(code == BEDROCK_EXIT_CELL_DEAD && final_output.step == 4);
        longjmp(m.halted, 1);
    }
#endif
    (void)code;
    fail("bedrock_exit", 0);
}

void bedrock_init_dead(void) {
#ifndef RING_FUZZ
    if (final_output.active && final_output.init) {
        CHECK(final_output.step == 3);
        final_output.step++;
        return;
    }
#endif
    fail("bedrock_init_dead with no init", 0);
}

/* INSTANCE_HALT ends the run from inside an op: back to run, which ends the world. */
_Noreturn void bedrock_halt(int again) {
    (void)again;
    cell_handoff_off();
    if (m.peer)
        longjmp(m.peer_halted, 1); /* finish the interrupted call before teardown */
    longjmp(m.halted, 1);
}

uint64_t bedrock_now_ns(void) {
    return m.clock += 1000;
}

uint64_t bedrock_wall_ns(void) {
    return UINT64_C(1700000000000000000) + bedrock_now_ns();
}

uint64_t bedrock_thread(void) {
    return m.thread == NO_THREAD ? 0 : (uint64_t)1 + m.thread;
}

static uint32_t* state_count(enum cell_state state) {
    return state == CELL_RUNNABLE ? &m.runnable : state == CELL_WAITING ? &m.waiting : NULL;
}

void bedrock_cell_state_set(struct cell* c, enum cell_state state) {
    CHECK(bedrock_locked() && !c->pause_parked);
    uint32_t* from = state_count(c->state);
    uint32_t* to = state_count(state);
    if (from != NULL) {
        CHECK(*from != 0);
        (*from)--;
    }
    if (to != NULL)
        (*to)++;
    if ((from == NULL) != (to == NULL)) {
        struct share* share = &bedrock_cell_slot(c->charged)->share;
        CHECK(to != NULL || share->cells != 0);
        if (to != NULL)
            share_add(share, SHARE_CELLS, 1);
        else
            share_sub(share, SHARE_CELLS, 1);
    }
    c->state = state;
}

void bedrock_cell_park(struct cell* c, bool parked) {
    CHECK(bedrock_locked() && c->pause_parked != parked && c->state == CELL_RUNNABLE);
    CHECK(!parked || c->paused);
    CHECK(parked || m.parked != 0);
    m.parked = parked ? m.parked + 1 : m.parked - 1;
    c->pause_parked = parked;
    CHECK(m.parked <= m.runnable);
}

void bedrock_cell_stopped(void) {}
bool bedrock_reclaim_batch(uint64_t* idle) {
    (void)idle;
    return false; /* no background reclamation */
}

void bedrock_thread_policy(struct cell* c) {
    (void)c;
}

void bedrock_queue_left(uint32_t endpoint) {
    (void)endpoint;
}

void bedrock_cell_exited(struct cell* c, int64_t code, uint32_t fault) {
    CHECK(c->state == CELL_DONE && !c->exit_owed && c->exit_code == code);
    CHECK((fault != 0) == (code == SYS_EXIT_FAULTED));
    CHECK(c->line_len == 0 && c->output_len == 0);
}

int64_t bedrock_cell_stop(uint64_t index) {
    CHECK(bedrock_locked());
    if (index >= bedrock_cell_count)
        return SYS_E_INVALID;
    struct cell* c = bedrock_cell(index);
    if (!live(c) || c->stopping || c == bedrock_init_cell)
        return SYS_E_INVALID;
    c->stopping = 1;
    if (c->pause_parked)
        bedrock_cell_park(c, false);
    if (c->state == CELL_WAITING) {
        bedrock_cell_state_set(c, CELL_RUNNABLE);
        cell_wake(c);
    } else {
        cell_kick(c);
        if (c->paused)
            cell_wake(c);
    }
    return 0;
}

static bool slot_held(const struct cell* c) {
    const struct share* s = &c->share;
    return s->cells != 0 || s->bytes != 0 || s->queues != 0 || s->objects > 1 || s->below != 0;
}

/* The slot's thread, made at the first start into it (bedrock/main.c,
 * slot_thread): SYS_E_FULL when the host refuses one, with nothing made. */
static int64_t slot_thread(struct cell* c) {
    return c->has_thread ? 0 : cell_thread_start(c);
}

/* The lowest free slot, for a root one whose share nothing holds and
 * has room, at the root's limit, for need bytes: its megabyte, its
 * blocks past the first and the objects that come with it (bedrock/main.c,
 * free_slot). */
static int64_t free_slot(bool root, uint64_t need, uint64_t most) {
    for (uint32_t i = 0; i < CELLS; i++) {
        const struct cell* c = bedrock_cell(i);
        if (c->state != CELL_FREE)
            continue;
        if (!root || (!slot_held(c) && need <= most && share_held(&c->share) <= most - need))
            return i;
    }
    return SYS_E_FULL;
}

static void other_tasks(void);

/* bedrock/main.c, bedrock_root_charge: the model has no blob table. */
uint64_t bedrock_root_charge(const struct cell_spawn* d) {
    return objects_charge(1 + (uint32_t)d->heap->charged + (uint32_t)d->store->charged);
}

/* A root (bedrock/main.c, root_admit and root_install): its slot, room in the
 * slot's share for the objects that come with it, its Cell object and the
 * heap and store its starter paid for (start_objects; the model has no
 * blob table), its RAM, its thread and its image, in the slot's share, a
 * top (bedrock/main.c, root_admit); then its spaces and endpoints, and the
 * Cell object charged to its own slot's share. */
static int64_t spawn_root(struct cell* parent, const struct cell_spawn* d) {
    const struct sys_cell_spawn* a = d->root;
    uint32_t                     flags = 0;
    uint32_t                     blocks = cell_root_blocks(d, &flags);
    if (blocks == 0)
        return SYS_E_INVALID;
    /* What the spawn names, or its spawner's own limit (bedrock/main.c, root_admit) */
    uint32_t limit =
        a->ram_share != 0
            ? (uint32_t)(a->ram_share / SYS_BLOCK_SIZE)
            : cell_ram_limit(cell_share(parent));
    uint64_t most = (uint64_t)limit * SYS_BLOCK_SIZE;
    uint64_t need =
        (uint64_t)(blocks > SYS_RAM_START_LEAST ? blocks - SYS_RAM_START_LEAST : 0) * SYS_BLOCK_SIZE
        + BEDROCK_CELL_RAM + bedrock_root_charge(d);
    int64_t index;
    if (a->slot == SYS_CELL_ANY)
        index = free_slot(true, need, most);
    else if (a->slot >= CELLS)
        index = a->slot == CELLS ? SYS_E_FULL : SYS_E_INVALID;
    else if (bedrock_cell(a->slot)->state != CELL_FREE)
        index = SYS_E_INVALID;
    else
        index = slot_held(bedrock_cell(a->slot)) ? SYS_E_FULL : (int64_t)a->slot;
    if (index < 0)
        return index;
    struct cell* c = bedrock_cell((uint64_t)index);
    if (!objects_room(NULL, 1))
        return SYS_E_FULL; /* an entry for its Cell object */
    uint64_t bytes;        /* with the cell, the objects that come to its share */
    if (cell_ram_start_room(blocks, &c->share, NULL, limit, bedrock_root_charge(d), &bytes) < 0
        || !room_try(bytes + BEDROCK_CELL_RAM, ROOM_CELL, d->retry))
        return SYS_E_FULL;
    int64_t r = slot_thread(c);
    if (r < 0)
        return r;
    other_tasks(); /* between the read of the binary's words and its copy */
    struct cell_entry entry = d->entry;
    entry.one_writer = flags != 0;
    r = cell_prepare(c, c->index, d->binary, a->size, blocks, entry, a->name, parent);
    if (r < 0)
        return r;
    share_limit_set(&c->share, limit);
    memcpy(c->spawn_root, a->spawn_root, sizeof c->spawn_root);
    cell_set_heap(c, cell_cap_move(parent, d->heap, c));
    cell_set_store(c, cell_cap_move(parent, d->store, c));
    if (d->payload)
        cell_first_message(c, d->payload, d->size, d->caps, d->ncaps);
    if (d->boot != NULL)
        cell_set_boot_cap(c, cell_endpoint_enter(c, d->boot));
    if (d->sync != NULL)
        cell_set_sync(c, cell_endpoint_enter(c, d->sync));
    c->client = (a->flags & SYS_CELL_CLIENT) != 0;
    c->one_writer = flags != 0;
    if ((a->flags & SYS_CELL_DISCARD) != 0)
        cell_set_discard(c);
    CHECK(c->charged == c->index);
    int64_t object = object_create_cell(c->index, c->incarnation, c->index, &c->share);
    CHECK(object >= 0);
    c->cell_object = (uint32_t)object;
    cell_wake(c);
    return object;
}

int64_t bedrock_boot_program(uint32_t memory, uint64_t size) {
    (void)memory;
    (void)size;
    return 0;
}

/* This test host has no Source or verified installation. */
int64_t bedrock_request_program(struct cell* c, const struct sys_program_key* key) {
    (void)c;
    (void)key;
    return SYS_E_INVALID;
}

int64_t bedrock_cell_spawn(struct cell* parent, const struct cell_spawn* d) {
    CHECK(bedrock_locked() && d->entry.program == NULL); /* the catalog is empty */
    if (d->root != NULL)
        return spawn_root(parent, d);
    struct cell_entry entry = d->entry;
    const char*       word = d->word;
    if (word != NULL && parent->unnamed)
        return SYS_E_INVALID;
    char name[SYS_BOOT_PATH_MAX];
    int  n = word != NULL ? snprintf(name, sizeof name, "%s.%s", parent->path, word)
                          : snprintf(name, sizeof name, "%s#%" PRIu64, parent->path, entry.index);
    if (n < 0 || n >= SYS_BOOT_PATH_MAX)
        return SYS_E_INVALID;
    struct share* share = cell_share(parent);
    if (!objects_room(NULL, 1))
        return SYS_E_FULL; /* an entry for its Cell object */
    int64_t index = free_slot(false, 0, 0);
    if (index < 0)
        return index;
    uint64_t bytes; /* with the cell, its Cell object on the spawner's share */
    if (cell_ram_start_room(
            parent->ram_start,
            share,
            share->parent,
            cell_ram_limit(share),
            objects_charge(1),
            &bytes)
            < 0
        || !room_try(bytes + BEDROCK_CELL_RAM, ROOM_CELL, d->retry))
        return SYS_E_FULL;
    struct cell* c = bedrock_cell((uint64_t)index);
    int64_t      r = slot_thread(c);
    if (r < 0)
        return r;
    entry.assets = parent->assets;
    r = cell_prepare(
        c,
        c->index,
        parent->binary_object,
        parent->binary_size,
        parent->ram_start,
        entry,
        name,
        parent);
    if (r < 0)
        return r;
    /* One share for a cell and all it spawns: the spawner's. */
    CHECK(c->charged == c->index && c->state == CELL_RUNNABLE && c->share.cells != 0);
    share_sub(&c->share, SHARE_CELLS, 1);
    cell_ram_recharge(c, &c->share, share);
    c->charged = parent->charged;
    share_add(share, SHARE_CELLS, 1);
    c->unnamed = word == NULL;
    c->named = word != NULL;
    c->one_writer = entry.one_writer;
    cell_set_entry(c, entry.index);
    if (parent->discard)
        cell_set_discard(c);
    if (d->binding != CELL_NO_OBJECT)
        cell_set_binding(c, d->binding);
    cell_first_message(c, d->payload, d->size, d->caps, d->ncaps);
    int64_t object = object_create_cell(c->index, c->incarnation, parent->charged, share);
    CHECK(object >= 0);
    c->cell_object = (uint32_t)object;
    cell_wake(c);
    return object;
}

/* ---- bedrock/task.c's part: a task, its grants and its exits ----------------- */

static struct cell* cell_of(const struct vm* vm) {
    return (struct cell*)(void*)((char*)(uintptr_t)vm - offsetof(struct cell, vm));
}

/* linux/task-map.h, garden_task_range: the file offset is the host
 * address (bedrock/task_mem.c). Keep it and prot even across a partial trim. */
static void grant_add(uint32_t i, struct grant g) {
    CHECK(m.ngrants[i] < GRANTS && g.va && g.size && g.size <= UINT64_MAX - g.va);
    CHECK(g.host && (g.va | g.size | (uintptr_t)g.host) % SYS_PAGE_SIZE == 0);
    m.grants[i][m.ngrants[i]++] = g;
}

static struct grant* grant_at(uint32_t slot, uint64_t va) {
    for (uint32_t i = 0; i < m.ngrants[slot]; i++)
        if (m.grants[slot][i].va == va)
            return &m.grants[slot][i];
    return NULL;
}

/* Linux UAPI asm-generic/mman-common.h: PROT_READ, PROT_WRITE, PROT_EXEC.
 * The host sees the pages, not the handle. Bind each window to its handle
 * (generation included) the first time it appears. A later handle for the
 * same object cannot justify an old grant. */
static void check_window(
    struct cell* c, uint64_t va, const uint8_t* host, uint64_t size, int prot, uint64_t handle) {
    CHECK(va >= SYS_WINDOW_IPA && va % SYS_MAP_ALIGN == 0);
    CHECK(va <= c->window_next);
    struct grant* g = grant_at(c->index, va);
    CHECK(g && g->host == host && g->prot == prot && g->size <= c->window_next - va);
    CHECK(g->size % SYS_MAP_ALIGN == 0 && g->size >= size && g->size - size < SYS_MAP_ALIGN);
    CHECK(!g->handle || g->handle == handle);
    g->handle = handle;
}

static void check_windows(struct cell* c, uint32_t windows) {
    uint32_t maps = 0, large = 0, revoked = 0;
    uint64_t display = 0;
    CHECK(c->window_next <= SYS_WINDOW_IPA + SYS_WINDOW_SIZE);
    for (uint32_t s = 1; s < c->caps.top; s++) {
        const struct cap* k = &c->caps.slots[s];
        if (!k->generation)
            continue;
        const struct object* o = object_at(k->object);
        uint64_t             h = SYS_HANDLE(k->generation, s);
        if (o->kind == SYS_OBJ_DISPLAY && !k->dormant && (k->rights & SYS_RIGHT_WRITE))
            display = h;
        if (o->kind != SYS_OBJ_MEMORY)
            continue;
        CHECK(!k->unmapped || (k->mapped_ipa && o->mapping && (c->vm_busy || c->stopping)));
        if (!k->mapped_ipa)
            continue;
        CHECK(!k->dormant && (k->rights & SYS_RIGHT_READ));
        maps++;
        large += o->mapping != NULL;
        if (k->unmapped) {
            revoked++;
            continue;
        }
        int prot = (k->rights & SYS_RIGHT_WRITE) ? 3 : 1;
        check_window(c, k->mapped_ipa, o->host, o->size, prot, h);
    }
    for (uint32_t b = 0; b < 2; b++) {
        if (!c->display_ipa[b])
            continue;
        CHECK(display && bedrock_display_holder == c);
        check_window(c, c->display_ipa[b], display_buffer(b), display_buffer_size(), 3, display);
        maps++;
    }
    CHECK(maps == c->memory_maps && large == c->large_maps);
    CHECK(windows == maps - revoked); /* no other grant survives a close, move or loan */
}

/* Both live and snapshot frames can be evicted.
 * A busy task cannot run until the old grant
 * of an unsettled window is replaced or revoked. */
static void check_spaces(struct cell* c, uint32_t grants) {
    CHECK(c->space_window_top <= SYS_SPACE_WINDOWS);
    uint32_t count = 0;
    bool     unsettled = false;
    for (uint32_t i = 0; i < c->space_window_top; i++) {
        const struct window* w = &c->windows[i];
        if (w->space == UINT32_MAX)
            continue;
        CHECK(w->cap && w->cap < c->caps.top);
        const struct cap* k = &c->caps.slots[w->cap];
        CHECK(k->generation && !k->dormant);
        const struct object* o = object_at(k->object);
        CHECK(o->kind == SYS_OBJ_SPACE && o->space == w->space);
        uint64_t id[2], blocks, generation, flags;
        store_space_info(w->space, id, &blocks, &generation, &flags);
        CHECK(w->index < blocks);
        uint64_t h = SYS_HANDLE(k->generation, w->cap);
        bool     snapshot = w->pin != NULL;
        bool     open = (w->flags & WINDOW_OPEN) && !o->freeze;
        CHECK((k->rights & SYS_RIGHT_SNAPSHOT) ? snapshot : (k->rights & SYS_RIGHT_READ));
        CHECK(!!(w->flags & WINDOW_WRITABLE) == (!snapshot && !!(k->rights & SYS_RIGHT_WRITE)));
        CHECK(!open || (w->flags & WINDOW_WRITABLE));
        CHECK(w->va % SYS_BLOCK_SIZE == 0);
        CHECK(
            (h == c->heap_handle && w->index < SYS_HEAP_BLOCKS_MAX
             && w->va == SYS_HEAP_VA + w->index * SYS_BLOCK_SIZE)
            || w->va - SYS_SPACE_VA < SYS_SPACE_SLOTS * SYS_BLOCK_SIZE
            || w->va - SYS_EXTENT_VA < SYS_EXTENT_BLOCKS * SYS_BLOCK_SIZE);
        struct grant* g = grant_at(c->index, w->va);
        CHECK(!!g == !!(w->flags & WINDOW_SLOT));
        if (g) {
            CHECK(g->size == SYS_BLOCK_SIZE && (!g->handle || g->handle == h));
            CHECK(g->prot == 1 || (g->prot == 3 && (w->flags & WINDOW_WRITABLE)));
            g->handle = h;
            count++;
        }
        if (w->flags & WINDOW_UNSETTLED) {
            CHECK(c->vm_busy && c->vm.stopped);
            unsettled = true;
            if (w->unit != UINT32_MAX)
                CHECK(space_window_pages(w));
            continue;
        }
        if (w->unit == UINT32_MAX) {
            CHECK(!g && !open);
        } else if (!g) {
            CHECK(c->stopping); /* host refused the grant */
        } else {
            CHECK(g->prot == (open ? 3 : 1) && g->host == space_window_pages(w));
        }
    }
    CHECK(unsettled == c->windows_unsettled && count == grants);
}

/* Memory and RAM both reserve extents. Bind a RAM reservation to its
 * cell until release, even if task_map refuses its first unit. */
static void extent_change(uint8_t* base, uint64_t size, bool added) {
    if (added) {
        CHECK(m.nextents < EXTENTS);
        m.extents[m.nextents++] = (struct extent){ .base = base, .size = size };
        return;
    }
    for (uint32_t i = 0; i < m.nextents; i++) {
        const struct extent* x = &m.extents[i];
        if (x->base != base)
            continue;
        CHECK(x->size == size);
        if (x->owner) {
            CHECK(x->owner->incarnation == x->incarnation && x->owner->state == CELL_DONE);
            CHECK(!m.ngrants[x->owner->index]);
        }
        m.extents[i] = m.extents[--m.nextents];
        return;
    }
    CHECK(false);
}

/* One reservation per step of the ABI unit table beyond the slot's.
 * On first sight, protect the entire extent before allowing any access. */
static void check_extent(struct cell* c, uint32_t e) {
    uint32_t first = e * SYS_RAM_UNIT_STEP;
    uint64_t end =
        e + 1 == CELL_RAM_EXTENTS
            ? SYS_CELL_RAM_SIZE
            : sys_ram_unit_offset(first + SYS_RAM_UNIT_STEP);
    uint32_t i = 0;
    while (i < m.nextents && m.extents[i].base != c->ram_extent[e])
        i++;
    CHECK(i < m.nextents);
    struct extent* x = &m.extents[i];
    CHECK(x->size == end - sys_ram_unit_offset(first));
    if (!x->owner) {
        CHECK(c->ram_next == first && mprotect(x->base, x->size, PROT_NONE) == 0);
        x->owner = c;
        x->incarnation = c->incarnation;
    }
    CHECK(x->owner == c && x->incarnation == c->incarnation);
}

/* Validate the range before mprotect, and again while it is live. */
static void check_ram_unit(const struct cell* c, const struct grant* g) {
    uint64_t off = g->va - SYS_CELL_RAM_IPA;
    uint32_t u = sys_ram_unit_of(off);
    CHECK(u != SYS_RAM_BLOCKS_MAX && off == sys_ram_unit_offset(u));
    CHECK(g->prot == 3 && g->size == sys_ram_unit_size(u));
    uint32_t       e = u / SYS_RAM_UNIT_STEP;
    const uint8_t* base = e ? c->ram_extent[e] : c->ram;
    CHECK(base && g->host == base + (off - sys_ram_unit_offset(e * SYS_RAM_UNIT_STEP)));
}

/* Find the private RAM grant backing this stack alias. The start can
 * span many units, but an alias must fit within one. */
static void check_stack_backing(const struct cell* c, const struct grant* g) {
    for (uint32_t i = 0; i < m.ngrants[c->index]; i++) {
        const struct grant* r = &m.grants[c->index][i];
        if (r->va < SYS_CELL_RAM_IPA + c->ram_shared || r->va >= SYS_CELL_RAM_END
            || r->va == SYS_STACK_BOTTOM)
            continue;
        uint64_t delta = (uintptr_t)g->host - (uintptr_t)r->host;
        if (delta >= r->size)
            continue;
        uint64_t off = r->va - SYS_CELL_RAM_IPA + delta;
        uint32_t u = sys_ram_unit_of(off);
        CHECK(g->size <= r->size - delta);
        CHECK(g->size <= sys_ram_unit_size(u) - (off - sys_ram_unit_offset(u)));
        return;
    }
    CHECK(false);
}

/* The page tables that the live aliases of c's data stacks need, counted
 * from the grants: each level's table for every range that has one. */
static uint32_t check_stack_tables(const struct cell* c) {
    uint32_t n = 0;
    for (uint64_t range = SYS_BLOCK_SIZE; range <= 512ull * 512 * SYS_BLOCK_SIZE; range *= 512) {
        static uint64_t seen[GRANTS * 2];
        uint32_t        count = 0;
        for (uint32_t i = 0; i < m.ngrants[c->index]; i++) {
            const struct grant* g = &m.grants[c->index][i];
            if (g->va < SYS_DATA_STACK_VA || g->va >= SYS_HEAP_VA)
                continue;
            for (uint64_t at = g->va / range; at <= (g->va + g->size - 1) / range; at++) {
                uint32_t j = 0;
                while (j < count && seen[j] != at)
                    j++;
                if (j == count) {
                    CHECK(count < sizeof seen / sizeof *seen);
                    seen[count++] = at;
                }
            }
        }
        n += count;
    }
    return n;
}

/* Grants do not overlap, so checking containment and the byte totals
 * also checks for holes. The boot block is separate even after growth. */
static void check_grants(struct cell* c) {
    for (uint32_t e = 1; e < CELL_RAM_EXTENTS; e++) {
        uint32_t first = e * SYS_RAM_UNIT_STEP;
        CHECK(c->ram_extent[e] == c->ram_extent_map[e]); /* same address on this host */
        if (c->ram_extent[e]) {
            CHECK(
                c->state != CELL_FREE
                && (c->ram_next > first || (c->ram_next == first && c->ram_refused)));
            check_extent(c, e);
        } else {
            CHECK(c->ram_next <= first);
        }
    }
    uint32_t n = m.ngrants[c->index];
    if (!live(c) || c->vm.reaped) {
        CHECK(n == 0);
        return;
    }
    CHECK(c->vm_made && c->incarnation == m.incarnation[c->index]);
    CHECK(c->ram_start >= SYS_RAM_START_LEAST && c->ram_start <= SYS_RAM_BLOCKS_MAX);
    CHECK(c->ram_start <= c->ram_next && c->ram_next <= SYS_RAM_UNITS);
    CHECK(c->ram_next != SYS_RAM_BLOCKS_MAX);
    uint64_t end = sys_ram_unit_offset(c->ram_next);
    uint64_t ram = end - (c->ram_next > SYS_RAM_BLOCKS_MAX ? SYS_BLOCK_SIZE : 0);
    CHECK(ram == ((uint64_t)c->ram_blocks + SYS_RAM_START_LEAST) * SYS_BLOCK_SIZE);
    CHECK(c->ram_owed == (uint64_t)c->ram_blocks * SYS_BLOCK_SIZE);
    uint64_t start = (uint64_t)c->ram_start * SYS_BLOCK_SIZE;
    uint64_t bytes = 0, stack = 0;
    uint32_t windows = 0, spaces = 0;
    for (uint32_t i = 0; i < n; i++) {
        const struct grant* g = &m.grants[c->index][i];
        uint64_t            off = g->va - SYS_CELL_RAM_IPA;
        if (off < c->ram_shared) {
            const struct object* o = object_at(c->binary_object);
            CHECK(o->kind == SYS_OBJ_MEMORY && !o->writers && c->ram_shared <= o->size);
            CHECK(off == 0 && g->size == c->ram_shared && g->host == o->host && g->prot == 5);
        } else if (off < start) {
            CHECK(g->host == c->ram + off && g->size <= start - off && g->prot == 7);
        } else if (g->va == SYS_STACK_BOTTOM) {
            CHECK(g->host == c->ram + off && g->size == SYS_BOOT_END - g->va && g->prot == 3);
        } else if (off < end) {
            check_ram_unit(c, g);
        } else if (g->va - SYS_WINDOW_IPA < SYS_WINDOW_SIZE) {
            windows++;
            continue;
        } else if (g->va >= SYS_HEAP_VA) {
            spaces++;
            continue;
        } else {
            uint64_t delta = g->va - SYS_DATA_STACK_VA;
            uint64_t at = delta % SYS_DATA_STACK_STRIDE;
            CHECK(delta / SYS_DATA_STACK_STRIDE < SYS_DATA_STACKS_MAX && at < SYS_DATA_STACK_SIZE);
            CHECK(g->prot == 3 && g->size <= SYS_DATA_STACK_SIZE - at);
            check_stack_backing(c, g);
            stack += g->size;
            continue;
        }
        bytes += g->size;
    }
    CHECK(bytes == ram + SYS_BOOT_END - SYS_STACK_BOTTOM);
    CHECK(stack == c->stack_pages * SYS_PAGE_SIZE);
    uint32_t tables = check_stack_tables(c);
    CHECK(tables <= c->stack_tables && c->stack_tables <= 3 * c->stack_pages);
    check_windows(c, windows);
    check_spaces(c, spaces);
}

void host_check_grants(void) {
    for (uint32_t i = 0; i < CELLS; i++)
        check_grants(bedrock_cell(i));
}

int64_t vm_ram_alloc(uint64_t size, uint8_t** host, struct vm_refusal* why) {
    void* p = MAP_FAILED;
    if (!host_refused())
        p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
    if (p == MAP_FAILED) {
        *why = (struct vm_refusal){ VM_PART_RAM, "mmap of a cell's RAM", -ENOMEM };
        return -1;
    }
    *host = p;
    return 0;
}

/* A sealed task with its first grants. From here Bedrock reaches the RAM only
 * where the task was granted it: the rest is no access. */
int64_t vm_make(
    struct vm*               vm,
    const struct vm_runtime* runtime,
    const struct vm_region*  regions,
    uint32_t                 count,
    uint64_t                 pc,
    uint64_t                 x0,
    struct vm_refusal*       why) {
    struct cell* c = cell_of(vm);
    CHECK(!runtime);
    CHECK(count == 2 + (c->ram_shared != 0) && pc == SYS_CELL_ENTRY_IPA && x0 == SYS_BOOT_INFO_IPA);
    if (host_refused()) {
        *why = (struct vm_refusal){ VM_PART_TASK, "clone for a cell", -ENOMEM };
        return -1;
    }
    CHECK(mprotect(c->ram, CELL_RAM_OWN, PROT_NONE) == 0);
    CHECK(m.ngrants[c->index] == 0); /* the old task left nothing for this one */
    for (uint32_t i = 0; i < m.nextents; i++)
        CHECK(m.extents[i].owner != c);
    m.incarnation[c->index] = c->incarnation + 1; /* fresh_state follows vm_make */
    for (uint32_t i = 0; i < count; i++) {
        /* The binary's shared pages are the object's: Bedrock's view of them
         * stays read-only (vm_view), so that a write of Bedrock's there ends
         * the test. */
        bool shared = i == 0 && c->ram_shared != 0;
        CHECK(!shared || (regions[i].size == c->ram_shared && regions[i].prot == 5));
        CHECK(
            mprotect(
                shared ? c->ram : regions[i].host,
                regions[i].size,
                shared ? PROT_READ : PROT_READ | PROT_WRITE)
            == 0);
        const struct vm_region* r = &regions[i];
        if (i)
            CHECK(r->ipa >= regions[i - 1].ipa + regions[i - 1].size);
        grant_add(c->index, (struct grant){ r->ipa, r->size, r->host, r->prot, 0 });
    }
    *vm = (struct vm){
        .pid = 1,
        .pidfd = (int)c->index,
        .seal = -1,
        .listener = -1,
        .interrupt = -1,
        .stopped = 1,
        .reply = 1
    };
    return 0;
}

void vm_refusal_print(const struct vm_refusal* why) {
    (void)why;
}

/* bedrock/task_mem.c: nothing to sync in the model, which executes no cell. */
void vm_code_sync(const uint8_t* at, uint64_t size) {
    (void)at;
    (void)size;
}

/* bedrock/task_mem.c: the model shares, as a PIPT host does. */
const uint8_t vm_runtime_id[32] = { 1 };
bool          vm_runtime_room(const uint8_t id[32]) {
    (void)id;
    return false; /* No alternate executable backing in the host model. */
}
bool vm_code_shareable(void) {
    return true;
}

/* bedrock/task_mem.c: the object's bytes, read-only, in place of the slot's
 * own pages, a copy here, the model's RAM being private memory; or the
 * slot's own again, which no one wrote under the view: zero. */
int64_t vm_view(uint8_t* at, uint64_t size, const uint8_t* source) {
    if (source != NULL && host_refused())
        return -ENOMEM;
    CHECK(host_discard(at, size) == 0);
    if (source != NULL) {
        memcpy(at, source, size);
        CHECK(mprotect(at, size, PROT_READ) == 0);
    }
    return 0;
}

static void grant_peer(struct cell* c, struct sys_slot op, int64_t expected);

void vm_reap(struct vm* vm) {
    if (m.reap_result) {
        int64_t result = m.reap_result;
        m.reap_result = 0;
        grant_peer(cell_of(vm), m.peer_op, result);
    }
    if (vm->pid > 0 && !vm->reaped) {
        vm->reaped = 1;
        m.ngrants[cell_of(vm)->index] = 0;
    }
}

void vm_destroy(struct vm* vm) {
    vm_reap(vm);
    *vm = (struct vm){ .seal = -1, .listener = -1, .interrupt = -1, .pidfd = -1 };
}

void vm_kick(struct vm* vm) {
    vm->kicked = 1;
}

void vm_unkick(struct vm* vm) {
    vm->kicked = 0;
}

void vm_deny_fault(struct vm* vm) {
    CHECK(vm->stopped && vm->reply == 1);
    vm->reply = 2;
}

/* linux/task-map.inc: MAP_FIXED_NOREPLACE, so a range that meets a grant
 * is refused; 1 for a task that has exited. A unit of RAM becomes memory
 * Bedrock can reach. */
int64_t task_map(int pidfd, uint64_t va, uint64_t size, const uint8_t* host, int prot) {
    uint32_t i = (uint32_t)pidfd;
    CHECK(i < CELLS && size != 0 && va % SYS_PAGE_SIZE == 0 && size % SYS_PAGE_SIZE == 0);
    struct cell* c = bedrock_cell(i);
    CHECK(va < SYS_HEAP_VA || !c->vm_busy);
    if (c->vm.reaped)
        return 1;
    struct grant grant = { va, size, host, prot, 0 };
    bool         ram = va >= SYS_CELL_RAM_IPA && va < SYS_CELL_RAM_END;
    if (ram) {
        uint32_t u = sys_ram_unit_of(va - SYS_CELL_RAM_IPA);
        CHECK(c->ram_next == u);
        if (va >= SYS_BOOT_END)
            check_extent(c, u / SYS_RAM_UNIT_STEP);
        check_ram_unit(c, &grant);
    }
    if (host_refused())
        return TASK_E_NOMEM;
    for (uint32_t g = 0; g < m.ngrants[i]; g++) {
        const struct grant* k = &m.grants[i][g];
        if (va < k->va + k->size && k->va < va + size)
            return -EEXIST;
    }
    grant_add(i, grant);
    if (ram) {
        if (!m.mailbox && va >= SYS_BOOT_END)
            m.mixed_ram++;
        CHECK(mprotect((void*)(uintptr_t)host, size, PROT_READ | PROT_WRITE) == 0);
    }
    return 0;
}

/* The pages of the grants the range meets, each cut to what is left. A
 * revoke the host cannot make ends the task (bedrock/task_mem.c). */
int64_t task_unmap(int pidfd, uint64_t va, uint64_t size) {
    uint32_t i = (uint32_t)pidfd;
    CHECK(i < CELLS && size && size <= UINT64_MAX - va && (va | size) % SYS_PAGE_SIZE == 0);
    struct cell* c = bedrock_cell(i);
    CHECK(va < SYS_HEAP_VA || !c->vm_busy);
    if (m.unmap_at && --m.unmap_at == 0) {
        grant_peer(c, m.peer_op, 0);
        if (m.peer_op.op == SYS_OP_SPACE_PREPARE || m.peer_op.op == SYS_OP_SPACE_DISCARD)
            CHECK(c->windows_unsettled == m.expect_deferred);
    }
    if (c->vm.reaped)
        return 0;
    if (host_refused()) {
        vm_reap(&c->vm);
        return TASK_E_NOMEM;
    }
    uint64_t end = va + size, pages = 0;
    for (uint32_t g = 0; g < m.ngrants[i];) {
        struct grant k = m.grants[i][g];
        uint64_t     lo = k.va > va ? k.va : va;
        uint64_t     hi = k.va + k.size < end ? k.va + k.size : end;
        if (lo >= hi) {
            g++;
            continue;
        }
        pages += (hi - lo) / SYS_PAGE_SIZE;
        m.grants[i][g] = m.grants[i][--m.ngrants[i]];
        if (lo > k.va) {
            struct grant left = k;
            left.size = lo - k.va;
            grant_add(i, left);
        }
        if (hi < k.va + k.size) {
            k.host += hi - k.va;
            k.size -= hi - k.va;
            k.va = hi;
            grant_add(i, k);
        }
    }
    return (int64_t)pages;
}

static void     task_runs(struct cell* c, struct vm_exit* e);
static void     schedule_peer(void);
static uint64_t wake_by(const struct cell* c);

/* until is the deadline of the WAIT of the cell that lent its thread to
 * the task's, and of no other (bedrock/cell.c, cell_run): the task leaves at it,
 * stopped by the thread, as a kick stops it, when a byte says it ran so
 * long. The clock is then at it. One already reached is not resumed past:
 * the task stays held, as for a kick (bedrock/task.c). */
void vm_run(struct vm* vm, struct vm_exit* e, uint64_t until) {
    CHECK(!bedrock_locked());
    const struct cell* lender = cell_of(vm)->borrower;
    CHECK(until == (lender != NULL ? wake_by(lender) : 0));
    if (lender && host_unlocked)
        schedule_peer(); /* after reading the deadline, before observing a recall */
    *e = (struct vm_exit){ .kind = VM_EXIT_FAILED };
    if (vm->reaped)
        return;
    CHECK(vm->stopped && !cell_of(vm)->vm_busy && !cell_of(vm)->windows_unsettled);
    if (vm->kicked) {
        e->kind = VM_EXIT_INTR;
        return;
    }
    if (until != 0 && bedrock_now_ns() >= until) {
        e->kind = VM_EXIT_INTR;
        return;
    }
    if (m.entering) {
        /* The thread is in this task from here until its next step, which
         * begins with the task's exit. To the core this call is a kick
         * that came to nothing, which it must take at any time. */
        CHECK(m.wait_at[cell_of(vm)->index] != cell_of(vm)->ring_tail + 1);
        m.task[m.thread] = cell_of(vm)->index + 1;
        vm->stopped = 0;
        e->kind = VM_EXIT_INTR;
        return;
    }
    vm->reply = 0;
    vm->stopped = 0;
    if (until != 0 && (m.at_until || (!m.mailbox && next() % 4 == 0))) {
        m.at_until = false;
        m.clock = m.clock > until ? m.clock : until;
        vm->stopped = 1; /* by SIGSTOP: not held in a call */
        e->kind = VM_EXIT_INTR;
        return;
    }
    CHECK(!m.at_until);
    if (m.mailbox && m.fault.addr) {
        *e = m.fault;
        m.fault.addr = 0;
    } else if (m.mailbox) {
        e->kind = m.fault_door ? VM_EXIT_FAULT_CALL : VM_EXIT_DOORBELL;
        m.fault_door = false;
    } else {
        task_runs(cell_of(vm), e);
    }
    if (vm->reaped)
        return;
    vm->stopped = 1;
    vm->reply = 1;
}

/* ---- The host, and the modules A2 leaves outside the core --------------- */

uint32_t host_file_load(const char* path, uint64_t* size, uint64_t max, bool optional) {
    if (optional)
        return UINT32_MAX;
    CHECK(strcmp(path, "model") == 0 && IMAGE <= max);
    int64_t object = object_create_memory(IMAGE, OBJECT_OWNER_BEDROCK, NULL);
    CHECK(object >= 0);
    uint64_t word = SYS_RAM_START_LEAST; /* flags 0: no namespace, any entry */
    memcpy(object_at((uint32_t)object)->host + SYS_BINARY_RAM, &word, sizeof word);
    uint64_t shared = IMAGE / 2; /* its first host page, or four, shared (cell/sys.h) */
    memcpy(object_at((uint32_t)object)->host + SYS_BINARY_SHARED, &shared, sizeof shared);
    uint8_t* id = object_at((uint32_t)object)->host + SYS_BINARY_RUNTIME;
    CHECK(!cell_binary_blocks((uint32_t)object, IMAGE, NULL));
    memcpy(id, vm_runtime_id, sizeof vm_runtime_id);
    *size = IMAGE;
    return (uint32_t)object;
}

int64_t host_random(void* buf, uint64_t n) {
    if (host_refused())
        return -EIO;
    for (uint64_t i = 0; i < n; i++)
        ((uint8_t*)buf)[i] = (uint8_t)rnd();
    return (int64_t)n;
}

/* A clone the host may refuse at any time: one in four here, so that a
 * slot's first start meets it. */
int64_t host_thread_start(struct cell* c) {
    CHECK(!m.threads[c->index]);
    if (!m.booting && (rnd() % 4 == 0 || host_refused()))
        return -ENOMEM;
    m.threads[c->index] = true;
    return (int64_t)1 + c->index;
}

#ifndef RING_FUZZ
static void               resume_commit(void);
static volatile uint32_t* sleeping;
#endif

void host_wake(volatile uint32_t* word) {
#ifndef RING_FUZZ
    if (sleeping == word)
        sleeping = NULL;
#endif
    (void)word; /* the word moved: a step of its thread sees it */
}

int64_t linux_futex_wait(volatile uint32_t* word, uint32_t value) {
#ifndef RING_FUZZ
    CHECK(pthread_mutex_lock(&stdout_case.mutex) == 0);
    stdout_case.waiting = true;
    CHECK(pthread_cond_broadcast(&stdout_case.changed) == 0);
    while (__atomic_load_n(word, __ATOMIC_RELAXED) == value)
        CHECK(pthread_cond_wait(&stdout_case.changed, &stdout_case.mutex) == 0);
    CHECK(pthread_mutex_unlock(&stdout_case.mutex) == 0);
#else
    (void)word;
    (void)value;
    CHECK(false); /* The fuzzer runs one thread. */
#endif
    return 0;
}

int64_t linux_futex_wake(volatile uint32_t* word, uint32_t count) {
    (void)word;
    CHECK(count == 1);
#ifndef RING_FUZZ
    CHECK(pthread_mutex_lock(&stdout_case.mutex) == 0);
    stdout_case.wakes++;
    CHECK(pthread_cond_broadcast(&stdout_case.changed) == 0);
    CHECK(pthread_mutex_unlock(&stdout_case.mutex) == 0);
#else
    CHECK(false);
#endif
    return 0;
}

_Noreturn void print_lock_failed(void) {
    fail("console record futex failed", __LINE__);
}

/* Every byte is read, so that one Bedrock may not reach is a fault here. */
int64_t write_all(int64_t fd, const void* buf, uint64_t n) {
    if (fd == BEDROCK_STDERR) {
        if (!host_quiet)
            fwrite(buf, 1, n, stderr);
        return 0;
    }
    CHECK(fd == BEDROCK_STDOUT);
#ifndef RING_FUZZ
    if (final_output.active) {
        if (n == 6 && memcmp(buf, "prior\n", 6) == 0) {
            CHECK(final_output.init && final_output.step == 0);
        } else {
            CHECK(n == 4 && memcmp(buf, "tail", 4) == 0);
            CHECK(final_output.step == (unsigned)final_output.init);
        }
        final_output.step++;
    }
    CHECK(pthread_mutex_lock(&stdout_case.mutex) == 0);
    if (stdout_case.block) {
        CHECK(!bedrock_locked());
        stdout_case.entered = true;
        stdout_case.bytes = n;
        CHECK(pthread_cond_broadcast(&stdout_case.changed) == 0);
        while (!stdout_case.resume)
            CHECK(pthread_cond_wait(&stdout_case.changed, &stdout_case.mutex) == 0);
        stdout_case.block = false;
    }
    CHECK(pthread_mutex_unlock(&stdout_case.mutex) == 0);
#endif
    volatile uint8_t sum = 0;
    for (uint64_t i = 0; i < n; i++)
        sum = (uint8_t)(sum + ((const uint8_t*)buf)[i]);
    return host_refused() ? -EIO : 0;
}

void print_i64(int64_t fd, int64_t v) {
    (void)fd;
    (void)v;
}

void print_hex(int64_t fd, uint64_t v) {
    (void)fd;
    (void)v;
}

void room_recover(struct cell* c, uint64_t bytes) {
    CHECK(bedrock_locked() && !c->stopping && bytes);
    cell_handoff_off();
    bedrock_batch_break();
}

uint64_t room_up_to(uint64_t least, uint64_t bytes, enum room_use use) {
    (void)least;
    (void)use;
    (void)memory_recount(); /* as room_has does (bedrock/test/host.c) */
    return host_refused() ? 0 : bytes;
}

void room_ram_promise(uint64_t bytes) {
    m.promised += bytes;
}

void room_ram_release(uint64_t bytes) {
    CHECK(m.promised >= bytes);
    m.promised -= bytes;
}

void print_bytes(int64_t fd, const char* bytes, uint64_t n) {
    CHECK(fd == BEDROCK_STDERR && !write_all(fd, bytes, n));
}

void time_zone(struct sys_zone* out) {
    memset(out, 0, sizeof *out);
}

static const struct display_mode mode = { .w = 64, .h = 64, .pitch = 256, .period_ns = 16666667 };
static _Alignas(16384) uint8_t pixels[2][SYS_MAP_ALIGN];
static uint64_t frames;

const struct display_mode* display_mode(void) {
    return &mode;
}

uint8_t* display_buffer(uint32_t i) {
    CHECK(i < 2);
    return pixels[i];
}

uint64_t display_buffer_size(void) {
    return SYS_MAP_ALIGN;
}

int display_busy(void) {
    return host_refused();
}

void display_cancel(void) {}

uint64_t display_present(uint32_t i) {
    CHECK(i < 2);
    return ++frames;
}

uint64_t display_frame(uint64_t* when_ns) {
    *when_ns = m.clock;
    return frames;
}

static int32_t pointer[2];

static struct sys_input_caret last_caret;
void                          input_caret(const struct sys_input_caret* r) {
    last_caret = *r;
}

void input_holder_gone(const struct cell* c) {
    (void)c;
}

void input_pointer_set(int32_t x, int32_t y) {
    pointer[0] = x;
    pointer[1] = y;
}

void input_pointer(int32_t* x, int32_t* y) {
    *x = pointer[0];
    *y = pointer[1];
}

static struct input_keys input_modifiers;

static struct sys_input last_input;

void input_inject(struct sys_input* r) {
    input_key_resolve(r, &input_modifiers);
    last_input = *r;
    if (bedrock_input_holder != NULL)
        cell_input(bedrock_input_holder, r);
}

/* The inspector writes whole records into what it is given: all of it
 * here, so that a buffer Bedrock may not reach is a fault. */
static int64_t inspect_fill(uint8_t* dst, uint64_t size) {
    memset(dst, 0, size);
    return 0;
}

int64_t inspect_cells(uint64_t start, uint8_t* dst, uint64_t size) {
    (void)start;
    return inspect_fill(dst, size);
}

int64_t inspect_caps(uint64_t index, uint64_t start, uint8_t* dst, uint64_t size) {
    (void)index;
    (void)start;
    return inspect_fill(dst, size);
}

int64_t inspect_spaces(uint64_t start, uint8_t* dst, uint64_t size, bool raw) {
    (void)raw;
    (void)start;
    return inspect_fill(dst, size);
}

int64_t inspect_display(uint64_t rectangle, uint8_t* dst, uint64_t size) {
    (void)rectangle;
    return inspect_fill(dst, size);
}

/* Model the port ring by its available bytes. The port's endpoint
 * has no RECV and uses only its queue's list of waiters. */
static uint64_t port_space;
static uint32_t bound_port_peer = UINT32_MAX;

uint32_t port_of_endpoint(uint32_t endpoint) {
    return endpoint == bound_port_peer ? PORT_AGENT : PORT_COUNT;
}

int64_t port_send(uint32_t which, const uint8_t* bytes, uint64_t n) {
    CHECK(which == PORT_AGENT && bound_port_peer != UINT32_MAX && bytes && n);
    if (n > port_space)
        return SYS_E_FULL;
    port_space -= n;
    return 0;
}

void port_closed(uint32_t endpoint) {
    if (bound_port_peer != UINT32_MAX && object_at(bound_port_peer)->peer == endpoint) {
        uint32_t peer = bound_port_peer;
        bound_port_peer = UINT32_MAX;
        cell_tell_room(peer);
    }
}

uint32_t port_resume(void) {
    if (!m.port_eof)
        return UINT32_MAX;
    uint32_t endpoint = m.port_eof - 1;
    if (!queue_push(object_queue(endpoint), NULL, 0, NULL, 0, UINT32_MAX, 0, 0))
        return UINT32_MAX;
    m.port_eof = 0;
    return endpoint;
}

int udp_peer(uint32_t object) {
    (void)object;
    return 0;
}

int64_t udp_send(uint32_t object, const uint8_t* bytes, uint64_t size) {
    (void)object;
    (void)bytes;
    (void)size;
    fail("udp_send with no socket", 0);
}

void udp_closed(uint32_t endpoint) {
    (void)endpoint;
}

void udp_resume(void) {}

int clipboard_peer(uint32_t object) {
    (void)object;
    return 0;
}

int64_t clipboard_open(struct cell* c, const struct sys_slot* s) {
    (void)c;
    (void)s;
    return SYS_E_UNSUPPORTED;
}

int64_t clipboard_send(
    struct cell* c, const struct sys_slot* slot, uint32_t peer, const uint8_t* bytes) {
    (void)c;
    (void)slot;
    (void)peer;
    (void)bytes;
    fail("clipboard_send with no clipboard", 0);
}

void clipboard_withdraw(void) {
    fail("clipboard_withdraw with no clipboard", 0);
}

void clipboard_closed(uint32_t endpoint) {
    (void)endpoint;
}

void clipboard_grant_left(struct cell* c, uint64_t handle) {
    (void)c;
    (void)handle;
}

void clipboard_resume(void) {}

/* A Space handle h of c's that c's share pays for from now on. */
static int64_t charged(struct cell* c, int64_t h) {
    CHECK(h > 0);
    cap_charge(cell_share(c), &c->caps.slots[SYS_HANDLE_INDEX((uint64_t)h)]);
    return h;
}

/* A smallest volume with room for exactly one doubling. */
#define MODEL_PAGES (2 * OSTORE_DEVICE_MIN)
void* host_store_open(const char* path, uint64_t hwcap, uint64_t* size, bool* format_empty) {
    (void)path;
    (void)hwcap;
    *format_empty = true;
    static uint8_t* media;
    *size = (uint64_t)MODEL_PAGES * OSTORE_PAGE_SIZE;
    if (!media) {
        int64_t p = host_reserve(*size);
        CHECK(p > 0);
        media = (uint8_t*)(uintptr_t)p;
    } else {
        CHECK(host_discard(media, *size) == 0);
    }
    return media;
}

void ostore_host_read(void* dev, uint64_t page, void* buf, uint64_t pages) {
    CHECK(page <= MODEL_PAGES && pages <= MODEL_PAGES - page);
    m.device_reads++;
    memcpy(buf, (uint8_t*)dev + page * OSTORE_PAGE_SIZE, pages * OSTORE_PAGE_SIZE);
    if (pages
        && (m.corrupt_reads || (page && (page == m.corrupt_node[0] || page == m.corrupt_node[1]))))
        ((uint8_t*)buf)[0] ^= 1;
}

void ostore_host_write(void* dev, uint64_t page, const void* buf, uint64_t pages) {
    CHECK(page <= MODEL_PAGES && pages <= MODEL_PAGES - page);
    memcpy((uint8_t*)dev + page * OSTORE_PAGE_SIZE, buf, pages * OSTORE_PAGE_SIZE);
    if (m.stop_on_write) {
        m.stop_on_write = false;
        CHECK(!bedrock_cell_stop(1));
    }
    if (m.damage_after_write) {
        m.damage_after_write = false;
        m.corrupt_reads = true;
    }
}

void ostore_host_sync(void* dev) {
    (void)dev; /* writes are visible immediately */
}

void store_random_id(uint64_t id[2]) {
    id[0] = ++m.next_id;
    id[1] = 2;
}

int boot_space_is(const uint64_t id[2]) {
    (void)id;
    return 0; /* no boot space */
}

bool table_live(const uint64_t table[2]) {
    (void)table;
    return false; /* no program catalog */
}

uint8_t* host_map_zero(uint64_t size) {
    int64_t p = host_reserve(size);
    return p < 0 ? NULL : (uint8_t*)(uintptr_t)p;
}

/* Size the huge pool one word larger than the small pool. At store
 * open give the edit arena just one host page to exercise refusal. */
static uint64_t startup_room = 2 * 576 * SYS_BLOCK_SIZE;
uint64_t        room_now(void) {
    return startup_room;
}

void room_own(const uint8_t* at, uint64_t size, bool shared) {
    CHECK(at && size && !shared);
}

void room_present(const uint8_t* at, uint64_t size, uint64_t* present) {
    CHECK(at && size == SYS_BLOCK_SIZE);
    memset(present, 0xff, (size / room_page() + 63) / 64 * sizeof *present);
}

/* One worker. Schedule its begin first, then let another cell run
 * during the write. A second waiter can finish the first flush before
 * its caller sleeps, then wait again for its own generation. */
uint32_t bedrock_flush_request(void) {
    CHECK(bedrock_locked());
    if (!m.flushing) {
        m.flushing = store_flush_begin();
        CHECK(m.flushing > store_flushed());
        cell_flush_took();
    }
    return m.flush_count;
}

void bedrock_flush_sleep(uint32_t seen) {
    CHECK(!bedrock_locked());
    if (seen != m.flush_count)
        return;
    CHECK(m.flushing);
    uint32_t caller = m.thread;
    m.thread = NO_THREAD; /* the worker's wake can recall even the waiting thread */
    store_flush_write();
    bedrock_lock();
    CHECK(store_flush_end() == m.flushing);
    cell_flush_ended(m.flushing, CELL_TX_FLUSH);
    m.flushing = 0;
    m.flush_count++;
    bedrock_unlock();
    m.thread = caller;
}

/* A caller of store_flush under the lock can wait for the worker's
 * write and take over its end (bedrock/store.c). */
void host_wait(volatile uint32_t* word, uint32_t value) {
#ifndef RING_FUZZ
    if (!bedrock_locked()) {
        CHECK(!sleeping && *word == value);
        sleeping = word;
        resume_commit();
        CHECK(!sleeping && !*word);
        return;
    }
#endif
    CHECK(bedrock_locked() && m.flushing && *word == value);
    store_flush_write();
    CHECK(*word != value);
}

uint64_t bedrock_flush(void) {
    uint64_t generation = store_flush();
    cell_flush_ended(generation, CELL_TX_NEXT | CELL_TX_FLUSH);
    m.flushing = 0;
    m.flush_count++;
    return generation;
}

void bedrock_flush_later(struct cell* c) {
    c->tx_unflushed |= CELL_TX_NEXT;
}

void bedrock_flush_due(void) {}
void bedrock_walk_due(void) {}

/* ---- The other cells' tasks, which run while Bedrock serves one -------------- */

/* Whether k's task is running while this step goes on: a thread is
 * inside it (thread_step). The stepping thread's own task is out: its
 * exit is what the step began with. */
static bool runs(const struct cell* k) {
    for (uint32_t i = 0; i < CELLS; i++)
        if (m.task[i] == k->index + 1)
            return true;
    return false;
}

/* The slot of h's that a shared entry names, if it still gives h's task a
 * writable Memory object: NULL once the capability left or was lent, or
 * the cell ended. */
static const struct cap* shared_cap(const struct shared* s) {
    const struct cell* h = bedrock_cell(s->cell);
    if (!runs(h) || !live(h) || h->incarnation != s->incarnation || s->slot >= h->caps.top)
        return NULL;
    const struct cap* k = &h->caps.slots[s->slot];
    if (k->generation != s->generation || k->dormant || !(k->rights & SYS_RIGHT_WRITE)
        || object_at(k->object)->kind != SYS_OBJ_MEMORY)
        return NULL;
    return k;
}

/* The Memory objects a running task holds with WRITE: what it may write
 * at any moment through a mapping, whatever Bedrock is reading there. Noted at
 * a step's start, the stepping thread's own task out. */
static void shared_gather(void) {
    m.nshared = 0;
    for (uint32_t i = 0; i < CELLS; i++) {
        const struct cell* c = bedrock_cell(i);
        for (uint32_t slot = 1; runs(c) && slot < c->caps.top && m.nshared < SHARED; slot++) {
            const struct cap* k = &c->caps.slots[slot];
            m.shared[m.nshared] = (struct shared){ i, slot, k->generation, c->incarnation };
            if (k->generation != 0 && shared_cap(&m.shared[m.nshared]) != NULL)
                m.nshared++;
        }
    }
}

/* One write by another task: a bit of such an object, in its first bytes
 * where a binary's words are, if its holder still has it and still runs;
 * or a cell that runs releases an event. The cell being served is stopped
 * and writes nothing. */
static void other_tasks(void) {
    if (m.writes == 0)
        return;
    m.writes--;
    uint32_t r = rnd();
    if (m.nshared != 0 && (r & 3) != 0) {
        const struct cap* k = shared_cap(&m.shared[(r >> 2) % m.nshared]);
        if (k != NULL)
            object_at(k->object)->host[(r >> 8) % 256] ^= (uint8_t)(1u << (r >> 28 & 7));
        return;
    }
    for (uint32_t j = 0; j < CELLS; j++) { /* the first such cell with an event unread */
        struct cell* k = bedrock_cell(((r >> 2) + j) % CELLS);
        if (runs(k) && live(k) && k->ring->cq_tail != k->cq_head) {
            k->ring->cq_tail = k->ring->cq_tail + 1;
            return;
        }
    }
}

/* ---- A task: what a cell writes before it leaves ------------------------ */

static uint64_t out(uint64_t n) {
    n = (n + 15) & ~UINT64_C(15);
    CHECK(n <= SCRATCH_SIZE);
    if (m.scratch + n > SCRATCH_SIZE)
        m.scratch = 0;
    m.scratch += n;
    return SCRATCH_IPA + m.scratch - n;
}

static uint64_t put(struct cell* c, const void* bytes, uint64_t n) {
    uint64_t ipa = out(n);
    memcpy(cell_ram_at(c, ipa), bytes, n);
    return ipa;
}

/* A handle of c's to an object of kind, or to any when it holds none of
 * the kind or kind is 0: the first in use at or after a slot the input
 * picks. 0 for an empty table. */
static uint64_t handle(struct cell* c, uint32_t kind) {
    struct cap_table* t = &c->caps;
    uint32_t          n = t->top - 1, from = next();
    uint64_t          any = 0;
    for (uint32_t j = 0; j < n; j++) {
        struct cap* k = &t->slots[1 + (from + j) % n];
        if (k->generation == 0)
            continue;
        if (kind == 0 || object_at(k->object)->kind == kind)
            return (uint64_t)cap_handle(t, k);
        if (any == 0)
            any = (uint64_t)cap_handle(t, k);
    }
    return any;
}

/* A value an op does not expect where it is put. */
static uint64_t hostile(struct cell* c) {
    switch (next() % 16) {
        case 0: return 0;
        case 1: {
            uint64_t v = next();
            return v << next() % 24;
        }
        case 2:  return UINT64_MAX;
        case 3:  return handle(c, 0);
        case 4:  return handle(c, 0) + (UINT64_C(1) << SYS_HANDLE_INDEX_BITS);
        case 5:  return handle(c, 0) | UINT64_C(1) << 63;
        case 6:  return SYS_CELL_RAM_IPA + next();
        case 7:  return SYS_RING_IPA + (uint64_t)next() * 8;
        case 8:  return SYS_CQ_IPA + (uint64_t)next() * 16;
        case 9:  return SYS_FAULT_SLOT_IPA - 64 + next();
        case 10: return SYS_BOOT_BLOCK_IPA - 128 + next();
        case 11: return SYS_CELL_RAM_IPA + sys_ram_unit_offset(c->ram_next) - 128 + next();
        case 12: return SYS_BOOT_END - 128 + next();
        case 13: return SYS_STACK_BOTTOM - 128 + next();
        case 14: return SYS_WINDOW_IPA + (uint64_t)next() * SYS_PAGE_SIZE;
        default: return next64();
    }
}

/* A binary as a cell writes one into a Memory object it holds with WRITE:
 * the word of its blocks, and flags that declare nothing, one writer, or a
 * table of two namespaces and two entries, the second reading the other
 * name. */
static void image_write(uint8_t* at, uint8_t v) {
    memset(at, 0, 512);
    uint32_t flags = v & 1;
    uint64_t word = 1 + (v >> 1) % 3;
    if ((v & 8) != 0) {
        flags = (uint32_t)(SYS_CELL_RAM_IPA + 64);
        struct sys_namespace_header h = { .count = 2, .entries = 2 };
        struct sys_namespace_access rows[2] = { { v & 1, v & 1 }, { 2 | (v & 1), 0 } };
        memcpy(at + 64, &h, sizeof h);
        memcpy(at + 64 + sizeof h, rows, sizeof rows);
        memcpy(at + 64 + sizeof h + sizeof rows, "other", 6);
    }
    uint64_t shared = (v & 16) != 0 ? IMAGE / 2 : 0; /* shared once its object is frozen */
    memcpy(at + SYS_BINARY_FLAGS, &flags, sizeof flags);
    memcpy(at + SYS_BINARY_RAM, &word, sizeof word);
    memcpy(at + SYS_BINARY_SHARED, &shared, sizeof shared);
    memcpy(at + SYS_BINARY_RUNTIME, vm_runtime_id, sizeof vm_runtime_id);
}

static uint64_t attachments(struct cell* c, uint64_t* count) {
    struct sys_attachment a[SYS_MSG_CAPS + 1];
    uint8_t               pick = next();
    /* None for half, one to three, and now and then the most and one more. */
    uint32_t n =
        pick < 128   ? 0
        : pick < 240 ? 1 + pick % 3u
        : pick < 250 ? SYS_MSG_CAPS
                     : SYS_MSG_CAPS + 1;
    for (uint32_t i = 0; i < n; i++) {
        uint8_t rights = next(), how = next();
        a[i].handle = handle(c, 0);
        a[i].rights = rights < 128 ? SYS_RIGHT_SAME : rights & 127u; /* includes SNAPSHOT */
        a[i].disposition = how < 160 ? SYS_CAP_MOVE : how < 250 ? SYS_CAP_LEND : how;
    }
    *count = n;
    return n != 0 ? put(c, a, n * sizeof a[0]) : 0;
}

/* A CELL_SPAWN's struct: mostly a root's, with the Instance, sometimes a
 * child's, which the empty catalog refuses, and sometimes one of each
 * kind's fields in the other. */
static uint64_t spawn_struct(struct cell* c) {
    struct sys_cell_spawn a = { .binary = handle(c, SYS_OBJ_MEMORY), .size = IMAGE };
    struct cap*           k = cap_lookup(&c->caps, a.binary, SYS_OBJ_MEMORY);
    uint8_t               v = next();
    if (k != NULL && (k->rights & SYS_RIGHT_WRITE) != 0 && object_at(k->object)->size >= IMAGE)
        image_write(object_at(k->object)->host, v); /* a store through its mapping */
    uint8_t pick = next(), kind = next(), rights = next();
    a.instance = kind < 232 ? handle(c, SYS_OBJ_INSTANCE) : 0;
    if ((pick & 1) != 0) {
        a.boot.handle = handle(c, SYS_OBJ_CHANNEL);
        a.boot.rights = rights < 192 ? SYS_RIGHT_SAME : rights & 63u;
        a.boot.disposition = kind % 16 == 15 ? SYS_CAP_LEND : SYS_CAP_MOVE;
    }
    if ((pick & 6) == 6) {
        a.sync.handle = handle(c, SYS_OBJ_CHANNEL);
        a.sync.rights = SYS_RIGHT_SAME;
    }
    a.flags = (pick >> 3) % 4 == 3 ? SYS_CELL_CLIENT | SYS_CELL_DISCARD : 0;
    if (kind % 32 == 7)
        a.flags |= SYS_CELL_CHECK;
    a.slot = (pick & 32) != 0 ? next() % (CELLS + 2) : SYS_CELL_ANY;
    a.ram_share = (uint64_t)(pick >> 6) * 4 * SYS_BLOCK_SIZE;
    a.heap = handle(c, SYS_OBJ_SPACE);
    a.store = handle(c, SYS_OBJ_SPACE);
    if (kind % 64 == 33)
        a.names_count = 1; /* a child's field */
    if (kind >= 248) {     /* a child's alone: its boot endpoint and its word */
        struct sys_attachment boot = a.boot;
        memset(&a, 0, sizeof a);
        a.boot = boot;
        a.slot = SYS_CELL_ANY;
    }
    memcpy(a.name, "started", 8);
    return put(c, &a, sizeof a);
}

static uint64_t input_records(struct cell* c, uint64_t* count) {
    struct sys_input r[4];
    uint32_t         n = 1 + next() % 4;
    memset(r, 0, sizeof r);
    for (uint32_t i = 0; i < n; i++) {
        r[i].kind = 1 + next() % 5;
        r[i].code = next() % 4;
        r[i].value = (int32_t)(next() % 4) - 1;
        r[i].x = next() % 80;
        r[i].y = next() % 80;
    }
    *count = n;
    return put(c, r, n * sizeof r[0]);
}

enum { OP_UNKNOWN = 255 };
/* The ops a task picks from, the common ones more often. EXIT, PANIC and
 * INSTANCE_HALT end a cell or the run, and are a NOP but for one draw in eight, or
 * for INSTANCE_HALT in 64 (make_op). */
static const uint8_t ops[] = {
    SYS_OP_NOP,
    SYS_OP_WRITE,
    SYS_OP_CLOCK,
    SYS_OP_TIME,
    SYS_OP_RANDOM,
    SYS_OP_MEM_CREATE,
    SYS_OP_MEM_CREATE,
    SYS_OP_MEM_CREATE,
    SYS_OP_MEM_COPY,
    SYS_OP_MEM_COPY,
    SYS_OP_MEM_MAP,
    SYS_OP_MEM_MAP,
    SYS_OP_CHANNEL_CREATE,
    SYS_OP_CHANNEL_CREATE,
    SYS_OP_CHANNEL_CREATE,
    SYS_OP_CHANNEL_CREATE,
    SYS_OP_MSG_SEND,
    SYS_OP_MSG_SEND,
    SYS_OP_MSG_SEND,
    SYS_OP_MSG_SEND,
    SYS_OP_MSG_SEND,
    SYS_OP_MSG_SEND,
    SYS_OP_MSG_SEND,
    SYS_OP_MSG_SEND,
    SYS_OP_MSG_RECV,
    SYS_OP_MSG_RECV,
    SYS_OP_MSG_RECV,
    SYS_OP_MSG_RECV,
    SYS_OP_WAIT,
    SYS_OP_WAIT,
    SYS_OP_CAP_DROP,
    SYS_OP_CAP_DROP,
    SYS_OP_CAP_DROP,
    SYS_OP_CAP_CLONE,
    SYS_OP_CAP_CLONE,
    SYS_OP_CAP_CLONE,
    SYS_OP_CAP_CLONE,
    SYS_OP_CELL_FORK,
    SYS_OP_CELL_FORK,
    SYS_OP_CELL_FORK,
    SYS_OP_CELL_FORK,
    SYS_OP_CELL_READY,
    SYS_OP_CELL_SPAWN,
    SYS_OP_CELL_SPAWN,
    SYS_OP_CELL_SPAWN,
    SYS_OP_CELL_STOP,
    SYS_OP_CELL_PAUSE,
    SYS_OP_CELL_PAUSE,
    SYS_OP_CELL_PAUSE,
    SYS_OP_STACK_MAP,
    SYS_OP_STACK_MAP,
    SYS_OP_STACK_UNMAP,
    SYS_OP_DISPLAY_INFO,
    SYS_OP_DISPLAY_MAP,
    SYS_OP_DISPLAY_PRESENT,
    SYS_OP_INPUT_WRITE,
    SYS_OP_INSTANCE_INSPECT,
    SYS_OP_SPACE_CREATE,
    SYS_OP_SPACE_OPEN,
    SYS_OP_SPACE_MAP,
    SYS_OP_SPACE_GROW,
    SYS_OP_SPACE_DISCARD,
    SYS_OP_SPACE_PREPARE,
    SYS_OP_SPACE_UNMAP,
    SYS_OP_COMMIT,
    SYS_OP_CLIPBOARD_OPEN,
    SYS_OP_CELL_SPAWN,
    SYS_OP_PROGRAM_ASSETS,
    SYS_OP_PROGRAM_RESOLVE,
    SYS_OP_ASSETS_BIND,
    SYS_OP_ASSET_OPEN,
    SYS_OP_EXIT,
    SYS_OP_PANIC,
    SYS_OP_INSTANCE_HALT,
    OP_UNKNOWN,
};

static uint64_t stack_va(void) {
    static const uint64_t around[] = {
        0,
        SYS_BLOCK_SIZE - 4 * SYS_PAGE_SIZE,
        5 * SYS_BLOCK_SIZE,
        512 * SYS_BLOCK_SIZE - 4 * SYS_PAGE_SIZE
    };
    uint64_t stack = next() % 3;
    uint8_t  at = next();
    return SYS_DATA_STACK_VA + stack * SYS_DATA_STACK_STRIDE + around[(at >> 3) % 4u]
         + (uint64_t)(at % 8) * SYS_PAGE_SIZE;
}

/* The slot of an op with arguments it may accept, then perhaps one field
 * it does not expect. */
static void make_op(struct cell* c, struct sys_slot* s, uint32_t op) {
    uint8_t b = next();
    *s = (struct sys_slot){ .op = op };
    switch (op) {
        case SYS_OP_NOP:
        case SYS_OP_CLOCK:
        case SYS_OP_CELL_READY: break;
        case SYS_OP_WAIT:
            if (b < 128) /* a deadline: reached, or a few readings of the clock away */
                s->a = m.clock + (uint64_t)(b % 16) * 1000;
            break;
        case SYS_OP_EXIT:
        case SYS_OP_PANIC:
        case SYS_OP_INSTANCE_HALT:
            if (b >= (op == SYS_OP_INSTANCE_HALT ? 4 : 32)) {
                s->op = SYS_OP_NOP;
                break;
            }
            s->a = op == SYS_OP_EXIT ? next()
                 : op == SYS_OP_PANIC
                     ? out(SYS_FAULT_SIZE)
                     : handle(c, SYS_OBJ_INSTANCE);
            break;
        case SYS_OP_WRITE:
            s->b = b;
            s->a = out(s->b);
            memset(cell_ram_at(c, s->a), b % 2 != 0 ? '\n' : 'x', s->b);
            break;
        case SYS_OP_TIME: s->a = (b & 1) != 0 ? out(sizeof(struct sys_zone)) : 0; break;
        case SYS_OP_RANDOM:
            s->b = (uint64_t)b + 1;
            s->a = out(s->b);
            break;
        case SYS_OP_MEM_CREATE:
            s->a = b < 192 ? (uint64_t)(1 + b % 4) * SYS_PAGE_SIZE
                 : b < 224 ? (uint64_t)(1 + b % 3) * SYS_MAP_ALIGN
                           : SYS_BLOCK_SIZE;
            break;
        case SYS_OP_MEM_COPY:
            s->a = handle(c, SYS_OBJ_MEMORY);
            s->b = (uint64_t)next() * 16;
            s->d = (uint64_t)b * 4;
            s->c = out(s->d);
            s->e = (next() & 1) != 0 ? SYS_RIGHT_READ : SYS_RIGHT_WRITE;
            break;
        case SYS_OP_MEM_MAP:
            s->a = handle(c, SYS_OBJ_MEMORY);
            s->b = (b & 3) != 0 ? out(sizeof(struct sys_mem_info)) : 0;
            s->c = (b & 28) == 28 ? SYS_MAP_FROZEN : 0;
            break;
        case SYS_OP_CHANNEL_CREATE: {
            const uint64_t all = SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE;
            uint8_t        rights = next();
            s->a = out(sizeof(uint64_t));
            s->b = b < 96 ? 0 : b % 19u; /* often no buffer: a send waits for its take */
            s->c = (rights & 64) != 0 ? all : (uint64_t)(rights & 63);
            s->d = (rights & 128) != 0 ? all : (uint64_t)(next() & 63);
            break;
        }
        case SYS_OP_MSG_SEND:
        case SYS_OP_CELL_FORK:
            s->a = op == SYS_OP_CELL_FORK ? b % 3u : handle(c, SYS_OBJ_CHANNEL);
            s->c = b < 8 ? SYS_MSG_MAX + 1 : b < 16 ? SYS_MSG_MAX : next();
            s->b = s->c != 0 ? out(s->c) : 0;
            s->d = attachments(c, &s->e);
            if (op == SYS_OP_MSG_SEND) {
                s->flags = (b & 96) == 96 ? SYS_MSG_NOW : (b & 96) == 64 ? SYS_MSG_ROOM : 0;
            } else {
                s->flags = (b & 96) == 96 ? 2 : 0;
                static const char word[SYS_SPAWN_WORD_MAX] = "w";
                s->f = (b & 24) == 24 ? put(c, word, sizeof word) : 0;
            }
            break;
        case SYS_OP_MSG_RECV:
            s->a = handle(c, SYS_OBJ_CHANNEL);
            s->b = b >= 216 ? SYS_CQ_ENTRIES + (b & 1u) : 1 + b % 4u;
            if (b >= 224) { /* counted and without a credit: what is sent to it waits */
                s->b = 0;
                s->flags = SYS_RECV_CANCEL;
            } else if (b >= 200) { /* made when a send before it in the doorbell completes */
                s->b = 1;
                s->flags = SYS_RECV_IF_SENT;
            }
            break;
        case SYS_OP_CAP_DROP: s->a = handle(c, 0); break;
        case SYS_OP_CAP_CLONE:
            s->a = handle(c, 0);
            s->b = b & 127;
            break;
        case SYS_OP_CELL_STOP:
            s->a = handle(c, SYS_OBJ_INSTANCE);
            s->b = b % (CELLS + 1u);
            s->c = (b & 128) != 0 && s->b < CELLS ? bedrock_cell(s->b)->incarnation : 0;
            break;
        case SYS_OP_CELL_PAUSE:
            s->a = handle(c, (b & 1) != 0 ? SYS_OBJ_INSTANCE : SYS_OBJ_CELL);
            s->b = (b & 1) != 0 ? (b >> 1) % (CELLS + 1u) : 0;
            s->c = (b & 64) != 0 ? SYS_PAUSE : SYS_RESUME;
            break;
        case SYS_OP_STACK_MAP:
            s->a = stack_va();
            s->b = SYS_CELL_RAM_IPA + 0x180000 + (uint64_t)(b % 16) * SYS_PAGE_SIZE;
            if (c->ram_next > SYS_RAM_UNIT_STEP && (b & 128))
                s->b = SYS_CELL_RAM_IPA + sys_ram_unit_offset(c->ram_next)
                     - (1 + b % 4u) * SYS_PAGE_SIZE;
            s->c = 1 + (b >> 4) % 4u;
            break;
        case SYS_OP_STACK_UNMAP:
            s->a = stack_va();
            s->b = (uint64_t)(1 + b % 8) * SYS_PAGE_SIZE;
            if (b & 128) /* to the stack's end */
                s->b = SYS_DATA_STACK_SIZE - (s->a - SYS_DATA_STACK_VA) % SYS_DATA_STACK_STRIDE;
            break;
        case SYS_OP_DISPLAY_INFO:
            s->a = handle(c, SYS_OBJ_DISPLAY);
            s->b = out(sizeof(struct sys_display_info));
            break;
        case SYS_OP_DISPLAY_MAP:
            s->a = handle(c, SYS_OBJ_DISPLAY);
            s->b = b & 1;
            s->c = out(sizeof(struct sys_mem_info));
            break;
        case SYS_OP_DISPLAY_PRESENT:
            s->a = handle(c, SYS_OBJ_DISPLAY);
            s->b = b & 1;
            break;
        case SYS_OP_INPUT_WRITE:
            s->a = handle(c, SYS_OBJ_INPUT);
            s->b = input_records(c, &s->c);
            if (b >= 224) /* the most records and one more, of whatever follows the four */
                s->c = SYS_INPUT_WRITE_MAX + (b & 1u);
            break;
        case SYS_OP_INSTANCE_INSPECT:
            s->a = handle(c, SYS_OBJ_INSTANCE);
            s->c = 64 + (uint64_t)b * 4;
            s->b = out(s->c);
            s->d = 1 + next() % 4u;
            s->e = next() % 4u;
            break;
        case SYS_OP_CELL_SPAWN:
            s->a = spawn_struct(c);
            s->b = sizeof(struct sys_cell_spawn);
            break;
        case SYS_OP_PROGRAM_ASSETS:
            s->a = handle(c, SYS_OBJ_INSTANCE);
            s->b = b % 2u;
            s->c = (b & 2) != 0 ? handle(c, SYS_OBJ_MEMORY) : 0;
            s->d = (b & 2) != 0 ? 0 : out(sizeof(uint64_t));
            break;
        case SYS_OP_PROGRAM_RESOLVE:
            s->a = out(sizeof(struct sys_program_key));
            s->b = SYS_OBJ_PROGRAM;
            break;
        case SYS_OP_ASSETS_BIND: {
            uint64_t spaces[2]; /* one statement each: the stream is read in this order */
            spaces[0] = handle(c, SYS_OBJ_SPACE);
            spaces[1] = handle(c, SYS_OBJ_SPACE);
            s->a = handle(c, SYS_OBJ_INSTANCE);
            s->b = handle(c, SYS_OBJ_MEMORY);
            s->c = put(c, spaces, sizeof spaces);
            s->d = b % 3u;
            break;
        }
        case SYS_OP_ASSET_OPEN:
            s->a = handle(c, SYS_OBJ_MEMORY);
            s->b = b % 4u;
            break;
        case SYS_OP_CLIPBOARD_OPEN: s->a = handle(c, SYS_OBJ_CLIPBOARD); break;
        case SYS_OP_SPACE_CREATE:
            s->a = 1 + b % 3u;
            s->c = out(2 * sizeof(uint64_t));
            s->d = handle(c, SYS_OBJ_SPACE);
            break;
        case SYS_OP_SPACE_MAP:
            s->a = handle(c, SYS_OBJ_SPACE);
            s->b = b & 1;
            s->c = 1 + ((b >> 1) & 1);
            s->d = out(sizeof(struct sys_space_info));
            s->e = b & 4 ? SYS_SPACE_MAP_SNAPSHOT : 0;
            s->f = SYS_SPACE_VA + (b >> 6) * SYS_BLOCK_SIZE;
            break;
        case SYS_OP_SPACE_PREPARE:
            s->a = SYS_SPACE_VA + (b >> 6) * SYS_BLOCK_SIZE;
            s->b = b & 1 ? SYS_RIGHT_READ : 0;
            break;
        case SYS_OP_SPACE_UNMAP:   s->a = handle(c, SYS_OBJ_SPACE); break;
        case SYS_OP_SPACE_DISCARD: {
            struct sys_block_range range = { b & 1, 1 };
            s->a = handle(c, SYS_OBJ_SPACE);
            s->b = put(c, &range, sizeof range);
            s->c = 1;
            break;
        }
        case SYS_OP_COMMIT: {
            uint64_t h = handle(c, SYS_OBJ_SPACE);
            s->a = put(c, &h, sizeof h);
            s->b = 1;
            s->flags = b & SYS_COMMIT_SYNC;
            break;
        }
        case SYS_OP_SPACE_OPEN:
            s->a = handle(c, SYS_OBJ_SPACE);
            s->b = m.next_id; /* latest ID from store_random_id, through a possible owner */
            s->c = 2;
            break;
        case SYS_OP_SPACE_GROW:
            s->a = handle(c, SYS_OBJ_SPACE);
            s->b = b % 4u;
            break;
        default:
            s->op = SYS_OP_ASSET_OPEN + 1u + b;
            s->a = next64();
            s->b = next();
            break;
    }
    uint8_t mu = next();
    if (mu >= 40)
        return;
    switch (mu % 9) {
        case 0:  s->op = next(); break;
        case 1:  s->flags = next(); break;
        case 2:  s->a = hostile(c); break;
        case 3:  s->b = hostile(c); break;
        case 4:  s->c = hostile(c); break;
        case 5:  s->d = hostile(c); break;
        case 6:  s->e = hostile(c); break;
        case 7:  s->f = hostile(c); break;
        default: s->flags = 1; break;
    }
}

static void make_slot(struct cell* c, struct sys_slot* s) {
    make_op(c, s, ops[next() % sizeof ops]);
}

/* A fault: at the next unit of RAM, which commits it, or where no grant
 * comes: a unit past it, the guard, the boot state, a window, a data
 * stack, anywhere. */
static void task_fault(struct cell* c, struct vm_exit* e) {
    uint8_t b = next();
    e->kind = VM_EXIT_FAULT;
    e->is_write = b & 1;
    uint64_t page = (uint64_t)next() * SYS_PAGE_SIZE;
    switch ((b >> 1) % 16) {
        case 0:
            e->addr = SYS_CELL_RAM_IPA + sys_ram_unit_offset(c->ram_next + 1 + (b >> 5) % 4u);
            break;
        case 1:  e->addr = SYS_BOOT_BLOCK_IPA + page; break;
        case 2:  e->addr = next64() & ((UINT64_C(1) << 48) - 1); break;
        case 3:
        case 4:  e->addr = SYS_STACK_BOTTOM + page; break;
        case 5:  e->addr = SYS_WINDOW_IPA + page; break;
        case 6:  e->addr = SYS_SPACE_VA + (b >> 6) * SYS_BLOCK_SIZE + page; break;
        case 7:
        case 8:  e->addr = SYS_DATA_STACK_VA + page; break;
        default: e->addr = SYS_CELL_RAM_IPA + sys_ram_unit_offset(c->ram_next) + page; break;
    }
}

/* The fault slot: one of the ops a fault handler may ask, or any. */
static void fault_call(struct cell* c, struct vm_exit* e) {
    static const uint8_t allowed[] = {
        SYS_OP_STACK_MAP, SYS_OP_STACK_UNMAP, SYS_OP_SPACE_MAP,  SYS_OP_SPACE_GROW,
        SYS_OP_WRITE,     SYS_OP_PANIC,       SYS_OP_SPACE_OPEN, SYS_OP_CAP_DROP
    };
    struct sys_slot s;
    uint8_t         b = next();
    if (b % 10 < 8)
        make_op(c, &s, allowed[b % 10]);
    else
        make_slot(c, &s);
    memcpy(cell_ram_at(c, SYS_FAULT_SLOT_IPA), &s, sizeof s);
    e->kind = VM_EXIT_FAULT_CALL;
}

/* A write to the ring's header that an honest task does not make. */
static void header_write(struct cell* c) {
    volatile struct sys_ring* ring = c->ring;
    uint32_t                  near = (uint32_t)next() - 128;
    switch (next() % 8) {
        case 0:  ring->head = (uint32_t)next64(); break;
        case 1:  ring->head = SYS_RING_SLOT_COUNT + near; break;
        case 2:  ring->tail = c->ring_tail + near; break;
        case 3:  ring->cq_head = c->cq_head + near; break;
        case 4:  ring->cq_tail = c->cq_head + near; break;
        case 5:  ring->cq_tail = (uint32_t)next64(); break;
        case 6:  ring->head = c->ring_tail; break; /* a doorbell with nothing pending */
        default: ring->magic = ring->slot_count = near; break;
    }
}

/* A batch whose own op moves the ring's head. A Memory object takes the
 * position of the batch's WAIT, a copy out of it lands on the head, and
 * the WAIT parks with nothing pending after it: Bedrock ends the cell where it
 * would finish that drain (bedrock/cell.c, cell_turn). Without a Memory
 * capability with READ and WRITE the copies are refused and the WAIT is a
 * WAIT. */
static void head_batch(struct cell* c, uint32_t head, struct sys_slot batch[3]) {
    uint32_t wait_at = (head + 2) % SYS_RING_SLOT_COUNT;
    uint64_t memory = handle(c, SYS_OBJ_MEMORY);
    batch[0] = (struct sys_slot){
        .op = SYS_OP_MEM_COPY,
        .a = memory,
        .c = put(c, &wait_at, sizeof wait_at),
        .d = sizeof wait_at,
        .e = SYS_RIGHT_WRITE
    };
    batch[1] = (struct sys_slot){
        .op = SYS_OP_MEM_COPY,
        .a = memory,
        .c = SYS_RING_IPA + offsetof(struct sys_ring, head),
        .d = sizeof wait_at,
        .e = SYS_RIGHT_READ
    };
    batch[2] = (struct sys_slot){ .op = SYS_OP_WAIT };
}

/* The task ran: what it wrote into its RAM, and how it left. */
static void task_runs(struct cell* c, struct vm_exit* e) {
    volatile struct sys_ring* ring = c->ring;
    uint8_t                   b = next();
    uint32_t                  how = b & 15;
    m.scratch = 0;
    CHECK(m.wait_at[c->index] != c->ring_tail + 1); /* its WAIT was served, or it would not run */
    m.wait_at[c->index] = 0;
    if (how == 10) {
        task_fault(c, e);
        return;
    }
    if (how == 11) {
        fault_call(c, e);
        return;
    }
    if (how == 13 && next() < 32) {
        vm_reap(&c->vm); /* the task ended: its grants went with it */
        return;
    }
    struct sys_slot batch[8];
    uint32_t        n = 1 + (b >> 4) % 4u + (how == 9 ? 4 : 0);
    uint32_t        head = ring->head < SYS_RING_SLOT_COUNT ? ring->head : c->ring_tail;
    bool            moved = how == 12 && next() < 24; /* it ends the cell: seldom */
    if (moved) {
        n = 3;
        head_batch(c, head, batch);
    }
    for (uint32_t i = 0; i < n; i++) {
        if (!moved)
            make_slot(c, &batch[i]);
        /* Sometimes batch a conditional reply with the send. */
        if (!moved && i > 0 && batch[i - 1].op == SYS_OP_MSG_SEND && (next() & 1) == 0)
            batch[i] = (struct sys_slot){
                .op = SYS_OP_MSG_RECV,
                .a = handle(c, SYS_OBJ_CHANNEL),
                .b = 1,
                .flags = SYS_RECV_IF_SENT
            };
        if (how == 15 && i == n - 1) /* with a deadline one time in four, handed off all the same */
            batch[i] = (struct sys_slot){
                .op = SYS_OP_WAIT, .a = (next() & 3) == 0 ? m.clock + 16000 : 0
            };
        memcpy((void*)(uintptr_t)&ring->slots[head], &batch[i], sizeof batch[i]);
        head = head + 1 == SYS_RING_SLOT_COUNT ? 0 : head + 1;
    }
    ring->head = head;
    uint8_t release = next(); /* the events it read: all, one or none */
    if ((release & 3) != 0 || moved)
        ring->cq_tail = c->cq_head;
    else if ((release & 4) != 0 && ring->cq_tail != c->cq_head)
        ring->cq_tail = ring->cq_tail + 1;
    if (how == 14 && next() < 32)
        header_write(c);
    e->kind = VM_EXIT_DOORBELL;
    if (ring->head >= SYS_RING_SLOT_COUNT || ring->head == c->ring_tail
        || ring->tail != c->ring_tail || ring->cq_head != c->cq_head
        || c->cq_head - ring->cq_tail > SYS_CQ_ENTRIES)
        m.rang = c;
}

/* ---- The checks after a step -------------------------------------------- */

struct counts {
    uint32_t holds, senders, receivers, writers, snapshots;
    uint32_t active; /* with WRITE, in a slot that is not a lender's or in a message */
};
/* More entries than the model's cells make: each slot's share of the
 * objects, and Bedrock's own. */
static struct counts want[OBJECTS];

static void count(uint32_t id, uint32_t rights, bool dormant) {
    CHECK(id < objects_made() && m.objects[id].kind != 0 && rights != 0);
    uint32_t       kind = m.objects[id].kind;
    struct counts* n = &want[id];
    n->holds++;
    n->active += !dormant && (rights & SYS_RIGHT_WRITE) != 0;
    if (kind == SYS_OBJ_CHANNEL) {
        n->senders += (rights & SYS_RIGHT_SEND) != 0;
        n->receivers += (rights & SYS_RIGHT_RECV) != 0;
    }
    if (kind == SYS_OBJ_SPACE || kind == SYS_OBJ_MEMORY)
        n->writers += (rights & SYS_RIGHT_WRITE) != 0;
    if (kind == SYS_OBJ_SPACE)
        n->snapshots += (rights & SYS_RIGHT_SNAPSHOT) != 0;
}

static void audit(void) {
    host_check_grants();
    uint64_t promised = 0, ram[CELLS] = { 0 }, stacks[CELLS] = { 0 }, tables[CELLS] = { 0 };
    for (uint32_t i = 0; i < CELLS; i++) {
        const struct cell* c = bedrock_cell(i);
        CHECK(c->charged < CELLS);
        ram[c->charged] += c->ram_blocks;
        stacks[c->charged] += c->stack_pages;
        tables[c->charged] += c->stack_tables;
        promised += c->ram_owed + c->stack_tables * STACK_TABLE_ROOM;
    }
    CHECK(m.promised == promised);
    uint32_t pending[CELLS] = { 0 };
    uint32_t waits = 0;              /* the cells' slots that wait for room or are owed a ROOM */
    uint32_t listed = 0;             /* and those the queues and the cells list */
    uint32_t objects[CELLS] = { 0 }; /* each slot's share: objects, charged Space capabilities */
    uint32_t queues[CELLS] = { 0 };  /* and of its objects, the Channel endpoints */
    memset(want, 0, sizeof want);
    count(m.binary, SYS_RIGHT_READ, false);
    for (uint32_t i = 0; i < CELLS; i++) {
        struct cell* c = bedrock_cell(i);
        if (!live(c))
            continue;
        count(c->binary_object, SYS_RIGHT_READ, false);
        if (c->assets != 0)
            count(c->assets - 1, SYS_RIGHT_READ, false);
        for (uint32_t s = 1; s < c->caps.top; s++) {
            const struct cap* k = &c->caps.slots[s];
            if (k->generation != 0)
                count(k->object, k->rights, k->dormant);
            if (k->generation != 0 && k->charged) {
                CHECK(m.objects[k->object].kind == SYS_OBJ_SPACE && c->charged < CELLS);
                objects[c->charged]++;
            }
            if (k->generation != 0 && k->room) {
                CHECK(m.objects[k->object].kind == SYS_OBJ_CHANNEL && !k->dormant);
                CHECK((k->rights & SYS_RIGHT_SEND) != 0);
                waits++;
            }
        }
        uint32_t last = 0;
        for (uint32_t s = c->owed_first; s != 0; s = c->caps.slots[s].room_slot) {
            const struct cap* k = &c->caps.slots[s];
            CHECK(s < c->caps.top && k->generation != 0 && k->room == ROOM_OWED);
            CHECK(k->room_before_slot == last && listed++ < CELLS * c->caps.top);
            CHECK(last == 0 || (int32_t)(k->room_at - c->caps.slots[last].room_at) > 0);
            last = s;
        }
        CHECK(c->owed_last == last);
        uint32_t records = 0;
        for (struct receiver* r = cap_records_first(&c->caps); r != NULL;
             r = cap_records_next(&c->caps, r))
        {
            CHECK(records++ < c->caps.top - 1);
            CHECK(r->cell == i && r->credit <= SYS_CQ_ENTRIES);
        }
    }
    uint32_t alive = 0;
    uint32_t free = objects_free();
    uint32_t made = objects_made();
    CHECK(made <= OBJECTS);
    for (uint32_t id = 0; id < made; id++) {
        if (m.objects[id].kind == 0)
            continue;
        alive++;
        if (m.objects[id].owner != OBJECT_OWNER_BEDROCK) {
            CHECK(m.objects[id].kind != SYS_OBJ_SPACE && m.objects[id].owner < CELLS);
            objects[m.objects[id].owner]++;
            queues[m.objects[id].owner] +=
                m.objects[id].kind == SYS_OBJ_CHANNEL && m.objects[id].queue.reserved;
        }
        if (m.objects[id].kind != SYS_OBJ_CHANNEL)
            continue;
        endpoint_check(id);
        struct queue* q = object_queue(id);
        CHECK(q->count <= SYS_CHANNEL_DEPTH);
        /* The waiters for room: slots with SEND on the peer, each once, the
         * last the one the queue says, and none beside buffer space. */
        uint32_t waiters = 0, last_cell = 0, last_slot = 0;
        for (uint32_t cell = q->room_cell, slot = q->room_slot; slot != 0;) {
            CHECK(waiters++ < m.objects[m.objects[id].peer].senders);
            CHECK(cell < CELLS && live(bedrock_cell(cell)) && slot < bedrock_cell(cell)->caps.top);
            const struct cap* w = &bedrock_cell(cell)->caps.slots[slot];
            CHECK(w->generation != 0 && w->room == ROOM_WAITS && w->object == m.objects[id].peer);
            CHECK(w->room_before_slot == last_slot && w->room_before_cell == last_cell);
            last_cell = cell;
            last_slot = slot;
            cell = w->room_cell;
            slot = w->room_slot;
        }
        if (id == bound_port_peer)
            CHECK(q->count == 0 && (!waiters || port_space < SYS_MSG_MAX));
        else
            CHECK(waiters == 0 || q->count >= m.objects[id].depth);
        CHECK(q->room_last_slot == last_slot && (last_slot == 0 || q->room_last_cell == last_cell));
        listed += waiters;
        for (uint32_t j = 0; j < q->count; j++) {
            const struct message* msg = queue_at(q, j);
            CHECK(j == 0 || queue_at(q, j - 1)->seq < msg->seq);
            if (msg->sender < CELLS) {
                CHECK(msg->pending == (j >= m.objects[id].depth));
                if (msg->pending
                    && bedrock_cell(msg->sender)->incarnation == msg->sender_incarnation)
                    pending[msg->sender]++;
            }
            CHECK(msg->ncaps <= SYS_MSG_CAPS && msg->size <= SYS_MSG_MAX);
            CHECK(msg->payer == OBJECT_OWNER_BEDROCK || msg->payer < CELLS);
            for (uint32_t k = 0; k < msg->ncaps; k++) {
                count(msg->caps[k].object, msg->caps[k].rights, false);
                if (msg->payer != OBJECT_OWNER_BEDROCK
                    && m.objects[msg->caps[k].object].kind == SYS_OBJ_SPACE)
                    objects[msg->payer]++;
            }
        }
    }
    uint32_t lent = 0; /* a blob table's bound objects: its payer's, or lent while written */
    for (uint32_t id = 0; id < made; id++) {
        uint32_t payer;
        uint32_t bound = m.objects[id].kind != 0 ? object_bound_count(id, &payer) : 0;
        if (bound != 0 && payer == OBJECT_OWNER_BEDROCK)
            lent += bound;
        else if (bound != 0) {
            CHECK(payer < CELLS && m.objects[id].writers == 0);
            objects[payer] += bound;
        }
    }
    CHECK(lent <= SYS_ASSET_OBJECTS_MAX);
    for (uint32_t i = 0; i < CELLS;
         i++) { /* nothing charged to a slot is missed, or past its limit */
        const struct share* s = &bedrock_cell(i)->share;
        CHECK(s->ram == ram[i] && s->stack_pages == stacks[i] && s->stack_tables == tables[i]);
        CHECK(s->objects == objects[i] && s->queues == queues[i]);
        CHECK(share_held(s) <= (uint64_t)cell_ram_limit(s) * SYS_BLOCK_SIZE);
    }
    for (uint32_t i = 0; i < CELLS; i++) { /* a share's below is what hangs from it */
        const struct share* s = &bedrock_cell(i)->share;
        uint64_t            below = 0;
        for (uint32_t j = 0; j < CELLS; j++)
            if (bedrock_cell(j)->share.parent == s)
                below += share_held(&bedrock_cell(j)->share);
        CHECK(s->below == below && share_depth(s) <= SYS_SHARE_DEPTH_MAX);
        CHECK(s->parent == NULL || share_held(s) != 0); /* what holds nothing hangs free */
    }
    for (uint32_t i = 0; i < CELLS; i++) {
        const struct cell* c = bedrock_cell(i);
        if (!live(c))
            continue;
        CHECK(c->pending == pending[i] + c->note_count);
        CHECK(c->pending <= SYS_SENDS_PENDING_MAX);
    }
    CHECK(listed == waits);
    for (uint32_t id = 0; id < made; id++) { /* Bedrock's holds of what a blob table binds */
        if (m.objects[id].kind != SYS_OBJ_MEMORY || m.objects[id].bound == 0)
            continue;
        for (uint32_t j = 0; j < SYS_ASSET_OBJECTS_MAX; j++) {
            int64_t bound = object_bound(id, j);
            if (bound < 0)
                break;
            count((uint32_t)bound, bound_rights((uint32_t)bound), false);
        }
    }
    CHECK(free == made - alive);
    for (uint32_t id = 0; id < made; id++) {
        const struct object* o = &m.objects[id];
        const struct counts* n = &want[id];
        if (o->kind == 0) {
            CHECK(n->holds == 0);
            continue;
        }
        CHECK(o->holds == n->holds);
        CHECK(o->writers == n->writers && o->snapshot_holds == n->snapshots);
        if (o->kind == SYS_OBJ_CHANNEL)
            CHECK(o->senders == n->senders && o->receivers == n->receivers);
        CHECK(o->holds != 0 || (o->kind == SYS_OBJ_CHANNEL && m.objects[o->peer].holds != 0));
        /* SPACE_OPEN inherits WRITE from the owner even when the Space
         * already has a writer. Its writer count is checked above. */
        if (o->kind != SYS_OBJ_SPACE && o->kind != SYS_OBJ_INSTANCE && o->kind != SYS_OBJ_CLIPBOARD)
            CHECK(n->active <= 1);
    }
}

/* The cell that rang in this step with a ring the protocol does not
 * allow: Bedrock ended it, or is about to. */
static void ring_check(void) {
    const struct cell* c = m.rang;
    m.rang = NULL;
    CHECK(c == NULL || !live(c) || c->stopping);
}

static void hash_word(uint64_t v) {
    for (unsigned j = 0; j < 8; j++) {
        m.hash ^= (uint8_t)(v >> (8 * j));
        m.hash *= UINT64_C(1099511628211);
    }
}

/* ---- A run --------------------------------------------------------------- */

static int64_t give(struct cell* c, uint32_t object, uint32_t rights) {
    CHECK(cell_cap_reserve(c, 1) == 0);
    int64_t h = cell_cap_give(c, object, rights);
    CHECK(h > 0);
    return h;
}

static uint32_t made(int64_t object) {
    CHECK(object >= 0);
    return (uint32_t)object;
}

/* Distinct records, including for the handles moved by the mailbox trace. */
static uint32_t fixture_space(void) {
    uint64_t id[2];
    store_random_id(id);
    uint32_t space = made(store_space_create(id, 2, 0, STORE_NO_OWNER));
    return made(object_create_space(space));
}

/* A cell of the fixture's binary in slot i, as a boot makes one. */
static struct cell* boot_cell_blocks(uint32_t i, uint32_t blocks, uint32_t limit) {
    struct cell* c = bedrock_cell(i);
    CHECK(slot_thread(c) == 0);
    CHECK(
        cell_prepare(c, i, m.binary, m.binary_size, blocks, (struct cell_entry){ 0 }, "model", NULL)
        == 0);
    share_limit_set(&c->share, limit); /* what a boot gives (bedrock/main.c, boot_share) */
    return c;
}

static struct cell* boot_cell(uint32_t i) {
    uint32_t flags = 0;
    uint32_t blocks = cell_binary_blocks(m.binary, m.binary_size, &flags);
    CHECK(blocks == SYS_RAM_START_LEAST && flags == 0);
    return boot_cell_blocks(i, blocks, SHARE_BLOCKS);
}

/* Cells 0 and 1, as a boot makes them, with the root capabilities: a
 * Channel between them, the Instance each, and for cell 0 the devices, the
 * spaces a start gives away and a Memory object for a binary. A byte
 * says how: one boot in four fills most of cell 0's first step, so that
 * its table grows, and one in two leaves the Display out, whose holder
 * takes no hand-off. On a mixed reboot bit 3 puts the peer's next
 * fault beyond the boot block, with the same room left in its share. */
static void boot(bool reboot) {
    const uint32_t all = SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DELEGATE;
    const uint32_t both = SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE;
    m.booting = true;
    uint8_t      how = next();
    struct cell* root = boot_cell(0);
    struct cell* peer =
        reboot && (how & 8)
            ? boot_cell_blocks(
                  1, SYS_RAM_BLOCKS_MAX, SYS_RAM_BLOCKS_MAX - SYS_RAM_START_LEAST + SHARE_BLOCKS)
            : boot_cell(1);
    m.booting = false;
    uint32_t e0, e1, instance = made(object_create_instance());
    CHECK(object_create_channel(4, CHANNEL_BOTH, 0, &root->share, &e0, &e1));
    cell_set_boot_cap(root, give(root, e0, both));
    cell_set_boot_cap(peer, give(peer, e1, both));
    give(root, instance, all);
    give(peer, instance, all);
    if ((how & 4) != 0)
        give(root, made(object_create_display()), all);
    give(root, made(object_create_input()), all);
    give(root, made(object_create_clipboard()), all);
    /* Four that cell 0's ops opened, paid for by its share, and two that
     * Bedrock gave it and cell 1, a start's, which pay nothing until sent. */
    for (uint32_t i = 0; i < 4; i++)
        charged(root, give(root, fixture_space(), all));
    give(root, fixture_space(), SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DELEGATE);
    give(root, made(object_create_memory(IMAGE, 0, &root->share)), all);
    give(peer, made(object_create_memory(2 * IMAGE, 1, &peer->share)), all);
    give(peer, fixture_space(), all);
    if ((how & 3) == 0)
        for (uint32_t i = 0; i < 110; i++)
            give(root, e0, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    cell_wake(root);
    cell_wake(peer);
}

static uint32_t made_first; /* the object table's entries before the first world */

static void world_make(void) {
    static bool once;
    if (!once) {
        CHECK(cap_tables_init() == 0 && objects_init() == 0 && mailbox_init() == 0);
        space_init();
        /* The object table's first step, as Bedrock's boot makes it for its own
         * objects: what a world's end trims the table back to. */
        CHECK(objects_room(NULL, 1));
        made_first = objects_made();
        cell_host_isa(UINT64_MAX);
        cell_ram_check();
        bedrock_chunks[0] = slots;
        bedrock_cell_count = CELLS;
        host_extent = extent_change;
        host_between = other_tasks;
        host_failed = core_failed;
        once = true;
    }
    m.thread = NO_THREAD;
    m.prng = 1;
    m.hash = UINT64_C(14695981039346656037);
    frames = 0;
    pointer[0] = pointer[1] = 0;
    input_modifiers = (struct input_keys){ 0 };
    for (uint32_t i = 0; i < CELLS; i++) {
        struct cell* c = &slots[i].cell;
        memset(c, 0, sizeof *c);
        c->index = i;
        c->stack = slots[i].stack;
        c->windows = slots[i].windows;
        space_windows_empty(c->windows);
        cap_table_place(&c->caps, i);
    }
#ifndef RING_FUZZ
    startup_room = 200 * room_page(); /* two pages of edits (edit_room) */
#endif
    store_open("model", 0);
    m.binary = cell_binary_load("model", &m.binary_size);
    m.objects = object_at(m.binary) - m.binary;
    object_hold(m.binary, SYS_RIGHT_READ);
    boot(false);
    m.seq_base = message_seq_next();
    audit();
}

/* Every cell stopped and ended by its thread, Bedrock's own capability gone:
 * nothing is left, of objects, of promises, or on a share. */
static void world_end(void) {
    host_refuse = 0;
    m.writes = 0;
    m.thread = NO_THREAD;
    if (m.flushing)
        (void)bedrock_flush(); /* finish even a write interrupted by INSTANCE_HALT */
    m.entering = false;        /* an INSTANCE_HALT may have come in a turn that went on to a task */
    memset(m.task, 0, sizeof m.task);
    for (uint32_t i = 0; i < CELLS; i++)
        (void)bedrock_cell_stop(i);
    for (uint32_t turn = 0; turn < 4 * CELLS && m.runnable + m.waiting != 0; turn++) {
        m.thread = turn % CELLS;
        if (bedrock_cell(m.thread)->has_thread)
            (void)cell_step(bedrock_cell(m.thread));
    }
    m.thread = NO_THREAD;
    audit();
    CHECK(m.runnable == 0 && m.waiting == 0 && m.parked == 0);
    CHECK(bedrock_display_holder == NULL && bedrock_input_holder == NULL);
    (void)object_release(m.binary, SYS_RIGHT_READ);
    CHECK(object_unheld(m.binary));
    object_free(m.binary, NULL);
    CHECK(objects_free() == objects_made() && memory_owed() == 0 && m.promised == 0);
    CHECK(!m.nextents && !space_owed());
    uint32_t end = store_space_end();
    for (uint32_t i = 0; i < end; i++) {
        const struct store_space_state* state = store_space_state(i);
        CHECK(
            !state->units && !state->dirty && !state->discarded && !state->edits && !state->groups
            && !state->paths);
    }
    /* Finish pending unlinks, including the flush that ends their timing.
     * No holder remains to stall the walk between input streams. */
    for (uint32_t step = 0; store_dying(); step++) {
        CHECK(step < OSTORE_DEVICE_MIN);
        if (store_step() == SYS_E_FULL)
            store_flush();
    }
    store_flush();
    /* What the table kept for the next object goes back where the room is
     * short (bedrock/room.c, room_has): after that count the next world finds
     * the table this one found, and asks the room where this one did. */
    CHECK(memory_recount() == 0 && objects_made() == made_first);
    for (uint32_t i = 0; i < CELLS; i++) {
        struct cell*        c = bedrock_cell(i);
        const struct share* s = &c->share;
        CHECK(c->state == CELL_FREE && !c->vm_made && m.ngrants[i] == 0);
        CHECK(!c->space_window_top);
        CHECK(s->bytes == 0 && s->objects == 0 && s->cells == 0 && s->ram == 0);
        CHECK(s->cap_bytes == 0 && s->stack_pages == 0 && s->below == 0 && s->parent == NULL);
        if (c->ram != NULL)
            CHECK(munmap(c->ram, CELL_RAM_OWN) == 0);
    }
}

/* A thread that will take a step: one that exists and is not asleep on a
 * wake word that has not moved. */
/* The deadline a cell's thread sleeps no later than, as cell_wake_by says
 * it, without asking for the lock: 0 for none. */
static uint64_t wake_by(const struct cell* c) {
    return live(c) && c->state == CELL_WAITING && !c->paused ? c->wait_until : 0;
}

/* A thread asleep steps again when its wake word moved, or when the clock
 * reached the deadline it read as it went to sleep (bedrock/host.c,
 * thread_entry): one its cell was given since is nothing to it, unless
 * the word moved too. */
static bool awake(uint32_t i) {
    const struct cell* c = bedrock_cell(i);
    return c->has_thread
        && (!m.asleep[i] || c->wake != m.seen[i] || (m.until[i] != 0 && m.clock >= m.until[i]));
}

/* With every thread asleep, time passes: the clock reaches the soonest
 * deadline a thread sleeps no later than, so that thread steps next.
 * False when no thread has one. */
static bool time_passes(void) {
    uint64_t soonest = 0;
    for (uint32_t i = 0; i < CELLS; i++) {
        uint64_t until = bedrock_cell(i)->has_thread ? m.until[i] : 0;
        if (until != 0 && (soonest == 0 || until < soonest))
            soonest = until;
    }
    if (soonest > m.clock)
        m.clock = soonest;
    return soonest != 0;
}

static bool any_awake(void) {
    for (uint32_t i = 0; i < CELLS; i++)
        if (awake(i))
            return true;
    return false;
}

/* No wake is lost, and no pause uncounted. The thread of a cell that can
 * run, that is to stop or that lends its thread will step again. A cell
 * on a borrowed thread is its lender's to run. A thread asleep for its
 * cell's pause is counted as one whose cell cannot run (bedrock_cell_park),
 * which the deadlock rule reads. */
static void threads_check(void) {
    uint32_t parked = 0;
    for (uint32_t i = 0; i < CELLS; i++) {
        const struct cell* c = bedrock_cell(i);
        parked += c->pause_parked;
        CHECK(!c->pause_parked || (c->paused && c->state == CELL_RUNNABLE));
        CHECK(c->has_thread == m.threads[i]);
        CHECK(!m.task[i] || (live(c) && !m.asleep[i]));
        if (!live(c))
            continue;
        CHECK(c->has_thread);
        CHECK(c->lent == NULL || c->borrower == NULL);
        CHECK(!c->lent || (live(c->lent) && c->lent->borrower == c));
        CHECK(!c->borrower || (live(c->borrower) && c->borrower->lent == c));
        if (m.task[i]) {
            const struct cell* task = c->lent ? c->lent : c;
            CHECK(!c->borrower && m.task[i] == task->index + 1);
            CHECK(!task->vm_busy && !task->windows_unsettled && !task->vm.stopped);
        }
        if (c->borrower != NULL)
            continue;
        /* Parked at a WAIT with a deadline on a thread it borrowed, its own
         * thread was woken to sleep until then (lend_end). */
        CHECK(wake_by(c) == 0 || awake(i) || (m.until[i] != 0 && m.until[i] <= wake_by(c)));
        if (c->lent != NULL || c->stopping || (c->state == CELL_RUNNABLE && !c->paused))
            CHECK(awake(i));
        else if (c->state == CELL_RUNNABLE)
            CHECK(awake(i) || c->pause_parked);
    }
    CHECK(parked == m.parked);
}

/* The main thread's part: an event for a cell that no cell's op made. An
 * input record for the Input's holder, a frame for the Display's, or a
 * synthetic COMMITTED or REVISION. The flush worker steps separately. */
static void device_event(uint8_t b) {
    switch (b % 4) {
        case 0:
            if (bedrock_input_holder != NULL) {
                struct sys_input r = { .kind = 1 + (b >> 2) % 4u, .code = 1, .value = 1 };
                cell_input(bedrock_input_holder, &r);
            }
            break;
        case 1:
            if (bedrock_display_holder != NULL)
                cell_frame(bedrock_display_holder, ++frames, m.clock);
            break;
        case 2:  cell_committed(bedrock_cell((b >> 2) % CELLS), 1 + (uint64_t)b); break;
        default: { /* a commit of a space the cell holds: its REVISION */
            struct cell* c = bedrock_cell((b >> 2) % CELLS);
            for (uint32_t i = 1; live(c) && i < c->caps.top; i++) {
                const struct cap* k = &c->caps.slots[i];
                if (k->generation != 0 && !k->dormant
                    && object_at(k->object)->kind == SYS_OBJ_SPACE)
                {
                    if (cell_revision(c, i, 1 + (uint64_t)(b >> 4)))
                        cell_deliver(c);
                    break;
                }
            }
            break;
        }
    }
}

/* A cell that waits is at the WAIT its drain stopped at, the slot at its
 * tail, and does not run before that WAIT is served (vm_run and task_runs
 * ask). By its state, not by Bedrock's own note of the parked drain, which is
 * what a resume goes by. After every turn of a thread. */
static void waits_note(void) {
    for (uint32_t i = 0; i < CELLS; i++) {
        const struct cell* c = bedrock_cell(i);
        if (!live(c))
            m.wait_at[i] = 0;
        else if (c->state == CELL_WAITING)
            m.wait_at[i] = c->ring_tail + 1;
    }
}

/* One step of slot i's thread, as the real loop takes it (bedrock/host.c,
 * thread_entry). A thread that was inside a task begins with that task's
 * exit: what the task did, then the exit served. Then, or at once for a
 * thread that was not inside one, the thread goes on as the real one does
 * in the same hold of the lock, to whatever follows without a task: its
 * cell ended for a stop, a lend ended, a parked drain finished, a pause
 * parked. The step ends where the thread sleeps or is at a task's door,
 * its own cell's or the one it lends itself to; that task runs from there
 * while other threads step, and its exit is the thread's next step. So no
 * other thread steps within a doorbell except where the core drops
 * the lock (on_unlock).
 * Bound: turns without a sleep or a task go round at most three at a
 * time: the lender's parked drain, which parks again and lends; the lent
 * cell's parked drain; and the lend's end. A round takes at least two of
 * the lender's pending slots, the WAIT it was parked at and the op that
 * woke the other cell, and a ring holds fewer than SYS_RING_SLOT_COUNT
 * pending. A stop, a pause, a task that ended or a free slot ends the
 * turns in one or two. So fewer than twice a ring's slots. */
static void thread_step(uint32_t i) {
    struct cell* c = bedrock_cell(i);
    m.entering = m.task[i] == 0;
    if (m.task[i] != 0) { /* the task is out: stopped, as vm_run leaves it */
        struct cell* in = bedrock_cell(m.task[i] - 1);
        if (in->vm_made && !in->vm.reaped)
            in->vm.stopped = 1;
        m.task[i] = 0;
    }
    if (m.writes != 0)
        shared_gather();
    m.thread = i;
    m.asleep[i] = false;
    for (uint32_t turns = 0; !m.asleep[i] && m.task[i] == 0; turns++) {
        CHECK(turns < 2 * SYS_RING_SLOT_COUNT + 2 * CELLS);
        m.asleep[i] = cell_step(c);
        waits_note();
        m.entering = true;
    }
    m.entering = false;
    m.seen[i] = c->wake;
    m.until[i] = wake_by(c);
    m.thread = NO_THREAD;
}

/* The core's call stack holds the interrupted operation. A peer
 * takes a normal step, including a task exit if it was running. Its
 * own unlocked calls complete without a further peer. Keep the outer
 * step's protocol check and injections local to that step. */
static void schedule_peer(void) {
    if (m.peer || m.halt)
        return;
    uint32_t caller = m.thread;
    CHECK(!bedrock_locked() && caller < CELLS);
    uint32_t i;
    if (m.mailbox) {
        if (!m.scheduled)
            return;
        i = m.scheduled - 1;
        m.scheduled = 0;
        CHECK(i != caller && awake(i) && !bedrock_cell(i)->borrower);
    } else {
        uint8_t pick = next();
        if (!(pick & 4))
            return;
        i = pick % CELLS;
        uint32_t n = 0;
        while (n < CELLS && (i == caller || !awake(i) || bedrock_cell(i)->borrower)) {
            i = (i + 1) % CELLS;
            n++;
        }
        if (n == CELLS)
            return;
        m.mixed_peers++;
    }

    struct cell* rang = m.rang;
    bool         entering = m.entering;
    uint32_t     writes = m.writes, refusal = host_refuse;
    m.rang = NULL;
    m.writes = host_refuse = 0;
    m.peer = true;
    bedrock_lock();
    host_check_grants();
    hash_word(i);
    if (setjmp(m.peer_halted) == 0) {
        thread_step(i);
        ring_check();
        threads_check();
        audit();
    } else {
        m.halt = true;
    }
    bedrock_unlock();
    m.peer = false;
    m.thread = caller;
    m.entering = entering;
    m.rang = rang;
    host_refuse = refusal;
    m.writes = writes;
    if (writes)
        shared_gather();
}

static void on_unlock(void) {
    if (m.thread == NO_THREAD || m.peer)
        return;
    struct cell* c = bedrock_cell(m.thread);
    /* Ordinary task execution already spans steps. A borrowed task
     * has a scheduling point just inside vm_run instead. */
    const struct cell* serving = c->lent ? c->lent : c;
    if (serving->in_task)
        return;
    /* The sequential scheduler cannot block its nested peer on the
     * outer call. The directed freeze traces use two stacks for this. */
    for (uint32_t i = 1; i < serving->caps.top; i++) {
        const struct cap* k = &serving->caps.slots[i];
        if (!k->generation)
            continue;
        const struct object* o = object_at(k->object);
        if (o->kind == SYS_OBJ_SPACE && o->freeze)
            return;
    }
    schedule_peer();
}

/* ---- Mailbox traces (A3, docs/mailbox.md 2–4) --------------------------- */

/* Two senders (slots 0 and 1) share both sending endpoints. Both takers
 * (2 and 3) listen on both directions. Letter numbers are the test's send order and
 * travel in the payload. A letter also moves the only handle of a distinct
 * Space. Predict the queues, credits and CQ entries from the operations.
 * Bedrock's queues and events are read only to check the prediction. */
enum { DIRECTIONS = 2, SENDERS = 2, TAKERS = 2, MAIL_STEPS = 48, MAIL_EVENTS = 256 };
_Static_assert(SENDERS + TAKERS == CELLS, "each model cell has one mailbox role");
_Static_assert(SENDERS == 2 && DIRECTIONS == 2, "the model of who waits for room is of two");
struct letter {
    uint32_t sender, object;
    uint64_t seq; /* learned from the send result, queue or CQ, then fixed */
    bool     pending;
};
struct inbox {
    uint32_t object, depth, count, next_taker;
    uint32_t queue[SYS_CHANNEL_DEPTH]; /* letter numbers, oldest first */
    uint64_t send[SENDERS], recv[TAKERS];
    uint32_t credits[TAKERS];
    bool     waits[SENDERS];   /* the sender asked for room at the full queue */
    uint32_t waiting[SENDERS]; /* those that did, in the order they asked */
    uint32_t nwaiting;
};
struct expected_event {
    uint32_t kind, letter; /* 0 for a receiver's CLOSED and for a ROOM */
    uint64_t handle;
};
struct event_log {
    struct expected_event events[MAIL_EVENTS];
    uint32_t tail, count; /* the cell read up to tail; count includes notes still owed */
};
static struct {
    struct inbox     inbox[DIRECTIONS];
    struct event_log cq[CELLS];
    struct letter    sent[MAIL_EVENTS];
    bool             sender_ended[SENDERS];
    uint32_t         last;
    uint64_t         last_seq;
} mail;

/* One doorbell, one op, on the same cell_step and model VM as the mixed
 * ring streams. The task in vm_run returns the doorbell prepared here. */
static int64_t mail_op(uint32_t slot, struct sys_slot op) {
    struct cell* c = bedrock_cell(slot);
    uint32_t     pos = c->ring_tail;
    c->ring->slots[pos] = op;
    c->ring->head = (pos + 1) % SYS_RING_SLOT_COUNT;
    m.thread = slot;
    m.mailbox = true;
    CHECK(!cell_step(c));
    m.mailbox = false;
    m.thread = NO_THREAD;
    audit(); /* count every capability in transit and in the live tables after each doorbell */
    for (uint32_t i = 0; i < CELLS; i++) {
        const struct cell* k = bedrock_cell(i);
        if (live(k)) {
            CHECK(k->cq_head == k->ring->cq_head);
            CHECK(k->cq_head - k->ring->cq_tail <= SYS_CQ_ENTRIES);
        }
    }
    if (op.op == SYS_OP_EXIT || op.op == SYS_OP_PANIC) {
        CHECK(c->state == CELL_FREE);
        return 0;
    }
    CHECK(c->state == CELL_RUNNABLE && !c->stopping && c->ring_tail == c->ring->head);
    return c->ring->slots[pos].result;
}

static uint32_t posted(const struct event_log* log) {
    uint32_t limit = log->tail + SYS_CQ_ENTRIES;
    return log->count < limit ? log->count : limit;
}

static void expect_event(uint32_t slot, uint32_t kind, uint64_t handle, uint32_t id) {
    struct event_log* log = &mail.cq[slot];
    CHECK(log->count < MAIL_EVENTS);
    log->events[log->count++] = (struct expected_event){ kind, id, handle };
}

/* The first observation of a seq is in its send's own step. Refused sends
 * may leave gaps. An immediate send owes no note; a pending send uses
 * that same seq in its eventual CQ event. */
static void check_seq(uint32_t id, uint64_t seq) {
    struct letter* l = &mail.sent[id];
    if (l->seq == 0) {
        CHECK(id == mail.last && seq > mail.last_seq);
        mail.last_seq = l->seq = seq;
    }
    CHECK(l->seq == seq);
}

static const struct sys_event* mail_event(struct cell* c, uint32_t pos) {
    CHECK(pos - c->ring->cq_tail < c->cq_head - c->ring->cq_tail);
    return (const struct sys_event*)cell_ram_at(
        c, SYS_CQ_IPA + (uint64_t)(pos % SYS_CQ_ENTRIES) * SYS_PAGE_SIZE);
}

static void check_mail(void) {
    uint32_t pending[SENDERS] = { 0 };
    for (uint32_t slot = 0; slot < CELLS; slot++) {
        struct cell*      c = bedrock_cell(slot);
        struct event_log* log = &mail.cq[slot];
        if (!live(c)) {
            CHECK(slot < SENDERS && mail.sender_ended[slot] && !log->count);
            continue;
        }
        uint32_t head = posted(log), notes = 0, owed = c->owed_first;
        CHECK(c->cq_head == head && c->ring->cq_tail == log->tail);
        for (uint32_t i = log->tail; i < log->count; i++) {
            const struct expected_event* want = &log->events[i];
            struct letter*               l = &mail.sent[want->letter];
            if (i >= head) { /* owed, but the sender's CQ has no room */
                CHECK(slot < SENDERS);
                if (want->kind == SYS_EVENT_ROOM) {
                    const struct cap* k = cap_lookup(&c->caps, want->handle, SYS_OBJ_CHANNEL);
                    CHECK(k != NULL && k == &c->caps.slots[owed] && k->room == ROOM_OWED);
                    owed = k->room_slot;
                    continue;
                }
                CHECK(notes < c->note_count);
                const struct cell_note* n =
                    &c->notes[(c->note_head + notes++) % SYS_SENDS_PENDING_MAX];
                CHECK(n->kind == want->kind && n->handle == want->handle && n->seq == l->seq);
                continue;
            }
            const struct sys_event* e = mail_event(c, i);
            uint64_t                word;
            CHECK(e->kind == want->kind && e->endpoint == want->handle && e->size == sizeof word);
            memcpy(&word, e->payload, sizeof word);
            if (want->kind == SYS_EVENT_MESSAGE) {
                CHECK(word == want->letter && e->ncaps == 1);
                check_seq(want->letter, e->seq);
                const struct cap* k = cap_lookup(&c->caps, e->caps[0], SYS_OBJ_SPACE);
                CHECK(k != NULL && k->object == l->object && k->rights == SYS_RIGHT_READ);
                CHECK(object_at(l->object)->holds == 1);
            } else {
                CHECK(e->seq == 0 && e->ncaps == 0 && word == l->seq);
            }
        }
        CHECK(c->note_count == notes && owed == 0);
    }
    for (uint32_t d = 0; d < DIRECTIONS; d++) {
        struct inbox* box = &mail.inbox[d];
        struct queue* q = object_queue(box->object);
        CHECK(q->count == box->count);
        for (uint32_t j = 0; j < box->count; j++) {
            uint32_t              id = box->queue[j];
            const struct message* msg = queue_at(q, j);
            struct letter*        l = &mail.sent[id];
            uint64_t              word;
            CHECK(msg->size == sizeof word && msg->ncaps == 1);
            memcpy(&word, msg->payload, sizeof word);
            CHECK(word == id && msg->caps[0].object == l->object);
            CHECK(msg->caps[0].rights == SYS_RIGHT_READ && object_at(l->object)->holds == 1);
            check_seq(id, msg->seq);
            CHECK(msg->pending == l->pending && l->pending == (j >= box->depth));
            if (l->pending) {
                CHECK(msg->sender == l->sender && msg->sender_handle == box->send[l->sender]);
                pending[l->sender] += !mail.sender_ended[l->sender];
            }
        }
        for (uint32_t t = 0; t < TAKERS; t++) {
            if (!box->recv[t])
                continue;
            struct cell* c = bedrock_cell(SENDERS + t);
            struct cap*  k = cap_lookup(&c->caps, box->recv[t], SYS_OBJ_CHANNEL);
            CHECK(k != NULL);
            struct receiver* r = cap_receiver(&c->caps, k);
            CHECK(r->credit == box->credits[t]);
        }
    }
    for (uint32_t from = 0; from < SENDERS; from++) {
        const struct event_log* log = &mail.cq[from];
        for (uint32_t i = posted(log); i < log->count; i++)
            pending[from] += log->events[i].kind != SYS_EVENT_ROOM;
        if (live(bedrock_cell(from)))
            CHECK(bedrock_cell(from)->pending == pending[from]);
    }
}

/* Whether the sender has a ROOM for the handle that is not on its CQ yet:
 * it is told after a refusal now, so asking again adds nothing. */
static bool room_owed(uint32_t from, uint64_t handle) {
    const struct event_log* log = &mail.cq[from];
    for (uint32_t i = posted(log); i < log->count; i++)
        if (log->events[i].kind == SYS_EVENT_ROOM && log->events[i].handle == handle)
            return true;
    return false;
}

/* A letter left direction d's queue, or its last RECV went: each sender
 * that waits for room there is owed one ROOM, in the order they asked. */
static void room_mail(uint32_t d) {
    struct inbox* b = &mail.inbox[d];
    for (uint32_t i = 0; i < b->nwaiting; i++) {
        uint32_t from = b->waiting[i];
        CHECK(b->waits[from] && b->send[from] && !mail.sender_ended[from]);
        b->waits[from] = false;
        expect_event(from, SYS_EVENT_ROOM, b->send[from], 0);
    }
    b->nwaiting = 0;
}

/* The sender's handle on direction d leaves its table: so does its wait. */
static void room_forgotten(uint32_t d, uint32_t from) {
    struct inbox* b = &mail.inbox[d];
    if (!b->waits[from])
        return;
    b->waits[from] = false;
    b->nwaiting--;
    if (b->waiting[0] == from)
        b->waiting[0] = b->waiting[1];
}

static void complete_send(uint32_t d, uint32_t id, uint32_t kind) {
    if (mail.sent[id].pending) {
        mail.sent[id].pending = false;
        uint32_t from = mail.sent[id].sender;
        if (!mail.sender_ended[from])
            expect_event(from, kind, mail.inbox[d].send[from], id);
    }
}

static bool can_take(const struct inbox* box, uint32_t t) {
    return box->recv[t] && box->credits[t];
}

/* The trace has already dropped RECV on its other direction. Each taker
 * with a remaining credit and a free slot is now owed just one CLOSED. */
static void finish_pulls(struct inbox* b) {
    for (uint32_t t = 0; t < TAKERS; t++) {
        uint32_t                slot = SENDERS + t;
        const struct event_log* log = &mail.cq[slot];
        if (b->recv[t] && b->credits[t] && log->count - log->tail < SYS_CQ_ENTRIES) {
            expect_event(slot, SYS_EVENT_CLOSED, b->recv[t], 0);
            b->credits[t] = 0;
        }
    }
}

/* The globally oldest eligible letter, regardless of the endpoint that
 * prompted delivery. A take completes the send previously at position
 * depth, which for a rendezvous is the taken letter itself. */
static void take_mail(uint32_t t, uint32_t offered) {
    uint32_t          slot = SENDERS + t;
    struct event_log* log = &mail.cq[slot];
    while (log->count - log->tail < SYS_CQ_ENTRIES) {
        uint32_t best = DIRECTIONS, closed = DIRECTIONS;
        for (uint32_t d = 0; d < DIRECTIONS; d++) {
            const struct inbox* b = &mail.inbox[d];
            if (!can_take(b, t))
                continue;
            if (b->count && (best == DIRECTIONS || b->queue[0] < mail.inbox[best].queue[0]))
                best = d;
            if (!b->count && !b->send[0] && !b->send[1] && b->credits[t])
                closed = d;
        }
        if (best == DIRECTIONS) {
            if (closed == DIRECTIONS)
                break;
            struct inbox* b = &mail.inbox[closed];
            expect_event(slot, SYS_EVENT_CLOSED, b->recv[t], 0);
            b->credits[t] = 0;
            continue;
        }
        struct inbox* b = &mail.inbox[best];
        expect_event(slot, SYS_EVENT_MESSAGE, b->recv[t], b->queue[0]);
        b->next_taker = (t + 1) % TAKERS;
        b->credits[t]--;
        if (b->count > b->depth)
            complete_send(best, b->queue[b->depth], SYS_EVENT_TAKEN);
        memmove(b->queue, b->queue + 1, --b->count * sizeof b->queue[0]);
        room_mail(best);
        if (!b->count && !b->send[0] && !b->send[1])
            finish_pulls(b);
        if (best == offered && b->count)
            break;
    }
}

/* Choose a recipient for each offered letter. A taker may first need to
 * receive older letters from another direction. After the offer, takers
 * that yielded with room can finish receiving from their other direction. */
static void offer_mail(uint32_t d) {
    struct inbox* b = &mail.inbox[d];
    uint32_t      first = b->next_taker;
    bool          yielded[TAKERS] = { false };
    while (b->count) {
        uint32_t count = b->count;
        for (uint32_t n = 0; n < TAKERS; n++) {
            uint32_t t = (b->next_taker + n) % TAKERS;
            if (!can_take(b, t))
                continue;
            take_mail(t, d);
            if (b->count != count) {
                if (b->count)
                    yielded[t] = true;
                break;
            }
        }
        if (b->count == count)
            break;
    }
    for (uint32_t n = 0; n < TAKERS; n++) {
        uint32_t t = (first + n) % TAKERS;
        if (yielded[t])
            take_mail(t, DIRECTIONS);
    }
}

static void send_mail(uint32_t d, uint32_t from, uint32_t flags) {
    bool          now = flags == SYS_MSG_NOW;
    struct cell*  c = bedrock_cell(from);
    struct inbox* b = &mail.inbox[d];
    uint64_t      id = ++mail.last;
    CHECK(id < MAIL_EVENTS);
    struct letter* l = &mail.sent[id];
    l->sender = from;
    l->object = fixture_space();
    uint64_t h = (uint64_t)charged(c, give(c, l->object, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER));
    struct sys_attachment a = {
        .handle = h, .rights = SYS_RIGHT_READ, .disposition = SYS_CAP_MOVE
    };
    m.scratch = 0;
    struct sys_slot op = {
        .op = SYS_OP_MSG_SEND,
        .flags = flags,
        .a = b->send[from],
        .b = put(c, &id, sizeof id),
        .c = sizeof id,
        .d = put(c, &a, sizeof a),
        .e = 1
    };
    int64_t result = mail_op(from, op);
    int64_t expected = 0;
    if (!b->recv[0] && !b->recv[1]) {
        expected = SYS_E_CLOSED;
    } else if (b->count == SYS_CHANNEL_DEPTH && flags == SYS_MSG_ROOM) {
        expected = SYS_E_AGAIN; /* one wait, however often it asks */
        if (!b->waits[from] && !room_owed(from, b->send[from])) {
            b->waits[from] = true;
            b->waiting[b->nwaiting++] = from;
        }
    } else if (b->count == SYS_CHANNEL_DEPTH) {
        expected = SYS_E_FULL;
    } else {
        b->queue[b->count++] = (uint32_t)id;
        offer_mail(d);
        if (b->count > b->depth && b->queue[b->count - 1] == id) {
            if (now) {
                b->count--;
                expected = SYS_E_FULL;
            } else {
                CHECK(result > 0);
                check_seq((uint32_t)id, (uint64_t)result);
                l->pending = true;
                expected = (int64_t)l->seq;
            }
        }
    }
    CHECK(result == expected);
    const struct cap* retained = cap_lookup_reserved(&c->caps, h);
    if (expected < 0) {
        CHECK(retained && retained->object == l->object && !retained->dormant);
        CHECK(retained->rights == (SYS_RIGHT_READ | SYS_RIGHT_TRANSFER));
    } else {
        CHECK(retained == NULL);
    }
    check_mail();
}

static void pull_mail(uint32_t d, uint32_t t, uint32_t credits) {
    struct inbox* b = &mail.inbox[d];
    take_mail(t, DIRECTIONS); /* the doorbell observes any earlier tail release before the pull */
    if (credits != 0 && 1 + b->credits[t] <= SYS_CQ_ENTRIES) {
        /* With no send before it in its doorbell, a pull that asks for one
         * is no op: no credit, no delivery. */
        int64_t none = mail_op(
            SENDERS + t,
            (struct sys_slot){
                .op = SYS_OP_MSG_RECV, .a = b->recv[t], .b = 1, .flags = SYS_RECV_IF_SENT });
        CHECK(none == 0);
        check_mail();
    }
    int64_t result = mail_op(
        SENDERS + t,
        (struct sys_slot){
            .op = SYS_OP_MSG_RECV,
            .a = b->recv[t],
            .b = credits,
            .flags = credits ? 0 : SYS_RECV_CANCEL });
    if (credits + b->credits[t] > SYS_CQ_ENTRIES) {
        CHECK(result == SYS_E_INVALID);
    } else {
        bool closed = !b->send[0] && !b->send[1] && !b->count;
        b->credits[t] = credits ? b->credits[t] + credits : 0;
        if (credits)
            take_mail(t, DIRECTIONS);
        CHECK(result == (credits && closed ? SYS_E_CLOSED : (int64_t)b->credits[t]));
    }
    check_mail();
}

static void release_mail(uint32_t slot, uint32_t n) {
    struct event_log* log = &mail.cq[slot];
    uint32_t          unread = posted(log) - log->tail;
    log->tail += n < unread ? n : unread;
    bedrock_cell(slot)->ring->cq_tail = log->tail;
}

static void read_mail(uint32_t slot, uint32_t n) {
    release_mail(slot, n);
    if (slot >= SENDERS)
        take_mail(slot - SENDERS, DIRECTIONS);
    CHECK(mail_op(slot, (struct sys_slot){ .op = SYS_OP_NOP }) == 0);
    check_mail();
}

static void close_recv(uint32_t d, uint32_t t) {
    struct inbox* b = &mail.inbox[d];
    CHECK(mail_op(SENDERS + t, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = b->recv[t] }) == 0);
    b->recv[t] = 0;
    if (!b->recv[1 - t]) {
        for (uint32_t j = 0; j < b->count; j++) {
            uint32_t id = b->queue[j];
            complete_send(d, id, SYS_EVENT_CLOSED);
            CHECK(m.objects[mail.sent[id].object].kind == 0);
        }
        b->count = 0;
        room_mail(d); /* after the CLOSED of what was queued */
    }
    check_mail();
}

static void close_send(uint32_t d, uint32_t from) {
    struct inbox* b = &mail.inbox[d];
    uint64_t      handle = b->send[from];
    CHECK(mail_op(from, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = handle }) == 0);
    b->send[from] = 0;
    room_forgotten(d, from);
    struct event_log* log = &mail.cq[from];
    uint32_t          kept = posted(log);
    for (uint32_t i = kept; i < log->count; i++) { /* its ROOM goes with it */
        struct expected_event e = log->events[i];
        if (e.handle == handle && e.kind == SYS_EVENT_ROOM)
            continue;
        if (e.handle == handle)
            e.handle = 0;
        log->events[kept++] = e;
    }
    log->count = kept;
    if (!b->send[1 - from]) {
        if (b->count)
            offer_mail(d);
        else
            finish_pulls(b);
    }
    check_mail();
}

/* Drain the full direction. A takes an offered send, then B pulls a queued
 * send. With a credit apiece, the next offer goes to A. Leave both credited
 * with CQ room so the last SEND drop must notify both on that doorbell. */
static void credit_both_before_close(uint32_t d) {
    read_mail(SENDERS, SYS_CQ_ENTRIES);
    pull_mail(d, 0, SYS_CQ_ENTRIES);
    for (uint32_t t = 0; t < TAKERS; t++)
        read_mail(SENDERS + t, SYS_CQ_ENTRIES);

    pull_mail(d, 0, 1);
    send_mail(d, 0, false);
    send_mail(d, 1, false);
    pull_mail(d, 1, 1);
    pull_mail(d, 0, 1);
    pull_mail(d, 1, 1);
    send_mail(d, 0, false);
    pull_mail(d, 0, 1);
    const struct inbox* b = &mail.inbox[d];
    CHECK(b->count == 0 && b->credits[0] == 1 && b->credits[1] == 1);
}

/* Fill one CQ from the backlog, the other with fresh sends. Each taker
 * expects one MESSAGE and one CLOSED. With room on both CQs the last drop
 * posts all four events. With only one slot the other letter stays queued. */
static void close_with_two_queued(uint32_t d, uint32_t first, bool delayed) {
    struct inbox* b = &mail.inbox[d];
    CHECK(b->count == SYS_CHANNEL_DEPTH && !b->credits[0] && !b->credits[1]);
    for (uint32_t t = 0; t < TAKERS; t++)
        read_mail(SENDERS + t, SYS_CQ_ENTRIES);
    pull_mail(d, first, SYS_CQ_ENTRIES);
    pull_mail(d, 1 - first, SYS_CQ_ENTRIES);
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++)
        send_mail(d, i % SENDERS, false);
    for (uint32_t t = 0; t < TAKERS; t++) {
        const struct event_log* log = &mail.cq[SENDERS + t];
        CHECK(posted(log) - log->tail == SYS_CQ_ENTRIES);
        pull_mail(d, t, 2);
    }
    send_mail(d, 0, false);
    send_mail(d, 1, false);
    CHECK(b->count == 2 && b->next_taker == first);
    for (uint32_t t = 0; t < TAKERS; t++) {
        release_mail(SENDERS + t, delayed ? (uint32_t)(t == first) : 2);
        check_mail();
    }
    close_send(d, 0);
    close_send(d, 1);
    if (delayed) {
        CHECK(b->count == 1);
        release_mail(SENDERS + first, 1);
        check_mail();
        read_mail(SENDERS + 1 - first, 2); /* the last take also wakes the first taker for CLOSED */
    }
    for (uint32_t i = 0; i < TAKERS; i++) {
        struct cell*            c = bedrock_cell(SENDERS + (first + i) % TAKERS);
        const struct sys_event* msg = mail_event(c, c->cq_head - 2);
        CHECK(msg->kind == SYS_EVENT_MESSAGE && msg->seq == mail.sent[mail.last - 1 + i].seq);
        CHECK(mail_event(c, c->cq_head - 1)->kind == SYS_EVENT_CLOSED);
    }
}

/* One doorbell of n slots, as mail_op rings one: each slot's result. */
static void mail_ops(uint32_t slot, const struct sys_slot* ops, uint32_t n, int64_t* results) {
    struct cell* c = bedrock_cell(slot);
    uint32_t     pos = c->ring_tail;
    for (uint32_t i = 0; i < n; i++)
        c->ring->slots[(pos + i) % SYS_RING_SLOT_COUNT] = ops[i];
    c->ring->head = (pos + n) % SYS_RING_SLOT_COUNT;
    m.thread = slot;
    m.mailbox = true;
    CHECK(!cell_step(c));
    m.mailbox = false;
    m.thread = NO_THREAD;
    audit();
    CHECK(c->state == CELL_RUNNABLE && !c->stopping && c->ring_tail == c->ring->head);
    for (uint32_t i = 0; i < n; i++)
        results[i] = c->ring->slots[(pos + i) % SYS_RING_SLOT_COUNT].result;
}

/* The send returned a sequence. Even TAKEN across a parked WAIT must
 * leave the queued answer untouched until the ordinary receive. */
static void pull_after_parked_wait(void) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    uint32_t     both = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
    for (uint32_t k = 0; k < 2; k++) {
        a->ring->cq_tail = a->cq_head;
        b->ring->cq_tail = b->cq_head;
        CHECK(mail_op(k, (struct sys_slot){ .op = SYS_OP_NOP }) == 0);
    }
    a->ring->cq_tail = a->cq_head;
    b->ring->cq_tail = b->cq_head;
    uint32_t left, right;
    CHECK(object_create_channel(0, CHANNEL_BOTH, 0, &a->share, &left, &right));
    int64_t ah = give(a, left, both), bh = give(b, right, both);
    int64_t answer = mail_op(1, (struct sys_slot){ .op = SYS_OP_MSG_SEND, .a = (uint64_t)bh });
    CHECK(answer > 0);
    uint32_t before = a->cq_head;
    uint32_t pos = a->ring_tail;
    a->ring->slots[pos] = (struct sys_slot){ .op = SYS_OP_MSG_SEND, .a = (uint64_t)ah };
    a->ring->slots[(pos + 1) % SYS_RING_SLOT_COUNT] = (struct sys_slot){ .op = SYS_OP_WAIT };
    a->ring->slots[(pos + 2) % SYS_RING_SLOT_COUNT] = (struct sys_slot){
        .op = SYS_OP_MSG_RECV, .a = (uint64_t)ah, .b = 1, .flags = SYS_RECV_IF_SENT
    };
    a->ring->head = (pos + 3) % SYS_RING_SLOT_COUNT;
    m.thread = 0;
    m.mailbox = true;
    (void)cell_step(a);
    m.mailbox = false;
    m.thread = NO_THREAD;
    audit();
    int64_t sent = a->ring->slots[pos].result;
    CHECK(sent > 0 && a->state == CELL_WAITING && a->parked);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = (uint64_t)bh, .b = 1 }) == 0);
    CHECK(a->state == CELL_RUNNABLE && a->cq_head == before + 1);
    m.thread = 0;
    m.mailbox = true;
    (void)cell_step(a);
    m.mailbox = false;
    m.thread = NO_THREAD;
    audit();
    CHECK(a->state == CELL_RUNNABLE && a->ring_tail == a->ring->head);
    CHECK(a->ring->slots[(pos + 2) % SYS_RING_SLOT_COUNT].result == 0);
    CHECK(a->cq_head == before + 1);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = ah, .b = 1 }) == 0);
    CHECK(a->cq_head == before + 2);
    CHECK(mail_event(a, before)->kind == SYS_EVENT_TAKEN);
    const struct sys_event* e = mail_event(a, before + 1);
    CHECK(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)ah);
    CHECK(e->seq == (uint64_t)answer);
}

/* One step of slot's thread with a doorbell at the door, as mail_op
 * takes it, the cell left wherever the slots leave it. */
static bool mail_step(uint32_t slot) {
    m.thread = slot;
    m.mailbox = true;
    bool asleep = cell_step(bedrock_cell(slot));
    m.mailbox = false;
    m.thread = NO_THREAD;
    audit();
    return asleep;
}

/* A WAIT with a deadline (cell/sys.h, SYS_OP_WAIT). Reached already: 0 at
 * once. Not yet: the cell parks and its thread is to sleep no later
 * (cell_wake_by); every step before then leaves it asleep, and the one at
 * the deadline has the drain served on from the WAIT, which is 0, and the
 * slot behind it. An event before the deadline completes the WAIT with the
 * count, as it does one with no deadline. */
static void wait_deadline(void) {
    struct cell* a = bedrock_cell(0);
    a->ring->cq_tail = a->cq_head;
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_WAIT, .a = 1 }) == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_WAIT, .a = m.clock + 1000 }) == 0);
    CHECK(
        mail_op(0, (struct sys_slot){ .op = SYS_OP_WAIT, .a = 1, .b = UINT64_C(0x100000001) })
        == SYS_E_INVALID);
    for (uint32_t event = 0; event < 2; event++) {
        uint64_t until = event ? UINT64_MAX : m.clock + 20000;
        uint32_t pos = a->ring_tail;
        a->ring->slots[pos] = (struct sys_slot){ .op = SYS_OP_WAIT, .a = until };
        a->ring->slots[(pos + 1) % SYS_RING_SLOT_COUNT] = (struct sys_slot){ .op = SYS_OP_CLOCK };
        a->ring->head = (pos + 2) % SYS_RING_SLOT_COUNT;
        CHECK(!mail_step(0)); /* the doorbell: the cell parks */
        CHECK(a->state == CELL_WAITING && a->parked && a->ring_tail == pos);
        CHECK(cell_wake_by(a) == until && wake_by(a) == until);
        uint32_t sleeps = 0;
        if (event) {
            CHECK(mail_step(0) && a->state == CELL_WAITING); /* no deadline near: asleep */
            cell_committed(a, 7);
            CHECK(a->state == CELL_RUNNABLE);
            CHECK(!mail_step(0));
        } else {
            while (mail_step(0)) { /* Bound: a reading of the clock a step, 1000 ns each */
                CHECK(a->state == CELL_WAITING && a->ring_tail == pos && m.clock < until);
                CHECK(++sleeps < 32);
            }
            CHECK(sleeps > 0 && m.clock >= until);
        }
        CHECK(a->state == CELL_RUNNABLE && !a->parked && a->ring_tail == a->ring->head);
        CHECK(a->ring->slots[pos].result == (int64_t)event);
        CHECK(a->ring->slots[(pos + 1) % SYS_RING_SLOT_COUNT].result >= (int64_t)m.clock - 1000);
        a->ring->cq_tail = a->cq_head;
    }
}

static void wait_after_head(void) {
    struct cell* a = bedrock_cell(0);
    /* The second wait observes UINT32_MAX and wakes when the head wraps. */
    a->cq_head = UINT32_MAX - 2;
    a->ring->cq_head = a->cq_head;
    a->ring->cq_tail = a->cq_head;
    for (uint32_t arrives = 0; arrives < 2; arrives++) {
        uint32_t tail = a->ring->cq_tail;
        cell_committed(a, 7);
        uint64_t head = (uint64_t)a->cq_head + 1;
        uint64_t until = m.clock + 20000;
        uint32_t pos = a->ring_tail;
        a->ring->slots[pos] = (struct sys_slot){ .op = SYS_OP_WAIT, .a = until, .b = head };
        a->ring->head = (pos + 1) % SYS_RING_SLOT_COUNT;
        CHECK(!mail_step(0));
        CHECK(a->state == CELL_WAITING && a->ring_tail == pos);
        cell_deliver(a); /* a delivery with no new entry leaves it asleep */
        CHECK(mail_step(0) && a->state == CELL_WAITING);
        if (arrives) {
            cell_committed(a, 8);
            CHECK(a->state == CELL_RUNNABLE);
        } else {
            m.clock = until;
        }
        CHECK(!mail_step(0) && a->ring_tail == a->ring->head);
        CHECK(a->ring->slots[pos].result == (arrives ? 2 : 0));
        CHECK(a->ring->cq_tail == tail && a->cq_head - tail == 1 + arrives);
        if (arrives) {
            CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_WAIT, .b = head }) == 2);
        }
        a->ring->cq_tail = a->cq_head;
    }
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
        cell_committed(a, 1 + i);
    }
    uint64_t head = (uint64_t)a->cq_head + 1;
    CHECK(a->cq_head - a->ring->cq_tail == SYS_CQ_ENTRIES);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_WAIT, .b = head }) == SYS_E_FULL);
    CHECK(a->cq_head - a->ring->cq_tail == SYS_CQ_ENTRIES);
    a->ring->cq_tail = a->cq_head;
}

/* slot's cell rings n slots, having read its events, and its thread, or
 * the one it borrowed, takes the step. */
static void mail_ring(uint32_t slot, uint32_t thread, const struct sys_slot* ops, uint32_t n) {
    struct cell* c = bedrock_cell(slot);
    CHECK(c->state == CELL_RUNNABLE && c->ring_tail == c->ring->head);
    c->ring->cq_tail = c->cq_head;
    for (uint32_t i = 0; i < n; i++)
        c->ring->slots[(c->ring_tail + i) % SYS_RING_SLOT_COUNT] = ops[i];
    c->ring->head = (c->ring_tail + n) % SYS_RING_SLOT_COUNT;
    CHECK(!mail_step(thread));
}

/* The hand-off and a WAIT with a deadline (bedrock/cell.c, "The hand-off"). A
 * sends to B, which waits, and waits itself in the same doorbell, and A's
 * thread is lent to B. With no deadline on A's WAIT, B then parks on that
 * thread at a WAIT with a deadline, and the lend's end moves B's wake
 * word, so that B's own thread, asleep since before, sleeps until the
 * deadline and completes the WAIT. With a deadline on A's WAIT, B's task,
 * entered on A's thread, runs past it: the thread stops the task there
 * (vm_run), the lend ends at its next turn and moves B's wake word, so
 * that B runs on its own thread, and the turn after completes A's WAIT
 * with 0. The same with A paused by B on that thread, and the clock past
 * A's deadline before B resumes it: the thread runs B with no deadline
 * meanwhile, and the lend ends at the turn after the resume. The same
 * with A resumed by a third cell, C, on its own thread: the resume kicks
 * A's thread out of B's task for the deadline (cell_pause, lend_kick). A
 * waits again, for B's answer. */
static uint32_t lends[7]; /* untimed, timed, two pause cases, output, fault call, admission */

/* A capability to the Instance with WRITE, for CELL_PAUSE and ASSETS_BIND:
 * one c holds, or a new one where c holds none that handle finds (cell 1's,
 * the stream may have dropped; a cell the mailbox trace booted is given
 * none). */
static uint64_t instance_of(struct cell* c) {
    uint64_t          h = handle(c, SYS_OBJ_INSTANCE);
    const struct cap* k = cap_lookup(&c->caps, h, SYS_OBJ_INSTANCE);
    if (k != NULL && (k->rights & SYS_RIGHT_WRITE) != 0)
        return h;
    return (uint64_t)give(c, made(object_create_instance()), SYS_RIGHT_WRITE);
}

#ifndef RING_FUZZ
static void* finish_borrowed_write(void* arg) {
    struct cell* b = arg;
    m.thread = b->index;
    CHECK(!cell_step(b));
    return NULL;
}
#endif

/* A borrowed peer rings CLOCK, WRITE, NOP. Only the CLOCK can run on the
 * lender. The pending write runs once on the peer's own thread, even if the
 * lender's WAIT deadline passes with the console still blocked. */
static void borrowed_output(struct cell* a, struct cell* b, uint64_t until) {
    uint32_t pos = b->ring_tail;
    uint32_t w = (pos + 1) % SYS_RING_SLOT_COUNT, end = (pos + 2) % SYS_RING_SLOT_COUNT;
    uint64_t past = b->log_past, exits = b->exit_count;
    const struct sys_slot ops[] = {
        { .op = SYS_OP_CLOCK, .result = -1 },
        { .op = SYS_OP_WRITE, .a = put(b, "hello\n", 6), .b = 6, .result = -1 },
        { .op = SYS_OP_NOP, .result = -1 },
    };
    mail_ring(b->index, a->index, ops, 3);
    CHECK(!a->lent && !b->borrower && b->ring_tail == w && b->ring->tail == w);
    int64_t clock = b->ring->slots[pos].result;
    CHECK(clock > 0 && b->ring->slots[w].result == -1 && b->ring->slots[end].result == -1);

#ifndef RING_FUZZ
    stdout_case.block = true;
    stdout_case.entered = false;
    stdout_case.resume = false;
    pthread_t writer;
    CHECK(pthread_create(&writer, NULL, finish_borrowed_write, b) == 0);
    CHECK(pthread_mutex_lock(&stdout_case.mutex) == 0);
    while (!stdout_case.entered)
        CHECK(pthread_cond_wait(&stdout_case.changed, &stdout_case.mutex) == 0);
    CHECK(stdout_case.bytes == 6);
    bedrock_lock();
#else
    CHECK(!mail_step(b->index));
#endif
    uint32_t wait = a->ring_tail;
    if (m.clock < until)
        m.clock = until;
    m.thread = a->index;
    CHECK(!cell_step(a) && a->state == CELL_RUNNABLE);
    CHECK(a->ring->slots[wait].result == 0 && a->ring_tail == a->ring->head);
#ifndef RING_FUZZ
    CHECK(b->ring->slots[w].result == -1 && b->ring->slots[end].result == -1);
    m.thread = b->index;
    bedrock_unlock();
    stdout_case.resume = true;
    CHECK(pthread_cond_broadcast(&stdout_case.changed) == 0);
    CHECK(pthread_mutex_unlock(&stdout_case.mutex) == 0);
    CHECK(pthread_join(writer, NULL) == 0);
#endif
    m.thread = NO_THREAD;
    CHECK(b->ring_tail == b->ring->head && b->ring->slots[pos].result == clock);
    CHECK(b->ring->slots[w].result == 6 && b->ring->slots[end].result == 0);
    CHECK(b->log_past == past + 1 && b->exit_count == exits + 1);
}

/* The fault door services only its fixed slot, even with an ordinary
 * batch pending. A retained exit must never resume the task to get it again. */
static void borrowed_fault_call(struct cell* a, struct cell* b) {
    struct sys_slot* fault = (void*)cell_ram_at(b, SYS_FAULT_SLOT_IPA);
    *fault =
        (struct sys_slot){ .op = SYS_OP_WRITE, .a = put(b, "fault\n", 6), .b = 6, .result = -1 };
    uint32_t pos = b->ring_tail;
    b->ring->slots[pos] = (struct sys_slot){ .op = SYS_OP_NOP, .result = -1 };
    b->ring->head = (pos + 1) % SYS_RING_SLOT_COUNT;
    uint64_t exits = b->exit_count, past = b->log_past;
    m.fault_door = true;
    CHECK(!mail_step(a->index) && !m.fault_door && !a->lent && !b->borrower);
    CHECK(fault->result == -1 && b->log_past == past);
    CHECK(!mail_step(b->index));
    CHECK(fault->result == 6 && b->log_past == past + 1 && b->exit_count == exits + 1);
    CHECK(b->ring_tail == pos && b->ring->slots[pos].result == -1);
    CHECK(!mail_step(b->index) && b->ring_tail == b->ring->head && b->ring->slots[pos].result == 0);
}

static void wait_deadline_handoff(void) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    uint32_t     both = SYS_RIGHT_SEND | SYS_RIGHT_RECV, left, right;
    CHECK(object_create_channel(1, CHANNEL_BOTH, 0, &a->share, &left, &right));
    int64_t         ah = give(a, left, both), bh = give(b, right, both);
    struct sys_slot wait = { .op = SYS_OP_WAIT };
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = ah, .b = 7 }) == 7);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = bh, .b = 7 }) == 7);
    struct sys_slot send_wait[] = {
        { .op = SYS_OP_MSG_SEND, .a = (uint64_t)ah }, wait, { .op = SYS_OP_CLOCK }
    };
    struct cell*    c = bedrock_cell(2);
    struct sys_slot pause = { .op = SYS_OP_CELL_PAUSE, .a = instance_of(b), .c = SYS_PAUSE };
    struct sys_slot resume = pause;
    resume.c = SYS_RESUME;
    for (uint32_t how = 0; how < 7; how++) {
        uint32_t timed = how != 0;
        if (how == 3) /* booted by the mailbox trace, its doorbells mail_op's alone */
            CHECK(
                live(c) && c->state == CELL_RUNNABLE && !c->stopping && !c->paused
                && c->ring_tail == c->ring->head);
        mail_ring(1, 1, &wait, 1);
        CHECK(b->state == CELL_WAITING && mail_step(1));
        uint64_t until = timed ? m.clock + 20000 : 0;
        send_wait[1].a = until;
        /* A CLOCK after the timed WAIT must still allow the lend (lends[1]). */
        mail_ring(0, 0, send_wait, how == 1 ? 3 : 2);
        CHECK(a->state == CELL_WAITING && b->state == CELL_RUNNABLE);
        CHECK(
            a->ring->slots[(a->ring_tail + SYS_RING_SLOT_COUNT - 1) % SYS_RING_SLOT_COUNT].result
            == 0);
        CHECK(cell_wake_by(a) == until);
        if (a->lent == NULL) { /* where a seed's world refuses the lend */
            CHECK(b->borrower == NULL);
            CHECK(!mail_step(1) && b->state == CELL_RUNNABLE); /* B's own thread: its WAIT, 1 */
        } else if (how == 6) {
            /* A's deadline can expire before B starts reclaiming. */
            lends[how]++;
            CHECK(!mail_step(0) && b->state == CELL_RUNNABLE);
            uint32_t        pos = b->ring_tail;
            struct sys_slot create = { .op = SYS_OP_MEM_CREATE, .a = SYS_BLOCK_SIZE };
            host_pressure = true;
            mail_ring(1, 0, &create, 1);
            CHECK(!a->lent && !b->borrower && b->ring_tail == pos && host_pressure);
            if (m.clock < until)
                m.clock = until;
            CHECK(!mail_step(0) && a->state == CELL_RUNNABLE && host_pressure);
            CHECK(!mail_step(1) && !host_pressure);
            int64_t h = b->ring->slots[pos].result;
            CHECK(
                h > 0
                && mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)h }) == 0);
            mail_ring(0, 0, &wait, 1);
        } else if (how == 5) {
            lends[how]++;
            CHECK(!mail_step(0) && b->state == CELL_RUNNABLE);
            borrowed_fault_call(a, b);
        } else if (how == 4) {
            lends[how]++;
            CHECK(!mail_step(0) && b->state == CELL_RUNNABLE);
            borrowed_output(a, b, until);
            mail_ring(0, 0, &wait, 1);
            CHECK(a->state == CELL_WAITING && cell_wake_by(a) == 0);
        } else if (timed) {
            CHECK(a->lent == b && b->borrower == a);
            lends[how]++;
            CHECK(!mail_step(0) && b->state == CELL_RUNNABLE); /* on A's thread: B's WAIT */
            uint32_t word = b->wake;
            if (how >= 2) {
                mail_ring(1, 0, &pause, 1);
                CHECK(a->paused && a->lent == b && cell_wake_by(a) == 0);
                m.clock = m.clock > until ? m.clock : until; /* B ran past it, with no deadline */
                CHECK(!b->vm.kicked);
                if (how == 2) {
                    mail_ring(1, 0, &resume, 1); /* on A's thread: its next turn sees it */
                    CHECK(!b->vm.kicked);
                } else {
                    struct sys_slot r = { .op = SYS_OP_CELL_PAUSE, .c = SYS_RESUME };
                    r.a = instance_of(c);
                    c->ring->cq_tail = c->cq_head;
                    CHECK(mail_op(2, r) == 0);
                    CHECK(b->vm.kicked); /* out of B's task, for A's deadline */
                }
                CHECK(!a->paused && a->lent == b && cell_wake_by(a) == until);
            } else {
                m.at_until = true;
                CHECK(!mail_step(0) && !m.at_until && m.clock >= until); /* to A's deadline */
            }
            CHECK(a->lent == b && b->state == CELL_RUNNABLE);
            CHECK(!mail_step(0)); /* the lend's end */
            CHECK(a->lent == NULL && b->borrower == NULL && b->wake != word);
            CHECK(a->state == CELL_WAITING && a->parked);
            uint32_t pos = a->ring_tail;
            CHECK(!mail_step(0) && a->state == CELL_RUNNABLE); /* A's WAIT, at its deadline */
            CHECK(a->ring->slots[pos].result == 0 && a->ring_tail == a->ring->head);
            if (how == 1)
                CHECK(a->ring->slots[(pos + 1) % SYS_RING_SLOT_COUNT].result >= (int64_t)until);
            mail_ring(0, 0, &wait, 1);
            CHECK(a->state == CELL_WAITING && cell_wake_by(a) == 0);
        } else {
            CHECK(a->lent == b && b->borrower == a);
            lends[how]++;
            CHECK(!mail_step(0) && b->state == CELL_RUNNABLE); /* on A's thread */
            until = m.clock + 20000;
            mail_ring(1, 0, &(struct sys_slot){ .op = SYS_OP_WAIT, .a = until }, 1);
            CHECK(b->state == CELL_WAITING && b->borrower == a);
            uint32_t word = b->wake;
            CHECK(!mail_step(0)); /* the lend's end */
            CHECK(a->lent == NULL && b->borrower == NULL && cell_wake_by(b) == until);
            CHECK(b->wake != word);
            uint32_t sleeps = 0;
            while (mail_step(1)) /* Bound: a reading of the clock a step */
                CHECK(++sleeps < 32);
            CHECK(b->state == CELL_RUNNABLE && m.clock >= until);
            CHECK(mail_step(0) && a->state == CELL_WAITING); /* A waits on, for B's answer */
        }
        CHECK(b->ring_tail == b->ring->head);
        uint32_t answer = a->ring_tail;
        b->ring->cq_tail = b->cq_head;
        CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_MSG_SEND, .a = (uint64_t)bh }) == 0);
        CHECK(a->state == CELL_RUNNABLE && !mail_step(0) && a->ring_tail == a->ring->head);
        CHECK(a->ring->slots[answer].result == 1);
    }
    a->ring->cq_tail = a->cq_head;
    b->ring->cq_tail = b->cq_head;
}

/* What a SYS_RECV_IF_SENT pull made now answers, as any MSG_RECV: the
 * credits out when nothing waits on the endpoint, and SYS_E_CLOSED with
 * the CLOSED event when no SEND on the peer exists and the queue is
 * empty. (0 with a message that waited: pull_if_sent's first case.) */
static void pull_made_now(void) {
    struct cell*    a = bedrock_cell(0);
    struct cell*    b = bedrock_cell(1);
    uint32_t        both = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
    struct sys_slot ops[2];
    int64_t         r[2];
    for (uint32_t closed = 0; closed < 2; closed++) {
        for (uint32_t k = 0; k < 2; k++) { /* earlier runs' events read, and what they let in */
            a->ring->cq_tail = a->cq_head;
            b->ring->cq_tail = b->cq_head;
            CHECK(mail_op(k, (struct sys_slot){ .op = SYS_OP_NOP }) == 0);
        }
        a->ring->cq_tail = a->cq_head;
        b->ring->cq_tail = b->cq_head;
        uint32_t left, right;
        CHECK(object_create_channel(1, CHANNEL_BOTH, 0, &a->share, &left, &right));
        int64_t  ah = give(a, left, both);
        int64_t  bh = give(b, right, closed ? SYS_RIGHT_RECV : both);
        uint32_t before = a->cq_head;
        ops[0] = (struct sys_slot){ .op = SYS_OP_MSG_SEND, .a = ah };
        ops[1] =
            (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = ah, .b = 1, .flags = SYS_RECV_IF_SENT };
        mail_ops(0, ops, 2, r);
        CHECK(r[0] == 0);
        if (closed) {
            CHECK(r[1] == SYS_E_CLOSED && a->cq_head == before + 1);
            CHECK(mail_event(a, before)->kind == SYS_EVENT_CLOSED);
            continue;
        }
        CHECK(r[1] == 1 && a->cq_head == before);
        CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_MSG_SEND, .a = bh }) == 0);
        CHECK(a->cq_head == before + 1); /* the credit was out */
        CHECK(mail_event(a, before)->kind == SYS_EVENT_MESSAGE);
    }
}

static void pull_if_sent(void) {
    struct cell*    a = bedrock_cell(0);
    struct cell*    b = bedrock_cell(1);
    uint32_t        both = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
    struct sys_slot ops[3];
    int64_t         r[3];
    int64_t         last = 0;
    /* Immediate, pending then taken, pending then closed, refused. */
    for (uint32_t how = 0; how < 4; how++) {
        int pending = how == 1 || how == 2;
        for (uint32_t k = 0; k < 2; k++) { /* earlier runs' events read, and what they let in */
            a->ring->cq_tail = a->cq_head;
            b->ring->cq_tail = b->cq_head;
            CHECK(mail_op(k, (struct sys_slot){ .op = SYS_OP_NOP }) == 0);
        }
        a->ring->cq_tail = a->cq_head;
        b->ring->cq_tail = b->cq_head;
        uint32_t left, right;
        CHECK(object_create_channel(pending ? 0 : 1, CHANNEL_BOTH, 0, &a->share, &left, &right));
        int64_t ah = give(a, left, both), bh = give(b, right, both);
        last = ah;
        int64_t answer = mail_op(1, (struct sys_slot){ .op = SYS_OP_MSG_SEND, .a = bh });
        CHECK(answer >= 0);
        uint32_t before = a->cq_head;
        ops[0] = (struct sys_slot){ .op = SYS_OP_MSG_SEND, .a = ah, .flags = how == 3 ? 0x80 : 0 };
        ops[1] =
            (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = ah, .b = 1, .flags = SYS_RECV_IF_SENT };
        ops[2] = ops[1];
        mail_ops(0, ops, 3, r);
        CHECK(how == 0 ? r[0] == 0 : pending ? r[0] > 0 : r[0] == SYS_E_INVALID);
        CHECK(r[1] == 0 && r[2] == 0);
        CHECK(a->cq_head == before + (how == 0 ? 1 : 0));
        if (how == 0) {
            const struct sys_event* e = mail_event(a, before);
            CHECK(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)ah);
        }
        if (!pending)
            continue;
        if (how == 1) {
            CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = bh, .b = 1 }) == 0);
        } else {
            CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = bh }) == 0);
        }
        CHECK(a->cq_head == before + 1 && a->pending == 0);
        const struct sys_event* note = mail_event(a, before);
        uint64_t                seq;
        CHECK(note->kind == (how == 1 ? SYS_EVENT_TAKEN : SYS_EVENT_CLOSED));
        CHECK(note->endpoint == (uint64_t)ah && note->size == sizeof seq);
        memcpy(&seq, note->payload, sizeof seq);
        CHECK(seq == (uint64_t)r[0]);
        CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = ah, .b = 1 }) == 0);
        CHECK(a->cq_head == before + 2);
        const struct sys_event* e = mail_event(a, before + 1);
        CHECK(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)ah);
        CHECK(answer == 0 || e->seq == (uint64_t)answer);
    }
    CHECK(
        mail_op(
            0,
            (struct sys_slot){
                .op = SYS_OP_MSG_RECV,
                .a = (uint64_t)last,
                .flags = SYS_RECV_CANCEL | SYS_RECV_IF_SENT })
        == SYS_E_INVALID);
    CHECK(
        mail_op(
            0,
            (struct sys_slot){
                .op = SYS_OP_MSG_RECV, .a = (uint64_t)last, .b = 2, .flags = SYS_RECV_IF_SENT })
        == SYS_E_INVALID);
    pull_made_now();
    pull_after_parked_wait();
    wait_deadline();
    wait_after_head();
    wait_deadline_handoff();
}

/* Querying or trying to pull on an alias must preserve the
 * existing pull and its MESSAGE must still name the original handle. */
static void counted_alias(void) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    a->ring->cq_tail = a->cq_head;
    b->ring->cq_tail = b->cq_head;
    uint32_t left, right;
    CHECK(object_create_channel(1, CHANNEL_BOTH, 0, &a->share, &left, &right));
    int64_t         original = give(a, left, SYS_RIGHT_RECV);
    int64_t         alias = give(a, left, SYS_RIGHT_RECV);
    int64_t         sender = give(b, right, SYS_RIGHT_SEND);
    struct sys_slot count = {
        .op = SYS_OP_MSG_RECV, .a = (uint64_t)alias, .flags = SYS_RECV_IDENTIFY
    };
    struct sys_slot send = { .op = SYS_OP_MSG_SEND, .a = (uint64_t)sender };
    CHECK(
        mail_op(
            1,
            (struct sys_slot){
                .op = SYS_OP_MSG_RECV, .a = (uint64_t)sender, .flags = SYS_RECV_IDENTIFY })
        == SYS_E_RIGHTS);
    uint32_t before = a->cq_head;
    int64_t  token = mail_op(0, count);
    CHECK(token > 0 && !(token & 1));
    CHECK(
        mail_op(
            0,
            (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = original, .flags = SYS_RECV_IDENTIFY })
        == token);
    CHECK(mail_op(1, send) == 0 && a->cq_head == before);
    CHECK(
        mail_op(0, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = (uint64_t)original, .b = 2 })
        == 1);
    CHECK(a->cq_head == before + 1 && mail_event(a, before)->endpoint == (uint64_t)original);
    CHECK(mail_op(0, count) == token);
    count.b = 1;
    CHECK(mail_op(0, count) == SYS_E_INVALID);
    count.b = 0;
    count.flags = SYS_RECV_CANCEL;
    CHECK(mail_op(0, count) == 0);
    count.flags = 0;
    count.b = 1;
    CHECK(mail_op(0, count) == SYS_E_BUSY);
    count.b = 0;
    count.flags = SYS_RECV_IDENTIFY | SYS_RECV_CANCEL;
    CHECK(mail_op(0, count) == SYS_E_INVALID);
    count.flags = SYS_RECV_IDENTIFY | SYS_RECV_IF_SENT;
    CHECK(mail_op(0, count) == SYS_E_INVALID);
    count.flags = 0;
    CHECK(mail_op(0, count) == SYS_E_INVALID);
    CHECK(mail_op(1, send) == 0);
    CHECK(a->cq_head == before + 2 && mail_event(a, before + 1)->endpoint == (uint64_t)original);
    /* Once the owner leaves, a future send waits for the alias to pull. */
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = original, .b = 1 }) == 1);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)original }) == 0);
    CHECK(mail_op(1, send) == 0 && a->cq_head == before + 2);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = alias, .b = 1 }) == 0);
    CHECK(a->cq_head == before + 3 && mail_event(a, before + 2)->endpoint == (uint64_t)alias);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)alias }) == 0);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)sender }) == 0);
}

/* Closing with a full CQ leaves a credit cancelable. Once CLOSED
 * reaches the CQ it belongs to the cell, just like an accepted value. */
static void cancel_at_close(void) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    a->ring->cq_tail = a->cq_head;
    b->ring->cq_tail = b->cq_head;
    uint32_t left, right;
    CHECK(object_create_channel(1, CHANNEL_TO_FIRST, 0, &a->share, &left, &right));
    uint64_t        rx = give(a, left, SYS_RIGHT_RECV);
    uint64_t        tx = give(b, right, SYS_RIGHT_SEND);
    struct sys_slot pull = { .op = SYS_OP_MSG_RECV, .a = rx, .b = SYS_CQ_ENTRIES };
    struct sys_slot cancel = { .op = SYS_OP_MSG_RECV, .a = rx, .b = 1, .flags = SYS_RECV_CANCEL };
    CHECK(mail_op(0, pull) == SYS_CQ_ENTRIES);
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++)
        CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_MSG_SEND, .a = tx }) == 0);
    uint32_t full = a->cq_head;
    CHECK(full - a->ring->cq_tail == SYS_CQ_ENTRIES);
    pull.b = 1;
    CHECK(mail_op(0, pull) == 1);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = tx }) == 0);
    CHECK(mail_op(0, cancel) == 1);
    a->ring->cq_tail = full;
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_NOP }) == 0 && a->cq_head == full);
    CHECK(mail_op(0, pull) == SYS_E_CLOSED);
    CHECK(mail_op(0, cancel) == 0 && a->cq_head == full + 1);
    const struct sys_event* e = mail_event(a, full);
    CHECK(e->kind == SYS_EVENT_CLOSED && e->endpoint == rx);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = rx }) == 0);
}

/* Only a sole, nondelegable device reader can reserve future arrivals.
 * Model grants co-held by two cells, a RECV in transit, and the last slot
 * receiving no credit from a dropped slot in this cell. */
static void counted_port(void) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    a->ring->cq_tail = a->cq_head;
    b->ring->cq_tail = b->cq_head;
    uint32_t left, right;
    CHECK(object_create_channel(1, CHANNEL_BOTH, 0, &a->share, &left, &right));
    uint64_t        owner = give(b, left, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
    uint64_t        sender = give(b, right, SYS_RIGHT_SEND);
    struct sys_slot count = { .op = SYS_OP_MSG_RECV, .a = owner, .flags = SYS_RECV_IDENTIFY };
    bound_port_peer = right;
    CHECK((mail_op(1, count) & 1) == 0); /* sole but duplicable */
    uint64_t reader = give(a, left, SYS_RIGHT_RECV);
    count.a = reader;
    int64_t token = mail_op(0, count);
    CHECK(token > 0 && !(token & 1)); /* owner still holds RECV in b */
    uint32_t tx, rx;
    CHECK(object_create_channel(1, CHANNEL_BOTH, 0, &a->share, &tx, &rx));
    uint64_t out = give(b, tx, SYS_RIGHT_SEND), in = give(a, rx, SYS_RIGHT_RECV);
    CHECK(
        mail_op(0, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = in, .flags = SYS_RECV_IDENTIFY })
        > 0);
    struct sys_attachment at = {
        .handle = owner, .rights = SYS_RIGHT_RECV, .disposition = SYS_CAP_MOVE
    };
    m.scratch = 0;
    CHECK(
        mail_op(
            1,
            (struct sys_slot){
                .op = SYS_OP_MSG_SEND, .a = out, .d = put(b, &at, sizeof at), .e = 1 })
        == 0);
    CHECK(mail_op(0, count) == token); /* b's slot is gone, but its grant is queued */
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = in, .b = 1 }) == 0);
    const struct sys_event* gift = mail_event(a, a->cq_head - 1);
    CHECK(gift->kind == SYS_EVENT_MESSAGE && gift->endpoint == in && gift->ncaps == 1);
    uint64_t old = gift->caps[0];
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = old, .b = 1 }) == 1);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = old }) == 0);
    CHECK(mail_op(0, count) == (token | 1)); /* unused demand expired */
    CHECK(
        mail_op(
            0, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = reader, .flags = SYS_RECV_CANCEL })
        == 0);
    CHECK(mail_op(0, count) == (token | 1));
    bound_port_peer = UINT32_MAX;
    CHECK(mail_op(0, count) == token); /* a plain Channel */
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = reader }) == 0);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = sender }) == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = in }) == 0);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = out }) == 0);
}

/* A bounded poll through an alias leaves all earlier credits and their
 * delivery handle intact. A full CQ defers even a ready message until a
 * fresh poll. Draining the closed endpoint yields no unsolicited CLOSED. */
static void poll_alias(void) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    a->ring->cq_tail = a->cq_head;
    b->ring->cq_tail = b->cq_head;
    uint32_t left, right;
    CHECK(object_create_channel(3, CHANNEL_BOTH, 0, &a->share, &left, &right));
    uint64_t        original = give(a, left, SYS_RIGHT_RECV), alias = give(a, left, SYS_RIGHT_RECV);
    uint64_t        sender = give(b, right, SYS_RIGHT_SEND);
    struct sys_slot pull = { .op = SYS_OP_MSG_RECV, .a = original, .b = SYS_CQ_ENTRIES };
    struct sys_slot poll = {
        .op = SYS_OP_MSG_RECV, .a = alias, .flags = SYS_RECV_NOW, .b = SYS_CQ_ENTRIES
    };
    struct sys_slot send = { .op = SYS_OP_MSG_SEND, .a = sender };
    struct sys_slot invalid = poll;
    invalid.b = 0;
    CHECK(mail_op(0, invalid) == SYS_E_INVALID);
    invalid.b = SYS_CQ_ENTRIES + 1;
    CHECK(mail_op(0, invalid) == SYS_E_INVALID);
    invalid = poll;
    invalid.flags |= SYS_RECV_IDENTIFY;
    CHECK(mail_op(0, invalid) == SYS_E_INVALID);
    invalid = poll;
    invalid.a = sender;
    CHECK(mail_op(1, invalid) == SYS_E_RIGHTS);

    uint32_t first = a->cq_head;
    CHECK(mail_op(0, poll) == 0);
    CHECK(mail_op(0, pull) == SYS_CQ_ENTRIES && mail_op(0, poll) == SYS_E_BUSY);
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
        CHECK(mail_op(1, send) == 0 && a->cq_head == first + i + 1);
        const struct sys_event* e = mail_event(a, first + i);
        CHECK(e->kind == SYS_EVENT_MESSAGE && e->endpoint == original);
    }
    uint32_t full = a->cq_head;
    CHECK(mail_op(1, send) == 0 && mail_op(1, send) == 0 && mail_op(1, send) == 0);
    CHECK(mail_op(0, poll) == 0 && a->cq_head == full);
    a->ring->cq_tail = full;
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_NOP }) == 0 && a->cq_head == full);
    poll.b = 2;
    CHECK(mail_op(0, poll) == 2 && a->cq_head == full + 2);
    const struct sys_event* first_polled = mail_event(a, full);
    CHECK(first_polled->kind == SYS_EVENT_MESSAGE && first_polled->endpoint == alias);
    const struct sys_event* second = mail_event(a, full + 1);
    CHECK(
        second->kind == SYS_EVENT_MESSAGE && second->endpoint == alias
        && second->seq > first_polled->seq);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = sender }) == 0);
    CHECK(mail_op(0, poll) == 1 && a->cq_head == full + 3);
    const struct sys_event* last = mail_event(a, full + 2);
    CHECK(last->kind == SYS_EVENT_MESSAGE && last->endpoint == alias && last->seq > second->seq);
    CHECK(mail_op(0, poll) == SYS_E_CLOSED && a->cq_head == full + 3);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = alias }) == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = original }) == 0);
}

/* A single poll must post the entire full queue before the cell can issue
 * another receive. Check the contents in place without advancing the CQ tail. */
static void poll_full_batch(void) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    a->ring->cq_tail = a->cq_head;
    b->ring->cq_tail = b->cq_head;
    uint32_t left, right;
    CHECK(object_create_channel(SYS_CHANNEL_DEPTH, CHANNEL_BOTH, 0, &a->share, &left, &right));
    uint64_t reader = give(a, left, SYS_RIGHT_RECV);
    uint64_t sender = give(b, right, SYS_RIGHT_SEND);
    CHECK(
        mail_op(
            0, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = reader, .flags = SYS_RECV_IDENTIFY })
        > 0);
    uint32_t first = a->cq_head;
    uint8_t  bytes[SYS_MSG_MAX];
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
        memset(bytes, (int)(i + 1), sizeof bytes);
        CHECK(
            mail_op(
                1,
                (struct sys_slot){
                    .op = SYS_OP_MSG_SEND,
                    .a = sender,
                    .b = put(b, bytes, sizeof bytes),
                    .c = sizeof bytes })
            == 0);
    }
    CHECK(a->cq_head == first);
    CHECK(
        mail_op(
            0,
            (struct sys_slot){
                .op = SYS_OP_MSG_RECV, .a = reader, .b = SYS_CQ_ENTRIES, .flags = SYS_RECV_NOW })
        == SYS_CQ_ENTRIES);
    CHECK(a->cq_head == first + SYS_CQ_ENTRIES && a->ring->cq_tail == first);
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
        const struct sys_event* e = mail_event(a, first + i);
        CHECK(e->kind == SYS_EVENT_MESSAGE && e->endpoint == reader && e->size == sizeof bytes);
        memset(bytes, (int)(i + 1), sizeof bytes);
        CHECK(memcmp(e->payload, bytes, sizeof bytes) == 0);
    }
    a->ring->cq_tail = a->cq_head;
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = reader }) == 0);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = sender }) == 0);
}

/* On a bidirectional channel, a pending send's TAKEN and a peer's reply
 * compete for the next free slot on the same CQ (docs/mailbox.md 4).
 * Start with empty CQs and retire one entry per doorbell. */
static void reply_after_completion(void) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    uint32_t     left, right;
    CHECK(object_create_channel(0, CHANNEL_BOTH, 0, &a->share, &left, &right));
    uint32_t        both = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
    uint64_t        ah = give(a, left, both), bh = give(b, right, both);
    struct sys_slot request = { .op = SYS_OP_MSG_SEND, .a = ah };
    struct sys_slot reply = { .op = SYS_OP_MSG_SEND, .a = bh };

    uint32_t start = a->cq_head, peer_start = b->cq_head;
    CHECK(start == a->ring->cq_tail && peer_start == b->ring->cq_tail);
    CHECK(
        mail_op(0, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = ah, .b = SYS_CQ_ENTRIES })
        == SYS_CQ_ENTRIES);
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
        CHECK(mail_op(1, reply) == 0);
        const struct sys_event* e = mail_event(a, start + i);
        CHECK(e->kind == SYS_EVENT_MESSAGE && e->endpoint == ah);
    }
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = ah, .b = 2 }) == 2);
    int64_t sent = mail_op(0, request);
    CHECK(sent > 0 && b->cq_head == peer_start);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = bh, .b = 1 }) == 0);
    const struct sys_event* received = mail_event(b, peer_start);
    CHECK(
        received->kind == SYS_EVENT_MESSAGE && received->endpoint == bh
        && received->seq == (uint64_t)sent);
    int64_t  answer = mail_op(1, reply);
    uint32_t full = start + SYS_CQ_ENTRIES;
    CHECK(answer > sent && a->cq_head == full && a->note_count == 1);

    a->ring->cq_tail++;
    /* Either A rings, or resuming the port on B's doorbell offers its EOF
     * to A. In both cases TAKEN has the first freed entry. */
    bool port = (next() & 1) != 0;
    if (port)
        m.port_eof = left + 1;
    CHECK(mail_op(port ? 1 : 0, (struct sys_slot){ .op = SYS_OP_NOP }) == 0);
    CHECK(!m.port_eof && a->cq_head == full + 1);
    const struct sys_event* note = mail_event(a, full);
    uint64_t                seq;
    CHECK(note->kind == SYS_EVENT_TAKEN && note->endpoint == ah && note->size == sizeof seq);
    memcpy(&seq, note->payload, sizeof seq);
    CHECK(seq == (uint64_t)sent && a->pending == 0 && b->pending == 1);

    a->ring->cq_tail++;
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_NOP }) == 0 && a->cq_head == full + 2);
    const struct sys_event* next = mail_event(a, full + 1);
    CHECK(next->kind == SYS_EVENT_MESSAGE && next->endpoint == ah && next->seq == (uint64_t)answer);
    CHECK(b->pending == 0 && b->cq_head == peer_start + 2);
    const struct sys_event* done = mail_event(b, peer_start + 1);
    CHECK(done->kind == SYS_EVENT_TAKEN && done->endpoint == bh && done->size == sizeof seq);
    memcpy(&seq, done->payload, sizeof seq);
    CHECK(seq == (uint64_t)answer);
    if (port) {
        a->ring->cq_tail++;
        CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_NOP }) == 0 && a->cq_head == full + 3);
        const struct sys_event* eof = mail_event(a, full + 2);
        CHECK(eof->kind == SYS_EVENT_MESSAGE && eof->endpoint == ah && !eof->size && !eof->ncaps);
        CHECK(eof->seq > (uint64_t)answer);
    }
}

/* One ROOM event at the end of c's CQ, naming handle. */
static void expect_room(struct cell* c, uint32_t before, uint64_t handle) {
    CHECK(c->cq_head == before + 1);
    const struct sys_event* e = mail_event(c, before);
    uint64_t                word = 1;
    CHECK(e->kind == SYS_EVENT_ROOM && e->endpoint == handle && e->size == sizeof word);
    memcpy(&word, e->payload, sizeof word);
    CHECK(word == 0 && e->seq == 0 && e->ncaps == 0);
}

/* A send with SYS_MSG_ROOM of the cell in slot, through handle. */
static int64_t send_room(uint32_t slot, int64_t handle) {
    return mail_op(
        slot,
        (struct sys_slot){ .op = SYS_OP_MSG_SEND, .a = (uint64_t)handle, .flags = SYS_MSG_ROOM });
}

/* A queue of depth 0 whose RECV cell 3 holds with no credit:
 * what is sent there stays pending. The receiving object; *recv the
 * holder's handle, *sending the object to give SEND on. */
static uint32_t room_queue(struct cell* t, int64_t* recv, uint32_t* sending) {
    uint32_t receiving;
    CHECK(object_create_channel(0, CHANNEL_BOTH, 3, &t->share, sending, &receiving));
    *recv = give(t, receiving, SYS_RIGHT_RECV);
    return receiving;
}

/* A sequence belongs to this incarnation even when the writer moves.
 * The cell may already be owed a completion when withdrawal arrives. */
static void withdraw_offers(struct cell* t) {
    struct cell*    c = bedrock_cell(0);
    uint32_t        sending;
    int64_t         rx;
    struct queue*   q = object_queue(room_queue(t, &rx, &sending));
    uint64_t        tx = (uint64_t)give(c, sending, SYS_RIGHT_SEND);
    uint32_t        had = c->pending, head = c->cq_head, received = t->cq_head;
    struct sys_slot send = { .op = SYS_OP_MSG_SEND, .a = tx, .flags = SYS_MSG_OFFER };
    CHECK(mail_op(0, send) == SYS_E_INVALID);
    send.flags |= SYS_MSG_ROOM;
    int64_t first = mail_op(0, send);
    int64_t middle = mail_op(0, send);
    send.flags = 0;
    int64_t post = mail_op(0, send);
    CHECK(first > 0 && middle > first && post > middle && q->count == 3);
    struct sys_slot cancel = { .op = SYS_OP_MSG_WITHDRAW };
    CHECK(mail_op(0, cancel) == SYS_E_INVALID);
    cancel.a = (uint64_t)post;
    CHECK(mail_op(0, cancel) == 0);
    cancel.a = (uint64_t)middle;
    CHECK(mail_op(1, cancel) == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = tx }) == 0);
    CHECK(mail_op(0, cancel) == 1 && mail_op(0, cancel) == 0);
    CHECK(c->pending == had + 2 && c->cq_head == head && q->count == 2);
    struct sys_slot poll = {
        .op = SYS_OP_MSG_RECV, .a = (uint64_t)rx, .b = 1, .flags = SYS_RECV_NOW
    };
    CHECK(mail_op(3, poll) == 1 && mail_event(t, received)->seq == (uint64_t)first);
    cancel.a = (uint64_t)first;
    CHECK(mail_op(0, cancel) == 0 && mail_event(c, head)->kind == SYS_EVENT_TAKEN);
    CHECK(mail_op(3, poll) == 1 && mail_event(t, received + 1)->seq == (uint64_t)post);
    CHECK(c->pending == had && c->cq_head == head + 2 && !q->count);
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)rx }) == 0);
    c->ring->cq_tail = c->cq_head;
    t->ring->cq_tail = t->cq_head;
}

/* A pending offer cannot reserve a reply. Two aliases share credit,
 * including an event that was already posted before the drop. */
static void withdraw_credit(struct cell* t) {
    uint32_t        sending;
    int64_t         rx;
    uint32_t        endpoint = room_queue(t, &rx, &sending);
    uint64_t        alias = (uint64_t)give(t, endpoint, SYS_RIGHT_RECV);
    uint64_t        tx = (uint64_t)give(t, sending, SYS_RIGHT_SEND);
    struct sys_slot ops[] = {
        { .op = SYS_OP_MSG_SEND, .a = tx, .flags = SYS_MSG_ROOM | SYS_MSG_OFFER },
        { .op = SYS_OP_MSG_RECV, .a = (uint64_t)rx, .b = 1, .flags = SYS_RECV_IF_SENT }
    };
    int64_t results[2];
    mail_ops(3, ops, 2, results);
    CHECK(results[0] > 0 && results[1] == 0);
    CHECK(
        mail_op(3, (struct sys_slot){ .op = SYS_OP_MSG_WITHDRAW, .a = (uint64_t)results[0] }) == 1);
    struct sys_slot pull = { .op = SYS_OP_MSG_RECV, .a = (uint64_t)rx, .b = 2 };
    CHECK(mail_op(3, pull) == 2);
    struct sys_slot now = { .op = SYS_OP_MSG_SEND, .a = tx, .flags = SYS_MSG_NOW };
    CHECK(mail_op(3, now) == 0);
    pull.flags = SYS_RECV_CANCEL;
    pull.a = alias;
    CHECK(mail_op(3, pull) == 0);
    pull.a = (uint64_t)rx;
    CHECK(mail_op(3, pull) == 1 && mail_op(3, pull) == 0);
    CHECK(mail_op(3, now) == SYS_E_FULL);
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = tx }) == 0);
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = alias }) == 0);
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)rx }) == 0);
    t->ring->cq_tail = t->cq_head;
}

/* The limit (cell/sys.h, SYS_SENDS_PENDING_MAX): a cell with as many
 * sends pending as it may have asks for room. A wait costs no pending send,
 * so each handle waits as below the limit, NOW or not. An ordinary send
 * hears of the first that ends too, by a ROOM for the whole cell, since a
 * reader that only polls never says that it is ready. Cell 0, which had
 * `had` pending, fills queues of its own to the limit, and cell 1 the one
 * it asks at. */
static void room_limit(struct cell* t, uint32_t had) {
    enum { QUEUES = SYS_SENDS_PENDING_MAX / SYS_CHANNEL_DEPTH + 1 };
    struct cell*    c = bedrock_cell(0);
    int64_t         rx[QUEUES];
    int64_t         tx[QUEUES];
    uint32_t        made = 0;
    uint32_t        sending = 0;
    struct sys_slot nop = { .op = SYS_OP_NOP };
    for (uint32_t n = 0; n < 4 && c->pending != had; n++) { /* what it was owed, read */
        c->ring->cq_tail = c->cq_head;
        CHECK(mail_op(0, nop) == 0);
    }
    CHECK(c->pending == had);
    for (uint32_t in_last = SYS_CHANNEL_DEPTH; c->pending < SYS_SENDS_PENDING_MAX; in_last++) {
        if (in_last == SYS_CHANNEL_DEPTH) {
            CHECK(made < QUEUES - 1);
            room_queue(t, &rx[made], &sending);
            tx[made] = give(c, sending, SYS_RIGHT_SEND);
            made++;
            in_last = 0;
        }
        struct sys_slot plain = { .op = SYS_OP_MSG_SEND, .a = (uint64_t)tx[made - 1] };
        CHECK(mail_op(0, plain) > 0);
    }
    struct queue* q = object_queue(room_queue(t, &rx[made], &sending));
    tx[made] = give(c, sending, SYS_RIGHT_SEND);
    int64_t         other = give(bedrock_cell(1), sending, SYS_RIGHT_SEND);
    uint32_t        others = bedrock_cell(1)->pending;
    struct sys_slot fill = { .op = SYS_OP_MSG_SEND, .a = (uint64_t)other };
    for (uint32_t i = 0; i < SYS_CHANNEL_DEPTH; i++)
        CHECK(mail_op(1, fill) > 0);
    CHECK(q->count == SYS_CHANNEL_DEPTH);
    struct sys_slot now = { .op = SYS_OP_MSG_SEND, .a = (uint64_t)tx[made] };
    CHECK(mail_op(0, now) == SYS_E_FULL);
    now.flags = SYS_MSG_NOW;
    CHECK(mail_op(0, now) == SYS_E_FULL && !c->needs_send_slot && !q->room_slot);
    now.flags |= SYS_MSG_ROOM;
    CHECK(mail_op(0, now) == SYS_E_AGAIN && mail_op(0, now) == SYS_E_AGAIN);
    CHECK(!c->needs_send_slot && q->room_slot && q->room_slot == q->room_last_slot);
    CHECK(send_room(1, other) == SYS_E_AGAIN && q->room_cell == 0 && q->room_last_cell == 1);
    CHECK(bedrock_cell(1)->pending == others + SYS_CHANNEL_DEPTH);
    /* an ordinary send where a pending one could go: a queue with space */
    int64_t       idle, ready;
    struct queue* empty = object_queue(room_queue(t, &idle, &sending));
    ready = give(c, sending, SYS_RIGHT_SEND);
    CHECK(send_room(0, ready) == SYS_E_AGAIN && c->needs_send_slot && empty->room_slot);
    CHECK(!empty->count && c->pending == SYS_SENDS_PENDING_MAX);
    t->ring->cq_tail = t->cq_head;
    c->ring->cq_tail = c->cq_head;
    uint32_t        head = c->cq_head;
    struct sys_slot pull = { .op = SYS_OP_MSG_RECV, .a = (uint64_t)rx[0], .b = 1 };
    CHECK(mail_op(3, pull) == 0 && mail_event(c, head)->kind == SYS_EVENT_TAKEN);
    expect_room(c, head + 1, 0);
    CHECK(!c->needs_send_slot && c->pending == SYS_SENDS_PENDING_MAX - 1);
    /* At the limit again. A withdrawal ends a send without a TAKEN. A WAIT in
     * that same doorbell must see the cell-wide ROOM before it can park. */
    struct sys_slot offer = {
        .op = SYS_OP_MSG_SEND, .a = (uint64_t)tx[0], .flags = SYS_MSG_ROOM | SYS_MSG_OFFER
    };
    int64_t last = mail_op(0, offer);
    CHECK(last > 0 && c->pending == SYS_SENDS_PENDING_MAX);
    CHECK(send_room(0, ready) == SYS_E_AGAIN && c->needs_send_slot);
    struct sys_slot ops[] = {
        { .op = SYS_OP_MSG_WITHDRAW, .a = (uint64_t)last }, { .op = SYS_OP_WAIT }
    };
    int64_t results[2];
    c->ring->cq_tail = head = c->cq_head;
    mail_ops(0, ops, 2, results);
    CHECK(results[0] == 1 && results[1] == 1);
    expect_room(c, head, 0);
    /* At the limit, a taker on another Channel than the pending sends': its
     * own sender hears of it, and sends at once. */
    CHECK(mail_op(0, offer) > 0 && c->pending == SYS_SENDS_PENDING_MAX);
    CHECK(send_room(0, ready) == SYS_E_AGAIN);
    c->ring->cq_tail = head = c->cq_head;
    pull.a = (uint64_t)idle;
    CHECK(mail_op(3, pull) == 1);
    expect_room(c, head, (uint64_t)ready);
    CHECK(send_room(0, ready) == 0 && c->pending == SYS_SENDS_PENDING_MAX);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)ready }) == 0);
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)idle }) == 0);
    t->ring->cq_tail = t->cq_head;
    c->ring->cq_tail = c->cq_head;
    for (uint32_t i = 0; i <= made; i++) { /* each queue closes: its sends are CLOSED */
        CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)rx[i] }) == 0);
        CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)tx[i] }) == 0);
    }
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)other }) == 0);
    for (uint32_t n = 0; n < 8 && c->pending != had; n++) { /* its CLOSEDs, read */
        c->ring->cq_tail = c->cq_head;
        CHECK(mail_op(0, nop) == 0);
    }
    CHECK(c->pending == had);
}

/* ROOMs that wait for the sender's CQ come among its TAKENs in the order
 * they arose. A handle told and not heard yet asks again and waits for
 * nothing more, and one dropped takes its ROOM along, from the front, the
 * middle and the end of what is owed. More handles wait at one queue than
 * a cell may have sends pending. */
static void room_owes(struct cell* t) {
    enum { WAITERS = SYS_SENDS_PENDING_MAX + 8 };
    struct cell*    c = bedrock_cell(0);
    uint32_t        sending, other_end;
    int64_t         rx, filled, h[WAITERS];
    struct queue*   q = object_queue(room_queue(t, &rx, &sending));
    uint32_t        had = c->pending;
    struct sys_slot nop = { .op = SYS_OP_NOP };
    struct sys_slot now = { .op = SYS_OP_MSG_SEND, .flags = SYS_MSG_NOW | SYS_MSG_ROOM };
    for (uint32_t i = 0; i < WAITERS; i++) {
        h[i] = give(c, sending, SYS_RIGHT_SEND);
        now.a = (uint64_t)h[i];
        CHECK(mail_op(0, now) == SYS_E_AGAIN);
    }
    CHECK(c->pending == had && !q->count);
    /* fill the CQ with TAKENs, and leave one TAKEN owed before the ROOMs */
    (void)room_queue(t, &filled, &other_end);
    uint64_t tx = (uint64_t)give(c, other_end, SYS_RIGHT_SEND);
    c->ring->cq_tail = c->cq_head;
    uint32_t head = c->cq_head;
    for (uint32_t i = 0; i <= SYS_CQ_ENTRIES; i++) {
        t->ring->cq_tail = t->cq_head;
        CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_MSG_SEND, .a = tx }) > 0);
        mail_op(3, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = (uint64_t)filled, .b = 1 });
    }
    CHECK(c->cq_head == head + SYS_CQ_ENTRIES && c->note_count == 1);
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = (uint64_t)rx, .b = 1 }) == 1);
    CHECK(!q->room_slot && !q->room_last_slot && c->owed_first && c->pending == had + 1);
    now.a = (uint64_t)h[1];
    CHECK(
        mail_op(
            3,
            (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = (uint64_t)rx, .flags = SYS_RECV_CANCEL })
        == 0);
    CHECK(mail_op(0, now) == SYS_E_AGAIN && !q->room_slot);
    uint32_t gone[] = { 0, WAITERS / 2, WAITERS - 1 };
    for (uint32_t i = 0; i < 3; i++) {
        CHECK(
            mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)h[gone[i]] }) == 0);
        h[gone[i]] = 0;
    }
    head = c->cq_head;
    c->ring->cq_tail = head;
    CHECK(mail_op(0, nop) == 0 && mail_event(c, head)->kind == SYS_EVENT_TAKEN);
    uint32_t at = head + 1;
    for (uint32_t i = 0; i < WAITERS; i++) {
        if (!h[i])
            continue;
        if (at == c->cq_head) {
            c->ring->cq_tail = c->cq_head;
            CHECK(mail_op(0, nop) == 0);
        }
        const struct sys_event* e = mail_event(c, at++);
        CHECK(e->kind == SYS_EVENT_ROOM && e->endpoint == (uint64_t)h[i]);
    }
    CHECK(at == c->cq_head && !c->owed_first && c->pending == had);
    c->ring->cq_tail = c->cq_head;
    for (uint32_t i = 0; i < WAITERS; i++)
        if (h[i])
            CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)h[i] }) == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = tx }) == 0);
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)rx }) == 0);
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)filled }) == 0);
    t->ring->cq_tail = t->cq_head;
}

/* A handle that waits for room leaves its cell's table in a message,
 * moved and then lent (bedrock/mailbox.c, attachment_sent): its wait goes with
 * it as with a dropped one's, no event comes, and the queue's list keeps
 * the other. The fuzzed streams fill no queue, so no stream has a waiter
 * to move. Cell 0 waits through two handles at a queue cell 1 filled,
 * and sends each on a buffered Channel to cell 3. */
static void room_leaves(struct cell* t) {
    struct cell*  c = bedrock_cell(0);
    int64_t       rx;
    uint32_t      sending, carrying, receiving;
    struct queue* q = object_queue(room_queue(t, &rx, &sending));
    CHECK(object_create_channel(2, CHANNEL_BOTH, 3, &t->share, &carrying, &receiving));
    int64_t         carried = give(t, receiving, SYS_RIGHT_RECV);
    int64_t         carrier = give(c, carrying, SYS_RIGHT_SEND);
    int64_t         other = give(bedrock_cell(1), sending, SYS_RIGHT_SEND);
    uint32_t        others = bedrock_cell(1)->pending;
    uint32_t        had = c->pending;
    struct sys_slot fill = { .op = SYS_OP_MSG_SEND, .a = (uint64_t)other };
    struct sys_slot nop = { .op = SYS_OP_NOP };
    for (uint32_t i = 0; i < SYS_CHANNEL_DEPTH; i++)
        CHECK(mail_op(1, fill) > 0);
    int64_t h[2];
    for (uint32_t i = 0; i < 2; i++) {
        h[i] = give(c, sending, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER);
        CHECK(send_room(0, h[i]) == SYS_E_AGAIN);
    }
    CHECK(c->pending == had && q->room_cell == 0 && q->room_slot != q->room_last_slot);
    uint32_t head = c->cq_head;
    for (uint32_t i = 0; i < 2; i++) { /* moved, then lent */
        struct sys_attachment at = { .handle = (uint64_t)h[i], .rights = SYS_RIGHT_SEND };
        at.disposition = i == 0 ? SYS_CAP_MOVE : SYS_CAP_LEND;
        m.scratch = 0;
        struct sys_slot send = { .op = SYS_OP_MSG_SEND, .a = (uint64_t)carrier, .e = 1 };
        send.d = put(c, &at, sizeof at);
        CHECK(mail_op(0, send) == 0);
        CHECK(c->pending == had && c->cq_head == head);
        if (i == 0) {
            CHECK(q->room_slot != 0 && q->room_slot == q->room_last_slot);
        } else {
            CHECK(q->room_slot == 0 && q->room_last_slot == 0);
        }
        audit();
    }
    /* the carrier closes with both queued: the loan comes back, and waits for nothing */
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)carried }) == 0);
    c->ring->cq_tail = c->cq_head;
    CHECK(mail_op(0, nop) == 0);
    CHECK(c->pending == had && q->room_slot == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)h[1] }) == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)carrier }) == 0);
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)rx }) == 0);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)other }) == 0);
    for (uint32_t n = 0; n < 8 && bedrock_cell(1)->pending != others; n++) { /* its CLOSEDs, read */
        bedrock_cell(1)->ring->cq_tail = bedrock_cell(1)->cq_head;
        CHECK(mail_op(1, nop) == 0);
    }
    CHECK(bedrock_cell(1)->pending == others && c->pending == had);
    audit();
}

/* NOW with ROOM never leaves a pending message. A rendezvous needs
 * both credit and CQ space. A competing send can use either first. */
static void room_rendezvous(struct cell* t) {
    struct cell*    c = bedrock_cell(0);
    uint32_t        sending;
    int64_t         rx;
    struct queue*   q = object_queue(room_queue(t, &rx, &sending));
    uint64_t        tx = (uint64_t)give(c, sending, SYS_RIGHT_SEND);
    struct sys_slot send = { .op = SYS_OP_MSG_SEND, .a = tx, .flags = SYS_MSG_NOW | SYS_MSG_ROOM };
    struct sys_slot pull = { .op = SYS_OP_MSG_RECV, .a = (uint64_t)rx, .b = 1 };
    uint32_t        had = c->pending;
    uint32_t        head = c->cq_head;
    CHECK(mail_op(0, send) == SYS_E_AGAIN && mail_op(0, send) == SYS_E_AGAIN);
    CHECK(q->count == 0 && q->room_slot && c->pending == had);
    struct sys_slot poll = pull;
    poll.flags = SYS_RECV_NOW;
    CHECK(mail_op(3, poll) == 0 && q->room_slot && c->cq_head == head);
    CHECK(send_room(0, (int64_t)tx) > 0); /* an ordinary send goes pending */
    CHECK(mail_op(3, pull) == 0);
    CHECK(c->cq_head == head + 1 && mail_event(c, head)->kind == SYS_EVENT_TAKEN);
    CHECK(q->room_slot && c->pending == had); /* credit spent on the older send */
    CHECK(mail_op(3, pull) == 1);
    expect_room(c, head + 1, tx);
    CHECK(send_room(0, (int64_t)tx) == 0); /* the wake reserved nothing */
    CHECK(mail_op(0, send) == SYS_E_AGAIN);
    head = c->cq_head;
    for (uint32_t left = SYS_CQ_ENTRIES - (t->cq_head - t->ring->cq_tail); left; left--) {
        CHECK(mail_op(3, pull) == 1);
        CHECK(mail_op(0, send) == 0);
    }
    expect_room(c, head, tx);
    CHECK(mail_op(3, pull) == 1);
    CHECK(mail_op(0, send) == SYS_E_AGAIN); /* credit alone */
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_NOP }) == 0 && q->room_slot);
    t->ring->cq_tail++;
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_NOP }) == 0);
    expect_room(c, head + 1, tx);
    CHECK(mail_op(0, send) == 0 && c->pending == had);
    CHECK(mail_op(0, send) == SYS_E_AGAIN);
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)rx }) == 0);
    expect_room(c, head + 2, tx);
    CHECK(mail_op(0, send) == SYS_E_CLOSED && c->pending == had);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = tx }) == 0);
    c->ring->cq_tail = c->cq_head;
    t->ring->cq_tail = t->cq_head;
}

/* Two senders refused at an empty message queue. A partial drain wakes
 * both. The larger message still cannot fit. The smaller wins the next
 * race too, then dropping the last RECV wakes the remaining writer. */
static void room_port(void) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    uint32_t     left, right;
    CHECK(object_create_channel(SYS_CHANNEL_DEPTH, CHANNEL_BOTH, 0, &a->share, &left, &right));
    uint64_t device = give(b, right, SYS_RIGHT_SEND);
    uint64_t reader = give(b, left, SYS_RIGHT_RECV);
    uint64_t x = give(a, left, SYS_RIGHT_SEND), y = give(b, left, SYS_RIGHT_SEND);
    bound_port_peer = right;
    port_space = 0;
    struct sys_slot big = { .op = SYS_OP_MSG_SEND, .a = x, .b = put(a, "abc", 3), .c = 3 };
    struct sys_slot small = { .op = SYS_OP_MSG_SEND, .a = y, .b = put(b, "d", 1), .c = 1 };
    CHECK(mail_op(0, big) == SYS_E_FULL);
    small.flags = SYS_MSG_NOW;
    CHECK(mail_op(1, small) == SYS_E_FULL && !object_queue(right)->room_slot);
    big.flags = SYS_MSG_ROOM;
    small.flags |= SYS_MSG_ROOM;
    uint32_t ah = a->cq_head, bh = b->cq_head;
    CHECK(mail_op(0, big) == SYS_E_AGAIN && mail_op(0, big) == SYS_E_AGAIN);
    CHECK(mail_op(1, small) == SYS_E_AGAIN);
    port_space = 1;
    cell_tell_room(right);
    expect_room(a, ah++, x);
    expect_room(b, bh, y);
    CHECK(mail_op(0, big) == SYS_E_AGAIN && mail_op(1, small) == 0 && !port_space);
    port_space = 3;
    cell_tell_room(right);
    expect_room(a, ah++, x);
    CHECK(mail_op(1, small) == 0 && mail_op(0, big) == SYS_E_AGAIN && port_space == 2);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = reader }) == 0);
    expect_room(a, ah, x);
    CHECK(mail_op(0, big) == SYS_E_CLOSED);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = x }) == 0);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = y }) == 0);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = device }) == 0);
    a->ring->cq_tail = a->cq_head;
    b->ring->cq_tail = b->cq_head;
}

/* Room at a full queue (docs/mailbox.md 3), where the trace's two senders
 * do not reach: three cells wait at one queue, and a waiter leaves the
 * list from its middle, its end and its front, by a drop and by its
 * cell's end. A take tells those left in the order they asked, after the
 * TAKEN of the send it completed; unknown flags are refused, one
 * without SYS_MSG_ROOM waits for nothing; the last RECV's drop tells the
 * waiters, whose send again is SYS_E_CLOSED. audit, after every doorbell,
 * checks each queue's list against the slots that wait. */
static void room_waiters(void) {
    struct cell* t = bedrock_cell(3);
    uint32_t     had[CELLS]; /* the sends earlier runs left pending: counted from them */
    for (uint32_t k = 0; k < CELLS; k++) { /* earlier runs' events read, and what they let in */
        CHECK(live(bedrock_cell(k)));
        bedrock_cell(k)->ring->cq_tail = bedrock_cell(k)->cq_head;
        CHECK(mail_op(k, (struct sys_slot){ .op = SYS_OP_NOP }) == 0);
        bedrock_cell(k)->ring->cq_tail = bedrock_cell(k)->cq_head;
        had[k] = bedrock_cell(k)->pending;
    }
    withdraw_offers(t);
    withdraw_credit(t);
    room_port();
    room_rendezvous(t);
    uint32_t sending, receiving;
    CHECK(object_create_channel(0, CHANNEL_BOTH, 3, &t->share, &sending, &receiving));
    int64_t th = give(t, receiving, SYS_RIGHT_RECV);
    int64_t h[3];
    for (uint32_t i = 0; i < 3; i++)
        h[i] = give(bedrock_cell(i), sending, SYS_RIGHT_SEND);
    struct sys_slot plain = { .op = SYS_OP_MSG_SEND, .a = (uint64_t)h[0] };
    for (uint32_t i = 0; i < SYS_CHANNEL_DEPTH; i++)
        CHECK(mail_op(0, plain) > 0); /* pending: the depth is 0 */
    struct queue* q = object_queue(receiving);
    CHECK(q->count == SYS_CHANNEL_DEPTH && bedrock_cell(0)->pending - had[0] == SYS_CHANNEL_DEPTH);

    plain.flags = SYS_MSG_NOW | SYS_MSG_ROOM | 4;
    CHECK(mail_op(0, plain) == SYS_E_INVALID);
    plain.a = (uint64_t)h[1];
    plain.flags = 0;
    CHECK(
        mail_op(1, plain) == SYS_E_FULL && bedrock_cell(1)->pending - had[1] == 0
        && q->room_slot == 0);
    plain.flags = SYS_MSG_NOW;
    CHECK(
        mail_op(1, plain) == SYS_E_FULL && bedrock_cell(1)->pending - had[1] == 0
        && q->room_slot == 0);

    /* 1, 2 and 0 wait, in that order; 1 asks twice and waits once */
    CHECK(send_room(1, h[1]) == SYS_E_AGAIN && send_room(2, h[2]) == SYS_E_AGAIN);
    CHECK(send_room(0, h[0]) == SYS_E_AGAIN && send_room(1, h[1]) == SYS_E_AGAIN);
    CHECK(bedrock_cell(1)->pending == had[1] && bedrock_cell(2)->pending == had[2]);
    CHECK(bedrock_cell(0)->pending - had[0] == SYS_CHANNEL_DEPTH);
    CHECK(q->room_cell == 1 && q->room_last_cell == 0);

    /* the middle one's handle leaves its table: no event */
    uint32_t before[3];
    for (uint32_t i = 0; i < 3; i++)
        before[i] = bedrock_cell(i)->cq_head;
    CHECK(mail_op(2, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)h[2] }) == 0);
    CHECK(bedrock_cell(2)->pending - had[2] == 0 && bedrock_cell(2)->cq_head == before[2]);
    CHECK(q->room_cell == 1 && q->room_last_cell == 0);

    /* a take: 0 hears the TAKEN of its oldest send, then its ROOM; 1 its ROOM */
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = (uint64_t)th, .b = 1 }) == 0);
    CHECK(q->count == SYS_CHANNEL_DEPTH - 1 && q->room_slot == 0 && q->room_last_slot == 0);
    expect_room(bedrock_cell(1), before[1], (uint64_t)h[1]);
    CHECK(mail_event(bedrock_cell(0), before[0])->kind == SYS_EVENT_TAKEN);
    expect_room(bedrock_cell(0), before[0] + 1, (uint64_t)h[0]);
    CHECK(
        bedrock_cell(1)->pending - had[1] == 0
        && bedrock_cell(0)->pending - had[0] == SYS_CHANNEL_DEPTH - 1);
    CHECK(bedrock_cell(2)->cq_head == before[2]);

    /* 1 sends again into the room: pending, and the queue is full */
    CHECK(
        send_room(1, h[1]) > 0 && q->count == SYS_CHANNEL_DEPTH
        && bedrock_cell(1)->pending - had[1] == 1);
    h[2] = give(bedrock_cell(2), sending, SYS_RIGHT_SEND);
    /* 0, 2 and 1 wait; the last leaves by a drop, then the first */
    CHECK(send_room(0, h[0]) == SYS_E_AGAIN && send_room(2, h[2]) == SYS_E_AGAIN);
    CHECK(send_room(1, h[1]) == SYS_E_AGAIN && bedrock_cell(1)->pending - had[1] == 1);
    CHECK(q->room_cell == 0 && q->room_last_cell == 1);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)h[1] }) == 0);
    CHECK(bedrock_cell(1)->pending - had[1] == 1 && q->room_cell == 0 && q->room_last_cell == 2);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)h[0] }) == 0);
    CHECK(bedrock_cell(0)->pending - had[0] == SYS_CHANNEL_DEPTH - 1);
    CHECK(q->room_cell == 2 && q->room_last_cell == 2);

    /* The last waiter ends. The taker frees two CQ entries for one
     * credited message and ENDED. Closing another endpoint during teardown
     * can deliver the message before ENDED. The dead waiter gets no ROOM. */
    before[2] = bedrock_cell(2)->cq_head;
    t->ring->cq_tail = t->cq_head;
    CHECK(
        mail_op(
            3, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = (uint64_t)th, .b = SYS_CQ_ENTRIES })
        == 0);
    CHECK(q->count == 0 && t->cq_head - t->ring->cq_tail == SYS_CQ_ENTRIES);
    expect_room(bedrock_cell(2), before[2], (uint64_t)h[2]);
    plain.a = (uint64_t)h[2];
    plain.flags = 0;
    for (uint32_t i = 0; i < SYS_CHANNEL_DEPTH; i++)
        CHECK(mail_op(2, plain) > 0);
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = (uint64_t)th, .b = 1 }) >= 0);
    CHECK(q->count == SYS_CHANNEL_DEPTH && send_room(2, h[2]) == SYS_E_AGAIN);
    CHECK(q->room_cell == 2 && bedrock_cell(2)->pending - had[2] == SYS_CHANNEL_DEPTH);
    int64_t object = object_create_cell(
        2, bedrock_cell(2)->incarnation, 2, &bedrock_cell(2)->share);
    CHECK(object >= 0); /* as a spawn names the cell it makes (spawn_root) */
    bedrock_cell(2)->cell_object = (uint32_t)object;
    int64_t         ended = give(t, (uint32_t)object, SYS_RIGHT_WRITE | SYS_RIGHT_TRANSFER);
    struct sys_slot take = { .op = SYS_OP_CELL_TAKE, .a = (uint64_t)ended };
    CHECK(mail_op(3, take) == SYS_E_AGAIN);
    uint32_t head = t->cq_head;
    t->ring->cq_tail += 2;
    before[2] = bedrock_cell(2)->cq_head;
    mail_op(2, (struct sys_slot){ .op = SYS_OP_EXIT });
    CHECK(
        bedrock_cell(2)->cq_head == before[2]
        && bedrock_cell(2)->note_count == 0); /* told nothing */
    CHECK(t->cq_head == head + 2);
    uint32_t notice = mail_event(t, head)->kind == SYS_EVENT_MESSAGE;
    CHECK(mail_event(t, head + notice)->kind == SYS_EVENT_ENDED);
    CHECK(mail_event(t, head + notice)->endpoint == (uint64_t)ended);
    CHECK(mail_event(t, head + 1 - notice)->kind == SYS_EVENT_MESSAGE);
    CHECK(q->count == SYS_CHANNEL_DEPTH - 1 && q->room_slot == 0 && q->room_last_slot == 0);
    /* Leave ENDED unread. Only the new holder can take the code, once. */
    struct cell* holder = bedrock_cell(1);
    CHECK(cell_cap_reserve(holder, 1) == 0);
    int64_t moved = cell_cap_move(t, cap_lookup(&t->caps, take.a, SYS_OBJ_CELL), holder);
    CHECK(mail_op(3, take) == SYS_E_INVALID);
    take.a = (uint64_t)moved;
    take.b = 1;
    CHECK(mail_op(1, take) == SYS_E_INVALID);
    take.b = 0;
    CHECK(mail_op(1, take) == -SYS_EXIT_FAULTED);
    CHECK(mail_op(1, take) == SYS_E_CLOSED);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = take.a }) == 0);
    cell_wake(boot_cell(2));
    had[2] = 0;
    audit();

    /* the last RECV goes while one waits: the CLOSED of its queued send,
     * then its ROOM, and the send again is closed */
    h[2] = give(bedrock_cell(2), sending, SYS_RIGHT_SEND);
    plain.a = (uint64_t)h[2];
    CHECK(mail_op(2, plain) > 0 && send_room(2, h[2]) == SYS_E_AGAIN);
    CHECK(bedrock_cell(2)->pending == 1);
    before[2] = bedrock_cell(2)->cq_head;
    CHECK(mail_op(3, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)th }) == 0);
    CHECK(mail_event(bedrock_cell(2), before[2])->kind == SYS_EVENT_CLOSED);
    expect_room(bedrock_cell(2), before[2] + 1, (uint64_t)h[2]);
    CHECK(bedrock_cell(2)->pending == 0 && send_room(2, h[2]) == SYS_E_CLOSED);
    CHECK(mail_op(2, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)h[2] }) == 0);
    room_limit(t, had[0]);
    room_owes(t);
    room_leaves(t);
    for (uint32_t k = 0; k < CELLS; k++) { /* what the takes and the close owed, read */
        bedrock_cell(k)->ring->cq_tail = bedrock_cell(k)->cq_head;
        CHECK(mail_op(k, (struct sys_slot){ .op = SYS_OP_NOP }) == 0);
        bedrock_cell(k)->ring->cq_tail = bedrock_cell(k)->cq_head;
        CHECK(bedrock_cell(k)->pending == had[k]);
    }
}

/* A blob table (cell/sys.h, SYS_OP_ASSETS_BIND): the holder of the Instance
 * binds a Space to a Memory it is writing and holds alone, once and then
 * after what it bound, to SYS_ASSET_OBJECTS_MAX and no further, and to no
 * frozen or shared one, nor past the room Bedrock lends for tables no share
 * pays for; a cell that reads the frozen table opens it; a share that
 * takes a table pays one object for each it binds; and Bedrock's holds of the
 * Space, and that charge, go when the table's last capability does, not
 * before. The audit after each doorbell counts them. */
static void blob_table_bound(void) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    uint64_t     instance = instance_of(a); /* none where the mailbox trace rebooted a */
    uint32_t     table = made(object_create_memory(IMAGE, 0, &a->share));
    uint32_t     space = fixture_space();
    uint64_t     ours = give(a, table, SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DUPLICATE);
    /* the binder's, as init takes it from sys.fs's SHARE_GRANT: charged */
    uint64_t        named = (uint64_t)charged(a, (int64_t)give(a, space, SYS_RIGHT_READ));
    static uint64_t handles[SYS_ASSET_OBJECTS_MAX];
    for (uint32_t i = 0; i < SYS_ASSET_OBJECTS_MAX; i++) {
        handles[i] = named;
    }
    uint32_t left, right;
    CHECK(object_create_channel(0, CHANNEL_BOTH, a->charged, cell_share(a), &left, &right));
    uint64_t        send = give(a, left, SYS_RIGHT_SEND);
    uint64_t        recv = give(a, right, SYS_RIGHT_RECV);
    struct sys_slot bind = { .op = SYS_OP_ASSETS_BIND, .a = instance, .b = ours, .d = 1 };
    bind.c = put(a, &send, sizeof send);
    CHECK(mail_op(0, bind) == SYS_E_INVALID);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = send }) == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = recv }) == 0);
    /* A retained catalog needs init, delegation, one holder and no
     * bindings. A table cannot name another bound table. */
    uint32_t catalog = made(object_create_memory(IMAGE, 0, &a->share));
    uint64_t bytes = give(a, catalog, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    uint64_t alias = give(a, catalog, SYS_RIGHT_READ);
    bind.c = put(a, &bytes, sizeof bytes);
    struct cell* prior = bedrock_init_cell;
    bedrock_init_cell = a;
    CHECK(mail_op(0, bind) == SYS_E_RIGHTS);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = alias }) == 0);
    bedrock_init_cell = NULL;
    CHECK(mail_op(0, bind) == SYS_E_RIGHTS);
    bedrock_init_cell = a;
    uint32_t outer = made(object_create_memory(IMAGE, 0, &a->share));
    bind.b = give(a, outer, SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DELEGATE);
    CHECK(mail_op(0, bind) == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = bytes }) == 0);
    uint64_t nested = give(a, outer, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = bind.b }) == 0);
    bind.b = ours;
    bind.c = put(a, &nested, sizeof nested);
    CHECK(mail_op(0, bind) == SYS_E_RIGHTS);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = nested }) == 0);
    CHECK(!m.objects[outer].kind && !m.objects[catalog].kind);
    for (uint32_t i = 0; i < 2; i++) {
        uint32_t obj = made(object_create_memory(IMAGE, 0, &a->share));
        uint32_t rights = i ? SYS_RIGHT_DELEGATE | SYS_RIGHT_WRITE : SYS_RIGHT_DUPLICATE;
        uint64_t deny = give(a, obj, SYS_RIGHT_READ | rights);
        bind.c = put(a, &deny, sizeof deny);
        CHECK(mail_op(0, bind) == SYS_E_RIGHTS);
        CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = deny }) == 0);
    }
    bedrock_init_cell = prior;
    bind.d = 2;
    bind.c = put(a, handles, sizeof handles);
    CHECK(mail_op(0, bind) == 0 && m.objects[space].holds == 3);
    bind.d = SYS_ASSET_OBJECTS_MAX - 2;
    CHECK(mail_op(0, bind) == 0 && m.objects[space].holds == 1 + SYS_ASSET_OBJECTS_MAX);
    bind.d = 1;
    CHECK(mail_op(0, bind) == SYS_E_INVALID && m.objects[space].holds == 1 + SYS_ASSET_OBJECTS_MAX);
    /* Bedrock lends room for one table's objects while no share pays for them */
    uint32_t other = made(object_create_memory(IMAGE, 0, &a->share));
    bind.b = give(a, other, SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DUPLICATE);
    CHECK(mail_op(0, bind) == SYS_E_FULL && m.objects[space].holds == 1 + SYS_ASSET_OBJECTS_MAX);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = bind.b }) == 0);
    CHECK(m.objects[other].kind == 0);
    bind.b = ours;
    /* Frozen: a READ copy, then the writable one dropped. Neither binds. */
    uint64_t frozen = give(a, table, SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE);
    CHECK(mail_op(0, bind) == SYS_E_RIGHTS);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = ours }) == 0);
    bind.b = frozen;
    CHECK(mail_op(0, bind) == SYS_E_RIGHTS);
    CHECK(m.objects[table].writers == 0 && m.objects[space].holds == 1 + SYS_ASSET_OBJECTS_MAX);

    uint64_t        theirs = give(b, table, SYS_RIGHT_READ);
    struct sys_slot open = { .op = SYS_OP_ASSET_OPEN, .a = theirs, .b = SYS_ASSET_OBJECTS_MAX };
    CHECK(mail_op(1, open) == SYS_E_INVALID);
    open.b = SYS_ASSET_OBJECTS_MAX - 1;
    int64_t opened = mail_op(1, open);
    CHECK(opened > 0 && m.objects[space].holds == 2 + SYS_ASSET_OBJECTS_MAX);
    const struct cap* k = cap_lookup(&b->caps, (uint64_t)opened, SYS_OBJ_SPACE);
    CHECK(k != NULL && k->object == space && k->rights == SYS_RIGHT_READ);

    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = frozen }) == 0);
    CHECK(m.objects[table].kind == SYS_OBJ_MEMORY);
    CHECK(m.objects[space].holds == 2 + SYS_ASSET_OBJECTS_MAX);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = theirs }) == 0);
    CHECK(m.objects[table].kind == 0 && m.objects[space].holds == 2);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)opened }) == 0);
    /* A table dropped while it is written, partly bound, as init drops one
     * a grant was refused for: Bedrock's holds go with it. */
    uint32_t partial = made(object_create_memory(IMAGE, 0, &a->share));
    bind.b = give(a, partial, SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DUPLICATE);
    CHECK(mail_op(0, bind) == 0 && m.objects[space].holds == 2);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = bind.b }) == 0);
    CHECK(m.objects[partial].kind == 0 && m.objects[space].holds == 1);
    /* A frozen table a share takes, as a start or the catalog would: one
     * object of that share for each bound, given back when it goes. */
    uint32_t taken = made(object_create_memory(IMAGE, 0, &a->share));
    bind.b = give(a, taken, SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DUPLICATE);
    bind.d = 2;
    CHECK(mail_op(0, bind) == 0 && m.objects[space].holds == 3);
    uint64_t done = give(a, taken, SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = bind.b }) == 0);
    uint32_t before = cell_share(a)->objects;
    object_bound_adopt(taken, NULL, a->charged, cell_share(a));
    CHECK(cell_share(a)->objects == before + 2);
    /* and from one share to another, as a start of a table a cell started
     * with before, now ended, moves its charge */
    uint32_t b_had = cell_share(b)->objects;
    object_bound_adopt(taken, cell_share(a), b->charged, cell_share(b));
    CHECK(cell_share(a)->objects == before && cell_share(b)->objects == b_had + 2);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = done }) == 0); /* audited */
    CHECK(m.objects[taken].kind == 0 && m.objects[space].holds == 1);
    CHECK(cell_share(a)->objects == before - 1); /* the table's own object, a's */
    CHECK(cell_share(b)->objects == b_had);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = named }) == 0);
    CHECK(m.objects[space].kind == 0);
}

/* Only the current reader speaks for the focus. The writer can send a
 * scripted mark but cannot pretend it came from a native session. */
static void caret_rights(void) {
    uint32_t               object = made(object_create_input());
    struct cell*           a = bedrock_cell(0);
    struct cell*           b = bedrock_cell(1);
    int64_t                writer = give(a, object, SYS_RIGHT_WRITE);
    int64_t                reader = give(b, object, SYS_RIGHT_READ);
    struct sys_input_caret caret = { .generation = 7, .field = 2, .x = 0.5f };
    m.scratch = 0;
    struct sys_slot q = {
        .op = SYS_OP_INPUT_CARET, .a = (uint64_t)writer, .b = put(a, &caret, sizeof caret)
    };
    CHECK(mail_op(0, q) == SYS_E_RIGHTS);
    q.a = (uint64_t)reader;
    q.b = put(b, &caret, sizeof caret);
    CHECK(mail_op(1, q) == 0 && last_caret.generation == 7 && last_caret.x == 0.5f);
    caret.h = -0.5f;
    q.b = put(b, &caret, sizeof caret);
    CHECK(mail_op(1, q) == SYS_E_INVALID);
    q.b = SYS_WINDOW_IPA;
    CHECK(mail_op(1, q) == SYS_E_BOUNDS);
    struct sys_input r = { .kind = SYS_INPUT_COMPOSITION, .mark_generation = 7 };
    q = (struct sys_slot){
        .op = SYS_OP_INPUT_WRITE, .a = (uint64_t)writer, .b = put(a, &r, sizeof r), .c = 1
    };
    CHECK(mail_op(0, q) == SYS_E_INVALID);
    r = (struct sys_input){
        .kind = SYS_INPUT_WHEEL, .value = 1, .wheel_phase = SYS_WHEEL_MOMENTUM + 1
    };
    q.b = put(a, &r, sizeof r);
    CHECK(mail_op(0, q) == SYS_E_INVALID);
    r.code = SYS_WHEEL_SKY;
    r.wheel_phase = SYS_WHEEL_MOMENTUM;
    q.b = put(a, &r, sizeof r);
    CHECK(mail_op(0, q) == SYS_E_INVALID);
    r.wheel_phase = SYS_WHEEL_BEGIN;
    r.code = SYS_WHEEL_SKY + 1;
    q.b = put(a, &r, sizeof r);
    CHECK(mail_op(0, q) == SYS_E_INVALID);
    r.code = SYS_WHEEL_PAN;
    r.wheel_phase = SYS_WHEEL_MOMENTUM;
    q.b = put(a, &r, sizeof r);
    CHECK(mail_op(0, q) == SYS_E_INVALID);
    r.wheel_phase = 0;
    q.b = put(a, &r, sizeof r);
    CHECK(mail_op(0, q) == SYS_E_INVALID);
    /* Only Bedrock says that a button was written. */
    r = (struct sys_input){
        .kind = SYS_INPUT_BUTTON, .code = SYS_BUTTON_LEFT, .button_flags = SYS_BUTTON_WRITTEN
    };
    q.b = put(a, &r, sizeof r);
    CHECK(mail_op(0, q) == SYS_E_INVALID);
    r.button_flags = 0;
    q.b = put(a, &r, sizeof r);
    struct cell* holder = bedrock_input_holder;
    bedrock_input_holder = NULL; /* the record alone, with no event to take */
    CHECK(mail_op(0, q) == 1 && last_input.button_flags == SYS_BUTTON_WRITTEN);
    bedrock_input_holder = holder;
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)reader }) == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)writer }) == 0);
}

static void mailbox_trace(void) {
    caret_rights();
    memset(&mail, 0, sizeof mail);
    for (uint32_t i = SENDERS; i < CELLS; i++)
        cell_wake(boot_cell(i));
    uint8_t how = next();
    for (uint32_t d = 0; d < DIRECTIONS; d++) {
        struct inbox* b = &mail.inbox[d];
        struct cell*  c = bedrock_cell(d);
        b->depth = d == (how & 1u) ? 0 : 1 + (how >> 2) % SYS_CHANNEL_DEPTH;
        uint32_t sender;
        CHECK(object_create_channel(b->depth, CHANNEL_BOTH, d, &c->share, &sender, &b->object));
        for (uint32_t from = 0; from < SENDERS; from++)
            b->send[from] = give(bedrock_cell(from), sender, SYS_RIGHT_SEND);
        for (uint32_t t = 0; t < TAKERS; t++)
            b->recv[t] = give(bedrock_cell(SENDERS + t), b->object, SYS_RIGHT_RECV);
    }
    for (uint32_t t = 0; t < TAKERS; t++)
        pull_mail(0, t, SYS_CQ_ENTRIES);
    /* Fill both credited takers' CQs, then interleave queued letters on
     * both directions. Reading makes both directions eligible at once. */
    for (uint32_t i = 0; i < 2 * SYS_CQ_ENTRIES; i++)
        send_mail(0, i % SENDERS, false);
    for (uint32_t t = 0; t < TAKERS; t++) {
        pull_mail(0, t, SYS_CQ_ENTRIES);
        pull_mail(1, t, SYS_CQ_ENTRIES);
    }
    /* cell_event_done releases a slot without a doorbell. Both takers
     * release two, then a send offers the queued letter and the new one. */
    send_mail(0, 0, false);
    for (uint32_t t = 0; t < TAKERS; t++) {
        release_mail(SENDERS + t, 2);
        check_mail();
    }
    send_mail(0, 1, false);
    for (uint32_t t = 0; t < TAKERS; t++)
        CHECK(bedrock_cell(SENDERS + t)->cq_head == SYS_CQ_ENTRIES + 1);
    for (uint32_t from = 0; from < SENDERS; from++)
        send_mail(0, from, false);
    /* Both full again. The first taker receives an older letter from the
     * other endpoint before its turn, and the offer circles more than once. */
    send_mail(1, 0, false);
    for (uint32_t i = 0; i < 4; i++)
        send_mail(0, i % SENDERS, false);
    for (uint32_t t = 0; t < TAKERS; t++) {
        release_mail(SENDERS + t, 3);
        check_mail();
    }
    send_mail(0, 0, false);
    CHECK(!mail.inbox[0].count && !mail.inbox[1].count);
    for (uint32_t i = 0; i < SYS_CHANNEL_DEPTH; i++) {
        send_mail(1, 1 - i % SENDERS, false);
        send_mail(0, i % SENDERS, false);
    }
    read_mail(SENDERS, SYS_CQ_ENTRIES);
    for (uint32_t i = 0; i < MAIL_STEPS && m.at < m.size; i++) {
        uint8_t  op = next();
        uint32_t d = op & 1u, t = (op >> 1) & 1u;
        switch ((op >> 2) % 5) {
            case 0:
            case 1:
                send_mail(d, (op >> 6) & 1u, (op & 128) != 0 ? SYS_MSG_NOW : t ? SYS_MSG_ROOM : 0);
                break;
            case 2: pull_mail(d, t, (op >> 5) & 3u); break;
            case 3:
                if (op & 128) {
                    release_mail(SENDERS + t, 1 + (op >> 5));
                    check_mail();
                } else {
                    read_mail(SENDERS + t, 1 + (op >> 5));
                }
                break;
            case 4: read_mail(d, 1 + (op >> 5)); break;
        }
    }
    /* Both queues full again with counted takers out of credit. Drop the
     * last RECV on one, the last SEND on the other, then drain all notes.
     * The input swaps which close rule the rendezvous exercises. */
    for (uint32_t d = 0; d < DIRECTIONS; d++) {
        for (uint32_t t = 0; t < TAKERS; t++)
            pull_mail(d, t, 0);
        while (mail.inbox[d].count < SYS_CHANNEL_DEPTH)
            send_mail(d, mail.inbox[d].count % SENDERS, false);
        /* Full: both senders ask for room, one of them twice, and each
         * waits once. The take and the closes below tell them, in the
         * order they asked, or a dropped handle's wait goes with it. */
        send_mail(d, 1 - d, SYS_MSG_ROOM);
        send_mail(d, d, SYS_MSG_ROOM);
        send_mail(d, 1 - d, SYS_MSG_ROOM);
        for (uint32_t from = 0; from < SENDERS; from++)
            CHECK(mail.inbox[d].waits[from] || room_owed(from, mail.inbox[d].send[from]));
    }
    uint32_t discard = (how >> 1) & 1u, drain = 1 - discard;
    /* One more take from the shared queue, then CLOSED for the senders
     * still pending behind it, each on the cell that sent that letter. */
    read_mail(SENDERS, 1);
    pull_mail(discard, 0, 1);
    close_recv(discard, 0);
    close_recv(discard, 1);
    send_mail(discard, discard, false);
    if (how & 32) {
        close_with_two_queued(drain, (how >> 4) & 1u, (how & 8) != 0);
    } else {
        if (how & 64)
            credit_both_before_close(drain);
        close_send(drain, 0);
        close_send(drain, 1);
    }
    if (how & 128) { /* the queued letters survive their sender and the reuse of its slot */
        mail_op(drain, (struct sys_slot){ .op = SYS_OP_EXIT });
        mail.sender_ended[drain] = true;
        mail.inbox[discard].send[drain] = 0;
        CHECK(!mail.inbox[discard].waits[drain] && !mail.inbox[drain].waits[drain]);
        mail.cq[drain] = (struct event_log){ 0 };
        check_mail();
        cell_wake(boot_cell(drain));
        check_mail();
    }
    read_mail(SENDERS, SYS_CQ_ENTRIES);
    pull_mail(drain, 0, SYS_CQ_ENTRIES);
    read_mail(SENDERS, SYS_CQ_ENTRIES);
    pull_mail(drain, 0, 1);
    for (uint32_t slot = 0; slot < CELLS; slot++)
        while (mail.cq[slot].tail < mail.cq[slot].count)
            read_mail(slot, SYS_CQ_ENTRIES);
    CHECK(
        !mail.inbox[drain].count && !bedrock_cell(drain)->pending
        && !bedrock_cell(discard)->pending);
}

static void run_start(const uint8_t* bytes, size_t size, uint32_t seed) {
    memset(&m, 0, offsetof(__typeof__(m), grants));
    m.bytes = bytes;
    m.size = size;
    m.seed = seed;
    world_make();
}

/* ---- Logs that outlive their slot ---------------------------------------- */

/* A program in slot 2 that prints the letter n and exits with it: its incarnation. */
static uint64_t log_said(uint32_t n) {
    struct cell* c = boot_cell(2);
    cell_wake(c);
    uint8_t line[] = { (uint8_t)n, '\n' };
    CHECK(mail_op(2, (struct sys_slot){ .op = SYS_OP_WRITE, .a = put(c, line, 2), .b = 2 }) == 2);
    (void)mail_op(2, (struct sys_slot){ .op = SYS_OP_EXIT, .a = n });
    CHECK(c->state == CELL_FREE);
    return c->incarnation;
}

/* What cell 0 gets of that program's log in size bytes, at *at. */
static int64_t log_inspect(uint64_t incarnation, uint64_t size, uint64_t* at) {
    struct cell* c = bedrock_cell(0);
    *at = out(size);
    return mail_op(
        0,
        (struct sys_slot){
            .op = SYS_OP_INSTANCE_INSPECT,
            .a = instance_of(c),
            .b = *at,
            .c = size,
            .d = SYS_INSPECT_LOG,
            .e = 2,
            .f = incarnation });
}

/* Cell 0 reads that program's log: false when it is gone. */
static bool log_heard(uint64_t incarnation, uint32_t n) {
    struct {
        struct sys_log_header h;
        struct sys_log_chunk  chunk;
    } log;
    uint64_t at;
    int64_t  r = log_inspect(incarnation, sizeof log, &at);
    if (r == SYS_E_INVALID)
        return false;
    CHECK(r == (int64_t)sizeof log);
    memcpy(&log, cell_ram_at(bedrock_cell(0), at), sizeof log);
    CHECK(log.h.past == 1 && log.h.status == (int64_t)n);
    CHECK(log.chunk.size == 2 && log.chunk.text[0] == n && !log.chunk.diagnostic);
    return true;
}

/* One slot runs every program, so that each start takes the last one's. */
static void kept_logs_trace(void) {
    enum { KEPT = 32 }; /* bedrock/cell.c, LOGS_KEPT */
    uint64_t late[KEPT], at;
    for (uint32_t i = 0; i < KEPT; i++)
        late[i] = log_said('A' + i);
    /* However many end and are read meanwhile, those not yet read stay. */
    for (uint32_t i = 0; i < 2 * KEPT; i++)
        CHECK(log_heard(log_said('q'), 'q'));
    for (uint32_t i = 0; i < KEPT; i++)
        CHECK(log_heard(late[i], 'A' + i) && log_heard(late[i], 'A' + i));
    /* One that was read goes before an older one that was not. A short
     * buffer reads nothing, of the slot's or of a kept one. */
    uint64_t oldest = log_said('o');
    CHECK(log_inspect(oldest, sizeof(struct sys_log_header), &at) == SYS_E_FULL);
    for (uint32_t i = 1; i < KEPT; i++)
        late[i] = log_said('r');
    CHECK(log_inspect(oldest, sizeof(struct sys_log_header), &at) == SYS_E_FULL);
    for (uint32_t i = 1; i < KEPT; i++)
        CHECK(log_heard(late[i], 'r'));
    for (uint32_t i = 0; i < KEPT; i++)
        (void)log_said('x');
    CHECK(log_heard(oldest, 'o'));
    /* A child's is its parent's business. */
    uint64_t child = log_said('c');
    bedrock_cell(2)->unnamed = true;
    /* Readers that never come leave the last 32 behind them. */
    uint64_t first = log_said('1'), second = log_said('2');
    CHECK(!log_heard(child, 'c'));
    for (uint32_t i = 0; i < KEPT; i++)
        (void)log_said('x');
    CHECK(!log_heard(first, '1') && log_heard(second, '2'));
}

/* ---- Volatile grants (A4) ------------------------------------------------ */

/* The interrupted thread is still inside the host call. Run exactly one
 * peer doorbell under the lock, then resume the stopped task's thread.
 * Neither peer op can itself yield here. */
static void grant_peer(struct cell* c, struct sys_slot op, int64_t expected) {
    CHECK(!bedrock_locked() && c->vm_busy && c->vm.stopped && !c->vm.reaped);
    CHECK(m.thread == c->index && c->index < 2 && m.mailbox);
    bedrock_lock();
    CHECK(mail_op(1 - c->index, op) == expected);
    m.thread = c->index;
    m.mailbox = true;
    bedrock_unlock();
}

static uint64_t map_memory(uint32_t slot, uint64_t handle, uint32_t rights) {
    uint64_t info = out(sizeof(struct sys_mem_info));
    int64_t  va = mail_op(slot, (struct sys_slot){ .op = SYS_OP_MEM_MAP, .a = handle, .b = info });
    CHECK(va >= (int64_t)SYS_WINDOW_IPA);
    const struct sys_mem_info* p = (void*)cell_ram_at(bedrock_cell(slot), info);
    const struct cap*          k = cap_lookup(&bedrock_cell(slot)->caps, handle, SYS_OBJ_MEMORY);
    CHECK(k && k->mapped_ipa == (uint64_t)va);
    CHECK(p->rights == rights && p->size == object_at(k->object)->size);
    return (uint64_t)va;
}

static uint32_t stack_op(uint32_t op, uint32_t k, uint64_t page, uint32_t pages) {
    uint64_t va = SYS_DATA_STACK_VA + k * SYS_DATA_STACK_STRIDE + page * SYS_PAGE_SIZE;
    bool     map = op == SYS_OP_STACK_MAP;
    int64_t  r = mail_op(
        0,
        (struct sys_slot){
            .op = op,
            .a = va,
            .b = map ? SCRATCH_IPA : pages * SYS_PAGE_SIZE,
            .c = map ? pages : 0 });
    CHECK(r == (map ? (int64_t)pages : 0));
    return bedrock_cell(0)->stack_tables;
}

/* The tables that full, scattered and cut stacks are charged for. */
static void stack_tables_trace(void) {
    const uint32_t MAP = SYS_OP_STACK_MAP, UNMAP = SYS_OP_STACK_UNMAP;
    const uint32_t block = SYS_BLOCK_SIZE / SYS_PAGE_SIZE, gib = 512 * block;
    struct cell*   c = bedrock_cell(0);
    CHECK(c->stack_pages == 0 && c->stack_tables == 0);
    /* A full stack needs a lowest table each 2 MiB, a middle and the top. */
    for (uint32_t p = 0; p < block; p += 128)
        CHECK(stack_op(MAP, 0, p, 128) == 3);
    CHECK(stack_op(MAP, 0, block, 1) == 4);
    CHECK(share_stacks_held(&c->share) == (block + 1) * STACK_RECORD_ROOM + 4 * SYS_PAGE_SIZE);
    /* Another stack shares only the top. */
    CHECK(stack_op(MAP, 1, 0, 1) == 6);
    /* A lone page far up pays for each table it needs, and no more. */
    CHECK(stack_op(MAP, 2, gib + 7 * block, 1) == 8);
    CHECK(stack_op(MAP, 2, 0, 1) == 10);
    CHECK(stack_op(MAP, 2, 3 * block, 1) == 11);
    CHECK(stack_op(UNMAP, 2, gib + 7 * block, 1) == 9);
    CHECK(stack_op(UNMAP, 2, 0, 2 * gib) == 6);
    /* Both halves of a stack fill from their start. */
    CHECK(stack_op(MAP, 2, 0, 100) == 8 && stack_op(MAP, 2, gib, 100) == 10);
    /* Holes cost up to the end, which a trim brings back to its start. */
    CHECK(stack_op(MAP, 2, gib + 5 * block, 1) == 15);
    CHECK(stack_op(UNMAP, 2, gib + 4 * block, 2 * block) == 13);
    CHECK(stack_op(UNMAP, 2, 16, 2 * gib - 16) == 8);
    CHECK(stack_op(UNMAP, 2, 0, 16) == 6);
    /* A hole keeps the tables on both sides, a shorter stack does not. */
    CHECK(stack_op(UNMAP, 0, 1, block - 1) == 6);
    CHECK(stack_op(UNMAP, 0, block, 1) == 5);
    CHECK(stack_op(UNMAP, 1, 0, 1) == 3);
    CHECK(stack_op(UNMAP, 0, 0, 1) == 0 && share_stacks_held(&c->share) == 0);
}

/* Grants of up to four pages from page of stack k, with room bytes left in the
 * share: how many Bedrock maps, or its refusal. */
static int64_t stack_tight(uint32_t k, uint64_t page, uint64_t room) {
    struct share* s = &bedrock_cell(0)->share;
    uint64_t      pad = (uint64_t)cell_ram_limit(s) * SYS_BLOCK_SIZE - share_held(s) - room;
    share_add(s, SHARE_CAP_BYTES, pad);
    int64_t r = mail_op(
        0,
        (struct sys_slot){
            .op = SYS_OP_STACK_MAP,
            .a = SYS_DATA_STACK_VA + k * SYS_DATA_STACK_STRIDE + page * SYS_PAGE_SIZE,
            .b = SCRATCH_IPA,
            .c = 4 });
    share_sub(s, SHARE_CAP_BYTES, pad);
    return r;
}

/* Stacks at the share's limit. The first page of a stack costs its record and
 * two tables, and the top one when the cell has no other alias. */
static void stack_limit_trace(void) {
    const uint32_t     MAP = SYS_OP_STACK_MAP, UNMAP = SYS_OP_STACK_UNMAP;
    const uint32_t     block = SYS_BLOCK_SIZE / SYS_PAGE_SIZE, all = 1024 * block;
    const uint64_t     first = STACK_RECORD_ROOM + 2 * STACK_TABLE_ROOM;
    volatile uint32_t* offer = bedrock_cell(0)->ring->stack_offer;
    CHECK(stack_tight(0, 0, first + STACK_TABLE_ROOM - 1) == SYS_E_FULL);
    CHECK(stack_tight(0, 0, first + STACK_TABLE_ROOM) == 1);
    CHECK(stack_tight(1, 0, first - 1) == SYS_E_FULL);
    CHECK(stack_tight(1, 0, first + 2 * STACK_RECORD_ROOM) == 3);
    CHECK(stack_op(UNMAP, 1, 0, all) == 3);
    /* The cell's last alias goes to make room, the top table with it. */
    for (uint64_t room = 0; room <= first; room += STACK_RECORD_ROOM) {
        offer[0] = 1;
        CHECK(stack_tight(1, 0, room) >= 1);
        CHECK(offer[0] == (room < first ? 1 | SYS_STACK_EVICTED : 1));
        offer[0] = 0;
        stack_op(UNMAP, 1, 0, all);
        stack_op(UNMAP, 0, 0, all);
        CHECK(stack_op(MAP, 0, 0, 1) == 3);
    }
    /* A cell can offer pages of the half that it grows. Page 512 pays for the
     * page's record and one table, and the page then needs a second. */
    CHECK(stack_op(MAP, 0, 1, 1) == 3);
    for (uint64_t room = 0; room <= 2 * STACK_TABLE_ROOM; room += STACK_RECORD_ROOM) {
        CHECK(stack_op(MAP, 0, block, 1) == 4);
        offer[0] = 1 + (uint32_t)block;
        int64_t got = stack_tight(0, 2 * block, room);
        CHECK(room < STACK_TABLE_ROOM ? got == SYS_E_FULL : got >= 1);
        CHECK(offer[0] == (1 + block) + (room < first - STACK_TABLE_ROOM ? SYS_STACK_EVICTED : 0));
        offer[0] = 0;
        stack_op(UNMAP, 0, block, all - block);
    }
    /* Another offer pays for that table when the page asks again. */
    CHECK(stack_op(MAP, 0, block, 1) == 4 && stack_op(MAP, 1, 0, 1) == 6);
    offer[0] = 1 + (uint32_t)block;
    offer[1] = 1;
    CHECK(stack_tight(0, 2 * block, 0) >= 1);
    CHECK(offer[0] & offer[1] & SYS_STACK_EVICTED);
    offer[0] = offer[1] = 0;
    stack_op(UNMAP, 0, block, all - block);
    CHECK(stack_op(UNMAP, 0, 1, 1) == 3);
    /* The end of the half that grows goes, too. */
    CHECK(stack_op(MAP, 0, block, 1) == 4);
    offer[0] = 2;
    CHECK(stack_tight(0, block + 1, 0) == 1);
    CHECK(offer[0] == (2 | SYS_STACK_EVICTED) && bedrock_cell(0)->stack_tables == 4);
    offer[0] = 0;
    CHECK(stack_op(UNMAP, 0, 0, all) == 0);
}

/* Cut a hole out of one alias, retaining the backing offset on the right.
 * A single trim across the hole must retire both remaining pages. */
static void stack_trace(void) {
    uint64_t        va = SYS_DATA_STACK_VA + SYS_DATA_STACK_SIZE - 3 * SYS_PAGE_SIZE;
    struct sys_slot map = { .op = SYS_OP_STACK_MAP, .a = va, .b = SCRATCH_IPA, .c = 3 };
    CHECK(mail_op(0, map) == 3);
    CHECK(
        mail_op(
            0,
            (struct sys_slot){
                .op = SYS_OP_STACK_UNMAP, .a = va + SYS_PAGE_SIZE, .b = SYS_PAGE_SIZE })
        == 0);
    for (uint32_t j = 0; j < 3; j += 2) {
        uint64_t            off = j * SYS_PAGE_SIZE;
        const struct grant* g = grant_at(0, va + off);
        CHECK(
            g && g->size == SYS_PAGE_SIZE
            && g->host == cell_ram_at(bedrock_cell(0), SCRATCH_IPA + off));
    }
    CHECK(
        mail_op(0, (struct sys_slot){ .op = SYS_OP_STACK_UNMAP, .a = va, .b = 3 * SYS_PAGE_SIZE })
        == 0);
    CHECK(bedrock_cell(0)->stack_pages == 0);
}

/* A Display loan ends both buffers. Closing it in the borrower returns
 * the handle, with no buffer mapped on either side. */
static void display_trace(uint64_t tx) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    uint64_t     h =
        bedrock_display_holder
            ? handle(a, SYS_OBJ_DISPLAY)
            : (uint64_t)give(
                  a,
                  made(object_create_display()),
                  SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_TRANSFER);
    struct sys_slot map = {
        .op = SYS_OP_DISPLAY_MAP, .a = h, .c = out(sizeof(struct sys_mem_info))
    };
    for (uint32_t i = 0; i < 2; i++) {
        map.b = i;
        CHECK(mail_op(0, map) > 0);
    }
    struct sys_attachment cap = { h, SYS_RIGHT_SAME, SYS_CAP_LEND };
    CHECK(
        mail_op(
            0,
            (struct sys_slot){
                .op = SYS_OP_MSG_SEND, .a = tx, .d = put(a, &cap, sizeof cap), .e = 1 })
        == 0);
    CHECK(!a->memory_maps && bedrock_display_holder == b);
    const struct sys_event* e = mail_event(b, b->cq_head - 1);
    CHECK(e->kind == SYS_EVENT_MESSAGE && e->ncaps == 1);
    map.a = e->caps[0];
    CHECK(mail_op(1, map) > 0);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = map.a }) == 0);
    CHECK(!b->memory_maps && bedrock_display_holder == a);
    e = mail_event(a, a->cq_head - 1);
    CHECK(e->kind == SYS_EVENT_RETURNED && e->endpoint == h);
}

/* A fault through the same task exit as the mixed stream. A denied
 * access returns to the runtime's fault handler, with no new grant. */
static void trace_fault(uint32_t slot, uint64_t va, bool write, bool denied) {
    m.fault = (struct vm_exit){ .kind = VM_EXIT_FAULT, .addr = va, .is_write = write };
    CHECK(!mail_step(slot) && !m.fault.addr);
    CHECK(bedrock_cell(slot)->vm.reply == (denied ? 2 : 1));
}

static uint32_t ram_high_water;

/* A cell just below the boot block reaches the next GiB through a real
 * first touch. Most streams stop a few units in. A longer walk exercises
 * the larger units without touching more than a few host pages. */
static void ram_trace(void) {
    struct cell* c = bedrock_cell(1);
    uint32_t     n = next();
    uint32_t     end = SYS_RAM_UNIT_STEP + 1 + n % 8;
    if (n >= 252)
        end = SYS_RAM_UNITS;
    else if ((n & 7) == 0)
        end = SYS_RAM_UNIT_BLOCKS + 1;
    uint64_t        last = SYS_BOOT_END + SYS_BLOCK_SIZE - SYS_PAGE_SIZE;
    struct sys_slot alias = { .op = SYS_OP_STACK_MAP, .a = SYS_DATA_STACK_VA, .b = last, .c = 2 };
    trace_fault(1, SYS_BOOT_BLOCK_IPA - 1, true, false);
    CHECK(c->ram_next == SYS_RAM_UNIT_STEP && mail_op(1, alias) == SYS_E_BOUNDS);
    host_pressure = true; /* retry the first RAM extension */
    for (uint32_t u = SYS_RAM_UNIT_STEP; u < end; u++) {
        uint64_t va = SYS_CELL_RAM_IPA + sys_ram_unit_offset(u);
        uint64_t off = sys_ram_unit_size(u) - 1 - next() * SYS_PAGE_SIZE;
        trace_fault(1, va + off, next() & 1, false);
        CHECK(!host_pressure && c->ram_next == u + 1 && c->share.ram == c->ram_blocks);
    }
    if (end == SYS_RAM_UNITS) {
        const struct grant* tail = grant_at(1, SYS_CELL_RAM_IPA + sys_ram_unit_offset(end - 1));
        CHECK(tail && tail->va + tail->size == SYS_CELL_RAM_END);
        CHECK(m.nextents == CELL_RAM_EXTENTS - 1);
    }
    if (c->ram_next > ram_high_water)
        ram_high_water = c->ram_next;
    uint64_t owed = m.promised;
    trace_fault(1, last, true, false);
    CHECK(m.promised == owed && c->ram_next == end);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_RANDOM, .a = last, .b = 1 }) == SYS_E_BOUNDS);
    CHECK(mail_op(1, alias) == 1);
    const struct grant* g = grant_at(1, alias.a);
    CHECK(g && g->host == c->ram_extent[1] + SYS_BLOCK_SIZE - SYS_PAGE_SIZE);
    CHECK(!*g->host);
    c->ram_extent[1][SYS_BLOCK_SIZE - SYS_PAGE_SIZE] = 42;
    CHECK(*g->host == 42);
    if (end > SYS_RAM_UNIT_BLOCKS) {
        /* Two pages across a block boundary are in one larger unit. */
        uint64_t va = SYS_CELL_RAM_IPA + sys_ram_unit_offset(SYS_RAM_UNIT_BLOCKS);
        alias.a += SYS_PAGE_SIZE;
        alias.b = va + SYS_BLOCK_SIZE - SYS_PAGE_SIZE;
        CHECK(mail_op(1, alias) == 2);
        g = grant_at(1, alias.a);
        const struct grant* unit = grant_at(1, va);
        CHECK(g && unit && g->host == unit->host + SYS_BLOCK_SIZE - SYS_PAGE_SIZE);
        CHECK(
            mail_op(
                1, (struct sys_slot){ .op = SYS_OP_STACK_UNMAP, .a = alias.a, .b = SYS_PAGE_SIZE })
            == 0);
    }
}

/* Keep another task at the same RAM address across exit and reuse.
 * It sees neither the old task's write nor the new task's zero page. */
static void ram_reuse(void) {
    struct cell* c = bedrock_cell(1);
    uint64_t     incarnation = c->incarnation;
    uint64_t     off = SYS_BLOCK_SIZE - SYS_PAGE_SIZE;
    uint64_t     last = SYS_BOOT_END + off;
    struct cell* peer = boot_cell_blocks(0, SYS_RAM_BLOCKS_MAX, SYS_RAM_BLOCKS_MAX + SHARE_BLOCKS);
    cell_wake(peer);
    trace_fault(0, last, true, false);
    CHECK(!peer->ram_extent[1][off]);
    peer->ram_extent[1][off] = 17;
    CHECK(c->ram_extent[1][off] == 42);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_EXIT }) == 0);
    CHECK(m.nextents == 1 && !c->share.ram && !c->share.stack_pages);
    cell_wake(boot_cell_blocks(1, SYS_RAM_BLOCKS_MAX, SYS_RAM_BLOCKS_MAX + SHARE_BLOCKS));
    CHECK(c->incarnation != incarnation && !grant_at(1, SYS_BOOT_END));
    trace_fault(1, last, false, false);
    CHECK(!c->ram_extent[1][off] && peer->ram_extent[1][off] == 17);
    trace_fault(1, SYS_BOOT_END + 2 * SYS_BLOCK_SIZE, false, true); /* skipped a unit */
    CHECK(c->ram_next == SYS_RAM_UNIT_STEP + 1);
    m.fault = (struct vm_exit){ .kind = VM_EXIT_FAULT, .addr = SYS_BOOT_END + SYS_BLOCK_SIZE };
    CHECK(!mail_step(1) && c->state == CELL_FREE && c->exit_code == SYS_EXIT_FAULTED);
    CHECK(m.nextents == 1 && peer->ram_extent[1][off] == 17);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_EXIT }) == 0);
    CHECK(!m.promised && !m.nextents);
}

/* Refuse share, room, extent reservation or the first task mapping. Only the
 * last leaves an empty extent until exit. None commits or charges RAM. */
static void ram_refusals(void) {
    for (uint32_t call = 0; call <= 3; call++) {
        uint32_t     limit = SYS_RAM_BLOCKS_MAX + (call ? SHARE_BLOCKS : 0);
        struct cell* c = boot_cell_blocks(1, SYS_RAM_BLOCKS_MAX, limit);
        cell_wake(c);
        uint64_t owed = m.promised;
        host_refuse = call;
        trace_fault(1, SYS_BOOT_END, false, true);
        CHECK(!host_refuse && m.promised == owed && m.nextents == (call == 3));
        CHECK(c->ram_next == SYS_RAM_UNIT_STEP && !grant_at(1, SYS_BOOT_END));
        CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_EXIT }) == 0);
        CHECK(!m.promised && !m.nextents);
    }
}

/* The kernel refuses a trim of a stack's first half, or of its second when the
 * first is gone. Either ends the cell, and what is left is given back. */
static void stack_refusals(void) {
    const uint32_t gib = 512 * (SYS_BLOCK_SIZE / SYS_PAGE_SIZE);
    for (uint32_t call = 1; call <= 2; call++) {
        struct cell* c = boot_cell_blocks(0, SYS_RAM_BLOCKS_MAX, SYS_RAM_BLOCKS_MAX + SHARE_BLOCKS);
        cell_wake(c);
        CHECK(stack_op(SYS_OP_STACK_MAP, 0, 0, 2) == 3);
        CHECK(stack_op(SYS_OP_STACK_MAP, 0, gib, 4) == 5);
        c->ring->slots[c->ring_tail] = (struct sys_slot){
            .op = SYS_OP_STACK_UNMAP, .a = SYS_DATA_STACK_VA, .b = SYS_DATA_STACK_SIZE
        };
        c->ring->head = (c->ring_tail + 1) % SYS_RING_SLOT_COUNT;
        host_refuse = call;
        CHECK(!mail_step(0) && !host_refuse && c->stopping);
        CHECK(c->stack_pages == (call == 1 ? 6 : 4) && c->stack_tables == (call == 1 ? 5 : 3));
        CHECK(!mail_step(0) && c->state == CELL_FREE);
        CHECK(!share_stacks_held(&c->share) && !m.promised);
    }
}

static void grant_trace(void) {
    stack_trace();
    stack_tables_trace();
    stack_limit_trace();
    struct cell*   a = bedrock_cell(0);
    struct cell*   b = bedrock_cell(1);
    const uint32_t rw = SYS_RIGHT_READ | SYS_RIGHT_WRITE;
    uint64_t       tx = handle(a, SYS_OBJ_CHANNEL);
    CHECK(
        mail_op(
            1, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = handle(b, SYS_OBJ_CHANNEL), .b = 2 })
        == 2);
    display_trace(tx);
    uint64_t size = SYS_BLOCK_SIZE + next() * SYS_PAGE_SIZE;
    int64_t  h = mail_op(0, (struct sys_slot){ .op = SYS_OP_MEM_CREATE, .a = size });
    CHECK(h > 0);
    int64_t clone = mail_op(
        0,
        (struct sys_slot){
            .op = SYS_OP_CAP_CLONE, .a = (uint64_t)h, .b = SYS_RIGHT_READ | SYS_RIGHT_TRANSFER });
    CHECK(clone > 0);
    uint64_t writer = map_memory(0, (uint64_t)h, rw);
    uint64_t reader = map_memory(0, (uint64_t)clone, SYS_RIGHT_READ);
    CHECK(reader > writer);

    /* Closing the last receiver during either revoke refuses the whole
     * send. Even a read-only alias of the same object must be restored. */
    uint32_t left, right;
    CHECK(object_create_channel(1, CHANNEL_BOTH, 0, &a->share, &left, &right));
    struct sys_attachment caps[] = {
        { (uint64_t)h, SYS_RIGHT_SAME, SYS_CAP_LEND },
        { (uint64_t)clone, SYS_RIGHT_READ, SYS_CAP_MOVE }
    };
    struct sys_slot send = {
        .op = SYS_OP_MSG_SEND,
        .a = (uint64_t)give(a, left, SYS_RIGHT_SEND),
        .d = put(a, caps, sizeof caps),
        .e = 2
    };
    m.peer_op =
        (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)give(b, right, SYS_RIGHT_RECV) };
    m.unmap_at = 1 + next() % 2;
    CHECK(mail_op(0, send) == SYS_E_CLOSED && !m.unmap_at);
    CHECK(map_memory(0, (uint64_t)h, rw) == writer);
    CHECK(map_memory(0, (uint64_t)clone, SYS_RIGHT_READ) == reader);

    send.a = tx;
    CHECK(mail_op(0, send) == 0 && a->large_maps == 0);
    CHECK(!cap_lookup(&a->caps, (uint64_t)clone, 0));
    const struct sys_event* e = mail_event(b, b->cq_head - 1);
    CHECK(e->kind == SYS_EVENT_MESSAGE && e->ncaps == 2);
    uint64_t borrowed = e->caps[0], moved = e->caps[1];
    map_memory(1, borrowed, rw);
    map_memory(1, moved, SYS_RIGHT_READ);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = moved }) == 0);
    CHECK(b->large_maps == 1);

    /* The lender still cannot map while the borrower's task is being
     * reaped. Return enables the handle, never its previous address. */
    uint64_t incarnation = b->incarnation;
    m.peer_op = (struct sys_slot){ .op = SYS_OP_MEM_MAP, .a = (uint64_t)h, .b = SCRATCH_IPA };
    m.reap_result = SYS_E_INVALID;
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_EXIT }) == 0 && !m.reap_result);
    e = mail_event(a, a->cq_head - 1);
    CHECK(e->kind == SYS_EVENT_RETURNED && e->endpoint == (uint64_t)h);
    CHECK(map_memory(0, (uint64_t)h, rw) > reader);
    /* Leave one unit below the boot block for the RAM walk. */
    cell_wake(boot_cell_blocks(1, SYS_RAM_BLOCKS_MAX - 1, SYS_CELL_RAM_SIZE / SYS_BLOCK_SIZE));
    CHECK(b->incarnation != incarnation && !b->memory_maps);
    audit();

    /* The old channel is closed. Refuse the restore after one successful
     * unmap. The cell must stop with the grant absent, then retire. */
    send.e = 1;
    a->ring->slots[a->ring_tail] = send;
    a->ring->head = (a->ring_tail + 1) % SYS_RING_SLOT_COUNT;
    host_refuse = 2;
    CHECK(!mail_step(0) && !host_refuse && a->stopping && !a->vm.reaped);
    CHECK(!mail_step(0) && a->state == CELL_FREE && a->exit_code == SYS_EXIT_FAULTED);
}

/* One Space capability of c's that its share pays for, with rights. */
static int64_t space_paid(struct cell* c, uint32_t rights) {
    return charged(c, give(c, fixture_space(), rights));
}

/* a sends b the capability h, moved or lent: what MSG_SEND answers. */
static int64_t send_space(int64_t ah, int64_t h, uint32_t disposition) {
    struct cell*          a = bedrock_cell(0);
    struct sys_attachment at = {
        .handle = (uint64_t)h, .rights = SYS_RIGHT_READ, .disposition = disposition
    };
    m.scratch = 0;
    return mail_op(
        0,
        (struct sys_slot){
            .op = SYS_OP_MSG_SEND, .a = (uint64_t)ah, .d = put(a, &at, sizeof at), .e = 1 });
}

/* b takes one message on bh: the handle its event carries. */
static int64_t take_space(int64_t bh) {
    struct cell* b = bedrock_cell(1);
    b->ring->cq_tail = b->cq_head;
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = (uint64_t)bh, .b = 1 }) == 0);
    const struct sys_event* e = mail_event(b, b->cq_head - 1);
    CHECK(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)bh && e->ncaps == 1);
    return (int64_t)e->caps[0];
}

/* Read the actual host grant, independently of the window record. */
static const uint8_t* mapped_block(uint32_t slot, uint64_t va, int prot) {
    const struct grant* g = grant_at(slot, va);
    CHECK(g && g->prot == prot && g->size == SYS_BLOCK_SIZE);
    return g->host;
}

/* While the child is reaped another core can ring CELL_TAKE. With room
 * in the CQ, releasing the child's Space posts RETURNED before ENDED.
 * With no room, even a pending READY must not delay reuse or collection. */
static void completion_trace(int64_t code, bool ready, bool full, bool move) {
    struct cell* owner = bedrock_cell(0);
    struct cell* child = bedrock_cell(1);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_EXIT }) == 0);
    owner->ring->cq_tail = owner->cq_head;
    if (full) {
        for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++)
            cell_committed(owner, 1 + i);
        CHECK(owner->cq_head - owner->ring->cq_tail == SYS_CQ_ENTRIES);
    }
    int64_t space = space_paid(owner, SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_TRANSFER);
    struct sys_attachment loan = { (uint64_t)space, SYS_RIGHT_SAME, SYS_CAP_LEND };
    /* Retry with a pending loan. The parent must be charged just once. */
    host_pressure = true;
    int64_t h = mail_op(
        0,
        (struct sys_slot){
            .op = SYS_OP_CELL_FORK, .a = 1, .d = put(owner, &loan, sizeof loan), .e = 1 });
    CHECK(!host_pressure && h > 0 && child->state == CELL_RUNNABLE);
    uint64_t incarnation = child->incarnation;
    if (ready)
        CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CELL_READY }) == 0);
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP,
        .a = mail_event(child, 0)->caps[0],
        .c = 1,
        .d = out(sizeof(struct sys_space_info)),
        .f = SYS_SPACE_VA
    };
    CHECK(mail_op(1, map) == (int64_t)map.f);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_SPACE_PREPARE, .a = map.f }) == 0);
    ((uint8_t*)mapped_block(1, map.f, 3))[0] = 17;

    uint32_t        head = owner->cq_head;
    struct sys_slot take = { .op = SYS_OP_CELL_TAKE, .a = (uint64_t)h };
    m.peer_op = take;
    m.reap_result = SYS_E_AGAIN;
    if (code == SYS_EXIT_STOPPED) {
        CHECK(bedrock_cell_stop(1) == 0 && !mail_step(1));
    } else if (code == SYS_EXIT_FAULTED) {
        struct sys_fault fault = { 0 };
        CHECK(
            mail_op(
                1, (struct sys_slot){ .op = SYS_OP_PANIC, .a = put(child, &fault, sizeof fault) })
            == 0);
    } else {
        CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_EXIT, .a = (uint64_t)code }) == 0);
    }
    CHECK(!m.reap_result && child->state == CELL_FREE && !grant_at(1, map.f));
    CHECK(owner->ring->cq_head == head + (full ? 0 : 2));
    cell_wake(boot_cell(1));
    CHECK(child->incarnation != incarnation);
    /* Move to the successor. A posted ENDED stays on the old CQ, even
     * when it is the only record that distinguishes two identical faults.
     * An unposted ENDED follows the Cell. The take always follows it. */
    uint32_t holder = move ? 1 : 0;
    uint32_t before = child->cq_head;
    if (move) {
        CHECK(cell_cap_reserve(child, 1) == 0);
        struct cap* k = cap_lookup(&owner->caps, take.a, SYS_OBJ_CELL);
        int64_t     moved = cell_cap_move(owner, k, child);
        CHECK(moved > 0 && mail_op(0, take) == SYS_E_INVALID);
        take.a = (uint64_t)moved;
    }
    CHECK(mail_op(holder, take) == code - SYS_EXIT_FAULTED);
    CHECK(mail_op(holder, take) == SYS_E_CLOSED);
    if (full) {
        owner->ring->cq_tail = head;
        CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_NOP }) == 0);
    }
    bool follows = full && move;
    CHECK(owner->cq_head == head + (follows ? 1 : 2));
    CHECK(child->cq_head == before + (follows ? 1 : 0));
    CHECK(mail_event(owner, head)->kind == SYS_EVENT_RETURNED);
    const struct sys_event* e = follows ? mail_event(child, before) : mail_event(owner, head + 1);
    CHECK(
        e->kind == SYS_EVENT_ENDED && e->endpoint == (follows ? take.a : (uint64_t)h)
        && e->size == sizeof(struct sys_ended));
    struct sys_ended result;
    memcpy(&result, e->payload, sizeof result);
    CHECK(result.code == code && result.flags == (ready ? SYS_ENDED_READY : 0));
    CHECK(mail_op(holder, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = take.a }) == 0);
    CHECK(!child->stopping);
}

/* Give B two views of the same Space. Its live READ handle sees writes,
 * its SNAPSHOT handle only committed bytes. Refuse the second snapshot
 * pin after capturing the first. Nothing of the failed range may survive. */
static struct sys_slot pin_snapshot(struct sys_slot map, uint64_t generation, uint64_t* reader) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    uint64_t     tx = handle(a, SYS_OBJ_CHANNEL);
    uint64_t     rx = handle(b, SYS_OBJ_CHANNEL);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = rx, .b = 1 }) == 1);
    struct sys_attachment at[2] = {
        { .rights = SYS_RIGHT_SNAPSHOT, .disposition = SYS_CAP_MOVE },
        { .rights = SYS_RIGHT_READ, .disposition = SYS_CAP_MOVE }
    };
    for (uint32_t i = 0; i < 2; i++) {
        int64_t clone = mail_op(
            0,
            (struct sys_slot){
                .op = SYS_OP_CAP_CLONE, .a = map.a, .b = at[i].rights | SYS_RIGHT_TRANSFER });
        CHECK(clone > 0);
        at[i].handle = (uint64_t)clone;
    }
    CHECK(
        mail_op(
            0,
            (struct sys_slot){ .op = SYS_OP_MSG_SEND, .a = tx, .d = put(a, at, sizeof at), .e = 2 })
        == 0);
    const struct sys_event* e = mail_event(b, b->cq_head - 1);
    CHECK(e->kind == SYS_EVENT_MESSAGE && e->endpoint == rx && e->ncaps == 2);
    struct sys_slot snap = map;
    snap.a = e->caps[0];
    snap.f = SYS_EXTENT_VA;
    CHECK(mail_op(1, snap) == SYS_E_RIGHTS);
    snap.e = SYS_SPACE_MAP_SNAPSHOT;
    m.corrupt_reads = true;
    CHECK(mail_op(1, snap) == SYS_E_IO && !b->space_window_top);
    m.corrupt_reads = false;
    host_refuse = 2; /* one room check per pin */
    CHECK(mail_op(1, snap) == SYS_E_FULL && !host_refuse && !b->space_window_top);
    CHECK(mail_op(1, snap) == (int64_t)snap.f);
    const struct sys_space_info* info = (void*)cell_ram_at(b, snap.d);
    CHECK(info->generation == generation && info->rights == SYS_RIGHT_READ);
    *reader = e->caps[1];
    map.a = *reader;
    CHECK(mail_op(1, map) == (int64_t)map.f);
    return snap;
}

/* A changes B's windows while B is stopped in a large revoke. B's
 * grants must be settled before B can run again. */
static void while_reader_busy(struct sys_slot op, bool deferred) {
    int64_t mem = mail_op(1, (struct sys_slot){ .op = SYS_OP_MEM_CREATE, .a = SYS_BLOCK_SIZE });
    CHECK(mem > 0);
    map_memory(1, (uint64_t)mem, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    m.unmap_at = 1;
    m.peer_op = op;
    m.expect_deferred = deferred;
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)mem }) == 0);
    CHECK(!m.unmap_at && !bedrock_cell(1)->windows_unsettled);
}

#ifndef RING_FUZZ
/* Leave at most one extent with room for a node copy. */
static void fragment_runs(struct ostore* s, uint64_t except) {
    for (uint64_t i = OSTORE_NODE_PAGES; i < s->area_end; i += OSTORE_NODE_PAGES) {
        if (i / OSTORE_BLOCK_PAGES == except)
            continue;
        uint64_t bit = UINT64_C(1) << (i % 64);
        if (s->live[i / 64] & bit)
            continue;
        s->live[i / 64] |= bit;
        s->efree[i / OSTORE_BLOCK_PAGES]--;
        s->free_pages--;
    }
}

/* Resuming a prepared spill trades a whole extent for credits.
 * Total capacity stays fixed, but a second node copy now fits. */
static void fragmented_resume(bool cached) {
    static uint8_t data[SYS_BLOCK_SIZE];
    struct ostore* s = store_test();
    uint64_t       id[2];
    store_random_id(id);
    uint32_t writer = made(store_space_create(id, 1, 0, STORE_NO_OWNER));
    store_random_id(id);
    uint32_t reader = made(store_space_create(id, 1, 0, STORE_NO_OWNER));
    (void)bedrock_flush();
    CHECK(!store_try_admit(writer, 0, 1));
    struct store_edit* e = store_edit(writer, 0);
    e->prepared = true;
    struct ostore_block node;
    CHECK(!store_block_read(writer, 0, data, &node));
    memset(data, 7, sizeof data);
    CHECK(!store_stage(writer, 0, data, &node, NULL, NULL, e));
    uint64_t first = s->area_first / OSTORE_BLOCK_PAGES;
    fragment_runs(s, first + (node.place[0] / OSTORE_BLOCK_PAGES == first));
    uint64_t before = store_available();
    CHECK(before > OSTORE_RUN_PAGES + 2 * OSTORE_NODE_PAGES);
    CHECK(store_try_admit(reader, 0, 1) == SYS_E_DISK_FULL);
    struct cell* r = bedrock_cell(0);
    bedrock_replicator_cell = r;
    store_refused(reader);
    CHECK(!store_arm_disk(id) && r->spaces == SPACES_IDLE);
    if (cached)
        store_restore(e, &node);
    else
        CHECK(!store_try_admit(writer, 0, 1));
    CHECK(store_available() == before);
    CHECK(r->spaces == SPACES_PENDING);
    CHECK(store_arm_disk(id) == 1 && !store_try_admit(reader, 0, 1));
    store_forget(writer, e);
    store_forget(reader, store_edit(reader, 0));
    CHECK(store_paths(writer, 0) && store_paths(reader, 0));
    CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_EXIT }));
    bedrock_replicator_cell = NULL;
}

/* Break every seven-page run in the old area. The first real pair
 * needs growth despite more than half the volume being free. */
static void fragmented(void) {
    struct ostore* s = store_test();
    uint64_t       id[2];
    store_random_id(id);
    uint32_t space = made(store_space_create(id, 1536, 0, STORE_NO_OWNER));
    (void)bedrock_flush();
    CHECK(s->pages == OSTORE_DEVICE_MIN);
    fragment_runs(s, UINT64_MAX);
    CHECK(s->free_pages > s->pages / 2 && !store_admit(space, 0, 1));
    CHECK(s->pages == MODEL_PAGES && !store_admit(space, 1, 1));
    CHECK(!store_admit(space, 512, 2));
    (void)bedrock_flush();

    /* At maximum size the fourth leaf fits, but its path doesn't.
     * Direct writers have no dirty bits to guide the edit lookup. */
    uint64_t hold = store_available() - 531;
    CHECK(ostore_reserve_work(s, NULL, 0, hold));
    uint64_t                  free = s->free_pages;
    struct store_space_state* state = store_space_state(space);
    CHECK(!state->dirty && store_admit(space, 1024, 3) == SYS_E_DISK_FULL);
    CHECK(!store_edit(space, 1024) && state->paths == 3 && state->groups == 2);
    CHECK(s->free_pages == free && s->promised == hold + 1561 && s->temporary_pages == 84);
    ostore_return_work(s, NULL, 0, hold);
    for (uint32_t i = 0; i < 3; i++)
        store_forget(space, state->edits);
    CHECK(
        store_paths(space, 0) && !s->promised && !s->temporary_pages && s->free_pages == free + 84);
}

/* First cover the shortfall by finishing a flush. Keep that checked
 * grant through growth on the next block and publish both together. */
static void checked_growth(void) {
    struct ostore*  s = store_test();
    struct cell*    c = bedrock_cell(0);
    uint64_t        h = (uint64_t)space_paid(c, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP,
        .a = h,
        .c = 2,
        .d = out(sizeof(struct sys_space_info)),
        .f = SYS_SPACE_VA
    };
    CHECK(mail_op(0, map) == (int64_t)map.f);
    (void)bedrock_flush();
    uint64_t id[2];
    store_random_id(id);
    CHECK(store_space_create(id, 1, 0, STORE_NO_OWNER) >= 0 && s->owed);
    uint64_t hold = store_available() - 554; /* one short of leaf + path + record */
    CHECK(ostore_reserve_work(s, NULL, 0, hold));
    struct sys_slot prepare = {
        .op = SYS_OP_SPACE_PREPARE, .flags = SYS_REPORT_DISK_FULL, .a = map.f
    };
    CHECK(!mail_op(0, prepare) && !s->owed && s->pages == OSTORE_DEVICE_MIN);
    ((uint8_t*)mapped_block(0, map.f, 3))[0] = 37;
    prepare.a += SYS_BLOCK_SIZE;
    CHECK(!mail_op(0, prepare) && s->pages == MODEL_PAGES);
    CHECK(s->promised == hold + 1044 && s->temporary_pages == 42);
    ((uint8_t*)mapped_block(0, prepare.a, 3))[0] = 42;
    CHECK(mapped_block(0, map.f, 3)[0] == 37);
    ostore_return_work(s, NULL, 0, hold);
    struct sys_slot commit = {
        .op = SYS_OP_COMMIT, .flags = SYS_COMMIT_SYNC, .a = put(c, &h, sizeof h), .b = 1
    };
    CHECK(mail_op(0, commit) > 0 && !s->promised && !s->temporary_pages);
    CHECK(mapped_block(0, map.f, 1)[0] == 37 && mapped_block(0, prepare.a, 1)[0] == 42);
}

/* A non-disk refusal wins even when there are no ordinary pages left. */
static void family_full(void) {
    struct ostore* s = store_test();
    uint64_t       h = (uint64_t)space_paid(bedrock_cell(0), SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    uint32_t space = object_at(cap_lookup(&bedrock_cell(0)->caps, h, SYS_OBJ_SPACE)->object)->space;
    uint64_t id[2];
    for (uint32_t i = 1; i < OSTORE_FAMILY_MAX; i++) {
        store_random_id(id);
        CHECK(store_space_fork(space, id) >= 0);
    }
    uint64_t hold = store_available();
    CHECK(ostore_reserve_work(s, NULL, 0, hold));
    store_random_id(id);
    CHECK(store_space_fork(space, id) == SYS_E_FULL && s->pages == OSTORE_DEVICE_MIN);
    ostore_return_work(s, NULL, 0, hold);
}

/* Init's temporary roots are usable only by capability. They keep the
 * lifetime of a temporary fork even when prepared for a cell start. */
static void temporary_root(void) {
    struct cell*    c = bedrock_cell(0);
    struct sys_slot open = {
        .op = SYS_OP_SPACE_OPEN, .a = instance_of(c), .d = SYS_SPACE_OPEN_TEMPORARY
    };
    bedrock_init_cell = NULL;
    CHECK(mail_op(0, open) == SYS_E_INVALID);
    bedrock_init_cell = c;
    open.b = 1;
    CHECK(mail_op(0, open) == SYS_E_INVALID);
    open.b = 0;
    int64_t h = mail_op(0, open);
    CHECK(h > 0);
    struct object* root = object_at(cap_lookup(&c->caps, (uint64_t)h, SYS_OBJ_SPACE)->object);
    uint64_t       id[2], blocks, generation, flags;
    store_space_info(root->space, id, &blocks, &generation, &flags);
    CHECK(!root->start_root && flags == SYS_SPACE_NEW && blocks == 1);
    CHECK(store_space_lookup(id) == root->space && store_space_find(id) < 0);
    CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)h }));
    CHECK(store_space_lookup(id) < 0);
    bedrock_init_cell = NULL;
}

/* A flush delivers COMMITTED and can in turn release a Space and
 * advance the walk. At last close, defer the unlink to that walk
 * before delivery can invalidate the unheld record number. */
static void deferred_unlink(void) {
    struct ostore* s = store_test();
    struct cell*   c = bedrock_cell(0);
    bedrock_init_cell = c;
    struct sys_slot root = {
        .op = SYS_OP_SPACE_OPEN,
        .a = instance_of(c),
        .b = put(c, "pending", 7),
        .c = 7,
        .d = SYS_SPACE_OPEN_DEFAULT_STORE
    };
    int64_t grant = mail_op(0, root);
    CHECK(grant > 0);
    uint64_t owner = (uint64_t)grant;
    uint32_t parent = object_at(cap_lookup(&c->caps, owner, SYS_OBJ_SPACE)->object)->space;
    (void)bedrock_flush();
    struct sys_slot create = { .op = SYS_OP_SPACE_CREATE, .a = 1, .c = out(16), .d = owner };
    int64_t         h = mail_op(0, create);
    CHECK(h > 0 && s->owed);
    uint32_t space = object_at(cap_lookup(&c->caps, (uint64_t)h, SYS_OBJ_SPACE)->object)->space;
    uint64_t before = store_flushed();
    uint64_t incarnation = store_space_incarnation(space);
    uint64_t id[2];
    memcpy(id, cell_ram_at(c, create.c), sizeof id);
    struct sys_slot open = { .op = SYS_OP_SPACE_OPEN, .a = owner, .b = id[0], .c = id[1] };
    int64_t         second = mail_op(0, open);
    CHECK(second > 0);
    CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)second }));
    int64_t held = mail_op(0, create);
    CHECK(held > 0);
    /* Model outstanding promises after other unlinks spent the reserve,
     * one page short of another unlink until the flush returns pages. */
    CHECK(!s->promised);
    s->promised = s->free_pages - s->owed - OSTORE_FLOOR - OSTORE_OWED_DELETE + 1;
    CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)h }));
    CHECK(store_flushed() == before && store_space_incarnation(space) != incarnation);
    CHECK(ostore_record(s, space + 2)->flags & OSTORE_REC_NEW);
    CHECK(mail_op(0, open) == SYS_E_INVALID);
    CHECK(store_space_lookup(id) == space);
    /* Keep the other child open across the pending label's last close.
     * Its birth must fail before the walk marks either record deleting. */
    CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = owner }));
    CHECK(object_find_space(parent) < 0 && (ostore_record(s, parent + 2)->flags & OSTORE_REC_NEW));
    struct sys_slot commit = { .op = SYS_OP_COMMIT, .a = put(c, &held, sizeof held), .b = 1 };
    CHECK(mail_op(0, commit) == SYS_E_INVALID);
    bedrock_init_cell = NULL;
    CHECK(bedrock_flush() > before && store_step() == 1);
    CHECK(ostore_record(s, space + 2)->flags & OSTORE_REC_DELETING);
    CHECK(s->pages == OSTORE_DEVICE_MIN);
    ostore_return_work(s, NULL, 0, s->promised);
}

/* Three births and eleven unlinks fit separately. Together they
 * need 514 pages when only 511 remain above the floor. */
static void metadata_growth(void) {
    struct ostore*  s = store_test();
    struct cell*    c = bedrock_cell(0);
    uint32_t        rights = SYS_RIGHT_READ | SYS_RIGHT_WRITE;
    uint64_t        owner = (uint64_t)space_paid(c, rights);
    uint64_t        handles[14];
    struct sys_slot create = { .op = SYS_OP_SPACE_CREATE, .a = 1, .c = out(16), .d = owner };
    for (uint32_t i = 0; i < 14; i++) {
        int64_t h = mail_op(0, create);
        CHECK(h > 0);
        handles[i] = (uint64_t)h;
    }
    struct sys_slot commit = {
        .op = SYS_OP_COMMIT, .flags = SYS_COMMIT_SYNC, .a = put(c, handles, sizeof handles), .b = 11
    };
    CHECK(mail_op(0, commit) > 0);
    uint64_t hold = store_available();
    CHECK(ostore_reserve_work(s, NULL, 0, hold));
    CHECK(store_commit_room(0, 11) && store_commit_room(51, 0));
    CHECK(!store_commit_room(0, 16) && !store_commit_room(3, 11));
    store_plan_begin();
    CHECK(!store_recover(&(struct store_pressure){ 0 }));
    CHECK(ostore_decide(s, 1, 3 * OSTORE_OWED(1) + 11 * OSTORE_OWED_DELETE) == OSTORE_E_FULL);
    CHECK(store_tx_end() > 0 && s->pages == OSTORE_DEVICE_MIN && s->promised == hold);
    commit.c = commit.a;
    commit.d = 11;
    commit.a += 11 * sizeof(uint64_t);
    commit.b = 3;
    CHECK(mail_op(0, commit) > 0 && s->pages == MODEL_PAGES && s->promised == hold);
    ostore_return_work(s, NULL, 0, hold);
    for (uint32_t i = 0; i < 14; i++) {
        struct cap* cap = cap_lookup(&c->caps, handles[i], SYS_OBJ_SPACE);
        CHECK((i < 11) == !cap);
        if (cap)
            CHECK(!(ostore_record(s, object_at(cap->object)->space + 2)->flags & OSTORE_REC_NEW));
    }
}

static void reclaim_all(void) {
    CHECK(space_reclaim(SYS_BLOCK_POOL_LEAST));
}

/* No descriptor for the last block. Rewriting an existing block still
 * works, and discarding it makes its descriptor available immediately.
 * The second page of descriptors comes from reclaiming clean frames. The
 * block being written is one, read before and not the last fill. */
static void edit_room(void) {
    static bool  backed;
    struct cell* a = bedrock_cell(0);
    uint64_t     h = (uint64_t)space_paid(a, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    uint64_t     n = 2 * room_page() / sizeof(struct store_edit);
    CHECK(n > 1 && n < SYS_SPACE_BLOCKS_MAX);
    CHECK(
        mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_GROW, .a = h, .b = n - 1 })
        == (int64_t)n + 1);
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP,
        .a = h,
        .c = n + 1,
        .d = out(sizeof(struct sys_space_info)),
        .f = SYS_SPACE_VA
    };
    CHECK(mail_op(0, map) == (int64_t)map.f);
    struct sys_slot prepare = {
        .op = SYS_OP_SPACE_PREPARE, .flags = SYS_REPORT_DISK_FULL, .a = map.f
    };
    struct sys_slot read = { .op = SYS_OP_SPACE_PREPARE, .a = map.f, .b = SYS_RIGHT_READ };
    CHECK(mail_op(0, read) == 0);
    host_store_short = backed ? NULL : reclaim_all;
    for (uint64_t i = 0; i < n; i++) {
        read.a += SYS_BLOCK_SIZE;
        CHECK(mail_op(0, read) == 0 && grant_at(0, prepare.a));
        CHECK(mail_op(0, prepare) == 0);
        ((uint8_t*)mapped_block(0, prepare.a, 3))[0] = 57;
        prepare.a += SYS_BLOCK_SIZE;
    }
    CHECK(!host_store_short);
    backed = true;
    uint64_t available = store_available(), pages = store_test()->pages;
    CHECK(mail_op(0, prepare) == SYS_E_FULL && mapped_block(0, prepare.a, 1)[0] == 0);
    CHECK(store_test()->pages == pages);
    CHECK(store_available() == available && mapped_block(0, map.f, 3)[0] == 57);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_PREPARE, .a = map.f }) == 0);
    struct sys_block_range first = { 0, 1 };
    CHECK(
        mail_op(
            0,
            (struct sys_slot){
                .op = SYS_OP_SPACE_DISCARD, .a = h, .b = put(a, &first, sizeof first), .c = 1 })
        == 0);
    CHECK(mail_op(0, prepare) == 0 && mapped_block(0, prepare.a, 3)[0] == 0);
    CHECK(mapped_block(0, map.f + SYS_BLOCK_SIZE, 3)[0] == 57);
}

/* B's 513 oldest frames all need a deferred revoke. A can still
 * recycle its own oldest frame without waiting for B to resume. */
static void busy_huge_pool(void) {
    for (uint32_t k = 0; k < 2; k++) {
        uint32_t slot = 1 - k;
        uint64_t n = slot ? 513 : 64;
        uint64_t h = (uint64_t)space_paid(bedrock_cell(slot), SYS_RIGHT_READ | SYS_RIGHT_WRITE);
        CHECK(
            mail_op(slot, (struct sys_slot){ .op = SYS_OP_SPACE_GROW, .a = h, .b = n - 1 })
            == (int64_t)n + 1);
        struct sys_slot map = {
            .op = SYS_OP_SPACE_MAP,
            .a = h,
            .b = 1,
            .c = n,
            .d = out(sizeof(struct sys_space_info)),
            .f = SYS_SPACE_VA
        };
        CHECK(mail_op(slot, map) == (int64_t)map.f);
        for (uint64_t i = 0; i < (slot ? 513 : 63); i++)
            trace_fault(slot, map.f + i * SYS_BLOCK_SIZE, false, false);
    }
    uint64_t last = SYS_SPACE_VA + 63 * SYS_BLOCK_SIZE;
    while_reader_busy(
        (struct sys_slot){ .op = SYS_OP_SPACE_PREPARE, .a = last, .b = SYS_RIGHT_READ }, true);
    CHECK(grant_at(0, last) && !grant_at(0, SYS_SPACE_VA));
    CHECK(!grant_at(1, SYS_SPACE_VA + 512 * SYS_BLOCK_SIZE));
}

/* Two spills from B would leave both frames held. The only reusable
 * backing is A's unmapped write, after them in the dirty queue. */
static void busy_dirty_pool(void) {
    space_test_limit = 3;
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP, .b = 1, .d = out(sizeof(struct sys_space_info)), .f = SYS_SPACE_VA
    };
    for (uint32_t k = 0; k < 2; k++) {
        uint32_t slot = 1 - k;
        map.a = (uint64_t)space_paid(bedrock_cell(slot), SYS_RIGHT_READ | SYS_RIGHT_WRITE);
        uint64_t grow = 1;
        CHECK(
            mail_op(slot, (struct sys_slot){ .op = SYS_OP_SPACE_GROW, .a = map.a, .b = grow })
            == (int64_t)grow + 2);
        map.c = slot ? 2 : 1;
        CHECK(mail_op(slot, map) == (int64_t)map.f);
        for (uint64_t i = 0; i < map.c; i++)
            trace_fault(slot, map.f + i * SYS_BLOCK_SIZE, true, false);
    }
    ((uint8_t*)mapped_block(0, map.f, 3))[0] = 41;
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_UNMAP, .a = map.a }) == 0);
    map.b = 2;
    CHECK(mail_op(0, map) == (int64_t)map.f);
    while_reader_busy(
        (struct sys_slot){ .op = SYS_OP_SPACE_PREPARE, .a = map.f, .b = SYS_RIGHT_READ }, false);
    CHECK(
        grant_at(0, map.f) && grant_at(1, SYS_SPACE_VA)
        && grant_at(1, SYS_SPACE_VA + SYS_BLOCK_SIZE));
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_UNMAP, .a = map.a }) == 0);
    map.b = 1;
    CHECK(mail_op(0, map) == (int64_t)map.f);
    trace_fault(0, map.f, false, false);
    CHECK(mapped_block(0, map.f, 1)[0] == 41);
    space_test_limit = 0;
}
#endif

/* A writable block and the slot that publishes it. */
static struct sys_slot dirty_block(uint32_t slot) {
    struct cell*    c = bedrock_cell(slot);
    int64_t         h = space_paid(c, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP,
        .a = (uint64_t)h,
        .c = 1,
        .d = out(sizeof(struct sys_space_info)),
        .f = SYS_SPACE_VA
    };
    CHECK(mail_op(slot, map) == (int64_t)map.f);
    trace_fault(slot, map.f, true, false);
    ((uint8_t*)mapped_block(slot, map.f, 3))[0] = 11;
    return (struct sys_slot){ .op = SYS_OP_COMMIT, .a = put(c, &h, sizeof h), .b = 1 };
}

#ifndef RING_FUZZ
/* The model has one running thread at a time. Lend it to the peer
 * exactly after the first edit and take it back on request or when
 * the peer actually sleeps on the conflicting object. */
static struct {
    pthread_mutex_t mutex;
    pthread_cond_t  changed;
    pthread_t       thread;
    bool            paused;
    struct sys_slot op;
    int64_t         result;
    uint32_t        other;
} prep = { .mutex = PTHREAD_MUTEX_INITIALIZER, .changed = PTHREAD_COND_INITIALIZER };

static void after_edit(void) {
    host_unlocked = NULL;
    CHECK(!bedrock_locked());
    CHECK(!pthread_mutex_lock(&prep.mutex));
    prep.paused = true;
    CHECK(!pthread_cond_signal(&prep.changed));
    while (prep.paused)
        CHECK(!pthread_cond_wait(&prep.changed, &prep.mutex));
    CHECK(!pthread_mutex_unlock(&prep.mutex));
}

static void* prepare_thread(void* arg) {
    (void)arg;
    bedrock_lock();
    host_unlocked = after_edit;
    prep.result = space_op_commit(bedrock_cell(1), &prep.op);
    CHECK(!host_unlocked);
    bedrock_unlock();
    return NULL;
}

static void pause_commit(struct sys_slot op) {
    prep.op = op;
    prep.other = UINT32_MAX;
    prep.result = 0;
    bedrock_unlock();
    CHECK(!pthread_mutex_lock(&prep.mutex));
    CHECK(!pthread_create(&prep.thread, NULL, prepare_thread, NULL));
    while (!prep.paused)
        CHECK(!pthread_cond_wait(&prep.changed, &prep.mutex));
    CHECK(!pthread_mutex_unlock(&prep.mutex));
    bedrock_lock();
    host_check_grants();
}

static void resume_commit(void) {
    CHECK(!bedrock_locked() && prep.paused);
    if (prep.other != UINT32_MAX)
        CHECK(!object_at(prep.other)->freeze); /* no partial claim */
    CHECK(!pthread_mutex_lock(&prep.mutex));
    prep.paused = false;
    CHECK(!pthread_cond_signal(&prep.changed));
    CHECK(!pthread_mutex_unlock(&prep.mutex));
    CHECK(!pthread_join(prep.thread, NULL));
}

static int64_t finish_commit(void) {
    bedrock_unlock();
    resume_commit();
    bedrock_lock();
    host_check_grants();
    return prep.result;
}

static uint64_t commit_handle(uint32_t slot, struct sys_slot op) {
    uint64_t h;
    memcpy(&h, cell_ram_at(bedrock_cell(slot), op.a), sizeof h);
    return h;
}

static uint64_t map_alias(uint32_t slot, uint32_t object, uint64_t va, bool snapshot) {
    struct cell* c = bedrock_cell(slot);
    uint32_t     rights =
        snapshot ? SYS_RIGHT_SNAPSHOT : SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DELEGATE;
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP,
        .a = (uint64_t)charged(c, give(c, object, rights)),
        .c = 2,
        .d = out(sizeof(struct sys_space_info)),
        .e = snapshot ? SYS_SPACE_MAP_SNAPSHOT : 0,
        .f = va
    };
    CHECK(mail_op(slot, map) == (int64_t)va);
    return map.a;
}

/* Twelve unlinks fit at freeze. A peer takes the ordinary headroom
 * during staging, leaving only 511 pages for the 528 due. Recovery
 * must retry the copied handles even if delivery overwrote both lists. */
static void growth_after_freeze(void) {
    struct ostore*  s = store_test();
    struct cell*    c = bedrock_cell(1);
    struct sys_slot op = dirty_block(1);
    uint64_t        h = commit_handle(1, op);
    uint32_t        object = cap_lookup(&c->caps, h, SYS_OBJ_SPACE)->object;
    uint32_t        space = object_at(object)->space;
    (void)map_alias(0, object, SYS_EXTENT_VA, false);
    uint64_t va = SYS_EXTENT_VA + SYS_BLOCK_SIZE;
    trace_fault(0, va, true, false);
    ((uint8_t*)mapped_block(0, va, 3))[0] = 42;
    uint64_t drop[12];
    for (uint32_t i = 0; i < 12; i++) {
        uint64_t id[2];
        store_random_id(id);
        uint32_t old = made(store_space_create(id, 1, SYS_SPACE_DELETABLE, space));
        drop[i] = (uint64_t)charged(c, give(c, made(object_create_space(old)), SYS_RIGHT_WRITE));
    }
    op.c = put(c, drop, sizeof drop);
    op.d = 12;
    (void)bedrock_flush();
    pause_commit(op);
    CHECK(object_at(object)->freeze && store_edit(space, 0)->work.rec);
    uint64_t hold = store_available();
    CHECK(ostore_reserve_work(s, NULL, 0, hold) && !store_commit_room(0, 12));
    memset(cell_ram_at(c, op.a), 0, sizeof h);
    memset(cell_ram_at(c, op.c), 0, sizeof drop);
    CHECK(finish_commit() > 0 && s->pages == MODEL_PAGES && s->promised == hold);
    CHECK(!object_at(object)->freeze && !store_space_state(space)->edits);
    CHECK(mapped_block(1, SYS_SPACE_VA, 1)[0] == 11 && mapped_block(0, va, 1)[0] == 42);
    for (uint32_t i = 0; i < 12; i++)
        CHECK(!cap_lookup(&c->caps, drop[i], SYS_OBJ_SPACE));
    ostore_return_work(s, NULL, 0, hold);
}

/* Slot 1 has two edits in X. Slot 0 has a second open writer and
 * publishes or cancels Y with X half staged. Map a fresh snapshot
 * during the pause, then refuse X or switch it and check the event. */
static void independent_commit(bool cancel_peer, bool refuse) {
    struct cell*    a = bedrock_cell(1);
    struct cell*    b = bedrock_cell(0);
    struct sys_slot first = dirty_block(1), second = dirty_block(0);
    uint64_t        h = commit_handle(1, first);
    uint32_t        object = cap_lookup(&a->caps, h, SYS_OBJ_SPACE)->object;
    uint32_t        space = object_at(object)->space;
    CHECK(mail_op(1, first) > 0);
    uint64_t va = SYS_EXTENT_VA, snap = va + 2 * SYS_BLOCK_SIZE;
    (void)map_alias(0, object, va, false);
    trace_fault(0, va, true, false);
    trace_fault(0, va + SYS_BLOCK_SIZE, true, false);
    CHECK(!mail_op(1, (struct sys_slot){ .op = SYS_OP_SPACE_PREPARE, .a = SYS_SPACE_VA }));
    uint8_t* live = (uint8_t*)mapped_block(1, SYS_SPACE_VA, 3);
    live[0] = 33;
    ((uint8_t*)mapped_block(0, va + SYS_BLOCK_SIZE, 3))[0] = 44;
    struct ostore_pair pair = store_edit(space, 0)->pair;
    /* A fresh resident over zero needs no device read. Replace a
     * nonempty leaf so adoption must check the old place inventory. */
    if (cancel_peer) {
        CHECK(mail_op(0, second) > 0);
        trace_fault(0, SYS_SPACE_VA, true, false);
        ((uint8_t*)mapped_block(0, SYS_SPACE_VA, 3))[SYS_PAGE_SIZE] = 12;
    }
    uint64_t gen = store_flush_target();
    uint32_t resident = store_space_state(space)->units;
    CHECK(resident == 4); /* two writers' frames and their committed shadows */
    if (cancel_peer)
        space_vm_busy(b, true);
    pause_commit(first);
    if (cancel_peer) {
        CHECK(b->windows_unsettled && mapped_block(0, va, 3) == live);
        space_vm_busy(b, false); /* settling now must grant only READ */
    }
    CHECK(store_edit(space, 0)->work.rec && !store_edit(space, 1)->work.rec);
    CHECK(mapped_block(0, va, 1) == live && mapped_block(1, SYS_SPACE_VA, 1) == live);
    m.damage_after_write = cancel_peer;
    second.flags = SYS_COMMIT_SYNC;
    int64_t r = mail_op(0, second);
    CHECK(cancel_peer ? r == SYS_E_IO : r > (int64_t)gen && store_flushed() == (uint64_t)r);
    m.corrupt_reads = false;
    CHECK(mapped_block(0, SYS_SPACE_VA, cancel_peer ? 3 : 1)[0] == 11);
    CHECK(mapped_block(0, va, 1) == live && mapped_block(1, SYS_SPACE_VA, 1) == live);
    uint64_t watch = map_alias(0, object, snap, true);
    uint32_t head = b->cq_head;
    uint64_t free = store_available();
    gen = store_flush_target();
    /* Fail either the next base read or adoption after the final encode. */
    m.corrupt_reads = refuse && cancel_peer;
    m.damage_after_write = refuse && !cancel_peer;
    if (cancel_peer)
        space_vm_busy(b, true);
    r = finish_commit();
    if (cancel_peer)
        space_vm_busy(b, false);
    m.corrupt_reads = false;
    if (refuse) {
        CHECK(!m.damage_after_write);
        CHECK(r == SYS_E_IO && gen == store_flush_target() && free == store_available());
        CHECK(!memcmp(&pair, &store_edit(space, 0)->pair, sizeof pair));
        CHECK(!store_edit(space, 0)->work.rec && b->cq_head == head);
        CHECK(store_space_state(space)->units == resident);
        CHECK(mapped_block(0, va, 3) == live && mapped_block(1, SYS_SPACE_VA, 3) == live);
        /* A byte already changed before refusal must survive a retry
         * that only changes another page. The original shadow is 11. */
        ((uint8_t*)mapped_block(0, va, 3))[SYS_PAGE_SIZE] = 55;
        r = mail_op(1, first);
    }
    CHECK(r > (int64_t)gen && !object_at(object)->freeze && b->cq_head == head + 1);
    const struct sys_event* event = mail_event(b, head);
    uint64_t                revision[] = { watch, (uint64_t)r };
    CHECK(event->kind == SYS_EVENT_REVISION && !memcmp(event->payload, revision, sizeof revision));
    trace_fault(0, snap, false, false);
    CHECK(mapped_block(0, snap, 1)[0] == 11);
    CHECK(mapped_block(0, va, 1) == live && mapped_block(1, SYS_SPACE_VA, 1) == live);
    uint64_t latest = snap + 2 * SYS_BLOCK_SIZE;
    (void)map_alias(0, object, latest, true);
    trace_fault(0, latest, false, false);
    CHECK(mapped_block(0, latest, 1)[0] == 33);
    CHECK(mapped_block(0, latest, 1)[SYS_PAGE_SIZE] == (refuse ? 55 : 0));
}

/* A owns X and Z. A second commit asks for Y first, then Z. Every
 * conflicting operation resumes through its normal validation path. */
enum conflict_op { OVERLAP, FAULT, PREPARE, GROW, DISCARD };
static void conflicting_commit(enum conflict_op op) {
    struct cell*    a = bedrock_cell(1);
    struct cell*    b = bedrock_cell(0);
    struct sys_slot first = dirty_block(1), second = dirty_block(0);
    uint64_t        h = commit_handle(1, first), y = commit_handle(0, second);
    uint32_t        z = fixture_space();
    uint64_t        va = SYS_EXTENT_VA;
    uint64_t        az = map_alias(1, z, va, false);
    trace_fault(1, va, true, false);
    ((uint8_t*)mapped_block(1, va, 3))[0] = 62;
    uint64_t handles[] = { h, az, h };
    first.a = put(a, handles, sizeof handles);
    first.b = 3;
    pause_commit(first);
    CHECK(object_at(z)->freeze);
    uint64_t bz = map_alias(0, z, va, false);
    trace_fault(0, va, false, false);
    CHECK(mapped_block(0, va, 1)[0] == 62);
    prep.other = cap_lookup(&b->caps, y, SYS_OBJ_SPACE)->object;
    switch (op) {
        case OVERLAP: {
            uint64_t both[] = { y, bz };
            second.a = put(b, both, sizeof both);
            second.b = 2;
            int64_t r = mail_op(0, second);
            CHECK(r > prep.result && !store_space_state(object_at(prep.other)->space)->dirty);
            break;
        }
        case FAULT:
            trace_fault(0, va, true, false);
            CHECK(mapped_block(0, va, 3)[0] == 62);
            break;
        case PREPARE:
            CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_PREPARE, .a = va }));
            CHECK(store_edit(object_at(z)->space, 0)->prepared);
            break;
        case GROW:
            CHECK(
                mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_GROW, .a = bz, .b = 511 }) == 513);
            break;
        case DISCARD: {
            struct sys_block_range range = { 0, 1 };
            CHECK(!mail_op(
                0,
                (struct sys_slot){
                    .op = SYS_OP_SPACE_DISCARD,
                    .a = bz,
                    .b = put(b, &range, sizeof range),
                    .c = 1 }));
            trace_fault(0, va, false, false);
            CHECK(!mapped_block(0, va, 1)[0]);
            break;
        }
    }
    CHECK(!prep.paused && prep.result > 0 && !object_at(z)->freeze);
}

/* A prepared rewrite still borrows page zero. Fail pressure before
 * losing our only resident copy, including after cancellation. */
static void damaged_prefix(bool cold) {
    space_test_limit = 1; /* no disposable shadow frame */
    struct cell* a = bedrock_cell(1);

    struct sys_slot op = dirty_block(1);
    CHECK(mail_op(1, op) > 0);
    uint64_t h = commit_handle(1, op);
    uint32_t x = cap_lookup(&a->caps, h, SYS_OBJ_SPACE)->object;
    uint32_t space = object_at(x)->space;
    uint64_t va = SYS_EXTENT_VA;
    (void)map_alias(0, x, va, false);
    uint32_t load = fixture_space();
    (void)map_alias(0, load, SYS_SPACE_VA, false);
    (void)map_alias(1, load, SYS_EXTENT_VA, false);
    for (uint32_t i = 0; i < 2; i++) {
        uint64_t at = va + i * SYS_BLOCK_SIZE;
        CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_PREPARE, .a = at }));
        ((uint8_t*)mapped_block(0, at, 3))[SYS_PAGE_SIZE] = (uint8_t)(60 + i);
    }
    uint64_t           free = store_available();
    struct ostore_pair pair = store_edit(space, 0)->pair;
    struct sys_slot    pressure = {
        .op = SYS_OP_SPACE_PREPARE, .a = SYS_SPACE_VA, .b = SYS_RIGHT_READ
    };
    if (cold) {
        CHECK(!mail_op(0, pressure) && store_edit(space, 0)->work.rec);
        space_test_limit = 0;
        pressure.a = va;
    }
    uint64_t gen = store_flush_target();
    pause_commit(op);
    CHECK(store_edit(space, 0)->work.rec && !store_edit(space, 1)->work.rec);
    /* Damage only the private node. The old base is still readable. */
    for (uint32_t i = 0; i < 2; i++) {
        m.corrupt_node[i] = store_edit(space, 0)->work.leaf.place[i] & OSTORE_PLACE_PAGE;
        CHECK(m.corrupt_node[i]);
    }
    CHECK(mail_op(0, pressure) == SYS_E_IO && !grant_at(0, va));
    if (cold) {
        /* Repair before admission. The live reload failure alone must
         * still refuse this attempt, even after a successful reread. */
        m.corrupt_node[0] = m.corrupt_node[1] = 0;
        CHECK(!mail_op(0, pressure));
        CHECK(finish_commit() == SYS_E_IO && store_flush_target() == gen);
        CHECK(store_edit(space, 0)->work.rec && store_available() == free);
        CHECK(mail_op(1, op) > 0);
        CHECK(mapped_block(0, va, 1)[0] == 11 && mapped_block(0, va, 1)[SYS_PAGE_SIZE] == 60);
        return;
    }
    CHECK(store_space_state(space)->units == 2);
    trace_fault(0, va, false, false);
    CHECK(mapped_block(0, va, 1)[0] == 11 && mapped_block(0, va, 1)[SYS_PAGE_SIZE] == 60);
    CHECK(finish_commit() == SYS_E_IO && store_flush_target() == gen);
    m.corrupt_node[0] = m.corrupt_node[1] = 0;
    m.corrupt_reads = true;
    CHECK(store_available() == free && !memcmp(&pair, &store_edit(space, 0)->pair, sizeof pair));
    CHECK(store_edit(space, 0)->refresh && !store_edit(space, 0)->work.rec);
    /* Eviction detached the writer. The fault above installed a read grant. */
    CHECK(mapped_block(0, va, 1)[SYS_PAGE_SIZE] == 60);
    /* Cell 0 just filled that window and must keep it. Use a different cell for pressure. */
    pressure.a = SYS_EXTENT_VA;
    uint64_t reads = m.device_reads;
    CHECK(mail_op(1, pressure) == SYS_E_IO && m.device_reads == reads + 2);
    CHECK(store_edit(space, 0)->refresh && store_available() == free);
    CHECK(!memcmp(&pair, &store_edit(space, 0)->pair, sizeof pair));
    m.corrupt_reads = false;
    reads = m.device_reads;
    /* A single refresh reads the node and the separate data run. */
    CHECK(!mail_op(1, pressure) && m.device_reads == reads + 2);
    CHECK(!store_edit(space, 0)->refresh && store_edit(space, 0)->work.rec);
    space_test_limit = 0;
    trace_fault(0, va, false, false);
    CHECK(mail_op(1, op) > 0);
    CHECK(mapped_block(0, va, 1)[0] == 11 && mapped_block(0, va, 1)[SYS_PAGE_SIZE] == 60);
}

/* One frame per kind. Pressure takes both the prepared prefix and the
 * untouched suffix. A new holder defeats UNHELD at final admission. */
static void evicted_commit(void) {
    space_test_limit = 1; /* no disposable shadow frame */
    struct cell*    a = bedrock_cell(1);
    struct cell*    b = bedrock_cell(0);
    struct sys_slot op = dirty_block(1);
    uint64_t        h = commit_handle(1, op);
    uint32_t        x = cap_lookup(&a->caps, h, SYS_OBJ_SPACE)->object;
    uint32_t        space = object_at(x)->space;
    uint64_t        va = SYS_EXTENT_VA;
    (void)map_alias(0, x, va, false);
    uint64_t id[2];
    store_random_id(id);
    uint32_t old = made(store_space_create(id, 2, SYS_SPACE_DELETABLE, space));
    uint32_t retire = made(object_create_space(old));
    uint64_t drop = (uint64_t)charged(a, give(a, retire, SYS_RIGHT_WRITE | SYS_RIGHT_READ));
    op.c = put(a, &drop, sizeof drop);
    op.d = 1;
    op.flags = SYS_COMMIT_UNHELD;
    uint32_t pressure = fixture_space();
    (void)map_alias(0, pressure, SYS_SPACE_VA, false);
    struct ostore_pair pair[2];
    for (uint32_t i = 0; i < 2; i++) {
        uint64_t at = va + i * SYS_BLOCK_SIZE;
        if (i)
            CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_PREPARE, .a = at }));
        else
            trace_fault(0, at, true, false); /* ordinary write also retains its pair */
        CHECK(store_edit(space, i)->prepared == (i != 0));
        ((uint8_t*)mapped_block(0, at, 3))[0] = (uint8_t)(60 + i);
        pair[i] = store_edit(space, i)->pair;
    }
    uint64_t free = store_available();
    pause_commit(op);
    CHECK(
        object_at(retire)->freeze && store_edit(space, 0)->work.rec
        && !store_edit(space, 1)->work.rec);
    for (uint32_t i = 0; i < 2; i++) {
        trace_fault(0, SYS_SPACE_VA + i * SYS_BLOCK_SIZE, false, false);
        CHECK(!grant_at(0, va + i * SYS_BLOCK_SIZE));
        CHECK(store_edit(space, i)->work.rec && store_available() == free);
    }
    CHECK(!grant_at(1, SYS_SPACE_VA) && !store_space_state(space)->units);
    space_test_limit = 0;
    trace_fault(0, va, false, false);
    CHECK(mapped_block(0, va, 1)[0] == 60);
    uint64_t extra = (uint64_t)charged(b, give(b, retire, SYS_RIGHT_READ));
    uint64_t reads = m.device_reads;
    /* The caller's input buffers may overlap incoming events. */
    memset(cell_ram_at(a, op.c), 0, sizeof drop);
    /* Only the suffix spilled ahead of the cursor. Its node and one
     * data page fit in the prefetch. Cancellation does no further I/O. */
    CHECK(
        finish_commit() == SYS_E_BUSY && reads + 1 == m.device_reads && free == store_available());
    memcpy(cell_ram_at(a, op.c), &drop, sizeof drop);
    CHECK(cap_lookup(&a->caps, drop, SYS_OBJ_SPACE) && !object_at(retire)->freeze);
    CHECK(mapped_block(0, va, 1)[0] == 60 && !grant_at(1, SYS_SPACE_VA));
    for (uint32_t i = 0; i < 2; i++) {
        uint64_t at = va + i * SYS_BLOCK_SIZE;
        trace_fault(0, at, true, false);
        CHECK(mapped_block(0, at, 3)[0] == 60 + i && store_available() == free);
        CHECK(!memcmp(&pair[i], &store_edit(space, i)->pair, sizeof pair[i]));
    }
    CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = extra }));
    /* Unlink with a surviving writer. Its edits were never submitted. */
    uint64_t old_va = va + 2 * SYS_BLOCK_SIZE;
    (void)map_alias(0, retire, old_va, false);
    trace_fault(0, old_va, true, false);
    ((uint8_t*)mapped_block(0, old_va, 3))[0] = 73;
    op.flags = 0;
    pause_commit(op);
    CHECK(mapped_block(0, old_va, 1)[0] == 73);
    CHECK(finish_commit() > 0 && store_space_find(id) < 0);
    CHECK(mapped_block(0, old_va, 3)[0] == 73 && store_space_state(old)->dirty == 1);
}

/* A peer moves its writer during preparation. The old slot loses the
 * grant immediately. The queued writer leaves with the stopped receiver.
 * Last live close discards the edits even with a snapshot still open. */
static void moved_commit(void) {
    struct cell*                a = bedrock_cell(1);
    struct cell*                b = bedrock_cell(0);
    const struct sys_boot_info* sender = (const void*)cell_ram_at(b, SYS_BOOT_INFO_IPA);
    int64_t                     tx = (int64_t)sender->boot_cap;
    struct sys_slot             op = dirty_block(1);
    uint64_t                    h = commit_handle(1, op);
    uint32_t                    x = cap_lookup(&a->caps, h, SYS_OBJ_SPACE)->object;
    uint32_t                    space = object_at(x)->space;
    uint64_t                    alias = map_alias(0, x, SYS_SPACE_VA, false);
    (void)map_alias(0, x, SYS_EXTENT_VA, true);
    trace_fault(0, SYS_SPACE_VA, true, false);
    trace_fault(0, SYS_SPACE_VA + SYS_BLOCK_SIZE, true, false);
    uint64_t other = SYS_EXTENT_VA + 2 * SYS_BLOCK_SIZE;
    uint64_t kept = map_alias(0, x, other, false);
    trace_fault(0, other, true, false);
    struct ostore_pair pair = store_edit(space, 0)->pair;
    pause_commit(op);
    CHECK(mapped_block(0, other, 1)[0] == 11);
    CHECK(send_space(tx, (int64_t)alias, SYS_CAP_MOVE) == 0);
    CHECK(!grant_at(0, SYS_SPACE_VA) && !grant_at(0, SYS_SPACE_VA + SYS_BLOCK_SIZE));
    (void)map_alias(0, fixture_space(), SYS_SPACE_VA, false);
    trace_fault(0, SYS_SPACE_VA, false, false);
    CHECK(!bedrock_cell_stop(1));
    uint64_t reads = m.device_reads, free = store_available();
    CHECK(finish_commit() == SYS_E_INVALID && reads == m.device_reads);
    CHECK(free == store_available() && !memcmp(&pair, &store_edit(space, 0)->pair, sizeof pair));
    CHECK(mapped_block(0, other, 3)[0] == 11);
    CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = kept }));
    CHECK(!mapped_block(0, SYS_SPACE_VA, 1)[0]);
    CHECK(mapped_block(1, SYS_SPACE_VA, 3)[0] == 11);
    CHECK(!mail_step(1) && a->state == CELL_FREE);
    CHECK(!store_space_state(space)->dirty && store_space_state(space)->pins);
    trace_fault(0, SYS_EXTENT_VA, false, false);
    CHECK(!mapped_block(0, SYS_EXTENT_VA, 1)[0]);
}

/* Two writers hold real promises. Only the other writer's refund
 * should help a raw pull. Place it on either side of close and arm. */
static void admission_relief(unsigned gap) {
    struct cell*   r = bedrock_cell(0);
    struct cell*   w = bedrock_cell(1);
    struct ostore* s = store_test();
    bedrock_replicator_cell = r;
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP, .c = 2, .d = out(sizeof(struct sys_space_info)), .f = SYS_SPACE_VA
    };
    struct sys_slot prepare = {
        .op = SYS_OP_SPACE_PREPARE, .flags = SYS_REPORT_DISK_FULL, .a = map.f
    };
    struct sys_slot drop = { .op = SYS_OP_CAP_DROP };
    map.a = (uint64_t)space_paid(w, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    CHECK(mail_op(1, map) == (int64_t)map.f && !mail_op(1, prepare));
    drop.a = map.a;
    map.a = (uint64_t)space_paid(r, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    CHECK(mail_op(0, map) == (int64_t)map.f && !mail_op(0, prepare));
    struct sys_space_info info;
    memcpy(&info, cell_ram_at(r, map.d), sizeof info);
    struct sys_slot arm = {
        .op = SYS_OP_INSTANCE_INSPECT,
        .a = handle(r, SYS_OBJ_INSTANCE),
        .b = map.d,
        .c = sizeof info,
        .d = SYS_INSPECT_ADMISSION,
        .e = info.id[0],
        .f = info.id[1]
    };
    CHECK(mail_op(0, arm) == SYS_E_INVALID);
    (void)bedrock_flush();
    CHECK(s->largest == MODEL_PAGES);
    s->largest = s->pages; /* model a device with no room to grow */
    uint64_t hold = store_available();
    CHECK(ostore_reserve_work(s, NULL, 0, hold));
    prepare.a += SYS_BLOCK_SIZE;
    CHECK(mail_op(0, prepare) == SYS_E_DISK_FULL);
    uint32_t head = r->cq_head;
    if (gap == 0) {
        CHECK(!mail_op(1, drop));
        /* Another checked failure while the result is in flight
         * must not overwrite the earlier observation. */
        uint64_t more = store_available();
        CHECK(more && ostore_reserve_work(s, NULL, 0, more));
        hold += more;
        CHECK(mail_op(0, prepare) == SYS_E_DISK_FULL);
    }
    s->largest = MODEL_PAGES;
    CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = map.a }));
    if (gap == 1)
        CHECK(!mail_op(1, drop));
    CHECK(mail_op(0, arm) == (gap < 2));
    CHECK(mail_op(0, arm) == (gap < 2 ? SYS_E_INVALID : 0));
    CHECK(r->cq_head == head);
    if (gap == 3) {
        arm.e = arm.f = 0;
        CHECK(!mail_op(0, arm));
    }
    if (gap >= 2)
        CHECK(!mail_op(1, drop));
    CHECK(r->cq_head == head + (gap == 2));
    if (gap == 2)
        CHECK(mail_event(r, head)->kind == SYS_EVENT_SPACES);
    ostore_return_work(s, NULL, 0, hold);
    CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_EXIT }));
    bedrock_replicator_cell = NULL;
}

/* No dirty root to notify. A clean publication keeps its own WRITE
 * after both cells close their grants. Only thaw can wake this pull. */
static void publisher_relief(void) {
    struct cell*    r = bedrock_cell(0);
    struct cell*    w = bedrock_cell(1);
    uint32_t        x = fixture_space(), space = object_at(x)->space;
    uint32_t        rights = SYS_RIGHT_READ | SYS_RIGHT_WRITE;
    uint64_t        writer = (uint64_t)charged(w, give(w, x, rights));
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP,
        .a = (uint64_t)charged(r, give(r, x, rights)),
        .c = 1,
        .d = out(sizeof(struct sys_space_info)),
        .f = SYS_SPACE_VA
    };
    bedrock_replicator_cell = r;
    r->spaces = SPACES_ARMED;
    CHECK(mail_op(0, map) == SYS_E_BUSY);
    CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = map.a }));
    struct sys_slot op = { .op = SYS_OP_COMMIT, .a = put(w, &writer, sizeof writer), .b = 1 };
    CHECK(!space_commit_decide(w, &op));
    cell_cap_close(w, cap_lookup(&w->caps, writer, SYS_OBJ_SPACE));
    mailbox_discard();
    CHECK(object_at(x)->freeze && object_at(x)->holds == 1 && r->spaces == SPACES_ARMED);
    uint32_t head = r->cq_head;
    CHECK(space_publish() >= 0 && object_find_space(space) < 0);
    CHECK(r->cq_head == head + 1 && mail_event(r, head)->kind == SYS_EVENT_SPACES);

    /* Leave before inspecting zero. The next raw cell must not inherit
     * the old interest, even when the same Space is opened again. */
    CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_EXIT }));
    bedrock_replicator_cell = w;
    w->spaces = SPACES_ARMED;
    uint32_t reopened = made(object_create_space(space));
    uint64_t h = (uint64_t)charged(w, give(w, reopened, rights));
    CHECK(!mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = h }));
    CHECK(w->spaces == SPACES_ARMED);
    bedrock_replicator_cell = NULL;
}

/* The last ordinary writer closes while the replicator is preparing
 * unmapped edits. Closing must not invalidate the edit cursor. A refusal
 * still has to abandon those edits once the freeze is gone. */
static void watch_close(void) {
    struct cell* r = bedrock_cell(1);
    uint32_t     x = fixture_space(), space = object_at(x)->space;
    uint64_t     writer = map_alias(0, x, SYS_SPACE_VA, false);
    trace_fault(0, SYS_SPACE_VA, true, false);
    trace_fault(0, SYS_SPACE_VA + SYS_BLOCK_SIZE, true, false);
    uint64_t watch = (uint64_t)charged(r, give(r, x, SYS_RIGHT_READ | SYS_RIGHT_WRITE));
    bedrock_replicator_cell = r;
    pause_commit(
        (struct sys_slot){ .op = SYS_OP_COMMIT, .a = put(r, &watch, sizeof watch), .b = 1 });
    CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = writer }));
    CHECK(store_space_state(space)->dirty == 2 && store_edit(space, 0)->work.rec);
    CHECK(!bedrock_cell_stop(1));
    CHECK(finish_commit() == SYS_E_INVALID);
    CHECK(
        !object_at(x)->freeze && !store_space_state(space)->edits
        && !store_space_state(space)->units);
    bedrock_replicator_cell = NULL;
}

/* Force the two sides of the decision separately. The image holds the
 * lock across both. Here even the writer's slot can be gone at the switch. */
static void publication_exit(bool after) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    CHECK(!mail_op(1, (struct sys_slot){ .op = SYS_OP_EXIT }));
    int64_t child = mail_op(0, (struct sys_slot){ .op = SYS_OP_CELL_FORK, .a = 1 });
    CHECK(child > 0 && b->state == CELL_RUNNABLE);
    struct sys_slot write = dirty_block(1);
    uint64_t        h;
    memcpy(&h, cell_ram_at(b, write.a), sizeof h);
    uint32_t object = cap_lookup(&b->caps, h, SYS_OBJ_SPACE)->object;
    uint32_t space = object_at(object)->space;
    uint32_t rights = SYS_RIGHT_READ | SYS_RIGHT_WRITE;
    CHECK(mail_op(1, write) > 0);
    struct sys_slot snapshot = {
        .op = SYS_OP_SPACE_MAP,
        .a = (uint64_t)charged(b, give(b, object, SYS_RIGHT_SNAPSHOT)),
        .c = 1,
        .d = out(sizeof(struct sys_space_info)),
        .e = SYS_SPACE_MAP_SNAPSHOT,
        .f = SYS_EXTENT_VA
    };
    CHECK(mail_op(1, snapshot) == (int64_t)snapshot.f && store_space_state(space)->pins);
    trace_fault(1, SYS_SPACE_VA, true, false);
    ((uint8_t*)mapped_block(1, SYS_SPACE_VA, 3))[0] = 33;
    uint64_t id[2];
    if (after) {
        store_random_id(id);
        uint32_t old = made(store_space_create(id, 1, SYS_SPACE_DELETABLE, space));
        uint64_t retire = (uint64_t)charged(b, give(b, made(object_create_space(old)), rights));
        write.c = put(b, &retire, sizeof retire);
        write.d = 1;
        write.flags = SYS_COMMIT_UNHELD;
    }
    uint64_t gen = store_flush_target(), free = store_available();
    uint64_t alias = 0;
    if (!after)
        alias = (uint64_t)charged(a, give(a, object, rights));
    m.stop_on_write = !after;
    int64_t r = space_commit_decide(b, &write);
    CHECK(!m.stop_on_write && store_flush_target() == gen);
    CHECK(mapped_block(1, SYS_SPACE_VA, after ? 1 : 3)[0] == 33);
    if (after)
        CHECK(!r && !bedrock_cell_stop(1));
    else
        CHECK(r < 0 && b->stopping && free == store_available());
    uint64_t incarnation = b->incarnation;
    m.thread = 1;
    CHECK(!cell_step(b) && b->state == CELL_FREE && b->exit_code == SYS_EXIT_STOPPED);
    m.thread = NO_THREAD;
    CHECK(!m.ngrants[1] && !store_space_state(space)->pins && object_at(object)->writers == 1);
    const struct sys_event* ended = mail_event(a, a->cq_head - 1);
    CHECK(ended->kind == SYS_EVENT_ENDED && ended->endpoint == (uint64_t)child);
    CHECK(free_slot(true, BEDROCK_CELL_RAM, SHARE_BLOCKS * SYS_BLOCK_SIZE) == 1);
    CHECK(boot_cell(1) == b && b->incarnation != incarnation);
    cell_wake(b);
    if (after) {
        int64_t holder;
        CHECK(space_has_writer(object, a, NULL, &holder) && holder == -1);
        CHECK(store_space_find(id) >= 0);
        CHECK(space_publish() > 0 && object_find_space(space) < 0 && store_space_find(id) < 0);
        CHECK(!b->tx_unflushed && !b->cq_head);
        alias = (uint64_t)charged(a, give(a, made(object_create_space(space)), rights));
    } else {
        CHECK(store_space_state(space)->dirty == 1 && store_flush_target() == gen);
        write.a = put(a, &alias, sizeof alias);
        CHECK(mail_op(0, write) > 0);
    }
    struct sys_slot take = { .op = SYS_OP_CELL_TAKE, .a = (uint64_t)child };
    CHECK(mail_op(0, take) == SYS_EXIT_STOPPED - SYS_EXIT_FAULTED);
    CHECK(mail_op(0, take) == SYS_E_CLOSED);
    CHECK(!store_space_state(space)->dirty);
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP,
        .a = alias,
        .c = 1,
        .d = out(sizeof(struct sys_space_info)),
        .f = SYS_SPACE_VA
    };
    CHECK(mail_op(0, map) == (int64_t)map.f);
    trace_fault(0, map.f, true, false);
    CHECK(mapped_block(0, map.f, 3)[0] == 33);
    ((uint8_t*)mapped_block(0, map.f, 3))[0] = 22;
    write.a = put(a, &alias, sizeof alias);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_COMMIT, .a = write.a, .b = 1 }) > 0);
}

/* A changes the shared page, B changes the next one. Fail both copies
 * of a node after encoding A. Restore even a second writable alias and
 * leave the deletion handle with the caller. Retry with a new byte. */
static void publication_retry(void) {
    struct cell*    a = bedrock_cell(0);
    struct sys_slot op = dirty_block(0);
    uint64_t        handles[2], id[2];
    memcpy(handles, cell_ram_at(a, op.a), sizeof handles[0]);
    uint32_t object = cap_lookup(&a->caps, handles[0], SYS_OBJ_SPACE)->object;
    uint32_t space = object_at(object)->space;
    ((uint8_t*)mapped_block(0, SYS_SPACE_VA, 3))[SYS_PAGE_SIZE] = 12;
    CHECK(mail_op(0, op) > 0);
    store_random_id(id);
    uint32_t clone = made(store_space_fork(space, id));
    uint32_t rights = SYS_RIGHT_READ | SYS_RIGHT_WRITE;
    handles[1] = (uint64_t)charged(a, give(a, made(object_create_space(clone)), rights));
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP,
        .a = handles[1],
        .c = 1,
        .d = out(sizeof(struct sys_space_info)),
        .f = SYS_EXTENT_VA
    };
    CHECK(mail_op(0, map) == (int64_t)map.f);
    map.a = (uint64_t)charged(bedrock_cell(1), give(bedrock_cell(1), object, rights));
    CHECK(mail_op(1, map) == (int64_t)map.f);
    trace_fault(1, map.f, true, false);
    trace_fault(0, map.f, true, false);
    CHECK(!mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_PREPARE, .a = SYS_SPACE_VA }));
    ((uint8_t*)mapped_block(0, SYS_SPACE_VA, 3))[0] = 33;
    ((uint8_t*)mapped_block(0, map.f, 3))[SYS_PAGE_SIZE] = 44;
    store_random_id(id);
    uint32_t gone = made(store_space_create(id, 1, SYS_SPACE_DELETABLE, space));
    uint64_t retire = (uint64_t)charged(a, give(a, made(object_create_space(gone)), rights));
    op.a = put(a, handles, sizeof handles);
    op.b = 2;
    op.c = put(a, &retire, sizeof retire);
    op.d = 1;
    op.flags = SYS_COMMIT_UNHELD | SYS_COMMIT_SYNC;
    uint64_t           gen = store_flush_target(), free = store_available();
    struct ostore_pair pair = store_edit(space, 0)->pair;
    m.damage_after_write = true;
    CHECK(mail_op(0, op) == SYS_E_IO && m.corrupt_reads);
    m.corrupt_reads = false;
    CHECK(store_available() == free && store_flush_target() == gen);
    CHECK(!memcmp(&pair, &store_edit(space, 0)->pair, sizeof pair));
    CHECK(cap_lookup(&a->caps, retire, SYS_OBJ_SPACE) && store_space_find(id) == gone);
    CHECK(mapped_block(0, SYS_SPACE_VA, 3) == mapped_block(1, map.f, 3));
    CHECK(mapped_block(0, map.f, 3)[SYS_PAGE_SIZE] == 44);
    ((uint8_t*)mapped_block(1, map.f, 3))[0] = 55;
    int64_t result = mail_op(0, op);
    CHECK(result > 0 && !cap_lookup(&a->caps, retire, SYS_OBJ_SPACE) && store_space_find(id) < 0);
    CHECK(mapped_block(1, map.f, 1)[0] == 55 && mapped_block(0, map.f, 1)[0] == 11);
    for (uint32_t i = 0; i < 2; i++) {
        uint64_t blocks, generation, flags;
        store_space_info(i ? clone : space, id, &blocks, &generation, &flags);
        CHECK(generation == (uint64_t)result);
    }
}
#endif

static uint64_t committed(struct cell* c, uint32_t pos) {
    const struct sys_event* e = mail_event(c, pos);
    uint64_t                generation;
    CHECK(e->kind == SYS_EVENT_COMMITTED && e->size == sizeof generation);
    memcpy(&generation, e->payload, sizeof generation);
    return generation;
}

/* B commits once on either side of a flush begin. A's send wakes it,
 * but A's SYNC before WAIT must give up the hand-off and let B finish
 * its drain on its own thread. If B waits too, it has to finish both
 * flushes before A even sleeps. A still gets its original target. */
static void flush_trace(void) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    CHECK(
        mail_op(
            1, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = handle(b, SYS_OBJ_CHANNEL), .b = 1 })
        == 1);
    struct sys_slot first = dirty_block(0), second = dirty_block(1);
    int64_t         prior = mail_op(1, second);
    CHECK(prior > 0 && b->tx_unflushed == CELL_TX_NEXT);
    trace_fault(1, SYS_SPACE_VA, true, false);
    ((uint8_t*)mapped_block(1, SYS_SPACE_VA, 3))[0] = 22;
    second.flags = next() < 128 ? SYS_COMMIT_SYNC : 0;
    first.flags = SYS_COMMIT_SYNC;
    struct sys_slot wait = { .op = SYS_OP_WAIT };
    struct sys_slot resume[] = { wait, second };
    uint32_t        pos = b->ring_tail;
    mail_ring(1, 1, resume, 2);
    thread_step(1);
    CHECK(b->parked && !awake(1));
    struct sys_slot batch[] = {
        { .op = SYS_OP_MSG_SEND, .a = handle(a, SYS_OBJ_CHANNEL) }, first, wait
    };
    uint32_t start = a->ring_tail;
    m.scheduled = 1 + b->index;
    host_unlocked = on_unlock;
    mail_ring(0, 0, batch, 3);
    host_unlocked = NULL;
    CHECK(!m.scheduled && m.task[1] == 1 + b->index && !a->lent && !b->borrower && a->parked);
    CHECK(b->ring_tail == b->ring->head && b->ring->slots[pos].result == 1);
    int64_t g = a->ring->slots[start + 1].result, later = b->ring->slots[pos + 1].result;
    CHECK(g > prior && later > g && store_flush_target() == (uint64_t)later);
    CHECK(mapped_block(0, SYS_SPACE_VA, 1)[0] == 11 && mapped_block(1, SYS_SPACE_VA, 1)[0] == 22);
    CHECK(!a->cq_head && b->cq_head == 2 && committed(b, 1) == (uint64_t)g);
    if (second.flags) {
        CHECK(m.flush_count == 2 && !b->tx_unflushed);
    } else {
        CHECK(m.flush_count == 1 && store_flushed() == (uint64_t)g);
        CHECK(b->tx_unflushed == CELL_TX_NEXT);
        CHECK(bedrock_flush_wait() == (uint64_t)later);
        CHECK(b->cq_head == 3 && committed(b, 2) == (uint64_t)later);
    }
    CHECK(!b->tx_unflushed && store_flushed() == (uint64_t)later);
    threads_check();
}

/* A lends to B. While B runs, C either makes A's commit durable or
 * gives B the Display. Both kick A's thread out of B's task. Only
 * the flush wakes A. B has yet to ring in either case. */
static void handoff_recall(void) {
    if (bedrock_display_holder)
        return; /* the holder cannot lend */
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    CHECK(
        mail_op(
            1, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = handle(b, SYS_OBJ_CHANNEL), .b = 1 })
        == 1);
    struct cell* c = boot_cell(2);
    cell_wake(c);
    bool            display = next() & 32;
    struct sys_slot op;
    if (display) {
        uint32_t tx, rx;
        CHECK(object_create_channel(1, CHANNEL_BOTH, c->index, &c->share, &tx, &rx));
        uint64_t input = give(b, rx, SYS_RIGHT_RECV);
        uint64_t h = (uint64_t)give(
            c,
            made(object_create_display()),
            SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_TRANSFER);
        struct sys_attachment cap = { h, SYS_RIGHT_SAME, SYS_CAP_LEND };
        op = (struct sys_slot){
            .op = SYS_OP_MSG_SEND,
            .a = (uint64_t)give(c, tx, SYS_RIGHT_SEND),
            .d = put(c, &cap, sizeof cap),
            .e = 1
        };
        CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = input, .b = 1 }) == 1);
    } else {
        struct sys_slot publish = dirty_block(0);
        CHECK(mail_op(0, publish) > 0);
        op = dirty_block(2);
        op.flags = SYS_COMMIT_SYNC;
    }
    thread_step(2);
    CHECK(m.task[2] == 1 + c->index);
    uint32_t pos = c->ring_tail;
    c->ring->slots[pos] = op;
    c->ring->head = pos + 1;
    struct sys_slot wait = { .op = SYS_OP_WAIT };
    struct sys_slot send[] = { { .op = SYS_OP_MSG_SEND, .a = handle(a, SYS_OBJ_CHANNEL) }, wait };
    mail_ring(1, 1, &wait, 1);
    thread_step(1);
    mail_ring(0, 0, send, 2);
    CHECK(a->lent == b && b->borrower == a && !awake(1));
    CHECK(!mail_step(0) && !b->parked);
    uint32_t tail = b->ring_tail;
    b->ring->slots[tail] = (struct sys_slot){ .op = SYS_OP_NOP, .result = -1 };
    b->ring->head = tail + 1; /* pushed, but the kick precedes the doorbell */
    m.scheduled = 1 + c->index;
    host_unlocked = on_unlock;
    CHECK(!mail_step(0));
    host_unlocked = NULL;
    CHECK(!m.scheduled && b->vm.kicked && !b->stopping && a->lent == b);
    CHECK(b->ring_tail == tail && b->ring->slots[tail].result == -1);
    CHECK(!mail_step(0) && !a->lent && !b->borrower && !b->vm.kicked && awake(1));
    CHECK(!mail_step(1) && b->ring_tail == tail + 1 && b->ring->slots[tail].result == 0);
    if (display) {
        CHECK(c->ring->slots[pos].result == 0 && bedrock_display_holder == b);
        CHECK(a->state == CELL_WAITING && a->parked && !a->cq_head);
    } else {
        CHECK(a->state == CELL_RUNNABLE && a->cq_head == 1 && committed(a, 0) == store_flushed());
        CHECK(c->ring->slots[pos].result == (int64_t)store_flushed() && !a->tx_unflushed);
        CHECK(!mail_step(0) && !a->parked && a->ring_tail == a->ring->head);
    }
    threads_check();
}

/* Dirty the owner's blocks backwards around an edit to its child.
 * An unmap and a commit of the child leave both owner blocks pending.
 * Publish again in reverse object order, naming the owner twice. */
static void pending_trace(uint64_t owner, uint64_t child, uint64_t va, uint64_t off) {
    struct cell*    a = bedrock_cell(0);
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP,
        .a = owner,
        .c = 2,
        .d = out(sizeof(struct sys_space_info)),
        .f = SYS_EXTENT_VA
    };
    CHECK(mail_op(0, map) == (int64_t)map.f);
    const struct sys_space_info* info = (void*)cell_ram_at(a, map.d);
    CHECK(info->rights == (SYS_RIGHT_READ | SYS_RIGHT_WRITE));
    uint64_t high = map.f + SYS_BLOCK_SIZE;
    trace_fault(0, high + off, true, false);
    ((uint8_t*)mapped_block(0, high, 3))[off] = 41;
    trace_fault(0, va + off, true, false);
    ((uint8_t*)mapped_block(0, va, 3))[off] = 42;
    trace_fault(0, map.f + off, true, false);
    ((uint8_t*)mapped_block(0, map.f, 3))[off] = 43;
    /* Give back the huge shadow. The dirty bytes must still publish. */
    CHECK(space_reclaim(SYS_BLOCK_POOL_LEAST));
    CHECK(mapped_block(0, high, 3)[off] == 41);
    struct sys_slot unmap = { .op = SYS_OP_SPACE_UNMAP, .a = owner };
    CHECK(mail_op(0, unmap) == 0 && !grant_at(0, high) && !grant_at(0, map.f));
    uint64_t        handles[] = { child, owner, owner };
    struct sys_slot commit = {
        .op = SYS_OP_COMMIT, .a = put(a, handles, sizeof handles), .b = 1, .flags = SYS_COMMIT_SYNC
    };
    CHECK(mail_op(0, commit) > 0 && mapped_block(0, va, 1)[off] == 42);
    map.e = SYS_SPACE_MAP_SNAPSHOT;
    CHECK(mail_op(0, map) == (int64_t)map.f);
    CHECK(info->rights == SYS_RIGHT_READ);
    trace_fault(0, high, false, false);
    trace_fault(0, map.f, false, false);
    CHECK(!mapped_block(0, high, 1)[off] && !mapped_block(0, map.f, 1)[off]);
    CHECK(mail_op(0, unmap) == 0);
    struct sys_block_range range = { (uint32_t)((va - SYS_SPACE_VA) / SYS_BLOCK_SIZE), 1 };
    CHECK(
        mail_op(
            0,
            (struct sys_slot){
                .op = SYS_OP_SPACE_DISCARD, .a = child, .b = put(a, &range, sizeof range), .c = 1 })
        == 0);
    commit.b = 3;
    CHECK(mail_op(0, commit) > 0);
    CHECK(mail_op(0, map) == (int64_t)map.f);
    trace_fault(0, high, false, false);
    trace_fault(0, map.f, false, false);
    CHECK(mapped_block(0, high, 1)[off] == 41 && mapped_block(0, map.f, 1)[off] == 43);
    /* Dropping the snapshot frame must preserve the saved leaf. */
    CHECK(space_reclaim(SYS_BLOCK_POOL_LEAST) && !grant_at(0, high));
    trace_fault(0, high + off, false, false);
    CHECK(mapped_block(0, high, 1)[off] == 41);
    trace_fault(0, va + off, false, false);
    CHECK(!mapped_block(0, va, 1)[off]);
}

/* Allow one frame of each kind. B is stopped
 * with an outstanding READ grant as A spills both WRITE aliases. */
static void spill_trace(
    struct sys_slot map, uint64_t owner, uint64_t alias, uint32_t block, uint64_t off) {
    struct cell*    a = bedrock_cell(0);
    struct cell*    b = bedrock_cell(1);
    uint64_t        va = map.f + block * SYS_BLOCK_SIZE;
    uint64_t        pin = SYS_EXTENT_VA + block * SYS_BLOCK_SIZE;
    uint64_t        other = map.f + (1 - block) * SYS_BLOCK_SIZE;
    struct sys_slot second = map;
    second.a = alias;
    second.b = block;
    second.c = 1;
    second.f = map.f + 4 * SYS_BLOCK_SIZE;
    CHECK(mail_op(0, second) == (int64_t)second.f);
    trace_fault(0, second.f, true, false);
    CHECK(mapped_block(0, second.f, 3) == mapped_block(1, va, 1));
    struct sys_slot pressure = second;
    pressure.a = owner;
    pressure.f += SYS_BLOCK_SIZE;
    CHECK(mail_op(0, pressure) == (int64_t)pressure.f);
    trace_fault(0, other, false, false); /* keep the opposite kind */
    struct sys_slot load = { .op = SYS_OP_SPACE_PREPARE, .a = pressure.f, .b = SYS_RIGHT_READ };
    uint64_t        gen = store_flush_target(), free = store_available();
    uint32_t        head = b->cq_head, events = a->cq_head;
    space_test_limit = 1;
    while_reader_busy(load, true);
    CHECK(!grant_at(0, va) && !grant_at(0, second.f) && !grant_at(1, va));
    CHECK(!grant_at(1, pin));
    CHECK(store_flush_target() == gen && store_available() == free);
    struct sys_slot prepare = { .op = SYS_OP_SPACE_PREPARE, .a = second.f };
    CHECK(mail_op(0, prepare) == SYS_E_FULL); /* pressure's grant is kept */
    CHECK(!grant_at(0, second.f) && !grant_at(1, pin));
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_UNMAP, .a = owner }) == 0);
    trace_fault(1, va, false, false);
    CHECK(mapped_block(1, va, 1)[off] == 22);
    CHECK(mail_op(0, prepare) == 0);
    CHECK(mapped_block(0, second.f, 3) == mapped_block(1, va, 1));
    ((uint8_t*)mapped_block(0, second.f, 3))[off] = 23;
    CHECK(mapped_block(1, va, 1)[off] == 23);

    /* Snapshot after reload. The earlier pin is still on revision 11. */
    struct sys_slot late = second;
    late.a = (uint64_t)mail_op(
        0, (struct sys_slot){ .op = SYS_OP_CAP_CLONE, .a = map.a, .b = SYS_RIGHT_SNAPSHOT });
    late.e = SYS_SPACE_MAP_SNAPSHOT;
    late.f += 2 * SYS_BLOCK_SIZE;
    CHECK(mail_op(0, late) == (int64_t)late.f && !grant_at(0, late.f));
    CHECK(mail_op(0, pressure) == (int64_t)pressure.f);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_UNMAP, .a = map.a }) == 0);
    CHECK(mail_op(0, map) == (int64_t)map.f);
    trace_fault(0, other, false, false);
    m.corrupt_reads = true;
    CHECK(mail_op(0, load) == SYS_E_IO);
    m.corrupt_reads = false;
    CHECK(!grant_at(0, second.f) && !grant_at(1, va));
    CHECK(store_flush_target() == gen && store_available() == free);
    trace_fault(1, va, false, false);
    CHECK(mapped_block(1, va, 1)[off] == 23);
    CHECK(mail_op(0, load) == 0 && !grant_at(0, second.f) && !grant_at(1, va));
    CHECK(store_flush_target() == gen && a->cq_head == events && b->cq_head == head);
    CHECK(!grant_at(1, pin) && !grant_at(0, late.f));
    space_test_limit = 0;
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = late.a }) == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = alias }) == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_UNMAP, .a = owner }) == 0);
}

/* The READ keeps the private leaf alive through the writer's exit and
 * slot reuse. Use the boot Channel and release it before reuse. */
static void spill_move(void) {
    struct cell*                a = bedrock_cell(0);
    struct cell*                b = bedrock_cell(1);
    const struct sys_boot_info* sender = (const void*)cell_ram_at(a, SYS_BOOT_INFO_IPA);
    const struct sys_boot_info* receiver = (const void*)cell_ram_at(b, SYS_BOOT_INFO_IPA);
    int64_t                     tx = (int64_t)sender->boot_cap, rx = (int64_t)receiver->boot_cap;
    int64_t         h = space_paid(a, SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DELEGATE);
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP,
        .a = (uint64_t)h,
        .c = 2,
        .d = out(sizeof(struct sys_space_info)),
        .f = SYS_SPACE_VA
    };
    struct sys_slot pressure = map;
    pressure.a = (uint64_t)space_paid(a, SYS_RIGHT_READ);
    pressure.f = SYS_EXTENT_VA;
    CHECK(mail_op(0, map) == (int64_t)map.f && mail_op(0, pressure) == (int64_t)pressure.f);
    uint32_t block = next() & 1;
    uint64_t va = map.f + block * SYS_BLOCK_SIZE;
    space_test_limit = 1;
    CHECK(
        mail_op(
            0,
            (struct sys_slot){
                .op = SYS_OP_SPACE_PREPARE,
                .a = va,
                .b = SYS_RIGHT_READ,
                .flags = SYS_REPORT_DISK_FULL })
        == SYS_E_INVALID);
    CHECK(!grant_at(0, va));
    trace_fault(0, va, true, false);
    ((uint8_t*)mapped_block(0, va, 3))[0] = 57;
    trace_fault(0, map.f + (1 - block) * SYS_BLOCK_SIZE, false, false);
    trace_fault(0, pressure.f + block * SYS_BLOCK_SIZE, false, false);
    CHECK(!grant_at(0, va));
    space_test_limit = 0;

    /* With only the replicator holding this Space, closing its watch
     * must preserve the writer's spilled block until the live close. */
    bedrock_replicator_cell = a;
    struct sys_slot watch = map;
    watch.a = (uint64_t)mail_op(
        0, (struct sys_slot){ .op = SYS_OP_CAP_CLONE, .a = map.a, .b = SYS_RIGHT_SNAPSHOT });
    watch.e = SYS_SPACE_MAP_SNAPSHOT;
    watch.f += 4 * SYS_BLOCK_SIZE;
    CHECK(mail_op(0, watch) == (int64_t)watch.f);
    trace_fault(0, watch.f + block * SYS_BLOCK_SIZE, false, false);
    CHECK(!mapped_block(0, watch.f + block * SYS_BLOCK_SIZE, 1)[0]);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = watch.a }) == 0);
    CHECK(!grant_at(0, va));
    bedrock_replicator_cell = NULL;

    /* Cross a level boundary with a private leaf. The new ancestor
     * needs a pair before growth, refunded with the original path. */
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_GROW, .a = map.a, .b = 511 }) == 513);
    CHECK(send_space(tx, h, SYS_CAP_MOVE) == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_EXIT }) == 0);
    CHECK(a->state == CELL_FREE);
    map.a = (uint64_t)take_space(rx);
    /* Drop the boot Channel that A paid for, leaving only B's READ. */
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)rx }) == 0);
    CHECK(free_slot(true, BEDROCK_CELL_RAM, SHARE_BLOCKS * SYS_BLOCK_SIZE) == 0);
    uint64_t incarnation = a->incarnation;
    CHECK(boot_cell(0) == a && a->incarnation != incarnation);
    cell_wake(a);
    CHECK(mail_op(1, map) == (int64_t)map.f);
    trace_fault(1, va, false, false);
    CHECK(mapped_block(1, va, 1)[0] == 57);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = map.a }) == 0);
    CHECK(!grant_at(1, va));
}

static void space_trace(void) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    uint64_t     owner = (uint64_t)give(
        a, fixture_space(), SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DELEGATE);
    uint64_t id_at = out(2 * sizeof(uint64_t));
    int64_t  h = mail_op(
        0, (struct sys_slot){ .op = SYS_OP_SPACE_CREATE, .a = 2, .c = id_at, .d = owner });
    CHECK(h > 0);
    uint64_t id[2];
    memcpy(id, cell_ram_at(a, id_at), sizeof id);
    uint32_t block = next() & 1; /* small and huge units */
    uint64_t va = SYS_SPACE_VA + block * SYS_BLOCK_SIZE;
    uint64_t pin = SYS_EXTENT_VA + block * SYS_BLOCK_SIZE;
    uint64_t off = (uint64_t)next() * SYS_PAGE_SIZE;
    off += next();
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP,
        .a = (uint64_t)h,
        .c = 2,
        .d = out(sizeof(struct sys_space_info)),
        .f = SYS_SPACE_VA
    };
    struct sys_slot commit = {
        .op = SYS_OP_COMMIT, .a = put(a, &h, sizeof h), .b = 1, .flags = SYS_COMMIT_SYNC
    };
    CHECK(
        mail_op(0, map) == (int64_t)map.f && !grant_at(0, map.f)
        && !grant_at(0, map.f + SYS_BLOCK_SIZE));
    CHECK(mail_op(0, map) == SYS_E_INVALID);
    trace_fault(0, va + off, false, false);
    CHECK(mapped_block(0, va, 1)[off] == 0);
    trace_fault(0, va + off, true, false);
    ((uint8_t*)mapped_block(0, va, 3))[off] = 11;

    /* A second open inherits WRITE from the owner. Commit closes both
     * grants. Dropping one handle must leave the other mapped. */
    int64_t again = mail_op(
        0, (struct sys_slot){ .op = SYS_OP_SPACE_OPEN, .a = owner, .b = id[0], .c = id[1] });
    CHECK(again > 0 && again != h);
    struct sys_slot alias = map;
    alias.a = (uint64_t)again;
    alias.f = SYS_EXTENT_VA;
    CHECK(mail_op(0, alias) == (int64_t)alias.f);
    trace_fault(0, pin + off, true, false);
    CHECK(mapped_block(0, pin, 3) == mapped_block(0, va, 3));
    int64_t first = mail_op(0, commit);
    CHECK(first > 0 && mapped_block(0, pin, 1) == mapped_block(0, va, 1));
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = alias.a }) == 0);
    CHECK(!grant_at(0, pin) && mapped_block(0, va, 1)[off] == 11);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_SPACE_UNMAP, .a = map.a }) == 0);
    CHECK(!grant_at(0, va));

    uint64_t        reader;
    struct sys_slot snap = pin_snapshot(map, (uint64_t)first, &reader);
    CHECK(!grant_at(1, pin));
    trace_fault(1, pin + off, true, true);
    if (block) {
        /* The live frame and its shadow are free. Reclaim the first
         * and refuse new backing. The other must serve this fault. */
        CHECK(space_reclaim(SYS_BLOCK_SIZE));
        host_refuse = 1;
    }
    trace_fault(1, pin + off, false, false);
    CHECK(!host_refuse);
    CHECK(mapped_block(1, pin, 1)[off] == 11);
    /* A second reader shares B's frame. Evict both grants with one
     * live load, even while B is stopped in a large revoke. */
    struct sys_slot peer = snap;
    peer.a = (uint64_t)mail_op(
        0, (struct sys_slot){ .op = SYS_OP_CAP_CLONE, .a = map.a, .b = SYS_RIGHT_SNAPSHOT });
    CHECK(mail_op(0, peer) == (int64_t)peer.f);
    CHECK(mapped_block(0, pin, 1) == mapped_block(1, pin, 1));
    CHECK(mail_op(0, map) == (int64_t)map.f);
    trace_fault(0, peer.f + (1 - block) * SYS_BLOCK_SIZE, false, false);
    space_test_limit = 1;
    while_reader_busy((struct sys_slot){ .op = SYS_OP_SPACE_PREPARE, .a = va }, true);
    CHECK(!grant_at(0, pin) && !grant_at(1, pin));
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = peer.a }) == 0);
    space_test_limit = 0;
    trace_fault(1, va + off, false, false);
    trace_fault(1, va + off, true, true);
    CHECK(mapped_block(0, va, 3) == mapped_block(1, va, 1));
    ((uint8_t*)mapped_block(0, va, 3))[off] = 22;
    CHECK(mapped_block(1, va, 1)[off] == 22 && !grant_at(1, pin));
    again = mail_op(
        0, (struct sys_slot){ .op = SYS_OP_SPACE_OPEN, .a = owner, .b = id[0], .c = id[1] });
    CHECK(again > 0);
    spill_trace(map, owner, (uint64_t)again, block, off);
    uint32_t head = b->cq_head;
    m.corrupt_reads = true;
    CHECK(mail_op(0, commit) == SYS_E_IO && b->cq_head == head);
    m.corrupt_reads = false;
    int64_t second = mail_op(0, commit);
    CHECK(second > first && b->cq_head == head + 1);
    const struct sys_event* event = mail_event(b, head);
    uint64_t                revision[2] = { snap.a, (uint64_t)second };
    CHECK(event->kind == SYS_EVENT_REVISION && event->size == sizeof revision);
    CHECK(!memcmp(event->payload, revision, sizeof revision));
    /* A damaged cold leaf fails checked preparation without losing
     * the binding. Repair and retry must still return the old byte. */
    m.corrupt_reads = true;
    CHECK(
        mail_op(1, (struct sys_slot){ .op = SYS_OP_SPACE_PREPARE, .a = pin, .b = SYS_RIGHT_READ })
        == SYS_E_IO);
    m.corrupt_reads = false;
    CHECK(!grant_at(1, pin));
    trace_fault(1, pin, false, false);
    CHECK(!grant_at(0, va) && mapped_block(1, pin, 1)[off] == 11);
    trace_fault(0, va, false, false);
    CHECK(mapped_block(0, va, 1)[off] == 23);
    trace_fault(1, va, false, false);
    CHECK(mapped_block(1, va, 1)[off] == 23);

    /* A discard revokes both live grants, including B's deferred one.
     * Closing the last live handle abandons both the working zeros
     * and the other block's uncommitted write under the same pin. */
    uint64_t other = SYS_SPACE_VA + (1 - block) * SYS_BLOCK_SIZE;
    trace_fault(0, other + off, true, false);
    ((uint8_t*)mapped_block(0, other, 3))[off] = 33;
    struct sys_block_range range = { block, 1 };
    while_reader_busy(
        (struct sys_slot){
            .op = SYS_OP_SPACE_DISCARD, .a = map.a, .b = put(a, &range, sizeof range), .c = 1 },
        true);
    CHECK(!grant_at(0, va) && !grant_at(1, va) && mapped_block(1, pin, 1)[off] == 11);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = reader }) == 0);
    trace_fault(0, va + off, false, false);
    CHECK(mapped_block(0, va, 1)[off] == 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = map.a }) == 0);
    CHECK(!grant_at(0, va) && mapped_block(1, pin, 1)[off] == 11);
    CHECK(!grant_at(0, other));
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_SPACE_UNMAP, .a = snap.a }) == 0);
    CHECK(mail_op(1, snap) == (int64_t)snap.f);
    trace_fault(1, pin, false, false);
    CHECK(mapped_block(1, pin, 1)[off] == 23);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_EXIT }) == 0);

    /* Reload after last close. Refusing a free unit forces eviction of
     * this clean block when a different cell touches its own Space. */
    int64_t reopened = mail_op(
        0, (struct sys_slot){ .op = SYS_OP_SPACE_OPEN, .a = owner, .b = id[0], .c = id[1] });
    CHECK(reopened > 0 && reopened != h);
    map.a = (uint64_t)reopened;
    CHECK(mail_op(0, map) == (int64_t)map.f);
    trace_fault(0, va + off, false, false);
    CHECK(mapped_block(0, va, 1)[off] == 23);
    CHECK(boot_cell(1) == b);
    cell_set_heap(b, give(b, fixture_space(), SYS_RIGHT_READ | SYS_RIGHT_WRITE));
    cell_wake(b);
    map.f = SYS_HEAP_VA;
    CHECK(mail_op(0, map) == SYS_E_INVALID); /* a regular Space cannot occupy the heap */
    map.a = b->heap_handle;
    CHECK(mail_op(1, map) == (int64_t)map.f);
    uint64_t heap = SYS_HEAP_VA + block * SYS_BLOCK_SIZE;
    (void)space_reclaim(SYS_BLOCK_POOL_LEAST); /* no spare backing */
    host_refuse = 1;
    trace_fault(1, heap + off, false, false);
    CHECK(!host_refuse && !grant_at(0, va) && mapped_block(1, heap, 1)[off] == 0);
    trace_fault(0, va + off, false, false);
    CHECK(mapped_block(0, va, 1)[off] == 23);
    trace_fault(0, other + off, false, false);
    CHECK(!mapped_block(0, other, 1)[off]);
    if (block) {
        /* Pressure must leave the busy reader and the heap's last
         * fill alone. Then reclaim the clean block and fault it back. */
        space_vm_busy(a, true);
        (void)space_reclaim(SYS_BLOCK_POOL_LEAST);
        CHECK(mapped_block(0, va, 1)[off] == 23);
        space_vm_busy(a, false);
        CHECK(space_reclaim(SYS_BLOCK_SIZE));
        CHECK(!grant_at(0, va) && grant_at(0, other) && grant_at(1, heap));
        trace_fault(0, va + off, false, false);
        CHECK(mapped_block(0, va, 1)[off] == 23);
    }
    pending_trace(owner, (uint64_t)reopened, va, off);
}

/* The two exceptions to ordinary narrowing, and a request whose
 * low word alone would be legal. Leave the children for teardown. */
static void clone_trace(void) {
    struct sys_slot clone = {
        .op = SYS_OP_CAP_CLONE,
        .a = handle(bedrock_cell(0), SYS_OBJ_CLIPBOARD),
        .b = SYS_RIGHT_WRITE
    };
    CHECK(mail_op(0, clone) > 0);
    clone.b |= UINT64_C(1) << 32;
    CHECK(mail_op(0, clone) == SYS_E_RIGHTS);

    clone.a = (uint64_t)space_paid(bedrock_cell(0), SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    clone.b = SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DUPLICATE;
    int64_t snapshot = mail_op(0, clone);
    CHECK(snapshot > 0);
    clone.a = (uint64_t)snapshot;
    clone.b = SYS_RIGHT_SNAPSHOT;
    CHECK(mail_op(0, clone) > 0);
    clone.b = SYS_RIGHT_READ;
    CHECK(mail_op(0, clone) == SYS_E_RIGHTS);
}

/* b, at its share and waiting on bh with a credit, takes what a sends
 * during the send's own offer, before the send has made a loan's lender
 * dormant or a narrowed move's hold (bedrock/mailbox.c, attachment_sent): the
 * refusal is released after them, so that the sole writer's object goes
 * as a drop would take it and the loan comes back. */
static void refused_in_the_send(int64_t ah, int64_t bh) {
    struct cell*   a = bedrock_cell(0);
    struct cell*   b = bedrock_cell(1);
    const uint32_t moving = SYS_RIGHT_READ | SYS_RIGHT_TRANSFER;
    int64_t        sole = space_paid(a, moving | SYS_RIGHT_WRITE);
    uint32_t       object = cap_lookup(&a->caps, (uint64_t)sole, SYS_OBJ_SPACE)->object;
    for (uint32_t k = 0; k < 2; k++) {
        b->ring->cq_tail = b->cq_head;
        CHECK(
            mail_op(1, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = (uint64_t)bh, .b = 1 })
            == 1); /* the credit, nothing queued */
        uint32_t heads = b->cq_head;
        int64_t  h = k == 0 ? sole : space_paid(a, moving);
        uint32_t loans = a->loans;
        a->ring->cq_tail = a->cq_head;
        CHECK(send_space(ah, h, k == 0 ? SYS_CAP_MOVE : SYS_CAP_LEND) == 0);
        audit();
        CHECK(b->cq_head == heads + 1); /* taken in the send */
        const struct sys_event* e = mail_event(b, b->cq_head - 1);
        CHECK(e->kind == SYS_EVENT_MESSAGE && e->caps[0] == (uint64_t)SYS_E_FULL);
        if (k == 0) {
            CHECK(m.objects[object].kind == 0); /* READ of its sole READ|WRITE: gone */
        } else {
            CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_NOP }) == 0);
            CHECK(a->loans == loans && cap_lookup(&a->caps, (uint64_t)h, SYS_OBJ_SPACE) != NULL);
            CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)h }) == 0);
        }
    }
}

/* Cell k's share filled, to where it has room for no object more: with
 * Memory objects by the block, then of SYS_MAP_ALIGN, then with Space
 * capabilities. Its table has the slots first, grown around capabilities
 * that cost its share nothing and are dropped again, so that no step of
 * it is asked of a share nearly full. */
static void share_fill(uint32_t k) {
    enum { FILL_MAX = 1024 };
    struct cell*   c = bedrock_cell(k);
    struct share*  share = cell_share(c);
    const uint64_t sizes[] = { SYS_BLOCK_SIZE, SYS_MAP_ALIGN };
    uint64_t       most =
        SHARE_BLOCKS + SYS_BLOCK_SIZE / SYS_MAP_ALIGN + SYS_MAP_ALIGN / objects_charge(1);
    int64_t slots[FILL_MAX];
    CHECK(most <= FILL_MAX);
    for (uint32_t n = 0; n < most; n++)
        slots[n] = give(c, fixture_space(), SYS_RIGHT_READ);
    for (uint32_t n = 0; n < most; n++)
        CHECK(mail_op(k, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)slots[n] }) == 0);
    CHECK(c->caps.free >= most);
    for (uint32_t i = 0; i < 2; i++) {
        struct sys_slot create = { .op = SYS_OP_MEM_CREATE, .a = sizes[i] };
        for (uint32_t n = 0; n < most && mail_op(k, create) > 0; n++) {}
    }
    for (uint32_t n = 0; n < most && share_room(share, 1); n++)
        (void)space_paid(c, SYS_RIGHT_READ);
    CHECK(!share_room(share, 1));
}

/* A Space capability's charge follows it (bedrock/cap.h, struct cap, charged):
 * the sender's share pays while it travels, and the taker's once taken; a
 * take into a share with no room is refused, SYS_E_FULL in its place,
 * and the capability released, so that neither share keeps its charge.
 * A cell at its share cannot clone a Space capability, nor send one that
 * pays nothing, but a moved one takes its own charge along. */
static void space_charge_follows(void) {
    struct cell* a = bedrock_cell(0);
    struct cell* b = bedrock_cell(1);
    for (uint32_t k = 0; k < 2; k++) { /* earlier runs' events read, and what they let in */
        a->ring->cq_tail = a->cq_head;
        b->ring->cq_tail = b->cq_head;
        CHECK(mail_op(k, (struct sys_slot){ .op = SYS_OP_NOP }) == 0);
    }
    uint32_t left, right;
    CHECK(object_create_channel(SYS_CHANNEL_DEPTH, CHANNEL_BOTH, 0, &a->share, &left, &right));
    int64_t        ah = give(a, left, SYS_RIGHT_SEND), bh = give(b, right, SYS_RIGHT_RECV);
    struct share*  as = cell_share(a);
    struct share*  bs = cell_share(b);
    uint32_t       a0 = as->objects, b0 = bs->objects;
    const uint32_t moving = SYS_RIGHT_READ | SYS_RIGHT_TRANSFER;

    int64_t         h = space_paid(a, moving);
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP,
        .a = (uint64_t)h,
        .c = 1,
        .d = out(sizeof(struct sys_space_info)),
        .e = SYS_SPACE_MAP_SNAPSHOT,
        .f = SYS_SPACE_VA
    };
    CHECK(mail_op(0, map) == (int64_t)map.f);
    trace_fault(0, map.f, false, false);
    CHECK(grant_at(0, map.f));
    CHECK(as->objects == a0 + 1 && send_space(ah, h, SYS_CAP_MOVE) == 0);
    CHECK(!grant_at(0, map.f));
    CHECK(as->objects == a0 + 1 && bs->objects == b0); /* in transit: a's */
    int64_t taken = take_space(bh);
    CHECK(taken > 0 && cap_lookup(&b->caps, (uint64_t)taken, SYS_OBJ_SPACE)->charged);
    CHECK(as->objects == a0 && bs->objects == b0 + 1);

    h = space_paid(a, moving);
    map.a = (uint64_t)h;
    CHECK(mail_op(0, map) == (int64_t)map.f);
    CHECK(
        send_space(ah, h, SYS_CAP_LEND) == 0 && as->objects == a0 + 2); /* its own, and the loan */
    taken = take_space(bh);
    CHECK(taken > 0 && as->objects == a0 + 1 && bs->objects == b0 + 2);
    CHECK(!grant_at(0, map.f) && mail_op(0, map) == SYS_E_INVALID);
    map.a = (uint64_t)taken;
    CHECK(mail_op(1, map) == (int64_t)map.f);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)taken }) == 0);
    CHECK(!grant_at(0, map.f) && !grant_at(1, map.f));
    CHECK(as->objects == a0 + 1 && bs->objects == b0 + 1); /* the loan back, a's own still a's */
    CHECK(cell_cap_reserve(b, 1) == 0); /* a root's move (bedrock/main.c, root_install) */
    int64_t moved = cell_cap_move(
        a, cap_lookup(&a->caps, (uint64_t)space_paid(a, SYS_RIGHT_READ), SYS_OBJ_SPACE), b);
    audit();
    CHECK(cap_lookup(&b->caps, (uint64_t)moved, SYS_OBJ_SPACE)->charged);
    CHECK(as->objects == a0 + 1 && bs->objects == b0 + 2);

    share_fill(1);
    const uint32_t b_full = bs->objects;
    uint32_t       object = cap_lookup(&a->caps, (uint64_t)h, SYS_OBJ_SPACE)->object;
    CHECK(send_space(ah, h, SYS_CAP_MOVE) == 0 && as->objects == a0 + 1);
    CHECK(take_space(bh) == SYS_E_FULL); /* refused: released, as a drop */
    CHECK(as->objects == a0 && bs->objects == b_full && m.objects[object].kind == 0);
    refused_in_the_send(ah, bh);
    CHECK(as->objects == a0 && bs->objects == b_full);

    h = space_paid(a, moving | SYS_RIGHT_DUPLICATE);
    int64_t clone = mail_op(
        0, (struct sys_slot){ .op = SYS_OP_CAP_CLONE, .a = (uint64_t)h, .b = SYS_RIGHT_READ });
    CHECK(clone > 0 && cap_lookup(&a->caps, (uint64_t)clone, SYS_OBJ_SPACE)->charged);
    CHECK(as->objects == a0 + 2);
    int64_t unpaid = give(a, fixture_space(), moving); /* Bedrock's, a start's */
    share_fill(0);
    const uint32_t a_full = as->objects;
    CHECK(
        mail_op(
            0, (struct sys_slot){ .op = SYS_OP_CAP_CLONE, .a = (uint64_t)h, .b = SYS_RIGHT_READ })
        == SYS_E_FULL);
    CHECK(send_space(ah, unpaid, SYS_CAP_MOVE) == SYS_E_FULL);
    CHECK(send_space(ah, h, SYS_CAP_LEND) == SYS_E_FULL);
    CHECK(send_space(ah, h, SYS_CAP_MOVE) == 0 && as->objects == a_full);
    CHECK(take_space(bh) == SYS_E_FULL && as->objects == a_full - 1);
    CHECK(send_space(ah, unpaid, SYS_CAP_MOVE) == 0 && as->objects == a_full);
    /* left in the queue: the cells' ends discard it, and a's share with it */
}

#ifndef RING_FUZZ
struct stdout_writer {
    struct cell* c;
    uint32_t     pos;
    int64_t      result;
};

/* The service thread owns the WRITE and, after the blocked sink resumes,
 * observes and completes the stop requested while it held no Bedrock lock. */
static void* stdout_writer_run(void* arg) {
    struct stdout_writer* writer = arg;
    struct cell*          c = writer->c;
    m.thread = c->index;
    m.mailbox = true;
    CHECK(!cell_step(c));
    CHECK(c->ring_tail == c->ring->head);
    m.mailbox = false;
    writer->result = c->ring->slots[writer->pos].result;
    CHECK(c->state == CELL_RUNNABLE && c->stopping == 1);
    CHECK(!cell_step(c));
    CHECK(c->state == CELL_FREE);
    m.thread = NO_THREAD;
    return NULL;
}

static void* stdout_second_writer(void* unused) {
    (void)unused;
    CHECK(write_record(BEDROCK_STDOUT, "ok\n", 3) == 0);
    return NULL;
}

/* Hold stdout in the production serializer while management stops take
 * bedrock_lock. An unrelated cell's request must progress during backpressure,
 * then both cells' own threads must finish them cleanly once output resumes. */
static void stdout_backpressure_stop(void) {
    struct cell* c = bedrock_cell(1);
    struct cell* other = bedrock_cell(0);
    uint8_t      output[SYS_WRITE_MAX];
    memset(output, 'x', sizeof output);
    output[sizeof output - 1] = '\n';
    uint32_t pos = c->ring_tail;
    c->ring->slots[pos] = (struct sys_slot){
        .op = SYS_OP_WRITE, .a = put(c, output, sizeof output), .b = sizeof output
    };
    c->ring->head = (pos + 1) % SYS_RING_SLOT_COUNT;

    CHECK(pthread_mutex_lock(&stdout_case.mutex) == 0);
    stdout_case.block = true;
    stdout_case.entered = false;
    stdout_case.resume = false;
    stdout_case.waiting = false;
    stdout_case.wakes = 0;
    stdout_case.bytes = 0;
    CHECK(pthread_mutex_unlock(&stdout_case.mutex) == 0);

    struct stdout_writer writer = { c, pos, 0 };
    pthread_t            thread;
    CHECK(pthread_create(&thread, NULL, stdout_writer_run, &writer) == 0);

    CHECK(pthread_mutex_lock(&stdout_case.mutex) == 0);
    while (!stdout_case.entered)
        CHECK(pthread_cond_wait(&stdout_case.changed, &stdout_case.mutex) == 0);
    CHECK(stdout_case.bytes == SYS_WRITE_MAX && !bedrock_locked());
    pthread_t other_writer;
    CHECK(pthread_create(&other_writer, NULL, stdout_second_writer, NULL) == 0);
    while (!stdout_case.waiting)
        CHECK(pthread_cond_wait(&stdout_case.changed, &stdout_case.mutex) == 0);
    bedrock_lock();
    CHECK(bedrock_cell_stop(other->index) == 0); /* unrelated management work progresses */
    CHECK(bedrock_cell_stop(c->index) == 0);
    CHECK(other->stopping == 1 && c->state == CELL_RUNNABLE && c->stopping == 1);
    m.thread = other->index;
    CHECK(!cell_step(other));
    CHECK(other->state == CELL_FREE && other->exit_code == SYS_EXIT_STOPPED && !other->stopping);
    m.thread = c->index;
    bedrock_unlock();
    stdout_case.resume = true;
    CHECK(pthread_cond_broadcast(&stdout_case.changed) == 0);
    CHECK(pthread_mutex_unlock(&stdout_case.mutex) == 0);

    CHECK(pthread_join(thread, NULL) == 0);
    CHECK(pthread_join(other_writer, NULL) == 0);
    CHECK(stdout_case.wakes > 0);
    CHECK(bedrock_locked());
    CHECK(writer.result == (int64_t)SYS_WRITE_MAX);
    CHECK(c->state == CELL_FREE && c->exit_code == SYS_EXIT_STOPPED && !c->stopping);
    CHECK(c->line_len == 0 && c->output_len == 0);
    m.thread = NO_THREAD;
    CHECK(other->state == CELL_FREE && other->exit_code == SYS_EXIT_STOPPED && !other->stopping);
}
#endif

#ifndef RING_FUZZ
/* A peer can stop a fully installed child during its first diagnostic.
 * It must never enter the task. The previous occupant left via EXIT. */
static void stop_on_start(const char* s) {
    if (strcmp(s, "exit ") == 0) {
        CHECK(!bedrock_locked() && m.thread == 1);
        bedrock_lock();
        CHECK(bedrock_cell_stop(1) == SYS_E_INVALID);
        bedrock_unlock();
    } else if (strcmp(s, ", spawned by cell ") == 0) {
        CHECK(!bedrock_locked() && m.thread == 1);
        host_printed = NULL;
        bedrock_lock();
        CHECK(!bedrock_cell_stop(1));
        bedrock_unlock();
    }
}

static void start_output(void) {
    host_printed = stop_on_start;
    CHECK(!mail_op(1, (struct sys_slot){ .op = SYS_OP_EXIT }));
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CELL_FORK, .a = 1 }) > 0);
    CHECK(host_printed && !mail_step(1) && !host_printed);
    struct cell* c = bedrock_cell(1);
    CHECK(c->state == CELL_FREE && c->exit_code == SYS_EXIT_STOPPED && c->exit_count == 0);
}

static void terminal_text(const char* s) {
    if (strcmp(s, "terminated: ") == 0 || strstr(s, "no room in its capability table") != NULL) {
        CHECK(final_output.step == (unsigned)final_output.init + 1);
        final_output.step++;
    }
}

/* Complete a previously registered init write only once its shutdown is
 * waiting. The writer can finish and wake the waiter without bedrock_lock. */
static void* finish_init_write(void* arg) {
    (void)arg;
    CHECK(pthread_mutex_lock(&stdout_case.mutex) == 0);
    while (!stdout_case.waiting)
        CHECK(pthread_cond_wait(&stdout_case.changed, &stdout_case.mutex) == 0);
    CHECK(pthread_mutex_unlock(&stdout_case.mutex) == 0);
    CHECK(write_record(BEDROCK_STDOUT, "prior\n", 6) == 0);
    init_stdout_end();
    return NULL;
}

static void final_output_order(bool init) {
    struct cell* c = bedrock_cell(1);
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_WRITE, .a = put(c, "tail", 4), .b = 4 }) == 4);
    final_output.active = true;
    final_output.init = init;
    final_output.step = 0;
    host_printed = terminal_text;
    if (init) {
        pthread_t writer;
        bedrock_init_cell = c;
        stdout_case.waiting = false;
        init_stdout_begin();
        CHECK(pthread_create(&writer, NULL, finish_init_write, NULL) == 0);
        if (setjmp(m.halted) == 0) {
            cell_dead(c, "test terminal delivery");
            CHECK(false);
        }
        CHECK(pthread_join(writer, NULL) == 0);
        CHECK(final_output.step == 4 && c->line_len == 0 && c->output_len == 0);
        bedrock_init_cell = NULL;
    } else {
        cell_receiver_full(c);
        CHECK(final_output.step == 0 && c->output_len == 4);
        m.thread = c->index;
        CHECK(!cell_step(c));
        m.thread = NO_THREAD;
        CHECK(final_output.step == 2 && c->state == CELL_FREE && c->exit_code == SYS_EXIT_STOPPED);
    }
    host_printed = NULL;
    final_output.active = false;
}
#endif

#ifndef RING_FUZZ
/* Stop the scanner after its task reports a fault but before Bedrock
 * grants the window. The owner must see the stop on return. */
static void stop_scanner(void) {
    if (m.fault.addr)
        return; /* the unlock to run the task */
    host_unlocked = NULL;
    bedrock_lock();
    CHECK(!bedrock_cell_stop(1));
    bedrock_unlock();
}

static void scan_stop(void) {
    struct sys_slot map = {
        .op = SYS_OP_SPACE_MAP,
        .a = (uint64_t)space_paid(bedrock_cell(1), SYS_RIGHT_READ),
        .c = 1,
        .d = out(sizeof(struct sys_space_info)),
        .f = SYS_SPACE_VA
    };
    CHECK(mail_op(1, map) == (int64_t)map.f);
    host_unlocked = stop_scanner;
    trace_fault(1, map.f, false, false);
    CHECK(!host_unlocked && !grant_at(1, map.f));
    CHECK(!mail_step(1) && bedrock_cell(1)->exit_code == SYS_EXIT_STOPPED);
}

/* Use the slot the first attempt picked while admission gives up
 * the lock. The retry has to find a different one. */
static void take_slot(void) {
    if (host_pressure)
        return; /* the unlock to run the cell */
    host_unlocked = NULL;
    bedrock_lock();
    cell_wake(boot_cell(2));
    bedrock_unlock();
}

static void memory_pressure(void) {
    host_pressure = true;
    int64_t h = mail_op(0, (struct sys_slot){ .op = SYS_OP_MEM_CREATE, .a = SYS_BLOCK_SIZE });
    CHECK(!host_pressure && h > 0);
    CHECK(mail_op(0, (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)h }) == 0);
    host_unlocked = take_slot;
    host_pressure = true;
    h = mail_op(0, (struct sys_slot){ .op = SYS_OP_CELL_FORK, .a = 1 });
    CHECK(!host_unlocked && !host_pressure && h > 0);
    const struct cap* k = cap_lookup(&bedrock_cell(0)->caps, (uint64_t)h, SYS_OBJ_CELL);
    CHECK(k && object_at(k->object)->cell == 3);
    audit();
}

/* Saturate both senders and leave all rendezvous readers stalled. An
 * independent buffered Channel must still work in both directions, even
 * if the machine would refuse the very next allocation. */
static void io_pressure(void) {
    enum { SLOW = SYS_SENDS_PENDING_MAX / SYS_CHANNEL_DEPTH };
    uint64_t h[2][SLOW + 1];
    uint32_t both = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
    for (uint32_t j = 0; j <= SLOW; j++) {
        uint32_t e[2];
        CHECK(object_create_channel(
            j == SLOW ? 8 : 0, CHANNEL_BOTH, 0, &bedrock_cell(0)->share, &e[0], &e[1]));
        for (uint32_t i = 0; i < 2; i++) {
            h[i][j] = give(bedrock_cell(i), e[i], both);
        }
    }
    host_refuse = 1;
    uint8_t data[SYS_MSG_MAX];
    for (uint32_t j = 0; j <= SLOW; j++) {
        for (uint32_t i = 0; i < 2; i++) {
            struct cell* c = bedrock_cell(i);
            memset(data, (int)(i + j), sizeof data);
            struct sys_slot send = {
                .op = SYS_OP_MSG_SEND,
                .a = h[i][j],
                .b = put(c, data, sizeof data),
                .c = sizeof data
            };
            for (uint32_t k = 0; k < (j == SLOW ? 8 : SYS_CHANNEL_DEPTH); k++) {
                int64_t result = mail_op(i, send);
                CHECK(j == SLOW ? result == 0 : result > 0);
            }
            CHECK(mail_op(i, send) == SYS_E_FULL);
            memset(cell_ram_at(c, send.b), 0xff, sizeof data);
        }
    }
    for (uint32_t i = 0; i < 2; i++) {
        struct cell* c = bedrock_cell(i);
        CHECK(c->pending == SYS_SENDS_PENDING_MAX);
        uint32_t first = c->cq_head;
        CHECK(mail_op(i, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = h[i][SLOW], .b = 8 }) == 0);
        memset(data, (int)(1 - i + SLOW), sizeof data);
        for (uint32_t k = 0; k < 8; k++) {
            const struct sys_event* e = mail_event(c, first + k);
            CHECK(e->size == sizeof data && !memcmp(e->payload, data, sizeof data));
        }
        c->ring->cq_tail = c->cq_head;
    }
    for (uint32_t i = 0; i < 2; i++)
        CHECK(mail_op(i, (struct sys_slot){ .op = SYS_OP_MSG_RECV, .a = h[i][0], .b = 1 }) == 0);
    for (uint32_t i = 0; i < 2; i++) {
        struct cell* c = bedrock_cell(i);
        CHECK(c->pending == SYS_SENDS_PENDING_MAX - 1);
        CHECK(mail_event(c, c->cq_head - 1 - i)->kind == SYS_EVENT_TAKEN);
        CHECK(mail_event(c, c->cq_head - 2 + i)->kind == SYS_EVENT_MESSAGE);
    }
    CHECK(host_refuse == 1);
}

#endif

static uint64_t run(const uint8_t* bytes, size_t size, uint32_t seed) {
    run_start(bytes, size, seed);
#ifndef RING_FUZZ
    stdout_backpressure_stop();
    world_end();
    run_start(bytes, size, seed);
    final_output_order(false);
    world_end();
    run_start(bytes, size, seed);
    final_output_order(true);
    world_end();
    run_start(bytes, size, seed);
    if (seed == 1) {
        start_output();
        world_end();
        run_start(bytes, size, seed);
        scan_stop();
        world_end();
        run_start(bytes, size, seed);
        memory_pressure();
        world_end();
        run_start(bytes, size, seed);
        io_pressure();
        world_end();
        run_start(bytes, size, seed);
        fragmented();
        world_end();
        for (unsigned cached = 0; cached < 2; cached++) {
            run_start(bytes, size, seed);
            fragmented_resume(cached);
            world_end();
        }
        run_start(bytes, size, seed);
        checked_growth();
        world_end();
        run_start(bytes, size, seed);
        family_full();
        world_end();
        run_start(bytes, size, seed);
        temporary_root();
        world_end();
        run_start(bytes, size, seed);
        deferred_unlink();
        world_end();
        run_start(bytes, size, seed);
        metadata_growth();
        world_end();
        run_start(bytes, size, seed);
        growth_after_freeze();
        world_end();
        run_start(bytes, size, seed);
        edit_room();
        world_end();
        run_start(bytes, size, seed);
        busy_huge_pool();
        world_end();
        run_start(bytes, size, seed);
        for (unsigned i = 0; i < 4; i++) {
            independent_commit(i & 1, i & 2);
            world_end();
            run_start(bytes, size, seed);
        }
        for (unsigned i = OVERLAP; i <= DISCARD; i++) {
            conflicting_commit((enum conflict_op)i);
            world_end();
            run_start(bytes, size, seed);
        }
        damaged_prefix(false);
        world_end();
        run_start(bytes, size, seed);
        damaged_prefix(true);
        world_end();
        run_start(bytes, size, seed);
        evicted_commit();
        world_end();
        run_start(bytes, size, seed);
        publisher_relief();
        world_end();
        for (unsigned gap = 0; gap < 4; gap++) {
            run_start(bytes, size, seed);
            admission_relief(gap);
            world_end();
        }
        run_start(bytes, size, seed);
        watch_close();
        world_end();
        run_start(bytes, size, seed);
        moved_commit();
        world_end();
        run_start(bytes, size, seed);
        publication_exit(false);
        world_end();
        run_start(bytes, size, seed);
        publication_exit(true);
        world_end();
        run_start(bytes, size, seed);
        publication_retry();
        world_end();
        run_start(bytes, size, seed);
        busy_dirty_pool();
        world_end();
        run_start(bytes, size, seed);
    }
#endif
    const int64_t codes[] = { 7, SYS_EXIT_FAULTED, SYS_EXIT_STOPPED, SYS_EXIT_FAULTED };
    completion_trace(codes[seed % 4], seed % 4 != 3, (seed & 4) != 0, (seed & 8) != 0);
    world_end();
    run_start(bytes, size, seed);
    flush_trace();
    world_end();
    run_start(bytes, size, seed);
    handoff_recall();
    world_end();
    run_start(bytes, size, seed);
    spill_move();
    world_end();
    run_start(bytes, size, seed);
    space_trace();
    clone_trace();
    world_end();
    run_start(bytes, size, seed);
    grant_trace();
    ram_trace();
    ram_reuse();
    stack_refusals();
    ram_refusals();
    world_end();
    run_start(bytes, size, seed);
    mailbox_trace();
    reply_after_completion();
    blob_table_bound();
    pull_if_sent();
    counted_alias();
    cancel_at_close();
    counted_port();
    poll_alias();
    poll_full_batch();
    room_waiters();
    space_charge_follows();
    /* A raw cell is refused past the fixed WRITE budget. The largest legal
     * request still completes through production write_record, whose seam
     * above asserts it drains with the Bedrock lock released. */
    struct cell* c = bedrock_cell(1);
    uint8_t      output[SYS_WRITE_MAX + 1];
    memset(output, 'x', sizeof output);
    uint64_t out = put(c, output, sizeof output);
    CHECK(
        mail_op(1, (struct sys_slot){ .op = SYS_OP_WRITE, .a = out, .b = SYS_WRITE_MAX })
        == (int64_t)SYS_WRITE_MAX);
    uint64_t written = c->log_past;
    CHECK(
        mail_op(1, (struct sys_slot){ .op = SYS_OP_WRITE, .a = out, .b = SYS_WRITE_MAX + 1 })
        == SYS_E_INVALID);
    CHECK(c->line_len == 0 && c->output_len == 0 && c->log_past == written);
    /* A task can disappear between doorbells with an unterminated line. */
    CHECK(mail_op(1, (struct sys_slot){ .op = SYS_OP_WRITE, .a = put(c, "tail", 4), .b = 4 }) == 4);
    uint64_t past = c->log_past;
    vm_reap(&c->vm);
    (void)mail_step(1);
    CHECK(c->exit_code == SYS_EXIT_FAULTED && c->log_past == past + 2);
    const struct sys_log_chunk* tail = &c->log[past % SYS_LOG_CHUNKS];
    CHECK(!tail->diagnostic && tail->size == 4 && memcmp(tail->text, "tail", 4) == 0);
    CHECK(c->log[(past + 1) % SYS_LOG_CHUNKS].diagnostic);
    world_end();
    run_start(bytes, size, seed);
    kept_logs_trace();
    world_end();
    run_start(bytes, size, seed);
    if (setjmp(m.halted) == 0) {
        host_unlocked = on_unlock;
        for (uint32_t steps = 0; steps < STEPS && m.at < m.size; steps++) {
            uint8_t  b = next();
            uint32_t i = b % CELLS, asleep = 0;
            while (asleep < CELLS && !awake(i)) { /* a thread asleep takes no step */
                i = (i + 1) % CELLS;
                asleep++;
            }
            uint32_t tail[CELLS];
            uint64_t incarnation[CELLS];
            for (uint32_t k = 0; k < CELLS; k++) {
                tail[k] = bedrock_cell(k)->ring_tail;
                incarnation[k] = live(bedrock_cell(k)) ? bedrock_cell(k)->incarnation : 0;
            }
            if (asleep == CELLS && time_passes()) {
                CHECK(any_awake()); /* the WAIT's deadline: its thread steps next */
            } else if (asleep == CELLS || b >> 2 == 61) {
                /* Try real completions first. Keep the external events
                 * for exercising waiters even on a clean store. */
                uint8_t event = next();
                if (asleep == CELLS) {
                    (void)bedrock_flush_wait();
                    for (uint32_t k = 0; k < CELLS; k++)
                        if (bedrock_cell(k)->state == CELL_WAITING && !bedrock_cell(k)->paused)
                            event = (uint8_t)(k << 2 | 2);
                }
                if (asleep != CELLS || !any_awake())
                    device_event(event);
                if (asleep == CELLS && !any_awake())
                    break;
            } else if (b >> 2 == 60) {
                /* One worker step. Any number of later cell steps may
                 * come between the snapshot and its publication. */
                if (m.flushing) {
                    bedrock_unlock();
                    bedrock_flush_sleep(m.flush_count);
                    bedrock_lock();
                } else if (store_flush_target() > store_flushed()) {
                    (void)bedrock_flush_request();
                }
            } else {
                host_refuse = b >> 2 == 63 ? 1 + next() % 8u : 0;
                m.writes = b >> 2 == 62 ? next() % 8u : 0;
                thread_step(i);
                if (m.halt)
                    break;
                host_refuse = 0;
                m.writes = 0;
            }
            for (uint32_t k = 0; k < CELLS; k++) {
                struct cell* served = bedrock_cell(k);
                hash_word(served->state);
                if (!live(served) || served->incarnation != incarnation[k])
                    continue;
                hash_word(served->cq_head);
                hash_word(served->ram_next);
                for (uint32_t pos = tail[k]; pos != served->ring_tail;
                     pos = pos + 1 == SYS_RING_SLOT_COUNT ? 0 : pos + 1)
                {
                    volatile struct sys_slot* slot = &served->ring->slots[pos];
                    int64_t                   result = slot->result;
                    /* A pending send's seq, counted from this run's first;
                     * a result the cell wrote over it stays as written. */
                    if (slot->op == SYS_OP_MSG_SEND && result > 0
                        && (uint64_t)result - m.seq_base < UINT32_MAX)
                        result -= (int64_t)m.seq_base;
                    hash_word((uint64_t)result);
                }
            }
            ring_check();
            threads_check();
            audit();
            if (m.runnable + m.waiting == 0) { /* every cell ended: a boot again */
                boot(true);
                audit();
            }
        }
    }
    host_unlocked = NULL;
    world_end();
    return m.hash;
}

#ifdef RING_FUZZ
int LLVMFuzzerTestOneInput(const uint8_t* data, size_t size);
int LLVMFuzzerTestOneInput(const uint8_t* data, size_t size) {
    host_quiet = true;
    run(data, size, 0);
    return 0;
}
#else
/* A seed's stream: xorshift32 from the seed, bits 7 to 14 of each state. */
static void stream(uint32_t seed, uint8_t* bytes, size_t size) {
    uint32_t x = seed;
    for (size_t i = 0; i < size; i++) {
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        bytes[i] = (uint8_t)(x >> 7);
    }
}

static void key_records(void) {
    struct sys_input touch = { .kind = SYS_INPUT_MOVE, .pointer_source = SYS_POINTER_TOUCH };
    CHECK(input_key_valid(&touch));
    touch.kind = SYS_INPUT_BUTTON;
    CHECK(input_key_valid(&touch));
    touch.kind = SYS_INPUT_WHEEL;
    CHECK(input_key_valid(&touch));
    touch.pointer_source = 2;
    CHECK(!input_key_valid(&touch));
    touch.pointer_source = SYS_POINTER_TOUCH;
    touch.text_size = 1;
    CHECK(!input_key_valid(&touch));
    struct sys_input k = {
        .kind = SYS_INPUT_KEY,
        .code = 18,
        .value = 1,
        .logical = 0xe9,
        .text_size = 2,
        .text = { 0xc3, 0xa9 }
    };
    struct input_keys mods = { 0 };
    CHECK(input_key_valid(&k));
    input_key_resolve(&k, &mods);
    CHECK(k.text_size == 2 && k.text[1] == 0xa9);
    k.text_size = 1;
    CHECK(!input_key_valid(&k));
    k.text_size = 2;
    k.text[0] = 0xc0;
    CHECK(!input_key_valid(&k));
    k.text_size = 3;
    memcpy(k.text, "\xed\xa0\x80", 3);
    CHECK(!input_key_valid(&k));
    k.text_size = 4;
    memcpy(k.text, "\xf4\x90\x80\x80", 4);
    CHECK(!input_key_valid(&k));
    memset(k.text, 'a', sizeof k.text);
    k.text_size = SYS_KEY_TEXT_MAX;
    CHECK(input_key_valid(&k));
    k.text_size++;
    CHECK(!input_key_valid(&k));
    k.text_size = 0;
    k.logical = 0;
    input_key_resolve(&k, &mods);
    CHECK(k.logical == 'e' && k.text_size == 1 && k.text[0] == 'e');
    k = (struct sys_input){ .kind = SYS_INPUT_KEY, .code = 42, .value = 1 };
    input_key_resolve(&k, &mods);
    k = (struct sys_input){ .kind = SYS_INPUT_KEY, .code = 12, .value = 1 };
    input_key_resolve(&k, &mods);
    CHECK(k.logical == '_' && k.text_size == 1 && k.text[0] == '_');
    k.value = 0;
    CHECK(!input_key_valid(&k));
    /* Two remapped positions hold left Control. A raw key after one goes up
     * still sees the chord; after the other goes up, it types. */
    mods = (struct input_keys){ 0 };
    for (uint32_t code = 57; code <= 58; code++) {
        k = (struct sys_input){
            .kind = SYS_INPUT_KEY, .code = code, .value = 1, .logical = SYS_KEY_NAMED + 29
        };
        input_key_resolve(&k, &mods);
        k.value = 2;
        input_key_resolve(&k, &mods);
    }
    for (uint32_t code = 57; code <= 58; code++) {
        k = (struct sys_input){ .kind = SYS_INPUT_KEY, .code = code, .value = 0 };
        input_key_resolve(&k, &mods);
        CHECK(k.logical == SYS_KEY_NAMED + 29);
        k = (struct sys_input){ .kind = SYS_INPUT_KEY, .code = 18, .value = 1 };
        input_key_resolve(&k, &mods);
        CHECK(k.logical == 'e' && k.text_size == code - 57);
    }
    /* Physical Control acting as Caps Lock cannot suppress a raw letter. */
    k = (struct sys_input){
        .kind = SYS_INPUT_KEY, .code = 29, .value = 1, .logical = SYS_KEY_NAMED + 58
    };
    input_key_resolve(&k, &mods);
    k = (struct sys_input){ .kind = SYS_INPUT_KEY, .code = 18, .value = 1 };
    input_key_resolve(&k, &mods);
    CHECK(k.text_size == 1 && k.text[0] == 'e');
}

static int replay(const char* path) {
    static uint8_t bytes[1 << 20];
    FILE*          f = fopen(path, "rb");
    if (!f) {
        perror(path);
        return 1;
    }
    size_t size = fread(bytes, 1, sizeof bytes, f);
    bool   complete = fgetc(f) == EOF && !ferror(f);
    if (fclose(f) != 0 || !complete) {
        fprintf(stderr, "ringtest: cannot read %s in full (limit %zu bytes)\n", path, sizeof bytes);
        return 1;
    }
    uint64_t answer = run(bytes, size, 0);
    if (!trace_clones)
        printf("ringtest: %s: %016" PRIx64 "\n", path, answer);
    return fflush(stdout) != 0;
}

int main(int argc, char** argv) {
    static uint8_t seeded[STREAM];
    if (argc == 3 && strcmp(argv[1], "seeds") == 0) { /* the streams as a fuzzer's first corpus */
        for (uint32_t seed = 1; seed <= SEEDS; seed++) {
            char path[1024];
            snprintf(path, sizeof path, "%s/seed-%u", argv[2], seed);
            FILE* f = fopen(path, "wb");
            stream(seed, seeded, sizeof seeded);
            if (f == NULL || fwrite(seeded, 1, sizeof seeded, f) != sizeof seeded || fclose(f) != 0)
            {
                perror(path);
                return 1;
            }
        }
        return 0;
    }
    if (argc >= 2 && strcmp(argv[1], "--clones") == 0) {
        trace_clones = host_quiet = true;
        if (argc == 2) {
            for (uint32_t seed = 1; seed <= SEEDS; seed++) {
                stream(seed, seeded, sizeof seeded);
                run(seeded, sizeof seeded, seed);
            }
            return fflush(stdout) != 0;
        }
        argc--;
        argv++;
    }
    if (argc == 2)
        return replay(argv[1]);
    if (argc != 1) {
        fprintf(stderr, "usage: ringtest [--clones] [file] | ringtest seeds <dir>\n");
        return 1;
    }
    key_records();
    struct sys_input mark = {
        .kind = SYS_INPUT_COMPOSITION,
        .code = SYS_INPUT_MARK,
        .before = 1,
        .text_size = 4,
        .end = 4,
        .mark = { 0xf0, 0x9f, 0x98, 0x80 }
    };
    CHECK(input_mark_valid(&mark));
    mark.start = 1;
    CHECK(!input_mark_valid(&mark));
    mark.start = 0;
    mark.end = 3;
    CHECK(!input_mark_valid(&mark));
    memset(mark.mark, 'a', sizeof mark.mark);
    mark.end = mark.text_size = SYS_MARK_TEXT_MAX;
    CHECK(input_mark_valid(&mark));
    mark.text_size++;
    CHECK(!input_mark_valid(&mark));
    mark = (struct sys_input){ .kind = SYS_INPUT_COMPOSITION, .code = SYS_INPUT_CANCEL };
    CHECK(input_mark_valid(&mark));
    mark.before = 1;
    CHECK(!input_mark_valid(&mark));
    host_quiet = true;
    uint64_t all = UINT64_C(14695981039346656037);
    uint32_t peers = 0, high = 0;
    for (uint32_t seed = 1; seed <= SEEDS; seed++) {
        stream(seed, seeded, sizeof seeded);
        uint64_t answer = run(seeded, sizeof seeded, seed);
        peers += m.mixed_peers;
        high += m.mixed_ram;
        /* The world a run leaves is the one it found: the same again. */
        CHECK(run(seeded, sizeof seeded, seed) == answer);
        all = (all ^ answer) * UINT64_C(1099511628211);
    }
    CHECK(ram_high_water == SYS_RAM_UNITS);
    CHECK(peers != 0 && high != 0); /* the fixed seeds must exercise the byte-driven path too */
    /* wait_deadline_handoff lent, in every pass: where boot gave slot 0 no
     * Display, its first byte's bit 2 clear (here seeds 1 to 15 and 32) */
    CHECK(
        lends[0] != 0 && lends[1] != 0 && lends[2] != 0 && lends[3] != 0 && lends[4] != 0
        && lends[5] != 0 && lends[6] != 0);
    printf("ringtest: %d seeds of %d bytes: %016" PRIx64 "\n", SEEDS, STREAM, all);
    return 0;
}
#endif
