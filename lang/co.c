/* lang/co.c: the coroutine analysis of the Garden app language (docs/lang.md
 * section 4, docs/lang_plan.md A6). Two walks over the instances the
 * checker made, each mirroring check_expr's shape (lang/expr.c) and bounded
 * by the tree the parser bounded.
 *
 * The first finds the suspension points: await, recv, send, a select
 * without default and for over a chan are the words that suspend (lang.md
 * 4, "Suspension points are words"); a call suspends when its callee does,
 * which the call graph says, so suspension is propagated over the edges
 * to a fixed point. It also finds the instances go starts, the roots,
 * whose frames the emitter generates, and whether the program uses
 * concurrency at all, in which case main runs as the first coroutine.
 *
 * The second applies the one rule of lang.md 3 and 4 that is the
 * emitter's precondition: no variable-size value may be live across a
 * suspension point, since the data stacks are assigned to instances and
 * another frame of the same instance, or a sibling coroutine with the
 * same base, runs in between (E033 Suspension). Decision: a local is live
 * from its binding to the end of its scope, a parameter copied in for the
 * whole body, a temporary (lang/roots.c's items) to the end of its
 * statement, and the rule covers sized values too, since they live on the
 * same stacks. A root's parameters and result are fixed-size for the same
 * reason: the frame is the only place they can wait.
 *
 * Decisions where lang.md leaves a rule open are marked "Decision:". */
#include <string.h>
#include "lang/co.h"

static const struct node* at(const struct co* co, uint32_t n) {
    return &co->ck->u->nodes[n];
}

static const struct type* ty(const struct co* co, uint32_t t) {
    return &co->ck->types[t];
}

static uint32_t ntype(const struct co* co, uint32_t n) {
    return co->ck->ntype[n];
}

static uint8_t tok_kind(const struct co* co, uint32_t tok) {
    return co->ck->u->toks[tok].kind;
}

/* The two walks. */
#define PH_MARK 1u /* suspension points, roots, the program's use of concurrency */
#define PH_RULE 2u /* variable-size values live across suspension points */

/* ---- the rule's state ------------------------------------------------------ */

/* Whether lang/roots.c gave node n a temporary stack in the current graph
 * node: an item with no name. Bound: the node's items. */
static int is_temp_node(const struct co* co, uint32_t n) {
    const struct ginfo* gi = &co->st->ginfo[co->gnode];
    for (uint32_t i = gi->items; i != 0; i = co->st->items[i].next) {
        const struct item* it = &co->st->items[i];
        if (it->node == n && it->tok == 0 && it->stack != NO_STACK) {
            return 1;
        }
    }
    return 0;
}

static void live_push(struct co* co, uint32_t tok, uint32_t type) {
    if (type == TY_ERR || !is_varsize(co->st, type)) {
        return;
    }
    if (co->live_count == CO_LIVE_MAX) {
        check_error(co->ck, 4, "Limit", "more than %u variable-size bindings", CO_LIVE_MAX);
        return;
    }
    co->live[co->live_count] = tok;
    co->reported[co->live_count] = 0;
    co->live_count++;
}

/* A suspension point: everything variable-size in scope or pending in the
 * statement is live across it. Each binding is reported once. */
static void suspend_here(struct co* co, uint32_t phase, const char* what) {
    if (phase != PH_RULE) {
        return;
    }
    for (uint32_t i = 0; i < co->live_count; i++) {
        if (co->reported[i]) {
            continue;
        }
        co->reported[i] = 1;
        check_error(
            co->ck,
            E_SUSPEND,
            "Suspension",
            "%.*s is live across %s",
            tok_len(co->ck, co->live[i]),
            tok_text(co->ck, co->live[i]),
            what);
    }
    if (co->temps != 0) {
        check_error(co->ck, E_SUSPEND, "Suspension", "a temporary is live across %s", what);
        co->temps = 0;
    }
}

/* ---- the walk --------------------------------------------------------------- */

static void xwalk(struct co* co, uint32_t n, uint32_t phase);
static void walk_stmts(struct co* co, uint32_t n, uint32_t phase, int top);

/* The parameter types of a call's callee: a function of the program through
 * the instance on the node, a block parameter through its binding's type.
 * 0 when unknown. */
