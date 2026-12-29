/* lang/program.h: the last checks of a program (docs/lang.md 5, E025 to
 * E036), and what they find out that a compiler backend needs: which spawns
 * name their cell, the blob slots and the program's code hash. They run on a
 * clean unit after the stacks and the coroutine passes (lang/run.c,
 * prepare_program) and generate nothing. Everything lives in one struct
 * program that its caller places after the struct co. */
#ifndef LANG_PROGRAM_H
#define LANG_PROGRAM_H

#include "lang/co.h"
#include "lang/hash.h"

#define REFUSALS_MAX 4096u /* distinct refusals remembered, so each prints once */
#define HELD_MAX     1024u /* open locals whose drop is not yet walked, past which at once */

/* ---- the refusals (lang.md 5) ----------------------------------------- */

#define E_ACTOR 29 /* Actor: a variable-size message across cells or decoded */
/* Persistent: a spawn's name where its cell has none, or none to be had */
#define E_PERSISTENT 30
#define E_RAW        31 /* Raw: raw fn, asm, at, align, section (A9) */
#define E_PROG       36 /* Prog: prog f (until A8g and G4) or a constant of a rec in a program */

struct program {
    struct checker* ck;
    struct stacks*  st;
    struct co*      co;
    struct hasher*  hs;
    uint32_t        seen[REFUSALS_MAX]; /* hashes of the refusals printed, each once */
    /* the walk: every instance the program reaches, once */
    uint8_t  queued[GNODES_MAX];
    uint32_t inlined[GNODES_MAX]; /* those that run in their caller's frame, taken first */
    uint32_t inlined_head;
    uint32_t inlined_tail;
    uint32_t work[GNODES_MAX];
    uint32_t work_head;
    uint32_t work_tail;
    uint32_t inst;            /* the instance whose body is being walked, 0 in an initializer */
    uint32_t node;            /* the same, or its block's graph node (lang/stacks.c) */
    uint32_t result;          /* what a return gives: the instance's result, or its block's */
    uint32_t fn_result;       /* what a return from the function gives */
    bool     lending;         /* the value of the current send contains lend */
    uint8_t  laid[TYPES_MAX]; /* LAID_ bits: a walk of its parts is done */
    uint32_t held[HELD_MAX];  /* the types of the open locals that a return drops */
    uint32_t held_count;
    uint32_t held_mark; /* the first of the function's, or of its block's */
    /* which types cross cells */
    uint8_t  cross_open; /* a type being computed met one still open */
    uint32_t cross_depth;
    uint8_t  cross[TYPES_MAX];     /* 0 unknown, 1 open, 2 crosses, else why it does not */
    uint32_t cross_bad[TYPES_MAX]; /* the type inside it that does not */
    /* the one type each kind of event has in a program */
    uint32_t frames_type; /* of std.display.frames T, 0 for none */
    uint32_t inputs_type; /* the same of std.input.events T */
    /* what a backend reads */
    uint8_t  named[GNODES_MAX]; /* a spawn of it names its cell, which has a table */
    uint8_t  boot_type[32];     /* the digest of its argument's type (lang/run.c) */
    uint32_t blob_count;        /* the program's blob slots, their ids in order (lang/run.c) */
    uint8_t  blobs[BLOBS_MAX][32];
    /* the walk of what reaches a persistent root */
    uint8_t  reach_state[GNODES_MAX]; /* 0, 1 open, 2 done */
    uint32_t reach_edge[GNODES_MAX];  /* open: the next edge to follow */
    uint32_t reach_stack[GNODES_MAX]; /* the open nodes */
};

void program_begin(
    struct program* p, struct checker* ck, struct stacks* st, struct co* co, struct hasher* hs);

/* Checks the program rooted at ck->root, or with runtime the three functions
 * of the runtime page (lang/run.c), each instance reached once. The passes
 * before it have run on st and co. Returns the errors, each said, or
 * UINT32_MAX for a program refused whole. */
uint32_t program_validate(struct program* p, const uint32_t* runtime);

/* A diagnostic, printed once for its code, place and message. */
void refuse(struct program* p, int code, const char* kind, const char* fmt, ...);

/* The instance of a non-generic function of the program, by definition. */
uint32_t inst_of_def(struct checker* ck, uint32_t d);

/* The number of a message type in the program's table, from 1, and 0 for
 * none, said: a type first met here is entered. */
uint32_t message_tag(struct stacks* st, uint32_t t);

/* Whether a value of t crosses a Channel of Bedrock: fixed-size and flat, its
 * handles a wchan, an rchan, a Memory capability or a cell, or an arr of
 * fixed-size elements with no handle, whose length is the message's size.
 * When report is set a type that cannot is refused (lang.md 5). */
bool transferable(struct program* p, uint32_t t, bool report);

/* The rchan T of the program's std.replica.Control, or TY_ERR when the
 * std.replica records are not laid out as the older peer sends them. */
uint32_t replica_control(struct checker* ck);

/* Which spawns of the program name their cell (lang.md 4, "Cells"),
 * computed once, into p->named. */
void roots_named(struct program* p);
/* The spawn n of the instance g: 1 and its word into word when it names
 * its cell, the word given or the last word of g's namespace; 0 when it
 * names none; -1, refused, for a word given to a spawn that names none or
 * none to be had. */
int roots_spawn_word(struct program* p, uint32_t n, uint32_t g, char* word);
/* The mask of the namespaces that the spawn n of g binds. */
uint32_t roots_bindings(struct program* p, uint32_t n, uint32_t g, const char* word);

#endif
