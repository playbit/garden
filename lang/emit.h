/* lang/emit.h: C emission for the Garden app language (docs/lang_plan.md
 * A4): one C11 file per program against cell/, from the checker's arena
 * and the stacks pass's layouts. lang/emit.c holds the driver, the output
 * buffers, the C types, the function instances, the scopes and the frames;
 * lang/cexpr.c the expressions and statements; lang/ccall.c the calls, the
 * inlining of block-taking instances, the builtins and the sys surface over
 * cell/sys.h. Everything lives in one struct emitter that its caller places
 * after the struct co, with its output after it (lang/run.c), so a compile
 * allocates nothing after it starts.
 *
 * A4 emitted everything fixed-size; A5 adds the variable-size values on
 * their data stacks (lang/cstack.c); A6 the coroutines and channels of
 * lang.md 4 (lang/cco.c, with the generated scheduler in lang/crt.c); A6b
 * the handles that move and drop (lang.md 4, "Handles are single-owner"),
 * the stacks a coroutine owns and any value over a channel; A8a and A8b
 * the persistent roots (lang/croot.c). What is not built yet is refused
 * with a diagnostic naming the step that brings it (lang.md 5, E029 to
 * E031). */
#ifndef LANG_EMIT_H
#define LANG_EMIT_H

#include "lang/co.h"
#include "lang/hash.h"

/* ---- limits ----------------------------------------------------------- */

#define EMIT_TYPES_MAX (2u << 20)  /* the C types of one program */
#define EMIT_DECLS_MAX (1u << 20)  /* its prototypes and globals */
#define EMIT_CODE_MAX  (13u << 20) /* its functions: the C is at most 16x the source */
#define EMIT_FRAME_MAX (2u << 20)  /* the fields of one coroutine's frame */
#define CX_MAX         256u        /* one C expression, a name or a place */
#define CWORD_MAX      32u   /* a G name in C: itself, or a longer one's short form (tok_cstr) */
#define CNAME_MAX      40u   /* a definition's: a CWORD_MAX and what def_cstr puts before it */
#define TNAME_MAX      96u   /* a type's (tname): two and the text around them are one CX_MAX */
#define EFRAMES_MAX    256u  /* inlined instances and blocks nested at one point */
#define LEVELS_MAX     4096u /* scopes and statements open at one point */
#define EBINDS_MAX     SCOPE_MAX /* bindings visible at one point */
#define REFUSALS_MAX   4096u     /* distinct refusals remembered, so each prints once */
#define ATFNS_MAX      1024u     /* the g_at functions of one program: a type, a link's target */

/* The set of the program's names longer than CWORD_MAX (tok_cstr): more
 * slots than the source holds such names, each of them CWORD_MAX + 1 bytes
 * or more and a byte between it and the next, so that it never fills. A
 * slot's number is at most six digits, so a short form, "_", the number,
 * "_" and the name's first 24 bytes, is at most CWORD_MAX bytes. */
#define LONG_NAMES_SLOTS (1u << 19)
_Static_assert(
    LONG_NAMES_SLOTS > SRC_MAX / (CWORD_MAX + 2) + 1
        && (LONG_NAMES_SLOTS & (LONG_NAMES_SLOTS - 1)) == 0 && LONG_NAMES_SLOTS <= 1000000u
        && 1 + 6 + 1 + 24 <= CWORD_MAX,
    "the set of long names never fills, a mask indexes it, and a short form fits CWORD_MAX");

/* The set of a frame's field names (cvar): more slots than the frame's
 * text holds fields, a field's line being 9 bytes or more, "    T x;\n",
 * so that it never fills. */
#define FRAME_FIELDS_SLOTS (1u << 18)
_Static_assert(
    FRAME_FIELDS_SLOTS > EMIT_FRAME_MAX / 9 && (FRAME_FIELDS_SLOTS & (FRAME_FIELDS_SLOTS - 1)) == 0,
    "the set of a frame's field names never fills, and a mask indexes it");

/* ---- the refusals (lang.md 5) ----------------------------------------- */

#define E_ACTOR 29 /* Actor: a variable-size message across cells or decoded */
#define E_PERSISTENT                                                                       \
    30            /* Persistent: a spawn's name where its cell has none, or none to be had \
                   */
#define E_RAW  31 /* Raw: raw fn, asm, at, align, section (A9) */
#define E_PROG 36 /* Prog: prog f (until A8g and G4) or a constant of a rec in a program */

/* ---- the scope ----------------------------------------------------------- */

enum ebind_kind {
    EB_LOCAL,  /* a C variable: a parameter, a let, a var, a loop or arm name */
    EB_BLOCK,  /* a fn-typed parameter: node = its block graph node, frame = its lexical frame */
    EB_NARROW, /* an opt narrowed by if or assert: node = the original local */
};

