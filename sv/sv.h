/* sv/sv.h: what sv/main.c provides to the rest of sv. */
#ifndef SV_SV_H
#define SV_SV_H

#include <stdint.h>

#include "sv/cell.h"
#include "sv/space.h" /* struct window: a slot holds its windows */

/* Every way out. As init the machine powers off; otherwise the process exits
 * with code. The result of a run is what was printed. Unless code is
 * SV_EXIT_SV_ERROR, everything the store was given is on the drive first
 * (store_flush), a flush the flush thread is writing waited for: under
 * the lock, then. */
_Noreturn void sv_exit(int64_t code);
/* A problem in sv itself or in the host: the message, then sv_exit(2). */
_Noreturn void sv_die(const char* msg);
/* The host's CLOCK_MONOTONIC in nanoseconds. */
uint64_t sv_now_ns(void);
/* The wall clock, nanoseconds since 1970-01-01 UTC: the kernel's
 * CLOCK_REALTIME, which the kernel's RTC driver sets on hardware and
 * sv/time.c from the host in a VM (docs/time.md). */
uint64_t sv_wall_ns(void);
/* When the cells started running: the wall clock in every cell's summary. */
extern uint64_t sv_start_ns;
/* Every cell's slot, and how many are in use: slots 0 to sv_cell_count - 1
 * hold a cell, held one or are kept free for one (the places under init,
 * sv/main.c), and the rest were never used. The table is a directory of
 * chunks: a chunk is SV_CHUNK_SLOTS slots, each its entry and what the
 * entry points at, its space windows and its thread's stack, in one
 * mapping from the host that sv/main.c makes at the first start into the
 * chunk (chunk_make) and that is never moved and never unmapped, since the
 * lists through struct cell point into it and a slot's thread runs on its
 * stack for the run. The table is read and written through sv_cell and
 * sv_cell_slot alone, under the lock, so that what it is made of is theirs
 * and slot_make's to know. 64 slots a chunk: 8.7 MiB of address space, of
 * which the host backs what the slots in use touch, 2 MiB at a time with
 * huge pages, so a run of a few cells pays for one such page and not for a
 * table; and a directory of 2,048 pointers for every index there is. */
#define SV_CHUNK_SLOTS 64
#define SV_CHUNKS_MAX  (SYS_CELL_INDEX_LIMIT / SV_CHUNK_SLOTS)
_Static_assert(
    SYS_CELL_INDEX_LIMIT % SV_CHUNK_SLOTS == 0, "the directory's chunks are every index there is");
struct sv_slot {
    struct cell   cell;
    struct window windows[SYS_SPACE_WINDOWS];
    uint8_t       stack[CELL_THREAD_STACK_SIZE] __attribute__((aligned(16)));
};
extern struct sv_slot* sv_chunks[SV_CHUNKS_MAX]; /* NULL: a chunk not made */
extern uint32_t        sv_cell_count;
/* fd joins the main thread's wait (sv/main.c), reported by its own number. */
void sv_watch(int64_t fd);

/* The Display's holder: the cell whose table has the Display with WRITE,
 * which gets its frame events, on SCHED_FIFO (docs/m4.md 2); the Input's:
 * the last cell whose table got the Input with READ, which gets its
 * records (docs/m5.md 3). Each follows its capability (sv/cell.c, cap_enter
 * and cap_leave); NULL for none. */
extern struct cell* sv_display_holder;
extern struct cell* sv_input_holder;
/* Init, first=<cell> or a root's (docs/source.md 8, 9): every root
 * capability at boot, EXITED for every other cell's end; its own end is
 * the run's, or a root's restart (sv/boot.h). NULL for the bare form. */
extern struct cell* sv_init_cell;
/* The replicator, started with SYS_CELL_REPLICATOR (docs/kvr.md 3), whom
 * the exclusion rule of sv/space.c names; NULL for none, and again once it
 * ended. */
extern struct cell* sv_replicator_cell;
/* fd's interest in the main thread's wait becomes events, LINUX_EPOLL* bits. */
void sv_watch_set(int64_t fd, uint32_t events);
/* c's thread on the policy c's place asks for: SCHED_FIFO priority 2 for
 * the Display's holder, the default for every other; nothing before the
 * thread exists. Under the lock. */
void sv_thread_policy(struct cell* c);
/* The kick's signal to thread tid of sv's (docs/m6.md 5): a KVM_RUN it is
 * in returns with EINTR, and nothing else of sv's notices. With vm_kick,
 * for a thread that may be about to enter KVM_RUN (sv/cell.c, cell_kick). */
