/* lang/co.h: the coroutines of the Garden app language (docs/lang.md section
 * 4, docs/lang_plan.md A6 and A6b): which instances suspend and which are
 * started by spawn coro. lang/co.c runs on a clean unit in two steps: its
 * marks before the stacks pass, which reads which instances suspend
 * (lang/roots.c, at a suspension point), from what check left, the
 * instances, the call graph and the type of every node; and the check of
 * scrub fns after it. Everything lives in one struct co that its caller
 * places after the struct stacks (lang/run.c); the emitter (lang/cco.c)
 * reads it to decide what becomes a state machine. */
#ifndef LANG_CO_H
#define LANG_CO_H

#include "lang/stacks.h"

/* ---- limits -------------------------------------------------------------- */

/* Named constants of the generated scheduler (lang/crt.c), since the
 * program cannot say how many coroutines or channels it makes at once: a
 * coroutine frame lives until its task is awaited or dropped, and a channel
 * until both of its handles have. Running out ends the cell with a message
 * naming the limit. Decision: what the program does say is derived from
 * it: the size of each frame, each buffer's count and element size, and
 * the most cases of one select. Transferable variable-size values get whole
 * slots. Only a local-only variable-size queue shares a byte allowance
 * across its slots (lang.md 4).
 *
 * Two programs need the most channels. The file service's worst case is 78
 * (sys.fs.SESSIONS). Home needs 7 for each of its 6 drawings, 3 for each of
 * its 8 projects and 48 of its own with the vault, a model, the peer port and
 * its settings saved, 114 in one boot. A review adds 4 and a run 3, which makes
 * 121 (docs/measurements/home-channels.md). A test on a hosted worker adds 11, a
 * model turn 3 and the page of a saved theme 2. By reading the source the
 * account adds 2, an agents' test 3, a program that starts 2, a check of
 * closed drawings 3, a trial's preparation 2 and Keep Offline 3. All of it
 * makes 152, and 146 in a boot that init can make, which has either the account
 * or the peer port.
 *
 * The native runtime's stack reserve grows with this (RUNTIME_STACK in
 * src/sys/compiler/program.g). 60 KiB is enough for 173. */
#define CO_FRAMES_MAX        128u   /* coroutines live at once, main included */
#define CO_CHANNELS_MAX      152u   /* channels live at once, about 146 in Home */
#define CO_CHANNEL_BYTES_MAX 65536u /* per arena, ordinary and variable slots */
#define CO_CHANNEL_VBYTES    1024u  /* bytes per local-only variable-size value */

/* ---- the diagnostics (lang.md 5) -------------------------------------------- */

#define E_SELECT 34 /* Select: a select with no cases */

/* ---- the pass ----------------------------------------------------------------- */

struct co {
    struct checker* ck;
    struct stacks*  st;
    uint8_t         direct[GNODES_MAX];   /* the body holds a suspension point itself */
    uint8_t         suspends[GNODES_MAX]; /* directly, or through a call */
    uint8_t         root[GNODES_MAX];     /* an instance started by spawn coro: a coroutine root */
    uint8_t         conc; /* the program uses a channel, a task or a coroutine: it needs
                             the scheduler, and main runs as its first coroutine */
    uint8_t  has_go;      /* a spawn coro, including one in a global initializer */
    uint8_t  loans;       /* the program lends capabilities */
    uint32_t select_max;  /* the most cases of one select, at least 1 */
    uint32_t gnode;       /* the instance, or the block inside it, being walked */
};

/* Marks, on a checked, clean unit, the instances that suspend, directly or
 * through a call, and the roots spawn coro and spawn cell start, and refuses a global's
 * initializer that suspends. Returns the error count. */
uint32_t co_mark(struct co* co, struct checker* ck);

/* An ordinary call that uses the caller's frame. */
int co_inlined(const struct co* co, uint32_t g);

/* The rest of the pass, once co_mark and the stacks pass ran: checks each
 * scrub fn and, when out is not NULL, prints one line per suspending
 * instance or block, "suspends fn fetch", and one per root that never
 * suspends, "coro fn square". Returns the error count. */
uint32_t coroutines(struct co* co, struct checker* ck, struct stacks* st, struct out* out);

#endif
