/* lang/stacks.h: the memory model of the Garden app language, the static
 * half of docs/lang.md section 3 (docs/lang_plan.md A3): which values are
 * fixed-size and which grow, the data stack of every growable value, the
 * root of every reference, the flatness of messages and persistent roots,
 * and the descriptor of each message type. lang/stacks.c runs after check
 * on the checker's arena and reads what it left: the types of every node,
 * the instances and the call graph. Everything lives in one struct stacks
 * that its caller places after the checker (lang/run.c). */
#ifndef LANG_STACKS_H
#define LANG_STACKS_H

#include "lang/check.h"
#include "lib/kvt.h"

struct co; /* lang/co.h: which instances suspend, marked before this pass */

/* ---- limits ----------------------------------------------------------- */

#define STACKS_MAX      64u        /* data stacks of one program (lang.md 3, "Fixed limits") */
#define ITEMS_MAX       (1u << 16) /* variable-size locals and temporaries of all instances */
#define MSGS_MAX        256u       /* message types of one program */
#define CAPS_MAX        16u        /* capability fields of one message type */
#define TINFO_DEPTH_MAX 64u        /* types nested through definitions */
/* The parameters of the instances that shrink through one, a slot each
 * (struct ginfo, shrinks): what each may shrink of what it reaches. The
 * compositor's instances take 36. */
#define SHRINK_SLOTS (1u << 14)

/* A fixed-size persistent root is an entry of the instance's table, the
 * tree of the cell's default store (docs/lang.md 3, "Persistent roots";
 * docs/store.md, "A persistent root's entry"): its key is the root's name,
 * at most a tree's key, and its value a header of ROOT_HEAD bytes, then
 * the root's bytes, at most a tree's value. */
#define ROOT_HEAD      40u
#define ROOT_VALUE_MAX (KVT_VALUE_MAX - ROOT_HEAD)
#define ROOT_KEY_MAX   KVT_KEY_MAX
#define ROOT_SLOTS     (2u * DEFS_MAX) /* the table of keys: half full at most */
/* Any other root is an object of its own (lang/croot.c), a space mapped at
 * a run of the space slots that grows (cell/cell.h, cell_space_run): at
 * most half of CELL_RUNS_MAX so field handles can also register runs.
 * The roots and default store fit one COMMIT, SYS_TX_SPACES_MAX. */
#define ROOT_OBJECTS_MAX 32u

/* ---- the shape of a type ---------------------------------------------- */

enum shape {
    SH_FIXED, /* a compile-time size: scalars, handles, references, recs of these */
    SH_HELD,  /* a compile-time layout and slices' elements behind it: a rec or an arr n T
                 holding a slice (lang.md 3, "Slices"), kept on a data stack */
    SH_SIZED, /* sized at construction, then frozen: arr, packed, anything holding one */
    SH_GROW,  /* grows after construction: buffer T, anything holding one */
};

/* How a copied tuple header reaches storage outside itself. A direct
 * pointer is the sized value of a field; an indirect one sits in a view,
 * another tuple, an option, or another aggregate. */
enum tuple_storage { TUPLE_INLINE, TUPLE_DIRECT, TUPLE_INDIRECT };

struct tinfo {
    uint8_t  state;       /* 0 new, 1 being computed, 2 done */
    uint8_t  shape;       /* enum shape */
    uint8_t  mapped;      /* a map in this program can expose this type */
    uint8_t  plain;       /* a number, or a nonempty record or fixed array of them */
    uint8_t  has_ref;     /* a ref or view at any depth: not flat */
    uint8_t  has_root;    /* has_ref, an in field's view aside: rooted outside the value */
    uint8_t  tuple_root;  /* has_root of what a tuple in it carries, which has_root leaves out */
    uint8_t  has_link;    /* a link not under a buffer or arr: only valid in place */
    uint8_t  any_link;    /* a link at any depth, under a buffer or arr too */
    uint8_t  has_cap;     /* a cap, wchan or rchan at any depth: what Bedrock moves in a message */
    uint8_t  has_chan;    /* a wchan or rchan at any depth: the channel runtime is needed */
    uint8_t  has_handle;  /* a handle at any depth (lang.md 4): moves, drops at scope exit */
    uint8_t  has_obj;     /* owns an object field at any depth */
    uint8_t  has_mapping; /* holds a capability or open child handle that lends a mapping */
    uint8_t  has_slice;   /* a slice at any depth: a holder keeps its elements (lang.md 3) */
    uint8_t  tuple_parts; /* stacks owned by sized fields in a tuple or optional tuple */
    uint8_t  tuple_storage; /* enum tuple_storage: only pointers carried by a tuple */
    uint8_t  has_address;   /* ref or view, excluding owned slice elements */
    uint8_t  has_open;      /* an opened object handle at any depth */
    uint8_t  align;         /* natural alignment, at most 8 bytes */
    uint32_t size;          /* bytes, SH_FIXED only; the layout A4's C must reproduce */
};

