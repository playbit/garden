/* lang/cco.c: the coroutines and channels of the Garden app language as C
 * (docs/lang.md section 4, docs/lang_plan.md A6), over the runtime
 * lang/crt.c generates into the same file.
 *
 * A coroutine root, an instance go starts (and main, when the program uses
 * concurrency), becomes a C function over a frame: "static void co_f(struct
 * g_co* co)" whose body is one switch on co->state with the body of f
 * inside it, so that a resume is a jump to the case label after the
 * suspension point that returned to the scheduler (the shape of Duff's
 * device, as protothreads use it). Every variable of the body is a field
 * of the frame (cvar, lang/emit.c), so the jump passes no declaration
 * whose value is read after it; the frame struct is written to the types
 * after the body, when every field is known, and all frames form one
 * union, the frames enum of lang.md 4, in the table lang/crt.c declares.
 * A coroutine called directly is inlined into its caller (lang/ccall.c
 * xinline), so its suspension points are the caller's resume points and
 * its variable-size result is copied in the same run. There are no
 * function pointers: the scheduler dispatches on the frame's tag.
 *
 * A suspension point is the helper's park (status set, the coroutine on
 * the channel's queue or the task's awaiter), "co->state = n; return;" and
 * "case n:;", after which the resume helper says what completed. The task
 * a let or var binds is dropped at its scope's exit (task_drops, lang/
 * cexpr.c), which cancels its coroutine. Decisions where lang.md leaves a
 * rule open are marked "Decision:". */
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

/* ---- roots ---------------------------------------------------------------- */

/* A field of the frame being emitted, outside cvar: the result and the
 * parameters. The buffer stays a C string for cvar's search. */
static void frame_field(struct emitter* em, const char* ct, const char* name) {
    ebuf_printf(&em->frame, "    %s %s;\n", ct, name);
    em->frame.s[em->frame.len < em->frame.max ? em->frame.len : em->frame.max - 1] = 0;
}

const char* root_name(struct emitter* em, uint32_t g, char* buf) {
    char name[CX_MAX];
    inst_name(em, g, name);
    snprintf(buf, CX_MAX, "%s", name + 2); /* without the "f_" */
    return buf;
}

uint32_t root_tag(struct emitter* em, uint32_t g) {
    if (em->co_tag[g] == 0) {
        em->co_tag[g] = ++em->co_count;
        em->co_roots[em->co_count] = g;
        em->rwork[em->rwork_tail++] = g; /* bounded by GNODES_MAX: each root once */
    }
    return em->co_tag[g];
}

/* The parameters of a root are the frame's fields p0, p1, ..., named by
 * position so that go fills them before the frame is emitted; the result,
 * when there is one, is the field result, first in the frame, so that an
 * await copies it from the union's start whatever the root. */
static void root_params(struct emitter* em, uint32_t g) {
    struct checker*     ck = em->ck;
    const struct gnode* gn = &ck->gnodes[g];
    const struct node*  fn = at(em, ck->defs[gn->def].node);
    uint32_t            l = ty(em, ck->defs[gn->def].type)->a;
    uint32_t            k = 0;
    char                cb[CX_MAX];
    char                name[40];
    char                cname[CX_MAX];
    for (uint32_t p = fn->a; p != 0 && l != 0; p = at(em, p)->next, l = ty(em, l)->b, k++) {
        uint32_t t = type_subst(ck, ty(em, l)->a, gn->bindings);
        type_refused(em, t);
        if (varsize(em, t)) {
            check_error(ck, E_SUSPEND, "Suspension", "a frame holds no variable-size parameter");
            continue;
        }
        snprintf(name, sizeof name, "p%u", k);
        snprintf(cname, sizeof cname, "fr->%s", name);
        frame_field(em, ctype(em, t, cb), name);
        bind_local(em, at(em, p)->tok, NULL, t, cname);
    }
}

