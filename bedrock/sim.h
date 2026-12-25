/* bedrock/sim.h: sim=<seed>, a run on virtual time (docs/sim.md). Time is a
 * number that moves only when the main thread takes the next event, and one
 * thread runs at a time, the one with the turn. Events, orders and stops go
 * over a console port to tools/sim.py. A run without the word reads the
 * flag and nothing else. */
#ifndef BEDROCK_SIM_H
#define BEDROCK_SIM_H

#include <stdbool.h>
#include <stdint.h>

struct cell;

extern bool bedrock_sim; /* set before the store opens, then only read */

/* sim= among init's words: refuses the words whose devices reach a person,
 * another machine or a secret. gpu is the slot of the GPU's cell or -1. */
void sim_open(const char** envp, bool binaries, int64_t gpu);
/* After the store opened: refuses one that was not blank. */
void sim_store_check(void);
/* The control port, joined to the main thread's wait. */
void sim_port_open(void);
/* Whether fd is the control port, whose bytes it then takes. */
int sim_readable(int64_t fd);

uint64_t sim_now(void);
uint64_t sim_wall(void);
/* Bytes of the calling thread's stream of the seed. */
void sim_random(void* buf, uint64_t n);
/* The next of the link's stream for one direction. */
uint64_t sim_draw(uint32_t way);

/* The Bedrock timers that are not a cell's deadline, in the order they are
 * served in at one time. at is a reading of the clock, 0 for off. */
enum sim_timer { SIM_ARRIVAL, SIM_VBLANK, SIM_TICK, SIM_TIMERS };
void sim_timer_set(enum sim_timer which, uint64_t at);

/* The turn. A thread is made known by the one that starts it, and begins
 * with sim_begin. sim_wait gives the turn up until *word is not value.
 * sim_step ends a step of c's thread, with the lock, which it lets go of
 * when another thread is to run. */
void sim_thread(uint64_t thread);
void sim_begin(void);
void sim_wait(volatile uint32_t* word, uint32_t value);
void sim_step(struct cell* c, bool asleep);

/* Events seen from the outside, by the thread with the turn. */
void sim_presented(uint64_t frame);
void sim_shown(uint64_t frame);
void sim_exited(const struct cell* c);
void sim_said(const uint8_t* bytes, uint64_t n);
/* What became of a packet from cell way (bedrock/sim_link.c). */
void sim_packet(const char* what, uint32_t way, uint64_t number, uint32_t size);

/* The main thread, once every thread is made. */
_Noreturn void sim_main(void);
/* What is recorded and not sent yet, before Bedrock ends. */
void sim_flush(void);

/* The main thread's part (bedrock/main.c): descriptors that are ready
 * within timeout ms, served; how many. The flush tick and the vblank. */
int64_t bedrock_events(int64_t timeout);
void    bedrock_tick(void);
void    bedrock_vblank(void);

#endif /* BEDROCK_SIM_H */