/* ---- roots -------------------------------------------------------------- */

/* The root of a reference: what bounds its target's lifetime (lang.md 2,
 * "Binding and references"). Ranked by lifetime: 0 lives for the program,
 * 1 is a parameter, 2 the body's block, deeper blocks deeper, and a
 * temporary one deeper than the block it is made in. */
enum root_kind {
    R_NONE,   /* not a reference, nothing to root */
    R_STATIC, /* static data, a handle, or raw memory */
    R_DEF,    /* id = a global or persistent root */
    R_BIND,   /* id = a binding of the walk: a parameter or local */
    R_TEMP,   /* id = the rank: a value that dies with its statement */
};

struct root {
    uint8_t kind;
    /* R_BIND: 1 + the binding's field it is in, 0 the whole binding;
     * R_TEMP: 1 when it lies on a data stack its statement holds, 0 when
     * it may be a C local of the scope it is made in (lang/roots.c
     * scope_end) */
    uint8_t  field;
    uint32_t id;
};

/* ---- the walk's bindings ------------------------------------------------- */

enum wbind_kind {
    WB_PARAM_REF, /* a ref or view parameter: its target is the caller's */
    WB_PARAM_VAL, /* a value parameter, which lies where its caller has it (arg_borrows) */
    WB_BLOCK,     /* a fn-typed parameter: only called */
    WB_BLOCK_VAL, /* a block's parameter: bind_new makes it a WB_LOCAL without a stack */
    WB_LOCAL,     /* let, var, for, if let, an arm, a case, a block's parameter */
};

struct wbind {
    uint32_t    node; /* declaration or source of this binding */
    uint8_t     kind;
    uint8_t     pinned;   /* a copy of a value that holds links: its links are stale */
    uint8_t     depth;    /* the scope that ends it: its rank as a root */
    uint8_t     param;    /* WB_PARAM_*: the index in the parameter list */
    uint8_t     offered;  /* lend evaluated, still building its message */
    uint8_t     dropped;  /* moved (st->moved) by drop rather than by a move */
    uint8_t     mut;      /* a var: an opt part of it gives its handles up (lang.md 4) */
    uint8_t     rtop;     /* a reference to its root's whole value, not to a part */
    uint8_t     wide;     /* a reference that may reach another root than root */
    uint8_t     bparam;   /* a block's parameter: its target is the block's caller's */
    uint8_t     far;      /* a reference read out of a value: what it reaches is not its root's */
    uint32_t    item;     /* the placement of a value with its own data stack */
    uint32_t    moved_at; /* the statement that moved or dropped it, for the message */
    uint32_t    tok;      /* the name, or 0 when word names it */
    const char* word;
    uint32_t    type;
    uint32_t    stack; /* the stack of a variable-size value, UINT32_MAX for none */
    uint64_t    parts; /* stacks of the sized fields of a tuple binding */
    struct root root;  /* a reference's root; a value's own binding when it holds references */
    struct root lost;  /* a reference's: a C local its join dropped (lang/roots.c join_root) */
};

/* ---- what an instance and a message type come out as --------------------- */

/* One variable-size local or temporary and its stack, relative to the
 * instance's base. A4 reads these per instance. */
struct item {
    uint32_t tok;          /* the name, or 0 for a temporary */
    uint32_t node;         /* the binding's name node, or the temporary's expression */
    uint32_t stack;        /* relative to the instance's base */
    uint32_t next;         /* the instance's next item, 0 at the end */
    uint64_t parts;        /* receiver-owned tuple fields, in increasing stack order */
    uint32_t holds;        /* the results that can escape on this stack */
    uint8_t  copy;         /* an argument its caller copies before the call (arg_borrows) */
    uint8_t  tuple_source; /* a tuple's shallow copy can still point into this stack */
};

