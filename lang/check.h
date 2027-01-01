/* lang/check.h: the checker of the Garden app language (docs/lang_plan.md
 * A2): what the passes after the parser share. lang/names.c holds the
 * definitions of every namespace and the scope chain; lang/resolve.c finds
 * what each name of a definition refers to and, from its roots, the
 * program; lang/types.c interns types and
 * decides what fits what; lang/sys.c holds the sys surface and the
 * builtins; lang/check.c, lang/expr.c and lang/call.c walk the definitions
 * and apply the rules of lang.md sections 2 and 4, printing the
 * diagnostics of section 5.
 * Everything lives in one struct checker that main.c carves from the arena,
 * so a compile allocates nothing after it starts. */
#ifndef LANG_CHECK_H
#define LANG_CHECK_H

#include <stdbool.h>
#include "lang/ast.h"

/* ---- limits ----------------------------------------------------------- */

#define DEFS_MAX  (1u << 16) /* definitions and variants of one unit */
#define NAMES_MAX (1u << 17) /* hash slots: at most half full */
#define TYPES_MAX (1u << 16) /* distinct types of one program */
#define SCOPE_MAX 4096u      /* bindings visible at one point */
/* A block argument can reserve one implicit resolver position per
 * nesting level without adding a checked binding. */
#define POSITIONS_MAX  (SCOPE_MAX + PARSE_DEPTH_MAX)
#define SITES_MAX      4096u                 /* spawns of pinned programs in one program */
#define GNODES_MAX     (1u << 16)            /* function instances and blocks */
#define EDGES_MAX      (1u << 18)            /* calls between them */
#define FRAMES_MAX     (PARSE_DEPTH_MAX + 1) /* a block is a nested expression */
#define FN_VARS_MAX    8u                    /* type variables of one function or type */
#define FN_PARAMS_MAX  32u                   /* parameters of one function */
#define PRINT_ARGS_MAX 32u                   /* arguments of one print, as a call's */
#define FN_BLOCKS_MAX  4u                    /* block parameters of one function */
#define VARIANTS_MAX   256u                  /* variants of one enum, and arms of one match */
#define FIELDS_MAX     256u                  /* fields of one rec or variant */
#define CFIELDS_MAX    (1u << 16)            /* record constants and sourceof digests */
#define SYS_MAX        131u                  /* builtins, lang/sys.c */
#define TYPE_STR_MAX   256u                  /* a type in a message */
/* How deep one instance of a generic type may make another as its fields
 * are typed, "type Grow T = rec next opt link Grow (Box T)": a type whose
 * instances never end is refused here, and no written nest of types comes
 * near it. */
#define TYPE_INST_DEPTH_MAX 32u
/* A spawn's word, without its NUL: cell/sys.h's SYS_SPAWN_WORD_MAX less
 * one, which the emitted C holds it to (lang/cco.c, xspawn). */
#define SPAWN_WORD_MAX 63u
/* A definition's full name: its namespaces, a "." after each, and its name. */
#define DEF_STR_MAX (NS_DEPTH_MAX * (NAME_MAX_BYTES + 1) + NAME_MAX_BYTES + 1)
/* A type, an instance and a local's position fit the 16 bits of their
 * tables per node and per token (checker.ntype, checker.ninst,
 * unit.tok_local). */
_Static_assert(TYPES_MAX - 1u <= UINT16_MAX && GNODES_MAX - 1u <= UINT16_MAX, "16-bit indices");
_Static_assert(POSITIONS_MAX <= UINT16_MAX, "a local's position in 16 bits");

/* ---- types (lang/types.c) --------------------------------------------- */

enum type_kind {
    TY_NONE,  /* 0: no type, or no expectation */
    TY_ERR,   /* the type of what already failed: fits everything, so one error is reported */
    TY_UNIT,  /* no value */
    TY_NEVER, /* return, break, continue, panic: fits everything */
    TY_INT,
    TY_BYTE,
    TY_FLOAT,
    TY_BOOL,
    TY_I8,
    TY_I16,
    TY_I32,
    TY_U16,
    TY_U32,
    TY_U64,
    TY_F32,
    TY_CELL,  /* the kinds up to here are interned first, so a scalar's id is its kind */
    TY_REC,   /* a = the definition */
    TY_ENUM,  /* a = the definition */
    TY_FIX,   /* arr n T: a = element, b = count */
    TY_ARR,   /* arr T: a = element */
    TY_BOUND, /* buffer n T: a = element, b = capacity */
    TY_VEC,   /* buffer T: a = element */
    TY_VIEW,
    TY_SLICE, /* slice T: a = element; str is slice byte (lang.md 3, "Slices") */
    TY_REF,
    TY_LINK,
    TY_OPT,
    TY_PACKED,
    TY_WCHAN,       /* a = element: the sending handle of a channel (lang.md 4) */
    TY_RCHAN,       /* a = element: the receiving handle */
    TY_TASK,        /* a = element; task of a function without a result has TY_UNIT */
    TY_CAP,         /* a = enum cap_kind */
    TY_FN,          /* a = parameter list, b = result list */
    TY_TUPLE,       /* a = list: the two or more results of a function */
    TY_LIST,        /* a = head, b = tail: a cons cell of a type list; 0 is the empty list */
    TY_RANGE,       /* 0..n */
    TY_VAR,         /* a = the variable's index in its function or builtin */
    TY_PROG,        /* a = startup argument type. The value is a 32-byte hash. */
    TY_OBJ,         /* a = payload, a persistent field owning a space by id */
    TY_OPEN,        /* a = payload, a live handle lending a reference to it */
    TY_INT_OPERAND, /* a = conversion target for integer literals and unbound results */
    TY_PROGRAM,     /* cap prog T: a = startup argument type, TY_UNIT for cap prog0 */
    TY_KIND_COUNT
};