/* A scope or a statement that gives its data stacks back when control
 * leaves it: one C variable, a bit a stack, declared where the level opens
 * once something inside claims one (level_pop). A binding's stack belongs
 * to its scope, a temporary's to its statement. */
struct level {
    uint32_t var;       /* the variable's number, 0 while nothing has claimed */
    uint32_t at;        /* where in the code its declaration goes */
    uint32_t statement; /* the innermost statement when it opened */
    uint32_t scope;
    uint8_t  root; /* a coroutine root's: co->slots, which its await gives back */
};

struct ebind {
    uint8_t kind;
    uint8_t mutable;     /* EB_LOCAL: a var */
    uint32_t    item;    /* a variable-size local's, for the results that hold it */
    uint8_t     owns;    /* EB_LOCAL: a value holding handles: its scope's exit drops them */
    uint32_t    tok;     /* the name, or 0 when word names it */
    const char* word;    /* "it", a block's implicit parameter */
    uint32_t    type;    /* the declared type; EB_NARROW: the narrowed type */
    uint32_t    frame;   /* the id of the frame it was made in */
    uint32_t    node;    /* EB_BLOCK: its graph node; EB_NARROW: original local */
    uint32_t    lexical; /* EB_BLOCK: the index of the frame the block is written in */
    uint32_t    bdef;    /* EB_BLOCK: the definition and statement it is written in */
    uint32_t    bstmt;
    char        cname[CX_MAX]; /* EB_LOCAL or EB_NARROW: C expression */
    char        mflag[CX_MAX]; /* owns: the C name of its moved flag, "" until declared: set
                                  when the value moved out, so the exit's drop is skipped */
};

/* A frame is where return, break and continue and a name's lookup are
 * resolved: a C function's body, an instance inlined at its call site
 * (one with block parameters), or a block inlined where the callee calls
 * it. A name resolves in its frame and the frame's lexical ancestors: a
 * block sees the scope it is written in, an instance only its own. */
enum eframe_kind { EF_FN, EF_INLINE, EF_BLOCK };

struct eframe {
    uint8_t  kind;
    uint8_t  label_used; /* a return jumped to the end label */
    uint32_t id;         /* unique in the program: the suffix of its C names */
    uint32_t lexical;    /* EF_BLOCK: the frame the block is written in */
    uint32_t gnode;      /* the instance, or the block's graph node: its stacks */
    uint32_t result;     /* the result type */
    uint32_t label;      /* EF_INLINE, EF_BLOCK: the end label's number */
    uint32_t def;        /* the definition whose statements number the messages */
    uint32_t saved_def;  /* the checker's context when the frame was pushed */
    uint32_t saved_stmt;
    uint32_t mark;         /* the scope when it was pushed: what a return drops */
    uint32_t caller;       /* the statement consuming an inlined frame's result */
    uint32_t level;        /* the levels open when it was pushed: what a return leaves */
    char     dest[CX_MAX]; /* EF_INLINE, EF_BLOCK, a coroutine root: where the result goes */
};

/* ---- the output ---------------------------------------------------------- */

struct ebuf {
    char*    s;
    uint32_t len;
    uint32_t max;
    int      overflow;
};