void emit_coroutine(struct emitter* em, uint32_t g) {
    struct checker*     ck = em->ck;
    const struct gnode* gn = &ck->gnodes[g];
    uint32_t            d = gn->def;
    const struct node*  fn = at(em, ck->defs[d].node);
    char                name[40];
    char                rn[CX_MAX];
    char                cb[CX_MAX];
    tok_cstr(em, ck->defs[d].tok, name);
    root_name(em, g, rn);
    ck->def = d;
    ck->stmt = 0;
    if (fn->c == 0) {
        refuse(em, E_UNDEFINED, "Undefined", "%s has no body", name);
        return;
    }
    if (fn->flags & NF_RAW) {
        refuse(em, E_RAW, "Raw", "raw fn %s (A9)", name);
        return;
    }
    if (ck->defs[d].nvars != 0) {
        check_instance(ck, g);
        ck->def = d;
        ck->stmt = 0;
    }
    em->temps = 0;
    em->labels = 0;
    em->loops = 0;
    em->co_root = g;
    em->co_state = 0;
    em->co_dups = 0;
    em->frame.len = 0;
    em->frame.s[0] = 0;
    uint32_t       mark = scope_mark(em);
    struct eframe* fr = frame_push(em, EF_FN, 0);
    fr->gnode = g;
    fr->def = d;
    uint32_t s = ck->defs[d].type;
    fr->result = type_subst(ck, type_results(ck, ty(em, s)->b), gn->bindings);
    type_refused(em, fr->result);
    if (!is_unit(fr->result)) {
        if (varsize(em, fr->result)) {
            check_error(ck, E_SUSPEND, "Suspension", "a frame holds no variable-size result");
        }
        snprintf(fr->dest, sizeof fr->dest, "fr->result");
        frame_field(em, ctype(em, fr->result, cb), "result");
    }
    root_params(em, g);
    ebuf_printf(&em->decls, "static void co_%s(struct g_co* co);\n", rn);
    eline(em, "");
    eline(em, "static void co_%s(struct g_co* co) {", rn);
    em->indent++;
    eline(em, "struct g_fr_%s* fr = &co->u.fr_%s;", rn, rn);
    eline(em, "(void)fr;");
    eline(em, "switch (co->state) {");
    eline(em, "case 0:;");
    emit_body(em, g, is_unit(fr->result) ? NULL : fr->dest);
    task_drops(em, fr->mark);
    eline(em, "return;");
    eline(em, "default:;");
    eline(em, "G_FAIL(\"%s: no such coroutine state\\n\");", name);
    eline(em, "}");
    em->indent--;
    eline(em, "}");
    frame_pop(em);
    scope_release(em, mark);
    /* The frame, every field known: the result first (lang/crt.c reads it
     * at the union's start), then the parameters, then the locals and
     * temporaries in the order they were declared. */
    ebuf_printf(&em->types, "struct g_fr_%s {\n", rn);
    if (em->frame.len == 0) {
        ebuf_printf(&em->types, "    uint8_t pad;\n"); /* C11 has no empty struct */
    } else if (em->frame.len > em->types.max - em->types.len) {
        em->types.overflow = 1;
    } else {
        memcpy(em->types.s + em->types.len, em->frame.s, em->frame.len);
        em->types.len += em->frame.len;
    }
    ebuf_printf(&em->types, "};\n");
    em->frame.len = 0;
    em->co_root = 0;
}

/* ---- suspension ------------------------------------------------------------ */

void suspend_point(struct emitter* em) {
    if (em->co_root == 0) {
        check_error(em->ck, 8, "Type", "a suspension point outside a coroutine"); /* a bug */
        return;
    }
    uint32_t n = ++em->co_state;
    eline(em, "co->state = %u;", n);
    eline(em, "return;");
    eline(em, "case %u:;", n);
}

/* A helper that may park: its result into r, "2" meaning parked, after
 * which the coroutine returns to the scheduler and resumes at the case
 * label with the resume helper's result in r. */
