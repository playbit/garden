/* lang/emit.h: C emission for the Garden app language (docs/lang_plan.md
 * A4): one C11 file per program against cell/, from the checker's arena
 * and the stacks pass's layouts. lang/emit.c holds the driver, the output
 * buffers, the C types, the function instances, the scopes and the frames;
 * lang/cexpr.c the expressions and statements; lang/ccall.c the calls, the
 * inlining of block-taking instances, the builtins and the sys surface over
 * cell/sys.h. Everything lives in one struct emitter that main.c carves
 * from the arena beside the checker and the stacks, so a compile allocates
 * nothing after it starts.
 *
 * A4 emitted everything fixed-size; A5 adds the variable-size values on
 * their data stacks (lang/cstack.c). Every channel, coroutine, actor,
 * persistent root and raw form is still refused with a diagnostic naming
 * the step that brings it (lang.md 5, E028 to E032). */
#ifndef LANG_EMIT_H
#define LANG_EMIT_H

#include "lang/stacks.h"

/* ---- limits ----------------------------------------------------------- */

#define EMIT_TYPES_MAX (2u << 20)  /* the C types of one program */
#define EMIT_DECLS_MAX (1u << 20)  /* its prototypes and globals */
#define EMIT_CODE_MAX  (13u << 20) /* its functions: the C is at most 16x the source */
#define CX_MAX         256u        /* one C expression, a name or a place */
#define EFRAMES_MAX    256u        /* inlined instances and blocks nested at one point */
#define EBINDS_MAX     SCOPE_MAX   /* bindings visible at one point */
#define REFUSALS_MAX   4096u       /* distinct refusals remembered, so each prints once */

/* ---- the refusals (lang.md 5) ----------------------------------------- */

#define E_COROUTINE \
    28 /* Coroutine: go, await, task, channel, chan, send, recv, close, select (A6) */
#define E_ACTOR      29 /* Actor: spawn, cell, endpoint, sendraw, decode (A7) */
#define E_PERSISTENT 30 /* Persistent: persist (A8) */
#define E_RAW        31 /* Raw: raw fn, asm, at, align, section (A9) */
#define E_UNDEFINED  32 /* Undefined: a function declared without a body is called */

/* ---- the scope ----------------------------------------------------------- */

enum ebind_kind {
    EB_LOCAL,  /* a C variable: a parameter, a let, a var, a loop or arm name */
    EB_BLOCK,  /* a fn-typed parameter: node = the block filling it, frame = its lexical frame */
    EB_NARROW, /* an opt narrowed by if or assert: node = the binding it narrows */
};

struct ebind {
    uint8_t kind;
    uint8_t mutable;     /* EB_LOCAL: a var */
    uint32_t    tok;     /* the name, or 0 when word names it */
    const char* word;    /* "it", a block's implicit parameter */
    uint32_t    type;    /* the declared type; EB_NARROW: the narrowed type */
    uint32_t    frame;   /* the id of the frame it was made in */
    uint32_t    node;    /* EB_BLOCK: the block; EB_NARROW: the binding narrowed */
    uint32_t    lexical; /* EB_BLOCK: the index of the frame the block is written in */
    uint32_t    bdef;    /* EB_BLOCK: the definition and statement it is written in */
    uint32_t    bstmt;
    char        cname[CX_MAX]; /* EB_LOCAL: the C name */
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
    char     dest[CX_MAX]; /* EF_INLINE, EF_BLOCK: where the result goes */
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
    const char*     path; /* the source file, for the header comment */
    struct ebuf     types;
    struct ebuf     decls;
    struct ebuf     code;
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
    uint32_t        frame_ids; /* the last frame id given */
    uint32_t        temps;     /* per C function */
    uint32_t        labels;
    uint32_t        strings;
    uint32_t        loops;              /* loops open in the current C function */
    uint32_t        bind_node;          /* the node lang/roots.c keyed the next binding's item by */
    uint32_t        seen[REFUSALS_MAX]; /* hashes of the refusals printed, each once */
};

/* ---- lang/emit.c ------------------------------------------------------- */

/* Emits the C of a checked, clean unit whose stacks pass ran, to out.
 * Returns the error count, having printed one line per refusal in the
 * format of lang.md section 5. */
uint32_t emit(
    struct emitter* em, struct checker* ck, struct stacks* st, const char* path, FILE* out);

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
const char* tname(struct emitter* em, uint32_t t, char* buf); /* the structural name */
int         type_refused(struct emitter* em, uint32_t t);     /* reports, returns whether */
void        refuse(struct emitter* em, int code, const char* kind, const char* fmt, ...);
const char* tok_cstr(struct emitter* em, uint32_t tok, char* buf); /* the token's text */

/* A fresh temporary of type t, declared on its own line; its name into buf. */
const char* temp_new(struct emitter* em, uint32_t t, char* buf);
/* The same, initialized: "T tN = init;" */
const char* temp_init(struct emitter* em, uint32_t t, const char* init, char* buf);
/* A fresh end label's number. */
uint32_t label_new(struct emitter* em);
/* The message a failed check writes before brk: "<def>:<stmt> <what>". */
void fail_line(struct emitter* em, const char* what);

