/* lang/ccall.c: the calls of the Garden app language as C (docs/lang_plan.md
 * A4): a function instance as a C call, an instance with block parameters
 * inlined at its one call site with the blocks inlined where it calls
 * them, the builtins, the sys surface over cell/sys.h through hcall, with
 * runs of pushed calls flushed by one doorbell, and print by expansion
 * into the prelude's functions (lang/lib/prelude.g). A variable-size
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
            xemit(em, a, v);
            coerce(em, v, ntype(em, a), pt, v);
            temp_init(em, pt, v, args[count]);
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
    if (ck->defs[d].nvars != 0) {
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
    char               name[40];
    char               cname[CX_MAX];
    char               args[FN_PARAMS_MAX][CX_MAX];
    char               call[FN_PARAMS_MAX * CX_MAX + CX_MAX];
    tok_cstr(em, ck->defs[d].tok, name);
    out[0] = 0;
    if (fn->c == 0) {
        refuse(em, E_UNDEFINED, "Undefined", "%s has no body", name);
        return;
    }
    if (fn->flags & NF_RAW) {
        refuse(em, E_RAW, "Raw", "raw fn %s (A9)", name);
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
    const struct node* blk = at(em, eb.node);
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
    fr->gnode = block_gnode(ck, eb.node); /* its stacks (lang/stacks.c) */
    fr->dyn = dyn;                        /* above the calling frame's need */
    fr->rel_base = rel;
    snprintf(fr->dest, sizeof fr->dest, "%s", out);
    ck->def = eb.bdef;
    ck->stmt = eb.bstmt;
    uint32_t l = params;
    eopen(em);
    if (blk->a == 0 && l != 0) {
        if (varsize(em, ty(em, l)->a)) {
            param_copy(em, 0, "it", ty(em, l)->a, eb.node, args[0]);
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
    emit_stmts(em, eb.node, out[0] != 0 ? out : NULL, result, 0);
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
    if (strcmp(name, "write") == 0) {
        return "SYS_OP_WRITE";
    }
    if (strcmp(name, "exit") == 0) {
        return "SYS_OP_EXIT";
    }
    if (strcmp(name, "clock") == 0) {
        return "SYS_OP_CLOCK";
    }
    if (strcmp(name, "memcreate") == 0) {
        return "SYS_OP_MEM_CREATE";
    }
    if (strcmp(name, "drop") == 0) {
        return "SYS_OP_CAP_DROP";
    }
    return NULL;
}

/* The slot's a and b for an op: a view's data and length, a code, a size,
 * a handle. */
static void sys_slot_args(
    struct emitter* em, const char* name, uint32_t args_node, char* a, char* b) {
    char     v[CX_MAX];
    uint32_t arg = args_node;
    strcpy(a, "0");
    strcpy(b, "0");
    if (arg == 0) {
        return;
    }
    xemit(em, arg, v);
    if (strcmp(name, "write") == 0) {
        uint32_t view = type_new(em->ck, TY_VIEW, TY_BYTE, 0);
        coerce(em, v, ntype(em, arg), view, v);
        snprintf(a, CX_MAX, "(uint64_t)(uintptr_t)%s.data", v);
        snprintf(b, CX_MAX, "(uint64_t)%s.len", v);
        return;
    }
    snprintf(a, CX_MAX, "(uint64_t)%s", v); /* a code, a size, a handle */
}

/* One synchronous sys call: a slot and a doorbell through hcall, its
 * result checked where the op has an error path and the program cannot
 * see it (Decision: a failed WRITE, MEM_CREATE or CAP_DROP ends the cell
 * at the site, since the language gives them no error result). */
static void xsys(struct emitter* em, const char* name, uint32_t n, char* out) {
    const char* op = sys_op_name(name);
    char        a[CX_MAX];
    char        b[CX_MAX];
    char        init[CX_MAX * 2 + 64];
    out[0] = 0;
    if (strcmp(name, "write") == 0) {
        uint32_t view = type_new(em->ck, TY_VIEW, TY_BYTE, 0);
        char     v[CX_MAX];
        xemit(em, at(em, n)->b, v);
        coerce(em, v, ntype(em, at(em, n)->b), view, v);
        eline(em, "g_write(%s.data, %s.len);", v, v);
        return;
    }
    sys_slot_args(em, name, at(em, n)->b, a, b);
    snprintf(init, sizeof init, "hcall(%s, %s, %s, 0, 0, 0, 0)", op, a, b);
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
        eline(em, "if (%s < 0) {", r);
        em->indent++;
        emit_fail(em, "memcreate failed");
        eclose(em);
    } else if (strcmp(name, "drop") == 0) {
        eline(em, "if (%s != 0) {", r);
        em->indent++;
        emit_fail(em, "drop failed");
        eclose(em);
        return;
    }
    strcpy(out, r); /* nop, clock, memcreate: the slot's result */
}