static void park_glue(struct emitter* em, const char* r, const char* resume) {
    eline(em, "if (%s == 2) {", r);
    em->indent++;
    suspend_point(em);
    eline(em, "%s = %s;", r, resume);
    eclose(em);
}

/* ---- go and await ---------------------------------------------------------- */

/* go f a b: the arguments into temporaries, a frame from the table with
 * its parameters filled, the task handle. Decision: the frame is ready at
 * once, behind everything already in the run queue; nothing runs before
 * this coroutine suspends. Decision: go of a function that never suspends
 * is allowed, since lang.md 4 does not forbid it and a caller's validity
 * should not turn on what a callee's body contains; it runs whole when
 * its turn comes, as a root with no resume point. */
void xgo(struct emitter* em, uint32_t n, char* out) {
    struct checker*    ck = em->ck;
    const struct node* e = at(em, n);
    uint32_t           call = e->a;
    uint32_t           args = at(em, call)->kind == N_CALL ? at(em, call)->b : 0;
    uint32_t           g = ck->ninst[n];
    char               rn[CX_MAX];
    char               v[CX_MAX];
    char               slot[CX_MAX];
    char               init[CX_MAX + 32];
    strcpy(out, "0");
    if (g == 0) {
        return; /* reported by the checker */
    }
    uint32_t           d = ck->gnodes[g].def;
    const struct node* fn = at(em, ck->defs[d].node);
    if (fn->c == 0) {
        refuse(em, E_UNDEFINED, "Undefined", "%s has no body", tok_cstr(em, ck->defs[d].tok, v));
        return;
    }
    uint32_t tag = root_tag(em, g);
    root_name(em, g, rn);
    uint32_t l = ty(em, ck->defs[d].type)->a;
    uint32_t k = 0;
    char     vals[FN_PARAMS_MAX][CX_MAX];
    for (uint32_t a = args; a != 0 && l != 0 && k < FN_PARAMS_MAX;
         a = at(em, a)->next, l = ty(em, l)->b, k++)
    {
        uint32_t pt = type_subst(ck, ty(em, l)->a, ck->gnodes[g].bindings);
        xemit(em, a, v);
        coerce(em, v, ntype(em, a), pt, v);
        temp_init(em, pt, v, vals[k]);
    }
    snprintf(init, sizeof init, "g_co_new(%u)", tag);
    temp_c(em, "int32_t", init, slot);
    for (uint32_t i = 0; i < k; i++) {
        eline(em, "g_cos[%s].u.fr_%s.p%u = %s;", slot, rn, i, vals[i]);
    }
    snprintf(init, sizeof init, "g_task_of(%s)", slot);
    temp_init(em, ntype(em, n), init, out);
}

/* await t: opt T, or bool for a task without a result (lang/expr.c). The
 * result is copied out of the finished frame's union, whose first field it
 * is, and the frame is freed. */
static void await_one(struct emitter* em, uint32_t a, uint32_t rt, char* out) {
    uint32_t t = ntype(em, a);
    uint32_t elem = ty(em, t)->kind == TY_TASK ? ty(em, t)->a : TY_UNIT;
    char     h[CX_MAX];
    char     r[CX_MAX];
    char     init[CX_MAX * 2 + 64];
    char     resume[CX_MAX * 2 + 64];
    xemit(em, a, h);
    if (elem == TY_UNIT) {
        snprintf(init, sizeof init, "g_await(%s, (void*)0, 0)", h);
        temp_c(em, "int", init, r);
        snprintf(resume, sizeof resume, "g_await_resume(co, (void*)0, 0)");
        park_glue(em, r, resume);
        snprintf(init, sizeof init, "(uint8_t)%s", r);
        temp_init(em, TY_BOOL, init, out);
        return;
    }
    temp_new(em, rt, out);
    eline(em, "memset(&%s, 0, sizeof %s);", out, out);
    snprintf(init, sizeof init, "g_await(%s, &%s.v, (int64_t)sizeof %s.v)", h, out, out);
    temp_c(em, "int", init, r);
    snprintf(resume, sizeof resume, "g_await_resume(co, &%s.v, (int64_t)sizeof %s.v)", out, out);
    park_glue(em, r, resume);
    eline(em, "%s.tag = (uint8_t)%s;", out, r);
}

