/* lang/roots.c: the walk of one function instance for the memory model of
 * the Garden app language (docs/lang.md sections 2 and 3, docs/lang_plan.md
 * A3), the other half of lang/stacks.c. It mirrors check_expr's shape
 * (lang/expr.c): one function per node kind, bounded by the tree the parser
 * bounded, reading the type check left on each node, refreshed per generic
 * instance. It assigns every variable-size local and temporary a stack of
 * the instance's own, follows every reference to its root and applies the
 * root, link and shrink rules, and the handle rule of lang.md 4 ("Handles
 * are single-owner"): a value holding a handle moves when its context
 * takes it (a binding, an argument, a construction, a send, a push, a
 * return), the binding it came from is dead after, and a use of it is E027
 * Moved; what it finds is one line each in the format of lang.md section
 * 5. */
#include <string.h>
#include "lang/co.h"
#include "lang/stacks.h"

static const struct node* at(const struct stacks* st, uint32_t n) {
    return &st->ck->u->nodes[n];
}

static const struct type* ty(const struct stacks* st, uint32_t t) {
    return &st->ck->types[t];
}

static uint32_t ntype(const struct stacks* st, uint32_t n) {
    return st->ck->ntype[n];
}

static struct root root_of(uint8_t kind, uint32_t id) {
    struct root r;
    r.kind = kind;
    r.field = 0;
    r.id = id;
    return r;
}

/* Whether a and b reach the same storage: one root, unless they are two
 * fields of one binding. Decision: a root knows the first-level field of
 * its binding it was reached through and nothing deeper, x.two of x.two.a,
 * and a part reached through a var reference is its root's whole, since
 * the reference may be retargeted within it: enough to tell a record's
 * handle from its tables, which is what a program that passes its state
 * by ref holds views across (sys.compositor.rungpu). */
static int root_overlap(struct root a, struct root b) {
    return a.kind == b.kind && a.id == b.id && (a.field == 0 || b.field == 0 || a.field == b.field);
}

static int root_eq(struct root a, struct root b) {
    return a.kind == b.kind && a.id == b.id;
}

/* Whether r is a global or a persistent root that can shrink (struct
 * stacks, shrinkable). It lives for the program, so no scope's exit ends
 * what is rooted in it: a shrink of it anywhere is checked against what
 * may hold a reference into it then, the bindings of the function that
 * shrinks it and those of every function on the way to it (global_note,
 * call_globals). A reference into one is held only where those show
 * it: by a reference binding, an argument or a result, never inside a
 * value, another global or what a ref parameter reaches (store_check,
 * walk_cons, root_join, walk_call_fn; a var reference stays within the
 * root it was bound with, walk_assign). */
static int global_shrinks(const struct stacks* st, struct root r) {
    return r.kind == R_DEF && st->shrinkable[r.id] != 0;
}

static uint64_t global_bit(const struct stacks* st, uint32_t d) {
    return 1ull << (st->shrinkable[d] - 1);
}

/* ref T, view T, opt of those: a reference value (lang/types.c). */
static int is_ref_type(const struct stacks* st, uint32_t t) {
    return type_is_reference(st->ck, t);
}

/* link T or opt link T: a field that stores an offset. */
static int is_link_type(const struct stacks* st, uint32_t t) {
    const struct type* x = ty(st, t);
    if (x->kind == TY_OPT) {
        x = ty(st, x->a);
    }
    return x->kind == TY_LINK;
}

/* Whether a value of type t given to a link field may hold a reference: a
 * reference, or a choice between one and None, which has the field's type. */
static int links(const struct stacks* st, uint32_t t) {
    return is_ref_type(st, t) || is_link_type(st, t);
}

/* Whether a pinned value of type t reads links from the copy it is of: a
 * value that holds one at any depth, a buffer's or an arr's elements' too,
 * or a reference to what does (has_any_link). */
static int holds_links(struct stacks* st, uint32_t t) {
    /* Each wrapper refers to a previously interned type. A reference
     * can reach a stored optional reference before it reaches the copy. */
    const struct type* x = ty(st, t);
    while (x->kind == TY_OPT || x->kind == TY_REF || x->kind == TY_VIEW) {
        t = x->a;
        x = ty(st, t);
    }
    if (t == TY_ERR)
        return 0;
    /* A tuple may also carry a reference into a pinned copy
     * without storing a link itself. */
    const struct tinfo* info = tinfo_get(st, t, 0);
    return info->any_link || (info->tuple_storage == TUPLE_INDIRECT && info->has_address);
}

/* The position of an expression: whether its value, when variable-size and
 * new, needs a temporary stack of its own (P_VALUE) or is built where it
 * goes (P_SINK: a binding's initializer, an assignment's right side, a
 * construction's field, the value pushed or sent). Decision: a function's
 * variable-size result is a value like any other: it is left on a stack
 * of the callee, a local's or a temporary's, and the caller copies it
 * into its own binding, which is what let does with a value. Building it
 * on the caller's stack in place is an optimization for A5 to measure,
 * and changes no count here but the callee's. */
#define P_VALUE 0u
#define P_SINK  1u
#define P_MOVE  2u   /* the context takes the value: a handle in it moves (lang.md 4) */
#define P_KEPT  4u   /* with P_MOVE: what is mapped from the binding's capability stays valid */
#define P_ALONG 8u   /* with P_MOVE: the views rooted in the binding go with it, into an in field */
#define P_STMT  16u  /* statement position (X_STMT): the value is unused (scope_end) */
#define P_TAKEN 32u  /* the form around uses or takes the value (inplace_check) */
#define P_SEND  64u  /* a send's value or a field constructed directly in it */
#define P_PLACE 128u /* a construction stored after locating an assignment or push destination */

/* A later operand cannot await or abandon an attachment before the send.
 * A nested send finishes only its own offers. */
struct offers {
    uint32_t count;
    uint32_t binding[CAPS_MAX];
};

/* What an expression came out as. */
struct xr {
    uint32_t    type;
    uint32_t    decl;     /* the declared type of a place: a link field reads as a ref */
    uint64_t    stacks;   /* possible local stacks behind the value, all bits when unknown */
    uint8_t     is_place; /* a name, a field, an index, an at */
    uint8_t     top;      /* the place is its root's whole value: a field of it is one of its */
    uint8_t     rtop;     /* the reference is to its root's whole value, as top for a place */
    uint8_t     wide;     /* the reference may reach another root than root (join_into) */
    uint8_t     pwide;    /* the place may be another root than place: a copy read in place */
    uint8_t     far;      /* read out of a value, or a part of what such a reference reaches */
    uint8_t     pfar;     /* the place's own storage is: a reference stored there goes far */
    uint8_t     pinned;   /* a copy of a value with links, or a part of one that holds links */
    uint8_t     part;     /* a field or an element: its links may point outside it (part_read) */
    uint32_t    pins;     /* of two results, the pinned ones, a bit each (walk_let) */
    struct root lost;     /* a C local a join dropped, which root does not say (join_root) */
    struct root root;     /* the root a reference, or a value holding references, carries */
    struct root place;    /* the root of the storage the expression denotes */
    struct root link;     /* the root a ref stored into a link field of a construction needs */
};

/* ---- the walk: bindings, scopes and stacks --------------------------------- */

static uint32_t rank_of(const struct stacks* st, struct root r) {
    switch (r.kind) {
        case R_BIND: return st->binds[r.id].depth;
        case R_TEMP: return r.id;
        default:     return 0;
    }
}

static const char* root_name(const struct stacks* st, struct root r, char* buf);

/* The shorter-lived of two roots: what a value holding both is bounded by;
 * two fields of one binding are the binding. A global that can shrink is
 * kept over static data and a global that cannot, which outlive it, and a
 * reference that may be into it or into another root is E021: one root
 * cannot say both, and a shrink of the one it does not say would miss it
 * (global_shrinks). */
static struct root root_join(const struct stacks* st, struct root a, struct root b) {
    if (a.kind == R_NONE) {
        return b;
    }
    if (b.kind == R_NONE) {
        return a;
    }
    if (global_shrinks(st, a) || global_shrinks(st, b)) {
        struct root g = global_shrinks(st, a) ? a : b;
        struct root o = global_shrinks(st, a) ? b : a;
        if (root_eq(g, o) || o.kind == R_STATIC || (o.kind == R_DEF && !global_shrinks(st, o))) {
            return g;
        }
        char x[TYPE_STR_MAX];
        char y[TYPE_STR_MAX];
        check_error(
            st->ck,
            E_ROOT,
            "RootEscapes",
            "%s joined with %s",
            root_name(st, g, x),
            root_name(st, o, y));
    }
    if (a.kind == b.kind && a.id == b.id && a.field != b.field) {
        a.field = 0;
        return a;
    }
    /* A binding and a temporary of one rank: the binding's scope opened
     * inside the statement the temporary dies with, so it ends first. Of
     * two bindings of one rank, one scope's, the fixed-size one, a C local
     * its scope's end refuses (scope_end), over one whose stack it holds.
     * Of two parameters, one passed by value over a reference, whose target
     * is the caller's and may be returned (return_check). */
    if (rank_of(st, a) == rank_of(st, b) && a.kind == R_BIND && b.kind == R_BIND
        && (st->binds[a.id].kind == WB_PARAM_REF) != (st->binds[b.id].kind == WB_PARAM_REF))
    {
        return st->binds[a.id].kind == WB_PARAM_REF ? b : a;
    }
    if (rank_of(st, a) == rank_of(st, b) && b.kind == R_BIND
        && (a.kind == R_TEMP
            || (a.kind == R_BIND && st->binds[a.id].stack != NO_STACK
                && st->binds[b.id].stack == NO_STACK)))
    {
        return b;
    }
    return rank_of(st, b) > rank_of(st, a) ? b : a;
}

/* Whether root r may be a C local, which nothing holds past its scope: a
 * binding with no data stack, or a temporary that is none (struct root,
 * field). */
static int c_local(const struct stacks* st, struct root r) {
    return (r.kind == R_BIND && st->binds[r.id].stack == NO_STACK)
        || (r.kind == R_TEMP && r.field == 0);
}

/* What a join dropped, r, kept in out->lost when it may be a C local:
 * the deepest such, of a binding and a temporary of one rank the binding,
 * which ends first (root_join). The end of its scope refuses the value
 * (scope_end). */
static void lost_note(const struct stacks* st, struct xr* out, struct root r) {
    if (!c_local(st, r)) {
        return;
    }
    uint32_t a = rank_of(st, out->lost);
    uint32_t b = rank_of(st, r);
    if (out->lost.kind == R_NONE || b > a || (b == a && r.kind == R_BIND)) {
        out->lost = r;
    }
}

/* Joins root r into what out reaches. Decision: a join keeps one root,
 * the shortest-lived (root_join), so a reference that may be either of
 * two is held to that one; the other, when it may be a C local, which a
 * scope's end must refuse, is kept in out->lost. */
static void join_root(struct stacks* st, struct xr* out, struct root r) {
    struct root kept = root_join(st, out->root, r);
    if (out->root.kind != R_NONE && r.kind != R_NONE && !root_eq(out->root, r)) {
        lost_note(st, out, root_eq(kept, r) ? out->root : r);
    }
    out->root = kept;
}

static const char* bind_name(const struct stacks* st, uint32_t b, char* buf) {
    const struct wbind* wb = &st->binds[b];
    if (wb->word != NULL) {
        return wb->word;
    }
    int n = tok_len(st->ck, wb->tok);
    memcpy(buf, tok_text(st->ck, wb->tok), (size_t)n);
    buf[n] = 0;
    return buf;
}

static const char* root_name(const struct stacks* st, struct root r, char* buf) {
    switch (r.kind) {
        case R_STATIC: return "static data";
        case R_DEF:    {
            uint32_t tok = st->ck->defs[r.id].tok;
            int      n = tok_len(st->ck, tok);
            memcpy(buf, tok_text(st->ck, tok), (size_t)n);
            buf[n] = 0;
            return buf;
        }
        case R_BIND: return bind_name(st, r.id, buf);
        case R_TEMP: return "a temporary";
        default:     return "nothing";
    }
}

/* A place, rendered for a message: a name, fields and indexes. */
static void place_text(const struct stacks* st, uint32_t n, char* buf, uint32_t depth) {
    const struct node* e = at(st, n);
    if (depth > PARSE_DEPTH_MAX) {
        strcpy(buf, "...");
        return;
    }
    switch (e->kind) {
        case N_NAME: {
            int len = tok_len(st->ck, e->tok);
            memcpy(buf, tok_text(st->ck, e->tok), (size_t)len);
            buf[len] = 0;
            return;
        }
        case N_FIELD:
            place_text(st, e->a, buf, depth + 1);
            if (strlen(buf) + 34 < TYPE_STR_MAX) {
                size_t len = strlen(buf);
                buf[len] = '.';
                memcpy(buf + len + 1, tok_text(st->ck, e->tok), (size_t)tok_len(st->ck, e->tok));
                buf[len + 1 + (size_t)tok_len(st->ck, e->tok)] = 0;
            }
            return;
        case N_INDEX:
            place_text(st, e->a, buf, depth + 1);
            if (strlen(buf) + 3 < TYPE_STR_MAX) {
                strcat(buf, "[]");
            }
            return;
        case N_PREFIX: place_text(st, e->a, buf, depth + 1); return;
        default:       strcpy(buf, "the value"); return;
    }
}

static uint32_t wscope_push(struct stacks* st) {
    st->depth++;
    return st->bind_count;
}

static uint32_t find_bind(const struct stacks* st, uint32_t tok);

/* ---- handles: moves and drops (lang.md 4, "Handles are single-owner") ---- */

static int moved_get(const struct stacks* st, uint32_t b) {
    return (int)((st->moved[b / 64] >> (b % 64)) & 1);
}

static void moved_set(struct stacks* st, uint32_t b, int moved) {
    if (moved) {
        st->moved[b / 64] |= 1ull << (b % 64);
    } else {
        st->moved[b / 64] &= ~(1ull << (b % 64));
    }
}

/* A reference rooted in binding b went where no binding shows it: a
 * store into another root's storage, or into b's own but as a link
 * (store_check), or a wide reference given to a call or a construction. A shrink of b
 * (shrunk_check) finds the bindings that hold a reference rooted in it and cannot find these, so it
 * is refused once one went, and a move that takes the views rooted in b along into an in field
 * likewise. Decision: the mark stays until b's scope ends, whether the holder outlives the shrink
 * or not, since the walk does not follow the value it went into. */
static int lent_get(const struct stacks* st, uint32_t b) {
    return (int)((st->lent[b / 64] >> (b % 64)) & 1);
}

static uint32_t rank_of(const struct stacks* st, struct root r);

/* Root r, and with wide every binding a reference that kept r may reach:
 * each no shorter-lived than r (join_into). */
static void lent_root(struct stacks* st, struct root r, int wide) {
    if (r.kind == R_BIND) {
        st->lent[r.id / 64] |= 1ull << (r.id % 64);
    }
    for (uint32_t b = 1; wide && b < st->bind_count; b++) {
        if (st->binds[b].depth <= rank_of(st, r)) {
            st->lent[b / 64] |= 1ull << (b % 64);
        }
    }
}

static void lent_mark(struct stacks* st, const struct xr* v) {
    lent_root(st, v->root, v->wide);
}

/* A reference rooted in binding b is an argument of a call being walked,
 * or a field of a construction being built (walk_cons): a shrink of b in
 * a later argument or field, or in a call one of those makes, is refused
 * until the call returns. Decision: that is as long as a call
 * holds its arguments, since it stores none where it outlives the call:
 * not in a global (the rank), not in what another parameter reaches
 * (escape_check), not in a coroutine (walk_prefix); its result carries
 * the roots it may hold (call_root). The call's own shrinks are checked
 * against its other arguments one by one (call_shrinks). So is a value
 * evaluated before a later part of its form, and the view a for walks,
 * until hold_end (hold_value, hold_before_place). */
static int held_get(const struct stacks* st, uint32_t b) {
    return (int)((st->held[b / 64] >> (b % 64)) & 1);
}

static void held_set(struct stacks* st, uint32_t b, int held) {
    if (held) {
        st->held[b / 64] |= 1ull << (b % 64);
    } else {
        st->held[b / 64] &= ~(1ull << (b % 64));
    }
}

/* A binding's bit in one of the sets of binding bits, borrowed and
 * rebuilt (lang/stacks.h). */
static int bit_get(const uint64_t* set, uint32_t b) {
    return (int)((set[b / 64] >> (b % 64)) & 1);
}

static void bit_set(uint64_t* set, uint32_t b, int on) {
    if (on) {
        set[b / 64] |= 1ull << (b % 64);
    } else {
        set[b / 64] &= ~(1ull << (b % 64));
    }
}

static const char* def_name(const struct stacks* st, char* buf) {
    uint32_t tok = st->ck->defs[st->ck->def].tok;
    int      n = tok_len(st->ck, tok);
    memcpy(buf, tok_text(st->ck, tok), (size_t)n);
    buf[n] = 0;
    return buf;
}

/* Binding b's handles move out of it, or it is dropped: it is dead from
 * here to the end of its scope, and a use of it is E027. Decision: a
 * binding of the loop's outside moved inside the loop's body is refused,
 * since the next iteration would find it dead; the body binds its own.
 * Decision: so is one of a block argument's outside moved inside the
 * block, whose callee may call it any number of times (walk_block_arg).
 * Decision: a move by return, which leaves the body for good, is refused
 * there too: the walk does not tell it from a move that stays. */
static void borrowed_check(struct stacks* st, uint32_t b, uint32_t n);

static void consume(struct stacks* st, uint32_t b, int dropped) {
    struct wbind* wb = &st->binds[b];
    char          name[TYPE_STR_MAX];
    if (!dropped) {
        borrowed_check(st, b, 0); /* a drop is a shrink, which held refuses */
    }
    if (st->repeat_floor != 0 && wb->depth < st->repeat_floor) {
        check_error(
            st->ck,
            E_MOVED,
            "Moved",
            "%s %s in %s",
            bind_name(st, b, name),
            dropped ? "dropped" : "moved",
            at(st, st->repeat_node)->kind == N_BLOCK ? "a block" : "a loop");
    }
    moved_set(st, b, 1);
    wb->moved_at = st->ck->stmt;
    wb->dropped = (uint8_t)dropped;
}

/* The innermost name of a place: x of x.f[i]; 0 when there is none. */
uint32_t place_root(const struct stacks* st, uint32_t n) {
    /* Postfix fields and indices need no nested parser invocation. */
    for (uint32_t depth = 0; depth < st->ck->u->node_count; depth++) {
        const struct node* e = at(st, n);
        if (e->kind == N_NAME) {
            return n;
        }
        if (e->kind != N_FIELD && e->kind != N_INDEX && e->kind != N_PREFIX) {
            return 0;
        }
        n = e->a;
    }
    return 0;
}

/* Whether the name r, a place's innermost, is a global rather than a
 * binding (walk_assign); a persistent root holds no handle. */
static int place_global(const struct stacks* st, uint32_t r) {
    uint32_t d = find_bind(st, at(st, r)->tok) == 0 ? names_lookup(st->ck, at(st, r)->tok) : 0;
    return d != 0 && st->ck->defs[d].kind == D_GLOBAL;
}

int is_taken(const struct stacks* st, uint32_t n) {
    return (st->take[n / 8] >> (n % 8)) & 1;
}

int is_lent(const struct stacks* st, uint32_t n) {
    return (st->lend[n / 8] >> (n % 8)) & 1;
}

/* The value of n is taken by its context (P_MOVE): a handle in it moves.
 * A whole binding moves and is consumed; a part of a value (a field, an
 * element, a global) cannot, since the rest would go on holding the
 * handle: clone it. Decision (lang.md 4, "Handles are single-owner"): an
 * opt part, of a var or of what a reference reaches, can: the move takes
 * its value and leaves None, and the rest stays its binding's (is_taken,
 * read by the emitter). Anything else is a value of its own, which the
 * context now owns. Decision: a binding that owns a child mapping or Memory capability
 * and moves takes what is rooted in it along, as its drop does
 * (shrunk_check): the view mapped from it dangles once the capability is
 * another holder's to drop, and at once when it leaves the cell, where Bedrock
 * removes the mapping (docs/mailbox.md 5). Nothing is rooted in any other
 * handle, so their moves are checked for nothing. Two moves keep the view
 * alive and are let through (P_KEPT): the gift of sendraw, since a clone
 * goes and the giver's capability and mapping stay, and a function's
 * result, since every reference of the function is gone at its return:
 * neither a call it made nor a coroutine it started holds one
 * (held_get, walk_prefix).
 * A third takes the views along (P_ALONG): a construction's move into
 * the handle field an in field names, whose view goes with it into the
 * record (walk_cons), and every view rooted in the binding is dead after. */
static void shrunk_check(struct stacks* st, const struct xr* xs, uint32_t n, int along);
static void shrink_note(struct stacks* st, struct root r);
static void as_borrow(struct stacks* st, uint32_t want, struct xr* v);

/* A move out of binding b, of its part n or of the whole when n is 0,
 * while an earlier operand of the form borrows a handle out of b, a
 * send's channel read before its value (lang.md 2, "The order of
 * evaluation"): the operand would use the handle moved. Decision:
 * refused for any part of b, an element of a buffer too, which an index
 * alone would tell apart; and for b in st->wborrowed, which the channel
 * may be read from as far as the walk knows (hold_wide). */
static void borrowed_check(struct stacks* st, uint32_t b, uint32_t n) {
    char buf[TYPE_STR_MAX];
    char name[TYPE_STR_MAX];
    if (!bit_get(st->borrowed, b)) {
        if (bit_get(st->wborrowed, b)) {
            buf[0] = 0;
            if (n != 0) {
                place_text(st, n, buf, 0);
            }
            check_error(
                st->ck,
                E_MOVED,
                "Moved",
                "%s%s%s while its form uses a handle from a place that may be one of several, "
                "which holds every binding as long-lived",
                buf,
                n != 0 ? " out of " : "",
                bind_name(st, b, name));
        }
        return;
    }
    bind_name(st, b, name);
    if (n == 0) {
        check_error(
            st->ck, E_MOVED, "Moved", "%s, which its form uses as a handle after this", name);
        return;
    }
    place_text(st, n, buf, 0);
    check_error(
        st->ck, E_MOVED, "Moved", "%s out of %s, whose handle its form uses after this", buf, name);
}

/* A borrowed binding that a place may reach, or 0. */
static uint32_t borrowed_place(const struct stacks* st, const struct xr* pl) {
    if (pl->place.kind != R_BIND)
        return 0;
    uint32_t r = pl->place.id;
    if (bit_get(st->borrowed, r) || bit_get(st->wborrowed, r))
        return r;
    /* Bound: the bindings visible, at most SCOPE_MAX. */
    for (uint32_t b = 1; pl->wide && b < st->bind_count; b++) {
        if (st->binds[b].depth <= rank_of(st, pl->place)
            && (bit_get(st->borrowed, b) || bit_get(st->wborrowed, b)))
            return b;
    }
    return 0;
}

/* An assignment over place n, pl, which holds a handle, or what a
 * reference reaches written through it (not a retarget of the reference,
 * which its caller leaves out): the emitter drops the old handle before
 * it stores the new one (lang/cexpr.c emit_assign), so while an earlier
 * operand of an enclosing form borrows a handle out of the place's
 * binding, a send's channel read before its value, the operand would use
 * the handle dropped, as after a move out of it (borrowed_check, whose
 * Decision it shares: any part of the binding). A place that may be one
 * of several (join_into) may be any binding as long-lived: refused when
 * one is borrowed. A global's handle is held as a channel but borrowed by
 * no record here: a write over it, in the form or by a call, is refused
 * as a shrink of the global (walk_assign, global_note); a place reached
 * through a reference read out of
 * another binding's value is rooted in that binding (part_read), which no
 * hold names; a callee's write through a ref parameter is a shrink in
 * its summary (walk_assign, shrink_note), which call_shrinks refuses as
 * one, and one through a block's ref parameter is seen by nothing. */
static void assigned_check(struct stacks* st, const struct xr* pl, uint32_t n) {
    char buf[TYPE_STR_MAX];
    char name[TYPE_STR_MAX];
    if (pl->type == TY_ERR || !has_handle(st, type_through(st->ck, pl->type)))
        return;
    uint32_t held = borrowed_place(st, pl);
    if (held == 0) {
        return;
    }
    place_text(st, n, buf, 0);
    bind_name(st, held, name);
    if (pl->wide) {
        check_error(
            st->ck,
            E_MOVED,
            "Moved",
            "%s assigned over, a place that may be one of several, while its form uses a "
            "handle that may be in %s after this",
            buf,
            name);
    } else if (!bit_get(st->borrowed, held)) {
        check_error(
            st->ck,
            E_MOVED,
            "Moved",
            "%s assigned over while its form uses a handle from a place that may be one of "
            "several, which holds every binding as long-lived",
            buf);
    } else if (pl->top) { /* the binding's whole value, by its name or a reference to it */
        check_error(
            st->ck,
            E_MOVED,
            "Moved",
            "%s assigned over, which drops the handle its form uses after this",
            buf);
    } else {
        check_error(
            st->ck,
            E_MOVED,
            "Moved",
            "%s assigned over, in %s, whose handle its form uses after this",
            buf,
            name);
    }
}

