/* lang/co.c: the coroutine analysis of the Garden app language (docs/lang.md
 * section 4, docs/lang_plan.md A6 and A6b). One walk over the instances the
 * checker made, mirroring check_expr's shape (lang/expr.c) and bounded by
 * the tree the parser bounded.
 *
 * It finds the suspension points: await, recv, send, spawn, a select
 * without default and for over an rchan are the words that suspend
 * (lang.md 4, "Suspension points are words"); a call suspends when its
 * callee does, which the call graph says, so suspension is propagated over
 * the edges to a fixed point. It also finds the instances spawn coro starts, the roots, whose
 * frames the emitter generates, and whether the program uses concurrency
 * at all, in which case main runs as the first coroutine.
 *
 * Then each root's stack need (lang.md 3, "Stacks are a coroutine's"): a
 * root's data stacks are its own, numbered from 0 like main's, and spawn coro takes
 * that many from the free list. What runs on them is the root's body and
 * everything inlined into it: a callee with block parameters, a callee that
 * suspends, and the blocks those call, each based above its caller's need
 * as lang/stacks.c bases a static callee; a plain callee runs on its static
 * stacks, which lie above everything the starter holds. The need is the
 * highest base plus need over that tree. Decision: nothing is analyzed for
 * liveness across suspension points: a coroutine's variable-size values
 * live on stacks no other coroutine runs on.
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

/* ---- the walk --------------------------------------------------------------- */

static void xwalk(struct co* co, uint32_t n);
static void walk_stmts(struct co* co, uint32_t n, int top);

/* A block filling a fn-typed parameter, walked where it is written, as the
 * block's own graph node. */
static void walk_block_arg(struct co* co, uint32_t block) {
    uint32_t saved_gnode = co->gnode;
    co->gnode = block_gnode(co->ck, block, saved_gnode);
    walk_stmts(co, block, 0);
    co->gnode = saved_gnode;
}

static void walk_args(struct co* co, uint32_t a) {
    for (; a != 0; a = at(co, a)->next) {
        if (at(co, a)->kind == N_BLOCK) {
            walk_block_arg(co, a);
        } else {
            xwalk(co, a);
        }
    }
}

/* spawn coro f args and spawn cell f args: f's instance is a root. A root
 * spawn cell starts is the first coroutine of another cell of this binary,
 * with stacks from that cell's free list, as a root spawn coro starts has
 * here. spawn cell and spawn prog suspend: the spawner waits for the
 * cell's start (lang/crtbedrock.c g_spawn). */
static void walk_go(struct co* co, uint32_t n) {
    const struct node* e = at(co, n);
    uint32_t           call = e->a;
    uint32_t           g = co->ck->ninst[n];
    walk_args(co, at(co, call)->kind == N_CALL ? at(co, call)->b : 0);
    if (g != 0)
        co->root[g] = 1;
    else
        xwalk(co, at(co, call)->a); /* the program value */
    co->conc = 1;
    if ((e->flags & NF_SPAWN_KIND) != NF_SPAWN_CORO) {
        co->direct[co->gnode] = 1;
    } else {
        co->has_go = 1;
    }
}

/* The block bound to the fn-typed parameter named tok of the instance being
 * walked, or 0: a call through such a parameter runs that block. */
