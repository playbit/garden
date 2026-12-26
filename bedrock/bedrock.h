/* bedrock/bedrock.h: what bedrock/main.c provides to the rest of Bedrock. */
#ifndef BEDROCK_BEDROCK_H
#define BEDROCK_BEDROCK_H

#include <stdint.h>

#include "bedrock/cell.h"
#include "bedrock/print.h"
#include "bedrock/space.h" /* struct window: a slot holds its windows */

/* Every way out. As init the machine powers off; otherwise the process exits
 * with code. The result of a run is what was printed. Unless code is
 * BEDROCK_EXIT_BEDROCK_ERROR, everything the store was given is on the drive first
 * (store_flush), a flush the flush thread is writing waited for: under
 * the lock, then. */
_Noreturn void bedrock_exit(int64_t code);
/* A problem in Bedrock itself or in the host: the message, then bedrock_exit(2). */
_Noreturn void bedrock_die(const char* msg);
/* The host's CLOCK_MONOTONIC in nanoseconds. With sim= the virtual clock
 * (bedrock/sim.h), so that a wait for a device of the host's own reads
 * bedrock_host_ns. */
uint64_t bedrock_now_ns(void);
uint64_t bedrock_host_ns(void);
/* The wall clock, nanoseconds since 1970-01-01 UTC: the kernel's
 * CLOCK_REALTIME, which the kernel's RTC driver sets on hardware and
 * bedrock/time.c from the host in a VM (docs/time.md). */
uint64_t bedrock_wall_ns(void);
/* When the cells started running: the wall clock in every cell's summary. */
extern uint64_t bedrock_start_ns;
/* Every cell's slot, and how many are in use: slots 0 to bedrock_cell_count - 1
 * hold a cell, held one or are kept free for one (the places under init,
 * bedrock/main.c), and the rest were never used. The table is a directory of
 * chunks: a chunk is BEDROCK_CHUNK_SLOTS slots, each its entry and what the
 * entry points at, its space windows and its thread's stack, in one
 * mapping from the host that bedrock/main.c makes at the first start into the
 * chunk (chunk_make) and that is never moved and never unmapped, since the
 * lists through struct cell point into it and a slot's thread runs on its
 * stack for the run. The Bedrock lock protects cell state. Each service
 * thread owns its slot's diagnostic buffer and can use it outside the
 * lock. A chunk of 64 slots reserves about 12 MiB of address space. The
 * host backs pages as they are touched. A directory of 2,048 pointers
 * covers every slot index. */
#define BEDROCK_CHUNK_SLOTS 64
#define BEDROCK_CHUNKS_MAX  (SYS_CELL_INDEX_LIMIT / BEDROCK_CHUNK_SLOTS)
_Static_assert(
    SYS_CELL_INDEX_LIMIT % BEDROCK_CHUNK_SLOTS == 0,
    "the directory's chunks are every index there is");
struct bedrock_slot {
    struct cell       cell;
    struct print_line diagnostic; /* the slot thread's, including when lent */
    struct window     windows[SYS_SPACE_WINDOWS];
    uint8_t           stack[CELL_THREAD_STACK_SIZE] __attribute__((aligned(16)));
};
extern struct bedrock_slot* bedrock_chunks[BEDROCK_CHUNKS_MAX]; /* NULL: a chunk not made */
extern uint32_t             bedrock_cell_count;
/* fd joins the main thread's wait (bedrock/main.c), reported by its own number. */
void bedrock_watch(int64_t fd);
/* Set the epoll registration and its event identity. The UDP socket and
 * DHCP lease use private keys so stale events cannot name a reused fd. */
void bedrock_watch_event(int64_t fd, int64_t op, uint32_t events, uint64_t key);

/* The Display's holder: the cell whose table has the Display with WRITE,
 * which gets its frame events, on SCHED_FIFO (docs/m4.md 2); the Input's:
 * the last cell whose table got the Input with READ, which gets its
 * records (docs/m5.md 3). Each follows its capability (bedrock/mailbox.c, cap_enter
 * and cap_leave); NULL for none. */
