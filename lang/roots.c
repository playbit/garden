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
    r.id = id;
    return r;
}

static int root_eq(struct root a, struct root b) {
    return a.kind == b.kind && a.id == b.id;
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
#define P_MOVE  2u /* the context takes the value: a handle in it moves (lang.md 4) */
#define P_KEPT  4u /* with P_MOVE: what is mapped from the binding's capability stays valid */
#define P_ALONG 8u /* with P_MOVE: the views rooted in the binding go with it, into an in field */

/* What an expression came out as. */
struct xr {
    uint32_t    type;
    uint32_t    decl;     /* the declared type of a place: a link field reads as a ref */
    uint8_t     is_place; /* a name, a field, an index, an at */
    uint8_t     pinned;   /* a copy of a value with links, or a part of one */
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

/* The shorter-lived of two roots: what a value holding both is bounded by. */
static struct root root_join(const struct stacks* st, struct root a, struct root b) {
    if (a.kind == R_NONE) {
        return b;
    }
    if (b.kind == R_NONE) {
        return a;
    }
    return rank_of(st, b) > rank_of(st, a) ? b : a;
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

/* A reference rooted in binding b went where the walk loses it: an
 * argument of a call or of go, a field of a construction, a store into a
 * place. A move that takes the views rooted in b along into an in field
 * kills the bindings that hold them (shrunk_check), and cannot kill
 * these: such a move is refused once one went. Decision: the mark stays
 * until b's scope ends, whether the holder outlives the move or not,
 * since a callee may have stored the view where its caller can reach it. */
static int lent_get(const struct stacks* st, uint32_t b) {
    return (int)((st->lent[b / 64] >> (b % 64)) & 1);
}

static void lent_mark(struct stacks* st, const struct xr* v) {
    if (v->root.kind == R_BIND) {
        st->lent[v->root.id / 64] |= 1ull << (v->root.id % 64);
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
static void consume(struct stacks* st, uint32_t b, int dropped) {
    struct wbind* wb = &st->binds[b];
    char          name[TYPE_STR_MAX];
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
static uint32_t place_root(const struct stacks* st, uint32_t n) {
    for (uint32_t depth = 0; depth <= PARSE_DEPTH_MAX; depth++) {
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

int is_taken(const struct stacks* st, uint32_t n) {
    return (st->take[n / 8] >> (n % 8)) & 1;
}

/* The value of n is taken by its context (P_MOVE): a handle in it moves.
 * A whole binding moves and is consumed; a part of a value (a field, an
 * element, a global) cannot, since the rest would go on holding the
 * handle: clone it. Decision (lang.md 4, "Handles are single-owner"): an
 * opt part, of a var or of what a reference reaches, can: the move takes
 * its value and leaves None, and the rest stays its binding's (is_taken,
 * read by the emitter). Anything else is a value of its own, which the
 * context now owns. Decision: a binding that holds a Memory capability
 * and moves takes what is rooted in it along, as its drop does
 * (shrunk_check): the view mapped from it dangles once the capability is
 * another holder's to drop, and at once when it leaves the cell, where sv
 * removes the mapping (docs/mailbox.md 5). Nothing is rooted in any other
 * handle, so their moves are checked for nothing. Two moves keep the view
 * alive and are let through (P_KEPT): the gift of sendraw, since a clone
 * goes and the giver's capability and mapping stay, and a function's
 * result, since every reference of the function is gone at its return.
 * A third takes the views along (P_ALONG): a construction's move into
 * the handle field an in field names, whose view goes with it into the
 * record (walk_cons), and every view rooted in the binding is dead after. */
static void shrunk_check(struct stacks* st, const struct xr* xs, uint32_t n, int along);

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
            if (!(pos & P_KEPT) && tinfo_get(st, out->type, 0)->has_mem) {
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
            if (!(pos & P_KEPT) && tinfo_get(st, out->type, 0)->has_mem) {
                shrunk_check(st, out, m, 0);
            }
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
        moved_set(st, b, 0);
        st->lent[b / 64] &= ~(1ull << (b % 64));
    }
    st->bind_count = mark;
    st->depth--;
}

/* The branches of an if, a match or a select each start from the moves
 * before the form, and what any branch moved is moved after it. */
static void moved_save(const struct stacks* st, uint64_t* snap) {
    memcpy(snap, st->moved, sizeof st->moved);
}

static void moved_branch(struct stacks* st, const uint64_t* snap, uint64_t* acc) {
    for (uint32_t i = 0; i < SCOPE_MAX / 64; i++) {
        acc[i] |= st->moved[i];
        st->moved[i] = snap[i];
    }
}

static void moved_join(struct stacks* st, const uint64_t* acc) {
    for (uint32_t i = 0; i < SCOPE_MAX / 64; i++) {
        st->moved[i] |= acc[i];
    }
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

/* One item of the current graph node: a local or a temporary on stack s. */
static void item_add(struct stacks* st, uint32_t tok, uint32_t node, uint32_t s) {
    struct ginfo* gi = &st->ginfo[st->gnode];
    if (gi->walked) {
        return; /* a generic instance's block, walked once per instance */
    }
    if (st->item_count == ITEMS_MAX) {
        check_error(st->ck, 4, "Limit", "more than %u variable-size values", ITEMS_MAX);
        return;
    }
    uint32_t     i = st->item_count++;
    struct item* it = &st->items[i];
    it->tok = tok;
    it->node = node;
    it->stack = s;
    it->next = 0;
    if (gi->items == 0) {
        gi->items = i;
    } else {
        st->items[gi->items_tail].next = i;
    }
    gi->items_tail = i;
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
        return NO_STACK; /* the count check reports it, once */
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

/* Binds a name in the current scope. A reference aliases: its root is the
 * value's. A value is on a stack of its own when it is variable-size.
 * Decision: a value that holds references is a root of its own, since a
 * reference read out of it is bounded by it (conservatively: by its
 * contents' roots, which outlive it by the store rule), and a copy of a
 * value that holds links, made from a place by let, var, for, an arm or a
 * parameter, is pinned: its links are offsets from where they were, so
 * they are not read from it and it goes nowhere. */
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
    wb->kind = kind;
    wb->tok = tok;
    wb->word = word;
    wb->type = type;
    wb->depth = (uint8_t)st->depth;
    wb->stack = NO_STACK;
    moved_set(st, b, 0);
    st->lent[b / 64] &= ~(1ull << (b % 64));
    if (is_ref_type(st, type)) {
        wb->root = v != NULL ? v->root : root_of(R_BIND, b);
        return b;
    }
    if (v != NULL) {
        wb->pinned = v->pinned || (v->is_place && has_link(st, type));
    } else if (kind == WB_PARAM_VAL) {
        wb->pinned = has_link(st, type);
    }
    wb->root = has_root(st, type) ? root_of(R_BIND, b) : root_of(R_NONE, 0);
    if (is_varsize(st, type) && type != TY_ERR) {
        wb->stack = stack_take(st, 0);
        item_add(st, tok, node, wb->stack);
    }
    return b;
}

/* ---- the root rules --------------------------------------------------------- */

/* A reference (or a value holding one) bound or stored at a destination
 * whose root outlives the reference's: the reference escapes. */
static void escape_check(
    struct stacks* st, struct root dest, const struct xr* v, const char* where) {
    if (v->root.kind == R_NONE || v->root.kind == R_STATIC || v->root.kind == R_DEF) {
        return;
    }
    if (rank_of(st, dest) < rank_of(st, v->root)) {
        char buf[TYPE_STR_MAX];
        check_error(st->ck, E_ROOT, "RootEscapes", "%s -> %s", root_name(st, v->root, buf), where);
    }
}

/* A value stored where "where" is, whose storage is rooted at dest and
 * declared as decl: a pinned copy goes nowhere; a reference into a link
 * field, and a construction holding one, must share the destination's
 * root; anything else must not outlive the destination. */
static void store_check(
    struct stacks*   st,
    struct root      dest,
    uint32_t         decl,
    const struct xr* v,
    const char*      what,
    const char*      where) {
    char x[TYPE_STR_MAX];
    char y[TYPE_STR_MAX];
    lent_mark(st, v);
    if (v->pinned) {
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
    if (is_link_type(st, decl) && is_ref_type(st, v->type) && v->root.kind != R_NONE) {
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
 * to resolve it against a storage the callee cannot name. */
static void return_check(struct stacks* st, const struct xr* v, uint32_t floor, const char* what) {
    char x[TYPE_STR_MAX];
    if (v->pinned) {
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
    switch (v->root.kind) {
        case R_NONE: return;
        case R_STATIC:
            if (floor == 0) {
                gi->res_static = 1;
            }
            return;
        case R_DEF:
            if (floor == 0 && (gi->res_def == 0 || st->ck->defs[v->root.id].kind == D_GLOBAL)) {
                gi->res_def = v->root.id;
            }
            return;
        case R_BIND: {
            const struct wbind* wb = &st->binds[v->root.id];
            if (floor == 0 && wb->kind == WB_PARAM_REF) {
                gi->res_mask |= 1u << wb->param;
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

/* trim xs, drop c: what is rooted in it dangles after. Every binding made
 * after the root that is a reference rooted there, or a value that holds
 * references, is refused. Decision: the value is refused without looking
 * inside, since what was stored into it is not tracked through loops;
 * the rule is lang.md 2's "as it treats a scope's exit" for a scope that
 * ends at the trim. With along, a reference rooted there goes with the
 * capability instead, into an in field (move_check): it is dead from here,
 * as a moved binding is, and a use of it is E027. */
static void shrunk_check(struct stacks* st, const struct xr* xs, uint32_t n, int along) {
    struct root r = xs->place;
    char        x[TYPE_STR_MAX];
    char        y[TYPE_STR_MAX];
    uint32_t    from = r.kind == R_BIND ? r.id + 1 : 1;
    if (r.kind != R_BIND && r.kind != R_DEF) {
        return;
    }
    /* a write through a ref binding, whole or into a field: the binding
     * itself is no reference into what it writes */
    uint32_t pr = place_root(st, n);
    uint32_t self = pr != 0 ? find_bind(st, at(st, pr)->tok) : 0;
    if (along && r.kind == R_BIND && lent_get(st, r.id)) {
        place_text(st, n, x, 0);
        check_error(st->ck, E_SHRUNK, "Shrunk", "%s under a view of it held elsewhere", x);
        return;
    }
    for (uint32_t b = from; b < st->bind_count; b++) {
        struct wbind* wb = &st->binds[b];
        if (wb->kind == WB_BLOCK || moved_get(st, b) || b == self) {
            continue; /* a dead binding is no live reference */
        }
        if (along && is_ref_type(st, wb->type) && root_eq(wb->root, r)) {
            moved_set(st, b, 1);
            wb->moved_at = st->ck->stmt;
            wb->dropped = 0;
            continue;
        }
        int refs = is_ref_type(st, wb->type) ? root_eq(wb->root, r) : has_root(st, wb->type);
        if (refs) {
            place_text(st, n, x, 0);
            check_error(st->ck, E_SHRUNK, "Shrunk", "%s under %s", x, bind_name(st, b, y));
            return;
        }
    }
}

/* ---- expressions --------------------------------------------------------- */

static void xwalk(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out);
static void walk_stmts(struct stacks* st, uint32_t n, uint32_t pos, int top, struct xr* out);

static void xr_none(struct xr* out, uint32_t type) {
    memset(out, 0, sizeof *out);
    out->type = type;
    out->decl = type;
}

/* What a reference argument or a reference's own root is: a reference
 * value carries its root, a place is its storage's root. */
static struct root ref_root(const struct stacks* st, const struct xr* v) {
    return is_ref_type(st, v->type) ? v->root : v->place;
}

/* A field or element read from base: a reference or a link read out of a
 * container is rooted in the container (Decision: in the container, not
 * in what the reference points at, which the store rule made at least as
 * long-lived); a link is not read from a copy. */
static void part_read(
    struct stacks* st, const struct xr* base, uint32_t decl, uint32_t n, struct xr* out) {
    xr_none(out, ntype(st, n));
    out->decl = decl;
    out->is_place = base->is_place;
    out->pinned = base->pinned;
    out->place = base->place;
    if (is_link_type(st, decl) && base->pinned) {
        char buf[TYPE_STR_MAX];
        place_text(st, n, buf, 0);
        check_error(st->ck, E_LINK, "Link", "%s is read from a copy", buf);
    }
    if (is_ref_type(st, out->type) || has_root(st, out->type)) {
        out->root = base->place;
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
        if (is_const_name(st, n) && is_varsize(st, out->type)) {
            out->root = root_of(R_STATIC, 0); /* a string constant: its literal (N_STR) */
            out->place = out->root;
        }
        return; /* None, a variant without fields or a constant: a value */
    }
    uint32_t b = find_bind(st, tok);
    if (b != 0) {
        const struct wbind* wb = &st->binds[b];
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
        out->decl = wb->type;
        out->is_place = 1;
        out->pinned = wb->pinned;
        out->root = wb->root;
        out->place = is_ref_type(st, wb->type) ? wb->root : root_of(R_BIND, b);
        return;
    }
    uint32_t d = names_lookup(st->ck, tok);
    if (d != 0 && (st->ck->defs[d].kind == D_GLOBAL || st->ck->defs[d].kind == D_PERSIST)) {
        out->decl = st->ck->defs[d].type;
        out->is_place = 1;
        out->place = root_of(R_DEF, d);
        if (has_root(st, out->type)) {
            out->root = out->place;
        }
    }
}

/* The declared type of the field tok of the rec t. */
static uint32_t field_decl(struct stacks* st, uint32_t t, uint32_t tok) {
    uint32_t through = type_through(st->ck, t);
    if (ty(st, through)->kind != TY_REC) {
        return TY_INT; /* .len */
    }
    uint32_t fields = at(st, at(st, st->ck->defs[ty(st, through)->a].node)->a)->a;
    for (uint32_t p = fields; p != 0; p = at(st, p)->next) {
        if (tok_eq(st->ck, at(st, p)->tok, tok)) {
            return field_type(st->ck, p);
        }
    }
    return TY_ERR;
}

static void walk_field(struct stacks* st, uint32_t n, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          base;
    xwalk(st, e->a, P_VALUE, &base);
    part_read(st, &base, field_decl(st, base.type, e->tok), n, out);
}

static void walk_index(struct stacks* st, uint32_t n, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          base;
    struct xr          i;
    xwalk(st, e->a, P_VALUE, &base);
    xwalk(st, e->b, P_VALUE, &i);
    if (at(st, e->b)->kind == N_RANGE) {
        xr_none(out, ntype(st, n)); /* a view into the base */
        out->root = base.place;
        out->place = base.place;
        return;
    }
    uint32_t through = type_through(st->ck, base.type);
    part_read(st, &base, type_is_sized(st->ck, through) ? ty(st, through)->a : TY_ERR, n, out);
}

/* The value of an argument copied into a callee, pushed, sent or placed in
 * a construction: a pinned copy or a link-carrying value goes nowhere. */
static void copied_check(struct stacks* st, const struct xr* v, const char* where) {
    char x[TYPE_STR_MAX];
    if (v->pinned) {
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

/* A block filling a fn-typed parameter, walked where it is written: its
 * parameters are bindings one scope in, its locals go on the block's own
 * stacks (its graph node's base is above the callee's), and its result may
 * be rooted in what encloses it but not in its own bindings. It is walked
 * once, and its callee may call it any number of times: like a loop's
 * body, it may not move a binding of its outside, by a statement or as its
 * result (consume). */
static void walk_block_arg(struct stacks* st, uint32_t block, uint32_t fn, struct xr* out) {
    const struct node* b = at(st, block);
    uint32_t           g = block_gnode(st->ck, block);
    struct ginfo*      gi = &st->ginfo[g];
    uint32_t           saved_gnode = st->gnode;
    uint64_t           saved_used = st->used;
    uint64_t           saved_temps = st->temps;
    uint32_t           saved_need = st->need;
    uint32_t           saved_floor = st->repeat_floor;
    uint32_t           saved_node = st->repeat_node;
    if (gi->bdef == 0) {
        gi->bdef = st->ck->def;
        gi->bstmt = st->ck->stmt;
        gi->bord = ++st->blocks_in_stmt;
    }
    st->gnode = g;
    st->used = 0;
    st->temps = 0;
    st->need = gi->need;
    uint32_t mark = wscope_push(st);
    uint32_t floor = st->depth;
    st->repeat_floor = floor;
    st->repeat_node = block;
    uint32_t l = ty(st, fn)->a;
    if (b->a == 0 && l != 0) {
        bind_new(st, WB_LOCAL, 0, "it", block, ty(st, l)->a, NULL);
    } else {
        for (uint32_t p = b->a; p != 0 && l != 0; p = at(st, p)->next, l = ty(st, l)->b) {
            bind_new(st, WB_LOCAL, at(st, p)->tok, NULL, p, ty(st, l)->a, NULL);
        }
    }
    int has_result = type_results(st->ck, ty(st, fn)->b) != TY_UNIT;
    walk_stmts(st, block, has_result ? P_VALUE | P_MOVE : P_VALUE, 0, out);
    if (has_result) {
        return_check(st, out, floor, "the block's result");
    }
    wscope_pop(st, mark);
    st->repeat_floor = saved_floor;
    st->repeat_node = saved_node;
    gi->need = st->need;
    gi->walked = 1;
    st->need = saved_need;
    st->temps = saved_temps;
    st->used = saved_used;
    st->gnode = saved_gnode;
    out->is_place = 0;
    out->pinned = 0;
}

/* The arguments of a call against the parameter types in list, each into
 * args; a block argument against its fn type. With move, an argument
 * copied into a value parameter is taken by the callee (lang.md 4: a
 * handle passed moves); a builtin's argument is used in place. */
static uint32_t walk_args(struct stacks* st, uint32_t a, uint32_t list, struct xr* args, int move) {
    uint32_t count = 0;
    char     buf[TYPE_STR_MAX];
    for (; a != 0 && count < FN_PARAMS_MAX; a = at(st, a)->next, count++) {
        uint32_t pt = list != 0 ? ty(st, list)->a : 0;
        if (at(st, a)->kind == N_BLOCK) {
            walk_block_arg(st, a, pt, &args[count]);
        } else {
            uint32_t pos = move && pt != 0 && !is_ref_type(st, pt) ? P_VALUE | P_MOVE : P_VALUE;
            xwalk(st, a, pos, &args[count]);
            if (move) {
                lent_mark(st, &args[count]); /* a call's or a coroutine's to keep */
            }
            if (pt != 0 && !is_ref_type(st, pt)) {
                place_text(st, a, buf, 0);
                copied_check(st, &args[count], buf);
            }
        }
        if (list != 0) {
            list = ty(st, list)->b;
        }
    }
    return count;
}

/* The root of a call's result from the callee's summary: the shortest-lived
 * of the arguments the result may be rooted in. */
static struct root call_root(struct stacks* st, uint32_t g, const struct xr* args, uint32_t nargs) {
    const struct ginfo* gi = &st->ginfo[g];
    struct root         r = root_of(R_NONE, 0);
    for (uint32_t k = 0; k < nargs && k < 32; k++) {
        if ((gi->res_mask >> k) & 1) {
            r = root_join(st, r, ref_root(st, &args[k]));
        }
    }
    if (r.kind == R_NONE && gi->res_def != 0) {
        r = root_of(R_DEF, gi->res_def);
    }
    if (r.kind == R_NONE && gi->res_static) {
        r = root_of(R_STATIC, 0);
    }
    return r;
}

/* A call of a function of the program, through the instance check left on
 * the node; a declaration's reference result is rooted in static data.
 * Decision: that is the one trust the checker extends, to a function
 * defined elsewhere. */
static void walk_call_fn(struct stacks* st, uint32_t n, uint32_t d, uint32_t args, struct xr* out) {
    uint32_t  sig = fn_sig(st->ck, d);
    uint32_t  g = st->ck->ninst[n];
    struct xr xa[FN_PARAMS_MAX];
    uint32_t  na = walk_args(st, args, sig != TY_ERR ? ty(st, sig)->a : 0, xa, 1);
    xr_none(out, ntype(st, n));
    if (!is_ref_type(st, out->type) && !has_root(st, out->type)) {
        return;
    }
    if (g == 0 || at(st, st->ck->defs[d].node)->c == 0) {
        out->root = root_of(R_STATIC, 0);
    } else {
        out->root = call_root(st, g, xa, na);
    }
    out->place = out->root;
}

/* A call through a fn-typed parameter: the block is the caller's, so its
 * result is rooted as a reference parameter's is. Decision: the block
 * parameter itself is that root, and the caller maps it to the block's
 * result root at the call site. */
static void walk_call_block(
    struct stacks* st, uint32_t n, uint32_t b, uint32_t args, struct xr* out) {
    struct xr xa[FN_PARAMS_MAX];
    walk_args(st, args, ty(st, st->binds[b].type)->a, xa, 1);
    xr_none(out, ntype(st, n));
    if (is_ref_type(st, out->type) || has_root(st, out->type)) {
        out->root = root_of(R_BIND, b);
        out->place = out->root;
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
            xwalk(st, args, P_VALUE, &xa[0]);
            xwalk(st, at(st, args)->next, P_SINK | P_MOVE, &xa[1]);
            uint32_t through = type_through(st->ck, xa[0].type);
            uint32_t elem = type_is_sized(st->ck, through) ? ty(st, through)->a : TY_ERR;
            char     where[TYPE_STR_MAX];
            place_text(st, at(st, args)->next, buf, 0);
            place_text(st, args, where, 0);
            store_check(st, xa[0].place, elem, &xa[1], buf, where);
            out->root = xa[0].place;
            out->place = out->root;
            return;
        }
        case SB_TRIM:
            xwalk(st, args, P_VALUE, &xa[0]);
            shrunk_check(st, &xa[0], args, 0);
            return;
        case SB_CLONE: xwalk(st, args, P_VALUE, &xa[0]); return;
        case SB_DROP:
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
        case SB_ENDPOINT:
        case SB_FRAMES:
        case SB_INPUTS:
        case SB_DECODE:
        case SB_DISPLAYINFO:
            if (out->type != TY_ERR && bi->special != SB_DECODE && bi->special != SB_DISPLAYINFO) {
                handle_check(st, out->type);
            } else if (out->type != TY_ERR) {
                msg_check(st, ty(st, out->type)->a);
            }
            if (bi->special == SB_DECODE || bi->special == SB_DISPLAYINFO) {
                /* the type's words, then the bytes, or the Display: a use */
                uint32_t a = args;
                while (a != 0 && at(st, a)->next != 0) {
                    a = at(st, a)->next;
                }
                xwalk(st, a, P_VALUE, &xa[0]);
            }
            return;
        case SB_EMPTY:
        case SB_PROG:  return; /* prog f: a hash, rooted nowhere; f is no value */
        case SB_PRINT:
        case SB_COMMIT:
            for (uint32_t a = args; a != 0; a = at(st, a)->next) {
                xwalk(st, a, P_VALUE, &xa[0]);
            }
            return;
        case SB_LOAD: {
            /* the type's words, then the bytes and the offset */
            uint32_t a = args;
            uint32_t prev = 0;
            for (; a != 0 && at(st, a)->next != 0; a = at(st, a)->next) {
                prev = a;
            }
            if (prev != 0) {
                xwalk(st, prev, P_VALUE, &xa[0]);
            }
            if (a != 0) {
                xwalk(st, a, P_VALUE, &xa[0]);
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
        /* the channel and the bytes are used in place; the gift's binding
         * is dead after, and its capability and mapping stay (P_KEPT) */
        uint32_t a = args;
        for (uint32_t i = 0; a != 0 && i < 3; a = at(st, a)->next, i++) {
            xwalk(st, a, i == 2 ? P_VALUE | P_MOVE | P_KEPT : P_VALUE, &xa[i]);
        }
        return;
    }
    if (strcmp(bi->name, "encode") == 0 || strcmp(bi->name, "store") == 0) {
        /* bytes carry a flat value (lang.md 3, "Messages are flat") and no
         * handle, which is a right rather than bytes; store takes a
         * fixed-size value, since a variable-size one is decoded back from
         * bytes nowhere yet (Decision) */
        uint32_t na = walk_args(st, args, ty(st, sig)->a, xa, 0);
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
    if (strcmp(bi->name, "send") == 0) {
        /* a new value sent lives on a temporary stack of the sender's until
         * the receiver has copied it (Decision: the channel copies, so the
         * value is built where a value is, not where it goes) */
        xwalk(st, args, P_VALUE, &xa[0]);
        xwalk(st, at(st, args)->next, P_VALUE | P_MOVE, &xa[1]);
        place_text(st, at(st, args)->next, buf, 0);
        copied_check(st, &xa[1], "the message");
        return;
    }
    uint32_t na = walk_args(st, args, ty(st, sig)->a, xa, 0);
    if ((strcmp(bi->name, "map") == 0 && na == 1)
        || (strcmp(bi->name, "displaymap") == 0 && na == 2))
    {
        /* Decision: a view of a mapped object is rooted at the handle it
         * was mapped through, and a handle that is not a place is never
         * dropped, so the view lives for the program. A frame buffer of
         * the Display is mapped the same way and rooted the same way. */
        out->root = xa[0].is_place ? xa[0].place : root_of(R_STATIC, 0);
        out->place = out->root;
    }
}

static void walk_call(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    const struct node* e = at(st, n);
    uint32_t           tok = at(st, e->a)->tok;
    if (st->ck->u->toks[tok].kind == T_UPPER) {
        /* Some v: the value's roots are the opt's, and the opt takes it */
        xwalk(st, e->b, P_SINK | (pos & (P_MOVE | P_KEPT)), out);
        out->type = ntype(st, n);
        out->is_place = 0;
        return;
    }
    uint32_t b = find_bind(st, tok);
    if (b != 0) {
        walk_call_block(st, n, b, e->b, out);
        return;
    }
    uint32_t d = names_lookup(st->ck, tok);
    if (d != 0) {
        walk_call_fn(st, n, d, e->b, out);
        return;
    }
    walk_builtin(st, n, sys_lookup(tok_text(st->ck, tok), (uint32_t)tok_len(st->ck, tok)), out);
}

/* The field of a construction's argument a: a named one's by its name, a
 * positional one's the next of the fields, *next, which it advances. */
static uint32_t cons_field(const struct stacks* st, uint32_t fields, uint32_t a, uint32_t* next) {
    if (at(st, a)->kind == N_NAMED) {
        for (uint32_t p = fields; p != 0; p = at(st, p)->next) {
            if (tok_eq(st->ck, at(st, p)->tok, at(st, a)->tok)) {
                return p;
            }
        }
        return 0;
    }
    uint32_t p = *next;
    if (p != 0) {
        *next = at(st, p)->next;
    }
    return p;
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
        uint32_t p = cons_field(st, fields, a, &next);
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
 * so it carries no root (lang.md 2, "Binding and references"). Decision:
 * the handle fields in fields name are walked after the rest, so that the
 * views given to them are read before the handles' moves take every view
 * rooted in them along (P_ALONG). */
static void walk_cons(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    const struct node* e = at(st, n);
    uint32_t           d = names_lookup(st->ck, e->tok);
    uint32_t           fields = 0;
    char               buf[TYPE_STR_MAX];
    xr_none(out, ntype(st, n));
    if (d != 0 && st->ck->defs[d].kind == D_VARIANT) {
        fields = at(st, st->ck->defs[d].node)->a;
    } else if (d != 0) {
        fields = at(st, at(st, st->ck->defs[d].node)->a)->a;
    }
    for (uint32_t pass = 0; pass < 2; pass++) {
        uint32_t next = fields;
        for (uint32_t a = e->a; a != 0; a = at(st, a)->next) {
            uint32_t  value = at(st, a)->kind == N_NAMED ? at(st, a)->a : a;
            uint32_t  p = cons_field(st, fields, a, &next);
            uint32_t  ft = p != 0 ? field_type(st->ck, p) : TY_ERR;
            int       handle = p != 0 && is_in_handle(st, fields, p);
            struct xr v;
            if (handle != (pass == 1)) {
                continue;
            }
            /* a field's value goes where the construction goes: a function's
             * result keeps what is mapped from a capability in it (P_KEPT) */
            xwalk(st, value, P_SINK | P_MOVE | (pos & P_KEPT) | (handle ? P_ALONG : 0), &v);
            place_text(st, value, buf, 0);
            copied_check(st, &v, buf);
            if (p == 0 || at(st, p)->b == 0) {
                lent_mark(st, &v); /* the value's to keep */
            }
            if (p != 0 && at(st, p)->b != 0) {
                uint32_t b = cons_binding(st, e->a, fields, at(st, p)->b);
                if (v.type != TY_ERR && (b == 0 || !root_eq(v.root, root_of(R_BIND, b)))) {
                    uint32_t rec = st->ck->defs[d].tok;
                    uint32_t f = at(st, p)->tok;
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
                }
                continue;
            }
            if (is_link_type(st, ft) && is_ref_type(st, v.type) && v.root.kind != R_NONE) {
                if (out->link.kind != R_NONE && !root_eq(out->link, v.root)) {
                    check_error(st->ck, E_LINK, "Link", "links into two roots in one value");
                }
                out->link = v.root;
            } else {
                out->root = root_join(st, out->root, v.root);
            }
        }
    }
}

/* spawn f args: the arguments are the new cell's first message (lang.md 4,
 * "Actors"), so each parameter's type is a message type, flat and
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
                "argument %u of spawn is variable-size, %s; a cell's first message is fixed-size",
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
            xwalk(st, e->a, pos, out);
            out->type = ntype(st, n);
            return;
        case T_REF:
            xwalk(st, e->a, P_VALUE, &v);
            xr_none(out, ntype(st, n));
            out->root = ref_root(st, &v);
            out->place = out->root;
            out->pinned = v.pinned;
            return;
        case T_COPY:
            xwalk(st, e->a, P_VALUE, &v);
            xr_none(out, ntype(st, n));
            out->pinned = has_link(st, out->type);
            if (has_root(st, out->type)) {
                out->root = v.root;
            }
            if (has_handle(st, out->type)) {
                /* a copy would be a second holder nothing counted */
                char buf[TYPE_STR_MAX];
                place_text(st, e->a, buf, 0);
                check_error(st->ck, E_MOVED, "Moved", "copy %s holds a handle", buf);
            }
            return;
        default: { /* go, spawn: the function's arguments as a call's */
            uint32_t  call = e->a;
            uint32_t  head = at(st, call)->kind == N_CALL ? at(st, call)->a : call;
            uint32_t  args = at(st, call)->kind == N_CALL ? at(st, call)->b : 0;
            uint32_t  d = names_lookup(st->ck, at(st, head)->tok);
            uint32_t  sig = d != 0 ? fn_sig(st->ck, d) : TY_ERR;
            struct xr xa[FN_PARAMS_MAX];
            walk_args(st, args, sig != TY_ERR ? ty(st, sig)->a : 0, xa, 1);
            xr_none(out, ntype(st, n));
            if (st->ck->u->toks[e->tok].kind == T_SPAWN && sig != TY_ERR) {
                spawn_params(st, n, sig);
            }
            return;
        }
    }
}

/* ---- branches, loops and statements ----------------------------------------- */

/* The arms of a match or the cases of a select: each in a scope of its own,
 * the value the shortest-lived of all. */
static void join_into(struct stacks* st, struct xr* out, const struct xr* v) {
    out->root = root_join(st, out->root, v->root);
    out->pinned |= v->pinned;
    if (v->link.kind != R_NONE) {
        if (out->link.kind != R_NONE && !root_eq(out->link, v->link)) {
            check_error(st->ck, E_LINK, "Link", "links into two roots in one value");
        }
        out->link = v->link;
    }
}

static void walk_branch(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    uint32_t mark = wscope_push(st);
    xwalk(st, n, pos, out);
    wscope_pop(st, mark);
}

static void walk_if(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    const struct node* e = at(st, n);
    uint32_t           mark = wscope_push(st);
    struct xr          v;
    struct xr          b;
    uint64_t           snap[SCOPE_MAX / 64];
    uint64_t           acc[SCOPE_MAX / 64];
    /* if let takes the opt's value: a handle in it moves into the name */
    xwalk(st, e->a, e->kind == N_IFLET ? P_SINK | P_MOVE : P_VALUE, &v);
    if (e->kind == N_IFLET) {
        uint32_t inner = ty(st, v.type)->kind == TY_OPT ? ty(st, v.type)->a : TY_ERR;
        char     buf[TYPE_STR_MAX];
        uint32_t x = bind_new(st, WB_LOCAL, e->tok, NULL, n, inner, &v);
        if (x != 0) {
            bind_name(st, x, buf);
            escape_check(st, root_of(R_BIND, x), &v, buf);
        }
    }
    moved_save(st, snap);
    moved_save(st, acc);
    xwalk(st, e->b, pos, out);
    wscope_pop(st, mark);
    out->is_place = 0;
    moved_branch(st, snap, acc);
    if (e->c != 0) {
        walk_branch(st, e->c, pos, &b);
        join_into(st, out, &b);
        moved_branch(st, snap, acc);
    }
    moved_join(st, acc);
    out->type = ntype(st, n);
}

/* One arm's names, bound to the variant's fields, read out of the
 * scrutinee as a field is. Returns whether a name holds a handle: the arm
 * takes it out of the scrutinee, which moves as a whole (Decision: the
 * scrutinee is consumed by any arm that binds a handle, since what the
 * other arms would leave of it cannot be told apart statically). */
static int bind_arm(struct stacks* st, uint32_t arm, const struct xr* s) {
    const struct node* a = at(st, arm);
    uint32_t           scrut = type_through(st->ck, s->type);
    uint32_t           d = names_lookup(st->ck, a->tok);
    uint32_t           fields = 0;
    uint32_t           opt_elem = 0;
    int                handles = 0;
    if (ty(st, scrut)->kind == TY_PACKED) {
        scrut = ty(st, scrut)->a;
    }
    if (ty(st, scrut)->kind == TY_OPT) {
        opt_elem = ty(st, scrut)->a;
    } else if (d != 0 && st->ck->defs[d].kind == D_VARIANT) {
        fields = at(st, st->ck->defs[d].node)->a;
    }
    uint32_t f = fields;
    for (uint32_t p = a->a; p != 0; p = at(st, p)->next) {
        uint32_t  decl = opt_elem != 0 ? opt_elem : f != 0 ? field_type(st->ck, f) : TY_ERR;
        struct xr v;
        part_read(st, s, decl, p, &v);
        v.type = read_type(st->ck, decl);
        if (opt_elem != 0) {
            v.root = s->root;
            v.place = s->place;
        }
        handles |= has_handle(st, v.type);
        bind_new(st, WB_LOCAL, at(st, p)->tok, NULL, p, v.type, &v);
        if (f != 0) {
            f = at(st, f)->next;
        }
    }
    return handles;
}

static void walk_match(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          s;
    uint64_t           snap[SCOPE_MAX / 64];
    uint64_t           acc[SCOPE_MAX / 64];
    int                consumed = 0;
    xwalk(st, e->a, P_VALUE, &s);
    xr_none(out, ntype(st, n));
    moved_save(st, snap);
    moved_save(st, acc);
    for (uint32_t arm = e->b; arm != 0; arm = at(st, arm)->next) {
        uint32_t  mark = wscope_push(st);
        struct xr v;
        if (bind_arm(st, arm, &s) && !consumed) {
            consumed = 1;
            move_check(st, e->a, P_MOVE, &s);
            moved_save(st, snap); /* the scrutinee is gone on every path */
        }
        xwalk(st, at(st, arm)->b, pos, &v);
        wscope_pop(st, mark);
        join_into(st, out, &v);
        moved_branch(st, snap, acc);
    }
    moved_join(st, acc);
}

/* The channels and the values sent are evaluated before any case runs,
 * then one body; the sent values are taken by their send. */
static void walk_select(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    uint64_t snap[SCOPE_MAX / 64];
    uint64_t acc[SCOPE_MAX / 64];
    xr_none(out, ntype(st, n));
    for (uint32_t c = at(st, n)->a; c != 0; c = at(st, c)->next) {
        const struct node* cs = at(st, c);
        struct xr          v;
        if (cs->a != 0) {
            struct xr ch;
            xwalk(st, cs->a, P_VALUE, &ch);
            if (!tok_is(st->ck, cs->tok, "recv")) {
                xwalk(st, cs->b, P_VALUE | P_MOVE, &v);
                copied_check(st, &v, "the message");
            }
        }
    }
    moved_save(st, snap);
    moved_save(st, acc);
    for (uint32_t c = at(st, n)->a; c != 0; c = at(st, c)->next) {
        const struct node* cs = at(st, c);
        uint32_t           mark = wscope_push(st);
        struct xr          v;
        if (cs->a != 0 && tok_is(st->ck, cs->tok, "recv")) {
            uint32_t ct = ntype(st, cs->a);
            uint32_t elem = ty(st, ct)->kind == TY_RCHAN ? ty(st, ct)->a : TY_ERR;
            bind_new(st, WB_LOCAL, at(st, cs->b)->tok, NULL, cs->b, elem, NULL);
        }
        xwalk(st, cs->c, pos, &v);
        wscope_pop(st, mark);
        join_into(st, out, &v);
        moved_branch(st, snap, acc);
    }
    moved_join(st, acc);
}

/* A loop's body may not move a binding of the loop's outside (consume);
 * for over elements holding handles would copy them (Decision: refused;
 * index the elements and use them in place). */
static void walk_loop(struct stacks* st, uint32_t n, struct xr* out) {
    const struct node* e = at(st, n);
    uint32_t           mark = wscope_push(st);
    uint32_t           saved_floor = st->repeat_floor;
    uint32_t           saved_node = st->repeat_node;
    struct xr          v;
    st->repeat_floor = st->depth;
    st->repeat_node = n;
    if (e->kind == N_WHILE) {
        xwalk(st, e->a, P_VALUE, &v);
    } else if (e->kind == N_FOR) {
        xwalk(st, e->a, P_VALUE, &v);
        uint32_t  it = ty(st, v.type)->kind == TY_RANGE ? TY_INT : TY_ERR;
        struct xr x;
        xr_none(&x, it);
        if (ty(st, v.type)->kind == TY_RCHAN) {
            it = ty(st, v.type)->a;
            x.type = it;
        } else if (type_is_sized(st->ck, type_through(st->ck, v.type))) {
            uint32_t decl = ty(st, type_through(st->ck, v.type))->a;
            part_read(st, &v, decl, n, &x);
            it = read_type(st->ck, decl);
            x.type = it;
            if (has_handle(st, it)) {
                char buf[TYPE_STR_MAX];
                place_text(st, e->a, buf, 0);
                check_error(st->ck, E_MOVED, "Moved", "for over %s copies a handle", buf);
            }
        }
        bind_new(st, WB_LOCAL, e->tok, NULL, n, it, &x);
    }
    walk_branch(st, e->kind == N_LOOP ? e->a : e->b, P_VALUE, &v);
    wscope_pop(st, mark);
    st->repeat_floor = saved_floor;
    st->repeat_node = saved_node;
    xr_none(out, ntype(st, n));
}

static void walk_let(struct stacks* st, uint32_t n, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          v;
    char               buf[TYPE_STR_MAX];
    xwalk(st, e->b, P_SINK | P_MOVE, &v);
    uint32_t l = ty(st, v.type)->kind == TY_TUPLE ? ty(st, v.type)->a : 0;
    for (uint32_t p = e->a; p != 0; p = at(st, p)->next) {
        uint32_t t = v.type;
        if (l != 0) {
            t = ty(st, l)->a;
            l = ty(st, l)->b;
        }
        uint32_t b = bind_new(st, WB_LOCAL, at(st, p)->tok, NULL, p, t, &v);
        if (b == 0) {
            continue;
        }
        st->binds[b].mut = st->ck->u->toks[e->tok].kind == T_VAR;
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
 * reference whose root lives at least as long as its own; a value written
 * through it goes to its root's storage. Decision: a var reference's root
 * is the one it was bound with, for the whole of its scope, so that a
 * retarget inside a loop cannot shorten what a use before it relied on. */
static void walk_assign(struct stacks* st, uint32_t n, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          pl;
    struct xr          v;
    char               buf[TYPE_STR_MAX];
    char               what[TYPE_STR_MAX];
    /* The value first, then the place: a var assigned over holds a value
     * again, moved or not before (lang.md 4). */
    xwalk(st, e->b, P_SINK | P_MOVE, &v);
    if (at(st, e->a)->kind == N_NAME) {
        uint32_t b = find_bind(st, at(st, e->a)->tok);
        if (b != 0) {
            moved_set(st, b, 0);
        }
    }
    xwalk(st, e->a, P_VALUE, &pl);
    place_text(st, e->a, buf, 0);
    place_text(st, e->b, what, 0);
    xr_none(out, TY_UNIT);
    if (pl.type == TY_ERR) {
        return;
    }
    uint32_t b = at(st, e->a)->kind == N_NAME ? find_bind(st, at(st, e->a)->tok) : 0;
    if (b != 0 && is_ref_type(st, st->binds[b].type)) {
        const struct wbind* wb = &st->binds[b];
        if (is_ref_type(st, v.type)) {
            if (rank_of(st, v.root) > rank_of(st, wb->root)) {
                char x[TYPE_STR_MAX];
                check_error(
                    st->ck, E_ROOT, "RootEscapes", "%s -> %s", root_name(st, v.root, x), buf);
            }
            return;
        }
        /* a whole value written through the reference: what the target
         * held is dropped where it lands, as below */
        if (tinfo_get(st, type_through(st->ck, wb->type), 0)->has_mem) {
            shrunk_check(st, &pl, e->a, 0);
        }
        store_check(st, wb->root, type_through(st->ck, wb->type), &v, what, buf);
        return;
    }
    /* A variable-size place given a whole new value is reset and rebuilt
     * (lang.md 3), which shrinks it: a reference into it may not be live.
     * A place holding a Memory capability likewise: the one it held is
     * dropped where the new value lands, and sv unmaps it, so a view
     * mapped through it may not be live, as at its drop (move_check). */
    if (is_varsize(st, pl.decl) || tinfo_get(st, pl.decl, 0)->has_mem) {
        shrunk_check(st, &pl, e->a, 0);
    }
    store_check(st, pl.place, pl.decl, &v, what, buf);
}

static void walk_return(struct stacks* st, uint32_t n, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          v;
    if (e->a != 0) {
        xwalk(st, e->a, P_VALUE | P_MOVE | P_KEPT, &v);
        if (v.type != TY_UNIT && v.type != TY_NEVER) {
            return_check(st, &v, 0, "the result");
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

/* The forms with nothing of their own to root: operands walked, the value
 * none, a string literal or an at static. */
static void walk_plain(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    const struct node* e = at(st, n);
    struct xr          v;
    xr_none(out, ntype(st, n));
    switch (e->kind) {
        case N_MULTI:
            for (uint32_t a = e->a; a != 0; a = at(st, a)->next) {
                xwalk(st, a, pos, &v);
                join_into(st, out, &v);
            }
            return;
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
        case N_RANGE:
        case N_BINARY:
            xwalk(st, e->a, P_VALUE, &v);
            xwalk(st, e->b, P_VALUE, &v);
            return;
        case N_UNARY:
        case N_ASSERT:
        case N_PANIC:  xwalk(st, e->a, P_VALUE, &v); return;
        case N_AWAIT:
            /* await a, b: each variable-size result lands on a temporary
             * stack of its own before the let copies it (lang/cco.c); a
             * single await's value is the node's own temporary below */
            for (uint32_t a = e->a; a != 0; a = at(st, a)->next) {
                xwalk(st, a, P_VALUE, &v);
                uint32_t t = ty(st, v.type)->kind == TY_TASK ? ty(st, v.type)->a : TY_ERR;
                if (at(st, e->a)->next != 0 && t != TY_ERR && t != TY_UNIT && is_varsize(st, t)) {
                    item_add(st, 0, a, stack_take(st, 1));
                }
            }
            return;
        case N_ASM:
            for (uint32_t a = e->b; a != 0; a = at(st, a)->next) {
                xwalk(st, a, P_VALUE, &v);
            }
            return;
        default: return;
    }
}

static void xwalk(struct stacks* st, uint32_t n, uint32_t pos, struct xr* out) {
    const struct node* e = at(st, n);
    switch (e->kind) {
        case N_NAME:   walk_name(st, n, out); break;
        case N_FIELD:  walk_field(st, n, out); break;
        case N_INDEX:  walk_index(st, n, out); break;
        case N_CALL:   walk_call(st, n, pos, out); break;
        case N_CONS:   walk_cons(st, n, pos, out); break;
        case N_PREFIX: walk_prefix(st, n, pos, out); break;
        case N_IF:
        case N_IFLET:  walk_if(st, n, pos, out); break;
        case N_MATCH:  walk_match(st, n, pos, out); break;
        case N_SELECT: walk_select(st, n, pos, out); break;
        case N_LOOP:
        case N_WHILE:
        case N_FOR:    walk_loop(st, n, out); break;
        case N_LET:    walk_let(st, n, out); break;
        case N_ASSIGN: walk_assign(st, n, out); break;
        case N_RETURN: walk_return(st, n, out); break;
        case N_BLOCK:  {
            uint32_t mark = wscope_push(st);
            walk_stmts(st, n, pos, 0, out);
            wscope_pop(st, mark);
            out->is_place = 0;
            break;
        }
        default: walk_plain(st, n, pos, out); break;
    }
    /* The context takes the value: a handle in it moves (lang.md 4). */
    if (pos & P_MOVE) {
        move_check(st, n, pos, out);
    }
    /* A new variable-size value that is not built where it goes: a
     * temporary with a stack of its own until the statement ends, so that
     * a callee's locals cannot overwrite it, since every callee's stacks
     * begin above everything live here. A new fixed-size value is rooted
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
        uint32_t s = stack_take(st, 1);
        item_add(st, 0, n, s);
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
        xwalk(st, s, at(st, s)->next == 0 ? pos : P_VALUE, out);
        if (at(st, s)->next == 0) {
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
    if (ck->defs[d].nvars != 0) {
        check_instance(ck, g);
    }
    ck->def = d;
    ck->stmt = 0;
    st->gnode = g;
    st->bind_count = 1;
    st->depth = 1;
    st->used = 0;
    st->temps = 0;
    st->need = 0;
    st->blocks_in_stmt = 0;
    st->repeat_floor = 0;
    st->repeat_node = 0;
    memset(st->moved, 0, sizeof st->moved);
    memset(st->lent, 0, sizeof st->lent);
    uint32_t l = ty(st, sig)->a;
    uint32_t k = 0;
    for (uint32_t p = fn->a; p != 0; p = at(st, p)->next, l = ty(st, l)->b, k++) {
        uint32_t t = type_subst(ck, ty(st, l)->a, gn->bindings);
        uint8_t  kind =
            ty(st, t)->kind == TY_FN ? WB_BLOCK
            : is_ref_type(st, t)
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
    uint32_t  pos = result != TY_UNIT ? P_VALUE | P_MOVE | P_KEPT : P_VALUE; /* the caller's */
    struct xr v;
    ck->stmt = 1;
    if (fn->c != 0 && at(st, fn->c)->kind == N_BLOCK && at(st, fn->c)->a == 0) {
        walk_stmts(st, fn->c, pos, 1, &v);
    } else {
        xwalk(st, fn->c, pos, &v);
    }
    if (result != TY_UNIT) {
        return_check(st, &v, 0, "the result");
    }
    wscope_pop(st, mark);
    st->ginfo[g].need = st->need;
    st->ginfo[g].walked = 1;
    ck->def = 0;
    ck->stmt = 0;
}