static uint32_t callee_params(struct co* co, uint32_t n, uint32_t* bindings_out) {
    struct checker*    ck = co->ck;
    const struct node* e = at(co, n);
    uint32_t           tok = at(co, e->a)->tok;
    *bindings_out = 0;
    if (tok_kind(co, tok) == T_UPPER) {
        return 0;
    }
    uint32_t g = ck->ninst[n];
    if (g != 0 && ck->gnodes[g].kind == G_FN) {
        uint32_t sig = ck->defs[ck->gnodes[g].def].type;
        *bindings_out = g;
        return sig != TY_ERR ? ty(co, sig)->a : 0;
    }
    return 0;
}

/* A block filling a fn-typed parameter, walked where it is written, as the
 * block's own graph node: its parameters one scope in. In the rule walk
 * the caller's bindings stay live inside it, since the block runs inside
 * the callee inside the caller's statement. Each block is walked once per
 * phase (Decision: for a generic caller, under its first instance). */
static void walk_block_arg(struct co* co, uint32_t block, uint32_t fn, uint32_t phase) {
    struct checker*    ck = co->ck;
    const struct node* b = at(co, block);
    uint32_t           g = block_gnode(ck, block);
    uint32_t           saved_gnode = co->gnode;
    uint32_t           mark = co->live_count;
    if (phase == PH_RULE) {
        if (co->walked[g]) {
            return;
        }
        co->walked[g] = 1;
    }
    co->gnode = g;
    uint32_t l = fn != 0 && fn != TY_ERR ? ty(co, fn)->a : 0;
    if (b->a == 0 && l != 0) {
        live_push(co, 0, ty(co, l)->a); /* "it": no token, reported as a temporary would be */
    } else {
        for (uint32_t p = b->a; p != 0 && l != 0; p = at(co, p)->next, l = ty(co, l)->b) {
            live_push(co, at(co, p)->tok, ty(co, l)->a);
        }
    }
    walk_stmts(co, block, phase, 0);
    co->live_count = mark;
    co->gnode = saved_gnode;
}

/* The arguments of a call in order; a block argument against its fn type. */
static void walk_args(struct co* co, uint32_t a, uint32_t list, uint32_t g, uint32_t phase) {
    struct checker* ck = co->ck;
    for (; a != 0; a = at(co, a)->next) {
        uint32_t pt = list != 0 ? ty(co, list)->a : 0;
        if (pt != 0 && g != 0) {
            pt = type_subst(ck, pt, ck->gnodes[g].bindings);
        }
        if (at(co, a)->kind == N_BLOCK) {
            walk_block_arg(co, a, pt, phase);
        } else {
            xwalk(co, a, phase);
        }
        if (list != 0) {
            list = ty(co, list)->b;
        }
    }
}

/* go f args: f's instance is a root. Its parameters and result are
 * fixed-size, since the frame holds them from go until the task is awaited
 * or dropped, while the stacks belong to whoever runs. */
static void walk_go(struct co* co, uint32_t n, uint32_t phase) {
    struct checker*    ck = co->ck;
    const struct node* e = at(co, n);
    uint32_t           call = e->a;
    uint32_t           args = at(co, call)->kind == N_CALL ? at(co, call)->b : 0;
    uint32_t           g = ck->ninst[n];
    if (g == 0) {
        return; /* reported by the checker */
    }
    uint32_t            d = ck->gnodes[g].def;
    uint32_t            sig = ck->defs[d].type;
    const struct gnode* gn = &ck->gnodes[g];
    walk_args(co, args, sig != TY_ERR ? ty(co, sig)->a : 0, g, phase);
    if (phase != PH_MARK) {
        return;
    }
    co->root[g] = 1;
    co->conc = 1;
    char               buf[TYPE_STR_MAX];
    const struct node* fn = at(co, ck->defs[d].node);
    uint32_t           l = sig != TY_ERR ? ty(co, sig)->a : 0;
    for (uint32_t p = fn->a; p != 0 && l != 0; p = at(co, p)->next, l = ty(co, l)->b) {
        uint32_t t = type_subst(ck, ty(co, l)->a, gn->bindings);
        if (t != TY_ERR && is_varsize(co->st, t)) {
            check_error(
                co->ck,
                E_SUSPEND,
                "Suspension",
                "parameter %.*s of %.*s is %s, which no frame holds",
                tok_len(ck, at(co, p)->tok),
                tok_text(ck, at(co, p)->tok),
                tok_len(ck, ck->defs[d].tok),
                tok_text(ck, ck->defs[d].tok),
                type_str(ck, t, buf));
        }
    }
    uint32_t r = sig != TY_ERR ? type_subst(ck, type_results(ck, ty(co, sig)->b), gn->bindings) : 0;
    if (r != 0 && r != TY_ERR && r != TY_UNIT && is_varsize(co->st, r)) {
        check_error(
            co->ck,
            E_SUSPEND,
            "Suspension",
            "the result of %.*s is %s, which no frame holds",
            tok_len(ck, ck->defs[d].tok),
            tok_text(ck, ck->defs[d].tok),
            type_str(ck, r, buf));
    }
}