enum cap_kind {
    CAP_MEMORY,
    CAP_CHANNEL,
    CAP_ANY,
    CAP_DISPLAY,
    CAP_INPUT,
    CAP_CLIPBOARD,
    CAP_SPACE,
    CAP_MAILBOX,
    CAP_INSTANCE
};

/* A named type, "type Msg = arr byte;" (lang.md 2, "Definitions"), is
 * interned as its structure's kind, a and b with its definition as name,
 * so every pass that switches on a kind sees the structure; only fits,
 * unify, type_str and the scalar's operators read the name. After a clean
 * check the passes that follow it read no name at all (check_structural). */
struct type {
    uint8_t  kind;
    uint8_t  has_var; /* a TY_VAR somewhere inside */
    uint32_t a;
    uint32_t b;
    uint32_t name;  /* a named type's D_TYPE definition; 0 for every other type */
    uint32_t plain; /* type_plain's answer once asked: the type with every name erased */
    uint32_t chain; /* the next type in the same hash bucket */
};

/* ---- definitions and scopes (lang/names.c) ---------------------------- */

enum def_kind { D_NONE, D_TYPE, D_FN, D_GLOBAL, D_PERSIST, D_CONST, D_VARIANT };
enum def_state { DS_NEW, DS_CHECKING, DS_DONE };

struct def {
    uint8_t kind;
    uint8_t state;
    uint8_t builtin;     /* qualified device declaration, index plus one in the builtin table */
    uint8_t nvars;       /* D_FN: type variables: the letters of the signature and the untyped
                            parameters; D_TYPE: the parameters of a generic type */
    uint8_t  rooted;     /* D_FN: an instance with no bindings was made as a root */
    uint8_t  in_prog;    /* in checker.prog; a variant's is its enum's */
    uint8_t  resolved;   /* lang/resolve.c walked it */
    uint8_t  named;      /* D_FN: a prog names it, so it is a program (lang/resolve.c) */
    uint8_t  binary;     /* D_CONST: binary names this digest in the executable closure */
    uint8_t  needs_init; /* D_GLOBAL: zero-filled storage has an undeclared enum tag */
    uint32_t ns;         /* the namespace it is a name of; a variant's is its enum's */
    uint32_t file;       /* the file it is written in */
    uint32_t same;       /* how many definitions earlier in the program have its bare name: the
                            emitted C tells them apart by it (lang/emit.c def_cstr) */
    uint32_t node;       /* the definition node; a variant's N_VARIANT */
    uint32_t bedrock;    /* D_FN: string literal selecting Bedrock, or zero */
    uint32_t owner;      /* D_VARIANT: the enum's definition */
    uint32_t tok;        /* the name */
    uint32_t type;       /* D_TYPE: a named type's structure, 0 for a rec or an enum, whose type is
                            made where it is named (type_of_def); D_GLOBAL, D_PERSIST, D_CONST: the
                            type; D_FN: the TY_FN signature, with TY_VARs; TY_ERR when it failed */
    uint32_t span;       /* D_TYPE: a point's span, the named number that two of it differ by
                            (lang.md 2, "Points"); 0 for every other type */
    uint64_t value;      /* D_CONST: the folded value's bits (lang/const.c): a signed integer or a
                            bool as its int64_t, an unsigned one as its uint64_t, a float as its
                            double; for an arr byte the N_STR node; for a rec the index in
                            checker.cfields of its first field's, its construction the node's b;
                            D_TYPE with parameters: the instance made of it last, a definition,
                            or 0 (lang/check.c type_instance) */
    union {
        uint32_t program_index;     /* D_GLOBAL: position in checker.prog */
        uint32_t vars[FN_VARS_MAX]; /* D_FN: each variable's token: a letter, or the untyped
                                       parameter; D_TYPE with parameters: each one's token */
        /* D_TYPE without parameters: of is 0 for a type as it is written. An
         * instance of a generic type, "Pair int str", is a definition the
         * checker makes (type_instance): the rec or enum with its
         * parameters filled, its fields nodes of its own, so that every
         * pass after the checker reads it as it reads a written type. */
        struct {
            uint32_t of;    /* the generic type's definition */
            uint32_t args;  /* its arguments, a type list; their structures after
                               check_structural */
            uint32_t next;  /* the instance of it made before this one, or 0 */
            uint32_t canon; /* the first instance of it with these arguments' structures:
                               what the code sees for this one (type_plain) */
            uint32_t site;  /* the definition whose check first named it, and */
            uint32_t stmt;  /* the statement: where its layout's errors are said */
            uint32_t depth; /* 1 where a program names it, one more than the instance
                               whose field made it otherwise (TYPE_INST_DEPTH_MAX) */
        } inst;
    };
};

enum bind_kind {
    B_LET,         /* immutable: let, a match or select binding, for, if let */
    B_BLOCK_PARAM, /* a block literal's own parameter: signature only, never a graph node */
    B_VAR,         /* mutable */
    B_PARAM,       /* a function parameter: immutable; a fn-typed one is a block */
    B_NARROW,      /* an opt narrowed by if or assert: node = the binding it narrows */
    B_FIELD, /* an opt field narrowed by if or assert: node = the condition's N_FIELD; no name */
};

