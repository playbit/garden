/* Build diagnostics that follow stack and coroutine placement. Walk the
 * checked instances before testing for unsupported native operations. Only
 * reuse validation state and predicates from the host compiler. No output
 * buffers are installed and no expression or declaration is emitted. */
#include <string.h>
#include "lang/run.h"

static void visit(struct emitter* em, uint32_t n, uint32_t want);

static void enqueue(struct emitter* em, uint32_t g) {
    if (!g || em->gstate[g] || em->ck->gnodes[g].kind != G_FN)
        return;
    uint32_t d = em->ck->gnodes[g].def;
    if (!build_function(em, d))
        return;
    em->gstate[g] = 1;
    /* A suspending call belongs to the caller's body. Diagnose those
     * instances before the stand-alone functions called from the body. */
    if (co_inlined(em->co, g))
        em->rwork[em->rwork_tail++] = g;
    else
        em->work[em->work_tail++] = g;
}

static void arguments(struct emitter* em, uint32_t arg, uint32_t g, bool spawn) {
    struct checker* ck = em->ck;
    struct gnode*   instance = &ck->gnodes[g];
    uint32_t        list = g ? ck->types[ck->defs[instance->def].type].a : 0;
    for (uint32_t a = arg; a; a = ck->u->nodes[a].next) {
        uint32_t t = list ? type_subst(ck, ck->types[list].a, instance->bindings) : 0;
        visit(em, a, t);
        if (t && spawn && !varsize(em, t))
            transferable(em, t, 1);
        if (list)
            list = ck->types[list].b;
    }
}

static void spawn(struct emitter* em, uint32_t n) {
    struct checker*    ck = em->ck;
    const struct node* nodes = ck->u->nodes;
    const struct node* e = &nodes[n];
    uint32_t           g = ck->ninst[n];
    uint32_t           args = nodes[e->a].kind == N_CALL ? nodes[e->a].b : 0;
    bool               cell = (e->flags & NF_SPAWN_KIND) != NF_SPAWN_CORO;
    if (g && cell) {
        char word[SPAWN_WORD_MAX + 1];
        if (roots_spawn_word(em, n, g, word) < 0)
            return;
        roots_bindings(em, n, g, word);
        uint32_t given = spawn_name_node(ck, n);
        if (given)
            args = nodes[given].next;
    }
    arguments(em, args, g, cell);
    enqueue(em, g);
}

static void call(struct emitter* em, uint32_t n) {
    struct checker*    ck = em->ck;
    const struct node* nodes = ck->u->nodes;
    uint32_t           arg = nodes[n].b;
    uint32_t           g = ck->ninst[n];
    uint32_t           b = builtin_of(ck, n);
    if (!b) {
        arguments(em, arg, g, false);
        enqueue(em, g);
        return;
    }
    const struct builtin* bi = sys_at(b);
    bool                  send = !strcmp(bi->name, "send");
    bool                  outer = em->lending;
    if (send)
        em->lending = false;
    arguments(em, arg, 0, false);
    if (send) {
        if (em->lending)
            transferable(em, ck->types[ck->ntype[arg]].a, 1);
        em->lending = outer;
    } else if (!strcmp(bi->name, "sendraw")) {
        uint32_t gift = nodes[nodes[arg].next].next;
        if (gift && ck->types[ck->ntype[gift]].kind == TY_WCHAN)
            transferable(em, ck->ntype[gift], 1);
    } else if (bi->special == SB_LEND) {
        em->lending = true;
    } else if (bi->special == SB_DECODE) {
        decode_type(em, ck->types[ck->ntype[n]].a);
    } else if (bi->special == SB_FRAMES || bi->special == SB_INPUTS) {
        event_type(em, n);
    }
}

static void block(struct emitter* em, uint32_t n, uint32_t want, bool top) {
    struct checker*    ck = em->ck;
    const struct node* nodes = ck->u->nodes;
    uint32_t           index = 0;
    for (uint32_t s = nodes[n].b; s; s = nodes[s].next) {
        if (top)
            ck->stmt = ++index;
        visit(em, s, nodes[s].next ? 0 : want);
    }
}

/* Recurse only through the bounded parse tree. A value position that
 * converts to a variable-size optional differs from a binding, field,
 * assignment or push, which construct directly into their destination. */