static uint32_t param_block(struct co* co, uint32_t tok) {
    struct checker* ck = co->ck;
    if (ck->u->toks[tok].qual) {
        return 0; /* scene.put: never a parameter */
    }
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

static void walk_call(struct co* co, uint32_t n) {
    struct checker*    ck = co->ck;
    const struct node* e = at(co, n);
    uint32_t           tok = at(co, e->a)->tok;
    walk_args(co, e->b);
    uint32_t g = ck->ninst[n];
    if (g != 0 && co->gnode == 0 && co->called[g] == 0) {
        co->called[g] = ck->def; /* a global's initializer: globals_calls */
    }
    if (g != 0 || tok_kind(co, tok) == T_UPPER || param_block(co, tok) != 0
        || names_lookup(ck, tok) != 0)
    {
        return; /* a function of the program, Some, a block, or a type */
    }
    uint32_t s = sys_lookup(tok_text(ck, tok), (uint32_t)tok_len(ck, tok));
    if (s == 0) {
        return;
    }
    const char* name = sys_at(s)->name;
    if (sys_at(s)->special == SB_LEND)
        co->loans = 1;
    if (!strcmp(name, "send") || !strcmp(name, "recv") || !strcmp(name, "yield")) {
        co->direct[co->gnode] = 1;
        co->conc = 1;
    } else if (strcmp(name, "channel") == 0 || strcmp(name, "clone") == 0) {
        co->conc = 1;
    }
}

/* select: a suspension point without default (lang.md 4). */
static void walk_select(struct co* co, uint32_t n) {
    uint32_t count = 0;
    int      has_default = 0;
    for (uint32_t c = at(co, n)->a; c != 0; c = at(co, c)->next) {
        const struct node* cs = at(co, c);
        if (cs->a == 0) {
            has_default = 1;
        } else if (tok_is(co->ck, cs->tok, "until")) {
            xwalk(co, cs->a); /* the deadline: on no channel, so no wait node */
        } else {
            count++;
            xwalk(co, cs->a);
            if (cs->b) {
                xwalk(co, cs->b);
            }
        }
        xwalk(co, cs->c);
    }
    co->conc = 1;
    if (count > co->select_max) {
        co->select_max = count;
    }
    if (!has_default) {
        co->direct[co->gnode] = 1;
    }
}

static void walk_loop(struct co* co, uint32_t n) {
    const struct node* e = at(co, n);
    if (e->kind == N_WHILE) {
        xwalk(co, e->a);
    } else if (e->kind == N_FOR) {
        xwalk(co, e->a);
        if (ty(co, ntype(co, e->a))->kind == TY_RCHAN) {
            co->direct[co->gnode] = 1;
            co->conc = 1;
        }
    }
    walk_stmts(co, e->kind == N_LOOP ? e->a : e->b, 0);
}

static void xwalk(struct co* co, uint32_t n) {
    const struct node* e = at(co, n);
    switch (e->kind) {
        case N_CALL: walk_call(co, n); break;
        case N_PREFIX:
            if (tok_kind(co, e->tok) == T_SPAWN) {
                walk_go(co, n);
            } else {
                xwalk(co, e->a);
            }
            break;
        case N_AWAIT:
            for (uint32_t a = e->a; a != 0; a = at(co, a)->next) {
                xwalk(co, a);
            }
            co->direct[co->gnode] = 1;
            co->conc = 1;
            break;
        case N_SELECT: walk_select(co, n); break;
        case N_LOOP:
        case N_WHILE:
        case N_FOR:    walk_loop(co, n); break;
        case N_BLOCK:  walk_stmts(co, n, 0); break;
        case N_MATCH:
            xwalk(co, e->a);
            for (uint32_t arm = e->b; arm != 0; arm = at(co, arm)->next) {
                xwalk(co, at(co, arm)->b);
            }
            break;
        case N_CONS:
            for (uint32_t a = e->a; a != 0; a = at(co, a)->next) {
                xwalk(co, at(co, a)->kind == N_NAMED ? at(co, a)->a : a);
            }
            break;
        case N_MULTI:
        case N_ASM:
            for (uint32_t a = e->kind == N_ASM ? e->b : e->a; a != 0; a = at(co, a)->next) {
                xwalk(co, a);
            }
            break;
        case N_IF:
        case N_IFLET:
            xwalk(co, e->a);
            xwalk(co, e->b);
            if (e->c != 0) {
                xwalk(co, e->c);
            }
            break;
        case N_FIELD:
        case N_UNARY:
        case N_ASSERT:
        case N_PANIC:
        case N_AT:     xwalk(co, e->a); break;
        case N_INDEX:
        case N_RANGE:
        case N_BINARY:
        case N_ASSIGN:
            xwalk(co, e->a);
            xwalk(co, e->b);
            break;
        case N_LET: xwalk(co, e->b); break;
        case N_RETURN:
            if (e->a != 0) {
                xwalk(co, e->a);
            }
            break;
        default: break;
    }
}

/* The statements of a block; the outermost block of a definition numbers
 * its statements for messages. */
static void walk_stmts(struct co* co, uint32_t n, int top) {
    uint32_t i = 0;
    for (uint32_t s = at(co, n)->b; s != 0; s = at(co, s)->next) {
        i++;
        if (top) {
            co->ck->stmt = i;
        }
        xwalk(co, s);
    }
}

/* ---- instances ---------------------------------------------------------------- */

static void co_walk_instance(struct co* co, uint32_t g) {
    struct checker*     ck = co->ck;
    const struct gnode* gn = &ck->gnodes[g];
    uint32_t            d = gn->def;
    const struct node*  fn = at(co, ck->defs[d].node);
    if (ck->defs[d].type == TY_ERR || fn->c == 0) {
        return;
    }
    if (ck->defs[d].nvars != 0 || ck->gnodes[g].nblocks) {
        check_instance(ck, g); /* its types on the nodes */
    }
    ck->def = d;
    ck->stmt = 1;
    co->inst = g;
    co->gnode = g;
    if (at(co, fn->c)->kind == N_BLOCK && at(co, fn->c)->a == 0) {
        walk_stmts(co, fn->c, 1);
    } else {
        xwalk(co, fn->c);
    }
    ck->def = 0;
    ck->stmt = 0;
}

/* A global's initializer runs before main, outside every coroutine, so it
 * may not suspend. Decision: reported as E020 Flow, like a return outside
 * a function. */
static void walk_globals(struct co* co) {
    struct checker* ck = co->ck;
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t          d = ck->prog[i];
        const struct def* def = &ck->defs[d];
        if (def->kind != D_GLOBAL || def->state != DS_DONE || at(co, def->node)->b == 0) {
            continue;
        }
        ck->def = d;
        ck->stmt = 1;
        co->inst = 0;
        co->gnode = 0;
        co->direct[0] = 0;
        xwalk(co, at(co, def->node)->b);
        if (co->direct[0]) {
            check_error(ck, 20, "Flow", "a global's initializer suspends");
            co->direct[0] = 0;
        }
    }
    ck->def = 0;
    ck->stmt = 0;
}

