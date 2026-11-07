/* lang/co.h: the coroutines of the Garden app language (docs/lang.md section
 * 4, docs/lang_plan.md A6): which instances suspend, which are started by
 * go, and the rule that no variable-size value lives across a suspension
 * point. lang/co.c runs after the stacks pass on a clean unit and reads
 * what check and stacks left: the instances, the call graph, the type of
 * every node and the stack items. Everything lives in one struct co that
 * main.c carves from the arena beside the others; the emitter
 * (lang/cco.c) reads it to decide what becomes a state machine. */
#ifndef LANG_CO_H
#define LANG_CO_H

#include "lang/stacks.h"

/* ---- limits -------------------------------------------------------------- */

/* Named constants of the generated scheduler (lang/crt.c), since the
 * program cannot say how many coroutines or channels it makes at once: a
 * channel is a capability with no drop inside a cell yet, and a coroutine
 * frame lives until its task is awaited or dropped. Running out ends the
 * cell with a message naming the limit. Decision: what the program does
 * say is derived from it: the size of each frame, each buffer's count and
 * element size, and the most cases of one select. */
#define CO_FRAMES_MAX        128u   /* coroutines live at once, main included */
#define CO_CHANNELS_MAX      64u    /* channels made in a cell's life */
#define CO_CHANNEL_BYTES_MAX 65536u /* the buffers of every channel, together */
#define CO_LIVE_MAX          1024u  /* variable-size bindings in scope at one point */

/* ---- the diagnostics (lang.md 5) -------------------------------------------- */

#define E_SUSPEND 33 /* Suspension: a variable-size value live across a suspension point */
#define E_SELECT  34 /* Select: a select with no cases */
#define E_TIMER   35 /* Timer: sleep, which waits for a timer op in sv */

/* ---- the pass ----------------------------------------------------------------- */

struct co {
    struct checker* ck;
    struct stacks*  st;
    uint8_t         direct[GNODES_MAX];   /* the body holds a suspension point itself */
    uint8_t         suspends[GNODES_MAX]; /* directly, or through a call */
    uint8_t         root[GNODES_MAX];     /* an instance started by go: a coroutine root */
    uint8_t         walked[GNODES_MAX];   /* the rule walk ran over this block */
    uint8_t         conc; /* the program uses a channel, a task or a coroutine: it needs
                             the scheduler, and main runs as its first coroutine */
    uint32_t select_max;  /* the most cases of one select, at least 1 */
    /* the walk of one instance */
    uint32_t inst;              /* the instance whose body is walked: its parameters */
    uint32_t gnode;             /* the instance, or the block inside it, whose items say which
                                   nodes hold temporaries */
    uint32_t live[CO_LIVE_MAX]; /* the variable-size bindings in scope: their name tokens */
    uint8_t  reported[CO_LIVE_MAX];
    uint32_t live_count;
    uint32_t temps; /* variable-size temporaries of the statement so far */
};

/* Runs the pass over a checked, clean unit whose stacks pass ran: marks the
 * instances that suspend and the roots, reports every variable-size value
 * live across a suspension point (E033) and, when out is not NULL and
 * nothing was reported, prints one line per suspending instance or block
 * on out in the stack report's style: "suspends fn fetch". Returns the
 * error count. */
uint32_t coroutines(struct co* co, struct checker* ck, struct stacks* st, FILE* out);

#endif