void xawait(struct emitter* em, uint32_t n, char* out) {
    uint32_t t = ntype(em, n);
    char     part[CX_MAX];
    if (ty(em, t)->kind != TY_TUPLE) {
        await_one(em, at(em, n)->a, t, out);
        return;
    }
    /* await a, b: each in order; the tuple of their results */
    temp_new(em, t, out);
    uint32_t l = ty(em, t)->a;
    uint32_t i = 0;
    for (uint32_t a = at(em, n)->a; a != 0 && l != 0; a = at(em, a)->next, l = ty(em, l)->b, i++) {
        await_one(em, a, ty(em, l)->a, part);
        eline(em, "%s.r%u = %s;", out, i, part);
    }
}

/* ---- channels ---------------------------------------------------------------- */

/* channel T, channel T n: a channel of the cell's table with a buffer of n
 * values of T's C size, 0 for the unbuffered one. The count is a literal
 * (lang/call.c). */
void xchannel(struct emitter* em, uint32_t n, char* out) {
    uint32_t t = ntype(em, n);
    uint32_t elem = ty(em, t)->kind == TY_CHAN ? ty(em, t)->a : TY_ERR;
    uint32_t last = 0;
    uint64_t count = 0;
    char     cb[CX_MAX];
    char     init[CX_MAX + 64];
    for (uint32_t a = at(em, n)->b; a != 0; a = at(em, a)->next) {
        last = a;
    }
    if (last != 0 && at(em, last)->kind == N_INT) {
        tok_u64(em->ck, at(em, last)->tok, &count);
    }
    if (elem == TY_ERR || varsize(em, elem)) {
        strcpy(out, "0"); /* reported by lang/stacks.c: fixed-size values only */
        return;
    }
    snprintf(
        init,
        sizeof init,
        "g_chan_new((int64_t)sizeof(%s), %llu)",
        ctype(em, elem, cb),
        (unsigned long long)count);
    temp_init(em, t, init, out);
}

/* send ch v -> bool: the value in a temporary of the element type, whose
 * address the channel keeps while the sender waits for a receiver. */
void xsend(struct emitter* em, uint32_t n, char* out) {
    uint32_t ch = at(em, n)->b;
    uint32_t v = at(em, ch)->next;
    uint32_t ct = ntype(em, ch);
    uint32_t elem = ty(em, ct)->kind == TY_CHAN ? ty(em, ct)->a : TY_ERR;
    char     c[CX_MAX];
    char     val[CX_MAX];
    char     slot[CX_MAX];
    char     r[CX_MAX];
    char     init[CX_MAX * 2 + 32];
    strcpy(out, "0");
    if (elem == TY_ERR) {
        return;
    }
    xemit(em, ch, c);
    xemit(em, v, val);
    coerce(em, val, ntype(em, v), elem, val);
    temp_init(em, elem, val, slot);
    snprintf(init, sizeof init, "g_send(%s, &%s)", c, slot);
    temp_c(em, "int", init, r);
    park_glue(em, r, "g_send_resume(co)");
    snprintf(init, sizeof init, "(uint8_t)%s", r);
    temp_init(em, TY_BOOL, init, out);
}

/* recv ch -> opt T: the value straight into the opt's slot in the frame,
 * whose address the channel keeps while the receiver waits. */