struct emitter {
    struct checker* ck;
    struct stacks*  st;
    struct co*      co;
    struct hasher*  hs;   /* a persistent root's schema hash (lang/croot.c) */
    const char*     path; /* the source file, for the header comment */
    struct ebuf     types;
    struct ebuf     decls;
    struct ebuf     code;
    struct ebuf     frame; /* the fields of the coroutine frame being emitted (lang/cco.c) */
    uint32_t        indent;
    uint8_t         tdone[TYPES_MAX];     /* the type's C declaration was emitted */
    uint8_t         gstate[GNODES_MAX];   /* 0 unseen, 1 queued, 2 emitted, 3 inlined */
    uint32_t        inst_no[GNODES_MAX];  /* an instance's number among its function's */
    uint32_t        inst_total[DEFS_MAX]; /* instances of each function */
    uint32_t        work[GNODES_MAX];     /* instances to emit as C functions */
    uint32_t        work_head;
    uint32_t        work_tail;
    struct ebind    binds[EBINDS_MAX];
    uint32_t        bind_count;
    struct eframe   frames[EFRAMES_MAX];
    uint32_t        frame_count;
    uint32_t        frame_ids;          /* the last frame id given */
    char            slice_base[CX_MAX]; /* header of the last slice indexed, for a nested range */
    uint32_t        temps;              /* per C function */
    uint32_t        labels;
    uint32_t        strings;
    uint32_t        loops;                     /* loops open in the current C function */
    uint32_t     loop_marks[PARSE_DEPTH_MAX];  /* the scope at each open loop: what a break drops */
    uint32_t     loop_levels[PARSE_DEPTH_MAX]; /* the levels open around each loop's body */
    struct level levels[LEVELS_MAX];           /* from 1 */
    uint32_t     level_count;
    uint32_t     statement; /* the innermost of each kind */
    uint32_t     scope;
    uint32_t     kept_call; /* the call whose result's stacks are in g_kept, yet to be owned */
    uint32_t     bind_node; /* the node lang/roots.c keyed the next binding's item by */
    uint32_t     seen[REFUSALS_MAX]; /* hashes of the refusals printed, each once */
    uint8_t      dropfn[TYPES_MAX];  /* g_drop: 1 visiting, 2 declared or defined */
    uint8_t      okfn[TYPES_MAX];    /* its g_ok function (lang/cmsg.c) */
    uint32_t okin[TYPES_MAX];   /* a type holding a link: the root its g_ok was last emitted for */
    uint32_t ats[ATFNS_MAX][2]; /* the g_at functions emitted: a type, a link's target in it */
    uint32_t at_count;
    uint8_t  child_type[TYPES_MAX]; /* payload descriptor emitted */
    uint8_t  checkfn[TYPES_MAX];    /* its g_check function */
    uint8_t  fitsfn[TYPES_MAX];     /* its g_fits function (lang/croot.c) */
    uint8_t  shaped[TYPES_MAX];     /* its layout held to its schema's (lang/croot.c) */
    uint8_t  prog_decl;             /* struct g_prog was emitted */
    uint8_t  slice_decl;            /* struct g_slice and its functions were emitted */
    uint8_t  rt_protos;             /* the runtime's drop prototypes were emitted */
    /* coroutines (lang/cco.c) */
    uint32_t co_root;              /* the root instance being emitted as a state machine, else 0 */
    uint32_t co_state;             /* the last resume point numbered in it */
    uint32_t co_dups;              /* frame fields renamed, since sibling scopes reuse a name */
    uint32_t co_tag[GNODES_MAX];   /* a root's tag in the frames enum, in order of discovery */
    uint32_t co_count;             /* roots numbered; main is 1 */
    uint32_t co_roots[GNODES_MAX]; /* the roots by tag, from index 1 */
    /* A send whose next step is a recv (lang/cco.c send_then): the send's
     * node and the recv's rchan, C, and for a send that ends a turn of
     * for v in r, 1 + the mark of the turn's bindings, else 0; and the
     * body of the innermost for v in r whose end receives from r, with
     * r's C and the mark of its turn's bindings. */
    uint32_t then_send;
    char     then_recv[CX_MAX];
    uint32_t then_turn;
    uint32_t chan_body;
    char     chan_recv[CX_MAX];
    uint32_t chan_mark;
    uint32_t rwork[GNODES_MAX]; /* roots whose coroutine function waits to be emitted */
    uint32_t rwork_head;
    uint32_t rwork_tail;
    uint8_t
        spawned[GNODES_MAX]; /* a root spawn starts: an entry of the binary (lang/crtbedrock.c) */
    uint8_t  argsdone[GNODES_MAX]; /* its arguments' record was declared */
    uint32_t frames_tag; /* the message type of the program's std.display.frames T, 0 for none */
    uint32_t frames_type;
    bool     channel_caps;                /* a Channel message can carry attachments */
    bool     mailbox_grants;              /* a message may carry a raw Mailbox */
    bool     lending;                     /* the current send contains lend */
    bool     prefetch;                    /* the program calls std.mailbox.prefetch */
    uint32_t packet_tag, packet_send_tag; /* std.mailbox.packets: inbound value and byte writer */
    uint32_t control_tag;                 /* local KVR handoff input */
    uint32_t changes_tag;                 /* std.instance.changes, one pending wake */
    uint32_t inputs_tag;                  /* the same of its std.input.events T */
    uint32_t inputs_type;
    uint8_t  cross_open; /* a type being computed met one still open (lang/cmsg.c) */
    uint32_t cross_depth;
    uint8_t  cross[TYPES_MAX];     /* whether a message type crosses cells (lang/cmsg.c) */
    uint32_t cross_bad[TYPES_MAX]; /* the type inside it that does not */
    /* persistent roots (lang/croot.c) */
    uint8_t  spawns;            /* the program has a spawn */
    uint8_t  named[GNODES_MAX]; /* a spawn of it names its cell, which has a table */
    uint8_t  has_assets;        /* the binary requires read-only startup slots */
    uint32_t blob_count;        /* its blob slots, their ids in order (lang/run.c) */
    uint8_t  blobs[BLOBS_MAX][32];
    uint8_t  entry_named;             /* cell_main asks g_entry_named (lang/crtbedrock.c) */
    uint8_t  reach_state[GNODES_MAX]; /* the walk of what reaches a root: 0, 1 open, 2 done */
    uint32_t reach_edge[GNODES_MAX];  /* open: the next edge to follow */
    uint32_t reach_stack[GNODES_MAX]; /* the open nodes */
    /* the coroutine frame's field names, a set (cvar): each one's offset in
     * frame.s, plus one */
    uint32_t co_fields[FRAME_FIELDS_SLOTS];
    /* the program's long names, a set (tok_cstr): a token that spells each */
    uint32_t long_names[LONG_NAMES_SLOTS];
};

