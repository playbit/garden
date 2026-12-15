/* lang/ccall.c: the calls of the Garden app language as C (docs/lang_plan.md
 * A4): a function instance as a C call, an instance with block parameters
 * inlined at its one call site with the blocks inlined where it calls
 * them, the builtins, the sys surface over cell/sys.h through hcall, with
 * runs of pushed calls flushed by one doorbell, and print as the prelude's
 * printers filling one buffer that one write empties (src/, the prelude),
 * or as one write of its literals (docs/lang_plan.md A6e). A variable-size
 * argument is a pointer to the caller's value, which the callee copies
 * onto the parameter's own stack at entry; a variable-size result is a
 * pointer to the value on the callee's stack, which the caller copies
 * (lang/cstack.c). Decisions where the plan leaves a choice open are
 * marked "Decision:". */
#include <stdio.h>
#include <string.h>
#include "lang/emit.h"

static const struct node* at(const struct emitter* em, uint32_t n) {
    return &em->ck->u->nodes[n];
}

static const struct type* ty(const struct emitter* em, uint32_t t) {
    return &em->ck->types[t];
}

static uint32_t ntype(const struct emitter* em, uint32_t n) {
    return em->ck->ntype[n];
}

static int is_unit(uint32_t t) {
    return t == TY_UNIT || t == TY_NEVER || t == TY_ERR;
}

/* ---- arguments ---------------------------------------------------------- */

/* The value arguments of a call against the parameter types in list, each
 * converted and copied into a temporary of its own, so that a callee
 * reading a parameter after writing through a reference to the same
 * place sees the value it was passed; an argument at a value parameter is
 * taken by the callee (lang.md 4: a handle passed moves). Blocks are
 * skipped. Returns the count. */
static uint32_t args_emit(
    struct emitter* em, uint32_t a, uint32_t list, const uint32_t* bindings, char args[][CX_MAX]) {
    uint32_t count = 0;
    char     v[CX_MAX];
    for (; a != 0 && count < FN_PARAMS_MAX; a = at(em, a)->next, count++) {
        uint32_t pt = list != 0 ? ty(em, list)->a : 0;
        if (bindings != NULL && pt != 0) {
            pt = type_subst(em->ck, pt, bindings);
        }
        args[count][0] = 0;
        if (at(em, a)->kind != N_BLOCK) {
            type_refused(em, pt);
            xas(em, a, pt, v);
            temp_init(em, pt, v, args[count]);
            if (tinfo_get(em->st, pt, 0)->tuple_parts) {
                local_tuple_parts(em, frame_top(em), a, 0, pt, args[count]);
            }
            eline(em, "(void)%s;", args[count]); /* a parameter the body never reads */
            if (pt != 0 && !type_is_reference(em->ck, pt)) {
                consume(em, a);
            }
        }
        if (list != 0) {
            list = ty(em, list)->b;
        }
    }
    return count;
}

/* ---- the program's functions -------------------------------------------- */

/* The body of the instance of the current frame into dest: a block with
 * its statements numbered, or one expression. */
void emit_body(struct emitter* em, uint32_t g, const char* dest) {
    struct checker*    ck = em->ck;
    const struct node* fn = at(em, ck->defs[ck->gnodes[g].def].node);
    uint32_t           result = frame_top(em)->result;
    ck->stmt = 1;
    if (at(em, fn->c)->kind == N_BLOCK && at(em, fn->c)->a == 0) {
        emit_stmts(em, fn->c, dest, result, 1);
    } else {
        semit(em, fn->c, dest, result);
    }
}

/* An instance with block parameters, inlined at its call site: the
 * arguments in temporaries, the parameters bound in a frame of its own,
 * the body in a C block, a return as a jump to the label after it.
 * Decision: such an instance has exactly one call site, since the blocks
 * are part of its key, so it is inlined there rather than emitted as a C
 * function with an environment; its blocks see the caller's locals as C
 * variables of the enclosing scope. An instance that suspends is inlined
 * the same way at every call site (Decision, lang/cco.c): called directly,
 * a coroutine runs to completion inside its caller (lang.md 4), and its
 * suspension points are resume points of the caller's state machine. */
void xinline(struct emitter* em, uint32_t n, uint32_t g, char* out) {
    struct checker*     ck = em->ck;
    const struct gnode* gn = &ck->gnodes[g];
    uint32_t            d = gn->def;
    const struct node*  fn = at(em, ck->defs[d].node);
    uint32_t            sig = ck->defs[d].type;
    uint32_t            saved_def = ck->def;
    uint32_t            saved_stmt = ck->stmt;
    char                args[FN_PARAMS_MAX][CX_MAX];
    if (ck->defs[d].nvars != 0 || ck->gnodes[g].nblocks) {
        check_instance(ck, g); /* the callee's nodes typed for this instance */
        ck->def = saved_def;
        ck->stmt = saved_stmt;
    }
    args_emit(em, at(em, n)->b, ty(em, sig)->a, gn->bindings, args);
    uint32_t result = type_subst(ck, type_results(ck, ty(em, sig)->b), gn->bindings);
    out[0] = 0;
    if (!is_unit(result)) {
        temp_new(em, result, out);
    }
    uint32_t             mark = scope_mark(em);
    const struct eframe* parent = frame_top(em);
    uint8_t              dyn = parent->dyn;
    uint32_t             rel = parent->rel_base + em->st->ginfo[parent->gnode].need;
    struct eframe*       fr = frame_push(em, EF_INLINE, 0);
    fr->gnode = g;
    fr->dyn = dyn; /* the inlined body runs on the caller's stacks, above its need */
    fr->rel_base = rel;
    fr->result = result;
    fr->label = label_new(em);
    fr->saved_def = saved_def;
    fr->saved_stmt = saved_stmt;
    snprintf(fr->dest, sizeof fr->dest, "%s", out);
    uint32_t l = ty(em, sig)->a;
    uint32_t a = at(em, n)->b;
    uint32_t k = 0;
    uint32_t blocks = 0;
    uint32_t copies = 0;
    for (uint32_t p = fn->a; p != 0 && a != 0;
         p = at(em, p)->next, a = at(em, a)->next, k++, l = ty(em, l)->b)
    {
        uint32_t t = type_subst(ck, ty(em, l)->a, gn->bindings);
        if (ty(em, t)->kind == TY_FN) {
            struct ebind* b = bind_block(em, at(em, p)->tok, t, gn->blocks[blocks++]);
            b->lexical = em->frame_count - 2;
            b->bdef = saved_def;
            b->bstmt = saved_stmt;
        } else if (varsize(em, t)) {
            copies++;
        } else {
            bind_local(em, at(em, p)->tok, NULL, t, args[k]);
        }
    }
    ck->def = d;
    fr->def = d;
    eopen(em);
    for (uint32_t b = mark; b < em->bind_count; b++) {
        flag_declare(em, b);
    }
    if (copies != 0) {
        /* the variable-size parameters, each onto its own stack */
        l = ty(em, sig)->a;
        a = at(em, n)->b;
        k = 0;
        for (uint32_t p = fn->a; p != 0 && a != 0;
             p = at(em, p)->next, a = at(em, a)->next, k++, l = ty(em, l)->b)
        {
            uint32_t t = type_subst(ck, ty(em, l)->a, gn->bindings);
            if (ty(em, t)->kind != TY_FN && varsize(em, t)) {
                param_copy(em, at(em, p)->tok, NULL, t, p, args[k]);
            }
        }
    }
    emit_body(em, g, out[0] != 0 ? out : NULL);
    handle_drops(em, mark); /* the parameters still held */
    eclose(em);
    if (fr->label_used) {
        eline(em, "L%u:;", fr->label);
    }
    frame_pop(em);
    scope_release(em, mark);
    ck->def = saved_def;
    ck->stmt = saved_stmt;
}

/* A call of a function of the program: a C call of its instance, or the
 * instance inlined when it takes blocks. */