void xrecv(struct emitter* em, uint32_t n, char* out) {
    uint32_t ch = at(em, n)->b;
    uint32_t t = ntype(em, n);
    char     c[CX_MAX];
    char     r[CX_MAX];
    char     init[CX_MAX * 2 + 32];
    strcpy(out, "0");
    if (t == TY_ERR || ty(em, t)->kind != TY_OPT) {
        return;
    }
    xemit(em, ch, c);
    temp_new(em, t, out);
    eline(em, "memset(&%s, 0, sizeof %s);", out, out);
    snprintf(init, sizeof init, "g_recv(%s, &%s.v)", c, out);
    temp_c(em, "int", init, r);
    park_glue(em, r, "g_recv_resume(co)");
    eline(em, "%s.tag = (uint8_t)%s;", out, r);
}

/* close ch: a second close is a failed check (lang.md 4). */
void xclose(struct emitter* em, uint32_t n) {
    char c[CX_MAX];
    xemit(em, at(em, n)->b, c);
    eline(em, "if (!g_close(%s)) {", c);
    em->indent++;
    emit_fail(em, "close of a closed channel");
    eclose(em);
}

/* The failed try of a send or recv says which: a send fails on a closed
 * channel, or when the sender was canceled and would have waited; a recv
 * on a closed and drained one, or canceled likewise. */
void try_fail(struct emitter* em, uint32_t v) {
    const struct node* e = at(em, v);
    const char*        op = NULL;
    if (e->kind == N_CALL && at(em, e->a)->kind == N_NAME) {
        if (tok_is(em->ck, at(em, e->a)->tok, "send")) {
            op = "send";
        } else if (tok_is(em->ck, at(em, e->a)->tok, "recv")) {
            op = "recv";
        }
    }
    if (op == NULL || em->co_root == 0) {
        emit_fail(em, "try failed");
        return;
    }
    char what[64];
    eline(em, "if (co->canceled) {");
    em->indent++;
    snprintf(what, sizeof what, "try %s failed: the coroutine is canceled", op);
    emit_fail(em, what);
    eclose(em);
    snprintf(what, sizeof what, "%s on a closed channel", op);
    emit_fail(em, what);
}

/* for v in ch { }: a recv at the head of each turn until None (lang.md 4);
 * break and continue are the C loop's. */
void emit_for_chan(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    uint32_t           mark = scope_mark(em);
    uint32_t           ct = ntype(em, e->a);
    uint32_t           elem = ty(em, ct)->kind == TY_CHAN ? ty(em, ct)->a : TY_ERR;
    char               v[CX_MAX];
    char               c[CX_MAX];
    char               r[CX_MAX];
    char               slot[CX_MAX];
    char               init[CX_MAX * 2 + 32];
    if (elem == TY_ERR) {
        return;
    }
    xemit(em, e->a, v);
    temp_init(em, ct, v, c);
    temp_new(em, elem, slot);
    em->loop_marks[em->loops] = mark;
    eline(em, "for (;;) {");
    em->indent++;
    snprintf(init, sizeof init, "g_recv(%s, &%s)", c, slot);
    temp_c(em, "int", init, r);
    park_glue(em, r, "g_recv_resume(co)");
    eline(em, "if (%s == 0) {", r);
    em->indent++;
    eline(em, "break;");
    eclose(em);
    em->bind_node = n;
    declare_local(em, e->tok, NULL, elem, slot, 0);
    em->loops++;
    emit_stmts(em, e->b, NULL, 0, 0);
    em->loops--;
    scope_release(em, mark);
    eclose(em);
}

/* ---- select ------------------------------------------------------------------- */

/* select { recv a v => e; send b x => e; default => e; }: every channel and
 * every sent value evaluated first, in order; then the first case ready in
 * source order runs, or default, or the coroutine parks on every case's
 * channel until one completes (lang.md 4). A close of one of the channels
 * wakes it to try again, since a closed channel makes no case ready
 * (Decision: there is no zero value to bind, where Go's recv case would
 * yield one). The bodies are an if chain after the choice, so break and
 * continue inside them reach the enclosing loop. */