static void move_check(struct stacks* st, uint32_t n, uint32_t pos, const struct xr* out) {
    char buf[TYPE_STR_MAX];
    char root[TYPE_STR_MAX];
    if (out->type == TY_ERR || !has_handle(st, out->type)) {
        return;
    }
    uint32_t m = n;
    while (at(st, m)->kind == N_PREFIX && st->ck->u->toks[at(st, m)->tok].kind == T_TRY) {
        m = at(st, m)->a;
    }
    const struct node* e = at(st, m);
    if (e->kind == N_NAME) {
        if (st->ck->u->toks[e->tok].kind == T_UPPER) {
            return; /* a variant without fields holds nothing */
        }
        uint32_t b = find_bind(st, e->tok);
        if (b != 0) {
            if (!(pos & P_KEPT) && tinfo_get(st, out->type, 0)->has_mapping) {
                shrunk_check(st, out, m, (pos & P_ALONG) != 0);
            }
            consume(st, b, 0);
            return;
        }
        place_text(st, m, buf, 0);
        check_error(st->ck, E_MOVED, "Moved", "%s is a global", buf);
        return;
    }
    if (e->kind == N_FIELD || e->kind == N_INDEX) {
        uint32_t r = place_root(st, m);
        uint32_t b = r != 0 && at(st, r)->kind == N_NAME ? find_bind(st, at(st, r)->tok) : 0;
        int      opt = ty(st, out->type)->kind == TY_OPT && !is_varsize(st, out->type);
        place_text(st, m, buf, 0);
        if (r != 0) {
            place_text(st, r, root, 0);
        } else {
            strcpy(root, "a value");
        }
        /* Decision: a part is taken where it may be assigned: of a var, or
         * through a reference (a ref or a view), which writes go through
         * whatever binding holds it (lang.md 2, "References are
         * read-write") */
        if (opt && b != 0 && (st->binds[b].mut || is_ref_type(st, st->binds[b].type))) {
            uint32_t held = borrowed_place(st, out);
            if (held != 0 && held != b && out->wide) {
                check_error(
                    st->ck,
                    E_MOVED,
                    "Moved",
                    "%s may take a handle out of %s, which its form uses after this",
                    buf,
                    bind_name(st, held, root));
            } else {
                borrowed_check(st, held ? held : b, m);
            }
            if (out->far
                || (tinfo_get(st, out->type, 0)->has_mapping && (!(pos & P_KEPT) || out->wide)))
                shrunk_check(st, out, m, 0);
            else
                shrink_note(st, out->place); /* the caller loses the handle in this place */
            st->take[m / 8] |= (uint8_t)(1u << (m % 8));
            return;
        }
        if (opt && b != 0) {
            check_error(st->ck, E_MOVED, "Moved", "%s is part of %s, which is no var", buf, root);
            return;
        }
        check_error(st->ck, E_MOVED, "Moved", "%s is part of %s", buf, root);
    }
}

/* Ends a scope: its bindings go, and the stacks of their values with them. */
static void wscope_pop(struct stacks* st, uint32_t mark) {
    for (uint32_t b = mark; b < st->bind_count; b++) {
        if (st->binds[b].stack != NO_STACK) {
            st->used &= ~(1ull << st->binds[b].stack);
        }
        st->used &= ~st->binds[b].parts;
        moved_set(st, b, 0);
        bit_set(st->reserved, b, 0);
        st->lent[b / 64] &= ~(1ull << (b % 64));
        held_set(st, b, 0);
        bit_set(st->borrowed, b, 0);
        bit_set(st->wborrowed, b, 0);
        bit_set(st->wheld, b, 0);
        bit_set(st->rebuilt, b, 0);
    }
    st->bind_count = mark;
    st->depth--;
}

/* Each alternative starts from the same moves and temporary stack slots.
 * After the choice, a later operand must respect every possible result. */
struct branches {
    uint64_t moved[SCOPE_MAX / 64];
    uint64_t moved_after[SCOPE_MAX / 64];
    uint64_t reserved[SCOPE_MAX / 64];
    uint64_t reserved_after[SCOPE_MAX / 64];
    uint64_t temps;
    uint64_t temps_after;
};

static void branches_begin(const struct stacks* st, struct branches* b) {
    memcpy(b->moved, st->moved, sizeof b->moved);
    memcpy(b->moved_after, st->moved, sizeof b->moved_after);
    memcpy(b->reserved, st->reserved, sizeof b->reserved);
    memset(b->reserved_after, 0, sizeof b->reserved_after);
    b->temps = st->temps;
    b->temps_after = 0;
}

static void branch_end(struct stacks* st, struct branches* b) {
    for (uint32_t i = 0; i < SCOPE_MAX / 64; i++) {
        b->moved_after[i] |= st->moved[i];
        st->moved[i] = b->moved[i];
        b->reserved_after[i] |= st->reserved[i];
        st->reserved[i] = b->reserved[i];
    }
    b->temps_after |= st->temps;
    st->used &= ~(st->temps & ~b->temps);
    st->temps = b->temps;
}

static void branches_join(struct stacks* st, const struct branches* b) {
    for (uint32_t i = 0; i < SCOPE_MAX / 64; i++) {
        st->moved[i] |= b->moved_after[i];
        st->reserved[i] = b->reserved_after[i];
    }
    st->used |= b->temps_after;
    st->temps |= b->temps_after;
}

static uint32_t find_bind(const struct stacks* st, uint32_t tok) {
    if (st->ck->u->toks[tok].qual) {
        return 0; /* scene.put: never a local */
    }
    for (uint32_t i = st->bind_count; i > 1; i--) {
        const struct wbind* b = &st->binds[i - 1];
        if (b->word != NULL ? tok_is(st->ck, tok, b->word) : tok_eq(st->ck, b->tok, tok)) {
            return i - 1;
        }
    }
    return 0;
}

static uint32_t node_item(const struct stacks* st, uint32_t g, uint32_t node, int copy) {
    for (uint32_t i = st->ginfo[g].items; i != 0; i = st->items[i].next) {
        if (st->items[i].node == node && st->items[i].stack != NO_STACK
            && st->items[i].copy == copy)
        {
            return i;
        }
    }
    return 0;
}

uint32_t stack_item(const struct stacks* st, uint32_t g, uint32_t node) {
    return node_item(st, g, node, 0);
}

uint32_t copy_item(const struct stacks* st, uint32_t g, uint32_t node) {
    return node_item(st, g, node, 1);
}

uint32_t bind_item(const struct stacks* st, uint32_t g, uint32_t node) {
    uint32_t found = 0;
    for (uint32_t i = st->ginfo[g].items; i != 0; i = st->items[i].next) {
        if (st->items[i].node == node && !st->items[i].copy
            && (found == 0 || st->items[i].tok != 0))
        {
            found = i;
        }
    }
    return found;
}

int stack_held(const struct stacks* st, uint32_t item, uint32_t site) {
    if (st->items[item].holds == UINT32_MAX) {
        return 1;
    }
    for (uint32_t h = st->items[item].holds; h; h = st->holds[h].next) {
        if (st->holds[h].site == site) {
            return 1;
        }
    }
    return 0;
}

static void stack_hold(struct stacks* st, uint32_t item, uint32_t site) {
    if (item && st->tuple_part) {
        st->items[item].tuple_source = 1;
    }
    if (!item || stack_held(st, item, site)) {
        return;
    }
    if (st->hold_count == ITEMS_MAX) {
        /* This table only shortens ownership. Keep this buffer through
         * any result when its sites no longer fit the compiler's table. */
        st->items[item].holds = UINT32_MAX;
        return;
    }
    uint32_t h = st->hold_count++;
    st->holds[h] = (struct stack_hold){ .site = site, .next = st->items[item].holds };
    st->items[item].holds = h;
}

/* One item of the current graph node: a local or a temporary on stack s. */
static uint32_t item_add(
    struct stacks* st, uint32_t tok, uint32_t node, uint32_t s, uint64_t parts) {
    struct ginfo* gi = &st->ginfo[st->gnode];
    if (gi->walked) {
        return stack_item(st, st->gnode, node); /* an already walked block */
    }
    if (st->item_count == ITEMS_MAX) {
        check_error(st->ck, 4, "Limit", "more than %u variable-size values", ITEMS_MAX);
        return 0;
    }
    uint32_t     i = st->item_count++;
    struct item* it = &st->items[i];
    it->tok = tok;
    it->node = node;
    it->stack = s;
    it->parts = parts;
    it->next = 0;
    it->holds = 0;
    it->tuple_source = 0;
    it->copy = 0;
    if (gi->items == 0) {
        gi->items = i;
    } else {
        st->items[gi->items_tail].next = i;
    }
    gi->items_tail = i;
    return i;
}

/* The lowest stack of the current graph node with no live value on it:
 * the one a new variable-size value is built on. Decision: every
 * variable-size local and temporary has a stack of its own while it is
 * live, the sized ones too, so that any of them can be assigned a new
 * value of another size by resetting its stack. */
static uint32_t stack_take(struct stacks* st, int temp) {
    uint32_t s = 0;
    while (s < STACKS_MAX && (st->used >> s) & 1) {
        s++;
    }
    if (s == STACKS_MAX) {
        check_error(
            st->ck, E_STACKS, "Stacks", "more than %u data stacks live at once", STACKS_MAX);
        return NO_STACK;
    }
    st->used |= 1ull << s;
    if (temp) {
        st->temps |= 1ull << s;
    }
    if (s + 1 > st->need) {
        st->need = s + 1;
    }
    return s;
}

/* Each variable-size field in a tuple needs an ordinary data stack when
 * its header is saved. Lowest slot first gives copying a stable field order. */
static uint64_t tuple_take(struct stacks* st, uint32_t type, int temp) {
    uint64_t parts = 0;
    uint32_t count = tinfo_get(st, type, 0)->tuple_parts;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t s = stack_take(st, temp);
        if (s == NO_STACK) {
            break; /* stack_take reported the limit */
        }
        parts |= 1ull << s;
    }
    return parts;
}

/* A later expression may change an earlier by-value tuple argument
 * before spawn coro copies it into the child. Literal and name reads cannot. */
int tuple_arg_snapshot(struct stacks* st, uint32_t type, uint32_t next) {
    if (!tinfo_get(st, type, 0)->tuple_parts) {
        return 0;
    }
    for (; next; next = at(st, next)->next) {
        switch (at(st, next)->kind) {
            case N_INT:
            case N_DEC:
            case N_STR:
            case N_BOOL:
            case N_NAME: break;
            default:     return 1;
        }
    }
    return 0;
}

/* A synchronous call reads its parameters from the caller's temporaries.
 * Its body, or a later argument, may write through another reference. A
 * spawn coro copies arguments to its own frame once all of them are evaluated. */
static void tuple_operands(
    struct stacks* st, uint32_t args, uint32_t list, const uint32_t* bindings, int call) {
    for (uint32_t a = args, l = list; a && l; a = at(st, a)->next, l = ty(st, l)->b) {
        uint32_t t = ty(st, l)->a;
        if (bindings) {
            t = type_subst(st->ck, t, bindings);
        }
        if (call ? tinfo_get(st, t, 0)->tuple_parts != 0
                 : tuple_arg_snapshot(st, t, at(st, a)->next))
        {
            item_add(st, 0, a, NO_STACK, tuple_take(st, t, 1));
        }
    }
}

/* Whether the body of the value parameter named at tok writes it through a
 * view (lang/expr.c param_keep). */
static bool param_kept(const struct stacks* st, uint32_t tok) {
    return (st->ck->kept[tok / 8] >> (tok % 8) & 1) != 0;
}

/* Whether the function g copies its variable-size parameters at entry. A
 * task outlives the call that starts it, the program has no caller and an
 * initializer no stack for a copy (walk_global). For any other function and
 * for a block the caller decides, once for each argument (arg_copied). */
static bool params_owned(const struct stacks* st, uint32_t g) {
    const struct gnode* gn = &st->ck->gnodes[g];
    return gn->kind == G_FN && (st->co->root[g] || gn->init_args || gn->def == st->ck->root);
}

/* Binds a name in the current scope. A reference aliases: its root is the
 * value's, and it is pinned when what it reaches is. A value is on a stack
 * of its own when it is variable-size. Decision: a value that holds
 * references is a root of its own, since a reference read out of it is
 * bounded by it (conservatively: by its contents' roots, which outlive it
 * by the store rule), and a copy of a value that holds links, made by
 * let, var, for, an arm or a parameter from a place or from a part of a
 * value, is pinned: its links are offsets from where they were, so they
 * are not read from it and it goes nowhere. */
static uint32_t bind_new(
    struct stacks*   st,
    uint8_t          kind,
    uint32_t         tok,
    const char*      word,
    uint32_t         node,
    uint32_t         type,
    const struct xr* v) {
    if (st->bind_count == SCOPE_MAX) {
        check_error(st->ck, 4, "Limit", "more than %u bindings", SCOPE_MAX);
        return 0;
    }
    uint32_t      b = st->bind_count++;
    struct wbind* wb = &st->binds[b];
    memset(wb, 0, sizeof *wb);
    /* a parameter's value stays on its caller's stack (arg_copied) */
    int lent = kind == WB_BLOCK_VAL || (kind == WB_PARAM_VAL && !params_owned(st, st->gnode));
    if (kind == WB_BLOCK_VAL) {
        kind = WB_LOCAL;
    }
    wb->node = node;
    wb->kind = kind;
    wb->tok = tok;
    wb->word = word;
    wb->type = type;
    wb->depth = (uint8_t)st->depth;
    wb->stack = NO_STACK;
    if ((kind == WB_LOCAL || (kind == WB_PARAM_VAL && st->co->root[st->gnode]))
        && tinfo_get(st, type, 0)->tuple_parts)
    {
        wb->parts = tuple_take(st, type, 0);
        wb->item = item_add(st, tok, node, NO_STACK, wb->parts);
    }
    /* Bindings own their sized fields, but a borrowed field may still
     * point to a buffer. Conservatively retain candidate sources when
     * the program binds a tuple that carries stack pointers. */
    st->stored_tuple |= tinfo_get(st, type, 0)->tuple_storage != TUPLE_INLINE;
    moved_set(st, b, 0);
    bit_set(st->reserved, b, 0);
    st->lent[b / 64] &= ~(1ull << (b % 64));
    held_set(st, b, 0);
    bit_set(st->borrowed, b, 0);
    bit_set(st->wborrowed, b, 0);
    bit_set(st->wheld, b, 0);
    bit_set(st->rebuilt, b, 0);
    if (kind == WB_PARAM_REF || is_ref_type(st, type)) {
        tinfo_get(st, type, 0); /* a slice's element is held to its rules (lang/stacks.c) */
        wb->root = v != NULL ? v->root : root_of(R_BIND, b);
        wb->rtop = v != NULL ? v->rtop : 1;
        wb->wide = v != NULL ? v->wide : 0;
        wb->far = v != NULL ? v->far : 0;
        wb->pinned = v != NULL && v->pinned && holds_links(st, type);
        wb->lost = v != NULL ? v->lost : root_of(R_NONE, 0);
        return b;
    }
    if (v != NULL) {
        wb->pinned = (v->pinned && holds_links(st, type)) || (v->part && has_any_link(st, type))
                  || (v->is_place && has_link(st, type));
    } else if (kind == WB_PARAM_VAL) {
        wb->pinned = has_link(st, type);
    }
    /* A local tagged wrapper owns its storage. A reference read out
     * of it is bounded by the container, as for a record field. */
    wb->far = type_borrows(st->ck, type);
    wb->root = has_root(st, type) ? root_of(R_BIND, b) : root_of(R_NONE, 0);
    if (is_varsize(st, type) && type != TY_ERR && !lent) {
        wb->stack = st->bind_stack != NO_STACK ? st->bind_stack : stack_take(st, 0);
        wb->item = item_add(st, tok, node, wb->stack, 0);
    }
    st->bind_stack = NO_STACK;
    return b;
}

/* ---- the root rules --------------------------------------------------------- */

/* Whether a copy of v, made where v goes (stored, pushed, sent, put in a
 * construction or returned), holds links that point nowhere: v is pinned,
 * or v is a part of a value that holds links, whose links may point
 * outside it. Decision: a value's whole is copied with its links, since
 * they point into the value itself (store_check: a link is stored only
 * within its root) and the value is contiguous (lang.md 3); a part is
 * not, whatever its links point at, and nothing relocates them. A value
 * given where a reference is wanted is no copy (as_borrow). */
static int copy_pinned(struct stacks* st, const struct xr* v) {
    return v->pinned || (v->part && has_any_link(st, v->type));
}

/* A reference (or a value holding one) bound or stored at a destination
 * whose root outlives the reference's: the reference escapes. Decision:
 * the caller's storage, what a parameter reaches, a ref's or a value's
 * through a reference it holds, a block's parameter or a block's result,
 * is stored no reference rooted in a binding, though the parameters rank
 * alike, but as a link (store_check): one rooted in another argument, or
 * in a part of this one, may dangle when the caller drops that argument
 * or shrinks that part, and the caller is not told, since a call holds
 * its arguments only until it returns (held_get). A reference within a
 * pool is a link. */
static void escape_check(
    struct stacks* st, struct root dest, const struct xr* v, const char* where) {
    if (v->root.kind == R_NONE || v->root.kind == R_STATIC || v->root.kind == R_DEF) {
        return;
    }
    if (dest.kind == R_BIND && v->root.kind == R_BIND
        && (st->binds[dest.id].kind != WB_LOCAL || st->binds[dest.id].bparam))
    {
        char buf[TYPE_STR_MAX];
        check_error(st->ck, E_ROOT, "RootEscapes", "%s -> %s", root_name(st, v->root, buf), where);
        return;
    }
    if (rank_of(st, dest) < rank_of(st, v->root)) {
        char buf[TYPE_STR_MAX];
        check_error(st->ck, E_ROOT, "RootEscapes", "%s -> %s", root_name(st, v->root, buf), where);
    }
}

/* A value stored where "where" is, whose storage is rooted at dest and
 * declared as decl: a pinned copy, or a part that holds links, goes
 * nowhere (copy_pinned); a reference into a link field, and a
 * construction holding one, must share the destination's root; a
 * reference into a global that can shrink goes into no storage
 * (global_shrinks); anything else must not outlive the destination, and
 * a reference goes through no wide destination, which may be another
 * root: a join's (join_into), or what a reference read out of a value
 * reaches (part_read). A reference stored anywhere but a binding is lent,
 * since no binding shows it: into another root's storage, and into its
 * own root's but as a link, an offset whose target lies in the same
 * array, which goes with it. A reference made from the storage, ref x.f
 * or map x.m, stored into it would dangle once that part shrinks. */
static void store_check(
    struct stacks*   st,
    struct root      dest,
    int              wide,
    uint32_t         decl,
    const struct xr* v,
    const char*      what,
    const char*      where) {
    char x[TYPE_STR_MAX];
    char y[TYPE_STR_MAX];
    if (ty(st, decl)->kind == TY_SLICE) {
        return; /* a slice stored is its elements copied behind the holder (lang.md 3) */
    }
    struct xr b = *v;
    as_borrow(st, decl, &b); /* an arr into a view field is a view of the arr */
    v = &b;
    if (!root_eq(dest, v->root) || !is_link_type(st, decl) || v->wide) {
        lent_mark(st, v);
    }
    if (wide && (v->root.kind == R_BIND || v->root.kind == R_TEMP)) {
        check_error(st->ck, E_ROOT, "RootEscapes", "%s -> %s", root_name(st, v->root, x), where);
        return;
    }
    if (copy_pinned(st, v)) {
        check_error(
            st->ck,
            E_LINK,
            "Link",
            "%s is a copy of %s, which holds links",
            what,
            type_str(st->ck, v->type, x));
        return;
    }
    if (v->link.kind != R_NONE && !root_eq(v->link, dest)) {
        check_error(
            st->ck,
            E_LINK,
            "Link",
            "a link into %s is stored in %s",
            root_name(st, v->link, x),
            where);
        return;
    }
    if (global_shrinks(st, v->root) && !is_link_type(st, decl)) {
        check_error(st->ck, E_ROOT, "RootEscapes", "%s -> %s", root_name(st, v->root, x), where);
        return;
    }
    if (is_link_type(st, decl) && links(st, v->type) && v->root.kind != R_NONE) {
        if (v->wide) {
            check_error(st->ck, E_LINK, "Link", "%s may be in another root than %s", what, where);
            return;
        }
        if (!root_eq(v->root, dest)) {
            check_error(
                st->ck,
                E_LINK,
                "Link",
                "%s is in %s, not %s",
                what,
                root_name(st, v->root, x),
                root_name(st, dest, y));
        }
        return;
    }
    escape_check(st, dest, v, where);
}

/* A value leaving the function: returned, or a block's result. A reference
 * may be rooted in a ref parameter (the caller's), static data or a
 * definition, never in a local or a temporary. floor is the depth a block's
 * own bindings start at, 0 for a function. Decision: a block's result may
 * be rooted in what encloses the block but not in the block's own
 * parameters, and no result carries a link, since the caller would have
 * to resolve it against a storage the callee cannot name, nor is a pinned
 * copy or a part that holds links (copy_pinned): so a call's result that
 * holds links is a whole value, whose links point into it. A result that
 * may reach more than one root (join_into) kept only one of them: it may
 * be rooted in any ref parameter, and a call's result is wide (call_root). */
/* A result of the instance being walked that may be a reference into
 * global d, which can shrink: rooted in d, so that a call's result is
 * (call_root). One beside a reference rooted in a parameter, or in
 * another such global, would be rooted in that alone and lose d, as a
 * join would (root_join): E021. */
static void result_global(struct stacks* st, struct ginfo* gi, uint32_t d) {
    char x[TYPE_STR_MAX];
    char y[TYPE_STR_MAX];
    root_name(st, root_of(R_DEF, d), x);
    if (global_shrinks(st, root_of(R_DEF, gi->res_def)) && gi->res_def != d) {
        check_error(
            st->ck,
            E_ROOT,
            "RootEscapes",
            "%s joined with %s",
            x,
            root_name(st, root_of(R_DEF, gi->res_def), y));
    }
    for (uint32_t b = 1; gi->res_mask != 0 && b < st->bind_count; b++) {
        const struct wbind* wb = &st->binds[b];
        if (wb->kind == WB_PARAM_REF && wb->param < 32 && ((gi->res_mask >> wb->param) & 1)) {
            check_error(st->ck, E_ROOT, "RootEscapes", "%s joined with %s", x, bind_name(st, b, y));
            break;
        }
    }
    gi->res_def = d;
}

/* A join keeps only one root, so a possible result at a wide join holds
 * every local which could have supplied its pointer. */
static void hold_result_root(struct stacks* st, struct root root, int wide, uint32_t site) {
    if (wide) {
        for (uint32_t b = 1; b < st->bind_count; b++) {
            stack_hold(st, st->binds[b].item, site);
        }
    } else if (root.kind == R_BIND) {
        stack_hold(st, st->binds[root.id].item, site);
    }
}

/* A variable-size result is passed by pointer, including each such part
 * of a tuple. Record the local whose storage the caller must finish reading. */
static void result_place(struct stacks* st, const struct xr* v, uint32_t site) {
    if (st->co->conc && is_varsize(st, v->type)) {
        hold_result_root(st, v->place, v->wide, site);
    }
}

static void return_check(
    struct stacks* st, const struct xr* v, uint32_t floor, uint32_t site, const char* what) {
    result_place(st, v, site);
    char x[TYPE_STR_MAX];
    char y[TYPE_STR_MAX];
    if (copy_pinned(st, v)) {
        check_error(
            st->ck,
            E_LINK,
            "Link",
            "%s is a copy of %s, which holds links",
            what,
            type_str(st->ck, v->type, x));
        return;
    }
    if (v->link.kind != R_NONE) {
        check_error(
            st->ck, E_LINK, "Link", "%s holds a link into %s", what, root_name(st, v->link, x));
        return;
    }
    struct ginfo* gi = &st->ginfo[st->gnode];
    if (floor == 0 && v->wide) {
        gi->res_wide = 1;
    }
    if (floor == 0 && v->far) {
        gi->res_far = 1; /* the call's result is far too (call_root) */
    }
    switch (v->root.kind) {
        case R_NONE: return;
        case R_STATIC:
            if (floor == 0) {
                gi->res_static = 1;
            }
            return;
        case R_DEF:
            if (floor != 0) {
                /* a block's result is rooted in its parameter where it is
                 * called (walk_call_block), which a shrink of the global
                 * there would miss (global_shrinks) */
                if (global_shrinks(st, v->root)) {
                    check_error(
                        st->ck, E_ROOT, "RootEscapes", "%s -> %s", root_name(st, v->root, x), what);
                }
                return;
            }
            if (global_shrinks(st, v->root)) {
                result_global(st, gi, v->root.id);
            } else if (
                !global_shrinks(st, root_of(R_DEF, gi->res_def))
                && (gi->res_def == 0 || st->ck->defs[v->root.id].kind == D_GLOBAL))
            {
                gi->res_def = v->root.id;
            }
            return;
        case R_BIND: {
            const struct wbind* wb = &st->binds[v->root.id];
            if (floor == 0 && wb->kind == WB_PARAM_REF) {
                if (global_shrinks(st, root_of(R_DEF, gi->res_def))) {
                    check_error(
                        st->ck,
                        E_ROOT,
                        "RootEscapes",
                        "%s joined with %s",
                        root_name(st, root_of(R_DEF, gi->res_def), x),
                        bind_name(st, v->root.id, y));
                }
                gi->res_mask |= 1u << wb->param;
                /* a join kept one root: the result may be any parameter's */
                for (uint32_t b = 1; v->wide && b < st->bind_count; b++) {
                    if (st->binds[b].kind == WB_PARAM_REF && st->binds[b].param < 32) {
                        gi->res_mask |= 1u << st->binds[b].param;
                    }
                }
                return;
            }
            if (floor != 0 && wb->depth < floor) {
                return; /* the enclosing function's: it outlives the block's call */
            }
            break;
        }
        default: break;
    }
    check_error(st->ck, E_ROOT, "RootEscapes", "%s -> %s", root_name(st, v->root, x), what);
}

/* What instance st->inst shrinks of what its ref parameter reaches, the
 * place r: noted in its summary, which a call of it makes at its
 * arguments (call_shrinks), as if the caller had written it. Bit 0 is the
 * whole, bit 1 + i field i of a record. Decision: the summary is per
 * first-level field, the precision of a root (root_overlap). */
static void shrink_note(struct stacks* st, struct root r) {
    if (r.kind != R_BIND || st->binds[r.id].kind != WB_PARAM_REF) {
        return;
    }
    const struct wbind* wb = &st->binds[r.id];
    struct ginfo*       gi = &st->ginfo[st->inst];
    if (gi->shrinks == 0) {
        if (st->inst_params > SHRINK_SLOTS - st->shrink_count) {
            check_error(
                st->ck,
                4,
                "Limit",
                "more than %u parameters of functions that shrink",
                SHRINK_SLOTS);
            return;
        }
        gi->shrinks = st->shrink_count + 1;
        memset(&st->shrinks[st->shrink_count], 0, st->inst_params * sizeof(uint64_t));
        st->shrink_count += st->inst_params;
    }
    st->shrinks[gi->shrinks - 1 + wb->param] |= r.field == 0 ? 1ull : 1ull << r.field;
}

