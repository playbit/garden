/* lang/run.h: one run of the compiler over a unit (lang/run.c): its memory
 * and the runs the commands of lang/main.c are made of. */
#ifndef LANG_RUN_H
#define LANG_RUN_H

#include <stddef.h>
#include <stdio.h>
#include "lang/emit.h"
#include "lang/hash.h"

/* What the passes after the checker are for, which decides their memory. */
enum run_kind {
    RUN_CHECK, /* a program's checks: the stacks pass and the coroutine pass */
    RUN_BUILD, /* and the emitter with its output: a build, and the tree's check */
    RUN_HASH   /* the hasher */
};

/* The bytes of a unit's tables and text, and the unit laid out in that
 * many bytes at mem, empty: mem is aligned as malloc aligns. names: with
 * the tables lang/resolve.c fills, which a text that is only rendered as
 * written does without. */
size_t run_unit_bytes(void);
void   run_unit(struct unit* u, char* mem, int names);
/* The bytes a run of the kind uses after its struct checker, as the
 * passes argument of the runs below. */
size_t run_pass_bytes(enum run_kind kind);

/* Each run is made on a checker that check_begin readied for a parsed
 * unit, once, and returns the command's status.
 * run_program: the program rooted at the definition named, or for no name
 * every definition of the unit's text with its main as the root, checked
 * (RUN_CHECK), its stack and suspension reports on stdout; with build
 * (RUN_BUILD) its C on stdout in their place.
 * run_tree: the tree's check (RUN_BUILD), one line on out when clean, or
 * none for out NULL.
 * run_hash: a definition's two hashes (RUN_HASH), one line on stdout. */
int run_program(struct checker* ck, char* passes, const char* name, int build);
int run_tree(struct checker* ck, char* passes, FILE* out);
int run_hash(struct checker* ck, char* passes, const char* name);

#endif