/* A string literal, or a string constant, whose every use is its literal
 * (lang/const.c): static data that stays until a flush. */
static int is_str_literal(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    if (e->kind == N_STR) {
        return 1;
    }
    if (e->kind != N_NAME || em->ck->u->toks[e->tok].kind != T_UPPER) {
        return 0;
    }
    uint32_t d = names_lookup(em->ck, e->tok);
    return d != 0 && em->ck->defs[d].kind == D_CONST
        && ty(em, em->ck->defs[d].type)->kind == TY_ARR;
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
    if (strcmp(sys_at(s)->name, "drop") == 0
        && (e->b == 0 || ty(em, ntype(em, e->b))->kind != TY_CAP))
    {
        return 0;
    }
    /* a pushed write's bytes must be in RAM until the flush: a literal is,
     * and a string constant is its literal (lang/const.c); a value on a
     * data stack is not (g_write bounces it) */
    if (strcmp(sys_at(s)->name, "write") == 0 && (e->b == 0 || !is_str_literal(em, e->b))) {
        return 0;
    }
    return s;
}

void push_emit(struct emitter* em, uint32_t n) {
    const char* name = sys_at(sys_stmt(em, n))->name;
    char        a[CX_MAX];
    char        b[CX_MAX];
    sys_slot_args(em, name, at(em, n)->b, a, b);
    eline(em, "hcall_push(%s, %s, %s, 0, 0, 0, 0);", sys_op_name(name), a, b);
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
        if (k == 0 || strcmp(sys_at(k)->name, "write") == 0) {
            return 0;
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

uint32_t def_named(struct emitter* em, const char* name) {
    struct checker* ck = em->ck;
    for (uint32_t d = 1; d < ck->def_count; d++) {
        if (ck->defs[d].kind == D_FN && tok_is(ck, ck->defs[d].tok, name)) {
            return d;
        }
    }
    return 0;
}

/* One argument of print: a view or string through WRITE, a number or a
 * bool through the prelude's printer for its width class, widened in C
 * (Decision: printint for the signed, printuint for the unsigned,
 * printfloat for the floats, printbool; the widening is lossless and the
 * prelude needs no conversions). */
static void print_arg(struct emitter* em, uint32_t a) {
    uint32_t    t = ntype(em, a);
    uint32_t    through = type_through(em->ck, t);
    const char* fn = NULL;
    const char* cast = "";
    char        v[CX_MAX];
    char        name[CX_MAX];
    xemit(em, a, v);
    if (ty(em, t)->kind == TY_REF && !varsize(em, through)) {
        char tmp[CX_MAX];
        snprintf(tmp, sizeof tmp, "(*%s)", v);
        strcpy(v, tmp);
    }
    switch (through) {
        case TY_INT:
        case TY_I8:
        case TY_I16:
        case TY_I32:
            fn = "printint";
            cast = "(int64_t)";
            break;
        case TY_BYTE:
        case TY_U16:
        case TY_U32:
        case TY_U64:
            fn = "printuint";
            cast = "(uint64_t)";
            break;
        case TY_FLOAT:
        case TY_F32:
            fn = "printfloat";
            cast = "(double)";
            break;
        case TY_BOOL: fn = "printbool"; break;
        default:      break;
    }
    if (fn == NULL) {
        uint32_t view = type_new(em->ck, TY_VIEW, TY_BYTE, 0);
        coerce(em, v, t, view, v);
        eline(em, "g_write(%s.data, %s.len);", v, v);
        return;
    }
    uint32_t d = def_named(em, fn);
    if (d == 0) {
        check_error(em->ck, 7, "Unresolved", "%s, which print expands to", fn);
        return;
    }
    eline(em, "%s(%s%s);", inst_need(em, inst_of_def(em, d), name), cast, v);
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

/* int e, u32 e, float e: the number as the named type. Between integer
 * types the value must be in the target's range, checked as the source's
 * signedness reads it, and the cell ends at the site when it is not; to a
 * float it is the nearest value, no check. */
static void xconv(struct emitter* em, uint32_t n, char* out) {
    uint32_t a = at(em, n)->b;
    uint32_t to = ntype(em, n);
    char     v[CX_MAX];
    char     cb[CX_MAX];
    char     init[CX_MAX + 64];
    char     test[CX_MAX * 2 + 96];
    char     name[40];
    strcpy(out, "0");
    if (a == 0 || to == TY_ERR) {
        return;
    }
    uint32_t from = ntype(em, a);
    xemit(em, a, v);
    ctype(em, to, cb);
    if (from == to) {
        strcpy(out, v);
        return;
    }
    if (type_is_float(to) || type_is_float(from)) {
        snprintf(init, sizeof init, "(%s)%s", cb, v);
        temp_init(em, to, init, out);
        return;
    }
    const struct irange* f = irange_of(from);
    const struct irange* t = irange_of(to);
    if (f == NULL || t == NULL) {
        return; /* reported by the checker */
    }
    test[0] = 0;
    if (f->lo_v < 0) {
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
    } else if (t->hi_v < f->hi_v) {
        snprintf(test, sizeof test, "(uint64_t)%s <= %s", v, t->hi);
    }
    if (test[0] != 0) {
        tok_cstr(em, at(em, at(em, n)->a)->tok, name);
        snprintf(init, sizeof init, "%s out of range", name);
        eline(em, "if (!(%s)) {", test);
        em->indent++;
        emit_fail(em, init);
        eclose(em);
    }
    snprintf(init, sizeof init, "(%s)%s", cb, v);
    temp_init(em, to, init, out);
}

/* ---- builtins ------------------------------------------------------------- */

static void xbuiltin(struct emitter* em, uint32_t s, uint32_t n, char* out) {
    const struct builtin* bi = sys_at(s);
    uint32_t              args = at(em, n)->b;
    char                  v[CX_MAX];
    char                  init[CX_MAX + 96];
    out[0] = 0;
    switch (bi->special) {
        case SB_PRINT:
            for (uint32_t a = args; a != 0; a = at(em, a)->next) {
                print_arg(em, a);
            }
            return;
        case SB_PUSH:    xpush(em, n, out); return;
        case SB_TRIM:    xtrim(em, n); return;
        case SB_CHANNEL: xchannel(em, n, out); return;
        case SB_CLONE:   xclone(em, n, out); return;
        case SB_DROP:
            if (ty(em, ntype(em, args))->kind == TY_CAP) {
                xsys(em, "drop", n, out); /* CAP_DROP in sv */
                consume(em, args);
            } else {
                xdrop(em, n);
            }
            return;
        case SB_ENDPOINT: xendpoint(em, n, out); return;
        case SB_DECODE:   xdecode(em, n, out); return;
        case SB_LOAD:     xload(em, n, out); return;
        case SB_CONV:     xconv(em, n, out); return;
        case SB_EMPTY:    xempty(em, n, out); return;
        default:          break;
    }
    if (sys_op_name(bi->name) != NULL) {
        xsys(em, bi->name, n, out);
        return;
    }
    if (strcmp(bi->name, "ticks") == 0 || strcmp(bi->name, "hz") == 0) {
        temp_init(
            em,
            TY_INT,
            strcmp(bi->name, "ticks") == 0
                ? "(int64_t)cell_ticks()"
                : "(int64_t)cell_ticks_per_second()",
            out);
        return;
    }
    if (strcmp(bi->name, "trunc") == 0) {
        char name[40];
        xemit(em, args, v);
        tok_cstr(em, em->ck->defs[em->ck->def].tok, name);
        snprintf(
            init,
            sizeof init,
            "g_trunc(%s, \"%s:%u trunc out of range\\n\", %u)",
            v,
            name,
            em->ck->stmt,
            (unsigned)(strlen(name) + 21 + (em->ck->stmt >= 10 ? 2 : 1)
                       + (em->ck->stmt >= 100 ? 1 : 0)));
        temp_init(em, TY_INT, init, out);
        return;
    }
    if (strcmp(bi->name, "map") == 0) {
        xmap(em, n, out);
        return;
    }
    if (strcmp(bi->name, "sendraw") == 0) {
        xsendraw(em, n, out);
        return;
    }
    if (strcmp(bi->name, "store") == 0) {
        xstore(em, n);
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
        xsend(em, n, out);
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
        char v[CX_MAX];
        xemit(em, e->b, v);
        coerce(em, v, ntype(em, e->b), ntype(em, n), out);
        return;
    }
    uint32_t b = bind_find(em, tok);
    if (b != 0) {
        if (em->binds[b].kind == EB_BLOCK) {
            xblock_call(em, b, e->b, out);
        }
        return;
    }
    uint32_t d = names_lookup(em->ck, tok);
    if (d != 0) {
        xcall_fn(em, n, d, out);
        return;
    }
    uint32_t s = sys_lookup(tok_text(em->ck, tok), (uint32_t)tok_len(em->ck, tok));
    if (s != 0) {
        xbuiltin(em, s, n, out);
    }
}