/* What instance g shrinks of what its parameter k reaches: bit 0 the
 * whole, bit 1 + i field i; 0 when it shrinks nothing of it. */
static uint64_t shrink_of(const struct stacks* st, uint32_t g, uint32_t k) {
    const struct ginfo* gi = &st->ginfo[g];
    return gi->shrinks == 0 ? 0 : st->shrinks[gi->shrinks - 1 + k];
}

/* A value evaluated before the rest of its form, a reference into a
 * global that can shrink, r: held until the form is done (st->gheld), as
 * held_get holds a binding: an argument while the later ones and the
 * call's blocks are walked (walk_args), a value printed or returned
 * beside later ones, the view a for walks while its body runs
 * (hold_value). A shrink of the global then (global_note) and a
 * suspension point (wait_check) are refused. */
static void global_hold(struct stacks* st, struct root r) {
    if (global_shrinks(st, r)) {
        st->gheld |= global_bit(st, r.id);
    }
}

/* The holds of a form while a later part of it is walked, as they were
 * before: hold_end puts the held marks and the globals' bits back. */
struct hold_save {
    uint64_t held[SCOPE_MAX / 64];
    uint64_t borrowed[SCOPE_MAX / 64];
    uint64_t wborrowed[SCOPE_MAX / 64];
    uint64_t wheld[SCOPE_MAX / 64];
    uint64_t gheld;
};

static void hold_begin(const struct stacks* st, struct hold_save* s) {
    memcpy(s->held, st->held, sizeof s->held);
    memcpy(s->borrowed, st->borrowed, sizeof s->borrowed);
    memcpy(s->wborrowed, st->wborrowed, sizeof s->wborrowed);
    memcpy(s->wheld, st->wheld, sizeof s->wheld);
    s->gheld = st->gheld;
}

static void hold_end(struct stacks* st, const struct hold_save* s) {
    memcpy(st->held, s->held, sizeof st->held);
    memcpy(st->borrowed, s->borrowed, sizeof st->borrowed);
    memcpy(st->wborrowed, s->wborrowed, sizeof st->wborrowed);
    memcpy(st->wheld, s->wheld, sizeof st->wheld);
    st->gheld = s->gheld;
}

/* r held while what comes after it in a form is walked: a binding's
 * held mark, or a global's bit in st->gheld, until hold_end. */
static void hold_root(struct stacks* st, struct root r) {
    if (r.kind == R_BIND) {
        held_set(st, r.id, 1);
    }
    global_hold(st, r);
}

/* The bindings a choice that a form uses in place may be (lend_mark): its
 * branches' places, below the fields and elements taken of the choice
 * and a try of it, each held, and with borrow borrowed: a handle read
 * first (hold_channel) is, a value printed or walked (hold_value) is
 * not. A branch through a reference binding holds the binding and what
 * it points into, its root, whose shrinks and moves are what reach the
 * place. 0 when a branch names no
 * binding it finds, a call's reference or a block's own binding, or a
 * reference binding that may point into either of two roots, where the
 * hold is every binding the choice may be in (hold_wide). */
static int hold_branches(struct stacks* st, uint32_t n, uint32_t depth, int borrow) {
    const struct node* e = at(st, n);
    int                named = 1;
    if (depth > PARSE_DEPTH_MAX) {
        return 0; /* the parser bounded the nesting */
    }
    switch (e->kind) {
        case N_FIELD:
        case N_INDEX: return hold_branches(st, e->a, depth + 1, borrow);
        case N_PREFIX:
            if (st->ck->u->toks[e->tok].kind == T_TRY) {
                return hold_branches(
                    st, e->a, depth + 1, borrow); /* lent as its operand (inplace_check) */
            }
            break;
        case N_IF:
        case N_IFLET:
            named = hold_branches(st, e->b, depth + 1, borrow);
            if (e->c != 0) {
                named &= hold_branches(st, e->c, depth + 1, borrow);
            }
            return named;
        case N_MATCH:
            for (uint32_t arm = e->b; arm != 0; arm = at(st, arm)->next) {
                named &= hold_branches(st, at(st, arm)->b, depth + 1, borrow);
            }
            return named;
        case N_SELECT:
            for (uint32_t c = e->a; c != 0; c = at(st, c)->next) {
                named &= hold_branches(st, at(st, c)->c, depth + 1, borrow);
            }
            return named;
        case N_BLOCK: {
            uint32_t last = e->b;
            while (last != 0 && at(st, last)->next != 0) {
                last = at(st, last)->next;
            }
            return last != 0 ? hold_branches(st, last, depth + 1, borrow) : 0;
        }
        default: break;
    }
    /* a branch's value, a place: the binding it lies in. A name that finds
     * no binding says nothing of where the value lies: a block's own whose
     * scope has ended, or a global, which hold_channel's place holds, a
     * join of one with a binding being refused (root_join) */
    if (ntype(st, n) == TY_NEVER) {
        return 1; /* a branch that gives no value, a panic or a return */
    }
    uint32_t pr = place_root(st, n);
    uint32_t b = pr != 0 ? find_bind(st, at(st, pr)->tok) : 0;
    if (b == 0) {
        return 0;
    }
    held_set(st, b, 1);
    if (borrow) {
        bit_set(st->borrowed, b, 1);
    }
    if (is_ref_type(st, st->binds[b].type)) {
        /* a reference binding: the place lies in what it points into,
         * whose move or shrink is what would drop the handle */
        struct root r = st->binds[b].root;
        if (st->binds[b].wide) {
            return 0; /* any of several roots */
        }
        hold_root(st, r);
        if (r.kind == R_BIND && borrow) {
            bit_set(st->borrowed, r.id, 1);
        }
    }
    return 1;
}

/* r held as hold_root holds it, and with wide every binding a reference
 * or a place that kept r may name, each no shorter-lived than r
 * (join_into, join_place), as lent_root marks them; with borrow r's
 * binding is borrowed too, so that a move out of it is refused, until
 * hold_end. Every such binding is in st->wheld, and with borrow in
 * st->wborrowed, apart from the exact holds of st->held and
 * st->borrowed, so that a refusal with an exact cause says it whatever
 * the order of the holds, and one with only this cause says why.
 * Decision: every such binding, an unrelated one of the scope and a
 * parameter too, since the one root a join keeps does not say the
 * others; a set of them in every struct xr would be SCOPE_MAX bits. */
static void hold_wide(struct stacks* st, struct root r, int wide, int borrow) {
    hold_root(st, r);
    if (borrow && r.kind == R_BIND) {
        bit_set(st->borrowed, r.id, 1);
    }
    /* Bound: the bindings visible, at most SCOPE_MAX. */
    for (uint32_t b = 1; wide && b < st->bind_count; b++) {
        if (st->binds[b].depth <= rank_of(st, r)) {
            bit_set(st->wheld, b, 1);
            if (borrow) {
                bit_set(st->wborrowed, b, 1);
            }
        }
    }
}

/* A channel read before the operands after it, n, or a Display op's
 * Display (walk_args), a handle borrowed from where it lies: that held,
 * so that a shrink there is refused, and its binding borrowed, so that a
 * move out of it is, until hold_end; of a choice of places, (if c then a
 * else b).w, each branch's binding (hold_branches), and where a branch
 * names none, every binding the choice may be in (hold_wide). */
static void hold_channel(struct stacks* st, uint32_t n, const struct xr* ch) {
    int all = ch->wide && !hold_branches(st, n, 0, 1);
    hold_wide(st, ch->place, all, 1);
}

/* The binding consume in lang/emit.c takes at the store. A block or
 * choice has already moved its result into a temporary by then. */
uint32_t consumed_name(const struct stacks* st, uint32_t n) {
    uint32_t m = n;
    /* through try, and through Some: the opt takes the value (lang/roots.c
     * walk_call), so the binding inside it moved */
    for (uint32_t depth = 0; depth <= PARSE_DEPTH_MAX; depth++) {
        const struct node* e = at(st, m);
        if (e->kind == N_PREFIX && st->ck->u->toks[e->tok].kind == T_TRY) {
            m = e->a;
        } else if (
            e->kind == N_CALL && at(st, e->a)->kind == N_NAME
            && tok_is(st->ck, at(st, e->a)->tok, "Some") && e->b != 0)
        {
            m = e->b;
        } else {
            break;
        }
    }
    if (at(st, m)->kind != N_NAME || st->ck->u->toks[at(st, m)->tok].kind != T_LOWER) {
        return 0;
    }
    return m;
}

/* A later operand must not drop a handle captured but not yet stored.
 * A writable view can change the elements of an immutable collection. */
static uint32_t hold_capture(struct stacks* st, uint32_t n, const struct xr* v) {
    if (v->place.kind != R_BIND || !moved_get(st, v->place.id) || !has_handle(st, v->type)
        || !consumed_name(st, n))
        return 0;
    bit_set(st->borrowed, v->place.id, 1);
    return v->place.id;
}

/* A value the emitter evaluates before its place, an assignment's or a
 * push's (lang.md 2, "The order of evaluation"): the roots of its
 * references and its links held while the place, or the buffer pushed
 * onto, is walked, as a construction holds its fields' (walk_cons), so
 * that a shrink there of what the value points into is refused; a wide
 * value holds every binding it may be in, but only until hold_end, since
 * what is stored is copied or kept as a link whose root store_check
 * bounds. */
static void hold_before_place(struct stacks* st, uint32_t n, const struct xr* v) {
    hold_wide(st, v->root, v->wide, 0);
    hold_root(st, v->link);
    hold_capture(st, n, v);
}

static int      by_address(struct stacks* st, uint32_t t);
static uint32_t field_decl(struct stacks* st, uint32_t t, uint32_t tok);

/* Whether the place n, a buffer n T read in place, lies where a later
 * part can take it away: in a buffer's element, or behind a reference. One
 * in a binding's or a global's own storage, a field of a record there
 * too, stays where it is, its elements checked against its length as they
 * are read (lang/cexpr.c emit_loop). */
static int lies_apart(struct stacks* st, uint32_t n) {
    /* Bound: the chain of fields and indexes the parser bounded in depth. */
    while (at(st, n)->kind == N_FIELD || at(st, n)->kind == N_INDEX) {
        uint32_t b = at(st, n)->a;
        if (at(st, n)->kind == N_INDEX || is_ref_type(st, ntype(st, b))
            || is_ref_type(st, field_decl(st, ntype(st, b), at(st, n)->tok)))
        {
            return 1;
        }
        n = b;
    }
    return is_ref_type(st, ntype(st, n));
}

/* Whether the value of n, a fixed-size one, lies in a temporary the
 * emitter made for it: an if, a match, a block or a select gives it by
 * value unless the emitter takes the choice by address (by_address), a
 * call or a copy of a variable-size value does, and a field or an element
 * of such a value too; not one reached through a reference one of them
 * gives, which points into storage they do not own, nor a copy of a
 * fixed-size value, read where its referent lies until it is used
 * (lang/ccall.c xprint, lang/cexpr.c emit_loop read the rest where it
 * lies). */
static int copied_out(struct stacks* st, uint32_t n) {
    /* Bound: the chain of fields and indexes the parser bounded in depth. */
    while (at(st, n)->kind == N_FIELD || at(st, n)->kind == N_INDEX) {
        uint32_t b = at(st, n)->a;
        uint32_t bt = type_through(st->ck, ntype(st, b));
        /* the part's declared type: a ref field reads as its referent */
        uint32_t decl = type_is_sized(st->ck, bt) ? ty(st, bt)->a : TY_ERR;
        if (at(st, n)->kind == N_FIELD) {
            decl = field_decl(st, ntype(st, b), at(st, n)->tok);
        }
        if (is_ref_type(st, decl) || is_ref_type(st, ntype(st, b))) {
            return 0; /* what lies under it lies in what the reference reaches */
        }
        n = b;
    }
    switch (at(st, n)->kind) {
        case N_IF:
        case N_IFLET:
        case N_MATCH:
        case N_BLOCK:
        case N_SELECT:
            /* a choice by value is copied; one the emitter takes by address,
             * of a variable-size value or one holding a Memory capability, is
             * the place of whichever branch ran (walk_if) */
            return !by_address(st, ntype(st, n));
        case N_CALL:   return 1;
        case N_PREFIX: /* a copy of a variable-size value is new (lang/cexpr.c xnew) */
            return st->ck->u->toks[at(st, n)->tok].kind == T_COPY && is_varsize(st, ntype(st, n));
        default: return 0;
    }
}

/* r held while the rest of a form is walked, and for a value of n that
 * may lie in either of two roots, the bindings its choice's branches name
 * (hold_branches), or where one names none, every binding r may reach
 * (hold_wide). */
static void hold_choice(struct stacks* st, uint32_t n, struct root r, int wide) {
    hold_root(st, r);
    if (wide && !hold_branches(st, n, 0, 0)) {
        hold_wide(st, r, 1, 0);
    }
}

/* What a value read in place before the rest of its form, n, holds until
 * hold_end, so that a later part's shrink of it is refused: a print's
 * argument, a str lent from an arr n byte too (lang/ccall.c xprint), and
 * a for's subject. A reference holds its root, and a wide one the
 * bindings it may reach (hold_choice); a variable-size value, an arr n T
 * or a buffer n T that lies apart (lies_apart), but one copied out
 * (copied_out), its place. Any other fixed-size value is copied when it is evaluated and
 * holds nothing. */
static void hold_value(struct stacks* st, uint32_t n, const struct xr* v) {
    if (is_ref_type(st, v->type)) {
        hold_choice(st, n, v->root, v->wide);
    } else if (
        is_varsize(st, v->type) || (ty(st, v->type)->kind == TY_FIX && !copied_out(st, n))
        || (ty(st, v->type)->kind == TY_BOUND && !copied_out(st, n) && lies_apart(st, n)))
    {
        hold_choice(st, n, v->place, v->wide || v->pwide);
        if (v->far && v->place.kind == R_TEMP) {
            /* read through a reference out of a value that is no storage,
             * (f rs).r.a: it lies where that value's references point, which
             * the walk does not know (part_read), so every binding it may
             * reach is held */
            hold_wide(st, v->place, 1, 0);
        }
    }
}

/* Whether the place n, a field or an element, is reached through an
 * index: an element of a buffer, which a shrink of the buffer leaves
 * past its length. */
static int place_indexed(const struct stacks* st, uint32_t n) {
    /* Bound: the chain of fields and indexes the parser bounded in depth. */
    while (at(st, n)->kind == N_FIELD || at(st, n)->kind == N_INDEX) {
        if (at(st, n)->kind == N_INDEX) {
            return 1;
        }
        n = at(st, n)->a;
    }
    return 0;
}

/* Instance st->inst shrinks global d, itself or by a call: noted in its
 * summary, which a call of it makes where the call is (call_globals),
 * and refused while a value evaluated before it holds a reference into it
 * (global_hold).
 * Decision: a block may not shrink a global, since the function it is
 * given to may hold a reference into it across the call, and neither
 * sees the other's half. */
static void global_note(struct stacks* st, uint32_t d) {
    if (st->gheld & global_bit(st, d)) {
        char x[TYPE_STR_MAX];
        check_error(
            st->ck,
            E_SHRUNK,
            "Shrunk",
            "%s under a reference into it held elsewhere",
            root_name(st, root_of(R_DEF, d), x));
    }
    if (st->gnode != st->inst) {
        char x[TYPE_STR_MAX];
        check_error(
            st->ck,
            E_SHRUNK,
            "Shrunk",
            "%s in a block, which the function it is given to does not see",
            root_name(st, root_of(R_DEF, d), x));
    }
    st->ginfo[st->inst].globals |= global_bit(st, d);
}

/* What a shrink names in its message: its place as written, or the root
 * it reaches for a value that is no place, such as Some (ref b). */
static void shrunk_text(const struct stacks* st, uint32_t n, struct root r, char* buf) {
    if (place_root(st, n) == 0 && r.kind != R_NONE) {
        const char* name = root_name(st, r, buf);
        if (name != buf) {
            strcpy(buf, name);
        }
        return;
    }
    place_text(st, n, buf, 0);
}

/* trim xs, drop c: what is rooted in it dangles after. Every binding made
 * after the root that is a reference rooted there, or a value that holds
 * references, is refused, one that moved too, since it holds them
 * wherever it went, which the walk does not follow. Decision: one that
 * was dropped too, since the walk keeps no account of which branch moved
 * a binding and which dropped it (moved_join); and so is the shrink of a
 * root a reference went from where no binding shows it (lent_get) or that
 * a form being walked holds (held_get), after the bindings, so that one
 * is named when it holds the root too. A part of a binding, xs.f, is checked
 * against the references rooted in that field or in the whole. Decision:
 * the value is refused without looking inside, since what was stored into
 * it is not tracked through loops; the rule is lang.md 2's "as it treats
 * a scope's exit" for a scope that ends at the trim. A global's shrink
 * looks at every binding and at no value, which holds no reference into
 * it (global_shrinks). With along, a
 * reference rooted there goes with the capability instead, into an in
 * field (move_check): it is dead from here, as a moved binding is, and a
 * use of it is E027. A shrink of what a parameter reaches goes into the
 * instance's summary (shrink_note). A shrink through a reference that may
 * reach more than one root (join_into) is refused: the walk does not know
 * which it shrinks; through a reference read out of a value
 * (part_read), which reaches what the value's references do; and through
 * what a block's call returns (walk_call_block), the caller's storage,
 * which no summary carries. */
static void shrunk_check(struct stacks* st, const struct xr* xs, uint32_t n, int along) {
    struct root r = xs->place;
    char        x[TYPE_STR_MAX];
    char        y[TYPE_STR_MAX];
    uint32_t    from = r.kind == R_BIND ? r.id + 1 : 1;
    if (xs->far) {
        /* whatever the value it was read out of, bound or not */
        place_text(st, n, x, 0);
        const char* from_name = r.kind == R_NONE ? "a value" : root_name(st, r, y);
        check_error(st->ck, E_SHRUNK, "Shrunk", "%s is read out of %s", x, from_name);
        return;
    }
    if (r.kind != R_BIND && r.kind != R_DEF) {
        return;
    }
    /* a write through a ref binding, whole or into a field: the binding
     * itself is no reference into what it writes */
    uint32_t pr = place_root(st, n);
    uint32_t self = pr != 0 ? find_bind(st, at(st, pr)->tok) : 0;
    if (xs->wide) {
        place_text(st, n, x, 0);
        check_error(st->ck, E_SHRUNK, "Shrunk", "%s reaches more than one root", x);
        return;
    }
    if (r.kind == R_BIND && st->binds[r.id].kind == WB_BLOCK) {
        place_text(st, n, x, 0);
        check_error(st->ck, E_SHRUNK, "Shrunk", "%s is returned by %s", x, root_name(st, r, y));
        return;
    }
    shrink_note(st, r);
    if (global_shrinks(st, r)) {
        global_note(st, r.id);
    }
    for (uint32_t b = from; b < st->bind_count; b++) {
        struct wbind* wb = &st->binds[b];
        if (wb->kind == WB_BLOCK || b == self || (moved_get(st, b) && !has_root(st, wb->type))) {
            continue; /* a dead binding is no live reference */
        }
        /* a wide reference kept the shortest-lived of the roots it may
         * reach: the others live at least as long (join_into), but for a
         * global that can shrink, which a join or a function's result
         * keeps when it may be one (root_join, result_global) */
        int reach = root_overlap(wb->root, r)
                 || (wb->wide && r.kind != R_DEF && rank_of(st, r) <= rank_of(st, wb->root));
        if (along && is_ref_type(st, wb->type) && reach) {
            moved_set(st, b, 1);
            wb->moved_at = st->ck->stmt;
            wb->dropped = 0;
            continue;
        }
        /* a value holds no reference into a global that can shrink */
        int refs = is_ref_type(st, wb->type) ? reach : r.kind != R_DEF && has_root(st, wb->type);
        if (refs) {
            shrunk_text(st, n, r, x);
            check_error(st->ck, E_SHRUNK, "Shrunk", "%s under %s", x, bind_name(st, b, y));
            return;
        }
    }
    /* A handle captured by an in field must survive a write through
     * a callee's reference too. Its borrow lasts until the deferred move. */
    if (r.kind == R_BIND
        && (lent_get(st, r.id) || held_get(st, r.id) || bit_get(st->borrowed, r.id)))
    {
        shrunk_text(st, n, r, x);
        check_error(st->ck, E_SHRUNK, "Shrunk", "%s under a reference into it held elsewhere", x);
        return;
    }
    /* held by nothing more exact than a place that may be one of several
     * (hold_wide): last, so that a cause above is the one named */
    if (r.kind == R_BIND && bit_get(st->wheld, r.id)) {
        shrunk_text(st, n, r, x);
        check_error(
            st->ck,
            E_SHRUNK,
            "Shrunk",
            "%s while its form uses a value or a place that may be one of several, which holds "
            "every binding as long-lived",
            x);
    }
}

/* ---- expressions --------------------------------------------------------- */

static void xwalk(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out);
static void walk_stmts(struct stacks* st, uint32_t n, uint32_t pos, int top, struct xr* out);

static void xr_none(struct xr* out, uint32_t type) {
    memset(out, 0, sizeof *out);
    out->type = type;
    out->decl = type;
    out->stacks = UINT64_MAX;
}

/* What a reference argument or a reference's own root is: a reference
 * value carries its root, a place is its storage's root. */
static struct root ref_root(const struct stacks* st, const struct xr* v) {
    return type_borrows(st->ck, v->type) ? v->root : v->place;
}

/* A value that goes where a reference is wanted, want, a view or a slice
 * of it or a ref of a place (lang.md 2, "Binding and references"), is
 * that reference: rooted where the value lies, as an argument at a ref
 * parameter is (ref_root). So an arr local returned as a str, a branch
 * of an if whose value is a view, and an arr given to a view field are
 * held to its root as a reference read from it is. */
static void as_borrow(struct stacks* st, uint32_t want, struct xr* v) {
    if (want == 0 || want == TY_ERR || v->type == TY_NEVER || v->type == TY_UNIT
        || v->type == TY_ERR || is_link_type(st, v->type)) /* None beside a reference */
    {
        return;
    }
    if (ty(st, want)->kind == TY_TUPLE && ty(st, v->type)->kind == TY_TUPLE) {
        /* two results that are no a, b: a call's or a branch's, whose
         * parts lie where the value does */
        uint32_t w = ty(st, want)->a;
        uint32_t p = ty(st, v->type)->a;
        int      lent = 0;
        for (; w != 0 && p != 0; w = ty(st, w)->b, p = ty(st, p)->b) {
            lent |= type_borrows(st->ck, ty(st, w)->a) && !type_borrows(st->ck, ty(st, p)->a);
        }
        if (!lent) {
            return;
        }
    } else if (!type_borrows(st->ck, want) || type_borrows(st->ck, v->type)) {
        return;
    }
    if (ty(st, want)->kind == TY_TUPLE) {
        join_root(st, v, v->place);
    } else {
        v->root = v->place;
    }
    v->part = 0; /* a reference to the part, not a copy of it (copy_pinned) */
}

/* Whether xs, a buffer pushed onto, holds slices as its elements: a push
 * reads its value then, as a slice store does (lang/cstack.c xpush). */
static int push_slice(struct stacks* st, uint32_t xs) {
    uint32_t t = type_through(st->ck, xs);
    return type_is_sized(st->ck, t) && ty(st, ty(st, t)->a)->kind == TY_SLICE;
}

/* Whether root r ends with a scope of depth d whose bindings begin at
 * mark: one of its bindings, or a temporary of its statements, which
 * ranks above them; a temporary of the statement the scope is in ranks d. */
static int of_scope(struct root r, uint32_t mark, uint32_t d) {
    return (r.kind == R_BIND && r.id >= mark) || (r.kind == R_TEMP && r.id > d);
}

/* Holds the data stack of binding b of a scope that ends until the
 * statement ends, as a temporary's is (walk_stmts). Returns 0 when it has
 * none: a fixed-size binding is a C local of the scope, gone with it. */
static int scope_hold(struct stacks* st, uint32_t b, uint32_t site) {
    uint64_t parts = st->binds[b].parts;
    uint32_t s = st->binds[b].stack;
    if (s != NO_STACK) {
        parts |= 1ull << s;
    }
    stack_hold(st, st->binds[b].item, site);
    st->used |= parts;
    st->temps |= parts;
    return parts != 0;
}

/* The end of a scope whose value is out, the bindings from mark its own:
 * a block's, an if's or an if let's branch, a match's arm, a select's
 * case; it pops them. Their slots are free for the next bindings, so a
 * later check by rank would find a later binding where one of them was,
 * and their data stacks are free for the next value, which the emitted C
 * would write while the scope's value is still read from one, by the
 * rest of the statement (lang.md 3: a value that lies in a binding is
 * reached by its pointer). So a value that lies in one of them, or a
 * reference rooted in one, holds that binding's stack until the
 * statement ends, as a temporary does, and is rooted there: a temporary,
 * used in the statement and refused past it. One that may reach more than
 * one of them (join_into) holds every one's, since the join kept one. A
 * fixed-size value has no stack and is copied into a temporary where the
 * scope ends; what points into a C local gone with the scope is refused
 * here, said as what, unless the value is unused (pos, P_STMT): a
 * reference rooted in a fixed-size binding, in a temporary of the scope's
 * statements that is no data stack (struct root, field), or in what a
 * join dropped (join_root), say a block's last statement that pushes onto
 * its own buffer 4 T. So is a value that holds references, or a
 * reference read out of one (far), rooted in a binding of the scope,
 * where they point is not known: refused, as a function's result is
 * (return_check), whatever stack the binding has. */