static void xcall_fn(struct emitter* em, uint32_t n, uint32_t d, char* out) {
    struct checker*    ck = em->ck;
    const struct node* fn = at(em, ck->defs[d].node);
    uint32_t           g = ck->ninst[n];
    int                len = tok_len(ck, ck->defs[d].tok);
    const char*        name = tok_text(ck, ck->defs[d].tok);
    char               cname[CX_MAX];
    char               args[FN_PARAMS_MAX][CX_MAX];
    char               call[FN_PARAMS_MAX * CX_MAX + CX_MAX];
    out[0] = 0;
    if (fn->flags & NF_RAW) {
        refuse(em, E_RAW, "Raw", "raw fn %.*s (A9)", len, name);
        return;
    }
    if (g == 0) {
        return; /* reported by the checker */
    }
    if (ck->gnodes[g].nblocks != 0 || em->co->suspends[g]) {
        xinline(em, n, g, out);
        return;
    }
    uint32_t na = args_emit(
        em, at(em, n)->b, ty(em, ck->defs[d].type)->a, ck->gnodes[g].bindings, args);
    snprintf(call, sizeof call, "%s(", inst_need(em, g, cname));
    for (uint32_t k = 0; k < na; k++) {
        strcat(call, k == 0 ? "" : ", ");
        strcat(call, args[k]);
    }
    strcat(call, ")");
    uint32_t r = ntype(em, n);
    if (is_unit(r)) {
        eline(em, "%s;", call);
        return;
    }
    temp_init(em, r, call, out);
}

/* A call through a fn-typed parameter: the block bound to it, inlined
 * here in a frame whose names resolve where the block is written. */
void xblock_call(struct emitter* em, uint32_t b, uint32_t args_node, char* out) {
    struct checker*    ck = em->ck;
    struct ebind       eb = em->binds[b]; /* a copy: the stack may grow */
    uint32_t           block = ck->gnodes[eb.node].def;
    const struct node* blk = at(em, block);
    uint32_t           params = ty(em, eb.type)->a;
    uint32_t           result = type_results(ck, ty(em, eb.type)->b);
    uint32_t           saved_def = ck->def;
    uint32_t           saved_stmt = ck->stmt;
    char               args[FN_PARAMS_MAX][CX_MAX];
    args_emit(em, args_node, params, NULL, args);
    out[0] = 0;
    if (!is_unit(result)) {
        temp_new(em, result, out);
    }
    uint32_t             mark = scope_mark(em);
    const struct eframe* parent = frame_top(em);
    uint8_t              dyn = parent->dyn;
    uint32_t             rel = parent->rel_base + em->st->ginfo[parent->gnode].need;
    struct eframe*       fr = frame_push(em, EF_BLOCK, eb.lexical);
    fr->result = result;
    fr->label = label_new(em);
    fr->saved_def = saved_def;
    fr->saved_stmt = saved_stmt;
    fr->def = eb.bdef;
    fr->gnode = eb.node; /* its stacks (lang/stacks.c) */
    fr->dyn = dyn;       /* above the calling frame's need */
    fr->rel_base = rel;
    snprintf(fr->dest, sizeof fr->dest, "%s", out);
    ck->def = eb.bdef;
    ck->stmt = eb.bstmt;
    uint32_t l = params;
    eopen(em);
    if (blk->a == 0 && l != 0) {
        if (varsize(em, ty(em, l)->a)) {
            param_copy(em, 0, "it", ty(em, l)->a, block, args[0]);
        } else {
            bind_local(em, 0, "it", ty(em, l)->a, args[0]);
            flag_declare(em, em->bind_count - 1);
        }
    } else {
        uint32_t k = 0;
        for (uint32_t p = blk->a; p != 0 && l != 0; p = at(em, p)->next, l = ty(em, l)->b, k++) {
            if (varsize(em, ty(em, l)->a)) {
                param_copy(em, at(em, p)->tok, NULL, ty(em, l)->a, p, args[k]);
            } else {
                bind_local(em, at(em, p)->tok, NULL, ty(em, l)->a, args[k]);
                flag_declare(em, em->bind_count - 1);
            }
        }
    }
    emit_stmts(em, block, out[0] != 0 ? out : NULL, result, 0);
    handle_drops(em, mark); /* the parameters still held */
    eclose(em);
    if (fr->label_used) {
        eline(em, "L%u:;", fr->label);
    }
    frame_pop(em);
    scope_release(em, mark);
    ck->def = saved_def;
    ck->stmt = saved_stmt;
}

/* ---- the sys surface ---------------------------------------------------- */

/* The ops of cell/sys.h behind the builtins of lang/sys.c, by name. */
static const char* sys_op_name(const char* name) {
    if (strcmp(name, "nop") == 0) {
        return "SYS_OP_NOP";
    }
    if (strcmp(name, "write") == 0 || strcmp(name, "print") == 0) {
        return "SYS_OP_WRITE"; /* print: of literals alone, one write of their literal (xprint) */
    }
    if (strcmp(name, "exit") == 0) {
        return "SYS_OP_EXIT";
    }
    if (strcmp(name, "monotime") == 0) {
        return "SYS_OP_CLOCK";
    }
    if (strcmp(name, "walltime") == 0) {
        return "SYS_OP_TIME";
    }
    if (strcmp(name, "memcreate") == 0) {
        return "SYS_OP_MEM_CREATE";
    }
    if (strcmp(name, "memsize") == 0) {
        return "SYS_OP_MEM_MAP"; /* b = 0 queries the object's size without mapping it */
    }
    if (strcmp(name, "drop") == 0) {
        return "SYS_OP_CAP_DROP";
    }
    return NULL;
}

/* The slot's a and b for an op: a view's data and length, a code, a size,
 * a handle; for a print, the one literal its arguments join into. */
static void sys_slot_args(
    struct emitter* em, const char* name, uint32_t args_node, char* a, char* b) {
    char     v[CX_MAX];
    uint32_t arg = args_node;
    uint32_t from;
    strcpy(a, "0");
    strcpy(b, "0");
    if (arg == 0) {
        return;
    }
    if (strcmp(name, "print") == 0) {
        char data[CX_MAX];
        char len[CX_MAX];
        xstr_cat(em, arg, count_list(em->ck, arg), data, len);
        snprintf(a, CX_MAX, "(uint64_t)(uintptr_t)%s", data);
        snprintf(b, CX_MAX, "(uint64_t)%s", len);
        return;
    } else {
        xemit(em, arg, v);
        from = ntype(em, arg);
    }
    if (strcmp(name, "write") == 0 || strcmp(name, "print") == 0) {
        uint32_t view = type_new(em->ck, TY_VIEW, TY_BYTE, 0);
        coerce(em, v, from, view, v);
        snprintf(a, CX_MAX, "(uint64_t)(uintptr_t)%s.data", v);
        snprintf(b, CX_MAX, "(uint64_t)%s.len", v);
        return;
    }
    snprintf(a, CX_MAX, "(uint64_t)%s", v); /* a code, a size, a handle */
}

/* One synchronous sys call: a slot and a doorbell through hcall, its
 * result checked where the op has an error path and the program cannot
 * see it (Decision: a failed WRITE or CAP_DROP ends the cell at the site,
 * since the language gives them no error result). MEM_CREATE's refusal is
 * the program's to meet: memcreate is None for any negative result, the
 * handle else. */
static void xsys(struct emitter* em, const char* name, uint32_t n, char* out) {
    const char* op = sys_op_name(name);
    char        a[CX_MAX];
    char        b[CX_MAX];
    char        init[CX_MAX * 2 + 64];
    out[0] = 0;
    if (strcmp(name, "write") == 0) {
        uint32_t view = type_new(em->ck, TY_VIEW, TY_BYTE, 0);
        char     v[CX_MAX];
        xas(em, at(em, n)->b, view, v);
        eline(em, "g_write(%s.data, %s.len);", v, v);
        return;
    }
    sys_slot_args(em, name, at(em, n)->b, a, b);
    snprintf(init, sizeof init, "hcall(%s, %s, %s, 0, 0, 0, 0)", op, a, b);
    if (strcmp(name, "drop") == 0) { /* a negative handle is a refused one's place: none */
        char h[CX_MAX];
        temp_init(em, TY_INT, a, h);
        snprintf(
            init, sizeof init, "%s > 0 ? hcall(%s, (uint64_t)%s, 0, 0, 0, 0, 0) : 0", h, op, h);
    }
    if (strcmp(name, "exit") == 0) {
        eline(em, "(void)%s;", init);
        eline(em, "for (;;) {");
        em->indent++;
        eline(em, "__asm__ volatile(\"wfi\");");
        eclose(em);
        return;
    }
    char r[CX_MAX];
    temp_init(em, TY_INT, init, r);
    if (strcmp(name, "memcreate") == 0) {
        temp_new(em, ntype(em, n), out);
        eline(em, "%s.tag = (uint8_t)(%s > 0);", out, r);
        eline(em, "%s.v = %s.tag ? %s : 0;", out, out, r);
        return;
    }
    if (strcmp(name, "drop") == 0) {
        eline(em, "if (%s != 0) {", r);
        em->indent++;
        emit_fail(em, "drop failed");
        eclose(em);
        return;
    }
    strcpy(out, r); /* nop, monotime: the slot's result */
}