extern struct cell* bedrock_display_holder;
extern struct cell* bedrock_input_holder;
/* Init, first=<cell> or a root's (docs/source.md 8, 9): every root
 * capability at boot, EXITED for every other cell's end; its own end is
 * the run's, or a root's restart (bedrock/boot.h). NULL for the bare form. */
extern struct cell* bedrock_init_cell;
/* The replicator, started with SYS_CELL_REPLICATOR (docs/kvr.md 3), whom
 * the exclusion rule of bedrock/space.c names; NULL for none, and again once it
 * ended. */
extern struct cell* bedrock_replicator_cell;
/* fd's interest in the main thread's wait becomes events, LINUX_EPOLL* bits. */
void bedrock_watch_set(int64_t fd, uint32_t events);
/* c's thread on the policy c's place asks for: SCHED_FIFO priority 2 for
 * the Display's holder, the default for every other; nothing before the
 * thread exists. Under the lock. */
void bedrock_thread_policy(struct cell* c);
/* A live named cell holds this admitted table id. Under the lock. */
bool table_live(const uint64_t table[2]);
/* What bedrock_cell_spawn makes a cell from, checked by the op that read it
 * (bedrock/cell.c, op_cell_spawn and op_cell_fork). A root, under the instance:
 * root is CELL_SPAWN's struct, binary the Memory object holding its
 * binary, entry.assets its blob binding, heap and store
 * the caller's capabilities, which move, and boot and sync the endpoints
 * that enter its table, or NULL. A child, under the caller, root NULL: a
 * catalog program at main, entry.program, or the caller's binary at the
 * function entry.index. Either may have payload and caps as its first
 * message. Without word (NULL), named by the parent's
 * name and the entry and on the binary's heap and store; with one, a word
 * the op checked, named by the parent's name, "." and the word, on the
 * binary's heap and its table, a store whose id is chained from the
 * parent's key and the word (bedrock/space.c, space_table_id), its Space
 * object charged to the parent's share. */
struct cell_spawn {
    uint64_t*                    retry; /* machine memory shortage before any transfer */
    const struct sys_cell_spawn* root;
    uint32_t                     binary;
    struct cap*                  heap;
    struct cap*                  store;
    const struct msg_cap*        boot;
    const struct msg_cap*        sync;
    struct cell_entry            entry;
    const char*                  word;
    uint32_t                     binding; /* the store it reads names through, CELL_NO_OBJECT */
    const uint8_t*               payload;
    uint64_t                     size;
    const struct msg_cap*        caps;
    uint32_t                     ncaps;
};
/* Cells at run time (docs/m6.md 5, docs/mailbox.md 6), under the lock.
 * bedrock_cell_spawn: a cell from d, a root in the slot it names or the lowest
 * free one whose share is free for it (cell/sys.h, SYS_CELL_ANY), a child
 * in the lowest free one. One
 * admission for both: what is the kind's own is checked first, then the
 * machine's memory, the slot, its thread and the private image, and only
 * then does anything move. The index of its Cell object, which is charged
 * to the share the cell is, the parent's for a child and its own slot's
 * for a root. SYS_E_FULL with no slot, without room for its spaces or its
 * Cell object (docs/mailbox.md 6), or from a host that refuses it.
 * SYS_E_BUSY when the replicator writes its heap or store, for a table a
 * live named cell holds, or, for a root whose store has one writer, a
 * counted WRITE remains in a table or a message (cell/sys.h,
 * SYS_BINARY_ONE_WRITER); a child of a program whose store has one writer
 * is not refused for its parent's holding it, since the compiler names
 * every cell whose function reaches a root, and only those write a table.
 * SYS_E_INVALID for a named slot that is not free, a second live
 * replicator, a binary that does not fit, a name that does not fit or a
 * word from a parent spawned without a name. Nothing moved on an error;
 * on success heap and store have moved, and boot, sync and caps have
 * entered the new table and are the caller's to take out of the parent's
 * (attachment_sent).
 * bedrock_cell_stop: the cell ends as if it had exited, by its own thread, a
 * waiting one made runnable first, a thread lent or borrowed (docs/m3.md 2)
 * interrupted while serving its task; 0, or SYS_E_INVALID for a slot not
 * running or init's. bedrock_cell_exited: a cell ended, its state CELL_DONE and
 * its code in the slot; init hears EXITED, now or, when its boot queue has
 * no room, once it has, the cell marked exit_owed and its slot kept until
 * then (bedrock/main.c, "The exits owed to init"); or the run ends when it was
 * init and another cell lives. */