/* Late diagnostics used by both build paths. These checks never produce
 * code. They run on a typed instance after stack and coroutine analysis. */
bool build_entry(struct checker* ck);
bool build_global(struct emitter* em, const struct node* node);
bool build_function(struct emitter* em, uint32_t d);
bool build_constant(struct emitter* em, uint32_t d);
void value_conversion(struct emitter* em, uint32_t from, uint32_t to);
bool decode_type(struct emitter* em, uint32_t elem);
bool event_type(struct emitter* em, uint32_t n);
int  transferable(struct emitter* em, uint32_t t, int report);

/* ---- lang/emit.c ------------------------------------------------------- */

/* Emits the C of a checked, clean unit whose stacks pass ran, to out, or
 * with out NULL emits it and writes none, for the refusals alone.
 * Returns the error count, having printed one line per refusal in the
 * format of lang.md section 5. */
uint32_t emit(
    struct emitter* em,
    struct checker* ck,
    struct stacks*  st,
    struct co*      co,
    struct hasher*  hs,
    const char*     path,
    const uint32_t  runtime[3],
    struct out*     out);

void ebuf_printf(struct ebuf* b, const char* fmt, ...); /* into one output region */
void ebuf_put(struct ebuf* b, const char* s);
void eput(struct emitter* em, const char* s);
void eprintf(struct emitter* em, const char* fmt, ...);
void eline(struct emitter* em, const char* fmt, ...); /* indent, text, newline */
void eopen(struct emitter* em);                       /* "{" and in */
void eclose(struct emitter* em);                      /* out and "}" */

/* The C type of t, into buf: "int64_t", "struct T_Item", "g_opt_int". Emits
 * its declaration first when needed. A refused type reports and gives a
 * placeholder. A variable-size type's C type is the struct of its fixed
 * prefix, which lives on a data stack and is reached through a pointer:
 * ctype_val gives that pointer type, the type of a local, a parameter, a
 * temporary or a result of t. */
const char* ctype(struct emitter* em, uint32_t t, char* buf);
const char* ctype_val(struct emitter* em, uint32_t t, char* buf);
int         varsize(struct emitter* em, uint32_t t); /* sized or growable (lang/stacks.c) */
const char* tname(struct emitter* em, uint32_t t, char* buf); /* a name of t's own in C */
int         type_refused(struct emitter* em, uint32_t t);     /* reports, returns whether */
void        refuse(struct emitter* em, int code, const char* kind, const char* fmt, ...);
/* A G name in the emitted C, one for each: the name, or, when it is longer
 * than CWORD_MAX bytes, "_7_" and its first 24 bytes, 7 the number of that
 * long name. No name of the language spells that, since each begins with a
 * letter, and C takes it alone too, as the member a variant is. Decision:
 * short, rather than every buffer a name goes into sized for a whole one.
 * Nothing but the source's size bounds the name of a local, a parameter or
 * a field, and CX_MAX twice as large would be a native stack twice as
 * deep. buf holds CWORD_MAX + 1 bytes. A message shows the token's text
 * (tok_len). */
const char* tok_cstr(struct emitter* em, uint32_t tok, char* buf);
/* A definition's name in the emitted C: tok_cstr's of its bare name, and
 * "2_name" for the second definition of that bare name in the program,
 * which a name of the language never spells either. buf holds CNAME_MAX
 * bytes. */
const char* def_cstr(struct emitter* em, uint32_t d, char* buf);

/* A C variable of type ct (a C type, "int64_t" or "g_vec_int*") named name,
 * with init when given: a local of the current C function, or, inside a
 * coroutine root, a field of its frame assigned here, since a state
 * machine's resume jumps past every local declaration (lang/cco.c). The
 * name to use for it goes into out: name, or "fr->name". */
const char* cvar(struct emitter* em, const char* ct, const char* name, const char* init, char* out);
/* A field "ct name" of the coroutine frame being emitted, which has no
 * field of that name: cvar's, and the result and the parameters of a root
 * (lang/cco.c). */
void frame_field(struct emitter* em, const char* ct, const char* name);
/* A fresh temporary of type t; its name into buf. */
const char* temp_new(struct emitter* em, uint32_t t, char* buf);
/* The same, initialized: "T tN = init;" */
const char* temp_init(struct emitter* em, uint32_t t, const char* init, char* buf);
/* A fresh temporary of the C type ct, "int32_t", "void*"; its name into buf. */
const char* temp_c(struct emitter* em, const char* ct, const char* init, char* buf);
/* The head of a counting loop, "for (int64_t name = init; name < limit;
 * name++) {", with the counter a C local of the loop's own scope, or a frame
 * field inside a coroutine root; the counter's name into out. */