/* A raw Mailbox may own standing deliveries in the cell as well as its
 * capability in Bedrock, so its drop cannot be pushed as a bare syscall. */
static int direct_cap_drop(struct emitter* em, uint32_t arg) {
    const struct type* t = ty(em, ntype(em, arg));
    if (em->co->loans && type_lendable(t))
        return 0; /* the drop can abandon a loan */
    return t->kind == TY_CAP && (!em->co->conc || (t->a != CAP_MAILBOX && t->a != CAP_ANY));
}

uint32_t sys_stmt(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    if (e->kind != N_CALL || at(em, e->a)->kind != N_NAME) {
        return 0;
    }
    uint32_t tok = at(em, e->a)->tok;
    if (em->ck->u->toks[tok].kind != T_LOWER || bind_find(em, tok) != 0
        || names_lookup(em->ck, tok) != 0)
    {
        return 0;
    }
    uint32_t s = sys_lookup(tok_text(em->ck, tok), (uint32_t)tok_len(em->ck, tok));
    if (s == 0 || sys_op_name(sys_at(s)->name) == NULL || strcmp(sys_at(s)->name, "exit") == 0) {
        return 0;
    }
    /* drop is CAP_DROP for a capability only; a wchan, rchan, task or a value
     * holding handles drops in the cell's own runtime (lang/cco.c) */
    if (strcmp(sys_at(s)->name, "drop") == 0 && (e->b == 0 || !direct_cap_drop(em, e->b))) {
        return 0;
    }
    /* a pushed write's bytes must be in RAM until the flush: a literal is,
     * and a string constant is its literal (lang/const.c); a value on a
     * data stack is not (g_write bounces it), nor is print's buffer, which
     * the next print refills, so a print is a write only of literals alone */
    if (strcmp(sys_at(s)->name, "write") == 0 && (e->b == 0 || !str_literal_tok(em->ck, e->b))) {
        return 0;
    }
    if (strcmp(sys_at(s)->name, "print") == 0 && !print_is_literal(em->ck, e->b)) {
        return 0;
    }
    return s;
}

void push_emit(struct emitter* em, uint32_t n) {
    const char* name = sys_at(sys_stmt(em, n))->name;
    char        a[CX_MAX];
    char        b[CX_MAX];
    sys_slot_args(em, name, at(em, n)->b, a, b);
    if (strcmp(sys_op_name(name), "SYS_OP_WRITE") == 0) {
        eline(em, "g_write_push((const void*)(uintptr_t)(%s), (int64_t)(%s));", a, b);
    } else {
        eline(em, "hcall_push(%s, %s, %s, 0, 0, 0, 0);", sys_op_name(name), a, b);
    }
    if (strcmp(name, "drop") == 0) {
        consume(em, at(em, n)->b); /* the binding is dead: its exit drops nothing */
    }
}

/* Whether a loop's body is only sys calls that may be pushed across its
 * iterations: no view argument, whose memory a later iteration could
 * change before the doorbell. */
static int loop_is_run(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    if (e->kind != N_LOOP && e->kind != N_WHILE && e->kind != N_FOR) {
        return 0;
    }
    uint32_t body = e->kind == N_LOOP ? e->a : e->b;
    if (at(em, body)->b == 0) {
        return 0;
    }
    for (uint32_t s = at(em, body)->b; s != 0; s = at(em, s)->next) {
        uint32_t k = sys_stmt(em, s);
        if (k == 0 || strcmp(sys_op_name(sys_at(k)->name), "SYS_OP_WRITE") == 0) {
            return 0; /* a write, or a print of literals: a view argument */
        }
    }
    return 1;
}

/* Consecutive sys calls whose results the program does not read are pushed
 * and flushed with one doorbell (lang.md 2, "The ABI, generated").
 * Decision: a run is two or more such statements in a row in one block,
 * or one loop whose body is only such calls without a view argument, with
 * the flush after the loop; a single call is a plain hcall with its
 * result checked. So "for i in 0..n { nop (); }" is one doorbell per
 * loop and "assert nop () == 0" one per call. */
uint32_t run_emit(struct emitter* em, uint32_t s) {
    uint32_t k = 0;
    for (uint32_t n = s; n != 0 && sys_stmt(em, n) != 0; n = at(em, n)->next) {
        k++;
    }
    if (k >= 2) {
        uint32_t n = s;
        for (uint32_t i = 0; i < k; i++, n = at(em, n)->next) {
            push_emit(em, n);
        }
        eline(em, "hcall_flush();");
        return k;
    }
    if (!loop_is_run(em, s)) {
        return 0;
    }
    emit_loop(em, s, 1);
    eline(em, "hcall_flush();");
    return 1;
}

/* ---- print --------------------------------------------------------------- */

/* A function of the prelude, the root namespace, by its name. */
uint32_t def_named(struct emitter* em, const char* name) {
    struct checker* ck = em->ck;
    uint32_t        d = names_find(ck, NS_ROOT, name, (uint32_t)strlen(name));
    return d != 0 && ck->defs[d].kind == D_FN ? d : 0;
}

/* A call of the prelude's function fn with the argument arg, "" for none. */
static void prelude_call(struct emitter* em, const char* fn, const char* arg) {
    char     name[CX_MAX];
    uint32_t d = def_named(em, fn);
    if (d == 0) {
        check_unresolved(em->ck, false, "%s, which print expands to", fn);
        return;
    }
    eline(em, "%s(%s);", inst_need(em, inst_of_def(em, d), name), arg);
}

/* print a b c (lang.md 2 and 4): the arguments evaluated in order, each
 * into a temporary as a call's are (args_emit), so that a suspension or a
 * call inside a later one happens before anything is formatted and changes
 * nothing an earlier one named; then each formatted into the prelude's
 * buffer and one write of the text (the prelude's printflush), with
 * no suspension point between, so the output is one piece. A print of
 * literals alone is one write of their one literal, joined here
 * (Decision: a static literal is the one form a pushed WRITE may name, so
 * such a print joins a run as a write of a literal does, sys_stmt; the
 * buffer, which the next print refills, could not be pushed). */
static void xprint(struct emitter* em, uint32_t n) {
    uint32_t    args = at(em, n)->b;
    uint32_t    view = type_new(em->ck, TY_SLICE, TY_BYTE, 0); /* printbytes takes a str */
    const char* fns[PRINT_ARGS_MAX];
    char        vals[PRINT_ARGS_MAX][CX_MAX];
    char        v[CX_MAX];
    uint32_t    k = 0;
    if (print_is_literal(em->ck, args)) {
        char data[CX_MAX];
        char len[CX_MAX];
        xstr_cat(em, args, count_list(em->ck, args), data, len);
        eline(em, "g_write(%s, %s);", data, len);
        return;
    }
    for (uint32_t a = args; a != 0 && k < PRINT_ARGS_MAX; a = at(em, a)->next, k++) {
        uint32_t t = ntype(em, a);
        uint32_t through = type_through(em->ck, t);
        fns[k] = print_fn(type_scalar(em->ck, through));
        xas(em, a, fns[k] == NULL ? view : 0, v);
        if (fns[k] == NULL) {
            temp_init(em, view, v, vals[k]);
            continue;
        }
        if (ty(em, t)->kind == TY_REF) {
            snprintf(vals[k], CX_MAX, "(*%s)", v);
            strcpy(v, vals[k]);
            mapped_read(em, through, v);
        }
        temp_init(em, through, v, vals[k]);
    }
    for (uint32_t i = 0; i < k; i++) {
        prelude_call(em, fns[i] != NULL ? fns[i] : "printbytes", vals[i]);
    }
    prelude_call(em, "printflush", "");
}