struct bind {
    uint32_t    unused_stmt; /* declaration statement until the local is used, otherwise zero */
    uint8_t     kind;
    uint32_t    tok;  /* the name, or the block's token when word names it */
    const char* word; /* a name no token spells: "it", a block's implicit parameter */
    uint32_t    type;
    uint32_t
        node; /* B_NARROW: the index of the narrowed binding; B_FIELD: the field's node in
                 the condition; B_PARAM: the block graph node for a fn-typed parameter, else 0 */
};

/* ---- instances and the call graph (lang/check.c) ---------------------- */

enum gnode_kind { G_FN, G_BLOCK };

struct gnode {
    uint8_t  kind;
    uint8_t  color; /* the cycle search: 0 white, 1 gray, 2 black */
    uint8_t  nblocks;
    uint8_t  checked; /* G_FN: the body was checked, or waits in the worklist */
    uint32_t def;     /* G_FN: the definition; G_BLOCK: the N_BLOCK */
    uint32_t lexical; /* G_BLOCK: the graph node in whose scope the block was written */
    uint32_t bindings[FN_VARS_MAX];
    uint32_t blocks[FN_BLOCKS_MAX]; /* block graph nodes filling the fn-typed parameters */
    uint32_t edges;                 /* head of the edge list */
    uint32_t chain;                 /* the next gnode in the same hash bucket */
    uint32_t init_call;             /* first initializer to call it, including implicit calls */
    uint8_t  init;                  /* called or started by any initializer */
    uint8_t  init_args;             /* called in an initializer or a block of one */
    uint8_t  init_coro;             /* started by an initializer's spawn coro */
    uint8_t  spawns_program;        /* its child may require a name at run time */
    uint32_t reads, writes;         /* storage namespaces reached in this cell */
    uint32_t spawns; /* head of the list of what its body spawns, edges of their own */
};

struct edge {
    uint32_t to;
    uint32_t stmt; /* the statement index of the call, for the Recursion message */
    uint32_t next;
    uint8_t  go; /* spawn coro: the callee runs as a coroutine root, on stacks of its own */
};

enum frame_kind { FR_FN, FR_BLOCK };

/* What return, break and continue refer to: a function body or a block that
 * is a function value. */
struct frame {
    uint8_t   kind;
    uint32_t  result;   /* the result type, a pattern when bindings is set */
    uint32_t* bindings; /* FR_BLOCK: the call's bindings, which the result may bind */
    uint32_t  bind_def; /* FR_BLOCK: the definition whose variables they bind, 0 for a builtin */
    uint32_t  loops;    /* ck->loop_count when the frame was entered */
};

/* ---- the checker -------------------------------------------------------- */

struct program_site {
    uint32_t node, def, stmt, next; /* direct spawn sites, linked by their pinned target */
};

struct checker {
    struct unit* u;
    /* names */
    struct def defs[DEFS_MAX];
    uint32_t   storage_names[32]; /* slot zero is the cell's own table */
    uint32_t   storage_count;
    int        raw_store; /* the program uses its plain store to index private records */
    uint32_t   init_reads, init_writes;
    uint32_t   def_count;
    /* The definitions the checker makes, instances of generic types and
     * their variants, are defs[made_first..DEFS_MAX), taken from the top
     * down: no walk of the unit's definitions, 1 to def_count, meets one. */
    uint32_t made_first;
    uint32_t inst_depth;       /* the depth of the instance whose field is being typed, or 0 */
    uint32_t inst_field_of;    /* and the generic type it is an instance of, for the refusal */
    uint8_t  inst_refused;     /* a type whose instances never end was said: no more are made */
    uint32_t tdef;             /* the generic type whose fields are being resolved: letters are its
                                  parameters */
    uint32_t names[NAMES_MAX]; /* open addressing: a definition index by its namespace and
                                    name, 0 empty */
    /* the program: the roots and what they reach, in the order reached
     * (lang/resolve.c); what is checked and emitted */
    uint32_t prog[DEFS_MAX];
    uint32_t prog_count;
    uint32_t bare[NAMES_MAX];            /* the last definition of the program by its bare name */
    uint8_t  program_hash[DEFS_MAX][32]; /* folded before the executable closure is checked */
    struct program_site* sites;      /* scratch before stacks, only when checking pinned spawns */
    uint32_t             site_count; /* from 1: 0 ends a target's list */
    uint32_t             first_site[DEFS_MAX];
    int                  whole_text; /* all text definitions are roots, including initializers */
    int                  executable; /* prog references have already been checked and hashed */
    uint32_t             root;       /* the program's root function, for build; 0 for none */
    /* types */
    struct type types[TYPES_MAX];
    uint8_t     object_types; /* an object or open handle occurs in this program */
    uint32_t    type_count;
    uint32_t    type_buckets[TYPES_MAX];
    uint32_t    sys_sig[SYS_MAX];  /* the TY_FN of each builtin that has one */
    uint32_t    sys_decl[SYS_MAX]; /* the root or namespace declaration of each builtin, or 0 */
    bool        sys_ready;         /* sys_init ran for this check: sys_sig holds the signatures */
    uint32_t    conflict;          /* unify: the variable bound twice, plus one; 0 for none */
    uint32_t    conflict_with;     /* and the second type it met, a part of the value's */
    uint32_t var_def; /* type_str: the definition whose variables TY_VAR names, 0 for a builtin */
    uint8_t  structural; /* check_structural ran: a named type is made as its structure */
    /* scopes and frames */
    struct bind  outer_scope[SCOPE_MAX];
    struct bind* scope; /* bindings of the current definition */
    uint32_t     scope_len;
    uint8_t      unused_reported[LEX_TOKENS_MAX / 8]; /* once per declaration across instances */
    uint8_t kept[LEX_TOKENS_MAX / 8]; /* by its token, a parameter written through (param_keep) */
    struct frame frames[FRAMES_MAX];
    uint32_t     frame_count;
    uint8_t      loops[PARSE_DEPTH_MAX]; /* one per enclosing loop: whether a break targets it */
    uint32_t     loop_count;
    /* instances and the call graph */
    struct gnode gnodes[GNODES_MAX];
    uint32_t     gnode_count;
    uint32_t     gnode_buckets[GNODES_MAX];
    struct edge  edges[EDGES_MAX];
    uint32_t     edge_count;
    uint32_t     work[GNODES_MAX]; /* instances whose bodies wait to be checked */
    uint32_t     work_head;
    uint32_t     work_tail;
    /* Per node, as last checked: the type of each expression and type node,
     * and the instance a call or spawn node calls. Each is an index
     * below TYPES_MAX or GNODES_MAX, which 16 bits hold. */
    uint16_t ntype[AST_NODES_MAX];
    uint16_t ninst[AST_NODES_MAX];
    /* the context */
    uint32_t def;   /* the definition being checked, for messages */
    uint32_t stmt;  /* its statement index, for messages */
    uint32_t sigfn; /* the function whose signature is being resolved: letters are its variables */
    uint32_t inst;  /* the instance whose body is being checked: letters are its bindings */
    uint32_t gnode; /* where calls are attributed: the instance, or the block being checked */
    uint32_t depth; /* nested definition checks */
    uint32_t chain[PARSE_DEPTH_MAX]; /* the definitions being checked, outermost first: a
                                        constant that meets one of them is a cycle */
    /* the constants of a rec: each one's folded fields, in field order from
     * its def.value (lang/const.c) */
    uint64_t cfields[CFIELDS_MAX];
    uint32_t cfield_count;
    uint32_t source_calls;  /* sourceof sites in this program */
    uint32_t source_fields; /* prefix of cfields kept across executable checks */
    uint32_t errors;
    uint8_t* said; /* the tree's check (lang/run.c): what each definition's errors have come to,
                      enum said; NULL for every other run, which prints them all */
};