void sv_thread_kick(int64_t tid);
/* Cells at run time (docs/m6.md 5), under the lock. sv_cell_start: a cell
 * from the binary in a Memory object, as CELL_START's a says, in the slot
 * it names or the lowest free one, its heap by the name; boot and sync,
 * which op_cell_start checked, move from parent's table into the cell's
 * as its boot_cap and sync. Its index, SYS_E_FULL with no slot or without
 * room for its spaces (docs/mailbox.md 6), SYS_E_BUSY when the replicator
 * writes its heap or store or, for a program whose store has one writer,
 * a live cell holds the store with WRITE (cell/sys.h,
 * SYS_BINARY_ONE_WRITER), SYS_E_INVALID for a named slot that is not
 * free, a second live replicator or a binary that does not fit; nothing
 * moved on an error. sv_cell_spawn (docs/mailbox.md 6): a cell in a free
 * slot from the parent's binary, with the payload and the capabilities as
 * its first message; without word (NULL), named by the parent's name and
 * the entry and on the binary's heap and store; with one, a word op_spawn
 * checked, named by the parent's name, "." and the word, on the binary's
 * heap and its table, a store whose id is chained from the parent's key
 * and the word (sv/space.c, space_table_id), its Space object charged to
 * the parent's share; a spawn of a program whose store has one writer is
 * not refused for its parent's holding it, since the compiler names every
 * cell whose function reaches a root, and only those write a table. The
 * index of its Cell object, or SYS_E_FULL as a start's, SYS_E_BUSY when
 * the replicator writes the binary's heap or the store and for a table a
 * live named cell holds, SYS_E_INVALID for a name that does not fit or a word from a
 * parent spawned without a name.
 * sv_cell_stop: the cell ends as if it had exited, by its own thread, a
 * waiting one made runnable first, a thread lent or borrowed (docs/m3.md 2)
 * taken out of the vCPU it runs; 0, or SYS_E_INVALID for a slot not
 * running or init's. sv_cell_exited: a cell ended, its state CELL_DONE and
 * its code in the slot; init hears EXITED, now or, when its boot queue has
 * no room, once it has, the cell marked exit_owed and its slot kept until
 * then (sv/main.c, "The exits owed to init"); or the run ends when it was
 * init and another cell lives. */
int64_t sv_cell_start(
    struct cell*                 parent,
    uint32_t                     binary_object,
    const struct sys_cell_start* a,
    struct cap*                  boot,
    struct cap*                  sync);
int64_t sv_cell_spawn(
    struct cell*          parent,
    uint64_t              entry,
    const char*           word,
    const uint8_t*        payload,
    uint64_t              size,
    const struct msg_cap* caps,
    uint32_t              ncaps);
int64_t sv_cell_stop(uint64_t index);
void    sv_cell_exited(struct cell* c, int64_t code, uint32_t fault);
/* A message left endpoint's queue for a cell's completion queue, or the
 * queue was discarded with its receivers gone: when it is init's boot
 * endpoint, the exits owed to init go into the room there is, oldest
 * first, each slot free with it, and init is delivered to; into a queue
 * discarded none, and every slot is free. Nothing for any other endpoint,
 * and nothing while no exit is owed. Under the lock. */
void sv_queue_left(uint32_t endpoint);
/* HALT (docs/m6.md 2): the run ends now as when every cell has exited: the
 * reports, the flush, the power off; with again, the same and then the
 * restart: sv executes itself and boots the boot space (sv/boot.h). Under
 * the lock. */
_Noreturn void sv_halt(int again);
/* Init made an error sv ends the run for (sv/cell.c, cell_dead): in a boot
 * from the boot space its end is a root's, which restarts from current
 * and powers off otherwise; in a test run nothing, and the caller ends the
 * run. Under the lock. */
void sv_init_dead(void);
/* The flush (docs/m2.md 3, docs/m3.md 3) is the flush thread's: it writes
 * and syncs with the lock free, and gives each cell with a transaction
 * without SYNC that a flush made durable one COMMITTED event at that
 * flush's end. All three under the lock. sv_flush_later says c wrote a
 * transaction without SYNC: the flush is due at the next tick, which it
 * arms when it is not armed, or as soon as no cell can run. sv_flush_wait
 * returns when everything so far is on the drive, with the generation
 * that put it there: the caller's transaction's, or one more for table
 * changes alone, or the drive's own with nothing to write; the drive may
 * be past it by then. It lets go of the lock
 * while it waits, so that every caller waiting at once shares a flush, and
 * is for a doorbell's last act (cell_handoff_off). sv_flush is the same
 * without letting go of the lock, every cell waiting meanwhile: for a
 * caller in the middle of something the others may not see. */
