/* lang/run.h: one run of the compiler over a unit (lang/run.c): its memory
 * and the runs the commands of lang/main.c are made of. */
#ifndef LANG_RUN_H
#define LANG_RUN_H

#include <stddef.h>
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
 * written does without. err: where every pass over the unit says what is
 * wrong. */
size_t run_unit_bytes(void);
size_t run_unit_start(void); /* bytes needed before lexing when the arena grows */
void   run_unit(struct unit* u, char* mem, int names, struct out* err);
/* The bytes a run of the kind uses after its struct checker, as the
 * passes argument of the runs below. */
size_t run_pass_bytes(enum run_kind kind);
int    asset_manifest(struct checker* ck, struct out* out);

/* ---- the apps of a tree (lang/apps.c; docs/source.md 11) -------------- */

/* The app index's limits, which the tree's check holds a tree's apps to
 * (apps_check): the apps of one tree, and the bytes of their entries. An
 * entry is also at most a value of the store, KV_VALUE_MAX of lib/kv.h. */
#define APPS_MAX       4096u
#define APPS_BYTES_MAX (4u << 20)
/* An app entry's head (docs/store.md, "The source graph"): its version,
 * a zero byte, its full name's length (2 bytes), its record's size (4)
 * and the schema, the code hash of the App it was folded with (32); then
 * the record, then the full name. */
#define APP_HEAD 40u

/* One entry: its bytes, where the fold wrote them or where a reader found
 * them, and what lang/index.c keeps of it while it writes the index. */
struct app_slot {
    const uint8_t* v;
    uint32_t       len;
    uint32_t       name_len; /* the full name, at name: set by apps_print */
    const uint8_t* name;
    uint8_t        key[32]; /* the index's: SHA-256 of the full name */
    uint8_t        same;    /* the index holds the entry as it is */
};

/* The apps of a tree, folded, or an index's entries read. It lies outside
 * the passes' memory, which the checks after the fold use again, and
 * holds the entries until the caller has written them. */
struct apps {
    uint32_t        count;
    uint32_t        used; /* of bytes */
    struct app_slot slot[APPS_MAX];
    uint8_t         bytes[APPS_BYTES_MAX];
};

/* An entry's parts. */
struct app_entry {
    const uint8_t* schema; /* 32 bytes */
    const uint8_t* record;
    uint32_t       size;
    const uint8_t* name;
    uint32_t       name_len;
};

/* The apps of a tree are the constants whose type is the root
 * namespace's App when App is a rec; an App that is a named type or an
 * enum, or none, gives a tree with no apps.
 * apps_check: the apps held to the index's limits, on a checker that
 * checked every definition (step 1 of the tree's check): more than
 * APPS_MAX, entries of more than APPS_BYTES_MAX bytes, and an entry of
 * more than KV_VALUE_MAX, each said as E004 at the constant. Returns the
 * errors.
 * apps_fold: the apps folded into a as the values of their entries, in
 * the order of the definitions, on a checker whose apps_check passed,
 * which this makes structural; h is the passes', free until the next
 * check_begin. 0, or 2 said for a hash that failed. */
uint32_t apps_check(struct checker* ck);
int      apps_fold(struct checker* ck, struct hasher* h, struct apps* a);
/* The len bytes at v as an entry of version 1: 1 with e filled, or 0
 * when they are not one, their lengths not adding up. */
int apps_entry(const uint8_t* v, uint32_t len, struct app_entry* e);
/* The apps on out, a line each in the order of their full names' bytes,
 * which a is sorted in: the full name, the program's hash, the name, "--"
 * and the about of an entry of the App this reader knows, and of any other
 * the full name, "-" and "schema" with its schema. 0, or 2 said for an
 * entry that is not one, or whose name or about is longer than its bound. */
int apps_print(struct apps* a, struct out* out, struct out* err);

/* Each run is made on a checker that check_begin readied for a parsed
 * unit, once, and returns the command's status, having said what is wrong
 * on the unit's err.
 * run_program: the program rooted at the definition named, or for no name
 * every definition of the unit's text with its main as the root, checked
 * (RUN_CHECK), its stack and suspension reports on out; with build
 * (RUN_BUILD) its C on out in their place.
 * run_tree: the tree's check (RUN_BUILD), one line on out when clean, or
 * none for out NULL; with apps not NULL, the apps folded into it after
 * step 1 (apps_fold), for a ref's index (lang/index.c).
 * run_apps: step 1 of the tree's check, its apps_check among it, and the
 * fold alone (RUN_HASH), the scan of a tree's apps, which needs no
 * program built.
 * run_hash: a definition's two hashes (RUN_HASH), one line on out. */
int run_program(struct checker* ck, char* passes, const char* name, int build, struct out* out);
/* Build the three sys.runtime functions together, without an app entry. */
int run_runtime(struct checker* ck, char* passes, struct out* out);
int run_find_program(
    struct checker* ck,
    char*           after,
    const uint8_t   want[32],
    char            name[DEF_STR_MAX],
    int (*expired)(void));
int run_tree(struct checker* ck, char* passes, struct out* out, struct apps* apps);
int run_apps(struct checker* ck, char* passes, struct apps* apps);
int run_code_hash(struct checker* ck, char* after, const char* name, uint8_t digest[32]);
int run_hash(
    struct checker* ck, char* passes, const char* name, const uint8_t* source, struct out* out);

#endif