/* A definition's errors in the tree's check. Each is printed by the first
 * pass that finds one in it. Later passes count more, and print none. */
enum said {
    SAID_NOTHING,
    SAID_UNUSED, /* only that locals are unused, which puts nothing else in doubt */
    SAID_NOW,
    /* From here on nothing more is said of it in this check: */
    SAID_ELSEWHERE, /* it met what failed in another, so an error can be that one's */
    SAID_BEFORE,    /* an earlier pass or use said its errors */
};

/* ---- lang/check.c ----------------------------------------------------- */

/* Readies the checker for u: its tables empty, its definitions entered
 * (names_build). Returns the error count so far: a name defined twice, a
 * namespace and a definition of one name. The checks after it count on. */
uint32_t check_begin(struct checker* ck, struct unit* u);
uint32_t program_arg(struct checker* ck, uint32_t f);
/* Direct requirements of this executable, one definition per (kind,
 * digest) in discovery order. Returns UINT32_MAX if out is too small. */
uint32_t program_requirements(const struct checker* ck, uint32_t* out, uint32_t capacity);
uint32_t start_arg(const struct checker* ck, uint32_t args);
uint32_t check_program_types(struct checker* ck);
/* Recheck one executable closure using the full graph's resolved names. */
uint32_t check_executable(struct checker* ck, uint32_t root, int whole_text);
/* Checks the program: every definition of checker.prog, in order. Returns
 * the error count, having printed one line per error in the format of
 * lang.md section 5. */
uint32_t check(struct checker* ck);
/* After a clean check, before the passes after it (the stacks, the
 * coroutines, the emitter, the hasher): every type the checker left, on a
 * node, a definition and an instance's bindings, made its structure, and
 * from then on a named type is made as its structure wherever it is named,
 * so that those passes see no name (lang.md 2, "The two hashes": a named
 * type is its structure to the code). */
void check_structural(struct checker* ck);

/* One diagnostic line on the unit's err: E<code> <definition>:<statement>
 * <kind> <details>. */
void check_error(struct checker* ck, int code, const char* kind, const char* fmt, ...);

/* In the tree's check: the definition being checked met what failed in
 * another. Its errors wait until that one is gone. */
void said_elsewhere(struct checker* ck);

/* E007 for a name that resolves to nothing, with what it waits for at the
 * end of its details (lang.md 5): "(pending)" when a definition of the
 * namespace of the definition the line names, or of one under it, can
 * still supply it; "(final)" when none can. */
void check_unresolved(struct checker* ck, bool pending, const char* fmt, ...);

/* Whether a definition of the namespace of the definition being checked can
 * still supply the name of nothing at tok (check_unresolved): it is written
 * with no qualifier and no "@", and it is neither "it", a block's
 * parameter, nor the name of a namespace directly under that namespace,
 * which no definition there may take (E006, E028). A name a block's use
 * binds to a namespace is not told apart here, and reads as pending
 * (lang.md 5). */
bool pending_name(const struct checker* ck, uint32_t tok);

/* The text of a token, for messages: at most 32 characters. */
int         tok_len(const struct checker* ck, uint32_t tok);
const char* tok_text(const struct checker* ck, uint32_t tok);
int         tok_is(const struct checker* ck, uint32_t tok, const char* word);
int         tok_eq(const struct checker* ck, uint32_t a, uint32_t b);

/* The definition's checks: fields of a type, a global's initializer, a
 * function's signature and, for one without variables, its instance. */