/* The block bound to the fn-typed parameter named tok of the instance being
 * walked, or 0: a call through such a parameter runs that block. */
static uint32_t param_block(struct co* co, uint32_t tok) {
    struct checker*     ck = co->ck;
    const struct gnode* gn = &ck->gnodes[co->inst];
    const struct node*  fn = at(co, ck->defs[gn->def].node);
    uint32_t            sig = ck->defs[gn->def].type;
    uint32_t            l = sig != TY_ERR ? ty(co, sig)->a : 0;
    uint32_t            k = 0;
    for (uint32_t p = fn->a; p != 0 && l != 0; p = at(co, p)->next, l = ty(co, l)->b) {
        uint32_t t = type_subst(ck, ty(co, l)->a, gn->bindings);
        if (ty(co, t)->kind != TY_FN) {
            continue;
        }
        if (tok_eq(ck, at(co, p)->tok, tok)) {
            return gn->blocks[k];
        }
        k++;
    }
    return 0;
}

static void call_suspends(struct co* co, uint32_t phase, uint32_t tok) {
    char what[64];
    snprintf(what, sizeof what, "a call of %.*s", tok_len(co->ck, tok), tok_text(co->ck, tok));
    suspend_here(co, phase, what);
}

static void walk_call(struct co* co, uint32_t n, uint32_t phase) {
    struct checker*    ck = co->ck;
    const struct node* e = at(co, n);
    uint32_t           tok = at(co, e->a)->tok;
    uint32_t           g;
    uint32_t           params = callee_params(co, n, &g);
    walk_args(co, e->b, params, g, phase);
    if (g != 0) {
        /* a call of the program's function: a suspension point when the
         * callee suspends; the callee's name for the message */
        if (co->suspends[g]) {
            call_suspends(co, phase, ck->defs[ck->gnodes[g].def].tok);
        }
        return;
    }
    if (tok_kind(co, tok) == T_UPPER) {
        return; /* Some */
    }
    uint32_t block = param_block(co, tok);
    if (block != 0) {
        /* a call through a fn-typed parameter runs the block bound to it in
         * this instance, which is on the graph as the block's node */
        if (co->suspends[block_gnode(ck, block)]) {
            call_suspends(co, phase, tok);
        }
        return;
    }
    if (names_lookup(ck, tok) != 0) {
        return; /* a type, or a function the checker reported */
    }
    uint32_t s = sys_lookup(tok_text(ck, tok), (uint32_t)tok_len(ck, tok));
    if (s == 0) {
        return;
    }
    const char* name = sys_at(s)->name;
    if (strcmp(name, "send") == 0 || strcmp(name, "recv") == 0) {
        co->direct[co->gnode] = 1;
        co->conc = 1;
        suspend_here(co, phase, name);
    } else if (strcmp(name, "channel") == 0 || strcmp(name, "close") == 0) {
        co->conc = 1;
    }
}

/* select: a suspension point without default (lang.md 4). The channel of
 * each case and the value sent are evaluated first, in order, then the
 * bodies each in a scope of their own. */