static void visit(struct emitter* em, uint32_t n, uint32_t want) {
    if (!n)
        return;
    struct checker*    ck = em->ck;
    const struct node* nodes = ck->u->nodes;
    const struct node* e = &nodes[n];
    uint32_t           t = ck->ntype[n];
    switch (e->kind) {
        case N_BLOCK: block(em, n, want, false); return;
        case N_CALL:  call(em, n); break;
        case N_NAME:  {
            uint32_t d = names_lookup(ck, e->tok);
            if (d && ck->defs[d].kind == D_CONST)
                build_constant(em, d);
            break;
        }
        case N_IF:
        case N_IFLET:
            visit(em, e->a, 0);
            visit(em, e->b, want);
            visit(em, e->c, want);
            return;
        case N_MATCH:
        case N_SELECT:
            if (e->kind == N_MATCH)
                visit(em, e->a, 0);
            for (uint32_t a = e->kind == N_MATCH ? e->b : e->a; a; a = nodes[a].next) {
                if (e->kind == N_SELECT) {
                    visit(em, nodes[a].a, 0);
                    visit(em, nodes[a].b, 0);
                }
                visit(em, e->kind == N_MATCH ? nodes[a].b : nodes[a].c, want);
            }
            return;
        case N_PREFIX:
            if (ck->u->toks[e->tok].kind == T_SPAWN)
                spawn(em, n);
            else
                visit(em, e->a, 0);
            break;
        case N_CONS:
        case N_AWAIT:
        case N_MULTI: arguments(em, e->a, 0, false); break;
        case N_AT:    refuse(em, E_RAW, "Raw", "at (A9)"); break;
        case N_ASM:   refuse(em, E_RAW, "Raw", "asm (A9)"); break;
        case N_LET:   visit(em, e->b, 0); break;
        case N_RETURN:
            visit(em, e->a, type_results(ck, ck->types[ck->defs[ck->def].type].b));
            break;
        case N_ASSIGN:
            visit(em, e->b, 0);
            visit(em, e->a, 0);
            break;
        case N_RANGE:
        case N_INDEX:
        case N_BINARY:
        case N_WHILE:
        case N_FOR:
            visit(em, e->a, 0);
            visit(em, e->b, 0);
            break;
        case N_LOOP:
        case N_ASSERT:
        case N_PANIC:
        case N_FIELD:
        case N_UNARY:
        case N_NAMED:  visit(em, e->a, 0); break;
        default:       break;
    }
    if (want && ck->types[want].kind == TY_OPT && ck->types[want].a == t
        && !type_is_reference(ck, t) && ck->types[t].kind != TY_OPT)
        value_conversion(em, t, want);
}

uint32_t native_validate(struct emitter* em, struct checker* ck, struct stacks* st, struct co* co) {
    memset(em, 0, sizeof *em);
    em->ck = ck;
    em->co = co;
    em->st = st;
    if (!build_entry(ck))
        return ck->errors;
    roots_named(em);
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if (ck->defs[d].kind != D_GLOBAL)
            continue;
        ck->def = d;
        ck->stmt = 0;
        const struct node* global = &ck->u->nodes[ck->defs[d].node];
        if (build_global(em, global))
            visit(em, global->b, 0);
    }
    ck->def = ck->root;
    ck->stmt = 0;
    enqueue(em, inst_of_def(em, ck->root));
    /* Each instance enters just one queue and is checked once. */
    while (em->rwork_head < em->rwork_tail || em->work_head < em->work_tail) {
        uint32_t g =
            em->rwork_head < em->rwork_tail
                ? em->rwork[em->rwork_head++]
                : em->work[em->work_head++];
        const struct gnode* instance = &ck->gnodes[g];
        uint32_t            d = instance->def;
        if (ck->defs[d].nvars || instance->nblocks)
            check_instance(ck, g);
        ck->def = d;
        ck->stmt = 1;
        uint32_t body = ck->u->nodes[ck->defs[d].node].c;
        uint32_t result = type_subst(
            ck, type_results(ck, ck->types[ck->defs[d].type].b), instance->bindings);
        if (ck->u->nodes[body].kind == N_BLOCK)
            block(em, body, result, true);
        else
            visit(em, body, result);
    }
    ck->def = ck->stmt = 0;
    return ck->errors;
}