uint64_t sv_flush(void);
uint64_t sv_flush_wait(void);
void     sv_flush_later(struct cell* c);
/* A record of the store changed outside a cell's transaction, by a step
 * of its walk or a commit's births it refused (docs/store_plan.md 13): the
 * flush is due as sv_flush_later makes it, with no cell's event at its
 * end. Under the lock. */
void sv_flush_due(void);
/* The one lock (docs/m3.md 1): held by whichever thread serves a cell, by
 * a flush's begin and its end, and around every print. sv_locked is for
 * assertions. */
void sv_lock(void);
void sv_unlock(void);
/* A mapping of sv's from vm_extent_alloc that nothing reaches any more,
 * with its size: unmapped by the calling thread after it gives the lock
 * up, so that the unmapping is in no hold of it, and in steps, so that a
 * memslot set by another thread meanwhile waits for one step of it at
 * the most (sv/main.c; sv/vm_kvm.c, vm_extent_free). */
void sv_unmap_later(uint8_t* mapping, uint64_t size);
/* The mappings this hold of the lock let go of so far, unmapped now, in
 * the hold: for the machine's room, where it would refuse (sv/room.c). */
void sv_unmap_now(void);
int  sv_locked(void);
/* The calling thread, which holds the lock, on SCHED_FIFO's lowest
 * priority for the rest of its hold when it is on the default policy:
 * for a memslot's call (sv/vm_kvm.c, memslot_set). sv_unlock puts it back
 * on the default policy once the lock is free. */
void sv_hold_realtime(void);
/* The calling thread's number: 0 for the main thread, 1 + the cell's index
 * for a cell's thread, SV_THREAD_FLUSH for the flush thread (TPIDR_EL0,
 * set at clone). The flush thread's is no cell's however many cells there
 * are, an index being 32 bits; and one more than it, which is what the
 * lock keeps of its holder (sv/main.c), is not 0, the lock's word for
 * free. */
#define SV_THREAD_FLUSH (SYS_U64(1) << 63)
uint64_t sv_thread(void);
/* Under the lock, by the thread that took a cell out of CELL_RUNNABLE, and
 * by the flush thread when a flush has ended: when no cell can run, the
 * run is over (every cell exited), a flush is due or in flight (the one
 * due begins now; its event may be what a waiter waits for, and the flush
 * thread looks again), or every live cell waits for a message nobody can
 * send, a deadlock, and sv says so (docs/m3.md 2). Called at every WAIT
 * that parks and by a paused cell's thread before it sleeps: whether a
 * cell can run is a count sv_cell_state_set keeps, less the cells asleep
 * for a pause (sv_cell_park), not a walk of the table. */
void sv_cell_stopped(void);
/* c's state becomes state: the one place a cell's state is written, so
 * that the cells in CELL_RUNNABLE and in CELL_WAITING are counted
 * (sv_cell_stopped). Under the lock. */
void sv_cell_state_set(struct cell* c, enum cell_state state);
/* c, runnable and paused, has its thread asleep for the pause (parked),
 * or no longer, resumed or stopped: counted as a cell that cannot run
 * (cell/sys.h, "Pausing a cell"). Under the lock. */
void sv_cell_park(struct cell* c, bool parked);

#define SV_EXIT_CELL_DEAD 1
#define SV_EXIT_SV_ERROR  2

/* The slot i of the table, whose chunk is made: one load more than an
 * array's, the directory's pointer. */
static inline struct sv_slot* sv_slot_at(uint64_t i) {
    if (i >= SYS_CELL_INDEX_LIMIT || sv_chunks[i / SV_CHUNK_SLOTS] == NULL) {
        sv_die("bug: a cell's slot named past the table, or in a chunk that is not made");
    }
    return &sv_chunks[i / SV_CHUNK_SLOTS][i % SV_CHUNK_SLOTS];
}

/* The slot i, which is in use: one of the first sv_cell_count. */
static inline struct cell* sv_cell(uint64_t i) {
    if (i >= sv_cell_count) {
        sv_die("bug: a cell's slot named that is not in use");
    }
    return &sv_slot_at(i)->cell;
}

/* The slot i of the table, in use or about to be: for the code that makes
 * a slot, at boot and at a start into the next one never used. */
static inline struct cell* sv_cell_slot(uint64_t i) {
    return &sv_slot_at(i)->cell;
}

/* The share c's objects are charged to (cell/sys.h, SYS_MEMORY_SIZE_MAX): its
 * slot's, or for a spawned cell the slot's its spawner was charged to at
 * the SPAWN, which is fixed for the cell's life, whoever holds its Cell
 * capability by then. That slot may be free or run another cell by now:
 * the share is the slot's and stays. */
static inline struct share* cell_share(struct cell* c) {
    return &sv_cell(c->charged)->share;
}

#endif /* SV_SV_H */