void for_head(struct emitter* em, const char* name, const char* init, const char* limit, char* out);
/* A fresh end label's number. */
uint32_t label_new(struct emitter* em);
/* The message a failed check writes before brk: "<def>:<stmt> <what>". */
void fail_line(struct emitter* em, const char* what);

/* The function of the prelude, the root namespace, with this name; 0 for none. */
uint32_t def_named(struct emitter* em, const char* name);

/* Scopes and frames. */
uint32_t      scope_mark(struct emitter* em);
void          scope_release(struct emitter* em, uint32_t mark);
struct ebind* bind_local(
    struct emitter* em, uint32_t tok, const char* word, uint32_t type, const char* cname);
struct ebind*  bind_block(struct emitter* em, uint32_t tok, uint32_t type, uint32_t block);
void           option_part(struct emitter* em, uint32_t t, const char* base, char* out);
int            ref_payload(const struct emitter* em, uint32_t t);
void           bind_narrow(struct emitter* em, uint32_t b, uint32_t type);
uint32_t       bind_find(struct emitter* em, uint32_t tok);
struct eframe* frame_push(struct emitter* em, uint8_t kind, uint32_t lexical);
void           frame_pop(struct emitter* em);
struct eframe* frame_top(struct emitter* em);
/* The C name of a new local of the current frame. */
const char* local_name(struct emitter* em, uint32_t tok, const char* word, char* buf);
/* The claim of a data stack for the temporary made for node, owned by the
 * current statement, as the C expression of its number, evaluated once. 0
 * when lang/roots.c gave the node no storage. */
int stack_expr(struct emitter* em, uint32_t node, char* out);
/* The same for an item, 0 for none. */
int item_expr(struct emitter* em, uint32_t item, char* out);
/* The claim of a stack that the statement, the scope or, with own not
 * NULL, the C lvalue own gives back. */
void slot_claim(struct emitter* em, int scope, const char* own, char* out);
/* Opens and closes a level. A close only declares its variable; what it
 * holds is given back by levels_leave, on every way out. */
void level_push(struct emitter* em, int statement);
void level_pop(struct emitter* em);
/* The variable of an open level, now used. */
const char* level_var(struct emitter* em, uint32_t level, char* out);
/* Control leaves every level above stop. The stacks that keep names go to
 * the statement to, or with to 0 are left for the caller: in g_kept from a
 * C function, in co->slots from a coroutine root. */
void levels_leave(struct emitter* em, uint32_t stop, const char* keep, uint32_t to);
/* Adds to the mask keep the stacks that a value of type t lies on: its own
 * when it is variable-size, and each such field's of a tuple. */
void        slots_keep(struct emitter* em, uint32_t t, const char* value, const char* keep);
int         result_slots(struct emitter* em, uint32_t t);
const char* tuple_path(struct emitter* em, uint32_t t, const char* value, char* short_value);
void        finish_tuple(struct emitter* em, uint32_t type, const char* value, const char* own);
void        assign_value(
    struct emitter* em, uint32_t type, const char* dst, const char* src, int indirect);
/* Each variable-size field of the tuple at value copied to a stack of its
 * own, given back as slot_claim says. */
void tuple_parts(struct emitter* em, int scope, const char* own, uint32_t type, const char* value);
/* The C function name of an instance. */
const char* inst_name(struct emitter* em, uint32_t g, char* buf);
/* Queues an instance for emission as a C function; its name. */
const char* inst_need(struct emitter* em, uint32_t g, char* buf);
void        hash_literal(const uint8_t hash[32], char out[161]);

/* The instance of a non-generic function of the program, by definition. */
uint32_t inst_of_def(struct emitter* em, uint32_t d);

/* The handles the bindings made since the scope mark from still hold are
 * dropped, newest binding first (lang.md 4, "Handles are single-owner"):
 * a wchan or rchan decrements its channel's count, a task cancels its coroutine,
 * a Memory capability is retired, a value holding handles drops each.
 * A binding whose moved flag is set is skipped: its value moved out. */
void handle_drops(struct emitter* em, uint32_t from);
/* One value of type t dropped: expr is the value, or the pointer to it
 * when ptr is set (a variable-size value). */
void handle_drop(struct emitter* em, uint32_t t, const char* expr, int ptr);
/* The value of n moved out: when n is a binding by name (through try),
 * its moved flag is set so that its scope's exit drops nothing. */
void consume(struct emitter* em, uint32_t n);
/* The moved flag of the binding b, declared and cleared here. */
void flag_declare(struct emitter* em, uint32_t b);
/* The runtime's drop prototypes and g_cap_drop, into the declarations once. */
void need_drop_protos(struct emitter* em);

/* ---- lang/cexpr.c ------------------------------------------------------- */

/* Emits the statements that compute n and writes a C expression naming the
 * value into out, which has no side effects and may be read more than
 * once; for a place it is the place. */