void     check_def(struct checker* ck, uint32_t d);
uint32_t fn_sig(struct checker* ck, uint32_t d);
uint32_t field_type(struct checker* ck, uint32_t param);
/* The type of field param of the generic type d as it is written, its
 * parameters variables: what an instance's field is made of, and what a
 * construction's values are unified with (lang/call.c). */
uint32_t field_pattern(struct checker* ck, uint32_t d, uint32_t param);
/* The instance of the generic rec or enum d whose arguments are the type
 * list args, one a parameter and none with a variable: its definition, made
 * when new, or 0, said. */
uint32_t type_instance(struct checker* ck, uint32_t d, uint32_t args);
/* The type of the field of instance inst that copies the generic type's
 * field param: the written type with the instance's arguments filled. What
 * an N_TFILL node resolves to (lang/types.c resolve_type). */
uint32_t type_instance_field(struct checker* ck, uint32_t inst, uint32_t param);
/* The generic type the type definition d is an instance of, or 0. */
uint32_t def_inst_of(const struct checker* ck, uint32_t d);
/* The definition a construction or an arm names, d, as the rec or enum
 * type t has it: of an instance of a generic type the instance's own, whose
 * fields are its fields; d itself of any other type. */
uint32_t def_in_type(const struct checker* ck, uint32_t t, uint32_t d);
uint32_t instance_get(
    struct checker* ck,
    uint32_t        d,
    const uint32_t* bindings,
    const uint32_t* blocks,
    uint32_t        nblocks);
uint32_t block_gnode(struct checker* ck, uint32_t block, uint32_t lexical);
void     persist_named(struct checker* ck, uint32_t d, int write);
uint32_t storage_mask(struct checker* ck, uint32_t tok);

/* ---- lang/shape.c ----------------------------------------------------- */

/* A persistent root's schema, the stored shape of its type t (lib/schema.h),
 * into out, SCHEMA_BYTES_MAX bytes; its length, or 0 when it is longer or
 * deeper than a schema may be, or holds a type no root may have. */
uint32_t shape_write(struct checker* ck, uint32_t t, uint8_t* out);
/* The enum in t that made shape_write return 0 because its explicit tag is
 * of a type other than u32, written over out as shape_write does; 0 when
 * that was not the reason. */
uint32_t shape_refused_tag(struct checker* ck, uint32_t t, uint8_t* out);
void     edge_add(struct checker* ck, uint32_t from, uint32_t to, int go);
void     spawn_add(struct checker* ck, uint32_t from, uint32_t to);
/* A spawn's name, the string literal after its function (lang.md 4,
 * "Cells"): the N_STR node, or 0 when the spawn gives none. */
uint32_t spawn_name_node(const struct checker* ck, uint32_t n);
void     check_instance(struct checker* ck, uint32_t g);

/* ---- lang/expr.c ------------------------------------------------------ */

/* What an expression is as a place: something that can be assigned to or
 * referenced, and whether writing to it is allowed. */
struct place {
    uint32_t bind;     /* the binding at its root, or 0 */
    uint32_t def;      /* the global or persist at its root, or 0 */
    uint8_t  is_place; /* a name, a field, an index, an at */
    uint8_t  writable; /* a var, a global, or reached through a reference */
    uint32_t dep;      /* a deprecated field on its path, a range's too, its node, or 0 */
    uint32_t dep_rec;  /* that field's rec */
    uint32_t made;     /* an in field or the handle one names on its path, or 0 */
    uint32_t made_rec; /* that field's rec */
    uint8_t  slice;    /* reached through a slice, which is never written (lang.md 3) */
};

#define X_ASSIGN_TARGET 16u /* a direct assignment target need not read its binding */
#define X_STMT          1u  /* the value is unused: a bool or opt here is an error */
#define X_TOP           2u  /* a definition's outermost block: its statements are numbered */
#define X_OBJ_PLACE     8u  /* a field projection or an operation on its ownership */
#define X_CONST         4u  /* a constant's construction: its buffer n byte fields take strings */
#define X_READ          32u /* read where it stands, or as a slice: a range here lends nothing */

uint32_t check_expr(
    struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags, struct place* pl);
uint32_t check_stmts(
    struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags, struct place* result);
uint32_t join_types(struct checker* ck, uint32_t a, uint32_t b);
uint32_t read_type(struct checker* ck, uint32_t t);
void     type_error(struct checker* ck, uint32_t expected, uint32_t got);
void     immutable_error(struct checker* ck, const struct place* pl);
/* A write of a place through a field that is not written, said: a
 * deprecated one (E037), or an in field or the handle one names (E014). */
void field_write(struct checker* ck, uint32_t n, const struct place* pl);
/* A value of type t at want, the place pl: an array or a buffer at a view,
 * or at an opt view as its Some, is lent to be written (E037). n is the
 * expression, as for field_write. */
void view_lent(struct checker* ck, uint32_t n, uint32_t want, uint32_t t, const struct place* pl);

/* ---- lang/call.c ------------------------------------------------------ */

/* The field that a construction's argument a gives, of the list fields: a
 * named one's by its name, or 0 for no such name; else the next, *next,
 * which it advances. */
uint32_t given_field(const struct checker* ck, uint32_t fields, uint32_t a, uint32_t* next);

uint32_t check_call(struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags);
uint32_t check_start(struct checker* ck, uint32_t n, int kind); /* kind: NF_SPAWN_* */
uint32_t check_cons(struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags);
/* The arguments of the instance of the generic type g that a place wants,
 * expected, into bindings, through an opt and a packed as a value fits
 * them; nothing when it wants no instance of g. */