static void walk_select(struct co* co, uint32_t n, uint32_t phase) {
    uint32_t count = 0;
    int      has_default = 0;
    for (uint32_t c = at(co, n)->a; c != 0; c = at(co, c)->next) {
        const struct node* cs = at(co, c);
        if (cs->a == 0) {
            has_default = 1;
            continue;
        }
        count++;
        xwalk(co, cs->a, phase);
        if (!tok_is(co->ck, cs->tok, "recv")) {
            xwalk(co, cs->b, phase);
        }
    }
    co->conc = 1;
    if (count > co->select_max) {
        co->select_max = count;
    }
    if (!has_default) {
        co->direct[co->gnode] = 1;
        suspend_here(co, phase, "select");
    }
    for (uint32_t c = at(co, n)->a; c != 0; c = at(co, c)->next) {
        const struct node* cs = at(co, c);
        uint32_t           mark = co->live_count;
        if (cs->a != 0 && tok_is(co->ck, cs->tok, "recv")) {
            live_push(co, at(co, cs->b)->tok, ntype(co, cs->b));
        }
        xwalk(co, cs->c, phase);
        co->live_count = mark;
    }
}

static void walk_loop(struct co* co, uint32_t n, uint32_t phase) {
    const struct node* e = at(co, n);
    uint32_t           mark = co->live_count;
    if (e->kind == N_WHILE) {
        xwalk(co, e->a, phase);
    } else if (e->kind == N_FOR) {
        xwalk(co, e->a, phase);
        uint32_t it = ntype(co, e->a);
        if (ty(co, it)->kind == TY_CHAN) {
            co->direct[co->gnode] = 1;
            co->conc = 1;
            suspend_here(co, phase, "for over a chan");
            live_push(co, e->tok, ty(co, it)->a);
        } else if (ty(co, it)->kind != TY_RANGE && it != TY_ERR) {
            uint32_t through = type_through(co->ck, it);
            if (type_is_sized(co->ck, through)) {
                live_push(co, e->tok, read_type(co->ck, ty(co, through)->a));
            }
        }
    }
    uint32_t body = e->kind == N_LOOP ? e->a : e->b;
    walk_stmts(co, body, phase, 0);
    co->live_count = mark;
}

static void walk_if(struct co* co, uint32_t n, uint32_t phase) {
    const struct node* e = at(co, n);
    uint32_t           mark = co->live_count;
    xwalk(co, e->a, phase);
    if (e->kind == N_IFLET) {
        uint32_t v = ntype(co, e->a);
        live_push(co, e->tok, ty(co, v)->kind == TY_OPT ? ty(co, v)->a : TY_ERR);
    }
    xwalk(co, e->b, phase);
    co->live_count = mark;
    if (e->c != 0) {
        xwalk(co, e->c, phase);
        co->live_count = mark;
    }
}

/* One arm's names bound to the variant's fields, or Some's value. */
static void walk_match(struct co* co, uint32_t n, uint32_t phase) {
    const struct node* e = at(co, n);
    struct checker*    ck = co->ck;
    xwalk(co, e->a, phase);
    uint32_t s = type_through(ck, ntype(co, e->a));
    if (ty(co, s)->kind == TY_PACKED) {
        s = ty(co, s)->a;
    }
    for (uint32_t arm = e->b; arm != 0; arm = at(co, arm)->next) {
        const struct node* a = at(co, arm);
        uint32_t           mark = co->live_count;
        uint32_t           d = names_lookup(ck, a->tok);
        uint32_t f = d != 0 && ck->defs[d].kind == D_VARIANT ? at(co, ck->defs[d].node)->a : 0;
        for (uint32_t p = a->a; p != 0; p = at(co, p)->next) {
            uint32_t t =
                ty(co, s)->kind == TY_OPT ? ty(co, s)->a
                : f != 0                  ? read_type(ck, field_type(ck, f))
                                          : TY_ERR;
            live_push(co, at(co, p)->tok, t);
            if (f != 0) {
                f = at(co, f)->next;
            }
        }
        xwalk(co, a->b, phase);
        co->live_count = mark;
    }
}