void emit_select(struct emitter* em, uint32_t n, const char* dest, uint32_t want) {
    const struct node* e = at(em, n);
    uint32_t           count = 0;
    uint32_t           ndef = 0;
    int                has_default = 0;
    char               chans[FN_PARAMS_MAX][CX_MAX];
    char               vals[FN_PARAMS_MAX][CX_MAX];
    char               f[CX_MAX];
    char               init[CX_MAX * 2 + 48];
    for (uint32_t c = e->a; c != 0; c = at(em, c)->next) {
        const struct node* cs = at(em, c);
        if (cs->a == 0) {
            has_default = 1;
            continue;
        }
        if (count == FN_PARAMS_MAX) {
            check_error(em->ck, 4, "Limit", "more than %u cases", FN_PARAMS_MAX);
            return;
        }
        uint32_t ct = ntype(em, cs->a);
        uint32_t elem = ty(em, ct)->kind == TY_CHAN ? ty(em, ct)->a : TY_ERR;
        char     v[CX_MAX];
        if (elem == TY_ERR) {
            return;
        }
        xemit(em, cs->a, v);
        temp_init(em, ct, v, chans[count]);
        if (tok_is(em->ck, cs->tok, "recv")) {
            temp_new(em, elem, vals[count]);
        } else {
            xemit(em, cs->b, v);
            coerce(em, v, ntype(em, cs->b), elem, v);
            temp_init(em, elem, v, vals[count]);
        }
        count++;
    }
    ndef = count;
    temp_c(em, "int64_t", "-1", f);
    eline(em, "for (;;) {");
    em->indent++;
    eline(em, "g_sel_begin();");
    count = 0;
    for (uint32_t c = e->a; c != 0; c = at(em, c)->next) {
        const struct node* cs = at(em, c);
        if (cs->a == 0) {
            continue;
        }
        int recv = tok_is(em->ck, cs->tok, "recv");
        eline(
            em,
            "if (%s < 0 && g_sel_%s(%s, &%s)) {",
            f,
            recv ? "recv" : "send",
            chans[count],
            vals[count]);
        em->indent++;
        eline(em, "%s = %u;", f, count);
        eclose(em);
        count++;
    }
    eline(em, "if (%s >= 0) {", f);
    em->indent++;
    eline(em, "break;");
    eclose(em);
    if (has_default) {
        eline(em, "%s = %u;", f, ndef);
        eline(em, "break;");
    } else {
        eline(em, "g_sel_park();");
        suspend_point(em);
        snprintf(init, sizeof init, "g_sel_resume(co)");
        eline(em, "%s = %s;", f, init);
        eline(em, "if (%s >= 0) {", f);
        em->indent++;
        eline(em, "break;");
        eclose(em);
    }
    eclose(em);
    count = 0;
    uint32_t i = 0;
    for (uint32_t c = e->a; c != 0; c = at(em, c)->next, i++) {
        const struct node* cs = at(em, c);
        uint32_t           mark = scope_mark(em);
        uint32_t           k = cs->a == 0 ? ndef : count;
        eline(em, "%sif (%s == %u) {", i == 0 ? "" : "} else ", f, k);
        em->indent++;
        if (cs->a != 0) {
            if (tok_is(em->ck, cs->tok, "recv")) {
                uint32_t ct = ntype(em, cs->a);
                em->bind_node = cs->b;
                declare_local(em, at(em, cs->b)->tok, NULL, ty(em, ct)->a, vals[count], 0);
            }
            count++;
        }
        semit(em, cs->c, dest, want);
        task_drops(em, mark);
        scope_release(em, mark);
        em->indent--;
    }
    eline(em, "%s{", i == 0 ? "" : "} else ");
    em->indent++;
    emit_fail(em, "no case");
    eclose(em);
}