/* One result site that still needs the stack after the local goes out
 * of scope. A binding can have different results at different exits. */
struct stack_hold {
    uint32_t site;
    uint32_t next;
};

struct ginfo {
    uint8_t  state;  /* the post-order search: 0 white, 1 gray, 2 black */
    uint8_t  walked; /* items are recorded once per graph node */
    uint8_t  res_static;
    uint8_t  res_wide; /* a returned reference may reach more than one root (join_into) */
    uint8_t  res_far;  /* a returned reference may be read out of a value (part_read) */
    uint32_t res_mask; /* the ref parameters a returned reference may be rooted in */
    uint32_t shrinks;  /* 1 + its first slot of st->shrinks, a slot a parameter; 0 for none */
    uint64_t globals;  /* the globals that can shrink it may shrink, a bit each (shrinkable) */
    uint32_t res_def;  /* the global or persistent root one may be rooted in */
    uint32_t base;     /* the first stack of the instance */
    uint32_t need;     /* how many it uses at once */
    uint8_t  dynamic;  /* reached on a coroutine's own stacks */
    uint8_t  home;     /* reached in main's own cell, not only in one that spawn cell starts */
    uint8_t  task;     /* reached on the stacks of a coroutine that main's own cell starts */
    uint8_t  fixed;    /* also or only reached on the static stacks */
    uint32_t items;    /* head and tail of its item list */
    uint32_t items_tail;
    uint32_t bdef; /* G_BLOCK: the definition and statement the block is written in */
    uint32_t bstmt;
    uint32_t bord; /* G_BLOCK: its number among the blocks of that statement, from 1 */
};

/* The descriptor of a message type: where its capabilities are, in bytes
 * from the start of the value, for Bedrock to move them (lang.md 3, "Messages
 * are flat"). */
struct msg {
    uint32_t type;
    uint32_t ncaps;
    uint32_t caps[CAPS_MAX];
    bool     rights; /* a capability other than a typed Channel end */
};

/* Sparse indices into the syntax tree, shared by all instances in one
 * program. These are optimization budgets. On overflow transferable
 * Channels use Bedrock. Both hash tables stay at most half full. */
#define PLACE_VALUES (1u << 14)
#define PLACE_FIELDS (1u << 13)
struct place_value {
    uint32_t node;
    uint16_t parent;
    uint8_t  rank;
    uint8_t  flags;
};
struct place_field {
    uint32_t field;
    uint16_t base, part;
};
struct placement {
    struct place_value values[PLACE_VALUES];
    uint16_t           index[2 * PLACE_VALUES];
    struct place_field fields[PLACE_FIELDS];
    uint16_t           by_field[2 * PLACE_FIELDS];
    uint16_t           count, nfields;
    bool               uncertain;
};