int64_t bedrock_cell_spawn(struct cell* parent, const struct cell_spawn* d);
/* What comes to a root's slot's share with the cell, beside its RAM: its
 * blob table's bytes, and an entry for its Cell object, for a heap and a
 * store its starter paid for, and for the table and each object bound to
 * it. What its admission and its dry run (SYS_CELL_CHECK) ask of the
 * share. */
uint64_t bedrock_root_charge(const struct cell_spawn* d);
int64_t  bedrock_cell_stop(uint64_t index);
void     bedrock_cell_exited(struct cell* c, int64_t code, uint32_t fault);
/* A message left endpoint's queue for a cell's completion queue, or the
 * queue was discarded with its receivers gone: when it is init's boot
 * endpoint, the exits owed to init go into the room there is, oldest
 * first, each slot free with it, and init is delivered to; into a queue
 * discarded none, and every slot is free. Nothing for any other endpoint,
 * and nothing while no exit is owed. Under the lock. */
void bedrock_queue_left(uint32_t endpoint);
/* INSTANCE_HALT (docs/m6.md 2): the run ends now as when every cell has exited: the
 * reports, the flush, the power off; with again, the same and then the
 * restart: Bedrock executes itself and boots the boot space (bedrock/boot.h). Under
 * the lock. */
_Noreturn void bedrock_halt(int again);
_Noreturn void bedrock_restart_panel(void);
/* Init made an error Bedrock ends the run for (bedrock/cell.c, cell_dead): in a boot
 * from the boot space its end is a root's, which restarts from current
 * and powers off otherwise; in a test run nothing, and the caller ends the
 * run. Under the lock. */
int64_t bedrock_boot_program(uint32_t memory, uint64_t size);
struct sys_program_key;
int64_t bedrock_request_program(struct cell* c, const struct sys_program_key* key);
void    bedrock_init_dead(void);
/* The flush (docs/m2.md 3, docs/m3.md 3) is the flush thread's: it writes
 * and syncs with the lock free, and gives each cell with a transaction
 * without SYNC that a flush made durable one COMMITTED event at that
 * flush's end. All three under the lock. bedrock_flush_later says c wrote a
 * transaction without SYNC: the flush is due at the next tick, which it
 * arms when it is not armed, or as soon as no cell can run. bedrock_flush_wait
 * returns when everything so far is on the drive, with the generation
 * that put it there: the caller's transaction's, or one more for table
 * changes alone, or the drive's own with nothing to write; the drive may
 * be past it by then. It lets go of the lock
 * while it waits, so that every caller waiting at once shares a flush, and
 * is for a doorbell's last act (cell_handoff_off). bedrock_flush is the same
 * without letting go of the lock, every cell waiting meanwhile: for a
 * caller in the middle of something the others may not see. */
uint64_t bedrock_flush(void);
uint64_t bedrock_flush_wait(void);
/* Request a flush under the lock and return the count of completed
 * flushes. Outside the lock sleep only if that count has not changed. */
uint32_t bedrock_flush_request(void);
void     bedrock_flush_sleep(uint32_t seen);
bool     bedrock_reclaim_batch(uint64_t* idle);
void     bedrock_flush_later(struct cell* c);
/* A record of the store changed outside a cell's transaction, by a step
 * of its walk or a commit's births it refused (docs/store_plan.md 13): the
 * flush is due as bedrock_flush_later makes it, with no cell's event at its
 * end. Under the lock. */
void bedrock_flush_due(void);
/* A listed record lost its last holder. Wake the walk even on a clean store. */
void bedrock_walk_due(void);
/* The one lock (docs/m3.md 1): held by whichever thread serves a cell, by
 * a flush's begin and its end. Console records have their own lock.
 * bedrock_locked is for assertions. */