static void walk_let(struct co* co, uint32_t n, uint32_t phase) {
    const struct node* e = at(co, n);
    xwalk(co, e->b, phase);
    uint32_t v = ntype(co, e->b);
    uint32_t l = ty(co, v)->kind == TY_TUPLE ? ty(co, v)->a : 0;
    for (uint32_t p = e->a; p != 0; p = at(co, p)->next) {
        uint32_t t = v;
        if (l != 0) {
            t = ty(co, l)->a;
            l = ty(co, l)->b;
        }
        live_push(co, at(co, p)->tok, t);
    }
}

static void xwalk(struct co* co, uint32_t n, uint32_t phase) {
    const struct node* e = at(co, n);
    switch (e->kind) {
        case N_CALL: walk_call(co, n, phase); break;
        case N_PREFIX:
            if (tok_kind(co, e->tok) == T_GO) {
                walk_go(co, n, phase);
            } else {
                xwalk(co, e->a, phase);
            }
            break;
        case N_AWAIT:
            for (uint32_t a = e->a; a != 0; a = at(co, a)->next) {
                xwalk(co, a, phase);
            }
            co->direct[co->gnode] = 1;
            co->conc = 1;
            suspend_here(co, phase, "await");
            break;
        case N_SELECT: walk_select(co, n, phase); break;
        case N_LOOP:
        case N_WHILE:
        case N_FOR:    walk_loop(co, n, phase); break;
        case N_IF:
        case N_IFLET:  walk_if(co, n, phase); break;
        case N_MATCH:  walk_match(co, n, phase); break;
        case N_LET:    walk_let(co, n, phase); break;
        case N_BLOCK:  {
            uint32_t mark = co->live_count;
            walk_stmts(co, n, phase, 0);
            co->live_count = mark;
            break;
        }
        case N_CONS:
            for (uint32_t a = e->a; a != 0; a = at(co, a)->next) {
                xwalk(co, at(co, a)->kind == N_NAMED ? at(co, a)->a : a, phase);
            }
            break;
        case N_MULTI:
        case N_ASM:
            for (uint32_t a = e->kind == N_ASM ? e->b : e->a; a != 0; a = at(co, a)->next) {
                xwalk(co, a, phase);
            }
            break;
        case N_FIELD:
        case N_UNARY:
        case N_ASSERT:
        case N_PANIC:
        case N_AT:     xwalk(co, e->a, phase); break;
        case N_INDEX:
        case N_RANGE:
        case N_BINARY:
        case N_ASSIGN:
            xwalk(co, e->a, phase);
            xwalk(co, e->b, phase);
            break;
        case N_RETURN:
            if (e->a != 0) {
                xwalk(co, e->a, phase);
            }
            break;
        default: break;
    }
    if (phase == PH_RULE && is_temp_node(co, n)) {
        co->temps++; /* a variable-size value on a temporary stack until the statement ends */
    }
}

/* The statements of a block: each frees its temporaries at its end, but the
 * last, whose value is the block's. The outermost block of a definition
 * numbers its statements for messages. */
static void walk_stmts(struct co* co, uint32_t n, uint32_t phase, int top) {
    uint32_t i = 0;
    for (uint32_t s = at(co, n)->b; s != 0; s = at(co, s)->next) {
        uint32_t saved = co->temps;
        i++;
        if (top) {
            co->ck->stmt = i;
        }
        xwalk(co, s, phase);
        if (at(co, s)->next != 0) {
            co->temps = saved;
        }
    }
}

/* ---- instances ---------------------------------------------------------------- */

/* One instance, in one phase: its parameters copied in are live for the
 * body (the rule), its body walked. A generic instance has its types
 * refreshed on the nodes first. */