static void scope_end(
    struct stacks* st,
    uint32_t       mark,
    uint32_t       pos,
    struct xr*     out,
    uint32_t       site,
    const char*    what) {
    uint32_t end = st->bind_count;
    uint32_t d = st->depth;
    uint64_t used = st->used;
    wscope_pop(st, mark);
    if (!(pos & P_STMT) && tinfo_get(st, out->type, 0)->tuple_parts) {
        /* Keep the departing slots a field can still point to until the
         * consumer copies it. The other locals are dead at scope exit. */
        uint64_t kept = (used & ~st->used) & out->stacks;
        st->used |= kept;
        st->temps |= kept;
    }
    /* a borrow, of the value itself (as_borrow) or of a part of it, or of
     * two results; a value that holds references is rooted in the binding
     * it lies in (bind_new) or where its references point (walk_cons) */
    int borrow = is_ref_type(st, out->type) || ty(st, out->type)->kind == TY_TUPLE
              || !has_root(st, out->type);
    int root = of_scope(out->root, mark, d);
    int held =
        !root                      ? 1
        : out->root.kind == R_TEMP ? out->root.field
        : borrow && !out->far
            ? scope_hold(st, out->root.id, site)
            : 0;
    struct root gone = root && !held ? out->root : root_of(R_NONE, 0);
    if (gone.kind == R_NONE && of_scope(out->lost, mark, d)) {
        gone = out->lost;
    }
    for (uint32_t b = mark; out->wide && (root || of_scope(out->place, mark, d)) && b < end; b++) {
        scope_hold(st, b, site); /* any of them the join may have kept another for */
    }
    if (gone.kind != R_NONE) {
        char x[TYPE_STR_MAX];
        if (!(pos & P_STMT)) {
            check_error(st->ck, E_ROOT, "RootEscapes", "%s -> %s", root_name(st, gone, x), what);
        }
        out->root = root_of(R_NONE, 0);
        out->lost = root_of(R_NONE, 0);
    } else if (root) {
        out->root = root_of(R_TEMP, st->depth + 1);
        out->root.field = 1; /* on a data stack the statement holds */
    }
    if (of_scope(out->place, mark, d)) {
        int stack =
            out->place.kind == R_TEMP ? out->place.field : scope_hold(st, out->place.id, site);
        out->place = root_of(R_TEMP, st->depth + 1);
        out->place.field = (uint8_t)stack;
    }
}

/* A field or element read from base: a reference or a link read out of a
 * container is rooted in the container (Decision: in the container, not
 * in what the reference points at, which the store rule made at least as
 * long-lived), and out of a value that lies in no storage, a temporary,
 * where that value's references point, its root, since the temporary is
 * not what the reference reaches; a link is not read from a copy. So the
 * root bounds how
 * long a reference read out of a value lives, and not what it reaches:
 * that, and every part of it, is far, and nothing is shrunk through it
 * (shrunk_check) nor a reference rooted in a binding stored through it
 * (store_check), as through a join (join_into). Decision: refused rather
 * than tracked, since a value's references may have been stored into it
 * anywhere in a loop the walk passes once. A link is not far: its target
 * lies in the container's own root. A part of a pinned copy is pinned
 * when it holds links at any depth (holds_links), and is a part
 * (copy_pinned) either way. */
static void part_read(
    struct stacks* st, const struct xr* base, uint32_t decl, uint32_t n, struct xr* out) {
    xr_none(out, ntype(st, n));
    out->decl = decl;
    out->is_place = base->is_place;
    out->pinned = base->pinned && holds_links(st, out->type);
    out->part = 1;
    out->place = base->place;
    if (is_ref_type(st, base->type)
        && (out->place.kind == R_NONE || tinfo_get(st, decl, 0)->has_slice))
    {
        /* A slice or nested holder reached through a reference lives in
         * its target, even if a temporary record supplied the reference. */
        out->place = base->root;
    }
    if (is_link_type(st, decl) && base->pinned) {
        char buf[TYPE_STR_MAX];
        place_text(st, n, buf, 0);
        check_error(st->ck, E_LINK, "Link", "%s is read from a copy", buf);
    }
    out->wide = base->wide;
    out->pwide = base->pwide;
    out->far = base->far;
    out->pfar = base->far;
    out->lost = base->lost;
    if (is_ref_type(st, out->type) || has_root(st, out->type)) {
        /* A slice borrows its holder's storage, even a temporary's. Other
         * references read from a temporary keep the root they point to. */
        int stored =
            ty(st, decl)->kind == TY_SLICE || out->place.kind == R_BIND || out->place.kind == R_DEF;
        out->root = stored ? out->place : base->root;
        if (out->root.kind == R_BIND) {
            out->root.field = 0; /* it may point into any part of the container */
        }
    }
    if (type_borrows(st->ck, decl) && !is_link_type(st, decl)) {
        out->far = 1;
    }
}

/* Whether n names a constant (lang/const.c): a value with no storage, or,
 * for a string constant, its literal's static data. */
static int is_const_name(const struct stacks* st, uint32_t n) {
    const struct node* e = at(st, n);
    if (e->kind != N_NAME || st->ck->u->toks[e->tok].kind != T_UPPER) {
        return 0;
    }
    uint32_t d = names_lookup(st->ck, e->tok);
    return d != 0 && st->ck->defs[d].kind == D_CONST;
}

static void walk_name(struct stacks* st, uint32_t n, struct xr* out) {
    uint32_t tok = at(st, n)->tok;
    xr_none(out, ntype(st, n));
    if (st->ck->u->toks[tok].kind == T_UPPER) {
        if (is_const_name(st, n) && ty(st, out->type)->kind == TY_SLICE) {
            out->root = root_of(R_STATIC, 0); /* a string constant: its literal (N_STR) */
            out->place = out->root;
        }
        return; /* None, a variant without fields or a constant: a value */
    }
    uint32_t b = find_bind(st, tok);
    if (b != 0) {
        const struct wbind* wb = &st->binds[b];
        /* A block parameter may still name T. Its use has the instance's type. */
        place_join(st, wb->node, n, out->type);
        if (wb->offered || bit_get(st->reserved, b)) {
            char name[TYPE_STR_MAX];
            check_error(st->ck, E_MOVED, "Moved", "%s is lent", bind_name(st, b, name));
        }
        if (moved_get(st, b)) {
            char name[TYPE_STR_MAX];
            char dn[TYPE_STR_MAX];
            check_error(
                st->ck,
                E_MOVED,
                "Moved",
                "%s %s at %s:%u",
                bind_name(st, b, name),
                wb->dropped ? "dropped" : "moved",
                def_name(st, dn),
                wb->moved_at);
        }
        if (bit_get(st->rebuilt, b)) {
            char name[TYPE_STR_MAX];
            check_error(
                st->ck,
                E_MOVED,
                "Moved",
                "%s used in the value its assignment builds after dropping its old handles",
                bind_name(st, b, name));
        }
        out->decl = wb->type;
        if (wb->stack != NO_STACK) {
            out->stacks = 1ull << wb->stack;
        } else if (wb->parts) {
            out->stacks = wb->parts;
        }
        out->is_place = 1;
        out->pinned = wb->pinned;
        int given = 0;
        if (wb->bparam && ty(st, wb->type)->has_var) {
            /* The concrete value may copy links even when declared T.
             * As in place_join, inspecting an option tag does not need
             * the layout of its payload's borrowed storage. */
            uint32_t t = out->type;
            while (ty(st, t)->kind == TY_OPT)
                t = ty(st, t)->a;
            out->pinned |= !is_ref_type(st, t) && has_link(st, t);
            given = !is_ref_type(st, t) && !reaches_out(st, t);
        }
        out->root = given ? root_of(R_NONE, 0) : wb->root; /* it reaches nothing (block_given) */
        out->place = is_ref_type(st, wb->type) ? wb->root : root_of(R_BIND, b);
        out->top = is_ref_type(st, wb->type) ? wb->rtop : 1; /* a value is its own whole */
        out->rtop = wb->rtop;
        out->wide = wb->wide;
        out->far = wb->far;
        out->lost = wb->lost;
        return;
    }
    uint32_t d = names_lookup(st->ck, tok);
    if (d != 0 && (st->ck->defs[d].kind == D_GLOBAL || st->ck->defs[d].kind == D_PERSIST)) {
        place_join(st, st->ck->defs[d].node, n, st->ck->defs[d].type);
        out->decl = st->ck->defs[d].type;
        out->is_place = 1;
        out->place = root_of(R_DEF, d);
        if (has_root(st, out->type)) {
            out->root = out->place;
        }
    }
}

/* The declaration of the field tok of the rec t. */
static uint32_t record_field(struct stacks* st, uint32_t t, uint32_t tok) {
    uint32_t through = type_through(st->ck, t);
    if (ty(st, through)->kind != TY_REC) {
        return 0; /* .len */
    }
    uint32_t fields = at(st, at(st, st->ck->defs[ty(st, through)->a].node)->a)->a;
    for (uint32_t p = fields; p != 0; p = at(st, p)->next) {
        if (tok_eq(st->ck, at(st, p)->tok, tok)) {
            return p;
        }
    }
    return 0;
}

static uint32_t field_decl(struct stacks* st, uint32_t t, uint32_t tok) {
    uint32_t p = record_field(st, t, tok);
    return p ? field_type(st->ck, p) : TY_INT;
}

/* 1 + the index of field tok of the record t, or of the record a ref t
 * reaches, for a root (struct root, field): 0 when t is no record or the
 * field is past the 63rd, which then counts as the whole. */
static uint32_t field_index(struct stacks* st, uint32_t t, uint32_t tok) {
    uint32_t through = type_through(st->ck, t);
    if (ty(st, through)->kind != TY_REC) {
        return 0;
    }
    uint32_t fields = at(st, at(st, st->ck->defs[ty(st, through)->a].node)->a)->a;
    uint32_t i = 1;
    for (uint32_t p = fields; p != 0 && i < 64; p = at(st, p)->next, i++) {
        if (tok_eq(st->ck, at(st, p)->tok, tok)) {
            return i;
        }
    }
    return 0;
}

/* x.f: a part of x's storage. Reached from x's whole, a binding or a
 * reference to one's whole, it is in field f of that binding, and so is
 * a reference made from it, ref x.f or map x.f (root_overlap); x.f.g is
 * in field f too. A reference read out of it is the binding's whole's
 * (part_read): it may point into another field. */
static void walk_field(struct stacks* st, uint32_t n, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          base;
    xwalk(st, e->a, P_VALUE, &base);
    uint32_t field = record_field(st, base.type, e->tok);
    uint32_t t = field ? field_type(st->ck, field) : TY_INT;
    place_field(st, e->a, field, n, t);
    part_read(st, &base, t, n, out);
    if (base.top && base.place.kind == R_BIND) {
        out->place.field = (uint8_t)field_index(st, base.type, e->tok);
    }
}

/* xs[i] and xs[a..b]: the index, or the range, before what it indexes,
 * as the emitter evaluates them (lang/cexpr.c xindex_at; lang.md 2, "The
 * order of evaluation"), so that a move in the index, xs[{ z = xs; 0; }],
 * is one the base's walk sees. */
static void walk_index(struct stacks* st, uint32_t n, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          base;
    struct xr          i;
    xwalk(st, e->b, P_VALUE, &i);
    xwalk(st, e->a, P_VALUE, &base);
    if (at(st, e->b)->kind == N_RANGE) {
        xr_none(out, ntype(st, n)); /* a view into the base, or into what a reference reaches */
        out->root = is_ref_type(st, base.type) ? base.root : base.place;
        out->place = out->root;
        out->lost = base.lost;
        out->wide = base.wide; /* a base of either of two places (join_place) */
        out->pwide = base.pwide;
        out->far = base.far;
        out->pinned = base.pinned; /* it reaches the copy (bind_new) */
        return;
    }
    uint32_t through = type_through(st->ck, base.type);
    part_read(st, &base, type_is_sized(st->ck, through) ? ty(st, through)->a : TY_ERR, n, out);
}

/* The value of an argument given to a callee, sent or placed in a
 * construction: a pinned copy or a link-carrying value goes nowhere, nor
 * does a part that holds links where the copy is made here (part, and
 * copy_pinned), not where a callee's parameter is (bind_new). */
static void copied_check(struct stacks* st, const struct xr* v, int part, const char* where) {
    char x[TYPE_STR_MAX];
    if (part ? copy_pinned(st, v) : v->pinned) {
        check_error(
            st->ck,
            E_LINK,
            "Link",
            "%s is a copy of %s, which holds links",
            where,
            type_str(st->ck, v->type, x));
    } else if (v->link.kind != R_NONE) {
        check_error(
            st->ck,
            E_LINK,
            "Link",
            "a link into %s is stored in %s",
            root_name(st, v->link, x),
            where);
    }
}

/* Parameter b of a block, declared of a type variable: what its value
 * reaches is rooted in the binding given (walk_block_arg). */
static void block_given(struct stacks* st, uint32_t b, uint32_t given) {
    if (b != 0 && ty(st, st->binds[b].type)->has_var && !has_root(st, st->binds[b].type)
        && !is_ref_type(st, st->binds[b].type))
    {
        st->binds[b].root = root_of(R_BIND, given);
    }
}

/* A block filling a fn-typed parameter, walked where it is written: its
 * parameters are bindings one scope in, its locals go on the block's own
 * stacks (its graph node's base is above the callee's), and its result may
 * be rooted in what encloses it but not in its own bindings. It is walked
 * once, and its callee may call it any number of times: like a loop's
 * body, it may not move a binding of its outside, by a statement or as its
 * result (consume). */
static void walk_block_arg(struct stacks* st, uint32_t block, uint32_t fn, struct xr* out) {
    const struct node* b = at(st, block);
    uint32_t           g = block_gnode(st->ck, block, st->gnode);
    struct ginfo*      gi = &st->ginfo[g];
    uint32_t           saved_gnode = st->gnode;
    uint64_t           saved_used = st->used;
    uint64_t           saved_temps = st->temps;
    uint32_t           saved_need = st->need;
    uint32_t           saved_floor = st->repeat_floor;
    uint32_t           saved_node = st->repeat_node;
    uint32_t           saved_bfloor = st->block_floor;
    uint64_t           saved_gheld = st->gheld;
    /* in a global's initializer (walk_global) the walk is for its roots:
     * the block's stacks are left as the stacks pass has them */
    int init = st->inst == 0;
    if (gi->bdef == 0) {
        gi->bdef = st->ck->def;
        gi->bstmt = st->ck->stmt;
        gi->bord = ++st->blocks_in_stmt;
    }
    struct ginfo saved_gi = *gi;
    if (init) {
        gi->walked = 1;
    }
    st->gnode = g;
    st->used = 0;
    st->temps = 0;
    st->need = gi->need;
    /* A parameter of a type variable is a value that the block's caller got
     * from its own. The block may return it, since what it reaches outlives
     * the block, but not store it outside: the caller's storage may not
     * outlive that place. So its root is a scope of its own, between them. */
    uint32_t given = wscope_push(st);
    uint32_t names = b->a;
    for (uint32_t l = ty(st, fn)->a; l != 0; l = ty(st, l)->b) {
        const char* it = b->a == 0 ? "it" : NULL;
        bind_new(st, WB_BLOCK_VAL, names ? at(st, names)->tok : 0, it, block, TY_INT, NULL);
        names = names ? at(st, names)->next : 0;
    }
    uint32_t mark = wscope_push(st);
    uint32_t floor = st->depth;
    st->repeat_floor = floor;
    st->repeat_node = block;
    /* what the block's outside holds, its bindings and the call's other
     * arguments, the call that runs the block checks (wait_check) */
    st->block_floor = floor;
    st->gheld = 0;
    /* a parameter that holds links is pinned, as a function's is (bind_new) */
    uint32_t l = ty(st, fn)->a;
    if (b->a == 0 && l != 0) {
        uint32_t t = ty(st, l)->a;
        uint32_t pb = bind_new(st, WB_BLOCK_VAL, 0, "it", block, t, NULL);
        st->binds[pb].bparam = pb != 0;
        st->binds[pb].pinned = pb != 0 && has_link(st, ty(st, l)->a);
        block_given(st, pb, given);
    } else {
        uint32_t k = given;
        for (uint32_t p = b->a; p != 0 && l != 0; p = at(st, p)->next, l = ty(st, l)->b) {
            uint32_t t = ty(st, l)->a;
            uint32_t pb = bind_new(st, WB_BLOCK_VAL, at(st, p)->tok, NULL, p, t, NULL);
            st->binds[pb].bparam = pb != 0; /* the caller's storage (escape_check) */
            st->binds[pb].pinned = pb != 0 && has_link(st, ty(st, l)->a);
            block_given(st, pb, k++);
        }
    }
    uint32_t bresult = type_results(st->ck, ty(st, fn)->b);
    int      has_result = bresult != TY_UNIT;
    uint32_t saved_result = st->blk_result;
    uint32_t saved_want = st->want;
    st->blk_result = bresult;
    st->want = bresult;
    walk_stmts(st, block, has_result ? P_VALUE | P_MOVE : P_STMT, 0, out);
    st->blk_result = saved_result;
    st->want = saved_want;
    if (has_result) {
        as_borrow(st, bresult, out);
        return_check(st, out, floor, block, "the block's result");
    }
    wscope_pop(st, mark);
    wscope_pop(st, given);
    st->repeat_floor = saved_floor;
    st->repeat_node = saved_node;
    st->block_floor = saved_bfloor;
    st->gheld = saved_gheld;
    gi->need = st->need;
    gi->walked = 1;
    if (init) {
        *gi = saved_gi;
        gi->walked = 1; /* the report names it, with no stack (lang/stacks.c) */
    }
    st->need = saved_need;
    st->temps = saved_temps;
    st->used = saved_used;
    st->gnode = saved_gnode;
    out->stacks = UINT64_MAX; /* stack numbers belonged to the block's graph node */
    out->is_place = 0;
    out->pinned = 0;
}

/* What an argument for a parameter of type pt holds a reference rooted
 * in: for a reference parameter, what the argument reaches, a place
 * passed by an implicit ref too; for a value, the references it holds. */
static struct root arg_root(const struct stacks* st, uint32_t pt, const struct xr* v) {
    return pt != 0 && type_borrows(st->ck, pt) ? ref_root(st, v) : v->root;
}

/* The type of binding b, which the name n uses. A parameter of a generic
 * function's block is declared with the function's variable. */
static uint32_t bound_type(const struct stacks* st, uint32_t b, uint32_t n) {
    uint32_t t = st->binds[b].type;
    return ty(st, t)->has_var ? ntype(st, n) : t;
}

/* Whether no argument of a call can write to local x of this body: no block
 * runs, and each writable reference visibly names something else, another
 * value of this body, a parameter or a global, which holds no reference
 * into x, in a tuple either. first and list are the arguments and the declared parameters. */
static int local_apart(struct stacks* st, uint32_t first, uint32_t list, uint32_t x) {
    for (uint32_t a = first; a != 0 && list != 0; a = at(st, a)->next, list = ty(st, list)->b) {
        uint32_t want = ty(st, list)->a;
        while (ty(st, want)->kind == TY_OPT) {
            want = ty(st, want)->a;
        }
        enum type_kind k = ty(st, want)->kind;
        if (k == TY_FN) {
            return 0;
        }
        if (!ty(st, want)->has_var && !reaches_out(st, want)) {
            continue;
        }
        uint32_t r = place_root(st, a);
        uint32_t b = r != 0 ? find_bind(st, at(st, r)->tok) : 0;
        if (r == 0 || b == x) {
            return 0;
        }
        if (b != 0 && st->binds[b].kind != WB_PARAM_REF) {
            uint32_t t = bound_type(st, b, r);
            if (is_ref_type(st, t) || reaches_out(st, t)) {
                return 0;
            }
        }
    }
    return 1;
}

/* Whether a call can read its variable-size argument n where it lies
 * (lang.md 3, "Data stacks"): nothing changes the value before the callee
 * is done with it. A new value has no other name. A local is apart from the
 * other arguments (local_apart), which could write to a let through a view.
 * No variable-size result can be a var itself on its way back into it, as in
 * x = f x. A coroutine borrows nothing, so another one running meanwhile
 * changes none of these. first are the call's arguments and sig its declared
 * type. The native compilers decide the same before they know the
 * argument's type (src/sys/compiler/lending.g). */
static int arg_borrows(struct stacks* st, uint32_t n, uint32_t first, uint32_t sig) {
    int part = 0;
    /* Bound: every turn moves to an operand. */
    for (;; n = at(st, n)->a) {
        const struct node* e = at(st, n);
        uint8_t            tok = st->ck->u->toks[e->tok].kind;
        switch (e->kind) {
            case N_CALL:
            case N_AWAIT:
            case N_CONS:  return !part;
            case N_FIELD: part = 1; break;
            case N_PREFIX:
                if (tok != T_TRY) {
                    return tok == T_COPY && !part;
                }
                break;
            case N_NAME: {
                uint32_t b = find_bind(st, e->tok);
                if (tok == T_UPPER || b == 0) {
                    return tok == T_UPPER; /* None or a variant; a global */
                }
                uint32_t t = bound_type(st, b, n);
                uint32_t out = type_results(st->ck, ty(st, sig)->b);
                if (is_ref_type(st, t) || (part && has_root(st, t))) {
                    return 0; /* what a reference reaches */
                }
                if (st->binds[b].mut
                    && (ty(st, out)->has_var || is_varsize(st, out)
                        || tinfo_get(st, out, 0)->tuple_parts != 0))
                {
                    return 0;
                }
                return local_apart(st, first, ty(st, sig)->a, b);
            }
            default: return 0;
        }
    }
}

/* Whether the variable-size argument n is a new value, which only its caller
 * can name. A constant is not. */
static int arg_new(const struct stacks* st, uint32_t n) {
    /* Bound: every turn moves to an operand. */
    for (;; n = at(st, n)->a) {
        const struct node* e = at(st, n);
        if (e->kind != N_PREFIX) {
            return e->kind == N_CALL || e->kind == N_CONS || e->kind == N_AWAIT;
        }
        if (st->ck->u->toks[e->tok].kind != T_TRY) {
            return st->ck->u->toks[e->tok].kind == T_COPY;
        }
    }
}

/* Whether the caller copies its variable-size argument n, the k-th, for a
 * call of g, a function or a block. A parameter that the body writes through
 * a view needs a value that nothing else names. Any other needs one that
 * nothing changes during the call (arg_borrows). */
static int arg_copied(
    struct stacks* st, uint32_t n, uint32_t k, uint32_t first, uint32_t sig, uint32_t g) {
    if (params_owned(st, g)) {
        return 0;
    }
    const struct gnode* gn = &st->ck->gnodes[g];
    uint32_t            c = gn->kind == G_FN ? st->ck->defs[gn->def].node : gn->def;
    uint32_t            p = at(st, c)->a;
    uint32_t            tok = p == 0 ? at(st, c)->tok : 0; /* a block's implicit parameter */
    for (; p != 0; p = at(st, p)->next, k--) {
        if (k == 0) {
            tok = at(st, p)->tok;
            break;
        }
    }
    return param_kept(st, tok) ? !arg_new(st, n) : !arg_borrows(st, n, first, sig);
}

/* A call reads its arguments while the caller waits. A task is given copies
 * and a builtin uses its operands in place. */
enum args_kind { ARGS_CALL, ARGS_TASK, ARGS_BUILTIN };

/* The arguments of a call against the parameter types in list, each into
 * args; a block argument against its fn type. With held, an argument
 * copied into a value parameter is taken by the callee (lang.md 4: a
 * handle passed moves), and the binding each argument holds a reference
 * rooted in is held, its id in held, 0 for none or one held already, for
 * the caller to end (call_shrinks); a builtin's argument is used in
 * place, and held is NULL: a handle among them, a Display op's, is read
 * before the later ones (lang/cstack.c xdisplaymap), borrowed from where
 * it lies, and is held and borrowed as a channel is (hold_channel) until
 * every argument is evaluated. A pinned copy goes to no parameter, a
 * reference one included, whose links the callee would read. */
static uint32_t walk_args(
    struct stacks* st,
    uint32_t       first,
    uint32_t       list,
    struct xr*     args,
    enum args_kind kind,
    uint32_t       sig,
    uint32_t       callee,
    uint32_t*      held) {
    uint32_t         count = 0;
    char             buf[TYPE_STR_MAX];
    char             buf2[TYPE_STR_MAX];
    struct hold_save hs;
    hold_begin(st, &hs);
    /* Decision: the blocks after the other arguments, as they run: inside
     * the call, every argument evaluated, so that what a block moves or
     * shrinks of its outside meets the arguments moved and held. */
    for (uint32_t pass = 0; pass < 2; pass++) {
        uint32_t l = list;
        count = 0;
        for (uint32_t a = first; a != 0 && count < FN_PARAMS_MAX; a = at(st, a)->next, count++) {
            uint32_t pt = l != 0 ? ty(st, l)->a : 0;
            int      block = at(st, a)->kind == N_BLOCK;
            if (l != 0) {
                l = ty(st, l)->b;
            }
            if (block != (int)pass) {
                continue;
            }
            if (held != NULL) {
                held[count] = 0;
            }
            if (block) {
                walk_block_arg(st, a, pt, &args[count]);
                continue;
            }
            uint32_t pos =
                held != NULL && pt != 0 && !type_borrows(st->ck, pt) ? P_VALUE | P_MOVE : P_VALUE;
            xwalk(st, a, pos, &args[count]);
            if (kind == ARGS_CALL && st->inst != 0 && (pos & P_MOVE) && is_varsize(st, ntype(st, a))
                && callee != 0 && arg_copied(st, a, count, first, sig, callee))
            {
                st->items[item_add(st, 0, a, stack_take(st, 1), 0)].copy = 1;
            }
            /* Unlike a call, a spawn consumes its arguments together. */
            if (kind == ARGS_TASK && (pos & P_MOVE))
                hold_capture(st, a, &args[count]);
            as_borrow(
                st, pt, &args[count]); /* a value given at a reference: as ref_root roots it */
            struct root r = arg_root(st, pt, &args[count]);
            global_hold(st, r); /* until the call's arguments are evaluated */
            if (held == NULL && has_handle(st, args[count].type)) {
                hold_channel(st, a, &args[count]);
            } else if (held != NULL && args[count].wide) {
                lent_root(st, r, 1); /* every root it may reach, for the scope */
            } else if (held != NULL && r.kind == R_BIND && !held_get(st, r.id)) {
                held[count] = r.id; /* the call's until it returns (call_shrinks) */
                held_set(st, r.id, 1);
            }
            if (pt != 0 && !type_borrows(st->ck, pt)) {
                place_text(st, a, buf, 0);
                /* a parameter that holds links not under a buffer or an
                 * arr is pinned (bind_new); one whose links lie only
                 * there is not, so a part is refused here */
                copied_check(st, &args[count], held == NULL || !has_link(st, pt), buf);
            } else if (pt != 0 && held != NULL && args[count].pinned) {
                /* the callee reads its links where it lies (part_read) */
                uint32_t t = type_through(st->ck, args[count].type);
                if (ty(st, t)->kind == TY_VIEW) {
                    t = ty(st, t)->a; /* the copy a view reaches */
                }
                place_text(st, a, buf, 0);
                check_error(
                    st->ck,
                    E_LINK,
                    "Link",
                    "%s is a copy of %s, which holds links",
                    buf,
                    type_str(st->ck, t, buf2));
            }
        }
    }
    if (held == NULL) {
        hold_end(st, &hs);
    } else {
        if (kind == ARGS_TASK)
            memcpy(st->borrowed, hs.borrowed, sizeof hs.borrowed);
        st->gheld = hs.gheld; /* the call's own shrinks and wait are checked against args */
    }
    return count;
}