void bedrock_lock(void);
void bedrock_unlock(void);
/* Allow one slow win per contender at the start of a handoff. Called
 * with the lock, returns with it. End cell lending first if serving a
 * doorbell. Revalidate anything that could change across the unlock. */
void bedrock_batch_break(void);
/* The mappings this hold of the lock let go of so far, unmapped now, in
 * the hold: for the machine's room, where it would refuse (bedrock/room.c). */
void bedrock_unmap_now(void);
/* Under the lock, can another thread still be releasing extents? */
bool bedrock_unmapping(void);
/* The calling thread's number: 0 for the main thread, 1 + the cell's index
 * for a cell's thread, BEDROCK_THREAD_FLUSH for the flush thread (TPIDR_EL0,
 * set at clone). The flush thread's is no cell's however many cells there
 * are, an index being 32 bits; and one more than it, which is what the
 * lock keeps of its holder (bedrock/main.c), is not 0, the lock's word for
 * free. */
#define BEDROCK_THREAD_FLUSH (SYS_U64(1) << 63)
uint64_t bedrock_thread(void);
/* Under the lock, by the thread that took a cell out of CELL_RUNNABLE, and
 * by the flush thread when a flush has ended: when no cell can run, the
 * run is over (every cell exited), a flush is due or in flight (the one
 * due begins now; its event may be what a waiter waits for, and the flush
 * thread looks again), or every live cell waits for a message nobody can
 * send, a deadlock, and Bedrock says so (docs/m3.md 2). Called at every WAIT
 * that parks and by a paused cell's thread before it sleeps: whether a
 * cell can run is a count bedrock_cell_state_set keeps, less the cells asleep
 * for a pause (bedrock_cell_park), not a walk of the table. */
void bedrock_cell_stopped(void);
/* c's state becomes state: the one place a cell's state is written, so
 * that the cells in CELL_RUNNABLE and in CELL_WAITING are counted
 * (bedrock_cell_stopped). Under the lock. */
void bedrock_cell_state_set(struct cell* c, enum cell_state state);
/* c, runnable and paused, has its thread asleep for the pause (parked),
 * or no longer, resumed or stopped: counted as a cell that cannot run
 * (cell/sys.h, "Pausing a cell"). Under the lock. */
void bedrock_cell_park(struct cell* c, bool parked);

#define BEDROCK_EXIT_CELL_DEAD     1
#define BEDROCK_EXIT_BEDROCK_ERROR 2

/* The slot i of the table, whose chunk is made: one load more than an
 * array's, the directory's pointer. */
static inline struct bedrock_slot* bedrock_slot_at(uint64_t i) {
    if (i >= SYS_CELL_INDEX_LIMIT || bedrock_chunks[i / BEDROCK_CHUNK_SLOTS] == NULL) {
        bedrock_die("bug: a cell's slot named past the table, or in a chunk that is not made");
    }
    return &bedrock_chunks[i / BEDROCK_CHUNK_SLOTS][i % BEDROCK_CHUNK_SLOTS];
}

/* The slot i, which is in use: one of the first bedrock_cell_count. */
static inline struct cell* bedrock_cell(uint64_t i) {
    if (i >= bedrock_cell_count) {
        bedrock_die("bug: a cell's slot named that is not in use");
    }
    return &bedrock_slot_at(i)->cell;
}

/* The slot i of the table, in use or about to be: for the code that makes
 * a slot, at boot and at a start into the next one never used. */
static inline struct cell* bedrock_cell_slot(uint64_t i) {
    return &bedrock_slot_at(i)->cell;
}

/* The share c's objects are charged to (cell/sys.h, SYS_MEMORY_SIZE_MAX): its
 * slot's, or for a spawned cell the slot's its spawner was charged to at
 * the CELL_FORK, which is fixed for the cell's life, whoever holds its Cell
 * capability by then. That slot may be free or run another cell by now:
 * the share is the slot's and stays. */
static inline struct share* cell_share(struct cell* c) {
    return &bedrock_cell(c->charged)->share;
}

#endif /* BEDROCK_BEDROCK_H */