void generic_wanted(struct checker* ck, uint32_t g, uint32_t expected, uint32_t* bindings);
/* The instance of g with its parameters as bound, for the construction or
 * the variant named at tok: TY_ERR, said (E011), when one is not bound. */
uint32_t generic_result(struct checker* ck, uint32_t g, uint32_t* bindings, uint32_t tok);
/* The builtin a call names by its head, index plus one, from what the
 * resolver found: a lower word, no local's and no definition's; 0 for any
 * other call. */
uint32_t builtin_of(const struct checker* ck, uint32_t n);
/* print's literal fast path and type-selected prelude calls, shared with emission. */
uint32_t    str_literal_tok(struct checker* ck, uint32_t n);
int         print_is_literal(struct checker* ck, uint32_t args);
const char* print_fn(uint32_t scalar);
uint32_t    print_def(struct checker* ck, const char* name);
uint32_t    count_list(const struct checker* ck, uint32_t n);
uint32_t    count_types(const struct checker* ck, uint32_t l);

/* ---- lang/const.c ----------------------------------------------------- */

/* Checks a constant: its type, a scalar, an arr byte or a rec of what
 * const_field takes, and its value, folded. */
void check_const(struct checker* ck, uint32_t d);
/* A checked constant's value as text, or false and nothing when the check
 * failed or did not come to it. A number is decimal, a string its literal,
 * a rec its fields by name, a prog the full name it starts. Only the value
 * is told, never the type. */
bool const_text(struct checker* ck, uint32_t d, struct out* out);
/* What a field of type t is to a constant of a rec: a scalar, a buffer n
 * byte or a prog T; CF_NONE for any other type, which waits for a constant
 * that needs one. */
enum cfield_kind { CF_NONE, CF_SCALAR, CF_BOUND, CF_PROG };
int const_field(const struct checker* ck, uint32_t t);
/* The value of a backslash escape in a string literal, or -1 for none. */
int str_escape(char c);
/* String literal behind v, directly or through a checked string constant. */
uint32_t str_node(struct checker* ck, uint32_t v);
/* The bytes the string literal at node n denotes, its escapes read: at
 * most max of them written to out, and their count returned, or
 * UINT32_MAX when it holds an escape that is none. */
uint32_t str_decode(const struct checker* ck, uint32_t n, uint8_t* out, uint32_t max);
/* A constant named where one being checked is: the cycle, reported once. */
void const_cycle(struct checker* ck, uint32_t d);
/* A number with a unit, the N_INT or N_DEC at n whose a names a constant
 * (lang.md 2, "Units"): its type, the constant's, or TY_ERR, said. */
uint32_t check_unit(struct checker* ck, uint32_t n);
/* The value of a number with a unit that check_unit passed, as a constant
 * of its type keeps its bits (struct def.value). */
uint64_t unit_bits(struct checker* ck, uint32_t n);
/* The count a literal or a constant names where an arr, a buffer or a
 * channel takes one: 1 to max, else E010 and 0. n is 0 when nothing stands there. */
uint32_t const_count(struct checker* ck, uint32_t n, uint64_t max);
/* Whether the argument n, after arr or buffer where a type is written as
 * an expression, is the count: a literal, or a name the resolver found a
 * constant by. Anything else is the element type (lang.md 2, "Types"),
 * but for what const_miscount takes. */
int const_is_count(struct checker* ck, uint32_t n);
/* Whether the argument n, where const_is_count says no, is a name meant
 * as the count that is none: a lower-case name with no qualifier that is
 * no type word, before an argument that begins a type, a constant being
 * none. No type is such a
 * name, so it is read as the count, which const_count refuses with what a
 * count may be. lang/resolve.c type_run reads the run by the same rule. */
int const_miscount(struct checker* ck, uint32_t n);
/* Whether every value of t has a zero: all-zero bytes that are a value of
 * t (lang.md 3): a number, a bool, an opt, a buffer or an arr without a
 * count, a slice, a prog, a counted arr or packed of one, a rec whose
 * fields all have one, or an enum with a zero-tag variant whose fields all
 * have one. Not a ref, view, link or handle. */
int type_has_zero(struct checker* ck, uint32_t t);
int global_has_zero(struct checker* ck, uint32_t t);

/* ---- lang/names.c ----------------------------------------------------- */

void names_build(struct checker* ck);
/* Room for count definitions the checker makes, taken together so that
 * an enum's variants are the definitions after it: the first's index, or
 * 0, said, when the table is full. */
uint32_t names_made_room(struct checker* ck, uint32_t count);
/* Makes d, of that room, a definition of kind at node with the name, the
 * namespace and the file of the definition like; a variant's owner is its
 * enum. No name finds it. */
void names_made(
    struct checker* ck, uint32_t d, uint8_t kind, uint32_t node, uint32_t like, uint32_t owner);
/* The definition the name at tok refers to as a name of its namespaces,
 * whatever local hides it: what lang/resolve.c found; 0 for none. */
uint32_t names_lookup(struct checker* ck, uint32_t tok);
/* The definition named s in exactly the namespace ns; 0 for none. */
uint32_t names_find(struct checker* ck, uint32_t ns, const char* s, uint32_t len);
/* The definition with the full name s, "tests.hello.main"; 0 for none. */
uint32_t names_full(struct checker* ck, const char* s);
/* The same, or a constructor by its namespace and name. */
uint32_t names_any(struct checker* ck, const char* s);
/* The definition that is the entry named s of namespace ns: what
 * names_find gives, or in the root the declaration of the builtin s, which
 * is an entry of the prelude and among no names (lang/names.c declare).
 * For what reads a tree entry by entry, never for what a name refers to. */