/* Whether a value of type t only reads through the references it holds:
 * a slice, or a tuple of slices and of values that hold no reference.
 * Static data such a value may point into beside another root neither
 * ends nor shrinks, and nothing is written into it through the value, so
 * the other root alone bounds the value: it is no second root that makes
 * it wide (join_into, call_root). Decision: a slice alone, since static
 * data is also raw memory (N_AT), which a view or a ref writes. */
static int read_only(struct stacks* st, uint32_t t) {
    const struct type* x = ty(st, type_through(st->ck, t));
    if (x->kind == TY_SLICE) {
        return 1;
    }
    if (x->kind != TY_TUPLE) {
        return 0;
    }
    for (uint32_t l = x->a; l != 0; l = ty(st, l)->b) {
        uint32_t p = type_through(st->ck, ty(st, l)->a);
        if (ty(st, p)->kind != TY_SLICE && (is_ref_type(st, p) || has_root(st, p))) {
            return 0;
        }
    }
    return 1;
}

/* The root of a call's result from the callee's summary: the shortest-lived
 * of the arguments the result may be rooted in, with out's wide set when it
 * may be rooted in more than one (join_into), and its far when it may be
 * read out of a value (part_read): by the callee, or as an argument it
 * returns. */
static struct root call_root(
    struct stacks* st, uint32_t g, const struct xr* args, uint32_t nargs, struct xr* out) {
    const struct ginfo* gi = &st->ginfo[g];
    struct root         r = root_of(R_NONE, 0);
    uint32_t            sources = (gi->res_def != 0) + gi->res_wide;
    /* static data beside an argument in a value that only reads is no
     * second source (read_only) */
    sources += gi->res_static && !read_only(st, out->type);
    out->far = gi->res_far;
    for (uint32_t k = 0; k < nargs && k < 32; k++) {
        if ((gi->res_mask >> k) & 1) {
            struct root a = ref_root(st, &args[k]);
            out->wide |= args[k].wide;
            out->far |= args[k].far;
            struct root kept = root_join(st, r, a);
            if (r.kind != R_NONE && a.kind != R_NONE && !root_eq(r, a)) {
                /* None adds no source, in either argument order. */
                sources++;
                lost_note(st, out, root_eq(kept, a) ? r : a); /* as a join's (join_root) */
            }
            lost_note(st, out, args[k].lost);
            r = kept;
        }
    }
    if (r.kind != R_NONE) {
        sources++;
    }
    out->wide |= sources > 1; /* the result is any of them (join_into) */
    if (r.kind == R_NONE && gi->res_def != 0) {
        r = root_of(R_DEF, gi->res_def);
    }
    if (r.kind == R_NONE && gi->res_static) {
        r = root_of(R_STATIC, 0);
    }
    return r;
}

/* A shrink a callee makes of what argument k reaches, made at the call:
 * of field f of the place the argument reaches, or with f 0 of the place
 * as its root has it. Another argument that holds a reference into it,
 * ar its roots (arg_root), is refused, a binding's or a global's that can
 * shrink, and the caller's bindings as at any shrink (shrunk_check). */
static void shrink_arg(
    struct stacks*     st,
    uint32_t           a,
    const struct xr*   xa,
    const struct root* ar,
    uint32_t           na,
    uint32_t           k,
    uint32_t           f) {
    struct xr s = xa[k];
    s.place = ar[k];
    if (f != 0) {
        s.place.field = (uint8_t)f;
    }
    for (uint32_t j = 0; j < na; j++) {
        if (j != k && (s.place.kind == R_BIND || global_shrinks(st, s.place))
            && root_overlap(ar[j], s.place))
        {
            char x[TYPE_STR_MAX];
            shrunk_text(st, a, s.place, x);
            check_error(st->ck, E_SHRUNK, "Shrunk", "%s under argument %u", x, j + 1);
            return;
        }
    }
    if (s.far) {
        s.place = xa[k].place; /* named by what it was read out of (shrunk_check) */
    }
    shrunk_check(st, &s, a, 0);
}

/* What a reference parameter of type t reaches: of ref T and opt ref T,
 * T; of view T, an element. */
static uint32_t ref_target(const struct stacks* st, uint32_t t) {
    while (ty(st, t)->kind == TY_OPT) {
        t = ty(st, t)->a;
    }
    return ty(st, t)->kind == TY_REF || ty(st, t)->kind == TY_VIEW ? ty(st, t)->a : t;
}

/* The shrinks a call makes through its reference parameters, at the
 * arguments' places (lang.md 2, "Binding and references"): what instance
 * g's summary says of each (shrink_note), per field when the argument is
 * its root's whole. A callee with no summary, a block (g 0), shrinks the
 * whole of what each reaches that holds a Memory capability or grows.
 * First the arguments held for the call are let go (walk_args): each
 * shrink is checked against the other arguments instead, and nothing
 * after the call. */
static void call_shrinks(
    struct stacks*   st,
    uint32_t         args,
    uint32_t         list,
    const struct xr* xa,
    uint32_t         na,
    uint32_t         g,
    const uint32_t*  held) {
    struct root ar[FN_PARAMS_MAX];
    uint32_t    pts[FN_PARAMS_MAX];
    for (uint32_t k = 0; k < na; k++) {
        if (held[k] != 0) {
            held_set(st, held[k], 0);
        }
        pts[k] = list != 0 ? ty(st, list)->a : 0;
        if (list != 0) {
            list = ty(st, list)->b;
        }
        ar[k] = arg_root(st, pts[k], &xa[k]);
    }
    uint32_t a = args;
    for (uint32_t k = 0; k < na && a != 0; k++, a = at(st, a)->next) {
        uint32_t pt = pts[k];
        uint64_t m = 0;
        if (g != 0) {
            m = shrink_of(st, g, k);
        } else if (pt != 0 && type_borrows(st->ck, pt)) {
            uint32_t t = ref_target(st, pt);
            m = tinfo_get(st, t, 0)->has_mapping || is_varsize(st, t) ? 1 : 0;
        }
        if (m == 0) {
            continue;
        }
        int whole = is_ref_type(st, xa[k].type) ? xa[k].rtop : xa[k].top;
        if ((m & 1) || !whole) {
            shrink_arg(st, a, xa, ar, na, k, 0);
            continue;
        }
        for (uint32_t f = 1; f < 64; f++) {
            if ((m >> f) & 1) {
                shrink_arg(st, a, xa, ar, na, k, f);
            }
        }
    }
}

/* The globals instance g shrinks (its summary, global_note), shrunk where
 * its call is, as the caller's own shrink would be: refused under an
 * argument for a ref parameter that reaches into one, which the callee
 * holds while it shrinks it, and under a live binding of the caller's
 * that is a reference rooted in one; no value holds such a reference
 * (global_shrinks). d is the callee, for the message. */
static void call_globals(
    struct stacks* st, uint32_t d, uint32_t g, uint32_t list, const struct xr* xa, uint32_t na) {
    char f[TYPE_STR_MAX];
    char x[TYPE_STR_MAX];
    char y[TYPE_STR_MAX];
    root_name(st, root_of(R_DEF, d), f);
    for (uint32_t i = 0; i < st->ck->prog_count; i++) {
        uint32_t    gd = st->ck->prog[i];
        struct root r = root_of(R_DEF, gd);
        if (!global_shrinks(st, r) || (global_bit(st, gd) & st->ginfo[g].globals) == 0) {
            continue;
        }
        global_note(st, gd);
        root_name(st, r, x);
        int      found = 0;
        uint32_t l = list;
        for (uint32_t k = 0; k < na && !found; k++) {
            uint32_t pt = l != 0 ? ty(st, l)->a : 0;
            if (l != 0) {
                l = ty(st, l)->b;
            }
            if (pt != 0 && type_borrows(st->ck, pt) && root_eq(ref_root(st, &xa[k]), r)) {
                check_error(st->ck, E_SHRUNK, "Shrunk", "%s under argument %u, by %s", x, k + 1, f);
                found = 1;
            }
        }
        for (uint32_t b = 1; b < st->bind_count && !found; b++) {
            const struct wbind* wb = &st->binds[b];
            if (wb->kind == WB_BLOCK || moved_get(st, b)) {
                continue;
            }
            if (is_ref_type(st, wb->type) && root_eq(wb->root, r)) {
                check_error(
                    st->ck, E_SHRUNK, "Shrunk", "%s under %s, by %s", x, bind_name(st, b, y), f);
                found = 1;
            }
        }
    }
}

/* A suspension point (lang.md 4, "Suspension points are words"): in a
 * program that starts a coroutine, another may run here and shrink a
 * global, and no binding of the function that shrinks it shows what this
 * one holds. So a live reference into a global that can shrink is E022
 * here, and so is an argument of the suspending call that reaches into
 * one, which the callee may hold across its own (list and xa its
 * parameters and arguments, na 0 for a word). Decision: whether any
 * function shrinks the global is not asked: the reference is taken again
 * after the suspension point; and no value holds one (global_shrinks).
 * Held too is what a value evaluated before the suspension point in the
 * same form reaches (global_hold). In a block, only the block's own
 * bindings and holds are checked: the call that runs it suspends with
 * it, and checks its outside there. */
static void wait_check(struct stacks* st, uint32_t list, const struct xr* xa, uint32_t na) {
    char x[TYPE_STR_MAX];
    char y[TYPE_STR_MAX];
    if (!st->co->has_go) {
        return;
    }
    for (uint32_t k = 0; k < na; k++) {
        uint32_t pt = list != 0 ? ty(st, list)->a : 0;
        if (list != 0) {
            list = ty(st, list)->b;
        }
        struct root r = arg_root(st, pt, &xa[k]);
        if (global_shrinks(st, r)) {
            check_error(
                st->ck,
                E_SHRUNK,
                "Shrunk",
                "%s under argument %u across a suspension point",
                root_name(st, r, x),
                k + 1);
            return;
        }
    }
    for (uint32_t i = 0; st->gheld != 0 && i < st->ck->prog_count; i++) {
        struct root r = root_of(R_DEF, st->ck->prog[i]);
        if (global_shrinks(st, r) && (st->gheld & global_bit(st, r.id))) {
            check_error(
                st->ck,
                E_SHRUNK,
                "Shrunk",
                "%s under a reference into it held elsewhere across a suspension point",
                root_name(st, r, x));
            return;
        }
    }
    for (uint32_t b = 1; b < st->bind_count; b++) {
        const struct wbind* wb = &st->binds[b];
        if (wb->depth < st->block_floor) {
            continue; /* the outside of a block: checked at the call that runs it */
        }
        if (wb->kind != WB_BLOCK && !moved_get(st, b) && is_ref_type(st, wb->type)
            && global_shrinks(st, wb->root))
        {
            check_error(
                st->ck,
                E_SHRUNK,
                "Shrunk",
                "%s under %s across a suspension point",
                root_name(st, wb->root, x),
                bind_name(st, b, y));
            return;
        }
    }
}

/* Whether a result of type t is, or has among its results, a value that
 * holds references: a function that builds one from a reference argument
 * puts that reference inside a value. */
static int holds_value(struct stacks* st, uint32_t t) {
    if (ty(st, t)->kind != TY_TUPLE) {
        return !is_ref_type(st, t) && has_root(st, t);
    }
    for (uint32_t l = ty(st, t)->a; l != 0; l = ty(st, l)->b) {
        if (!is_ref_type(st, ty(st, l)->a) && has_root(st, ty(st, l)->a)) {
            return 1;
        }
    }
    return 0;
}

/* Whether a result of type t is, or has among its results, a reference or
 * a value that holds one: has_root does not look into a tuple of results,
 * whose elements are bound by name each with the tuple's root (walk_let),
 * so a call's root is kept for one (walk_call_fn, walk_call_block). */
static int result_refs(struct stacks* st, uint32_t t) {
    if (ty(st, t)->kind != TY_TUPLE) {
        return is_ref_type(st, t) || has_root(st, t);
    }
    for (uint32_t l = ty(st, t)->a; l != 0; l = ty(st, l)->b) {
        if (is_ref_type(st, ty(st, l)->a) || has_root(st, ty(st, l)->a)) {
            return 1;
        }
    }
    return 0;
}

/* A call of a function of the program, through the instance check left on
 * the node. */
static void walk_call_fn(struct stacks* st, uint32_t n, uint32_t d, uint32_t args, struct xr* out) {
    place_call(st, n, st->ck->defs[d].node, args);
    uint32_t  sig = fn_sig(st->ck, d);
    uint32_t  g = st->ck->ninst[n];
    struct xr xa[FN_PARAMS_MAX];
    uint32_t  held[FN_PARAMS_MAX];
    uint32_t  list = sig != TY_ERR ? ty(st, sig)->a : 0;
    if (g) {
        tuple_operands(st, args, list, st->ck->gnodes[g].bindings, 1);
    }
    uint32_t na = walk_args(st, args, list, xa, ARGS_CALL, st->ck->defs[d].type, g, held);
    call_shrinks(st, args, list, xa, na, g, held);
    if (g != 0 && st->ginfo[g].globals != 0) {
        call_globals(st, d, g, list, xa, na);
    }
    if (g != 0 && st->co->suspends[g]) {
        wait_check(st, list, xa, na);
    }
    xr_none(out, ntype(st, n));
    if (!result_refs(st, out->type)) {
        return;
    }
    if (g == 0) {
        out->root = root_of(R_STATIC, 0);
    } else {
        out->root = call_root(st, g, xa, na, out);
    }
    /* a reference is where it points; a value lies in its own temporary
     * (xwalk), and a reference read out of it is rooted where its
     * references point (part_read) */
    if (is_ref_type(st, out->type) || ty(st, out->type)->kind == TY_TUPLE) {
        out->place = out->root;
    }
    if (global_shrinks(st, out->root) && holds_value(st, out->type)) {
        char x[TYPE_STR_MAX];
        char f[TYPE_STR_MAX];
        check_error(
            st->ck,
            E_ROOT,
            "RootEscapes",
            "%s -> the result of %s",
            root_name(st, out->root, x),
            root_name(st, root_of(R_DEF, d), f));
    }
}

/* A call through a fn-typed parameter: the block is the caller's, so its
 * result is rooted as a reference parameter's is. Decision: the block
 * parameter itself is that root, and the caller maps it to the block's
 * result root at the call site. */
static void walk_call_block(
    struct stacks* st, uint32_t n, uint32_t b, uint32_t args, struct xr* out) {
    struct xr xa[FN_PARAMS_MAX];
    uint32_t  held[FN_PARAMS_MAX];
    uint32_t  list = ty(st, st->binds[b].type)->a;
    tuple_operands(st, args, list, NULL, 1);
    /* the block this instance was given for b, the k-th declared block parameter */
    uint32_t k = 0;
    for (uint32_t p = 1; p < b; p++) {
        k += st->binds[p].kind == WB_BLOCK;
    }
    const struct gnode* gn = &st->ck->gnodes[st->inst];
    uint32_t block = st->binds[b].kind == WB_BLOCK && k < gn->nblocks ? gn->blocks[k] : 0;
    uint32_t na = walk_args(st, args, list, xa, ARGS_CALL, st->binds[b].type, block, held);
    call_shrinks(st, args, list, xa, na, 0, held);
    place_call(st, n, st->ck->gnodes[block].def, args);
    if (block != 0 && st->co->suspends[block]) {
        wait_check(st, list, xa, na);
    }
    xr_none(out, ntype(st, n));
    if (result_refs(st, out->type)) {
        out->root = root_of(R_BIND, b);
        out->place = out->root;
    }
}

/* A view, slice or ref can reach any part of a mapped element. Mark
 * each layout once, after tinfo has ruled out cycles and excessive depth. */
static void mark_mapped(struct stacks* st, uint32_t t, uint32_t depth) {
    struct tinfo* info = tinfo_get(st, t, 0);
    if (info->mapped)
        return;
    if (depth > TINFO_DEPTH_MAX) {
        check_error(st->ck, 4, "Limit", "mapped types nest deeper than %u", TINFO_DEPTH_MAX);
        return;
    }
    info->mapped = 1;
    const struct type* x = ty(st, t);
    if (x->kind == TY_FIX) {
        mark_mapped(st, x->a, depth + 1);
    } else if (x->kind == TY_REC) {
        const struct node* body = at(st, at(st, st->ck->defs[x->a].node)->a);
        for (uint32_t p = body->a; p; p = at(st, p)->next)
            mark_mapped(st, field_type(st->ck, p), depth + 1);
    }
}

static void walk_builtin(struct stacks* st, uint32_t n, uint32_t s, struct xr* out) {
    const struct builtin* bi = sys_at(s);
    uint32_t              args = at(st, n)->b;
    struct xr             xa[FN_PARAMS_MAX];
    char                  buf[TYPE_STR_MAX];
    xr_none(out, ntype(st, n));
    switch (bi->special) {
        case SB_PUSH: {
            /* the value, then the buffer, as the emitter evaluates them,
             * the value's references held; but an element holding slices,
             * a construction too, which is built where it goes, after the
             * slot (lang/cstack.c push_holder): the buffer, then the
             * value, the buffer held, each buffer a wide one may be */
            struct hold_save hs;
            uint32_t         v = at(st, args)->next;
            uint32_t pos = push_slice(st, ntype(st, args)) ? P_VALUE | P_MOVE : P_SINK | P_MOVE;
            uint32_t xt = type_through(st->ck, ntype(st, args));
            hold_begin(st, &hs);
            if (type_is_sized(st->ck, xt) && is_varsize(st, ty(st, xt)->a)) {
                xwalk(st, args, P_VALUE, &xa[0]);
                hold_wide(st, xa[0].place, xa[0].wide, 0);
                xwalk(st, v, pos, &xa[1]);
            } else {
                xwalk(st, v, pos | (at(st, v)->kind == N_CONS ? P_PLACE : 0), &xa[1]);
                hold_before_place(st, v, &xa[1]);
                xwalk(st, args, P_VALUE, &xa[0]);
            }
            hold_end(st, &hs);
            uint32_t through = type_through(st->ck, xa[0].type);
            uint32_t elem = type_is_sized(st->ck, through) ? ty(st, through)->a : TY_ERR;
            char     where[TYPE_STR_MAX];
            place_text(st, at(st, args)->next, buf, 0);
            place_text(st, args, where, 0);
            store_check(st, xa[0].place, xa[0].wide || xa[0].far, elem, &xa[1], buf, where);
            out->root = xa[0].place;
            out->place = out->root;
            out->far = xa[0].far;
            out->pinned = xa[0].pinned && holds_links(st, out->type); /* into the copy */
            return;
        }
        case SB_OBJREF:
            xwalk(st, args, P_VALUE, &xa[0]);
            out->root = out->place = xa[0].place;
            out->wide = xa[0].wide;
            out->far = xa[0].far;
            return;
        case SB_NEWOBJ: {
            uint32_t b = at(st, args)->next;
            uint32_t t = ty(st, ntype(st, args))->a;
            int      build = is_varsize(st, t) && t != ntype(st, b);
            xwalk(st, args, P_VALUE, &xa[0]);
            if (build)
                item_add(st, 0, n, stack_take(st, 1), 0);
            xwalk(st, b, build ? P_SINK : P_VALUE, &xa[0]);
            copied_check(st, &xa[0], 1, "the child initializer");
            return;
        }
        case SB_OPENOBJ:
        case SB_MOVEOBJ:
            for (uint32_t a = args; a; a = at(st, a)->next)
                xwalk(st, a, P_VALUE, &xa[0]);
            return;
        case SB_TRIM:
            xwalk(st, args, P_VALUE, &xa[0]);
            shrunk_check(st, &xa[0], args, 0);
            return;
        case SB_CLONE: xwalk(st, args, P_VALUE, &xa[0]); return;
        case SB_DROP:
            /* A drop of the reserved owner abandons its claim. */
            if (at(st, args)->kind == N_NAME)
                bit_set(st->reserved, find_bind(st, at(st, args)->tok), 0);
            /* drop h: what is rooted in the handle dangles, and the binding
             * is dead after (lang.md 4). */
            xwalk(st, args, P_VALUE, &xa[0]);
            shrunk_check(st, &xa[0], args, 0);
            if (at(st, args)->kind == N_NAME) {
                uint32_t b = find_bind(st, at(st, args)->tok);
                if (b != 0) {
                    consume(st, b, 1);
                }
            }
            return;
        case SB_CHANNEL:
        case SB_FRAMES:
        case SB_INPUTS:
        case SB_SPLIT:
        case SB_DECODE:
        case SB_DISPLAYINFO:
            if (out->type != TY_ERR && bi->special != SB_DECODE && bi->special != SB_DISPLAYINFO) {
                handle_check(st, out->type);
            } else if (out->type != TY_ERR) {
                msg_check(st, ty(st, out->type)->a);
            }
            if (bi->special == SB_DECODE || bi->special == SB_DISPLAYINFO
                || bi->special == SB_SPLIT)
            {
                /* Split takes the Mailbox. Decode and Display only read. */
                uint32_t a = args;
                while (a != 0 && at(st, a)->next != 0) {
                    a = at(st, a)->next;
                }
                xwalk(st, a, P_VALUE | (bi->special == SB_SPLIT ? P_MOVE : 0), &xa[0]);
            }
            return;
        case SB_EMPTY:
        case SB_BINARY:
        case SB_BEDROCK:
        case SB_SOURCEOF:
        case SB_PROG:     return; /* prog f: a hash, rooted nowhere; f is no value */
        case SB_PRINT:
        case SB_COMMIT:   {
            /* every argument evaluated before any is used (lang.md 4) */
            struct hold_save hs;
            hold_begin(st, &hs);
            for (uint32_t a = args; a != 0; a = at(st, a)->next) {
                xwalk(st, a, P_VALUE, &xa[0]);
                hold_value(st, a, &xa[0]); /* a buffer printed is read in place */
            }
            hold_end(st, &hs);
            return;
        }
        case SB_LOAD: {
            /* the type's words, the bytes and the offset: the offset
             * evaluated first and the bytes last (lang/cmsg.c xload) */
            uint32_t a = args;
            uint32_t prev = 0;
            for (; a != 0 && at(st, a)->next != 0; a = at(st, a)->next) {
                prev = a;
            }
            if (a != 0) {
                xwalk(st, a, P_VALUE, &xa[0]);
            }
            if (prev != 0) {
                xwalk(st, prev, P_VALUE, &xa[0]);
            }
            return;
        }
        case SB_CONV:
            if (args != 0) {
                xwalk(st, args, P_VALUE, &xa[0]);
            }
            return;
        default: break;
    }
    uint32_t sig = st->ck->sys_sig[s - 1];
    if (strcmp(bi->name, "sendraw") == 0) {
        /* the channel, the gift and then the bytes, as the emitter
         * evaluates them (lang/cmsg.c xsendraw), the bytes used where they
         * are taken; the gift's binding is dead after, and a Memory's
         * capability and mapping stay (P_KEPT), where a channel's handle
         * has no view rooted in it */
        uint32_t         ch = args;
        uint32_t         msg = ch != 0 ? at(st, ch)->next : 0;
        uint32_t         gift = msg != 0 ? at(st, msg)->next : 0;
        struct hold_save hs;
        if (gift == 0) {
            return; /* reported by the checker */
        }
        xwalk(st, ch, P_VALUE, &xa[0]);
        hold_begin(st, &hs);
        hold_channel(st, ch, &xa[0]); /* read first */
        xwalk(st, gift, P_VALUE | P_MOVE | P_KEPT, &xa[2]);
        xwalk(st, msg, P_VALUE, &xa[1]);
        hold_end(st, &hs);
        return;
    }
    if (strncmp(bi->name, "std.atomic.", 11) == 0 && strcmp(bi->name, "std.atomic.fence") != 0) {
        /* an atomic's offset and values evaluated first and its bytes
         * last, as a store's (lang/cmsg.c xatomic) */
        if (args == 0) {
            return; /* reported by the checker */
        }
        uint32_t na = 1;
        for (uint32_t a = at(st, args)->next; a != 0 && na < FN_PARAMS_MAX; a = at(st, a)->next) {
            xwalk(st, a, P_VALUE, &xa[na++]);
        }
        xwalk(st, args, P_VALUE, &xa[0]);
        return;
    }
    if (strcmp(bi->name, "encode") == 0 || strcmp(bi->name, "store") == 0) {
        /* bytes carry a flat value (lang.md 3, "Messages are flat") and no
         * handle, which is a right rather than bytes; store takes a
         * fixed-size value, since a variable-size one is decoded back from
         * bytes nowhere yet (Decision). A store's offset and value are
         * evaluated first and its bytes last (lang/cmsg.c xstore). */
        uint32_t na = 0;
        if (strcmp(bi->name, "encode") == 0) {
            na = walk_args(st, args, ty(st, sig)->a, xa, ARGS_BUILTIN, 0, 0, NULL);
        } else if (args != 0 && at(st, args)->next != 0 && at(st, at(st, args)->next)->next != 0) {
            uint32_t off = at(st, args)->next;
            uint32_t val = at(st, off)->next;
            xwalk(st, off, P_VALUE, &xa[1]);
            xwalk(st, val, P_VALUE, &xa[2]);
            place_text(st, val, buf, 0);
            copied_check(st, &xa[2], 1, buf); /* as walk_args checks a builtin's */
            xwalk(st, args, P_VALUE, &xa[0]);
            na = 3;
        }
        if (na == 0 || xa[na - 1].type == TY_ERR) {
            return;
        }
        const struct xr* v = &xa[na - 1];
        msg_check(st, v->type);
        if (has_handle(st, v->type)) {
            check_error(
                st->ck,
                E_SCHEMA,
                "Schema",
                "%s holds a handle, which bytes cannot carry",
                type_str(st->ck, v->type, buf));
        } else if (strcmp(bi->name, "store") == 0 && is_varsize(st, v->type)) {
            check_error(
                st->ck,
                E_STACKS,
                "Stacks",
                "store takes a fixed-size value, got %s",
                type_str(st->ck, v->type, buf));
        }
        return;
    }
    if (strcmp(bi->name, "send") == 0 || strcmp(bi->name, "std.mailbox.post") == 0) {
        /* a new value sent lives on a temporary stack of the sender's until
         * the receiver has copied it (Decision: the channel copies, so the
         * value is built where a value is, not where it goes) */
        struct hold_save hs;
        xwalk(st, args, P_VALUE, &xa[0]);
        /* the channel is read before the value (lang/cco.c xsend), a
         * handle borrowed from where it lies, which a shrink would drop
         * and a move would take: held while the value is walked */
        hold_begin(st, &hs);
        hold_channel(st, args, &xa[0]);
        struct offers  attaching = { 0 };
        struct offers* outer = st->offers;
        st->offers = &attaching;
        uint32_t send = !strcmp(bi->name, "send") ? P_SEND : 0;
        xwalk(st, at(st, args)->next, P_VALUE | P_MOVE | send, &xa[1]);
        st->offers = outer;
        if (attaching.count)
            place_export(st, args);
        for (uint32_t i = 0; i < attaching.count; i++) {
            uint32_t b = attaching.binding[i];
            st->binds[b].offered = 0;
            bit_set(st->reserved, b, 1);
        }
        hold_end(st, &hs);
        place_text(st, at(st, args)->next, buf, 0);
        copied_check(st, &xa[1], 1, "the message");
        uint32_t elem = ty(st, xa[0].type)->a;
        if (slice_message(st, xa[1].type)
            || (elem != xa[1].type && ty(st, elem)->kind == TY_OPT && is_varsize(st, elem)))
        {
            item_add(st, 0, n, stack_take(st, 1), 0); /* packed message while send waits */
        }
        if (!strcmp(bi->name, "send"))
            wait_check(st, 0, NULL, 0);
        return;
    }
    if (!strcmp(bi->name, "recordmount")) {
        xwalk(st, args, P_VALUE | P_MOVE, &xa[0]);
        return;
    }
    if (!strcmp(bi->name, "recordmap")) {
        /* Decision: the bytes are mapped until the cell ends, so they are
         * static data, and the handle is the runtime's: moved in. */
        xwalk(st, args, P_VALUE | P_MOVE, &xa[0]);
        xwalk(st, at(st, args)->next, P_VALUE, &xa[1]);
        out->root = root_of(R_STATIC, 0);
        return;
    }
    if (!strncmp(bi->name, "std.mailbox.", 12) || !strncmp(bi->name, "std.replica.", 12)
        || !strncmp(bi->name, "std.kvts.", 9) || !strcmp(bi->name, "std.crypto.aes")
        || !strcmp(bi->name, "std.blit") || !strcmp(bi->name, "recordread")
        || !strcmp(bi->name, "recordhash") || !strcmp(bi->name, "recordhashstep"))
    {
        /* Native calls read earlier views after evaluating later arguments. */
        uint32_t held[FN_PARAMS_MAX], list = ty(st, sig)->a;
        uint32_t na = walk_args(st, args, list, xa, ARGS_BUILTIN, 0, 0, held);
        call_shrinks(st, args, list, xa, na, 0, held);
        return;
    }
    if (!strcmp(bi->name, "map") && args) {
        uint32_t result = out->type;
        if (ty(st, result)->kind == TY_OPT)
            result = ty(st, result)->a;
        uint32_t elem = ty(st, result)->a;
        if (!tinfo_get(st, elem, 0)->plain)
            check_error(
                st->ck,
                E_SCHEMA,
                "Schema",
                "map requires plain elements, got %s",
                type_str(st->ck, elem, buf));
        else
            mark_mapped(st, elem, 0);
        while (at(st, args)->next)
            args = at(st, args)->next; /* only the handle is evaluated */
    }
    uint32_t na = walk_args(st, args, ty(st, sig)->a, xa, ARGS_BUILTIN, 0, 0, NULL);
    if (!strcmp(bi->name, "recv") || !strcmp(bi->name, "yield")) {
        wait_check(st, 0, NULL, 0);
    }
    if ((strcmp(bi->name, "map") == 0 && na == 1)
        || (strcmp(bi->name, "std.display.map") == 0 && na == 2))
    {
        /* Decision: a view of a mapped object is rooted at the handle it
         * was mapped through, a place, one a returned reference reaches or
         * the places a choice lends; a handle in no storage is not mapped
         * (inplace_check). A handle reached through a reference read out
         * of a value (part_read) is in storage, the referent's, though the
         * value is none: the view is rooted where the value is, a
         * temporary's for one not bound. A frame buffer of the Display is
         * mapped the same way and rooted the same way. */
        out->root = xa[0].place;
        out->place = out->root;
        out->wide = xa[0].wide;
        out->far = xa[0].far;
    }
}

