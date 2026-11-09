/* sv/sv.h: what sv/main.c provides to the rest of sv. */
#ifndef SV_SV_H
#define SV_SV_H

#include <stdint.h>

#include "sv/cell.h" /* struct cell: an array of an incomplete type is not C */

/* Every way out. As init the machine powers off; otherwise the process exits
 * with code. The result of a run is what was printed. */
_Noreturn void sv_exit(int64_t code);
/* A problem in sv itself or in the host: the message, then sv_exit(2). */
_Noreturn void sv_die(const char* msg);
/* The host's CLOCK_MONOTONIC in nanoseconds. */
uint64_t sv_now_ns(void);
/* The host's wall clock, nanoseconds since 1970-01-01 UTC (docs/kvt.md 5):
 * time= from sv's line plus the monotonic clock since it was read, when the
 * line has it, else CLOCK_REALTIME. */
uint64_t sv_wall_ns(void);
void     sv_time_init(const char** envp);
/* When the cells started running: the wall clock in every cell's summary. */
extern uint64_t sv_start_ns;
/* Every cell, for delivery: a send looks for the holder that is waiting. */
extern struct cell sv_cells[];
extern uint32_t    sv_cell_count;
/* fd joins the main thread's wait (sv/main.c), reported by its own number. */
void sv_watch(int64_t fd);

/* The cell that holds the Display, compositor=<cell>; NULL for none (docs/m4.md 2). */
extern struct cell* sv_display_holder;
/* The object index of the compositor's boot endpoint, where sv queues its
 * DISPLAY, CLIENT and GONE messages (docs/m4.md 3); UINT32_MAX for none. */
extern uint32_t sv_compositor_endpoint;
/* The gateway cell, gateway=<cell> (docs/m6.md 3); NULL for none. Its
 * Channel to the agent port is sv/port.c's. */
extern struct cell* sv_gateway_cell;
/* The replicator cell, replicator=<cell> (docs/kvr.md 3); NULL for none.
 * Its Channel to the peer port is sv/port.c's. */
extern struct cell* sv_replicator_cell;
/* fd's interest in the main thread's wait becomes events, LINUX_EPOLL* bits. */
void sv_watch_set(int64_t fd, uint32_t events);
/* Cells at run time (docs/m6.md 5), under the lock. sv_cell_start: a cell
 * in a free slot from the image in a Memory object, its heap by the name,
 * a client of the compositor with SYS_CELL_CLIENT; its index, SYS_E_FULL
 * with no slot or without room for what the start makes (its spaces'
 * objects, under a replicator the owner's Channel and its slots and queue
 * room, a client's Channel and the compositor's queue room:
 * docs/mailbox.md 6), SYS_E_BUSY when the replicator writes its heap or
 * store, SYS_E_INVALID for a client without a live compositor or an image
 * that does not fit. sv_cell_spawn (docs/mailbox.md 6): a cell in a free
 * slot from the parent's image, named by the parent's name and the entry,
 * on the image's heap and store, with the payload and the capabilities as
 * its first message; the index of its Cell object, or SYS_E_FULL and
 * SYS_E_BUSY as a start's, SYS_E_INVALID for a name that does not fit.
 * sv_cell_stop: the cell ends as if it had exited, by its own thread, a
 * waiting one made runnable first; 0, or SYS_E_INVALID for a slot not
 * running, the compositor, the gateway or the replicator. sv_cell_exited:
 * a cell ended; the gateway and the replicator hear EXITED. */
int64_t sv_cell_start(uint32_t image_object, uint64_t size, const char* name, uint32_t flags);
int64_t sv_cell_spawn(
    struct cell*          parent,
    uint64_t              entry,
    const uint8_t*        payload,
    uint64_t              size,
    const struct msg_cap* caps,
    uint32_t              ncaps);
int64_t sv_cell_stop(uint64_t index);
void    sv_cell_exited(struct cell* c, int64_t code, uint32_t fault);
/* HALT (docs/m6.md 2): the run ends now as when every cell has exited: a
 * due flush, the reports, the power off. Under the lock. */
_Noreturn void sv_halt(void);
/* The flush (docs/m2.md 3): sv_flush makes every transaction durable now,
 * gives each cell with one unflushed its COMMITTED event, and returns the
 * generation on the drive, which a flush of table changes alone bumps.
 * sv_flush_later says c wrote a transaction without SYNC: the flush is due
 * at the next tick, which it arms when it is not armed, or as soon as no
 * cell can run. Both under the lock. */
uint64_t sv_flush(void);
void     sv_flush_later(struct cell* c);
/* The one lock (docs/m3.md 1): held by whichever thread serves a cell, by
 * the flush, and around every print. sv_locked is for assertions. */
void sv_lock(void);
void sv_unlock(void);
int  sv_locked(void);
/* The calling thread's number: 0 for the main thread, 1 + the cell's index
 * for a cell's thread (TPIDR_EL0, set at clone). */
uint64_t sv_thread(void);
/* Under the lock, by the thread that took a cell out of CELL_RUNNABLE: when
 * no cell can run, the run is over (every cell exited), a due flush is done
 * (its event may be what a waiter waits for), or every live cell waits for
 * a message nobody can send, a deadlock, and sv says so (docs/m3.md 2). */
void sv_cell_stopped(void);

#define SV_EXIT_CELL_DEAD 1
#define SV_EXIT_SV_ERROR  2

#endif /* SV_SV_H */