struct stacks {
    struct placement  placement;
    struct checker*   ck;
    struct tinfo      tinfo[TYPES_MAX];
    struct ginfo      ginfo[GNODES_MAX];
    struct item       items[ITEMS_MAX];
    uint32_t          item_count;
    struct stack_hold holds[ITEMS_MAX];
    uint32_t          hold_count;
    uint64_t          shrinks[SHRINK_SLOTS]; /* per parameter: bit 0 the whole, 1 + i field i */
    uint32_t          shrink_count;
    struct msg        msgs[MSGS_MAX];
    uint32_t          msg_count;
    uint8_t           msg_seen[TYPES_MAX]; /* each message type is checked once */
    uint32_t          order[GNODES_MAX];   /* the graph nodes, callees before callers */
    uint32_t          order_count;
    uint32_t          gstack[GNODES_MAX];     /* the search's explicit stack */
    uint32_t          global_stack[DEFS_MAX]; /* the stack of a global or root, or UINT32_MAX */
    /* 1 + the bit in a summary (struct ginfo, globals) of a global or a
     * persistent root that can shrink: variable-size, which a trim or a
     * whole new value resets, or holding a Memory capability, which a
     * replacement drops; 0 for any other definition. Decision: the 64th
     * and later share the last bit, which only joins what they refuse. */
    uint8_t shrinkable[DEFS_MAX];
    /* Which instances suspend (co_mark), and whether the program starts a
     * coroutine, so that another may run at a suspension point. */
    const struct co* co;
    uint8_t          tuple_part;   /* walking a tuple field which can carry stack storage */
    uint8_t          stored_tuple; /* a binding may keep result pointers past a statement */
    uint32_t         root_slot[ROOT_SLOTS]; /* the roots by their keys' hash, 0 empty */
    uint32_t         root_taken[DEFS_MAX];  /* the slots taken, emptied after the check */
    /* the walk of one instance */
    struct wbind binds[SCOPE_MAX];
    uint32_t     bind_count;
    uint32_t     depth;          /* the scope depth: 1 for parameters, 2 for the body */
    uint32_t     gnode;          /* the graph node whose stacks are being assigned */
    uint32_t     inst;           /* the instance being walked */
    uint32_t     inst_params;    /* its parameter count */
    uint64_t     used;           /* its stacks holding a live value, one bit each */
    uint64_t     temps;          /* those holding a temporary of the current statement */
    uint32_t     need;           /* the highest stack it used, plus one */
    uint32_t     blocks_in_stmt; /* blocks met in the current statement, for their names */
    uint32_t     fn_result;      /* the result type of the instance being walked */
    uint32_t     blk_result;     /* the innermost block argument's, 0 outside one: what a
                                    return without from returns from */
    uint32_t want;               /* the result the value being walked is returned as, for
                                    the parts of two results (lang/roots.c as_borrow) */
    uint32_t bind_stack;         /* a stack taken for the next binding before its value
                                    was walked (walk_let), or NO_STACK */
    uint32_t pre_node;           /* a temporary whose stack was taken before its operands
                                    were walked (lang/roots.c written_first), and that
                                    stack */
    uint32_t        pre_stack;
    struct offers*  offers;                   /* the send whose value is being built */
    uint64_t        reserved[SCOPE_MAX / 64]; /* Memory unavailable until await or drop */
    const uint64_t* loop_reserved;            /* reservations on entry to the innermost loop */
    uint64_t        moved[SCOPE_MAX / 64];    /* the bindings whose handles moved, one bit each */
    uint64_t        lent[SCOPE_MAX / 64]; /* the bindings a reference rooted in went where the walk
                                             loses it, one bit each (lang/roots.c lent_mark) */
    uint64_t held[SCOPE_MAX / 64];        /* those a reference rooted in is an argument of a call
                                             being walked, until it returns (lang/roots.c held_get) */
    uint64_t gheld; /* the globals that can shrink a value evaluated before the rest
                       of its form reaches, a bit each (lang/roots.c global_hold) */
    uint64_t borrowed[SCOPE_MAX / 64];  /* those an earlier operand of a form borrows a handle out
                                           of, a channel, while the later ones are walked: a move
                                           out of one is refused (lang/roots.c borrowed_check) */
    uint64_t wborrowed[SCOPE_MAX / 64]; /* those borrowed because the channel's place may be one
                                           of several, of which a join keeps one: every binding as
                                           long-lived, apart from borrowed's exact ones
                                           (lang/roots.c hold_wide) */
    uint64_t wheld[SCOPE_MAX / 64];     /* those held for the same reason, a channel's, a buffer's
                                           or a value's place, apart from held's exact holds: a
                                           shrink is refused as under held (lang/roots.c hold_wide) */
    uint64_t rebuilt[SCOPE_MAX / 64]; /* those a variable-size place holding handles is reached from
                                         while the part of its assignment's value built after the
                                         old handles are dropped is walked: a use is refused
                                         (lang/roots.c walk_name) */
    uint32_t rebuilt_cons; /* the construction such a value is, whose variable-size fields
                              are that part (walk_cons), or 0 */
    uint32_t rebuilt_bind; /* and the binding its place is reached from */
    uint32_t block_floor;  /* the scope depth of the innermost block argument, 0 outside one:
                              a binding below it is checked at the call that runs the block */
    uint32_t repeat_floor; /* the scope depth of the innermost loop or block argument,
                              0 outside both: a binding below it is their outside */
    uint32_t repeat_node;  /* that loop's or block's node, for E027's word */
    uint8_t  take[AST_NODES_MAX / 8]; /* the fields and elements a move takes, leaving None,
                                         one bit a node (lang/roots.c move_check) */
    uint8_t lend[AST_NODES_MAX / 8];  /* the branches' values a choice used in place lends,
                                         which stay their places' (lang/roots.c lend_mark) */
    /* results */
    uint32_t globals;  /* stacks taken by variable-size globals */
    uint32_t objects;  /* persistent roots that are objects of their own */
    uint32_t count;    /* the program's stack count */
    uint32_t count_at; /* the graph node that reaches the count */
};