uint32_t names_entry(struct checker* ck, uint32_t ns, const char* s, uint32_t len);
/* The program's blob slots (lang.md 2, "Blobs"): the distinct ids of the blob
 * constants it reaches, in bytewise order. BLOBS_MAX + 1 when there are more. */
uint32_t blob_slots(struct checker* ck, uint8_t ids[BLOBS_MAX][32]);
/* Whether the constant d is a blob, and then its id. */
int const_blob(const struct checker* ck, uint32_t d, uint8_t id[32]);
/* A definition's full name, for the compiler's own messages. */
const char* def_str(const struct checker* ck, uint32_t d, char* buf);
/* strcmp's order of def_str's full names of definitions a and b, without
 * making them: less than, equal to or greater than 0. */
int def_order(const struct checker* ck, uint32_t a, uint32_t b);
/* A persistent root's key in the instance's table (lang.md 3, "Its name"):
 * its name relative to the namespace of the program's root function, or
 * its full name when it lies outside it; DEF_STR_MAX bytes at buf. */
const char* root_key(const struct checker* ck, uint32_t d, char* buf);
/* Whether definition d is the prelude's: a definition of the root
 * namespace that the tree holds, which every program has (src/). */
int      def_is_prelude(const struct checker* ck, uint32_t d);
uint32_t scope_find(struct checker* ck, uint32_t tok);
uint32_t scope_bind(struct checker* ck, uint8_t kind, uint32_t tok, uint32_t type, uint32_t node);
uint32_t scope_bind_word(
    struct checker* ck, uint8_t kind, uint32_t tok, const char* word, uint32_t type);
void     scope_narrow(struct checker* ck, uint32_t bind, uint32_t type);
void     scope_narrow_field(struct checker* ck, uint32_t field, uint32_t type);
uint32_t scope_field_type(struct checker* ck, uint32_t field);
void     scope_pop(struct checker* ck, uint32_t mark);

/* ---- lang/resolve.c --------------------------------------------------- */

/* Adds d to the program, when it is not in it: a root, or what a
 * definition of the program refers to. */
void program_add(struct checker* ck, uint32_t d);
/* Resolves every definition of the program, adding what each refers to,
 * until nothing is added: the program is its roots and what they reach.
 * Reports unresolved qualified names (E007) and declarations without
 * implementations (E032). Fold sourceof in the following pass arena,
 * unused on an executable recheck. Returns nonzero on failure. */
uint32_t program_reach(struct checker* ck, char* passes);
/* Resolves every definition of the unit, for the renderers. */
typedef void (*resolve_edge_fn)(void* arg, uint32_t from, uint32_t to);
void     resolve_all(struct checker* ck, resolve_edge_fn edge, void* arg);
void     resolve_source(struct checker* ck, uint32_t d, resolve_edge_fn edge, void* arg);
uint64_t source_fold_bytes(void);
int      source_fold(struct checker* ck, char* passes);
/* The bound source hash of each named definition of a directory, as sourceof
 * gives it, a line each, or "-" for one that has none. Checks no body. */
void source_roots(struct checker* ck, char* passes, char** names, int count, struct out* out);
/* Resolves d, a builtin's declaration or the type MonoTime, for the
 * builtins' signatures (lang/sys.c sys_init), and adds nothing to the
 * program: no program reaches these by it, and a later walk of d is a
 * whole one. */
void resolve_quiet(struct checker* ck, uint32_t d);

/* ---- lang/read.c ------------------------------------------------------ */

/* Both render into u->out after resolve_all and return 0, or 2 having said
 * that no definition has the name.
 * read_show: the definition with the full name, as fmt renders it; then,
 * after an empty line, every definition it refers to, in the order first
 * referred to: its comment and its head with its full name (lang/ast.h,
 * fmt_head), an empty line around one that has a comment. With columns,
 * not 0, the definition and the heads are laid out to fit them
 * (lang/ast.h, fmt_shown); 0 is the canonical form.
 * read_find: every definition and variant constructor whose full name is
 * name or ends in "." and name, a line each, a definition as its head with
 * its full name. With refs, include the places that refer to each,
 * "name:statement" as a diagnostic writes one. */
int read_show(struct checker* ck, const char* name, uint32_t columns);
int read_find(struct checker* ck, const char* name, bool refs);

/* ---- lang/types.c ----------------------------------------------------- */

void     types_init(struct checker* ck);
uint32_t type_new(struct checker* ck, uint8_t kind, uint32_t a, uint32_t b);
uint32_t type_list(struct checker* ck, const uint32_t* items, uint32_t count);
uint32_t type_of_def(struct checker* ck, uint32_t d);
uint32_t resolve_type(struct checker* ck, uint32_t n);
uint32_t resolve_type_name(struct checker* ck, uint32_t tok);
/* The type the name at tok is with the count types at args as its
 * arguments, "Pair int str": an instance of a generic rec or enum, or with
 * a variable among them the application itself, a pattern. Without
 * arguments it is resolve_type_name of an upper word. */