static void walk_call(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    const struct node* e = at(st, n);
    uint32_t           tok = at(st, e->a)->tok;
    if (st->ck->u->toks[tok].kind == T_UPPER) {
        /* Some v: the value's roots are the opt's, and the opt takes it */
        xwalk(st, e->b, P_SINK | (pos & (P_MOVE | P_KEPT | P_SEND)), out);
        out->type = ntype(st, n);
        out->is_place = 0;
        return;
    }
    uint32_t b = find_bind(st, tok);
    if (b != 0) {
        walk_call_block(st, n, b, e->b, out);
        return;
    }
    uint32_t s = builtin_of(st->ck, n);
    if (s) {
        if (sys_at(s)->special == SB_LEND) {
            xr_none(out, ntype(st, n));
            if (!(pos & P_SEND)) {
                check_error(st->ck, E_MOVED, "Moved", "lend belongs in the value of send");
                return;
            }
            struct xr m;
            xwalk(st, e->b, P_VALUE, &m);
            uint32_t owner = find_bind(st, at(st, e->b)->tok);
            if (!owner || st->binds[owner].depth < st->block_floor) {
                check_error(
                    st->ck, E_MOVED, "Moved", "lend needs an owner in this function or block");
                return;
            }
            shrunk_check(st, &m, e->b, 0);
            if (st->offers->count == CAPS_MAX) {
                check_error(st->ck, 4, "Limit", "too many loans in a message");
                return;
            }
            st->offers->binding[st->offers->count++] = owner;
            st->binds[owner].offered = 1;
            return;
        }
        walk_builtin(st, n, s, out);
        return;
    }
    uint32_t d = names_lookup(st->ck, tok);
    if (d != 0) {
        walk_call_fn(st, n, d, e->b, out);
        return;
    }
}

/* Whether the field p is the handle an in field of fields names. */
static int is_in_handle(const struct stacks* st, uint32_t fields, uint32_t p) {
    for (uint32_t q = fields; q != 0; q = at(st, q)->next) {
        if (at(st, q)->b != 0 && tok_eq(st->ck, at(st, q)->b, at(st, p)->tok)) {
            return 1;
        }
    }
    return 0;
}

/* The binding a construction's arguments move into the field named tok:
 * the one its value names, or 0 for a value that is no binding. */
static uint32_t cons_binding(
    const struct stacks* st, uint32_t args, uint32_t fields, uint32_t tok) {
    uint32_t next = fields;
    for (uint32_t a = args; a != 0; a = at(st, a)->next) {
        uint32_t p = given_field(st->ck, fields, a, &next);
        if (p != 0 && tok_eq(st->ck, at(st, p)->tok, tok)) {
            const struct node* v = at(st, at(st, a)->kind == N_NAMED ? at(st, a)->a : a);
            if (v->kind != N_NAME || st->ck->u->toks[v->tok].kind != T_LOWER) {
                return 0;
            }
            return find_bind(st, v->tok);
        }
    }
    return 0;
}

/* Item { 1, 0 }, Circle { r }: the fields built in place. A ref placed in a
 * link field makes the construction need that root as its storage's; a
 * reference placed in a ref field makes the construction carry its root.
 * A view placed in an in field is rooted in the binding the construction
 * moves into the handle's field, or it is E021, and is the record's own,
 * so it carries no root (lang.md 2, "Binding and references"). A
 * reference into a global that can shrink goes into no field but a link
 * (global_shrinks). Walk fixed operands before fields built in place,
 * even when named out of order (cexpr.c cons_values, cons_store). An
 * await in the latter cannot release a binding for the former. Among
 * fixed operands walk handles named by in fields last, so their views
 * are read before the move (P_ALONG). A field's reference holds its root while
 * the value is built (held_get, global_hold), so that a later field's
 * shrink of it is refused: a slice's elements and a link's target are read
 * at the store, after every field's value; after, the value carries the
 * root wherever it goes, a binding, an argument, a store, each of which
 * holds it. */
static void walk_cons(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    const struct node* e = at(st, n);
    uint32_t           d = names_lookup(st->ck, e->tok);
    uint32_t           fields = 0;
    char               buf[TYPE_STR_MAX];
    struct hold_save   hs;
    xr_none(out, ntype(st, n));
    hold_begin(st, &hs);
    d = d != 0 ? def_in_type(st->ck, ntype(st, n), d) : 0; /* a generic type's instance */
    if (d != 0 && st->ck->defs[d].kind == D_VARIANT) {
        fields = at(st, st->ck->defs[d].node)->a;
    } else if (d != 0) {
        fields = at(st, at(st, st->ck->defs[d].node)->a)->a;
    }
    uint32_t captured[FIELDS_MAX] = { 0 };
    uint32_t passes = is_varsize(st, ntype(st, n)) ? 3 : 2;
    for (uint32_t pass = 0; pass < passes; pass++) {
        uint32_t next = fields;
        uint32_t i = 0;
        for (uint32_t a = e->a; a != 0; a = at(st, a)->next, i++) {
            /* cons_store consumes a fixed field before building any
             * variable-size fields that follow it in source order. */
            if (pass == 2 && i < FIELDS_MAX && captured[i]) {
                uint32_t b = captured[i];
                bit_set(st->borrowed, b, bit_get(hs.borrowed, b));
            }
            uint32_t value = at(st, a)->kind == N_NAMED ? at(st, a)->a : a;
            uint32_t p = given_field(st->ck, fields, a, &next);
            uint32_t ft = p != 0 ? field_type(st->ck, p) : TY_ERR;
            if (!pass)
                place_field(
                    st,
                    n,
                    ty(st, out->type)->kind == TY_REC ? p : 0,
                    value,
                    p ? ft : ntype(st, value));
            int       handle = p != 0 && is_in_handle(st, fields, p);
            struct xr v;
            /* An in field delays the move, not the read of its owner.
             * Borrow that handle from capture until its views are ready. */
            if (handle && at(st, value)->kind == N_NAME) {
                uint32_t b = find_bind(st, at(st, value)->tok);
                if (b && pass == 0) {
                    walk_name(st, value, &v);
                    bit_set(st->borrowed, b, 1);
                } else if (b && pass == 1) {
                    bit_set(st->borrowed, b, bit_get(hs.borrowed, b));
                }
            }
            if (pass != (is_varsize(st, ft) ? 2u : (uint32_t)handle)) {
                continue;
            }
            /* a field's value goes where the construction goes: a function's
             * result keeps what is mapped from a capability in it (P_KEPT) */
            /* a slice field reads its value, which is built nowhere: a new
             * one is a temporary (lang/cstack.c slice_store) */
            uint32_t vpos = ty(st, ft)->kind == TY_SLICE ? P_VALUE : P_SINK;
            /* a variable-size field of a construction rebuilt over its
             * place is built after the place's old handles are dropped
             * (walk_rebuilt) */
            uint32_t rb =
                n == st->rebuilt_cons && p != 0 && is_varsize(st, ft) ? st->rebuilt_bind : 0;
            int was = rb != 0 && bit_get(st->rebuilt, rb);
            if (rb != 0) {
                bit_set(st->rebuilt, rb, 1);
            }
            xwalk(
                st, value, vpos | P_MOVE | (pos & (P_KEPT | P_SEND)) | (handle ? P_ALONG : 0), &v);
            if (rb != 0) {
                bit_set(st->rebuilt, rb, was);
            }
            if (pass != 2 && i < FIELDS_MAX)
                captured[i] = hold_capture(st, value, &v);
            place_text(st, value, buf, 0);
            copied_check(st, &v, !is_ref_type(st, ft), buf); /* a view field takes no copy */
            if (ty(st, ft)->kind == TY_SLICE) {
                /* its elements copied behind the holder at the store, after
                 * every field's value (lang/cexpr.c cons_store): what they
                 * lie in held until then, and no reference kept after */
                hold_before_place(st, value, &v);
                continue;
            }
            as_borrow(st, ft, &v); /* an arr given to a view field is a view of it */
            if (is_ref_type(st, v.type)) {
                global_hold(st, v.root); /* a link's target, a global's, taken at the store */
            }
            if ((p == 0 || at(st, p)->b == 0) && v.wide) {
                lent_mark(st, &v); /* every root it may reach, for the scope */
            } else if ((p == 0 || at(st, p)->b == 0) && v.root.kind == R_BIND) {
                held_set(st, v.root.id, 1); /* the value's while it is built (hold_end) */
            }
            if (p != 0 && at(st, p)->b != 0) {
                uint32_t b = cons_binding(st, e->a, fields, at(st, p)->b);
                /* A named view can precede the handle it belongs to. */
                if (b)
                    bit_set(st->borrowed, b, 1);
                if (v.type != TY_ERR && (b == 0 || v.wide || !root_eq(v.root, root_of(R_BIND, b))))
                {
                    uint32_t rec = st->ck->defs[d].tok;
                    uint32_t f = at(st, p)->tok;
                    check_error(
                        st->ck,
                        E_ROOT,
                        "RootEscapes",
                        "%s -> %.*s.%.*s",
                        v.wide ? "a view with several possible roots" : root_name(st, v.root, buf),
                        tok_len(st->ck, rec),
                        tok_text(st->ck, rec),
                        tok_len(st->ck, f),
                        tok_text(st->ck, f));
                }
                continue;
            }
            if (global_shrinks(st, v.root) && !is_link_type(st, ft)) {
                uint32_t rec = st->ck->defs[d].tok;
                uint32_t f = at(st, p != 0 ? p : a)->tok;
                check_error(
                    st->ck,
                    E_ROOT,
                    "RootEscapes",
                    "%s -> %.*s.%.*s",
                    root_name(st, v.root, buf),
                    tok_len(st->ck, rec),
                    tok_text(st->ck, rec),
                    tok_len(st->ck, f),
                    tok_text(st->ck, f));
                continue;
            }
            if (is_link_type(st, ft) && links(st, v.type) && v.root.kind != R_NONE) {
                if (v.wide || (out->link.kind != R_NONE && !root_eq(out->link, v.root))) {
                    check_error(st->ck, E_LINK, "Link", "links into two roots in one value");
                }
                out->link = v.root;
            } else {
                if (v.wide
                    || (out->root.kind != R_NONE && v.root.kind != R_NONE
                        && !root_eq(out->root, v.root)))
                {
                    out->wide = 1; /* references into two roots: bounded by both (return_check) */
                }
                join_root(st, out, v.root);
                lost_note(st, out, v.lost);
                out->far |= v.far; /* what a match reads out of it unstored (bind_arm) */
            }
        }
    }
    /* assign_cons and push_cons still have to evaluate the destination.
     * Their enclosing hold ends after that evaluation. */
    if (!(pos & P_PLACE))
        hold_end(st, &hs);
}

/* spawn cell f args: the arguments are the new cell's first message (lang.md 4,
 * "Cells"), so each parameter's type is a message type, flat and
 * described. Decision: each is fixed-size, since the first message is one
 * record of them at constant offsets; a variable-size argument comes with
 * the program that needs one. */
static void spawn_params(struct stacks* st, uint32_t n, uint32_t sig) {
    struct checker* ck = st->ck;
    uint32_t        g = ck->ninst[n];
    char            buf[TYPE_STR_MAX];
    uint32_t        k = 0;
    if (g == 0) {
        return; /* reported by the checker */
    }
    for (uint32_t l = ty(st, sig)->a; l != 0; l = ty(st, l)->b) {
        uint32_t pt = type_subst(ck, ty(st, l)->a, ck->gnodes[g].bindings);
        k++;
        if (pt == TY_ERR) {
            continue;
        }
        msg_check(st, pt);
        if (is_varsize(st, pt)) {
            check_error(
                ck,
                E_STACKS,
                "Stacks",
                "argument %u of spawn cell is variable-size, %s; a cell's first message is "
                "fixed-size",
                k,
                type_str(ck, pt, buf));
        }
    }
}

static void walk_prefix(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          v;
    switch (st->ck->u->toks[e->tok].kind) {
        case T_TRY:
            /* recv and await can fill the unwrapped destination directly.
             * Other expressions produce an opt record with its own backing. */
            if ((pos & P_SINK) && slice_message(st, ntype(st, n)) && at(st, e->a)->kind != N_AWAIT)
            {
                const struct node* v = at(st, e->a);
                uint32_t           tok = v->kind == N_CALL ? at(st, v->a)->tok : 0;
                if (!tok || !tok_is(st->ck, tok, "recv") || find_bind(st, tok)
                    || names_lookup(st->ck, tok))
                {
                    pos &= ~P_SINK;
                }
            }
            xwalk(st, e->a, pos, out);
            out->type = ntype(st, n);
            return;
        case T_REF:
            xwalk(st, e->a, P_VALUE, &v);
            xr_none(out, ntype(st, n));
            out->root = ref_root(st, &v);
            out->place = out->root;
            out->pinned = v.pinned;
            out->rtop = is_ref_type(st, v.type) ? v.rtop : v.top;
            out->top = out->rtop;
            out->wide = v.wide;
            out->far = v.far;
            return;
        case T_COPY:
            xwalk(st, e->a, P_VALUE, &v);
            xr_none(out, ntype(st, n));
            /* Decision: copy takes a reference (lang/expr.c). Through one
             * straight to a whole local binding of the function's, whose
             * links point within it (store_check), the copy keeps them, as
             * a let of it does, but as before for links not under a buffer
             * or an arr (has_link). Through any other, which the walk does
             * not know to reach one such whole, it is pinned for links at
             * any depth: a parameter's, a view's, a var reference's, a
             * global's, a call's result, either of two roots (wide). */
            struct root cr = ref_root(st, &v);
            int         whole = !v.wide && v.rtop && cr.kind == R_BIND && !st->binds[cr.id].bparam
                             && st->binds[cr.id].kind == WB_LOCAL;
            out->pinned =
                v.pinned || has_link(st, out->type) || (!whole && has_any_link(st, out->type));
            if (has_root(st, out->type)) {
                out->root = v.root;
                /* Copying a reference keeps all its possible roots. For a
                 * value selected from two places only the read is wide. */
                out->wide = is_ref_type(st, out->type) && v.wide;
            }
            if (!is_varsize(st, out->type)) {
                /* the emitter reads a fixed-size copy where the referent
                 * lies, (*r) (lang/cexpr.c), and copies it where it is used:
                 * the storage it denotes until then */
                out->place = ref_root(st, &v);
                out->pwide = v.wide; /* for a hold of its place, and no more (hold_value) */
            }
            if (has_handle(st, out->type)) {
                /* a copy would be a second holder nothing counted */
                char buf[TYPE_STR_MAX];
                place_text(st, e->a, buf, 0);
                check_error(st->ck, E_MOVED, "Moved", "copy %s holds a handle", buf);
            }
            return;
        default: { /* spawn: the function's arguments as a call's */
            uint32_t call = e->a;
            uint32_t head = at(st, call)->kind == N_CALL ? at(st, call)->a : call;
            uint32_t args = at(st, call)->kind == N_CALL ? at(st, call)->b : 0;
            int      spawn = (e->flags & NF_SPAWN_KIND) != NF_SPAWN_CORO;
            uint32_t word = spawn ? spawn_name_node(st->ck, n) : 0;
            if (word != 0) {
                args =
                    at(st, word)->next; /* a spawn's name is no argument; a coro's literal is one */
            }
            if (spawn) {
                for (uint32_t a = args; a; a = at(st, a)->next)
                    place_export(st, a);
            }
            if (spawn && st->ck->ninst[n] == 0) {
                xwalk(st, head, P_VALUE, &v);
                if (args) {
                    const struct type* target = ty(st, v.type);
                    uint32_t           arg = target->a;
                    /* Keep the target in its place through the last operand,
                     * including a suspension inside that operand. */
                    struct hold_save hs;
                    hold_begin(st, &hs);
                    if (target->kind == TY_PROGRAM)
                        hold_channel(st, head, &v);
                    xwalk(st, args, P_VALUE | P_MOVE, &v);
                    hold_end(st, &hs);
                    copied_check(st, &v, 1, "the program argument");
                    msg_check(st, arg);
                    /* Resolution may park while another coroutine overwrites
                     * the source. A fresh temporary already owns its bytes. */
                    if (target->kind == TY_PROG && st->co->has_go && is_varsize(st, arg)
                        && !copied_out(st, args))
                        item_add(st, 0, n, stack_take(st, 1), 0);
                }
                wait_check(st, 0, NULL, 0);
                xr_none(out, ntype(st, n));
                return;
            }
            uint32_t  d = names_lookup(st->ck, at(st, head)->tok);
            uint32_t  sig = d != 0 ? fn_sig(st->ck, d) : TY_ERR;
            struct xr xa[FN_PARAMS_MAX];
            uint32_t  held[FN_PARAMS_MAX];
            uint32_t  list = sig != TY_ERR ? ty(st, sig)->a : 0;
            place_call(st, n, st->ck->defs[d].node, args);
            int      go = !spawn;
            uint32_t g = st->ck->ninst[n];
            if (go && g) {
                tuple_operands(st, args, list, st->ck->gnodes[g].bindings, 0);
            }
            uint32_t na = walk_args(st, args, list, xa, ARGS_TASK, 0, 0, held);
            xr_none(out, ntype(st, n));
            /* an await's result is rooted nowhere, and the coroutine holds it
             * from its return until then: no reference into a global that
             * can shrink is a coroutine's result (wait_check) */
            if (go && g != 0 && global_shrinks(st, root_of(R_DEF, st->ginfo[g].res_def))) {
                char x[TYPE_STR_MAX];
                check_error(
                    st->ck,
                    E_ROOT,
                    "RootEscapes",
                    "%s -> the coroutine's result",
                    root_name(st, root_of(R_DEF, st->ginfo[g].res_def), x));
            }
            /* Decision: a coroutine borrows nothing. Its frame lasts until
             * it returns, which nothing where it was started bounds:
             * dropping its task cancels it, and a canceled coroutine still
             * runs to its return (lang.md 4, "Structured"). So no argument
             * of spawn coro holds a reference rooted in a binding, a parameter, a
             * temporary or a global that can shrink (wait_check), nor is a
             * block, which reads the starter's frame,
             * and a function's result keeps what it mapped (P_KEPT); a
             * coroutine reads what it was given as a value, a handle moved
             * or cloned in, which it maps itself. A spawn's arguments are
             * copied into another cell (spawn_params). */
            uint32_t a = args;
            for (uint32_t k = 0; k < na && a != 0; k++, a = at(st, a)->next) {
                uint32_t pt = list != 0 ? ty(st, list)->a : 0;
                if (list != 0) {
                    list = ty(st, list)->b;
                }
                if (held[k] != 0) {
                    held_set(st, held[k], 0);
                }
                if (xa[k].type == TY_NEVER)
                    continue; /* no argument escapes on this path */
                struct root r = arg_root(st, pt, &xa[k]);
                int refs = (pt != 0 && type_borrows(st->ck, pt)) || is_ref_type(st, xa[k].type)
                        || has_root(st, xa[k].type);
                if (go && at(st, a)->kind == N_BLOCK) {
                    check_error(st->ck, E_ROOT, "RootEscapes", "a block -> the coroutine");
                } else if (
                    go && refs && (r.kind == R_BIND || r.kind == R_TEMP || global_shrinks(st, r)))
                {
                    char x[TYPE_STR_MAX];
                    check_error(
                        st->ck, E_ROOT, "RootEscapes", "%s -> the coroutine", root_name(st, r, x));
                } else if (
                    spawn && pt != 0 && !type_borrows(st->ck, pt) && !xa[k].pinned
                    && copy_pinned(st, &xa[k]))
                {
                    /* a part copied into the cell's first message, as one
                     * sent is (walk_args left it to the parameter) */
                    char x[TYPE_STR_MAX];
                    place_text(st, a, x, 0);
                    copied_check(st, &xa[k], 1, x);
                }
            }
            if (!go) {
                wait_check(st, 0, NULL, 0); /* spawn waits for the cell's start */
            }
            if (spawn && sig != TY_ERR) {
                spawn_params(st, n, sig);
            }
            return;
        }
    }
}

/* ---- branches, loops and statements ----------------------------------------- */

/* The arms of a match or the cases of a select: each in a scope of its own,
 * the value the shortest-lived of all. */
static void join_into(struct stacks* st, struct xr* out, const struct xr* branch, uint32_t form) {
    struct xr w = *branch;
    out->stacks |= w.stacks;
    as_borrow(st, out->type, &w); /* a branch borrowed as the form's reference */
    const struct xr* v = &w;
    /* the form's type, form: out's may still be its first branch's
     * (walk_if), and a branch may be one part of a tuple (walk_plain) */
    int static_beside =
        (out->root.kind == R_STATIC || v->root.kind == R_STATIC) && read_only(st, form);
    if (v->wide
        || (out->root.kind != R_NONE && v->root.kind != R_NONE && !root_eq(out->root, v->root)
            && !static_beside))
    {
        out->wide = 1; /* a reference of either branch: shrunk_check and stores refuse it */
    }
    join_root(st, out, v->root);
    lost_note(st, out, v->lost);
    out->far |= v->far;
    out->pinned |= v->pinned;
    out->pins |= v->pins;
    out->part |= v->part;
    if (v->link.kind != R_NONE) {
        if (out->link.kind != R_NONE && !root_eq(out->link, v->link)) {
            check_error(st->ck, E_LINK, "Link", "links into two roots in one value");
        }
        out->link = v->link;
    }
}