/* A global's initializer that calls a function that suspends suspends
 * too, which walk_globals cannot see before propagate: E020 at the global,
 * naming the function, once for each function an initializer calls first.
 * Without it the build met the suspension point outside every coroutine. */
static void globals_calls(struct co* co) {
    struct checker* ck = co->ck;
    char            name[DEF_STR_MAX];
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        uint32_t d = co->called[g];
        if (d == 0 || !co->suspends[g]) {
            continue;
        }
        ck->def = d;
        ck->stmt = 1;
        check_error(
            ck,
            20,
            "Flow",
            "a global's initializer calls %s, which suspends",
            def_str(ck, ck->gnodes[g].def, name));
    }
    ck->def = 0;
    ck->stmt = 0;
}

/* Suspension over the call graph to a fixed point, over its calls: a spawn coro
 * start is no call, its root suspending on stacks of its own while the
 * starter runs on. Bound: each round marks at least one more node or is
 * the last. */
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
                if (!ck->edges[e].go && co->suspends[ck->edges[e].to]) {
                    co->suspends[g] = 1;
                    changed = 1;
                    break;
                }
            }
        }
    }
}

/* Whether a call of g from inlined code is inlined too (lang/ccall.c): a
 * block, an instance with block parameters, or one that suspends. */
static int is_inlined(const struct co* co, uint32_t g) {
    const struct gnode* gn = &co->ck->gnodes[g];
    return gn->kind == G_BLOCK || gn->nblocks != 0 || co->suspends[g];
}

/* Each root's need: over the stacks pass's order (callees before callers,
 * so its reverse has every caller before its callees), each node reached
 * from the root through inlined calls is based above its caller, and the
 * need is the highest base plus need. Bound: roots x nodes. */
static void root_needs(struct co* co) {
    struct checker* ck = co->ck;
    struct stacks*  st = co->st;
    for (uint32_t r = 1; r < ck->gnode_count; r++) {
        if (!co->root[r]) {
            continue;
        }
        for (uint32_t g = 1; g < ck->gnode_count; g++) {
            co->rel[g] = UINT32_MAX;
        }
        co->rel[r] = 0;
        const struct gnode* root = &ck->gnodes[r];
        uint32_t            sig = ck->defs[root->def].type;
        uint32_t result = type_subst(ck, type_results(ck, ty(co, sig)->b), root->bindings);
        /* At completion the body's slots can hold the result. Only fields
         * returned from elsewhere need copying into them. */
        co->rneed[r] = tinfo_get(st, result, 0)->tuple_parts;
        for (uint32_t i = st->order_count; i > 0; i--) {
            uint32_t g = st->order[i - 1];
            if (co->rel[g] == UINT32_MAX) {
                continue;
            }
            uint32_t top = co->rel[g] + st->ginfo[g].need;
            if (top > co->rneed[r]) {
                co->rneed[r] = top;
            }
            for (uint32_t e = ck->gnodes[g].edges; e != 0; e = ck->edges[e].next) {
                uint32_t to = ck->edges[e].to;
                if (ck->edges[e].go || !is_inlined(co, to)) {
                    continue;
                }
                if (co->rel[to] == UINT32_MAX || top > co->rel[to]) {
                    co->rel[to] = top;
                }
            }
        }
    }
}

