/* lang/run.h: one run of the compiler over a unit (lang/run.c): its memory
 * and the runs the commands of lang/main.c are made of. */
#ifndef LANG_RUN_H
#define LANG_RUN_H

#include <stddef.h>
#include "lang/emit.h"

/* What the passes after the checker are for, which decides their memory. */
enum run_kind {
    RUN_CHECK, /* a program's checks, all of them, and the tree's: struct passes */
    RUN_BUILD, /* and the emitter with its output */
    RUN_HASH   /* the hasher */
};

/* The passes over a program, in the order they run. The hasher gives the
 * programs it names their identity, before and after the passes. */
struct passes {
    struct stacks  st;
    struct co      co;
    struct program program;
    struct hasher  hs;
};

/* The bytes of a unit's tables and text, and the unit laid out in that
 * many bytes at mem, empty: mem is aligned as malloc aligns. names: with
 * the tables lang/resolve.c fills, which a text that is only rendered as
 * written does without. err: where every pass over the unit says what is
 * wrong. */
size_t run_unit_bytes(void);
size_t run_unit_start(void); /* bytes needed before lexing when the arena grows */
void   run_unit(struct unit* u, char* mem, int names, struct out* err);
/* The bytes a run of the kind uses after its struct checker, as the
 * passes argument of the runs below. */
size_t run_pass_bytes(enum run_kind kind);
int    asset_manifest(struct checker* ck, struct out* out);

/* Each run is made on a checker that check_begin readied for a parsed
 * unit, once, and returns the command's status, having said what is wrong
 * on the unit's err.
 * run_program: the program rooted at the definition named, or for no name
 * every definition of the unit's text with its main as the root, checked
 * (RUN_CHECK), its stack and suspension reports on out; with build
 * (RUN_BUILD) its C on out in their place.
 * run_tree: the tree's check (RUN_CHECK), one line on out when clean.
 * run_hash: a definition's two hashes (RUN_HASH), one line on out. */
int run_program(struct checker* ck, char* passes, const char* name, int build, struct out* out);
/* Every check of the program named (RUN_CHECK), with those of the programs
 * it names, and its code hash. A caller can then lower the typed program: C
 * is one backend (run_program), the native compiler another. */
int prepare_program(struct checker* ck, char* passes, const char* name);
/* Build the three sys.runtime functions together, without an app entry. */
int run_runtime(struct checker* ck, char* passes, struct out* out);
/* The native compiler experiment consumes the same checked definitions
 * (memcmp, memcpy, memset in that order) before emitting the C control. */
int check_runtime(struct checker* ck, char* passes, uint32_t exports[3]);
int emit_checked_runtime(char* passes, const uint32_t exports[3], struct out* out);
/* Finds the function of the unit whose code hash is want and gives its full
 * name: every main first, then the others up to a match. 1 when found.
 * program_hash then holds the code hash of each function tried and zero for
 * the rest. In a tree that checks, that is every main in it, so that the
 * caller can keep them. The search also ends when expired says so. */
int run_find_program(
    struct checker* ck,
    char*           after,
    const uint8_t   want[32],
    char            name[DEF_STR_MAX],
    int (*expired)(void));
int run_tree(struct checker* ck, char* passes, struct out* out);
int run_code_hash(struct checker* ck, char* after, const char* name, uint8_t digest[32]);
int run_hash(
    struct checker* ck, char* passes, const char* name, const uint8_t* source, struct out* out);

#endif