/* An if, a match or a select is the storage of whichever branch ran where
 * the emitter takes the value by address, a variable-size one (a slice of
 * it) or a Memory capability (map): its storage is the join of every
 * branch's, a place, a block's value or a new value on a temporary, wide
 * where they differ, as a reference's root is (join_into), and a global
 * that can shrink joins only what outlives it (root_join). Decision: a
 * fixed-size value is copied where it is chosen, and joins nothing; and
 * the choice is joined whatever is made of it, so that a growable global
 * chosen beside other storage is refused even where it is only read. A
 * branch with no storage joins nothing, nor does one that never yields
 * (a return, a panic), whose temporary the choice never is (lang/emit.c).
 * first is the first branch that has storage. */
static int by_address(struct stacks* st, uint32_t t) {
    return t != TY_ERR && (is_varsize(st, t) || tinfo_get(st, t, 0)->has_mapping);
}

static int yields_place(const struct xr* v) {
    return v->place.kind != R_NONE && v->type != TY_NEVER;
}

static void join_place(struct stacks* st, struct xr* out, const struct xr* v, int first) {
    if (!yields_place(v)) {
        return;
    }
    if (first || out->place.kind == R_NONE || out->type == TY_NEVER) {
        out->place = v->place;
        out->wide |= v->wide;
        return;
    }
    if (!root_eq(out->place, v->place) || out->place.field != v->place.field || v->wide) {
        out->wide = 1;
    }
    out->place = root_join(st, out->place, v->place);
}

/* Whether a fixed-size value of type t is copied where a choice or a
 * block yields it, into a temporary of the statement, a C local
 * (lang/emit.c): no reference, which is its root's, no two results, whose
 * parts lie where each was (as_borrow), and nothing the emitter takes by
 * address (join_place). */
static int copied(struct stacks* st, uint32_t t) {
    return !is_ref_type(st, t) && ty(st, t)->kind != TY_TUPLE && !by_address(st, t);
}

/* Such a copy: a whole value of its own in the temporary, pinned when it
 * is a copy of a part that holds links (copy_pinned), as a let's copy of
 * one is (bind_new). */
static void copy_into_temp(struct stacks* st, struct xr* out) {
    out->place = root_of(R_TEMP, st->depth + 1);
    out->pinned = copy_pinned(st, out);
    out->part = 0;
}

/* What a choice of an if, a match or a select is where it is used: a
 * reference's place is its root, the join of every branch's (join_into),
 * and a copied value's is the temporary, so that a slice of it or a
 * reference read out of it is rooted there. */
static void choice_place(struct stacks* st, struct xr* out) {
    if (is_ref_type(st, out->type)) {
        out->place = out->root;
    } else if (copied(st, out->type)) {
        copy_into_temp(st, out);
    }
}

static void walk_branch(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    uint32_t mark = wscope_push(st);
    xwalk(st, n, pos, out);
    scope_end(st, mark, pos, out, n, "the branch's value");
}

static void walk_if(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    const struct node* e = at(st, n);
    uint32_t           mark = wscope_push(st);
    struct xr          v;
    struct xr          b;
    struct branches    paths;
    /* if let takes the opt's value: a handle in it moves into the name,
     * which is a copy of it (lang/cexpr.c emit_if), so a new one is a
     * temporary until the statement ends */
    xwalk(st, e->a, e->kind == N_IFLET ? P_VALUE | P_MOVE : P_VALUE, &v);
    if (e->kind == N_IFLET) {
        uint32_t inner = ty(st, v.type)->kind == TY_OPT ? ty(st, v.type)->a : TY_ERR;
        char     buf[TYPE_STR_MAX];
        uint32_t x = bind_new(st, WB_LOCAL, e->tok, NULL, n, inner, &v);
        st->binds[x].node = e->a;
        if (x != 0) {
            bind_name(st, x, buf);
            escape_check(st, root_of(R_BIND, x), &v, buf);
        }
    }
    branches_begin(st, &paths);
    uint32_t then = e->c != 0 ? pos : pos | P_STMT; /* an if without else has no value */
    xwalk(st, e->b, then, out);
    as_borrow(st, ntype(st, n), out);
    scope_end(st, mark, then, out, e->b, "the branch's value"); /* an if let's binding, say */
    int place = by_address(st, ntype(st, n));
    out->is_place = 0;
    branch_end(st, &paths);
    if (e->c != 0) {
        /* borrowed while its bindings are live, as the then branch is */
        uint32_t m = wscope_push(st);
        xwalk(st, e->c, pos, &b);
        as_borrow(st, ntype(st, n), &b);
        scope_end(st, m, pos, &b, e->c, "the branch's value");
        join_into(st, out, &b, ntype(st, n));
        if (place) {
            join_place(st, out, &b, 0);
        }
    }
    branch_end(st, &paths); /* also the implicit empty else */
    branches_join(st, &paths);
    out->type = ntype(st, n);
    choice_place(st, out);
}

/* One arm's names, bound to the variant's fields, read out of the
 * scrutinee as a field is. Returns whether a name holds a handle: the arm
 * takes it out of the scrutinee, which moves as a whole (Decision: the
 * scrutinee is consumed by any arm that binds a handle, since what the
 * other arms would leave of it cannot be told apart statically). */
static int bind_arm(struct stacks* st, uint32_t arm, const struct xr* s) {
    const struct node* a = at(st, arm);
    if (a->a == 0) {
        return 0; /* binds no name: a value, a case of none, several or _ */
    }
    uint32_t scrut = type_through(st->ck, s->type);
    uint32_t d = names_lookup(st->ck, a->tok);
    uint32_t fields = 0;
    uint32_t opt_elem = 0;
    int      handles = 0;
    if (ty(st, scrut)->kind == TY_PACKED) {
        scrut = ty(st, scrut)->a;
    }
    if (ty(st, scrut)->kind == TY_OPT) {
        opt_elem = ty(st, scrut)->a;
    } else if (d != 0 && st->ck->defs[d].kind == D_VARIANT) {
        /* the variant as the enum matched has it: a generic one's instance's */
        fields = at(st, st->ck->defs[def_in_type(st->ck, scrut, d)].node)->a;
    }
    uint32_t f = fields;
    for (uint32_t p = a->a; p != 0; p = at(st, p)->next) {
        uint32_t  decl = opt_elem != 0 ? opt_elem : f != 0 ? field_type(st->ck, f) : TY_ERR;
        struct xr v;
        part_read(st, s, decl, p, &v);
        v.type = read_type(st->ck, decl);
        v.pinned = s->pinned && holds_links(st, v.type); /* by the pattern's type */
        if (opt_elem != 0) {
            v.root = s->root;
            v.place = s->place;
            v.far = s->far;
            v.part = s->part; /* the opt's own value, as an if let's (walk_if) */
        } else if (is_ref_type(st, v.type) || has_root(st, v.type)) {
            /* read out of the scrutinee as a field is (part_read, which saw
             * the pattern's type): rooted in its storage, or, for a
             * construction's or a call's value, where its references are */
            int stored = s->place.kind == R_BIND || s->place.kind == R_DEF;
            v.root = stored ? s->place : s->root;
            if (v.root.kind == R_BIND) {
                v.root.field = 0; /* not a temporary's flag (struct root) */
            }
            if (!stored) {
                v.far = s->far; /* unstored, where its references are */
            }
        }
        handles |= has_handle(st, v.type);
        bind_new(st, WB_LOCAL, at(st, p)->tok, NULL, p, v.type, &v);
        if (f != 0) {
            f = at(st, f)->next;
        }
    }
    return handles;
}

/* The case of the match n that its _ stands for and whose fields hold a
 * handle, by name in *name and *len, or 0: a variant of an enum, or Some
 * of an option, that no arm heads. */
static int blank_handle(struct stacks* st, uint32_t n, const char** name, int* len) {
    const struct node* e = at(st, n);
    uint32_t           s = type_through(st->ck, ntype(st, e->a));
    int                blank = 0;
    if (ty(st, s)->kind == TY_PACKED) {
        s = ty(st, s)->a;
    }
    for (uint32_t arm = e->b; arm != 0; arm = at(st, arm)->next) {
        blank |= at(st, arm)->c == 0;
    }
    if (!blank) {
        return 0;
    }
    if (ty(st, s)->kind == TY_OPT) {
        for (uint32_t arm = e->b; arm != 0; arm = at(st, arm)->next) {
            for (uint32_t h = at(st, arm)->c; h != 0; h = at(st, h)->next) {
                if (tok_is(st->ck, at(st, h)->tok, "Some")) {
                    return 0;
                }
            }
        }
        *name = "Some";
        *len = 4;
        return has_handle(st, ty(st, s)->a);
    }
    if (ty(st, s)->kind != TY_ENUM) {
        return 0;
    }
    /* Bound: the variants, by the arms' heads, by the fields. */
    uint32_t variants = at(st, at(st, st->ck->defs[ty(st, s)->a].node)->a)->a;
    for (uint32_t v = variants; v != 0; v = at(st, v)->next) {
        int covered = 0;
        for (uint32_t arm = e->b; arm != 0 && !covered; arm = at(st, arm)->next) {
            for (uint32_t h = at(st, arm)->c; h != 0 && !covered; h = at(st, h)->next) {
                uint32_t d = at(st, h)->kind == N_NAME ? names_lookup(st->ck, at(st, h)->tok) : 0;
                covered = d != 0 && st->ck->defs[def_in_type(st->ck, s, d)].node == v;
            }
        }
        for (uint32_t f = at(st, v)->a; f != 0 && !covered; f = at(st, f)->next) {
            if (has_handle(st, read_type(st->ck, field_type(st->ck, f)))) {
                *name = tok_text(st->ck, at(st, v)->tok);
                *len = (int)tok_len(st->ck, at(st, v)->tok);
                return 1;
            }
        }
    }
    return 0;
}

static void walk_match(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          s;
    struct branches    paths;
    int                consumed = 0;
    int                first = 1;
    /* An arm takes every handle its variant holds, so a scrutinee that
     * holds one is taken: a binding, a field or an element, under try or
     * not, below, once an arm binds (move_check); anything else now, as a
     * let of it is taken, since move_check sees no binding in it where
     * the emitter moves one: a choice's branch into the choice's
     * temporary, the value Some wraps (lang/emit.c consume). */
    uint32_t sm = e->a;
    while (at(st, sm)->kind == N_PREFIX && st->ck->u->toks[at(st, sm)->tok].kind == T_TRY) {
        sm = at(st, sm)->a;
    }
    uint8_t  sk = at(st, sm)->kind;
    int      later = sk == N_NAME || sk == N_FIELD || sk == N_INDEX;
    uint32_t spos =
        !later && has_handle(st, ntype(st, e->a)) ? P_VALUE | P_TAKEN | P_MOVE : P_VALUE | P_TAKEN;
    xwalk(st, e->a, spos, &s);
    xr_none(out, ntype(st, n));
    out->stacks = 0;
    branches_begin(st, &paths);
    for (uint32_t arm = e->b; arm != 0; arm = at(st, arm)->next) {
        uint32_t  mark = wscope_push(st);
        struct xr v;
        if (bind_arm(st, arm, &s) && !consumed) {
            consumed = 1;
            move_check(st, e->a, P_MOVE, &s);
            memcpy(
                paths.moved,
                st->moved,
                sizeof paths.moved); /* the scrutinee is gone on every path */
        }
        xwalk(st, at(st, arm)->b, pos, &v);
        as_borrow(st, ntype(st, n), &v); /* while the arm's bindings are live */
        scope_end(st, mark, pos, &v, at(st, arm)->b, "the arm's value");
        join_into(st, out, &v, ntype(st, n));
        if (by_address(st, ntype(st, n)) && yields_place(&v)) {
            join_place(st, out, &v, first);
            first = 0;
        }
        branch_end(st, &paths);
    }
    branches_join(st, &paths);
    choice_place(st, out);
    const char* name = NULL;
    int         len = 0;
    if ((consumed || (spos & P_MOVE) != 0) && blank_handle(st, n, &name, &len)) {
        /* Decision: _ takes no handle. A match takes the value matched on
         * every path when an arm binds a handle (bind_arm) or the value is
         * no place (spos), and on _'s nothing would own what the case
         * holds. */
        check_error(
            st->ck,
            13,
            "Discarded",
            "_ stands for %.*s, whose handle no arm takes: give it an arm",
            len,
            name);
    }
}

/* The channels and the values sent are evaluated before any case runs,
 * then one body; the sent values are taken by their send. */
static void walk_select(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    uint32_t         holders[FN_PARAMS_MAX];
    uint32_t         nheld = 0;
    int              first = 1;
    struct branches  paths;
    struct hold_save hs;
    xr_none(out, ntype(st, n));
    out->stacks = 0;
    /* every case's channel and value in order (lang/cco.c emit_select), a
     * channel held from its read until the last case's value is walked */
    hold_begin(st, &hs);
    for (uint32_t c = at(st, n)->a; c != 0; c = at(st, c)->next) {
        const struct node* cs = at(st, c);
        struct xr          v;
        if (cs->a != 0 && tok_is(st->ck, cs->tok, "until")) {
            xwalk(st, cs->a, P_VALUE, &v); /* the deadline, a number */
        } else if (cs->a != 0) {
            struct xr ch;
            xwalk(st, cs->a, P_VALUE, &ch);
            hold_channel(st, cs->a, &ch);
            if (!cs->b) {
                /* These tops are initialized before the choice, so two
                 * parked cases with different headers cannot share one. */
                if (slice_message(st, ty(st, ntype(st, cs->d))->a)) {
                    if (nheld == FN_PARAMS_MAX) {
                        hold_end(st, &hs);
                        check_error(st->ck, 4, "Limit", "more than %u cases", FN_PARAMS_MAX);
                        return;
                    }
                    holders[nheld++] = stack_take(st, 1);
                }
            } else {
                uint32_t ct = ntype(st, cs->a);
                int      optional = ty(st, ct)->kind == TY_OPT;
                if (optional) {
                    ct = ty(st, ct)->a;
                    branches_begin(st, &paths);
                }
                xwalk(st, cs->b, P_VALUE | P_MOVE, &v);
                copied_check(st, &v, 1, "the message");
                if (optional) {
                    branch_end(st, &paths);
                    branch_end(st, &paths); /* None skips the entire value */
                    branches_join(st, &paths);
                }
                /* A later operand can overwrite a place even after moving
                 * its handles. Calls and explicit copies own their storage. */
                uint32_t elem = ty(st, ct)->a;
                if (v.type != TY_NEVER && is_varsize(st, elem)
                    && (slice_message(st, elem) || elem != v.type || !copied_out(st, cs->b)))
                {
                    item_add(st, 0, c, stack_take(st, 1), 0); /* each send case owns its bytes */
                }
            }
        }
    }
    hold_end(st, &hs);
    int waits = 1; /* a select without default suspends */
    for (uint32_t c = at(st, n)->a; c != 0; c = at(st, c)->next) {
        waits &= at(st, c)->a != 0;
    }
    if (waits) {
        wait_check(st, 0, NULL, 0);
    }
    branches_begin(st, &paths);
    uint32_t held = 0;
    for (uint32_t c = at(st, n)->a; c != 0; c = at(st, c)->next) {
        const struct node* cs = at(st, c);
        uint32_t           mark = wscope_push(st);
        struct xr          v;
        if (cs->d != 0) {
            uint32_t t = ntype(st, cs->d);
            if (cs->b == 0 && slice_message(st, ty(st, t)->a)) {
                st->bind_stack = holders[held++];
            }
            bind_new(st, WB_LOCAL, at(st, cs->d)->tok, NULL, cs->d, t, NULL);
        }
        xwalk(st, cs->c, pos, &v);
        as_borrow(st, ntype(st, n), &v);
        scope_end(st, mark, pos, &v, cs->c, "the case's value");
        join_into(st, out, &v, ntype(st, n));
        if (by_address(st, ntype(st, n)) && yields_place(&v)) {
            join_place(st, out, &v, first);
            first = 0;
        }
        branch_end(st, &paths);
    }
    branches_join(st, &paths);
    choice_place(st, out);
}

/* A loop may reuse a buffer on every turn. Its outer bindings must
 * reach every back edge and exit with the same reservations as on entry. */
static void loop_loans(struct stacks* st) {
    if (!st->co->loans || !st->loop_reserved)
        return;
    for (uint32_t b = 1; b < st->bind_count && st->binds[b].depth < st->repeat_floor; b++) {
        if (bit_get(st->reserved, b) != bit_get(st->loop_reserved, b)) {
            char name[TYPE_STR_MAX];
            check_error(
                st->ck,
                E_MOVED,
                "Moved",
                "%s changes loan state in a loop",
                bind_name(st, b, name));
            return;
        }
    }
}

/* A loop's body may not move a binding of the loop's outside (consume);
 * for over elements holding handles would copy them (Decision: refused;
 * index the elements and use them in place). A for over a view, a slice,
 * an arr n T or a buffer n T reads it where it lies, a view's and an arr
 * n T's length once and the others' at each element, so what it lies in
 * is held while the body runs (hold_value), and a shrink of it there, or
 * a suspension point while it is a global's, is refused; a buffer, an arr
 * T and a buffer n T in a binding's own storage (lies_apart) are not
 * held, since the loop checks each element against the length they have
 * when it reaches it, in storage that stays (lang.md 2, "The order of
 * evaluation"). Decision: an arr n T holds its whole place, though one
 * in a growable record's fixed part stays where a whole new value of the
 * record is built; `let a = r.a;` before the loop copies it. */
static void walk_loop(struct stacks* st, uint32_t n, struct xr* out) {
    const struct node* e = at(st, n);
    uint32_t           mark = wscope_push(st);
    uint32_t           saved_floor = st->repeat_floor;
    uint32_t           saved_node = st->repeat_node;
    struct xr          v;
    struct hold_save   hs;
    st->repeat_floor = st->depth;
    st->repeat_node = n;
    uint64_t        entry[SCOPE_MAX / 64];
    const uint64_t* outer = st->loop_reserved;
    memcpy(entry, st->reserved, sizeof entry);
    st->loop_reserved = entry;
    hold_begin(st, &hs);
    if (e->kind == N_WHILE) {
        xwalk(st, e->a, P_VALUE, &v);
    } else if (e->kind == N_FOR) {
        xwalk(st, e->a, P_VALUE, &v);
        uint8_t k = ty(st, type_through(st->ck, v.type))->kind;
        if (k == TY_VIEW || k == TY_SLICE || k == TY_FIX || k == TY_BOUND) {
            hold_value(st, e->a, &v);
        }
        uint32_t  it = ty(st, v.type)->kind == TY_RANGE ? TY_INT : TY_ERR;
        struct xr x;
        xr_none(&x, it);
        if (ty(st, v.type)->kind == TY_RCHAN) {
            it = ty(st, v.type)->a;
            x.type = it;
            wait_check(st, 0, NULL, 0); /* each receive, the body's bindings gone */
        } else if (type_is_sized(st->ck, type_through(st->ck, v.type))) {
            uint32_t decl = ty(st, type_through(st->ck, v.type))->a;
            part_read(st, &v, decl, n, &x);
            it = read_type(st->ck, decl);
            x.type = it;
            if (is_ref_type(st, it) || has_root(st, it)) {
                /* rooted as part_read roots an element, which it could not
                 * tell from the loop's own type */
                x.root = x.place;
                x.root.field = 0;
            }
            if (has_handle(st, it)) {
                char buf[TYPE_STR_MAX];
                place_text(st, e->a, buf, 0);
                check_error(st->ck, E_MOVED, "Moved", "for over %s copies a handle", buf);
            }
        }
        uint32_t b = bind_new(st, WB_LOCAL, e->tok, NULL, n, it, &x);
        if (b != 0) {
            st->binds[b].mut = (e->flags & NF_FOR_VAR) != 0;
        }
    }
    loop_loans(st);
    walk_branch(st, e->kind == N_LOOP ? e->a : e->b, P_STMT, &v);
    loop_loans(st);
    st->loop_reserved = outer;
    wscope_pop(st, mark);
    hold_end(st, &hs);
    st->repeat_floor = saved_floor;
    st->repeat_node = saved_node;
    xr_none(out, ntype(st, n));
}

static void walk_let(struct stacks* st, uint32_t n, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          v;
    char               buf[TYPE_STR_MAX];
    /* A variable-size value is built where the binding is, while it is
     * evaluated (lang/cexpr.c emit_let), and each of two results is
     * copied onto its binding's stack while the next is still read from
     * where the value left it: every binding's stack is taken first, so
     * that no binding of a block inside the value, whose stack its end
     * frees, lies there too. */
    uint32_t pre[FN_PARAMS_MAX];
    uint32_t names = 0;
    uint32_t l = ty(st, ntype(st, e->b))->kind == TY_TUPLE ? ty(st, ntype(st, e->b))->a : 0;
    for (uint32_t p = e->a; p != 0 && names < FN_PARAMS_MAX; p = at(st, p)->next) {
        uint32_t t = ntype(st, e->b);
        if (l != 0) {
            t = ty(st, l)->a;
            l = ty(st, l)->b;
        }
        pre[names++] = is_varsize(st, t) && t != TY_ERR ? stack_take(st, 0) : NO_STACK;
    }
    /* two results are a value the parts are copied from (emit_let): a new
     * part is a temporary until the statement ends */
    xwalk(st, e->b, names == 1 ? P_SINK | P_MOVE : P_VALUE | P_MOVE, &v);
    l = ty(st, v.type)->kind == TY_TUPLE ? ty(st, v.type)->a : 0;
    uint32_t i = 0;
    for (uint32_t p = e->a; p != 0; p = at(st, p)->next, i++) {
        uint32_t t = v.type;
        if (l != 0) {
            t = ty(st, l)->a;
            l = ty(st, l)->b;
        }
        st->bind_stack = i < names ? pre[i] : NO_STACK;
        struct xr vi = v;
        if (ty(st, v.type)->kind == TY_TUPLE) {
            vi.pinned = i < 32 ? (v.pins >> i) & 1 : v.pinned; /* its own result's */
        }
        place_join(st, e->b, p, t);
        uint32_t b = bind_new(st, WB_LOCAL, at(st, p)->tok, NULL, p, t, &vi);
        st->bind_stack = NO_STACK;
        if (b == 0) {
            continue;
        }
        st->binds[b].mut = st->ck->u->toks[e->tok].kind == T_VAR;
        if (st->binds[b].mut && is_ref_type(st, t)) {
            /* a var reference may be retargeted within its root: to the
             * walk it reaches the root's whole (root_overlap) */
            st->binds[b].root.field = 0;
            st->binds[b].rtop = 0;
        }
        bind_name(st, b, buf);
        if (v.link.kind != R_NONE) {
            char x[TYPE_STR_MAX];
            check_error(
                st->ck,
                E_LINK,
                "Link",
                "a link into %s is stored in %s",
                root_name(st, v.link, x),
                buf);
        } else {
            escape_check(st, root_of(R_BIND, b), &v, buf);
        }
    }
    xr_none(out, TY_UNIT);
}

/* x = e, x.f = e, xs[i] = e. A var of reference type retargets to a
 * reference into the same root; a value written through it goes to its
 * root's storage. Decision: a var reference's root is the one it was
 * bound with, for the whole of its scope, so that a retarget inside a
 * loop cannot change what a use before it relied on. */
/* The value n of an assignment to a variable-size place of type pt
 * holding handles reached from binding rb, 0 for any other place: walked
 * with what the emitter builds after the old handles are dropped marked,
 * a construction of pt's variable-size fields (walk_cons, lang/cexpr.c
 * rebuild_cons) and the whole of any other value, a construction of
 * another type too, an opt's or a packed form's, which the emitter
 * builds after the drop, so that a use there of rb is refused
 * (walk_name). */
static void walk_rebuilt(
    struct stacks* st, uint32_t n, uint32_t rb, uint32_t pt, uint32_t pos, struct xr* v) {
    uint32_t cons = st->rebuilt_cons;
    uint32_t bind = st->rebuilt_bind;
    int      was = rb != 0 && bit_get(st->rebuilt, rb);
    if (rb != 0 && at(st, n)->kind == N_CONS && ntype(st, n) == pt) {
        st->rebuilt_cons = n;
        st->rebuilt_bind = rb;
    } else if (rb != 0) {
        bit_set(st->rebuilt, rb, 1);
    }
    xwalk(st, n, pos, v);
    st->rebuilt_cons = cons;
    st->rebuilt_bind = bind;
    if (rb != 0) {
        bit_set(st->rebuilt, rb, was);
    }
}