/* One line per instance and block that suspends, and one per root spawn coro
 * starts, with the root's stack need (lang.md 5): "suspends fn fetch need
 * 2", or "coro fn square need 0" for a root that never suspends, whose
 * need the free list still pays ("root" names a persistent root in the
 * stack report). */
static void report(struct co* co, struct out* out) {
    struct checker* ck = co->ck;
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        if (!co->suspends[g] && !co->root[g]) {
            continue;
        }
        uint32_t d = ck->gnodes[g].kind == G_FN ? ck->gnodes[g].def : co->st->ginfo[g].bdef;
        if (d == 0 || def_is_prelude(ck, d)) { /* the prelude's are left out */
            continue;
        }
        out_put(out, co->suspends[g] ? "suspends " : "coro ");
        report_name(co->st, out, g);
        if (co->root[g]) {
            out_printf(out, " need %u", co->rneed[g]);
        }
        out_char(out, '\n');
    }
}

uint32_t co_mark(struct co* co, struct checker* ck) {
    uint32_t errors = ck->errors;
    co->ck = ck;
    co->st = NULL;
    memset(co->direct, 0, sizeof(uint8_t) * ck->gnode_count);
    memset(co->suspends, 0, sizeof(uint8_t) * ck->gnode_count);
    memset(co->root, 0, sizeof(uint8_t) * ck->gnode_count);
    memset(co->rneed, 0, sizeof(uint32_t) * ck->gnode_count);
    memset(co->called, 0, sizeof(uint32_t) * ck->gnode_count);
    co->conc = ck->root && ck->defs[ck->root].kind == D_FN
            && ck->u->nodes[ck->defs[ck->root].node].a;
    co->has_go = 0;
    co->loans = 0;
    co->select_max = 1;
    /* A handle type anywhere needs the runtime that counts its holders,
     * whatever the program does with it: a binding of it drops at its
     * scope's exit (lang.md 4). */
    for (uint32_t t = 1; t < ck->type_count; t++) {
        uint8_t k = ck->types[t].kind;
        if ((k == TY_WCHAN || k == TY_RCHAN || k == TY_TASK) && !ck->types[t].has_var) {
            co->conc = 1; /* the builtins' own signatures have variables: not these */
        }
    }
    walk_globals(co);
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        if (ck->gnodes[g].kind == G_FN) {
            co_walk_instance(co, g);
        }
    }
    propagate(co);
    globals_calls(co);
    return ck->errors - errors;
}

/* The stack pass visits callees first. A scrubbed call may only leave
 * scratch on the native stack. Other coroutine or growable data frames
 * have a different lifetime and cannot be erased at this return. */
static void check_scrubbed(struct co* co) {
    struct checker* ck = co->ck;
    uint8_t         outside[GNODES_MAX] = { 0 };
    for (uint32_t i = 0; i < co->st->order_count; i++) {
        uint32_t            g = co->st->order[i];
        const struct gnode* gn = &ck->gnodes[g];
        outside[g] = co->suspends[g] || co->st->ginfo[g].need;
        for (uint32_t e = gn->edges; e; e = ck->edges[e].next) {
            outside[g] |= ck->edges[e].go || outside[ck->edges[e].to];
        }
        if (gn->kind != G_FN || !(at(co, ck->defs[gn->def].node)->flags & NF_SCRUB))
            continue;
        ck->def = gn->def;
        ck->stmt = 0;
        const struct type* sig = ty(co, ck->defs[gn->def].type);
        if (outside[g] || co->root[g] || gn->nblocks) {
            check_error(
                ck, 20, "Flow", "scrub fn requires ordinary calls and native stack storage");
            continue;
        }
        uint32_t result = type_subst(ck, type_results(ck, sig->b), gn->bindings);
        if (result != TY_BOOL || !sig->a) {
            check_error(ck, 8, "Type", "scrub fn takes borrowed inputs and returns bool");
            continue;
        }
        for (uint32_t l = sig->a; l; l = ty(co, l)->b) {
            uint32_t t = type_subst(ck, ty(co, l)->a, gn->bindings);
            uint8_t  k = ty(co, t)->kind;
            if (k != TY_REF && k != TY_VIEW && k != TY_SLICE) {
                check_error(ck, 8, "Type", "scrub fn parameters must be refs, views or slices");
                break;
            }
        }
    }
    ck->def = 0;
    ck->stmt = 0;
}

uint32_t coroutines(struct co* co, struct checker* ck, struct stacks* st, struct out* out) {
    uint32_t errors = ck->errors;
    co->st = st;
    check_scrubbed(co);
    root_needs(co);
    if (ck->errors == errors && out != NULL) {
        report(co, out);
    }
    return ck->errors - errors;
}