static void co_walk_instance(struct co* co, uint32_t g, uint32_t phase) {
    struct checker*     ck = co->ck;
    const struct gnode* gn = &ck->gnodes[g];
    uint32_t            d = gn->def;
    uint32_t            sig = ck->defs[d].type;
    const struct node*  fn = at(co, ck->defs[d].node);
    if (sig == TY_ERR || fn->c == 0) {
        return;
    }
    if (ck->defs[d].nvars != 0) {
        check_instance(ck, g);
    }
    ck->def = d;
    ck->stmt = 0;
    co->inst = g;
    co->gnode = g;
    co->live_count = 0;
    co->temps = 0;
    uint32_t l = ty(co, sig)->a;
    for (uint32_t p = fn->a; p != 0 && l != 0; p = at(co, p)->next, l = ty(co, l)->b) {
        uint32_t t = type_subst(ck, ty(co, l)->a, gn->bindings);
        if (!type_is_reference(ck, t) && ty(co, t)->kind != TY_FN) {
            live_push(co, at(co, p)->tok, t);
        }
    }
    ck->stmt = 1;
    if (at(co, fn->c)->kind == N_BLOCK && at(co, fn->c)->a == 0) {
        walk_stmts(co, fn->c, phase, 1);
    } else {
        xwalk(co, fn->c, phase);
    }
    co->live_count = 0;
    ck->def = 0;
    ck->stmt = 0;
}

/* A global's initializer runs before main, outside every coroutine, so it
 * may not suspend. Decision: reported as E020 Flow, like a return outside
 * a function. */
static void walk_globals(struct co* co) {
    struct checker* ck = co->ck;
    for (uint32_t d = 1; d < ck->def_count; d++) {
        const struct def* def = &ck->defs[d];
        if (def->kind != D_GLOBAL || def->state != DS_DONE || at(co, def->node)->b == 0) {
            continue;
        }
        ck->def = d;
        ck->stmt = 1;
        co->inst = 0;
        co->gnode = 0;
        co->direct[0] = 0;
        xwalk(co, at(co, def->node)->b, PH_MARK);
        if (co->direct[0]) {
            check_error(ck, 20, "Flow", "a global's initializer suspends");
            co->direct[0] = 0;
        }
    }
    ck->def = 0;
    ck->stmt = 0;
}

/* Suspension over the call graph to a fixed point. Bound: each round marks
 * at least one more node or is the last. */
static void propagate(struct co* co) {
    struct checker* ck = co->ck;
    int             changed = 1;
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        co->suspends[g] = co->direct[g];
    }
    for (uint32_t round = 0; changed && round < ck->gnode_count; round++) {
        changed = 0;
        for (uint32_t g = 1; g < ck->gnode_count; g++) {
            if (co->suspends[g]) {
                continue;
            }
            for (uint32_t e = ck->gnodes[g].edges; e != 0; e = ck->edges[e].next) {
                if (co->suspends[ck->edges[e].to]) {
                    co->suspends[g] = 1;
                    changed = 1;
                    break;
                }
            }
        }
    }
}

/* Whether a definition is the prelude's, which the report leaves out. */
static int is_prelude(const struct co* co, uint32_t d) {
    const struct unit* u = co->ck->u;
    return u->toks[co->ck->defs[d].tok].off >= u->user_len;
}

static void report(struct co* co, FILE* out) {
    struct checker* ck = co->ck;
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        if (!co->suspends[g]) {
            continue;
        }
        uint32_t d = ck->gnodes[g].kind == G_FN ? ck->gnodes[g].def : co->st->ginfo[g].bdef;
        if (d == 0 || is_prelude(co, d)) {
            continue;
        }
        fputs("suspends ", out);
        report_name(co->st, out, g);
        fputc('\n', out);
    }
}

uint32_t coroutines(struct co* co, struct checker* ck, struct stacks* st, FILE* out) {
    uint32_t errors = ck->errors;
    co->ck = ck;
    co->st = st;
    memset(co->direct, 0, sizeof(uint8_t) * ck->gnode_count);
    memset(co->suspends, 0, sizeof(uint8_t) * ck->gnode_count);
    memset(co->root, 0, sizeof(uint8_t) * ck->gnode_count);
    memset(co->walked, 0, sizeof(uint8_t) * ck->gnode_count);
    co->conc = 0;
    co->select_max = 1;
    walk_globals(co);
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        if (ck->gnodes[g].kind == G_FN) {
            co_walk_instance(co, g, PH_MARK);
        }
    }
    propagate(co);
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        if (ck->gnodes[g].kind == G_FN && co->suspends[g]) {
            co_walk_instance(co, g, PH_RULE);
        }
    }
    if (ck->errors == errors && out != NULL) {
        report(co, out);
    }
    return ck->errors - errors;
}
