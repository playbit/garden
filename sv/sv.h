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
/* When the cells started running: the wall clock in every cell's summary. */
extern uint64_t sv_start_ns;
/* Every cell, for delivery: a send looks for the holder that is waiting. */
extern struct cell sv_cells[];
extern uint32_t    sv_cell_count;
/* The flush (docs/m2.md 3): sv_flush makes every transaction durable now,
 * gives each cell with one unflushed its COMMITTED event, and returns the
 * generation on the drive, which a flush of table changes alone bumps.
 * sv_flush_later says c wrote a transaction without SYNC: the flush is due
 * at the next tick, which it arms when no timeslice tick runs, or as soon
 * as no cell can run. */
uint64_t sv_flush(void);
void     sv_flush_later(struct cell* c);
/* Set by the tick's signal handler; cell_run returns at its next exit so
 * that the scheduler sees it, and the scheduler clears it. */
extern volatile uint32_t sv_tick_fired;

#define SV_EXIT_CELL_DEAD 1
#define SV_EXIT_SV_ERROR  2

#endif /* SV_SV_H */