static void walk_assign(struct stacks* st, uint32_t n, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          pl;
    struct xr          v;
    char               buf[TYPE_STR_MAX];
    char               what[TYPE_STR_MAX];
    /* The value first, then the place, as the emitter evaluates them: a
     * var assigned over holds a value again, moved or not before (lang.md
     * 4), and the value's references are held while the place is walked
     * (hold_before_place). A slice place reads its value, which is built
     * nowhere: a new one is a temporary (lang/cstack.c slice_store). */
    struct hold_save hs;
    uint32_t         vpos = ty(st, ntype(st, e->a))->kind == TY_SLICE ? P_VALUE : P_SINK;
    uint32_t         pt = type_through(st->ck, ntype(st, e->a));
    uint32_t         pr = place_root(st, e->a);
    int              handles = is_varsize(st, pt) && has_handle(st, pt) && pr != 0;
    /* a variable-size place holding handles, whose old handles the
     * emitter drops before it builds the value there (lang/cexpr.c
     * emit_assign, rebuild_cons): what of the value is built after the
     * drop may not use the binding the place is reached from */
    uint32_t rb = handles ? find_bind(st, at(st, pr)->tok) : 0;
    /* one reached from a global, which a function the value calls may
     * read and no rule here sees: the value is built aside, on a
     * temporary of the assignment's, taken before the value is walked
     * as a construction's is (written_first), and copied in after the
     * drop (lang/cexpr.c assign_aside); the place last, as for a value
     * of fixed size */
    int      aside = handles && place_global(st, pr);
    uint32_t s = aside ? stack_take(st, 1) : NO_STACK;
    hold_begin(st, &hs);
    if (!aside && place_indexed(st, e->a) && is_varsize(st, ntype(st, e->a))) {
        /* an element holding slices, built where it lies after its place
         * (lang/cexpr.c emit_assign): the place, then the value, the
         * buffer held while the value is walked, each buffer a wide one
         * may be */
        xwalk(st, e->a, P_VALUE, &pl);
        hold_wide(st, pl.place, pl.wide, 0);
        walk_rebuilt(st, e->b, rb, pt, vpos | P_MOVE, &v);
    } else {
        if (at(st, e->b)->kind == N_CONS && !is_varsize(st, pt))
            vpos |= P_PLACE;
        walk_rebuilt(st, e->b, rb, pt, vpos | P_MOVE, &v);
        if (aside) {
            item_add(st, 0, n, s, 0);
        }
        if (at(st, e->a)->kind == N_NAME) {
            uint32_t b = find_bind(st, at(st, e->a)->tok);
            if (b != 0) {
                moved_set(st, b, 0);
            }
        }
        hold_before_place(st, e->b, &v);
        xwalk(st, e->a, P_VALUE, &pl);
    }
    hold_end(st, &hs);
    place_text(st, e->a, buf, 0);
    place_text(st, e->b, what, 0);
    xr_none(out, TY_UNIT);
    if (pl.type == TY_ERR) {
        return;
    }
    if (aside && v.link.kind != R_NONE && root_eq(v.link, pl.place)) {
        /* a construction's link into the place's root, an offset from its
         * own field, built on the temporary and copied as bytes: the
         * place's link field is assigned after; a link into another root
         * is store_check's to refuse, and a whole value's links point into
         * itself and move with it */
        char x[TYPE_STR_MAX];
        check_error(
            st->ck,
            E_LINK,
            "Link",
            "a link into %s in the value built aside for %s, which its copy would break",
            root_name(st, v.link, x),
            buf);
        return;
    }
    if (!is_ref_type(st, pl.type) || !is_ref_type(st, v.type)) {
        /* a retarget, of a reference binding or a reference field, drops nothing */
        if (pl.far && has_handle(st, type_through(st->ck, pl.type))) {
            shrunk_check(st, &pl, e->a, 0);
            return;
        }
        assigned_check(st, &pl, e->a);
    }
    uint32_t b = at(st, e->a)->kind == N_NAME ? find_bind(st, at(st, e->a)->tok) : 0;
    if (b != 0 && is_ref_type(st, pl.type)) {
        const struct wbind* wb = &st->binds[b];
        if (is_ref_type(st, v.type)) {
            /* Decision: within its root, as a cursor over a pool moves:
             * a write through the reference, at any point of a loop, is
             * then a write into that root; and so to no reference read out
             * of a value from one that is none (part_read) */
            if (!root_eq(v.root, wb->root) || v.wide || (v.far && !wb->far)) {
                char x[TYPE_STR_MAX];
                check_error(
                    st->ck, E_ROOT, "RootEscapes", "%s -> %s", root_name(st, v.root, x), buf);
            }
            st->binds[b].pinned |= v.pinned; /* into a copy, for the rest of its scope */
            return;
        }
        /* a whole value written through the reference: what the target
         * held is dropped where it lands, and a growable one is rebuilt,
         * as below; a holder of slices appends */
        if (tinfo_get(st, pt, 0)->has_mapping || is_resized(st, pt)) {
            shrunk_check(st, &pl, e->a, 0);
        } else if (has_handle(st, pt)) {
            shrink_note(st, pl.place); /* a caller that read the handle first refuses the call */
        }
        store_check(st, wb->root, wb->wide || wb->far, pt, &v, what, buf);
        return;
    }
    /* A variable-size place given a whole new value is reset and rebuilt
     * (lang.md 3), which shrinks it: a reference into it may not be live.
     * A holder of slices is not: its new elements go behind the old ones,
     * which stay, so a slice borrowed from it reads what it read (lang.md
     * 3, "Slices"). A place holding a Memory capability likewise: the one
     * it held is dropped where the new value lands, and Bedrock unmaps it, so a
     * view mapped through it may not be live, as at its drop (move_check). */
    if (is_resized(st, pl.decl) || tinfo_get(st, pl.decl, 0)->has_mapping) {
        shrunk_check(st, &pl, e->a, 0);
    } else if (has_handle(st, pl.decl)) {
        /* through a ref parameter, or into a global: a caller, or this
         * form, that read the handle first refuses it (call_shrinks,
         * call_globals, global_note) */
        shrink_note(st, pl.place);
        if (global_shrinks(st, pl.place)) {
            global_note(st, pl.place.id);
        }
    }
    store_check(st, pl.place, pl.wide || pl.pfar, pl.decl, &v, what, buf);
}

static void walk_return(struct stacks* st, uint32_t n, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          v;
    if (e->a != 0) {
        /* a return without from in a block returns from the block, its
         * value checked as the block's last value is (walk_block_arg) */
        int      block = e->b == 0 && st->blk_result != 0;
        uint32_t want = block ? st->blk_result : st->fn_result;
        uint32_t saved_want = st->want;
        st->want = want;
        xwalk(st, e->a, P_VALUE | P_MOVE | P_KEPT, &v);
        st->want = saved_want;
        uint32_t target = block ? st->ck->gnodes[st->gnode].def : st->ck->defs[st->ck->def].node;
        place_join(st, e->a, target, v.type);
        as_borrow(st, want, &v);
        if (v.type != TY_UNIT && v.type != TY_NEVER) {
            return_check(
                st,
                &v,
                block ? st->block_floor : 0,
                n,
                block ? "the block's result" : "the result");
        }
    }
    xr_none(out, TY_NEVER);
}

/* Whether a form passes its position to its branches, which then hold
 * the value: no temporary of its own. */
static int propagates(uint8_t kind, const struct stacks* st, uint32_t n) {
    return kind == N_IF || kind == N_IFLET || kind == N_MATCH || kind == N_SELECT || kind == N_BLOCK
        || kind == N_MULTI || (kind == N_PREFIX && st->ck->u->toks[at(st, n)->tok].kind == T_TRY);
}

/* The values a choice's branches yield, each marked lent: what the
 * emitter writes into the choice's temporary from them stays their
 * places', which drop it (lang/cexpr.c semit). Bounded by the depth the
 * parser bounds. */
static void lend_mark(struct stacks* st, uint32_t n) {
    const struct node* e = at(st, n);
    switch (e->kind) {
        case N_IF:
        case N_IFLET:
            lend_mark(st, e->b);
            if (e->c != 0) {
                lend_mark(st, e->c);
            }
            return;
        case N_MATCH:
            for (uint32_t arm = e->b; arm != 0; arm = at(st, arm)->next) {
                lend_mark(st, at(st, arm)->b);
            }
            return;
        case N_SELECT:
            for (uint32_t c = e->a; c != 0; c = at(st, c)->next) {
                lend_mark(st, at(st, c)->c);
            }
            return;
        case N_BLOCK: {
            uint32_t last = e->b;
            while (last != 0 && at(st, last)->next != 0) {
                last = at(st, last)->next;
            }
            if (last != 0) {
                lend_mark(st, last);
            }
            return;
        }
        default: st->lend[n / 8] |= (uint8_t)(1u << (n % 8)); return;
    }
}

/* A value holding a handle where its context does not take it (lang.md
 * 4, "Handles are single-owner"): used in place, a part read out of it,
 * mapped, cloned, awaited, sent or received on. The emitter drops what a
 * binding holds (lang/emit.c handle_drops) and moves anything else into
 * what takes it, so one that lies nowhere, a call's result or a
 * construction, would be dropped by nothing: E013, as a tested one is
 * (lang/expr.c check_cond). A choice whose storage the walk follows
 * (by_address) is the storage of whichever branch ran: where every branch
 * yields a place outside it, a binding or a global, it lends that place,
 * which keeps its value and drops it, and the emitter moves nothing out
 * (lend_mark); where a branch yields a new value or one of its own
 * bindings, whose scope ends before the use (scope_end: a temporary), it
 * is refused as one that lies nowhere, and so is any other choice. A
 * branch's or a block's value is the form's, checked once there
 * (P_TAKEN); a match's scrutinee is not used in place, since the arm that
 * runs takes every handle its variant holds; try's operand is checked as
 * itself, and a field's or an element's base, whose part it is.
 * Decision: refused rather than dropped at the end of its statement by
 * the emitter, which no program needs yet and which would also have to
 * bound what is mapped from it by the statement. */
static void inplace_check(struct stacks* st, uint32_t n, uint32_t pos, const struct xr* out) {
    char buf[TYPE_STR_MAX];
    if ((pos & (P_MOVE | P_SINK | P_STMT | P_TAKEN)) || out->is_place || out->type == TY_ERR
        || is_ref_type(st, out->type) || !has_handle(st, out->type))
    {
        return;
    }
    uint8_t k = at(st, n)->kind;
    if (k == N_FIELD || k == N_INDEX
        || (k == N_PREFIX && st->ck->u->toks[at(st, n)->tok].kind == T_TRY))
    {
        return;
    }
    int choice = k == N_IF || k == N_IFLET || k == N_MATCH || k == N_SELECT || k == N_BLOCK;
    if (choice && by_address(st, out->type)
        && (out->place.kind == R_BIND || out->place.kind == R_DEF))
    {
        lend_mark(st, n);
        return;
    }
    check_error(
        st->ck,
        E_DISCARDED,
        "Discarded",
        "%s, which no binding holds: bind it first",
        type_str(st->ck, out->type, buf));
}

/* The forms with nothing of their own to root: operands walked, the value
 * none, a string literal or an at static. */
static void walk_plain(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          v;
    xr_none(out, ntype(st, n));
    switch (e->kind) {
        case N_MULTI: {
            tuple_operands(st, e->a, ty(st, ntype(st, n))->a, NULL, 0);
            struct hold_save hs; /* each value held while the next is evaluated */
            hold_begin(st, &hs);
            /* the results a, b of a function or block: each borrowed as its
             * own result type is a reference (as_borrow) */
            uint32_t l =
                st->want != 0 && ty(st, st->want)->kind == TY_TUPLE ? ty(st, st->want)->a : 0;
            uint32_t k = 0;
            uint64_t stacks = 0;
            for (uint32_t a = e->a; a != 0; a = at(st, a)->next, k++) {
                uint32_t rt = l != 0 ? ty(st, l)->a : 0; /* the result's own type */
                uint8_t  enclosing = st->tuple_part;
                st->tuple_part |=
                    stack_result_type(st, ntype(st, a), 0) || (rt && stack_result_type(st, rt, 0));
                xwalk(st, a, pos, &v);
                if (l != 0) {
                    as_borrow(st, rt, &v);
                    l = ty(st, l)->b;
                }
                uint32_t t = rt ? rt : v.type;
                if (is_varsize(st, t) || tinfo_get(st, t, 0)->tuple_parts) {
                    stacks |= v.stacks;
                }
                result_place(st, &v, 0); /* a tuple carries its sized parts by pointer */
                if (v.root.kind != R_NONE) {
                    hold_result_root(st, v.root, v.wide, n);
                }
                st->tuple_part = enclosing;
                /* A nested tuple's positions belong to that tuple alone.
                 * Keep its whole pin for result k below. */
                v.pins = 0;
                join_into(st, out, &v, ntype(st, n));
                /* copied where the results go: each result's pin is its own
                 * (pins), for the name a let binds of it (walk_let); the
                 * results' together refuse their copy as a whole */
                if (copy_pinned(st, &v)) {
                    out->pinned = 1;
                    out->pins |= k < 32 ? 1u << k : 0;
                }
                /* what it points into, as a reference, a value holding one
                 * or a place lent as its result type (as_borrow), until the
                 * later results are evaluated (result_refs asks the same) */
                if (is_ref_type(st, v.type) || has_root(st, v.type)
                    || (rt != 0 && (is_ref_type(st, rt) || has_root(st, rt))))
                {
                    hold_wide(st, v.root, v.wide, 0);
                }
            }
            out->stacks = stacks;
            out->part = 0; /* each value's part is judged above, not the results' */
            hold_end(st, &hs);
            return;
        }
        case N_AT:
            xwalk(st, e->a, P_VALUE, &v);
            out->is_place = 1;
            out->root = root_of(R_STATIC, 0);
            out->place = out->root;
            return;
        case N_STR:
            out->root = root_of(R_STATIC, 0);
            out->place = out->root;
            return;
        case N_BREAK:
        case N_CONTINUE: loop_loans(st); return;
        case N_RANGE:
        case N_BINARY:
            xwalk(st, e->a, P_VALUE, &v);
            if (st->ck->u->toks[e->tok].kind == T_ANDAND || st->ck->u->toks[e->tok].kind == T_OROR)
            {
                /* As for an if with an empty else, preserve both moves
                 * and loans on the path that skips the right operand. */
                struct branches paths;
                branches_begin(st, &paths);
                xwalk(st, e->b, P_VALUE, &v);
                branch_end(st, &paths);
                branch_end(st, &paths); /* skipped */
                branches_join(st, &paths);
                return;
            }
            xwalk(st, e->b, P_VALUE, &v);
            return;
        case N_UNARY:
        case N_ASSERT:
        case N_PANIC:  xwalk(st, e->a, P_VALUE, &v); return;
        case N_AWAIT:
            if (ntype(st, n) == TY_UNIT) {
                uint32_t b = find_bind(st, at(st, e->a)->tok);
                if (!b || !bit_get(st->reserved, b) || st->binds[b].depth < st->block_floor) {
                    check_error(st->ck, E_MOVED, "Moved", "await needs a lent binding");
                    return;
                }
                bit_set(st->reserved, b, 0);
                xwalk(st, e->a, P_VALUE, &v);
                wait_check(st, 0, NULL, 0);
                return;
            }
            /* await a, b: each variable-size result lands on a temporary
             * stack of its own before the let copies it (lang/cco.c); a
             * single await's value is the node's own temporary below */
            for (uint32_t a = e->a; a != 0; a = at(st, a)->next) {
                xwalk(st, a, P_VALUE, &v);
                uint32_t t = ty(st, v.type)->kind == TY_TASK ? ty(st, v.type)->a : TY_ERR;
                uint64_t parts = tuple_take(st, t, 1);
                if (parts) {
                    item_add(st, 0, a, NO_STACK, parts);
                } else if (
                    at(st, e->a)->next != 0 && t != TY_ERR && t != TY_UNIT && is_varsize(st, t))
                {
                    item_add(st, 0, a, stack_take(st, 1), 0);
                }
            }
            wait_check(st, 0, NULL, 0);
            return;
        case N_ASM:
            for (uint32_t a = e->b; a != 0; a = at(st, a)->next) {
                xwalk(st, a, P_VALUE, &v);
            }
            return;
        default: return;
    }
}

static void xwalk_form(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out);

/* Whether n, when its value is a new variable-size temporary, is one the
 * emitted C writes before its operands are evaluated (lang/cstack.c
 * xnew): a construction or a Some is built where the temporary is while
 * its fields or its value are, and a call's result or a copy is given a
 * holder's top there first (held_init). Such a temporary's stack is
 * taken before its operands are walked, as a let's binding's is
 * (walk_let), so that no binding of a block among them, whose stack its
 * end frees, lies there too. */
static int written_first(const struct stacks* st, uint32_t n) {
    const struct node* e = at(st, n);
    return e->kind == N_CONS || e->kind == N_CALL
        || (e->kind == N_PREFIX && st->ck->u->toks[e->tok].kind == T_COPY);
}

/* Every expression's walk. The result a value is returned as (want) goes
 * down only the forms whose value is a branch's or the last statement's,
 * to the a, b of two results (walk_plain); any other part of a form is
 * no result. Such a form of two results that is no result, a let's value
 * say, wants its own type, so that each part is borrowed as it becomes,
 * inside the block it lies in (scope_end). */
static void xwalk(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    uint8_t k = at(st, n)->kind;
    if (k != N_CONS && k != N_CALL)
        pos &= ~P_SEND;
    uint32_t want = st->want;
    if (k != N_IF && k != N_IFLET && k != N_MATCH && k != N_SELECT && k != N_BLOCK && k != N_MULTI)
    {
        st->want = 0;
    } else if (want == 0 && ty(st, ntype(st, n))->kind == TY_TUPLE) {
        st->want = ntype(st, n);
    }
    uint32_t saved_node = st->pre_node;
    uint32_t saved_stack = st->pre_stack;
    st->pre_node = 0;
    if (written_first(st, n) && !(pos & P_SINK) && is_varsize(st, ntype(st, n))) {
        st->pre_node = n;
        st->pre_stack = stack_take(st, 1);
    }
    xwalk_form(st, n, pos, out);
    /* A pinned whole, such as a binding or an explicit copy, pins
     * every link-bearing part on extraction. A fresh tuple already
     * identifies the affected results. Keep that mask across joins. */
    if (out->pinned && !out->pins)
        out->pins = UINT32_MAX;
    place_expr(st, n);
    st->pre_node = saved_node;
    st->pre_stack = saved_stack;
    st->want = want;
}

static void xwalk_form(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    const struct node* e = at(st, n);
    switch (e->kind) {
        case N_NAME:   walk_name(st, n, out); break;
        case N_FIELD:  walk_field(st, n, out); break;
        case N_INDEX:  walk_index(st, n, out); break;
        case N_CALL:   walk_call(st, n, pos, out); break;
        case N_CONS:   walk_cons(st, n, pos, out); break;
        case N_PREFIX: walk_prefix(st, n, pos, out); break;
        /* a branch's value is the form's, used or taken as the form is */
        case N_IF:
        case N_IFLET:  walk_if(st, n, pos | P_TAKEN, out); break;
        case N_MATCH:  walk_match(st, n, pos | P_TAKEN, out); break;
        case N_SELECT: walk_select(st, n, pos | P_TAKEN, out); break;
        case N_LOOP:
        case N_WHILE:
        case N_FOR:    walk_loop(st, n, out); break;
        case N_LET:    walk_let(st, n, out); break;
        case N_ASSIGN: walk_assign(st, n, out); break;
        case N_RETURN: walk_return(st, n, out); break;
        case N_BLOCK:  {
            uint32_t mark = wscope_push(st);
            walk_stmts(st, n, pos | P_TAKEN, 0, out);
            scope_end(st, mark, pos, out, n, "the block's value");
            out->is_place = 0;
            if (copied(st, out->type)) {
                copy_into_temp(st, out);
            }
            break;
        }
        default: walk_plain(st, n, pos, out); break;
    }
    /* The context takes the value: a handle in it moves (lang.md 4). */
    if (pos & P_MOVE) {
        move_check(st, n, pos, out);
    }
    inplace_check(st, n, pos, out);
    /* A new variable-size value that is not built where it goes: a
     * temporary with a stack of its own until the statement ends, which no
     * callee's local can claim before then. A new fixed-size value is rooted
     * in the statement too (Decision: a reference read out of a call's
     * result dies with the statement; bind the result first). */
    if (out->is_place || propagates(e->kind, st, n) || is_ref_type(st, out->type)
        || e->kind == N_STR || is_const_name(st, n) || out->type == TY_ERR)
    {
        return;
    }
    if (out->place.kind == R_NONE) {
        out->place = root_of(R_TEMP, st->depth + 1);
    }
    if (!(pos & P_SINK) && is_varsize(st, out->type)) {
        uint32_t s = st->pre_node == n ? st->pre_stack : stack_take(st, 1);
        item_add(st, 0, n, s, 0);
        if (st->pre_node == n && is_holder(st, out->type) && s != NO_STACK) {
            /* xnew builds a fresh holder here. Even Some of a named record
             * owns a copy, so a slice read from it borrows this temporary. */
            out->place = root_of(R_TEMP, st->depth + 1);
            out->stacks = 1ull << s;
        }
        if (out->place.kind == R_TEMP && out->place.id == st->depth + 1) {
            out->place.field = 1; /* a data stack, held until the statement ends */
        }
    }
}

/* The statements of a block: each frees its temporaries at its end; the
 * last is the block's value. The outermost block of a definition numbers
 * its statements for messages. */
static void walk_stmts(struct stacks* st, uint32_t n, uint32_t pos, int top, struct xr* out) {
    uint32_t i = 0;
    xr_none(out, TY_UNIT);
    for (uint32_t s = at(st, n)->b; s != 0; s = at(st, s)->next) {
        uint64_t saved = st->temps;
        i++;
        if (top) {
            st->ck->stmt = i;
            st->blocks_in_stmt = 0;
        }
        st->temps = 0;
        xwalk(st, s, at(st, s)->next == 0 ? pos : P_STMT, out);
        if (at(st, s)->next == 0) {
            place_join(st, s, n, out->type);
            st->temps |= saved; /* the value's temporary lives on with the block's */
        } else {
            st->used &= ~st->temps;
            st->temps = saved;
        }
    }
}

/* ---- instances --------------------------------------------------------------- */

/* The instance's parameters as bindings, then its body on its own stacks,
 * its result checked for escaping references. A generic instance has its
 * types refreshed on the nodes first. */
void walk_instance(struct stacks* st, uint32_t g) {
    struct checker*     ck = st->ck;
    const struct gnode* gn = &ck->gnodes[g];
    uint32_t            d = gn->def;
    uint32_t            sig = ck->defs[d].type;
    const struct node*  fn = at(st, ck->defs[d].node);
    if (sig == TY_ERR || fn->c == 0) {
        return;
    }
    if (ck->defs[d].nvars != 0 || ck->gnodes[g].nblocks) {
        check_instance(ck, g);
    }
    ck->def = d;
    ck->stmt = 0;
    st->gnode = g;
    st->inst = g;
    st->inst_params = 0;
    for (uint32_t p = fn->a; p != 0; p = at(st, p)->next) {
        st->inst_params++;
    }
    st->bind_count = 1;
    st->bind_stack = NO_STACK; /* no stack taken ahead for a binding (walk_let) */
    st->pre_node = 0;
    st->depth = 1;
    st->used = 0;
    st->temps = 0;
    st->need = 0;
    st->blocks_in_stmt = 0;
    st->repeat_floor = 0;
    st->repeat_node = 0;
    st->block_floor = 0;
    st->gheld = 0;
    memset(st->reserved, 0, sizeof st->reserved);
    memset(st->moved, 0, sizeof st->moved);
    memset(st->lent, 0, sizeof st->lent);
    memset(st->held, 0, sizeof st->held);
    memset(st->wheld, 0, sizeof st->wheld);
    uint32_t l = ty(st, sig)->a;
    uint32_t k = 0;
    for (uint32_t p = fn->a; p != 0; p = at(st, p)->next, l = ty(st, l)->b, k++) {
        uint32_t t = type_subst(ck, ty(st, l)->a, gn->bindings);
        uint8_t  kind =
            ty(st, ty(st, l)->a)->kind == TY_FN ? WB_BLOCK
            : type_borrows(st->ck, t)
                ? WB_PARAM_REF
                : WB_PARAM_VAL;
        uint32_t b = bind_new(st, kind, at(st, p)->tok, NULL, p, t, NULL);
        if (b != 0) {
            st->binds[b].param = (uint8_t)k;
        }
        handle_check(st, t);
    }
    uint32_t  result = type_subst(ck, type_results(ck, ty(st, sig)->b), gn->bindings);
    uint32_t  mark = wscope_push(st);
    uint32_t  pos = result != TY_UNIT ? P_VALUE | P_MOVE | P_KEPT : P_STMT; /* the caller's */
    struct xr v;
    ck->stmt = 1;
    st->fn_result = result;
    st->blk_result = 0;
    st->want = result;
    if (fn->c != 0 && at(st, fn->c)->kind == N_BLOCK && at(st, fn->c)->a == 0) {
        walk_stmts(st, fn->c, pos, 1, &v);
    } else {
        xwalk(st, fn->c, pos, &v);
    }
    place_join(st, fn->c, ck->defs[d].node, result);
    if (result != TY_UNIT) {
        as_borrow(st, result, &v);
        return_check(st, &v, 0, fn->c, "the result");
    }
    wscope_pop(st, mark);
    st->ginfo[g].need = st->need;
    st->ginfo[g].walked = 1;
    ck->def = 0;
    ck->stmt = 0;
}

/* A global's initializer, walked as a body is, once every instance is
 * (lang/stacks.c): what it gives the global is checked as a store into
 * it (store_check), so that no global holds a reference into a global
 * that can shrink, nor into a temporary. Decision: its temporaries are no
 * instance's (struct ginfo of graph node 0, walked, records no items): a
 * global's initializer is emitted in the cell's start, not by the stacks
 * pass's numbering, and a block given to a call in it takes none either
 * (walk_block_arg). */
void walk_global(struct stacks* st, uint32_t d) {
    struct checker*   ck = st->ck;
    const struct def* def = &ck->defs[d];
    uint32_t          init = at(st, def->node)->b;
    char              name[TYPE_STR_MAX];
    if (init)
        place_join(st, init, def->node, def->type);
    if (init == 0 || def->type == TY_ERR) {
        return;
    }
    ck->def = d;
    ck->stmt = 1;
    st->gnode = 0;
    st->inst = 0;
    st->ginfo[0].walked = 1;
    st->bind_count = 1;
    st->bind_stack = NO_STACK; /* no stack taken ahead for a binding (walk_let) */
    st->pre_node = 0;
    st->depth = 1;
    st->used = 0;
    st->temps = 0;
    st->need = 0;
    st->blocks_in_stmt = 0;
    st->repeat_floor = 0;
    st->repeat_node = 0;
    st->block_floor = 0;
    st->fn_result = 0; /* no function's: a return here is a block's */
    st->blk_result = 0;
    st->want = 0;
    st->gheld = 0;
    memset(st->reserved, 0, sizeof st->reserved);
    memset(st->moved, 0, sizeof st->moved);
    memset(st->lent, 0, sizeof st->lent);
    memset(st->held, 0, sizeof st->held);
    memset(st->wheld, 0, sizeof st->wheld);
    uint32_t  mark = wscope_push(st);
    struct xr v;
    xwalk(st, init, P_SINK | P_MOVE, &v);
    root_name(st, root_of(R_DEF, d), name);
    store_check(st, root_of(R_DEF, d), 0, def->type, &v, name, name);
    wscope_pop(st, mark);
    ck->def = 0;
    ck->stmt = 0;
}