/* The definition of the unit with this name, 0 for none. */
uint32_t def_named(struct emitter* em, const char* name);

/* Scopes and frames. */
uint32_t      scope_mark(struct emitter* em);
void          scope_release(struct emitter* em, uint32_t mark);
struct ebind* bind_local(
    struct emitter* em, uint32_t tok, const char* word, uint32_t type, const char* cname);
struct ebind*  bind_block(struct emitter* em, uint32_t tok, uint32_t type, uint32_t block);
void           bind_narrow(struct emitter* em, uint32_t b, uint32_t type);
uint32_t       bind_find(struct emitter* em, uint32_t tok);
struct eframe* frame_push(struct emitter* em, uint8_t kind, uint32_t lexical);
void           frame_pop(struct emitter* em);
struct eframe* frame_top(struct emitter* em);
/* The C name of a new local of the current frame. */
const char* local_name(struct emitter* em, uint32_t tok, const char* word, char* buf);
/* The data stack of the current frame's item made for node, absolute, or
 * NO_STACK (lang/stacks.h: a variable-size local, parameter or temporary). */
uint32_t stack_of(struct emitter* em, uint32_t node);
/* The C function name of an instance. */
const char* inst_name(struct emitter* em, uint32_t g, char* buf);
/* Queues an instance for emission as a C function; its name. */
const char* inst_need(struct emitter* em, uint32_t g, char* buf);
/* The instance of a non-generic function of the program, by definition. */
uint32_t inst_of_def(struct emitter* em, uint32_t d);

/* ---- lang/cexpr.c ------------------------------------------------------- */

/* Emits the statements that compute n and writes a C expression naming the
 * value into out, which has no side effects and may be read more than
 * once; for a place it is the place. */
void xemit(struct emitter* em, uint32_t n, char* out);
/* Emits n as a statement whose value, when dest is not NULL, is assigned to
 * dest, a C lvalue of type want, with the conversion want needs. */
void semit(struct emitter* em, uint32_t n, const char* dest, uint32_t want);
/* The statements of a block, in a scope of their own; the last one into
 * dest. top numbers the statements for messages. */
void emit_stmts(struct emitter* em, uint32_t block, const char* dest, uint32_t want, int top);
/* A loop; with pushed, every call of its body is pushed (lang/ccall.c). */
void emit_loop(struct emitter* em, uint32_t n, int pushed);
/* A local declared and bound: "T v = init; (void)v;". For a variable-size
 * type, init is a pointer to the value copied onto the local's stack. */
void declare_local(
    struct emitter* em, uint32_t tok, const char* word, uint32_t type, const char* init, int mut);
/* Converts value s of type from to the type to, with the implicit
 * conversions of lang.md 2, into out. */
void coerce(struct emitter* em, const char* s, uint32_t from, uint32_t to, char* out);
/* A view of a fix, a bound, an arr, a vec or a view: its data and length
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
/* A variable-size local on its stack, bound; its pointer name into out.
 * node is what lang/stacks.c keyed its item by. */
void declare_stack_local(
    struct emitter* em, uint32_t tok, const char* word, uint32_t type, uint32_t node, char* out);
/* "g_size_T(p)": the bytes of the value at p. */
void size_expr(struct emitter* em, uint32_t t, const char* p, char* out);
/* "g_copy(dst, src, size)": one value onto another's place. */
void copy_line(struct emitter* em, uint32_t t, const char* dst, const char* src);
/* The builtins of lang.md 2 and 3 on growable values. */
void xpush(struct emitter* em, uint32_t n, char* out);
void xtrim(struct emitter* em, uint32_t n);
void xmap(struct emitter* em, uint32_t n, char* out);
void xempty(struct emitter* em, uint32_t n, char* out);
/* A reference read from a link field at the lvalue f, as the ref type t;
 * and a reference stored into one. */
void link_read(struct emitter* em, uint32_t t, const char* f, char* out);
void link_write(struct emitter* em, const char* f, const char* v, uint32_t vt);
/* The copy of a value parameter onto its own stack at an instance's entry. */
void param_copy(
    struct emitter* em,
    uint32_t        tok,
    const char*     word,
    uint32_t        type,
    uint32_t        node,
    const char*     src);

/* ---- lang/ccall.c ------------------------------------------------------- */

void xcall(struct emitter* em, uint32_t n, char* out);
/* A sys call pushed onto the ring without a doorbell. */
void push_emit(struct emitter* em, uint32_t n);
/* The sys op n is a statement of, for a run: its builtin index, or 0. */
uint32_t sys_stmt(struct emitter* em, uint32_t n);
/* A run of pushable sys calls: statements s.. that are pushed and flushed
 * with one doorbell; returns the count taken, 0 when s begins no run. */
uint32_t run_emit(struct emitter* em, uint32_t s);
/* The body of an instance, inlined or as a C function: parameters bound. */
void emit_body(struct emitter* em, uint32_t g, const char* dest);
/* A block filling a fn-typed parameter, called with args. */
void xblock_call(struct emitter* em, uint32_t b, uint32_t args, char* out);

#endif