void xemit(struct emitter* em, uint32_t n, char* out);
void xas(struct emitter* em, uint32_t n, uint32_t want, char* out);
void mapped_read(struct emitter* em, uint32_t t, char* place);
void read_into(struct emitter* em, uint32_t t, const char* dst, const char* place);
/* Whether evaluating n, or any of the list n.., may run code that writes
 * what an operand evaluated before it names (lang.md 2, "The order of
 * evaluation"). */
int may_run(struct emitter* em, uint32_t n);
int is_builtin_call(struct emitter* em, uint32_t n, const char* name);
int may_run_list(struct emitter* em, uint32_t n);
/* xemit of an operand evaluated before others: with later_runs, when one
 * of them may run code, its value read into a temporary there. */
void xoperand(struct emitter* em, uint32_t n, int later_runs, char* out);
/* Emits n as a statement whose value, when dest is not NULL, is assigned to
 * dest, a C lvalue of type want, with the conversion want needs. */
void semit(struct emitter* em, uint32_t n, const char* dest, uint32_t want);
/* Every way out of a function's frame, its result in dest: the stacks the
 * result lies on stay claimed for the caller. */
void frame_leave(struct emitter* em, const struct eframe* fr, const char* dest);
/* Finish a lexical scope after its result has been emitted to dest, and
 * close its level. */
void scope_end(struct emitter* em, uint32_t mark, uint32_t site, const char* dest, uint32_t want);
/* The statements of a block, in a scope of their own; the last one into
 * dest. top numbers the statements for messages. */
void emit_stmts(struct emitter* em, uint32_t block, const char* dest, uint32_t want, int top);
/* A loop; with pushed, every call of its body is pushed (lang/ccall.c). */
void emit_loop(struct emitter* em, uint32_t n, int pushed);
/* A local declared and bound: "T v = init; (void)v;". For a variable-size
 * type, init is a pointer to the value copied onto the local's stack. */
void declare_local(
    struct emitter* em, uint32_t tok, const char* word, uint32_t type, const char* init, int mut);
/* The count literals n.. (string literals and string constants) as one
 * static array of bytes, read-only: data names it and len its count. */
void xstr_cat(struct emitter* em, uint32_t n, uint32_t count, char* data, char* len);
/* Converts value s of type from to the type to, with the implicit
 * conversions of lang.md 2, into out. */
void coerce(struct emitter* em, const char* s, uint32_t from, uint32_t to, char* out);
/* A view of an arr, a buffer or a view: its data and length
 * expressions, from its value expression. */
int view_parts(struct emitter* em, const char* s, uint32_t t, char* data, char* len);
/* The value expression of n read through a reference: for a fixed-size
 * value the lvalue, for a variable-size one the pointer; its type into t. */
void through(struct emitter* em, uint32_t n, char* out, uint32_t* t);
/* The lvalue of a value expression: "(*p)" for a variable-size one. */
const char* lvalue(struct emitter* em, const char* s, uint32_t t, char* buf);
/* Item { 1, 0 }, Circle { r }: into dst, an lvalue, when given, else into a
 * temporary named by out. */
void xcons(struct emitter* em, uint32_t n, const char* dst, char* out);
/* xcons in two steps, for a place taken after the values ran: every
 * fixed-size field's temporary name (at most fr->D<id>_t<id>) or 0 into
 * vals, then the stores into dst; 0 from the
 * first when the checker reported the construction. */
int  cons_values(struct emitter* em, uint32_t n, char vals[][CNAME_MAX]);
void cons_store(struct emitter* em, uint32_t n, char vals[][CNAME_MAX], const char* dst);
/* The lvalue of a field or index to assign to, with the field's declared
 * type: a link field as its int32_t. */
void xplace(struct emitter* em, uint32_t n, char* out, uint32_t* decl);
void emit_return(struct emitter* em, uint32_t n);
void emit_fail(struct emitter* em, const char* what);

/* ---- lang/cstack.c ------------------------------------------------------- */

/* Emits n, a variable-size value of type want, into the value at dst, a
 * pointer expression: a construction field by field, a place by a copy, a
 * branch form by building in each branch. */
void vemit(struct emitter* em, uint32_t n, const char* dst, uint32_t want);
/* The empty value of the variable-size type t at dst. */
void vzero(struct emitter* em, uint32_t t, const char* dst);
/* A new variable-size value in a value position: built on the temporary
 * stack lang/stacks.c gave the node; out names the pointer. */
void xnew(struct emitter* em, uint32_t n, char* out);
/* Puts the argument n, at v, on the stack of its caller's copy if it has
 * one (lang/roots.c arg_copied), and leaves the copy's address in v. */
void arg_copy(struct emitter* em, uint32_t n, char* v);

/* A variable-size local on its stack, bound; its pointer name into out.
 * node is what lang/stacks.c keyed its item by. A new holder's top is its
 * caller's to set (held_init), since a root's parameter lies there
 * already. */