/* ---- conversions ----------------------------------------------------------- */

/* The range of an integer type, as C literals and as values, for the check
 * a conversion makes (lang.md 2: "u32 e" is e as a u32, or the cell ends). */
struct irange {
    uint32_t    t;
    const char* lo;
    const char* hi;
    int64_t     lo_v;
    uint64_t    hi_v;
};

static const struct irange iranges[] = {
    { TY_INT, "(-9223372036854775807LL - 1)", "9223372036854775807", INT64_MIN, INT64_MAX },
    { TY_I8, "-128", "127", -128, 127 },
    { TY_I16, "-32768", "32767", -32768, 32767 },
    { TY_I32, "(-2147483647 - 1)", "2147483647", INT32_MIN, INT32_MAX },
    { TY_BYTE, "0", "255", 0, 255 },
    { TY_U16, "0", "65535", 0, 65535 },
    { TY_U32, "0", "4294967295", 0, UINT32_MAX },
    { TY_U64, "0", "18446744073709551615", 0, UINT64_MAX },
};

static const struct irange* irange_of(uint32_t t) {
    for (uint32_t i = 0; i < sizeof iranges / sizeof iranges[0]; i++) {
        if (iranges[i].t == t) {
            return &iranges[i];
        }
    }
    return NULL;
}

/* A C float-to-integer cast truncates toward zero. Its result must fit
 * before casting. For signed int, neither float type represents a value
 * between -2^63 - 1 and -2^63. All other lower cutoffs are exact doubles. */
static void float_range_test(const struct irange* t, const char* v, char* test, size_t size) {
    char lower[48];
    if (t->lo_v == INT64_MIN)
        strcpy(lower, ">= -0x1p63");
    else
        snprintf(lower, sizeof lower, "> %lld.0", (long long)(t->lo_v - 1));
    unsigned bits = 64u - (unsigned)__builtin_clzll(t->hi_v);
    snprintf(test, size, "%s %s && %s < 0x1p%u", v, lower, v, bits);
}

/* Integer destinations check the range before casting. */
static void xconv(struct emitter* em, uint32_t n, char* out) {
    uint32_t a = at(em, n)->b;
    uint32_t to = ntype(em, n);
    char     v[CX_MAX];
    char     cb[CX_MAX];
    char     init[CX_MAX + 64];
    char     test[CX_MAX * 2 + 96];
    strcpy(out, "0");
    if (a == 0 || to == TY_ERR) {
        return;
    }
    uint32_t from = ntype(em, a);
    xoperand(em, a, type_is_float(type_scalar(em->ck, from)) && type_is_integer(to), v);
    ctype(em, to, cb);
    if (to == type_enum_tag(em->ck, from)) {
        snprintf(out, CX_MAX, "%s%stag", v, varsize(em, from) ? "->" : ".");
        return;
    }
    if (from == to) {
        strcpy(out, v);
        return;
    }
    from = type_scalar(em->ck, from);
    const struct irange* f = irange_of(from);
    const struct irange* t = irange_of(to);
    test[0] = 0;
    if (t && type_is_float(from)) {
        float_range_test(t, v, test, sizeof test);
    } else if (f && t && f->lo_v < 0) {
        /* a signed source: below the target's floor, or above its ceiling */
        if (t->lo_v > f->lo_v) {
            snprintf(test, sizeof test, "(int64_t)%s >= %s", v, t->lo);
        }
        if (t->hi_v < (uint64_t)f->hi_v) {
            char more[CX_MAX + 64];
            snprintf(
                more,
                sizeof more,
                "%s(int64_t)%s <= %s",
                test[0] != 0 ? " && " : "",
                v,
                t->hi_v <= (uint64_t)INT64_MAX ? t->hi : "9223372036854775807");
            strncat(test, more, sizeof test - strlen(test) - 1);
        }
    } else if (f && t && t->hi_v < f->hi_v) {
        snprintf(test, sizeof test, "(uint64_t)%s <= %s", v, t->hi);
    }
    if (test[0] != 0) {
        uint32_t tok = at(em, at(em, n)->a)->tok;
        snprintf(
            init, sizeof init, "%.*s out of range", tok_len(em->ck, tok), tok_text(em->ck, tok));
        eline(em, "if (!(%s)) {", test);
        em->indent++;
        emit_fail(em, init);
        eclose(em);
    }
    snprintf(init, sizeof init, "(%s)%s", cb, v);
    temp_init(em, to, init, out);
}

/* ---- builtins ------------------------------------------------------------- */

/* The check of the complete graph folded this target, including cycles. */
static void xprog(struct emitter* em, uint32_t n, char* out) {
    uint32_t d = names_lookup(em->ck, at(em, at(em, n)->b)->tok);
    temp_new(em, ntype(em, n), out);
    char bytes[32 * 5 + 1];
    hash_literal(em->ck->program_hash[d], bytes);
    eline(em, "memcpy(&%s, (const uint8_t[32]){%s}, 32);", out, bytes);
}

static bool record_layout(
    struct emitter* em, const char* name, const uint32_t* types, unsigned count) {
    uint32_t d = names_full(em->ck, name);
    if (!d || ty(em, type_of_def(em->ck, d))->kind != TY_REC)
        return false;
    uint32_t f = at(em, at(em, em->ck->defs[d].node)->a)->a;
    for (unsigned i = 0; i < count; i++) {
        if (!f || field_type(em->ck, f) != types[i])
            return false;
        f = at(em, f)->next;
    }
    return !f;
}

/* The legacy KVR peer sends untagged attachments. Keep its layout checks
 * and event decoder, with the reader supplied like any other parameter. */
static void replica_messages(struct emitter* em) {
    uint32_t def = names_full(em->ck, "std.replica.Control");
    uint32_t control = def ? type_of_def(em->ck, def) : TY_ERR;
    uint32_t mailbox = type_new(em->ck, TY_OPT, type_new(em->ck, TY_CAP, CAP_MAILBOX, 0), 0);
    uint32_t reader = type_new(em->ck, TY_OPT, type_new(em->ck, TY_RCHAN, control, 0), 0);
    uint32_t header[] = {
        TY_U32,
        TY_U32,
        type_new(em->ck, TY_FIX, TY_BYTE, 248),
        type_new(em->ck, TY_OPT, type_new(em->ck, TY_CAP, CAP_INSTANCE, 0), 0),
        type_new(em->ck, TY_FIX, TY_BYTE, 48),
        type_new(em->ck, TY_OPT, type_new(em->ck, TY_CAP, CAP_SPACE, 0), 0),
        mailbox,
        reader,
        reader
    };
    uint32_t message[] = {
        TY_U32,
        TY_U32,
        type_new(em->ck, TY_FIX, TY_BYTE, 48),
        type_new(em->ck, TY_OPT, type_new(em->ck, TY_CAP, CAP_SPACE, 0), 0),
        mailbox
    };
    if (!record_layout(em, "std.replica.Boot", header, sizeof header / sizeof header[0])
        || !record_layout(em, "std.replica.Control", message, sizeof message / sizeof message[0]))
    {
        refuse(em, E_SCHEMA, "Schema", "expected the std.replica.Boot and Control layouts");
        return;
    }
    em->control_tag = msg_tag(em, control);
}