/* ---- between lang/stacks.c and lang/roots.c ------------------------------- */

#define NO_STACK    UINT32_MAX /* a binding or item with no stack */
#define E_DISCARDED 13         /* Discarded: a value holding a handle that nothing would drop */
#define E_ROOT      21         /* RootEscapes */
#define E_SHRUNK    22         /* Shrunk */
#define E_LINK      23         /* Link */
#define E_NOTFLAT   24         /* NotFlat */
#define E_SCHEMA    25         /* Schema */
#define E_STACKS    26         /* Stacks */
#define E_MOVED     27         /* Moved: a handle used after it moved (lang.md 4) */
#define E_PERSIST   33         /* Persist: a root with no zero value, too large, or of one key */

struct tinfo* tinfo_get(struct stacks* st, uint32_t t, uint32_t depth);
int           tuple_arg_snapshot(struct stacks* st, uint32_t type, uint32_t next);
int           is_varsize(struct stacks* st, uint32_t t);
int           stack_result_type(struct stacks* st, uint32_t t, int copy);
/* Whether t holds slices that its value keeps (lang.md 3, "Slices"): a
 * holder, a rec or an arr n T (SH_HELD), or a buffer of them or of slices.
 * Its value lies on a data stack, with the top of its elements in the 8
 * bytes before it (lang/cstack.c). */
int slice_message(struct stacks* st, uint32_t t);
int is_holder(struct stacks* st, uint32_t t);
/* Whether a whole new value written over a place of t resets it, which
 * shrinks it: sized and growable values; a holder appends instead. */
int      is_resized(struct stacks* st, uint32_t t);
int      has_ref(struct stacks* st, uint32_t t);
int      has_root(struct stacks* st, uint32_t t);
int      reaches_out(struct stacks* st, uint32_t t);
int      has_link(struct stacks* st, uint32_t t);
int      has_any_link(struct stacks* st, uint32_t t); /* a link at any depth */
int      has_handle(struct stacks* st, uint32_t t);
uint32_t place_root(const struct stacks* st, uint32_t n);
uint32_t consumed_name(const struct stacks* st, uint32_t n);
uint32_t stack_item(const struct stacks* st, uint32_t g, uint32_t node);
/* The item of the copy a caller makes of its argument at node, or 0. */
uint32_t copy_item(const struct stacks* st, uint32_t g, uint32_t node);
int      stack_held(const struct stacks* st, uint32_t item, uint32_t site);
int      is_taken(const struct stacks* st, uint32_t n); /* a part a move takes */
int      is_lent(const struct stacks* st, uint32_t n);  /* a branch's value a choice lends */
void     msg_check(struct stacks* st, uint32_t t);      /* a message type: flat, described */
void     handle_check(struct stacks* st, uint32_t t);   /* a wchan T or rchan T met anywhere */
void     place_join(struct stacks* st, uint32_t a, uint32_t b, uint32_t t);
void     place_field(struct stacks* st, uint32_t base, uint32_t field, uint32_t part, uint32_t t);
void     place_call(struct stacks* st, uint32_t n, uint32_t fn, uint32_t args);
void     place_export(struct stacks* st, uint32_t n);
void     place_expr(struct stacks* st, uint32_t n);
void     place_finish(struct stacks* st);
int      place_private(struct stacks* st, uint32_t n);
uint32_t channel_depth(struct checker* ck, uint32_t n);
void     walk_instance(struct stacks* st, uint32_t g);
void     walk_global(struct stacks* st, uint32_t d); /* a global's initializer, as a store */
/* The report's name of a graph node: "fn f T=int {main:4}", "block main:4.2". */
void report_name(struct stacks* st, struct out* out, uint32_t g);

/* Runs the pass over a checked, clean unit whose suspending instances co
 * marked (co_mark): reports every violation of lang.md section 3 as a
 * diagnostic in the format of lang.md section 5 and returns the error
 * count; when it is zero and out is not NULL, prints the stack report to
 * out (lang.md 5, "The stack report"). */
uint32_t stacks(struct stacks* st, struct checker* ck, const struct co* co, struct out* out);

#endif