void declare_stack_local(
    struct emitter* em, uint32_t tok, const char* word, uint32_t type, uint32_t node, char* out);
/* "g_size_T(p)": the bytes of the value at p. */
void size_expr(struct emitter* em, uint32_t t, const char* p, char* out);
/* "g_copy(dst, src, size)": one value onto another's place; a holder's
 * copy, g_hcopy_T, for a value that keeps slices (lang/stacks.c). */
void copy_line(struct emitter* em, uint32_t t, const char* dst, const char* src);
/* The pointer to the value on stack k, the C expression of its number:
 * at its base, or 8 bytes past it for a holder, whose top is there. */
void stack_ptr(struct emitter* em, uint32_t t, const char* k, char* out);
/* The top of a new holder's elements at p, which it lies at the base of:
 * past it, or a buffer's at its stack's second half (lang/emit.c
 * slice_decl). Nothing for any other type. */
void held_init(struct emitter* em, uint32_t t, const char* p);
/* The slice value v of type vt stored into the slice place at lvalue f of
 * type st: its elements behind the holder's top, or in its 16 bytes. */
void slice_store(struct emitter* em, const char* f, const char* v, uint32_t vt, uint32_t st);
/* The builtins of lang.md 2 and 3 on growable values. */
void xpush(struct emitter* em, uint32_t n, char* out);
void xtrim(struct emitter* em, uint32_t n);
void xmap(struct emitter* em, uint32_t n, char* out);
void xempty(struct emitter* em, uint32_t n, char* out);
/* A reference read from a link field at the lvalue f, as the ref type t;
 * and a reference stored into one. */
void link_read(struct emitter* em, uint32_t t, const char* f, char* out);
void link_write(struct emitter* em, const char* f, const char* v, uint32_t vt);
/* Binds a variable-size value parameter to its caller's value at src, or to
 * a copy on the parameter's own stack where it has one: a task's, the
 * program's and an initializer's call (lang/roots.c params_owned). */
void param_bind(
    struct emitter* em,
    uint32_t        tok,
    const char*     word,
    uint32_t        type,
    uint32_t        node,
    const char*     src);

/* ---- lang/ccall.c ------------------------------------------------------- */

uint32_t replica_control(struct emitter* em);
void     xcall(struct emitter* em, uint32_t n, char* out);
/* A sys call pushed onto the ring without a doorbell. */
void push_emit(struct emitter* em, uint32_t n);
/* The sys op n is a statement of, for a run: its builtin index, or 0. */
uint32_t sys_stmt(struct emitter* em, uint32_t n);
/* A run of pushable sys calls: statements s.. that are pushed and flushed
 * with one doorbell; returns the count taken, 0 when s begins no run. */
uint32_t run_emit(struct emitter* em, uint32_t s, bool keep_last);
/* The body of an instance, inlined or as a C function: parameters bound. */
void emit_body(struct emitter* em, uint32_t g, const char* dest);
/* A block filling a fn-typed parameter, called with args. */
void xblock_call(struct emitter* em, uint32_t b, uint32_t args, char* out);
/* An instance inlined at its call site n: one with block parameters, or one
 * that suspends, whose state machine is the caller's. */
void xinline(struct emitter* em, uint32_t n, uint32_t g, char* out);

/* ---- lang/cco.c ----------------------------------------------------------- */

/* The tag of a coroutine root in the frames enum, numbering and queuing it
 * at the first use; its member name in the frames union into buf. */
uint32_t    root_tag(struct emitter* em, uint32_t g);
const char* root_name(struct emitter* em, uint32_t g, char* buf);
/* One root as a coroutine function: its frame and its state machine. */
void emit_coroutine(struct emitter* em, uint32_t g);
/* A resume point: the state is numbered, the function returns to the
 * scheduler, and the case label after it is where it resumes. */
void suspend_point(struct emitter* em);
/* The forms of lang.md 4. */
void xgo(struct emitter* em, uint32_t n, char* out);
void xspawn(struct emitter* em, uint32_t n, char* out);
void xawait(struct emitter* em, uint32_t n, char* out);
void xchannel(struct emitter* em, uint32_t n, char* out);
void xsend(struct emitter* em, uint32_t n, char* out, int post);
void xrecv(struct emitter* em, uint32_t n, char* out);
void xclone(struct emitter* em, uint32_t n, char* out);
void xdrop(struct emitter* em, uint32_t n);
void emit_select(struct emitter* em, uint32_t n, const char* dest, uint32_t want);
void emit_for_chan(struct emitter* em, uint32_t n);
/* Before statement s of block, last its last: when s is a send, bare or
 * under try, whose next step is a recv, what xsend makes a send_then
 * (em->then_send). */