static void xbuiltin(struct emitter* em, uint32_t s, uint32_t n, char* out) {
    const struct builtin* bi = sys_at(s);
    uint32_t              args = at(em, n)->b;
    char                  v[CX_MAX];
    out[0] = 0;
    switch (bi->special) {
        case SB_PRINT:      xprint(em, n); return;
        case SB_PUSH:       xpush(em, n, out); return;
        case SB_TRIM:       xtrim(em, n); return;
        case SB_ERASEBYTES: xerasebytes(em, n); return;
        case SB_NEWOBJ:
        case SB_OPENOBJ:
        case SB_MOVEOBJ:
        case SB_OBJREF:     xchild(em, n, bi->special, out); return;
        case SB_COMMIT:     xcommit(em, n); return;
        case SB_SPLIT:      {
            uint32_t t = ntype(em, n);
            uint32_t elem = ty(em, ty(em, ty(em, t)->a)->a)->a;
            if (!msg_bedrock_ok(em, elem, v, 1))
                return;
            uint32_t port = args;
            while (at(em, port)->next)
                port = at(em, port)->next;
            xemit(em, port, v);
            temp_new(em, t, out);
            eline(em, "%s.r0 = %s.r1 = g_split(%s, %u);", out, out, v, msg_tag(em, elem));
            consume(em, port);
            return;
        }
        case SB_CHANNEL: xchannel(em, n, out); return;
        case SB_LEND:
            em->lending = true;
            xemit(em, args, v);
            temp_new(em, ntype(em, n), out);
            eline(em, "%s = g_offer(%s);", out, v);
            return;
        case SB_CLONE: xclone(em, n, out); return;
        case SB_DROP:
            if (direct_cap_drop(em, args)) {
                xsys(em, "drop", n, out); /* CAP_DROP in Bedrock */
                consume(em, args);
            } else {
                xdrop(em, n);
            }
            return;
        case SB_FRAMES:
        case SB_INPUTS:      xevents(em, n, out); return;
        case SB_DECODE:      xdecode(em, n, out, NULL); return;
        case SB_DISPLAYINFO: xdisplayinfo(em, n, out); return;
        case SB_LOAD:        xload(em, n, out); return;
        case SB_CONV:        xconv(em, n, out); return;
        case SB_EMPTY:       xempty(em, n, out); return;
        case SB_BEDROCK:     return; /* consumed when the system is staged */
        case SB_BINARY:
        case SB_PROG:        xprog(em, n, out); return;
        default:             break;
    }
    if (sys_op_name(bi->name) != NULL) {
        xsys(em, bi->name, n, out);
        return;
    }
    if (strcmp(bi->name, "cpuTicks") == 0 || strcmp(bi->name, "cpuHz") == 0) {
        temp_init(
            em,
            TY_INT,
            strcmp(bi->name, "cpuTicks") == 0
                ? "(int64_t)cell_ticks()"
                : "(int64_t)cell_ticks_per_second()",
            out);
        return;
    }
    if (!strcmp(bi->name, "std.atomic.fence")) {
        eline(em, "__atomic_thread_fence(__ATOMIC_SEQ_CST);");
        return;
    }
    if (!strcmp(bi->name, "yield")) {
        eline(em, "g_yield();");
        suspend_point(em);
        return;
    }
    if (strcmp(bi->name, "recordmount") == 0) {
        xoperand(em, args, 0, v);
        temp_new(em, TY_INT, out);
        eline(em, "%s = cell_record_mount(%s);", out, v);
        consume(em, args);
        return;
    }
    if (strcmp(bi->name, "recordmap") == 0) {
        /* The length or the error, then the bytes: the capability is the
         * runtime's from here on, mapped or dropped (cell/record.c). */
        char size[CX_MAX];
        char bytes[CX_MAX];
        char length[CX_MAX];
        char call[CX_MAX * 3 + 32];
        xoperand(em, args, may_run(em, at(em, args)->next), v);
        xemit(em, at(em, args)->next, size);
        temp_c(em, "const uint8_t*", "(void*)0", bytes);
        snprintf(call, sizeof call, "cell_record_map(%s, %s, &%s)", v, size, bytes);
        temp_c(em, "int64_t", call, length);
        temp_new(em, ntype(em, n), out);
        eline(em, "%s.r0 = %s < 0 ? %s : 0;", out, length, length);
        eline(em, "%s.r1 = g_slice_lend(%s, %s < 0 ? 0 : %s);", out, bytes, length, length);
        consume(em, args);
        return;
    }
    if (!strcmp(bi->name, "std.binary_cache.assets")) {
        char a[FN_PARAMS_MAX][CX_MAX];
        args_emit(em, args, ty(em, em->ck->sys_sig[s - 1])->a, NULL, a);
        temp_new(em, TY_INT, out);
        eline(
            em,
            "%s = cell_cached_assets(*%s, %s, %s->tag ? %s->v : 0, %s);",
            out,
            a[0],
            a[1],
            a[2],
            a[2],
            a[3]);
        return;
    }
    if (!strcmp(bi->name, "std.instance.publish")) {
        char a[FN_PARAMS_MAX][CX_MAX];
        args_emit(em, args, ty(em, em->ck->sys_sig[s - 1])->a, NULL, a);
        temp_new(em, TY_INT, out);
        eline(
            em,
            "%s = g_instance_publish(*%s, *%s, %s, %s.a, %s.a, %s.a, %s->tag ? %s->v : 0);",
            out,
            a[0],
            a[1],
            a[2],
            a[3],
            a[4],
            a[5],
            a[6],
            a[6]);
        return;
    }
    if (!strcmp(bi->name, "std.binary_cache.read")) {
        xemit(em, args, v);
        temp_new(em, ntype(em, n), out);
        eline(em, "%s.r1.v = cell_cached_program(%s.a, &%s.r0);", out, v, out);
        eline(em, "%s.r1.tag = %s.r1.v > 0;", out, out);
        eline(em, "if (!%s.r1.tag) { %s.r0 = %s.r1.v; %s.r1.v = 0; }", out, out, out, out);
        return;
    }
    if (!strcmp(bi->name, "std.space.read") || !strcmp(bi->name, "std.space.write")) {
        char values[FN_PARAMS_MAX][CX_MAX];
        args_emit(em, args, ty(em, em->ck->sys_sig[s - 1])->a, NULL, values);
        temp_new(em, TY_INT, out);
        eline(
            em,
            !strcmp(bi->name, "std.space.read")
                ? "%s = cell_space_read(*%s, %s, %s.data, %s.len);"
                : "%s = cell_space_write(*%s, %s, g_slice_data(&%s), g_slice_len(&%s));",
            out,
            values[0],
            values[1],
            values[2],
            values[2]);
        return;
    }
    if (!strcmp(bi->name, "std.kvts.cancel")) {
        eline(em, "cell_kvts_cancel();");
        return;
    }
    if (!strcmp(bi->name, "std.replica.unwatch")) {
        eline(em, "cell_replica_unwatch();");
        return;
    }
    if (!strcmp(bi->name, "std.instance.identity")) {
        temp_new(em, ntype(em, n), out);
        eline(em, "memcpy(&%s, g_boot->identity, 16);", out);
        return;
    }
    if (!strcmp(bi->name, "std.replica.changes")) {
        em->changes_tag = msg_tag(em, TY_BOOL);
        temp_init(em, ntype(em, n), "g_changes_chan", out);
        return;
    }
    if (strncmp(bi->name, "std.kvts.", 9) == 0) {
        char values[FN_PARAMS_MAX][CX_MAX];
        args_emit(em, args, ty(em, em->ck->sys_sig[s - 1])->a, NULL, values);
        temp_new(em, ntype(em, n), out);
        const char* op = bi->name + 9;
        const char* a = values[0];
        if (!strcmp(op, "begin"))
            eline(em, "%s = cell_kvts_begin(%s);", out, a);
        else if (!strcmp(op, "selected"))
            eline(
                em,
                "%s = cell_kvts_selected(*%s, g_slice_data(&%s), g_slice_len(&%s), %s);",
                out,
                a,
                values[1],
                values[1],
                values[2]);
        else if (!strcmp(op, "snapshot"))
            eline(
                em,
                "%s = cell_kvts_snapshot(g_slice_data(&%s), g_slice_len(&%s), %s);",
                out,
                a,
                a,
                values[1]);
        else if (!strcmp(op, "next"))
            eline(em, "%s.r0 = cell_kvts_next(%s.data, %s.len, &%s.r1);", out, a, a, out);
        else
            eline(em, "%s = cell_kvts_%s(g_slice_data(&%s), g_slice_len(&%s));", out, op, a, a);
        return;
    }
    if (strncmp(bi->name, "std.replica.", 12) == 0) {
        char values[FN_PARAMS_MAX][CX_MAX];
        args_emit(em, args, ty(em, em->ck->sys_sig[s - 1])->a, NULL, values);
        temp_new(em, ntype(em, n), out);
        const char* op = bi->name + 12;
        const char* a = values[0];
        const char* b = values[1];
        if (!strcmp(op, "adapt")) {
            replica_messages(em);
            eline(em, "%s = %s;", out, a);
            eline(em, "g_chan_at(%s)->replica = 1;", out);
        } else if (!strcmp(op, "identify")) {
            eline(em, "%s.tag = cell_replica_identify(%s, &%s.v);", out, a, out);
        } else if (!strcmp(op, "restrict")) {
            eline(
                em, "%s.v = cell_cap_clone(%s, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DUPLICATE);", out, a);
            eline(em, "g_bedrock_drop(%s);", a);
            eline(em, "%s.tag = %s.v > 0;", out, out);
            eline(em, "if (!%s.tag) %s.v = 0;", out, out);
        } else if (!strcmp(op, "selected"))
            eline(em, "%s = cell_replica_selected(*%s, %s.data, %s.len);", out, a, b, b);
        else if (!strcmp(op, "root"))
            eline(
                em,
                "%s.r0 = cell_replica_root(g_slice_data(&%s), g_slice_len(&%s), %s.data, %s.len, "
                "&%s.r1);",
                out,
                a,
                a,
                b,
                b,
                out);
        else if (!strcmp(op, "publish"))
            eline(
                em,
                "%s = cell_replica_publish(g_chan_at(*%s)->bedrock_w, %s, "
                "g_slice_data(&%s), g_slice_len(&%s));",
                out,
                a,
                b,
                values[2],
                values[2]);
        else if (!strcmp(op, "limits"))
            eline(em, "%s = cell_replica_limits(g_slice_data(&%s), g_slice_len(&%s));", out, a, a);
        else if (!strcmp(op, "flush"))
            eline(em, "%s = cell_replica_flush();", out);
        else if (!strcmp(op, "open"))
            eline(
                em,
                "%s = "
                "cell_replica_open(g_slice_data(&%s),g_slice_len(&%s),%s.data,%s."
                "len,%s);",
                out,
                a,
                a,
                b,
                b,
                values[2]);
        else if (!strcmp(op, "retire"))
            eline(em, "%s = cell_replica_retire(g_slice_data(&%s),g_slice_len(&%s));", out, a, a);
        else if (!strcmp(op, "usage"))
            eline(
                em,
                "%s.r0 = "
                "cell_replica_usage(g_slice_data(&%s),g_slice_len(&%s),&%s.r1);",
                out,
                a,
                a,
                out);
        else if (!strcmp(op, "read"))
            eline(
                em,
                "%s = "
                "cell_replica_read(g_slice_data(&%s),g_slice_len(&%s),%s.data,%s."
                "len);",
                out,
                a,
                a,
                b,
                b);
        else
            eline(
                em,
                "%s = "
                "cell_replica_write(g_slice_data(&%s),g_slice_len(&%s),g_slice_"
                "data(&%s),g_slice_len(&%s));",
                out,
                a,
                a,
                b,
                b);
        return;
    }
    if (strncmp(bi->name, "record", 6) == 0) {
        char     values[5][CX_MAX];
        uint32_t view = type_new(em->ck, TY_VIEW, TY_BYTE, 0);
        uint32_t sig = ty(em, em->ck->sys_sig[s - 1])->a;
        uint32_t i = 0;
        for (uint32_t p = args; p; p = at(em, p)->next, sig = ty(em, sig)->b, i++) {
            uint32_t t = ty(em, sig)->a;
            if (t != TY_INT)
                t = view;
            xas(em, p, t, v);
            temp_init(em, t, v, values[i]);
        }
        temp_new(em, ntype(em, n), out);
        const char* a = values[0];
        const char* b = values[1];
        const char* c = values[2];
        if (strcmp(bi->name, "recordgrant") == 0) {
            /* The size with the capability, the error with None. */
            eline(em, "%s.r0 = 0;", out);
            eline(em, "%s.r1.v = cell_record_grant(%s.data, %s.len, &%s.r0);", out, a, a, out);
            eline(em, "%s.r1.tag = %s.r1.v > 0;", out, out);
            eline(em, "if (!%s.r1.tag) { %s.r0 = %s.r1.v; %s.r1.v = 0; }", out, out, out, out);
        } else if (strcmp(bi->name, "recorddrop") == 0)
            eline(em, "%s = cell_record_drop(%s.data, %s.len);", out, a, a);
        else if (strcmp(bi->name, "recordretry") == 0)
            eline(em, "%s = cell_record_retry(%s);", out, a);
        else if (strcmp(bi->name, "recordstage") == 0)
            eline(em, "%s = cell_record_stage(%s);", out, a);
        else if (strcmp(bi->name, "recordedit") == 0)
            eline(em, "%s = cell_record_edit(%s, %s, %s.data, %s.len);", out, a, b, c, c);
        else if (strcmp(bi->name, "recordeditread") == 0)
            eline(em, "%s = cell_record_edit_read(%s, %s, %s.data, %s.len);", out, a, b, c, c);
        else if (strcmp(bi->name, "recordadopt") == 0)
            eline(em, "%s = cell_record_adopt(%s, %s);", out, a, b);
        else if (strcmp(bi->name, "recordwrite") == 0)
            eline(em, "%s = cell_record_write(%s, %s.data, %s.len);", out, a, b, b);
        else if (strcmp(bi->name, "recordread") == 0)
            eline(
                em,
                "%s = cell_record_read(%s.data, %s.len, %s, %s.data, %s.len);",
                out,
                a,
                a,
                b,
                c,
                c);
        else if (strcmp(bi->name, "recordhashstep") == 0)
            eline(
                em,
                "%s = cell_record_hash_step(%s, %s.data, %s.len, %s, %s, %s.data, %s.len);",
                out,
                a,
                b,
                b,
                c,
                values[3],
                values[4],
                values[4]);
        else if (strcmp(bi->name, "recordhash") == 0)
            eline(
                em,
                "%s.r0 = cell_record_hash(%s.data, %s.len, %s, %s, %s.r1.a);",
                out,
                a,
                a,
                b,
                c,
                out);
        else
            eline(
                em,
                "%s = cell_record_finish(%s.data, %s.len, %s);",
                out,
                a,
                a,
                !strcmp(bi->name, "recordpublish") ? "0" : "SYS_COMMIT_SYNC");
        return;
    }
    if (strcmp(bi->name, "map") == 0) {
        xmap(em, n, out);
        return;
    }
    if (strcmp(bi->name, "std.mailbox.post") == 0) {
        xsend(em, n, out, 1);
        return;
    }
    if (strncmp(bi->name, "std.mailbox.", 12) == 0) {
        char values[FN_PARAMS_MAX][CX_MAX];
        args_emit(em, args, ty(em, em->ck->sys_sig[s - 1])->a, NULL, values);
        temp_new(em, ntype(em, n), out);
        if (strcmp(bi->name, "std.mailbox.open") == 0
            || strcmp(bi->name, "std.mailbox.packets") == 0)
        {
            uint32_t bytes = type_new(em->ck, TY_ARR, TY_BYTE, 0);
            uint32_t tag = msg_tag(em, bytes);
            if (strcmp(bi->name, "std.mailbox.packets") == 0) {
                uint32_t def = names_full(em->ck, "std.mailbox.Packet");
                uint32_t t = def ? type_of_def(em->ck, def) : TY_ERR;
                uint32_t fields =
                    ty(em, t)->kind == TY_REC ? at(em, at(em, em->ck->defs[def].node)->a)->a : 0;
                uint32_t memory = type_new(em->ck, TY_CAP, CAP_MEMORY, 0);
                uint32_t expected[] = {
                    TY_INT,
                    type_new(em->ck, TY_OPT, memory, 0),
                    type_new(em->ck, TY_FIX, TY_BYTE, 4000)
                };
                const char* names[] = { "size", "gift", "bytes" };
                for (uint32_t i = 0; i < 3; i++) {
                    if (!fields || !tok_is(em->ck, at(em, fields)->tok, names[i])
                        || field_type(em->ck, fields) != expected[i])
                    {
                        refuse(
                            em,
                            E_SCHEMA,
                            "Schema",
                            "std.mailbox.Packet needs size int, gift opt cap Memory, bytes arr "
                            "4000 byte");
                        return;
                    }
                    fields = at(em, fields)->next;
                }
                if (fields) {
                    refuse(em, E_SCHEMA, "Schema", "unexpected fields in std.mailbox.Packet");
                    return;
                }
                em->packet_send_tag = tag;
                tag = em->packet_tag = msg_tag(em, t);
            }
            eline(em, "%s.r0 = %s.r1 = g_chan_import(%s, 1, %u);", out, out, values[0], tag);
            eline(em, "g_chan_at(%s.r0)->bedrock_w = %s;", out, values[0]);
            eline(em, "g_chan_at(%s.r0)->writers = g_chan_at(%s.r0)->duplex = 1;", out, out);
        } else if (strcmp(bi->name, "std.mailbox.duplicate") == 0) {
            eline(
                em, "%s.v = cell_cap_clone(*%s, SYS_RIGHT_SEND | SYS_RIGHT_RECV);", out, values[0]);
            eline(em, "%s.tag = %s.v > 0;", out, out);
            eline(em, "if (!%s.tag) %s.v = 0;", out, out);
        } else if (strcmp(bi->name, "std.mailbox.prefetch") == 0) {
            em->prefetch = true;
            eline(em, "%s = g_bedrock_prefetch(g_chan_at(*%s), %s);", out, values[0], values[1]);
        } else if (strcmp(bi->name, "std.mailbox.submit") == 0) {
            eline(
                em,
                "%s = g_mail_write(g_chan_at(*%s)->bedrock_w, g_slice_data(&%s), g_slice_len(&%s), "
                "0, "
                "0);",
                out,
                values[0],
                values[1],
                values[1]);
        } else if (strcmp(bi->name, "std.mailbox.share") == 0) {
            eline(
                em,
                "%s = cell_cap_clone(*%s, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);",
                out,
                values[2]);
            eline(
                em,
                "if (%s > 0) %s = g_mail_write(g_chan_at(*%s)->bedrock_w, "
                "g_slice_data(&%s), g_slice_len(&%s), %s, 0);",
                out,
                out,
                values[0],
                values[1],
                values[1],
                out);
        } else if (strcmp(bi->name, "std.mailbox.submit_many") == 0) {
            eline(
                em,
                "%s = g_mail_submit_many(g_chan_at(*%s), g_slice_data(&%s), g_slice_len(&%s), "
                "%s, %s.data, %s.len);",
                out,
                values[0],
                values[1],
                values[1],
                values[2],
                values[3],
                values[3]);
        } else if (strcmp(bi->name, "std.mailbox.padded") == 0) {
            uint32_t reader = type_through(em->ck, ntype(em, args));
            if (ty(em, ty(em, reader)->a)->kind == TY_REC) {
                em->padded = true;
                eline(
                    em,
                    "%s = g_bedrock_padded(g_chan_at(*%s), %s, %s);",
                    out,
                    values[0],
                    values[1],
                    values[2]);
            } else {
                eline(em, "%s = 0;", out);
            }
        } else if (strcmp(bi->name, "std.mailbox.valid") == 0) {
            eline(em, "g_chan_at(*%s)->strict = 1;", values[0]);
            eline(em, "%s = !g_chan_at(*%s)->malformed;", out, values[0]);
            eline(em, "g_chan_at(*%s)->malformed = 0;", values[0]);
        } else if (strcmp(bi->name, "std.mailbox.offer") == 0) {
            eline(
                em,
                "%s.r0 = g_mail_offer(*%s, g_slice_data(&%s), g_slice_len(&%s));",
                out,
                values[0],
                values[1],
                values[1]);
            eline(em, "%s.r1.tag = %s.r0 > 0;", out, out);
            eline(em, "%s.r1.v = %s.r1.tag ? %s.r0 : 0;", out, out, out);
            eline(em, "if (%s.r1.tag) %s.r0 = 0;", out, out);
        } else if (strcmp(bi->name, "std.mailbox.read") == 0) {
            eline(em, "%s.r1.v = 0;", out);
            eline(
                em,
                "%s.r0 = g_mail_read(*%s, %s.data, %s.len, &%s.r1.v);",
                out,
                values[0],
                values[1],
                values[1],
                out);
            eline(em, "%s.r1.tag = %s.r1.v > 0;", out, out);
        } else {
            eline(
                em,
                "%s = g_mail_write(*%s, g_slice_data(&%s), g_slice_len(&%s), %s.tag ? %s.v : 0, "
                "SYS_MSG_NOW) >= 0;",
                out,
                values[0],
                values[1],
                values[1],
                values[2],
                values[2]);
        }
        return;
    }
    if (strcmp(bi->name, "std.clipboard.device.open") == 0) {
        uint32_t bytes = type_new(em->ck, TY_ARR, TY_BYTE, 0);
        uint32_t tag = msg_tag(em, bytes);
        char     rx[CX_MAX], tx[CX_MAX], call[CX_MAX];
        xemit(em, args, v);
        temp_c(em, "uint64_t", "0", rx);
        /* The receive end comes back through the static bounce page: the
         * temporary may be in a coroutine's frame, which can lie past the
         * first GiB of RAM, where Bedrock takes no op's buffer (bedrock/cell.c,
         * cell_in_ram; lang/crt.c, g_frame_take). */
        snprintf(
            call,
            sizeof call,
            "hcall(SYS_OP_CLIPBOARD_OPEN, (uint64_t)*%s, (uint64_t)(uintptr_t)g_bounce, 0, 0, 0, "
            "0)",
            v);
        temp_init(em, TY_INT, call, tx);
        eline(em, "memcpy(&%s, g_bounce, sizeof %s);", rx, rx);
        temp_new(em, ntype(em, n), out);
        eline(em, "memset(&%s, 0, sizeof %s);", out, out);
        eline(em, "if (%s > 0) {", tx);
        em->indent++;
        eline(em, "%s.r0.tag = %s.r1.tag = 1;", out, out);
        eline(em, "%s.r0.v = g_chan_import((uint64_t)%s, 0, %u);", out, tx, tag);
        eline(em, "%s.r1.v = g_chan_import(%s, 1, %u);", out, rx, tag);
        eclose(em);
        return;
    }
    if (strcmp(bi->name, "std.instance.inspect") == 0) {
        char a[FN_PARAMS_MAX][CX_MAX];
        args_emit(em, args, ty(em, em->ck->sys_sig[s - 1])->a, NULL, a);
        temp_new(em, ntype(em, n), out);
        eline(
            em,
            "%s = hcall(SYS_OP_INSTANCE_INSPECT, *%s, (uintptr_t)%s.data, %s.len, %s, %s, %s);",
            out,
            a[0],
            a[4],
            a[4],
            a[1],
            a[2],
            a[3]);
        return;
    }
    if (!strcmp(bi->name, "std.instance.start") || !strcmp(bi->name, "std.instance.start0")
        || !strcmp(bi->name, "std.instance.spaces") || !strcmp(bi->name, "std.instance.stop"))
    {
        char     a[FN_PARAMS_MAX][CX_MAX];
        uint32_t bindings[FN_VARS_MAX] = { 0 };
        bool     empty = !strcmp(bi->name, "std.instance.start0");
        if (!strcmp(bi->name, "std.instance.start")) {
            bindings[0] = start_arg(em->ck, args);
            char elem[CX_MAX];
            if (!msg_bedrock_ok(em, bindings[0], elem, 1))
                return;
        }
        args_emit(em, args, ty(em, em->ck->sys_sig[s - 1])->a, bindings, a);
        temp_new(em, ntype(em, n), out);
        if (!strcmp(bi->name, "std.instance.stop")) {
            eline(
                em,
                "%s = %s ? hcall(SYS_OP_CELL_STOP, *%s, %s, %s, 0, 0, 0) : SYS_E_INVALID;",
                out,
                a[2],
                a[0],
                a[1],
                a[2]);
        } else if (!strcmp(bi->name, "std.instance.spaces")) {
            eline(em, "memset(&%s, 0, sizeof %s);", out, out);
            eline(
                em,
                "%s.r0 = cell_start_spaces(*%s, g_slice_data(&%s), g_slice_len(&%s), "
                "SYS_SPACE_OPEN_DEFAULT_STORE, &%s.r1.v, &%s.r2.v);",
                out,
                a[0],
                a[1],
                a[1],
                out,
                out);
            eline(em, "%s.r1.tag = %s.r2.tag = %s.r0 == 0;", out, out, out);
        } else {
            eline(em, "memset(&%s, 0, sizeof %s);", out, out);
            uint32_t arg = empty ? TY_UNIT : bindings[0];
            uint8_t  digest[32];
            if (hash_boot_type(em->hs, em->ck, type_plain(em->ck, arg), digest) != HASH_OK) {
                refuse(em, E_SCHEMA, "Schema", "the argument exceeds the hash graph limits");
                return;
            }
            char type[161], present[CX_MAX + 16] = "", ptr[CX_MAX + 8] = "0";
            char pack[CX_MAX * 2 + 48] = "0", tn[CX_MAX];
            hash_literal(digest, type);
            if (!empty) {
                snprintf(present, sizeof present, " && %s->tag", a[8]);
                snprintf(ptr, sizeof ptr, "&%s->v", a[8]);
                if (slice_message(em->st, arg))
                    snprintf(pack, sizeof pack, "g_pack_%s(g_bounce, %s)", tname(em, arg, tn), ptr);
            }
            eline(
                em,
                "%s.r0 = %s->tag && %s->tag%s ? "
                "g_instance_start((const uint8_t[32]){%s}, *%s, g_slice_data(&%s), "
                "g_slice_len(&%s), *%s, %s, "
                "%s->tag ? %s->v : 0, %s, %s->v, %s->v, %s, %u, %s, &%s.r1, &%s.r2.v) : "
                "SYS_E_INVALID;",
                out,
                a[6],
                a[7],
                present,
                type,
                a[0],
                a[1],
                a[1],
                a[2],
                a[3],
                a[4],
                a[4],
                a[5],
                a[6],
                a[7],
                ptr,
                empty ? 0 : argument_tag(em, arg),
                pack,
                out,
                out);
            eline(em, "if (%s.r0 >= 0) {", out);
            em->indent++;
            eline(em, "%s.r2.tag = 1;", out);
            for (int i = 6; i < (empty ? 8 : 9); i++)
                eline(em, "memset(%s, 0, sizeof *%s);", a[i], a[i]);
            eclose(em);
        }
        return;
    }
    if (strcmp(bi->name, "std.input.write") == 0) {
        char a[FN_PARAMS_MAX][CX_MAX];
        args_emit(em, args, ty(em, em->ck->sys_sig[s - 1])->a, NULL, a);
        temp_new(em, ntype(em, n), out);
        eline(
            em,
            "%s = g_slice_len(&%s) %% sizeof(struct sys_input) ? SYS_E_INVALID : "
            "hcall(SYS_OP_INPUT_WRITE, *%s, (uintptr_t)g_slice_data(&%s), "
            "g_slice_len(&%s) / sizeof(struct sys_input), 0, 0, 0);",
            out,
            a[1],
            a[0],
            a[1],
            a[1]);
        return;
    }
    if (strcmp(bi->name, "std.input.caret") == 0) {
        char     values[7][CX_MAX], caret[CX_MAX];
        uint32_t i = 0;
        for (uint32_t p = args; p; p = at(em, p)->next) {
            xoperand(em, p, may_run_list(em, at(em, p)->next), v);
            temp_init(em, ntype(em, p), v, values[i++]);
        }
        temp_c(em, "struct sys_input_caret", NULL, caret);
        eline(
            em,
            "%s = (struct sys_input_caret){ %s, %s, %s, %s, %s, %s };",
            caret,
            values[1],
            values[2],
            values[3],
            values[4],
            values[5],
            values[6]);
        temp_new(em, ntype(em, n), out);
        eline(
            em,
            "%s = hcall(SYS_OP_INPUT_CARET, %s, (uintptr_t)&%s, 0, 0, 0, 0) == 0;",
            out,
            values[0],
            caret);
        return;
    }
    if (strcmp(bi->name, "std.display.map") == 0) {
        xdisplaymap(em, n, out);
        return;
    }
    if (strcmp(bi->name, "std.display.present") == 0) {
        xdisplaypresent(em, n, out);
        return;
    }
    if (!strcmp(bi->name, "memread") || !strcmp(bi->name, "memwrite")) {
        xmemcopy(em, n, out, !strcmp(bi->name, "memread") ? "SYS_RIGHT_READ" : "SYS_RIGHT_WRITE");
        return;
    }
    if (strcmp(bi->name, "randombytes") == 0) {
        xrandombytes(em, n, out);
        return;
    }
    if (strcmp(bi->name, "sendraw") == 0) {
        xsendraw(em, n, out);
        return;
    }
    if (!strcmp(bi->name, "std.blit")) {
        char a[FN_PARAMS_MAX][CX_MAX];
        args_emit(em, args, ty(em, em->ck->sys_sig[s - 1])->a, NULL, a);
        eline(em, "if (%s.len != g_slice_len(&%s)) {", a[0], a[1]);
        em->indent++;
        emit_fail(em, "std.blit: different lengths");
        eclose(em);
        eline(
            em,
            "if (%s.len) memmove(%s.data, g_slice_data(&%s), (size_t)%s.len);",
            a[0],
            a[0],
            a[1],
            a[0]);
        return;
    }
    if (strcmp(bi->name, "store") == 0) {
        xstore(em, n);
        return;
    }
    if (strncmp(bi->name, "std.atomic.", 11) == 0) { /* store, add, swap, cas */
        xatomic(em, bi->name, n, out);
        return;
    }
    if (strcmp(bi->name, "std.crypto.ghashmul") == 0) {
        char a[FN_PARAMS_MAX][CX_MAX];
        args_emit(em, args, ty(em, em->ck->sys_sig[s - 1])->a, NULL, a);
        temp_new(em, ntype(em, n), out);
        eline(em, "ghash_multiply(%s, %s, %s, %s, %s.a);", a[0], a[1], a[2], a[3], out);
        return;
    }
    if (strcmp(bi->name, "std.crypto.aes") == 0) {
        char a[FN_PARAMS_MAX][CX_MAX];
        args_emit(em, args, ty(em, em->ck->sys_sig[s - 1])->a, NULL, a);
        temp_new(em, ntype(em, n), out);
        eline(
            em,
            "if (!aes_encrypt(g_slice_data(&%s), g_slice_len(&%s), "
            "g_slice_data(&%s), g_slice_len(&%s), %s.a)) {",
            a[0],
            a[0],
            a[1],
            a[1],
            out);
        em->indent++;
        emit_fail(em, "std.crypto.aes: invalid schedule or block size");
        eclose(em);
        return;
    }
    if (strcmp(bi->name, "sha256") == 0) {
        xsha256(em, n, out);
        return;
    }
    if (strcmp(bi->name, "encode") == 0) {
        /* always a new arr byte, built where it goes (lang/cstack.c vemit_call) */
        check_error(em->ck, 8, "Type", "encode in a fixed-size position"); /* a bug */
        return;
    }
    if (strcmp(bi->name, "send") == 0) {
        xsend(em, n, out, 0);
    } else {
        xrecv(em, n, out);
    }
}

/* ---- calls ------------------------------------------------------------------- */

void xcall(struct emitter* em, uint32_t n, char* out) {
    const struct node* e = at(em, n);
    uint32_t           tok = at(em, e->a)->tok;
    out[0] = 0;
    if (em->ck->u->toks[tok].kind == T_UPPER) {
        /* Some v: the value as its opt */
        xas(em, e->b, ntype(em, n), out);
        return;
    }
    /* spawn prog's kind word is the builtin prog, never a local (lang/call.c) */
    uint32_t b = (e->flags & NF_PROG_TARGET) ? 0 : bind_find(em, tok);
    if (b != 0) {
        if (em->binds[b].kind == EB_BLOCK) {
            xblock_call(em, b, e->b, out);
        }
        return;
    }
    uint32_t s = builtin_of(em->ck, n);
    if (s) {
        xbuiltin(em, s, n, out);
        return;
    }
    uint32_t d = names_lookup(em->ck, tok);
    if (d != 0) {
        xcall_fn(em, n, d, out);
        return;
    }
}