uint32_t resolve_type_app(struct checker* ck, uint32_t tok, const uint32_t* args, uint32_t count);
/* The generic rec or enum d applied to the count types at args. */
uint32_t type_apply(struct checker* ck, uint32_t d, const uint32_t* args, uint32_t count);
uint32_t resolve_cap_name(struct checker* ck, uint32_t tok);
uint32_t type_through(const struct checker* ck, uint32_t t);
uint32_t type_results(struct checker* ck, uint32_t list);
int      type_is_tag_only(const struct checker* ck, uint32_t t);
uint32_t enum_zero_variant(const struct unit* u, const struct node* body);
uint32_t type_enum_tag(const struct checker* ck, uint32_t t);
int      type_is_integer(uint32_t t);
int      type_is_unsigned(uint32_t t);
int      type_is_float(uint32_t t);
int      type_is_numeric(uint32_t t);
int      type_is_sized(const struct checker* ck, uint32_t t);
int      type_is_reference(const struct checker* ck, uint32_t t);
int      type_borrows(const struct checker* ck, uint32_t t);
int      type_is_bool_or_opt(const struct checker* ck, uint32_t t);
int      type_is_handle(const struct checker* ck, uint32_t t); /* wchan, rchan, task, cap, cell */
int      type_contains(struct checker* ck, uint32_t t, uint8_t kind);
int      type_has_handle(struct checker* ck, uint32_t t); /* one at any depth */
int      type_fits(struct checker* ck, uint32_t from, uint32_t to, int is_place);
int type_unify(struct checker* ck, uint32_t pat, uint32_t actual, uint32_t* bindings, int is_place);
uint32_t    type_subst(struct checker* ck, uint32_t t, const uint32_t* bindings);
const char* type_str(struct checker* ck, uint32_t t, char* buf);
/* Whether the type definition d is a named type: its body a type, not a
 * rec or an enum. */
int type_def_named(const struct checker* ck, uint32_t d);
/* t with every name erased, at every depth: what the code sees. */
uint32_t type_plain(struct checker* ck, uint32_t t);
/* The scalar t is to an operator: a scalar's own id, a named type's of a
 * scalar, or t itself for any other type. */
uint32_t type_scalar(const struct checker* ck, uint32_t t);
/* The span of a point type: the named number two of it differ by, as its
 * definition says, "type MonoTime = point Duration" (lang.md 2, "Points");
 * 0 for a type that is no point. Asked while checking, of types with their
 * names: after a clean check the types are their structures alone. */
uint32_t type_span(const struct checker* ck, uint32_t t);
/* The word a type of this kind is written with, "int", "arr", "buffer", "cap";
 * NULL for a kind no word writes. And a capability kind's, "Memory",
 * NULL for no kind: every kind of enum cap_kind has its word. */
const char* type_word(uint8_t kind);
const char* cap_word(uint32_t kind);
int         type_lendable(const struct type* t);
/* The kind of arr n T or buffer n T, a count before the element type,
 * from TY_ARR or TY_VEC, the kind of the word without one. */
uint8_t type_counted(uint8_t kind);
/* Whether the word at tok is a type word, a scalar's or a constructor's,
 * or str: int, byte, arr, buffer, cap, slice and the others. Its text
 * alone says it. */
int type_word_at(const struct checker* ck, uint32_t tok);

/* ---- lang/sys.c ------------------------------------------------------- */

enum sys_special {
    SB_NONE,
    SB_PRINT,
    SB_PUSH,
    SB_TRIM,
    SB_ERASEBYTES, /* erasebytes dst: explicit erasure of borrowed storage */
    SB_CHANNEL,
    SB_SPLIT,
    SB_DECODE,
    SB_EMPTY,
    SB_LEND,  /* lend m: a loan attachment of send */
    SB_CLONE, /* clone h: a second handle with the same right (lang.md 4) */
    SB_DROP,  /* drop h: the handle's early drop, which ends its binding */
    SB_LOAD,  /* load T bytes off -> T: a number read from bytes (lang.md 2) */
    SB_CONV,  /* int e, u32 e, ...: a number as another width, checked (lang.md 2) */
    SB_NEWOBJ,
    SB_OPENOBJ,
    SB_MOVEOBJ,
    SB_OBJREF,
    SB_COMMIT,      /* commit a b: persistent roots written back, durable (lang.md 3) */
    SB_DISPLAYINFO, /* std.display.info T d -> opt T: the Display's mode and last frame */
    SB_FRAMES,      /* std.display.frames T -> rchan T: the cell's frame events, typed */
    SB_INPUTS,      /* std.input.events T -> rchan T: the cell's input events, typed */
    SB_BEDROCK,
    SB_BINARY,
    SB_PROG,    /* prog f: the program rooted at f, its code hash (docs/source.md 8, 11) */
    SB_SOURCEOF /* sourceof f: the bound source of a named function or type */
};

struct builtin {
    const char* name;
    const char* sig; /* the signature as a declaration writes it, without the names */
    uint8_t     special;
};

/* At the start of a check (check): the signature of each builtin that has
 * one, and the prelude's declarations held to them. */
void sys_init(struct checker* ck);
void sys_check_decl(struct checker* ck, uint32_t i, uint32_t d, uint32_t said);
/* The root type that builtin i's signature names, "MonoTime" for monotime,
 * or NULL: a caller depends on that definition though its text names only
 * the builtin (lang/resolve.c). */
const char* sys_named(uint32_t i);
/* What monotime gives, the type of a select's until deadline: the prelude's
 * MonoTime, an int in a tree without one, TY_ERR where that failed, said. */
uint32_t sys_monotime(struct checker* ck);
/* Whether the bodiless fn named s may stand in the prelude: the name of a
 * builtin that has a signature. Index plus one, or 0. */
uint32_t              sys_declarable(const char* s, uint32_t len);
uint32_t              sys_lookup(const char* s, uint32_t len); /* index plus one, or 0 */
const struct builtin* sys_at(uint32_t i);

#endif