void send_then(struct emitter* em, uint32_t block, uint32_t s, int last);
/* A recv, a try recv, an await or a try await of a variable-size value
 * built straight into the value at dst (lang.md 4: the rendezvous copy goes
 * into the receiver's binding); 1 when n is one of those, else 0. */
int vemit_co(struct emitter* em, uint32_t n, const char* dst, uint32_t want);
/* The try message of a send or recv: "send on a closed channel". */
void try_fail(struct emitter* em, uint32_t v);

/* ---- lang/cmsg.c ---------------------------------------------------------- */

/* The tag of a message type in the generated table (lang.md 3: the T of a
 * wchan T, an rchan T, decode T, encode or store), from 1; 0 for none. */
uint32_t msg_tag(struct emitter* em, uint32_t t);
uint32_t argument_tag(struct emitter* em, uint32_t t);
/* Whether a value of t crosses a Channel of Bedrock: fixed-size and flat, its
 * handles a wchan, an rchan, a Memory capability or a cell, or an arr of
 * fixed-size elements with no handle, whose length is the message's size.
 * elem gets the element's C size expression for an arr, "" otherwise. When
 * report is set a type that cannot is refused (lang.md 5). */
int msg_bedrock_ok(struct emitter* em, uint32_t t, char* elem, int report);
/* g_check_<tname>(p, n): whether n bytes at p are a value of t (lang.md 3:
 * framing, every tag, every length, every link); emitted once into the
 * declarations; the name into buf. */
const char* check_fn(struct emitter* em, uint32_t t, char* buf);
void        out_check(struct emitter* em, uint32_t t, const char* p, const char* what);
/* The message table, the descriptors and g_msg_ok into the declarations
 * (lang/crt.c, lang/crtbedrock.c). */
void emit_msg_table(struct emitter* em);
/* Byte conversion and message transfer (lang.md 2, "The ABI, generated"). */
void xdecode(struct emitter* em, uint32_t n, char* out, const char* dst);
void pack_message(
    struct emitter* em,
    uint32_t        t,
    const char*     dst,
    const char*     src,
    const char*     size,
    const char*     what);
void xevents(struct emitter* em, uint32_t n, char* out);
void xdisplayinfo(struct emitter* em, uint32_t n, char* out);
void xdisplaymap(struct emitter* em, uint32_t n, char* out);
void xdisplaypresent(struct emitter* em, uint32_t n, char* out);
void xencode(struct emitter* em, uint32_t n, const char* dst); /* into the arr byte at dst */
void xsendraw(struct emitter* em, uint32_t n, char* out);
void xmemcopy(struct emitter* em, uint32_t n, char* out, const char* right);
void xrandombytes(struct emitter* em, uint32_t n, char* out);
void xerasebytes(struct emitter* em, uint32_t n);
void xstore(struct emitter* em, uint32_t n);
void xload(struct emitter* em, uint32_t n, char* out);
void xatomic(struct emitter* em, const char* name, uint32_t n, char* out);
void xsha256(struct emitter* em, uint32_t n, char* out);

/* ---- lang/croot.c ----------------------------------------------------------- */

/* Every persistent root of the program: a fixed-size one's static data,
 * any other's pointer into its object, each one's schema hash, and the
 * load before main that reads their entries and opens or makes the
 * objects, with the table's runtime, into the declarations. Returns how
 * many roots there are, or UINT32_MAX, said, for a fault of the
 * compiler's. */
uint32_t emit_roots(struct emitter* em);
/* commit a b: the roots named written back and made durable (lang.md 3). */
void xchild(struct emitter* em, uint32_t n, uint32_t op, char* out);
void xcommit(struct emitter* em, uint32_t n);
/* Which spawns of the program name their cell (lang.md 4, "Cells"),
 * computed once before anything is emitted, into em->named. */
void roots_named(struct emitter* em);
/* The spawn n of the instance g: 1 and its word into word when it names
 * its cell, the word given or the last word of g's namespace; 0 when it
 * names none; -1, refused, for a word given to a spawn that names none or
 * none to be had. */
void     emit_namespaces(struct emitter* em);
uint32_t roots_bindings(struct emitter* em, uint32_t n, uint32_t g, const char* word);
int      roots_spawn_word(struct emitter* em, uint32_t n, uint32_t g, char* word);

/* ---- lang/crt.c ----------------------------------------------------------- */

/* The generated runtime of a program that uses concurrency, into the
 * declarations after every root is emitted: the frames enum as a union,
 * the table of coroutine records and their frames' lists, the channels,
 * the run queue and the scheduler. */
void emit_runtime(struct emitter* em);

/* ---- lang/crtbedrock.c --------------------------------------------------------- */

/* The runtime's side toward Bedrock: channels across cells, the events of the
 * completion queue and spawn, after the channel operations of lang/crt.c;
 * and g_enter, what a spawned cell runs, after the scheduler. */
void emit_runtime_cells(struct emitter* em);
void emit_runtime_enter(struct emitter* em);

#endif
