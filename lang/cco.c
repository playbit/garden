/* lang/cco.c: the coroutines, channels and cells of the Garden app language
 * as C (docs/lang.md section 4, docs/lang_plan.md A6, A6b and A7), over the
 * runtime lang/crt.c and lang/crtbedrock.c generate into the same file.
 *
 * A coroutine root, an instance spawn coro starts (and main, when the program uses
 * concurrency), becomes a C function over a frame: "static void co_f(struct
 * g_co* co)" whose body is one switch on co->state with the body of f
 * inside it, so that a resume is a jump to the case label after the
 * suspension point that returned to the scheduler (the shape of Duff's
 * device, as protothreads use it). Every variable of the body is a field
 * of the frame (cvar, lang/emit.c), so the jump passes no declaration
 * whose value is read after it; the frame struct is written to the types
 * after the body, when every field is known, and all frames form one
 * union, the frames enum of lang.md 4, of which a coroutine's record in
 * lang/crt.c's table points to the variant of its root, at that size.
 * A coroutine called directly is inlined into its caller (lang/ccall.c
 * xinline), so its suspension points are the caller's resume points and
 * its variable-size result is copied in the same run. There are no
 * function pointers: the scheduler dispatches on the frame's tag.
 *
 * A root spawn coro starts has data stacks of its own (lang.md 3, "Stacks are a
 * coroutine's"): spawn coro takes its need from the free list and the frame keeps
 * the base, every stack address in its body is the base plus a number
 * (stack_expr, lang/emit.c), spawn coro copies a variable-size argument onto the
 * root's stacks and await copies a variable-size result off them before
 * the frame is released and the stacks go back. main's stacks are the
 * static ones, so its C is what it was. Any flat value crosses a channel:
 * a variable-size one is copied straight into the receiver's binding at a
 * rendezvous, or into the channel's byte queue (lang/crt.c).
 *
 * A suspension point is the helper's park (status set, the coroutine on
 * the channel's queue or the task's awaiter), "co->state = n; return;" and
 * "case n:;", after which the resume helper says what completed. The
 * handles a scope still holds at its exit drop (handle_drops, lang/emit.c);
 * a task's drop cancels its coroutine. Decisions where lang.md leaves a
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

static uint8_t tok_kind(const struct emitter* em, uint32_t tok) {
    return em->ck->u->toks[tok].kind;
}

/* ---- roots ---------------------------------------------------------------- */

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

/* The fixed-size parameters of a root are the frame's fields p0, p1, ...,
 * named by position so that spawn coro fills them before the frame is emitted; the
 * result, when there is one, is the field result, first in the frame, so
 * that an await copies it from the union's start whatever the root. A
 * variable-size parameter is on the root's own stacks, where spawn coro copied it
 * (root_params_init). */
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
            continue;
        }
        snprintf(name, sizeof name, "p%u", k);
        snprintf(cname, sizeof cname, "fr->%s", name);
        frame_field(em, ctype(em, t, cb), name);
        bind_local(em, at(em, p)->tok, NULL, t, cname);
    }
}

/* At the root's start: a variable-size parameter's pointer to its stack,
 * and the moved flag of every parameter that owns a handle. */
static void root_params_init(struct emitter* em, uint32_t g, uint32_t mark) {
    struct checker*     ck = em->ck;
    const struct gnode* gn = &ck->gnodes[g];
    const struct node*  fn = at(em, ck->defs[gn->def].node);
    uint32_t            l = ty(em, ck->defs[gn->def].type)->a;
    char                v[CX_MAX];
    for (uint32_t p = fn->a; p != 0 && l != 0; p = at(em, p)->next, l = ty(em, l)->b) {
        uint32_t t = type_subst(ck, ty(em, l)->a, gn->bindings);
        if (varsize(em, t)) {
            declare_stack_local(em, at(em, p)->tok, NULL, t, p, STACK_HEADER, v);
        }
    }
    for (uint32_t b = mark; b < em->bind_count; b++) {
        flag_declare(em, b);
    }
}

void emit_coroutine(struct emitter* em, uint32_t g) {
    struct checker*     ck = em->ck;
    const struct gnode* gn = &ck->gnodes[g];
    uint32_t            d = gn->def;
    const struct node*  fn = at(em, ck->defs[d].node);
    int                 len = tok_len(ck, ck->defs[d].tok);
    const char*         name = tok_text(ck, ck->defs[d].tok);
    char                rn[CX_MAX];
    char                cb[CX_MAX];
    root_name(em, g, rn);
    ck->def = d;
    ck->stmt = 0;
    if (fn->flags & NF_RAW) {
        refuse(em, E_RAW, "Raw", "raw fn %.*s (A9)", len, name);
        return;
    }
    if (ck->defs[d].nvars != 0 || ck->gnodes[g].nblocks) {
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
    memset(em->co_fields, 0, sizeof em->co_fields);
    uint32_t       mark = scope_mark(em);
    struct eframe* fr = frame_push(em, EF_FN, 0);
    fr->gnode = g;
    fr->def = d;
    /* A spawned root needs its own stacks even when it is also main. */
    fr->dyn = em->co->root[g];
    fr->rel_base = 0;
    fr->label = label_new(em);
    uint32_t s = ck->defs[d].type;
    fr->result = type_subst(ck, type_results(ck, ty(em, s)->b), gn->bindings);
    type_refused(em, fr->result);
    if (!is_unit(fr->result)) {
        snprintf(fr->dest, sizeof fr->dest, "fr->result");
        frame_field(em, ctype_val(em, fr->result, cb), "result");
    }
    root_params(em, g);
    /* A root contains every suspending call inlined into its state machine.
     * Favor size here and leave ordinary functions at the SDK's -O2. */
    ebuf_printf(&em->decls, "static void co_%s(struct g_co* co) __attribute__((minsize));\n", rn);
    eline(em, "");
    eline(em, "static void co_%s(struct g_co* co) {", rn);
    em->indent++;
    eline(em, "struct g_fr_%s* fr = &co->u->fr_%s;", rn, rn);
    eline(em, "(void)fr;");
    eline(em, "switch (co->state) {");
    eline(em, "case 0:;");
    root_params_init(em, g, mark);
    struct offers result = { .outer = em->statement };
    em->statement = &result;
    emit_body(em, g, is_unit(fr->result) ? NULL : fr->dest);
    buffer_drops(em, em->bind_count, result.outer, fr->dest, fr->result, 0);
    em->statement = result.outer;
    handle_drops(em, fr->mark);
    if (fr->label_used) {
        eline(em, "L%u:;", fr->label);
    }
    int parts = tinfo_get(em->st, fr->result, 0)->tuple_parts;
    if (parts || has_handle(em->st, fr->result)) {
        /* nothing will await a dropped task: the result's handles are its
         * own to drop (an awaited one's are the awaiter's) */
        eline(em, "if (co->dropped) {");
        em->indent++;
        handle_drop(em, fr->result, fr->dest, varsize(em, fr->result));
        eline(em, "return;");
        eclose(em);
    }
    if (parts) {
        finish_tuple(em, fr->result, fr->dest);
    }
    eline(em, "return;");
    eline(em, "default:;");
    eline(em, "G_FAIL(\"%.*s: no such coroutine state\\n\");", len, name);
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

/* ---- spawn coro and await ------------------------------------------------ */

/* spawn coro f a b: the arguments into temporaries, a frame from the table with
 * its parameters filled and its stacks taken, the task handle. Decision:
 * the frame is ready at once, behind everything already in the run queue;
 * nothing runs before this coroutine suspends. Decision: spawn coro of a function
 * that never suspends is allowed, since lang.md 4 does not forbid it and a
 * caller's validity should not turn on what a callee's body contains; it
 * runs whole when its turn comes, as a root with no resume point. */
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
    uint32_t           tag = root_tag(em, g);
    root_name(em, g, rn);
    uint32_t l = ty(em, ck->defs[d].type)->a;
    uint32_t k = 0;
    char     vals[FN_PARAMS_MAX][CX_MAX];
    uint32_t pts[FN_PARAMS_MAX];
    for (uint32_t a = args; a != 0 && l != 0 && k < FN_PARAMS_MAX;
         a = at(em, a)->next, l = ty(em, l)->b, k++)
    {
        uint32_t pt = type_subst(ck, ty(em, l)->a, ck->gnodes[g].bindings);
        pts[k] = pt;
        if (varsize(em, pt)) {
            xemit(em, a, v);
            snprintf(vals[k], CX_MAX, "%s", v); /* the pointer to the caller's value */
            continue;
        }
        xas(em, a, pt, v);
        temp_init(em, pt, v, vals[k]);
        if (tuple_arg_snapshot(em->st, pt, at(em, a)->next)) {
            local_tuple_parts(em, frame_top(em), a, 0, pt, vals[k]);
        }
    }
    snprintf(init, sizeof init, "g_co_new(%u, %u)", tag, em->co->rneed[g]);
    temp_c(em, "int32_t", init, slot);
    l = ty(em, ck->defs[d].type)->a;
    k = 0;
    for (uint32_t p = fn->a, a = args; p != 0 && a != 0 && k < FN_PARAMS_MAX;
         p = at(em, p)->next, a = at(em, a)->next, k++)
    {
        if (!varsize(em, pts[k])) {
            char dst[CX_MAX], base[CX_MAX];
            snprintf(dst, sizeof dst, "g_cos[%s].u->fr_%s.p%u", slot, rn, k);
            snprintf(base, sizeof base, "g_cos[%s].sbase", slot);
            eline(em, "%s = %s;", dst, vals[k]);
            copy_tuple_parts(em, g, p, 1, pts[k], dst, base);
        } else {
            /* onto the root's own stack, as a call copies onto a parameter's */
            uint32_t s = item_stack(em, g, p);
            char     dst[CX_MAX];
            char     sz[CX_MAX];
            if (s == NO_STACK) {
                check_error(ck, E_STACKS, "Stacks", "a parameter of a root has no stack");
                continue;
            }
            if (is_holder(em->st, pts[k])) {
                /* the record and its live elements, behind its own top */
                char kx[CX_MAX];
                char p[CX_MAX];
                snprintf(kx, sizeof kx, "g_cos[%s].sbase + %u", slot, s);
                stack_ptr(em, pts[k], kx, STACK_HEADER, dst);
                temp_c(em, "void*", dst, p);
                ctype(em, pts[k], sz);
                snprintf(dst, sizeof dst, "((%s*)%s)", sz, p);
                held_init(em, pts[k], dst);
                copy_line(em, pts[k], dst, vals[k]);
            } else {
                snprintf(dst, sizeof dst, "g_stack(g_cos[%s].sbase + %u, 1)", slot, s);
                size_expr(em, pts[k], vals[k], sz);
                eline(em, "g_copy(%s, %s, %s);", dst, vals[k], sz);
            }
        }
        if (!type_is_reference(ck, pts[k])) {
            consume(em, a); /* the coroutine holds it now */
        }
    }
    eline(em, "g_runq_push(%s);", slot);
    snprintf(init, sizeof init, "g_task_of(%s)", slot);
    temp_init(em, ntype(em, n), init, out);
}

/* The record of a spawned root's arguments, "struct g_args_<root>": its
 * parameters as the fields p0, p1, ..., which is the cell's first message
 * (lang.md 4, "Cells"). Declared once, into the types, before the frame
 * of whatever spawns it. */
static void args_struct(struct emitter* em, uint32_t g, const char* rn) {
    struct checker*     ck = em->ck;
    const struct gnode* gn = &ck->gnodes[g];
    char                cb[CX_MAX];
    uint32_t            k = 0;
    if (em->argsdone[g]) {
        return;
    }
    em->argsdone[g] = 1;
    char fields[FN_PARAMS_MAX][CX_MAX];
    for (uint32_t l = ty(em, ck->defs[gn->def].type)->a; l != 0 && k < FN_PARAMS_MAX;
         l = ty(em, l)->b, k++)
    {
        /* the parameter's own declaration first, since ctype may emit one */
        ctype(em, type_subst(ck, ty(em, l)->a, gn->bindings), cb);
        snprintf(fields[k], CX_MAX, "%s", cb);
    }
    ebuf_printf(&em->types, "struct g_args_%s {\n", rn);
    for (uint32_t i = 0; i < k; i++) {
        ebuf_printf(&em->types, "    %s p%u;\n", fields[i], i);
    }
    ebuf_printf(&em->types, "};\n");
}

/* After CELL_FORK, its result in r: a cell, for which the coroutine waits for
 * its start, or None, for which the k arguments' handles in the record rec
 * are dropped; the opt cell into out. */
static void spawn_result(
    struct emitter* em,
    uint32_t        n,
    const char*     r,
    uint32_t        tag,
    const char*     rec,
    const uint32_t* pts,
    uint32_t        k,
    char*           out) {
    eline(em, "if (%s != 0) {", r);
    em->indent++;
    suspend_point(em);
    eline(em, "g_spawn_resume(co, %u);", tag);
    em->indent--;
    int drops = 0;
    for (uint32_t i = 0; i < k; i++) {
        drops |= has_handle(em->st, pts[i]);
    }
    if (drops) {
        eline(em, "} else {");
        em->indent++;
        for (uint32_t i = 0; i < k; i++) {
            char lv[CX_MAX + 16];
            if (tag)
                snprintf(lv, sizeof lv, "%s.p%u", rec, i);
            else
                strcpy(lv, rec);
            if (has_handle(em->st, pts[i])) {
                handle_drop(em, pts[i], lv, varsize(em, pts[i]));
            }
        }
        em->indent--;
    }
    eline(em, "}");
    temp_new(em, ntype(em, n), out);
    eline(em, "%s.tag = (uint8_t)(%s != 0);", out, r);
    eline(em, "%s.v = %s;", out, r);
}

/* The binding names are in the target's namespace. Only the target image
 * can assign their bit positions when the hash arrived as data. */
static void spawn_program(struct emitter* em, uint32_t n, char* out) {
    struct checker* ck = em->ck;
    uint32_t        call = at(em, n)->a, head = at(em, call)->a;
    uint32_t        word = spawn_name_node(ck, n);
    uint32_t        end = word ? at(em, word)->next : at(em, call)->b;
    uint32_t        arg = ty(em, ntype(em, head))->a;
    char            type[161], value[CX_MAX], program[CX_MAX], argument[CX_MAX], r[CX_MAX];
    char            init[CX_MAX * 5 + 512], names[48], wc[SPAWN_WORD_MAX + 40];
    uint8_t         bytes[32];
    if (end && !msg_bedrock_ok(em, arg, value, 1))
        return;
    if (hash_boot_type(em->hs, ck, arg, bytes) != HASH_OK) {
        refuse(em, E_SCHEMA, "Schema", "the program argument type exceeds the hash graph limits");
        return;
    }
    em->spawns = 1;
    hash_literal(bytes, type);
    uint32_t count = 0;
    for (uint32_t p = at(em, n)->b; p; p = at(em, p)->next) {
        uint32_t tok = at(em, p)->tok;
        if (++count >= 32 || ck->u->toks[tok].len > NAME_MAX_BYTES) {
            refuse(em, 4, "Limit", "a spawn takes at most 31 bindings of at most 64 bytes");
            return;
        }
    }
    if (count) {
        /* Local to this generated instance, including an inlined call. */
        snprintf(names, sizeof names, "g_bindings_%u", ++em->temps);
        eline(em, "static const char %s[][SYS_NAMESPACE_NAME] = {", names);
        for (uint32_t p = at(em, n)->b; p; p = at(em, p)->next) {
            uint32_t tok = at(em, p)->tok;
            eline(em, "    \"%.*s\",", (int)ck->u->toks[tok].len, tok_text(ck, tok));
        }
        eline(em, "};");
    } else
        strcpy(names, "0");
    if (word) {
        uint32_t tok = at(em, word)->tok;
        snprintf(wc, sizeof wc, "g_word_%u", ++em->temps);
        eline(
            em,
            "static const char %s[SYS_SPAWN_WORD_MAX] = %.*s;",
            wc,
            (int)ck->u->toks[tok].len,
            tok_text(ck, tok));
    } else
        strcpy(wc, "0");
    xemit(em, head, value);
    temp_init(em, ntype(em, head), value, program);
    const char* why = "spawn: a link in an argument lands on no value of its type";
    strcpy(argument, "0");
    if (end) {
        xemit(em, end, value);
        char stack[CX_MAX];
        if (varsize(em, arg) && stack_expr(em, n, stack)) {
            stack_ptr(em, arg, stack, STACK_HEADER, init);
            temp_init(em, arg, init, argument);
            held_init(em, arg, argument);
            copy_line(em, arg, argument, value);
        } else {
            /* A named array has the same pointer representation as its structure. */
            if (!varsize(em, arg))
                coerce(em, value, ntype(em, end), arg, value);
            temp_init(em, arg, value, argument);
        }
        char addr[CX_MAX + 1];
        snprintf(addr, sizeof addr, "%s%s", varsize(em, arg) ? "" : "&", argument);
        if (!slice_message(em->st, arg))
            out_check(em, arg, addr, why);
        if (has_handle(em->st, arg))
            consume(em, end);
    }
    /* Only a bare identity can miss and park. Repack its one evaluated
     * argument after another coroutine has used the shared bounce buffer. */
    bool exact = ty(em, ntype(em, head))->kind == TY_PROGRAM;
    char resolved[CX_MAX], code[CX_MAX + 3] = "0";
    temp_new(em, TY_CELL, r);
    if (!exact) {
        snprintf(code, sizeof code, "%s.a", program);
        temp_init(em, TY_INT, "0", resolved);
        eline(em, "do {");
        em->indent++;
    }
    char pack[CX_MAX] = "0";
    if (end && slice_message(em->st, arg)) {
        temp_new(em, TY_INT, pack);
        pack_message(em, arg, "g_bounce", argument, pack, why);
    }
    snprintf(
        init,
        sizeof init,
        "g_spawn_program(%s,%s,(const uint8_t[32]){%s},%s,%s,%u,%s%s,%u,%s)",
        exact ? program : resolved,
        code,
        type,
        wc,
        names,
        count,
        end && !varsize(em, arg) ? "&" : "",
        argument,
        end ? argument_tag(em, arg) : 0,
        pack);
    eline(em, "%s = %s;", r, init);
    if (!exact) {
        /* The reply to an implicit lookup belongs to this spawn. */
        eline(em, "if (%s) g_bedrock_drop((uint64_t)%s);", resolved, resolved);
        eline(em, "if (%s != SYS_E_NO_PROGRAM) break;", r);
        eline(em, "%s = 0;", r);
        eline(em, "if (%s) break;", resolved);
        eline(em, "%s = g_resolve_program(%s.a,(const uint8_t[32]){%s});", resolved, program, type);
        park_glue(em, resolved, "co->task");
        em->indent--;
        eline(em, "} while (%s > 0);", resolved);
    }
    spawn_result(em, n, r, 0, argument, &arg, !!end, out);
}

/* spawn cell f a b -> opt cell: the arguments into the record that is the new
 * cell's first message, their handles prepared as its capabilities
 * (g_msg_out by each parameter's message type), then CELL_FORK of the entry,
 * which is the root's tag in the frames enum: the child is this binary, so
 * its g_enter reads the same number (lang/crtbedrock.c), with the cell's word
 * when the spawn names it (lang/croot.c, roots_spawn_word). The handles
 * moved into the cell; the result is the Cell capability, whose drop ends
 * it. Then a suspension point, where the coroutine waits for the cell's
 * start, and the resume, which ends this cell when the start failed. When
 * Bedrock answers that the name is held the result is None and nothing waits:
 * the handles that moved into the spawn are dropped here, as any moved
 * into what did not take them. Decision: every parameter is fixed-size
 * (lang/roots.c spawn_params) and the function has no result
 * (lang/call.c). */
void xspawn(struct emitter* em, uint32_t n, char* out) {
    struct checker*    ck = em->ck;
    const struct node* e = at(em, n);
    uint32_t           call = e->a;
    uint32_t           args = at(em, call)->kind == N_CALL ? at(em, call)->b : 0;
    uint32_t           g = ck->ninst[n];
    char               rn[CX_MAX];
    char               v[CX_MAX];
    char               rec[CX_MAX];
    char               x[CX_MAX];
    char               ct[CX_MAX];
    char               elem[CX_MAX];
    char               init[CX_MAX * 3 + 64];
    strcpy(out, "0");
    if (g == 0) {
        spawn_program(em, n, out);
        return;
    }
    uint32_t d = ck->gnodes[g].def;
    em->spawns = 1;
    char word[SPAWN_WORD_MAX + 1];
    char wc[SPAWN_WORD_MAX + 3];
    int  named = roots_spawn_word(em, n, g, word);
    if (named < 0) {
        return;
    }
    uint32_t bindings = roots_bindings(em, n, g, word);
    snprintf(wc, sizeof wc, named ? "\"%s\"" : "(const char*)0", word);
    if (spawn_name_node(ck, n) != 0) {
        args = at(em, spawn_name_node(ck, n))->next;
    }
    uint32_t tag = root_tag(em, g);
    em->spawned[g] = 1;
    root_name(em, g, rn);
    uint32_t k = 0;
    char     vals[FN_PARAMS_MAX][CX_MAX];
    uint32_t pts[FN_PARAMS_MAX];
    for (uint32_t a = args, l = ty(em, ck->defs[d].type)->a; a != 0 && l != 0 && k < FN_PARAMS_MAX;
         a = at(em, a)->next, l = ty(em, l)->b, k++)
    {
        pts[k] = type_subst(ck, ty(em, l)->a, ck->gnodes[g].bindings);
        xemit(em, a, v);
        if (varsize(em, pts[k]) || !msg_bedrock_ok(em, pts[k], elem, 1)) {
            return; /* a variable-size one was reported by lang/roots.c */
        }
        coerce(em, v, ntype(em, a), pts[k], v);
        temp_init(em, pts[k], v, vals[k]);
    }
    temp_c(em, "struct g_xfer", NULL, x);
    eline(em, "%s.n = 0;", x);
    char r[CX_MAX];
    if (k == 0) {
        snprintf(init, sizeof init, "g_spawn(%u, %uu, %s, (void*)0, 0, &%s)", tag, bindings, wc, x);
        temp_init(em, TY_CELL, init, r);
        spawn_result(em, n, r, tag, NULL, NULL, 0, out);
        return;
    }
    args_struct(em, g, rn);
    snprintf(ct, sizeof ct, "struct g_args_%s", rn);
    temp_c(em, ct, NULL, rec);
    eline(em, "memset(&%s, 0, sizeof %s);", rec, rec);
    uint32_t i = 0;
    for (uint32_t a = args; a != 0 && i < k; a = at(em, a)->next, i++) {
        eline(em, "%s.p%u = %s;", rec, i, vals[i]);
        char addr[CX_MAX + 16];
        snprintf(addr, sizeof addr, "&%s.p%u", rec, i);
        out_check(em, pts[i], addr, "spawn: a link in an argument lands on no value of its type");
        if (has_handle(em->st, pts[i])) {
            eline(em, "if (!g_msg_out(%u, &%s.p%u, &%s)) {", msg_tag(em, pts[i]), rec, i, x);
            em->indent++;
            eline(em, "g_require_xfer_room();");
            emit_fail(em, "spawn: an argument's channel is closed here and cannot be passed on");
            eclose(em);
            consume(em, a); /* the cell holds it now */
        }
    }
    snprintf(
        init,
        sizeof init,
        "g_spawn(%u, %uu, %s, &%s, (int64_t)sizeof %s, &%s)",
        tag,
        bindings,
        wc,
        rec,
        rec,
        x);
    temp_init(em, TY_CELL, init, r);
    spawn_result(em, n, r, tag, rec, pts, k, out);
}

/* await t: opt T, or bool for a task without a result (lang/expr.c). A
 * fixed-size result is copied out of the finished frame's union, whose
 * first field it is, and the frame is freed; a variable-size one lives on
 * the root's stacks, so it is copied from there into dst, the opt on the
 * awaiter's own stack (lang/roots.c gave node stack_node one) or the
 * binding, before the frame and the stacks are released. */
static void await_fixed(struct emitter* em, uint32_t a, uint32_t rt, char* out) {
    uint32_t t = ntype(em, a);
    uint32_t elem = ty(em, t)->kind == TY_TASK ? ty(em, t)->a : TY_UNIT;
    char     h[CX_MAX];
    char     r[CX_MAX];
    char     init[CX_MAX * 2 + 64];
    char     resume[CX_MAX * 2 + 64];
    int      keep = tinfo_get(em->st, elem, 0)->tuple_parts != 0;
    xoperand(em, a, keep, h);
    if (elem == TY_UNIT) {
        snprintf(init, sizeof init, "g_await(%s, (void*)0, 0, 0)", h);
        temp_c(em, "int", init, r);
        snprintf(resume, sizeof resume, "g_await_resume(co, (void*)0, 0, 0)");
        park_glue(em, r, resume);
        snprintf(init, sizeof init, "(uint8_t)%s", r);
        temp_init(em, TY_BOOL, init, out);
        return;
    }
    temp_new(em, rt, out);
    eline(em, "memset(&%s, 0, sizeof %s);", out, out);
    snprintf(init, sizeof init, "g_await(%s, &%s.v, sizeof %s.v, %d)", h, out, out, keep);
    temp_c(em, "int", init, r);
    snprintf(resume, sizeof resume, "g_await_resume(co, &%s.v, sizeof %s.v, %d)", out, out, keep);
    park_glue(em, r, resume);
    eline(em, "%s.tag = (uint8_t)%s;", out, r);
    if (keep) {
        eline(em, "if (%s) {", r);
        em->indent++;
        char value[CX_MAX];
        snprintf(value, sizeof value, "%s.v", out);
        local_tuple_parts(em, frame_top(em), a, 0, elem, value);
        eline(em, "g_task_release(%s);", h);
        eclose(em);
    }
}

/* The park and resume of a variable-size await: r says Some or None, p
 * points at the result on the finished root's stacks while r is 1. */
static void await_var_park(struct emitter* em, uint32_t a, char* r, char* p, char* h) {
    uint32_t elem = ty(em, ntype(em, a))->a;
    char     cb[CX_MAX];
    char     init[CX_MAX * 2 + 64];
    xoperand(em, a, 1, h); /* release the same task even if the operand changes while parked */
    ctype(em, elem, cb);
    strcat(cb, "*");
    snprintf(init, sizeof init, "(%s)0", cb);
    temp_c(em, cb, init, p);
    snprintf(init, sizeof init, "g_await(%s, &%s, sizeof %s, 1)", h, p, p);
    temp_c(em, "int", init, r);
    snprintf(init, sizeof init, "g_await_resume(co, &%s, sizeof %s, 1)", p, p);
    park_glue(em, r, init);
}

/* The result at p copied into dst, a T*, and the task released. */
static void await_var_take(
    struct emitter* em, uint32_t elem, const char* dst, const char* p, const char* h) {
    copy_line(em, elem, dst, p);
    eline(em, "g_task_release(%s);", h);
}

/* await a as a value: the opt built on the temporary stack of stack_node. */
static void await_var(struct emitter* em, uint32_t a, uint32_t rt, uint32_t stack_node, char* out) {
    uint32_t elem = ty(em, ntype(em, a))->a;
    char     r[CX_MAX];
    char     p[CX_MAX];
    char     h[CX_MAX];
    char     cb[CX_MAX];
    char     k[CX_MAX];
    char     init[CX_MAX * 2];
    char     part[CX_MAX];
    if (!stack_expr(em, stack_node, k)) {
        check_error(em->ck, E_STACKS, "Stacks", "an awaited value has no stack");
        strcpy(out, "0");
        return;
    }
    await_var_park(em, a, r, p, h);
    ctype(em, rt, cb);
    stack_ptr(em, rt, k, STACK_HEADER, init);
    strcat(cb, "*");
    temp_c(em, cb, init, out);
    held_init(em, rt, out);
    eline(em, "memset(%s, 0, sizeof *%s);", out, out);
    eline(em, "%s->tag = (uint8_t)%s;", out, r);
    eline(em, "if (%s) {", r);
    em->indent++;
    snprintf(part, sizeof part, "(&%s->v)", out);
    await_var_take(em, elem, part, p, h);
    eclose(em);
}

static void await_one(struct emitter* em, uint32_t a, uint32_t rt, uint32_t stack_node, char* out) {
    uint32_t t = ntype(em, a);
    uint32_t elem = ty(em, t)->kind == TY_TASK ? ty(em, t)->a : TY_UNIT;
    if (ty(em, t)->kind == TY_CELL) {
        char h[CX_MAX], r[CX_MAX], init[CX_MAX * 2 + 64];
        xemit(em, a, h);
        temp_new(em, rt, out);
        eline(em, "memset(&%s, 0, sizeof %s);", out, out);
        snprintf(init, sizeof init, "g_await_cell(%s, &%s.v)", h, out);
        temp_c(em, "int", init, r);
        park_glue(em, r, "g_chan_resume(co)");
        eline(em, "%s.tag = (uint8_t)%s;", out, r);
    } else if (elem != TY_UNIT && varsize(em, elem)) {
        await_var(em, a, rt, stack_node, out);
    } else {
        await_fixed(em, a, rt, out);
    }
}

void xawait(struct emitter* em, uint32_t n, char* out) {
    uint32_t t = ntype(em, n);
    char     part[CX_MAX];
    if (t == TY_UNIT) {
        xemit(em, at(em, n)->a, part);
        eline(em, "if (g_loan_wait(%s)) {", part);
        em->indent++;
        suspend_point(em);
        eclose(em);
        out[0] = 0;
        return;
    }
    if (ty(em, t)->kind != TY_TUPLE) {
        await_one(em, at(em, n)->a, t, n, out);
        return;
    }
    /* await a, b: each in order; the tuple of their results */
    temp_new(em, t, out);
    uint32_t l = ty(em, t)->a;
    uint32_t i = 0;
    for (uint32_t a = at(em, n)->a; a != 0 && l != 0; a = at(em, a)->next, l = ty(em, l)->b, i++) {
        await_one(em, a, ty(em, l)->a, a, part);
        eline(em, "%s.r%u = %s;", out, i, part);
    }
}

/* ---- channels ---------------------------------------------------------------- */

/* The size of a value in flight, for the runtime's copy: a fixed-size
 * value's C size, a variable-size one's g_size, into a temporary. */
static void value_size(struct emitter* em, uint32_t elem, const char* v, char* out) {
    char init[CX_MAX * 2];
    if (varsize(em, elem)) {
        size_expr(em, elem, v, init);
    } else {
        snprintf(init, sizeof init, "(int64_t)sizeof %s", v);
    }
    temp_init(em, TY_INT, init, out);
}

/* The channel owns this snapshot through a park or a retry of select. */
static void send_slot(
    struct emitter* em,
    uint32_t        site,
    uint32_t        elem,
    uint32_t        actual,
    const char*     val,
    char*           slot,
    char*           size,
    const char*     why) {
    char k[CX_MAX], cb[CX_MAX], init[CX_MAX * 2 + 32];
    if (!stack_expr(em, site, k)) {
        snprintf(slot, CX_MAX, "%s", val);
        value_size(em, elem, slot, size);
        out_check(em, elem, slot, why);
        return;
    }
    snprintf(init, sizeof init, "g_stack(%s, 1)", k);
    ctype(em, elem, cb);
    strcat(cb, "*");
    temp_c(em, cb, init, slot);
    if (slice_message(em->st, elem)) {
        temp_new(em, TY_INT, size);
        pack_message(em, elem, slot, val, size, why);
        eline(em, "if (%s < 0) G_FAIL(\"message larger than SYS_MSG_MAX\\n\");", size);
        return;
    }
    if (actual != elem && ty(em, elem)->kind == TY_OPT) {
        /* The implicit Some needs its own header ahead of the payload. */
        char part[CX_MAX + 8];
        eline(em, "memset(%s, 0, sizeof *%s);", slot, slot);
        eline(em, "%s->tag = 1;", slot);
        snprintf(part, sizeof part, "(&%s->v)", slot);
        copy_line(em, actual, part, val);
    } else {
        copy_line(em, elem, slot, val);
    }
    value_size(em, elem, slot, size);
    out_check(em, elem, slot, why);
}

/* channel T, channel T n: a channel of the cell's table and its two
 * handles, the wchan first (lang.md 4); its values are T's C size each, or a
 * byte queue when T is variable-size (elem 0, lang/crt.c), and its record
 * keeps T's tag in the message table, for the day a handle of it leaves the
 * cell (lang/crtbedrock.c). The count is a literal or a constant (lang/call.c),
 * 0 for the unbuffered one. */
void xchannel(struct emitter* em, uint32_t n, char* out) {
    uint32_t t = ntype(em, n);
    uint32_t elem = TY_ERR;
    uint32_t count = channel_depth(em->ck, n);
    int      bedrock = !place_private(em->st, n);
    char     cb[CX_MAX];
    char     init[CX_MAX + 64];
    char     h[CX_MAX];
    if (ty(em, t)->kind == TY_TUPLE) {
        elem = ty(em, ty(em, ty(em, t)->a)->a)->a; /* the wchan's element */
    }
    if (elem == TY_ERR) {
        strcpy(out, "0"); /* reported by the checker */
        return;
    }
    if (varsize(em, elem)) {
        snprintf(init, sizeof init, "g_chan_new(0, %u, %u, %d)", count, msg_tag(em, elem), bedrock);
    } else {
        snprintf(
            init,
            sizeof init,
            "g_chan_new((int64_t)sizeof(%s), %u, %u, %d)",
            ctype(em, elem, cb),
            count,
            msg_tag(em, elem),
            bedrock);
    }
    temp_init(em, TY_INT, init, h);
    temp_new(em, t, out);
    eline(em, "%s.r0 = %s;", out, h);
    eline(em, "%s.r1 = %s;", out, h);
}

/* ---- a send whose next step is a recv ------------------------------------- */

/* Whether evaluating n only reads, and cannot end the cell: a literal of
 * an integer or a bool, or a local. */
static int read_leaf(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    if (e->kind == N_INT || e->kind == N_BOOL) {
        return 1;
    }
    return e->kind == N_NAME && e->a == 0 && tok_kind(em, e->tok) != T_UPPER
        && bind_find(em, e->tok) != 0;
}

/* The operators that evaluate both operands, the left first. */
static int both_operands(uint8_t op) {
    switch (op) {
        case T_PLUS:
        case T_MINUS:
        case T_STAR:
        case T_SLASH:
        case T_PERCENT:
        case T_EQEQ:
        case T_NE:
        case T_LT:
        case T_LE:
        case T_GT:
        case T_GE:
        case T_BAR:
        case T_AMP:
        case T_CARET:
        case T_SHL:
        case T_SHR:     return 1;
        default:        return 0;
    }
}

/* The rchan of the recv that the statement or expression n begins with,
 * where whatever is evaluated before it is a read_leaf and the recv runs
 * whenever n does; else 0. The rchan is a local whose values are of a
 * fixed size, so that nothing is built for it before the recv (vemit_co). */
static uint32_t recv_first(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    /* Bound: the walk descends the operands, which the parser bounded in
     * depth. */
    switch (e->kind) {
        case N_PREFIX: return tok_kind(em, e->tok) == T_TRY ? recv_first(em, e->a) : 0;
        case N_UNARY:  return recv_first(em, e->a);
        case N_BINARY:
            if (!both_operands(tok_kind(em, e->tok))) {
                return 0;
            }
            return read_leaf(em, e->a) ? recv_first(em, e->b) : recv_first(em, e->a);
        case N_LET: return recv_first(em, e->b);
        case N_ASSIGN:
            return at(em, e->a)->kind == N_NAME && read_leaf(em, e->a) ? recv_first(em, e->b) : 0;
        case N_ASSERT: return recv_first(em, e->a);
        case N_CALL:   {
            uint32_t c = e->b;
            if (!is_builtin_call(em, n, "recv") || c == 0 || at(em, c)->next != 0
                || at(em, c)->kind != N_NAME || !read_leaf(em, c))
            {
                return 0;
            }
            uint32_t ct = ntype(em, c);
            if (ty(em, ct)->kind != TY_RCHAN || varsize(em, ty(em, ct)->a)) {
                return 0;
            }
            return c;
        }
        default: return 0;
    }
}

/* A send whose next step is a recv (docs/lang.md 4, "Channels across cells"): the
 * statement s is a send under try (or bare, which the checker refuses
 * today: a discarded bool is E013), and either the statement after
 * it begins with a recv (recv_first), or s ends the body of a for v in r
 * whose next turn receives from r, nothing in the body or v holding a
 * handle that the end of the turn would drop. Then xsend calls g_send_then
 * with the recv's rchan, unless a data stack would be given back between
 * the two (stack_between), so that across cells the send can ride with the
 * WAIT of the recv (lang/crtbedrock/send.c g_bedrock_then): between the send's true
 * and the recv the coroutine only reads, so a cell that sleeps in the
 * send sleeps where the recv would have. The send's false skips the
 * sleep, Bedrock's WAIT answering at once behind a refused send. */
void send_then(struct emitter* em, uint32_t block, uint32_t s, int last) {
    em->then_send = 0;
    em->then_turn = 0;
    if (em->co_root == 0) {
        return;
    }
    const struct node* e = at(em, s);
    uint32_t           v = e->kind == N_PREFIX && tok_kind(em, e->tok) == T_TRY ? e->a : s;
    if (!is_builtin_call(em, v, "send")) {
        return;
    }
    if (!last) {
        uint32_t c = e->next != 0 ? recv_first(em, e->next) : 0;
        if (c != 0) {
            xemit(em, c, em->then_recv);
            em->then_send = v;
        }
    } else if (block != 0 && block == em->chan_body) {
        snprintf(em->then_recv, sizeof em->then_recv, "%s", em->chan_recv);
        em->then_send = v;
        em->then_turn = 1 + em->chan_mark;
    }
}

/* Whether a data stack is given back between the send em->then_send
 * names and its recv, asked where the send's call is written, its value
 * emitted: a stack this statement's operands finished with, idle once the
 * statement ends, or, when the send ends a turn of for v in r, the stack
 * of a buffer the turn bound, idle at the turn's end (lang/cexpr.c
 * buffer_drops). A cell that slept in the send would sleep with those
 * pages not yet offered to Bedrock, which takes an idle stack's pages from a
 * stopped cell when its share needs the room (bedrock/cell.c cell_share_fits);
 * the send unridden offers them before the recv's WAIT. The first check
 * never fires today: a buffer is bound by a statement of a block, which
 * send_then passes, and that unmarks the send whose operand the block
 * is. It is kept so that the ride does not rest on that. */
static int stack_between(struct emitter* em) {
    if (em->statement != NULL && em->statement->slots != 0) {
        return 1;
    }
    if (em->then_turn != 0) {
        for (uint32_t i = em->then_turn - 1; i < em->bind_count; i++) { /* Bound: EBINDS_MAX */
            if (em->binds[i].buffer != 0) {
                return 1;
            }
        }
    }
    return 0;
}

/* The call of a send of the value at addr, size sz, on c: g_send_then
 * where n is the send em->then_send names and no stack is given back
 * before its recv (stack_between), else g_send. */
static void send_call(
    struct emitter* em,
    uint32_t        n,
    bool            loans,
    const char*     c,
    const char*     addr,
    const char*     sz,
    char*           out,
    size_t          cap) {
    bool ride = n != 0 && n == em->then_send && !stack_between(em);
    if (loans) {
        snprintf(out, cap, "g_send_lent(%s, %s, %s, %s)", c, addr, sz, ride ? em->then_recv : "0");
    } else if (ride) {
        snprintf(out, cap, "g_send_then(%s, %s, %s, %s)", c, addr, sz, em->then_recv);
    } else {
        snprintf(out, cap, "g_send(%s, %s, %s)", c, addr, sz);
    }
}

/* send w v -> bool: the value in a temporary of the element type, or the
 * pointer to a variable-size one, which the channel keeps while the sender
 * waits for a receiver; the channel holds its handles from here, and a
 * value not sent (false: no receiver is left) drops them. Across cells the
 * runtime zeroes the fields of the handles Bedrock took (lang/crtbedrock.c), so the
 * drop after a false finds only what never left. */
void xsend(struct emitter* em, uint32_t n, char* out, int post) {
    uint32_t ch = at(em, n)->b;
    uint32_t v = at(em, ch)->next;
    uint32_t ct = ntype(em, ch);
    uint32_t elem = ty(em, ct)->kind == TY_WCHAN ? ty(em, ct)->a : TY_ERR;
    char     c[CX_MAX];
    char     val[CX_MAX];
    char     slot[CX_MAX];
    char     sz[CX_MAX];
    char     r[CX_MAX];
    char     init[CX_MAX * 3 + 32];
    strcpy(out, "0");
    if (elem == TY_ERR) {
        return;
    }
    xoperand(em, ch, may_run(em, v), c);
    bool outer = em->lending;
    em->lending = false;
    xemit(em, v, val);
    bool loans = em->lending;
    em->lending = outer;
    /* A loan uses Bedrock even within a cell. Its entire message must cross. */
    if (loans && !msg_bedrock_ok(em, elem, sz, 1))
        return;
    const char* why = "send: a link in the value lands on no value of its type";
    if (varsize(em, elem)) {
        send_slot(em, n, elem, ntype(em, v), val, slot, sz, why);
    } else {
        coerce(em, val, ntype(em, v), elem, val);
        temp_init(em, elem, val, slot);
        value_size(em, elem, slot, sz);
    }
    char addr[CX_MAX + 1];
    snprintf(addr, sizeof addr, "%s%s", varsize(em, elem) ? "" : "&", slot);
    if (!varsize(em, elem))
        out_check(em, elem, addr, why);
    if (post) {
        snprintf(init, sizeof init, "g_chan_post(%s, %s, %s)", c, addr, sz);
    } else {
        send_call(em, n, loans, c, addr, sz, init, sizeof init);
    }
    consume(em, v);
    temp_c(em, "int", init, r);
    if (!post)
        park_glue(em, r, "g_send_resume(co)");
    if (has_handle(em->st, elem)) {
        eline(em, "if (%s == 0) {", r);
        em->indent++;
        handle_drop(em, elem, slot, varsize(em, elem));
        eclose(em);
    }
    snprintf(init, sizeof init, "(uint8_t)%s", r);
    temp_init(em, TY_BOOL, init, out);
}

/* recv r -> opt T of a fixed-size T: the value straight into the opt's
 * slot in the frame, whose address the channel keeps while the receiver
 * waits. A variable-size T goes through vemit_co, into the binding. */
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

/* A recv parked with dst as where the value goes: r says Some or None. */
static void recv_into(struct emitter* em, uint32_t call, const char* dst, char* r) {
    char c[CX_MAX];
    char init[CX_MAX * 2 + 32];
    xemit(em, at(em, call)->b, c);
    snprintf(init, sizeof init, "g_recv(%s, %s)", c, dst);
    temp_c(em, "int", init, r);
    park_glue(em, r, "g_recv_resume(co)");
}

int vemit_co(struct emitter* em, uint32_t n, const char* dst, uint32_t want) {
    const struct node* e = at(em, n);
    int                try = e->kind == N_PREFIX && tok_kind(em, e->tok) == T_TRY;
    uint32_t           m = try ? e->a : n;
    char               r[CX_MAX];
    char               p[CX_MAX];
    char               h[CX_MAX];
    char               part[CX_MAX];
    if (!varsize(em, want)) {
        return 0;
    }
    if (is_builtin_call(em, m, "recv")) {
        if (try) {
            /* try recv r into the binding of T: the value lands there */
            recv_into(em, m, dst, r);
            eline(em, "if (%s == 0) {", r);
            em->indent++;
            try_fail(em, m);
            eclose(em);
            return 1;
        }
        if (ty(em, want)->kind != TY_OPT) {
            return 0;
        }
        eline(em, "memset(%s, 0, sizeof *%s);", dst, dst);
        snprintf(part, sizeof part, "(&%s->v)", dst);
        recv_into(em, m, part, r);
        eline(em, "%s->tag = (uint8_t)%s;", dst, r);
        return 1;
    }
    if (at(em, m)->kind != N_AWAIT || at(em, at(em, m)->a)->next != 0) {
        return 0;
    }
    uint32_t a = at(em, m)->a;
    uint32_t elem = ty(em, ntype(em, a))->kind == TY_TASK ? ty(em, ntype(em, a))->a : TY_ERR;
    if (elem == TY_ERR || !varsize(em, elem)) {
        return 0;
    }
    await_var_park(em, a, r, p, h);
    if (try) {
        eline(em, "if (%s == 0) {", r);
        em->indent++;
        try_fail(em, m);
        eclose(em);
        await_var_take(em, elem, dst, p, h);
        return 1;
    }
    eline(em, "memset(%s, 0, sizeof *%s);", dst, dst);
    eline(em, "%s->tag = (uint8_t)%s;", dst, r);
    eline(em, "if (%s) {", r);
    em->indent++;
    snprintf(part, sizeof part, "(&%s->v)", dst);
    await_var_take(em, elem, part, p, h);
    eclose(em);
    return 1;
}

/* clone h: a second handle with the same right; the count goes up. Of a
 * Memory capability: CAP_CLONE with READ, a handle of Bedrock's that reads and
 * never writes (docs/mailbox.md 5). A refusal, including an attempt to
 * clone a borrowed capability, ends the cell with a message. */
void xclone(struct emitter* em, uint32_t n, char* out) {
    uint32_t h = at(em, n)->b;
    uint32_t t = ntype(em, n);
    char     v[CX_MAX];
    char     init[CX_MAX + 96];
    xemit(em, h, v);
    if (ty(em, t)->kind == TY_CAP) {
        snprintf(
            init,
            sizeof init,
            "hcall(SYS_OP_CAP_CLONE, (uint64_t)%s, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE, 0, 0, 0, "
            "0)",
            v);
        temp_init(em, t, init, out);
        eline(em, "if (%s == SYS_E_RIGHTS) {", out);
        em->indent++;
        eline(
            em,
            "%s = hcall(SYS_OP_CAP_CLONE, (uint64_t)%s, SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE, 0, "
            "0, 0, 0);",
            out,
            v);
        eclose(em);
        eline(em, "if (%s <= 0) {", out);
        em->indent++;
        emit_fail(em, "clone failed");
        eclose(em);
        return;
    }
    snprintf(
        init,
        sizeof init,
        "%s(%s)",
        ty(em, t)->kind == TY_WCHAN ? "g_wchan_clone" : "g_rchan_clone",
        v);
    temp_init(em, t, init, out);
}

/* drop h of a wchan, rchan or task: the early drop, after which the binding is
 * dead and its scope's exit drops nothing. */
void xdrop(struct emitter* em, uint32_t n) {
    uint32_t h = at(em, n)->b;
    uint32_t t = ntype(em, h);
    char     v[CX_MAX];
    xemit(em, h, v);
    handle_drop(em, t, v, varsize(em, t));
    consume(em, h);
}

/* The failed try of a send or recv says which: a send fails on a closed
 * channel, or when the sender was canceled and would have waited; a recv
 * on a closed and drained one, or canceled likewise. A memcreate's and a
 * map's say that Bedrock refused. */
void try_fail(struct emitter* em, uint32_t v) {
    const char* op = NULL;
    /* the builtins, not a function of the program named as one */
    if (is_builtin_call(em, v, "send")) {
        op = "send";
    } else if (is_builtin_call(em, v, "recv")) {
        op = "recv";
    }
    if (is_builtin_call(em, v, "memcreate")) {
        emit_fail(em, "memcreate failed");
        return;
    }
    if (at(em, v)->kind == N_PREFIX && tok_kind(em, at(em, v)->tok) == T_SPAWN
        && (at(em, v)->flags & NF_SPAWN_KIND) != NF_SPAWN_CORO)
    {
        char     f[DEF_STR_MAX];
        char     what[DEF_STR_MAX + 96];
        uint32_t g = em->ck->ninst[v];
        if (!g) {
            emit_fail(
                em,
                "spawn prog failed: Bedrock refused the program, its boot type or grant, the name, "
                "bindings or data spaces");
            return;
        }
        snprintf(
            what,
            sizeof what,
            g != 0 && em->named[g]
                ? "spawn cell %s failed: its name, heap or store is busy"
                : "spawn cell %s failed: the replicator writes the binary's heap or store",
            g != 0 ? def_str(em->ck, em->ck->gnodes[g].def, f) : "");
        emit_fail(em, what);
        return;
    }
    if (is_builtin_call(em, v, "map")) {
        emit_fail(em, "map failed");
        return;
    }
    if (is_builtin_call(em, v, "std.display.info")) {
        emit_fail(em, "std.display.info failed");
        return;
    }
    if (is_builtin_call(em, v, "std.display.map")) {
        emit_fail(em, "std.display.map failed");
        return;
    }
    if (is_builtin_call(em, v, "std.display.present")) {
        emit_fail(em, "std.display.present failed");
        return;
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
    if (strcmp(op, "send") == 0) {
        /* across cells a send is false for two more reasons (lang/crtbedrock.c) */
        eline(em, "if (co->refused == G_NO_ROOM) {");
        em->indent++;
        emit_fail(em, "send across cells: no room for the message or another pending send");
        eclose(em);
        eline(em, "if (co->refused == G_NO_WAY) {");
        em->indent++;
        emit_fail(em, "send of a value Bedrock will not carry on this channel");
        eclose(em);
    }
    snprintf(what, sizeof what, "%s on a closed channel", op);
    emit_fail(em, what);
}

/* Whether the end of a turn of a for v in r over the body block goes
 * from its last statement to the next turn's recv with nothing between
 * that acts (send_then): v and the body's own bindings hold no handle to
 * drop, and v is of a fixed size. The stacks of the buffers a turn binds
 * are known only once they are bound: stack_between asks at the send. */
static int turn_ends_in_recv(struct emitter* em, uint32_t block, uint32_t elem) {
    if (varsize(em, elem) || has_handle(em->st, elem)) {
        return 0;
    }
    for (uint32_t s = at(em, block)->b; s != 0; s = at(em, s)->next) { /* Bound: the body */
        if (at(em, s)->kind == N_LET && has_handle(em->st, ntype(em, at(em, s)->b))) {
            return 0;
        }
    }
    return 1;
}

/* for v in r { }: a recv at the head of each turn until None (lang.md 4);
 * break and continue are the C loop's. A variable-size v is received onto
 * its own stack. */
void emit_for_chan(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    uint32_t           mark = scope_mark(em);
    uint32_t           ct = ntype(em, e->a);
    uint32_t           elem = ty(em, ct)->kind == TY_RCHAN ? ty(em, ct)->a : TY_ERR;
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
    em->loop_marks[em->loops] = mark;
    em->loop_statement[em->loops] = em->statement;
    eline(em, "for (;;) {");
    em->indent++;
    uint32_t body_mark = scope_mark(em);
    if (varsize(em, elem)) {
        declare_stack_local(
            em,
            e->tok,
            NULL,
            elem,
            n,
            is_holder(em->st, elem) ? STACK_HEADER : STACK_DEFERRED,
            slot);
        held_init(em, elem, slot);
        snprintf(init, sizeof init, "g_recv(%s, %s)", c, slot);
    } else {
        temp_new(em, elem, slot);
        snprintf(init, sizeof init, "g_recv(%s, &%s)", c, slot);
    }
    temp_c(em, "int", init, r);
    park_glue(em, r, "g_recv_resume(co)");
    eline(em, "if (%s == 0) {", r);
    em->indent++;
    eline(em, "break;");
    eclose(em);
    if (!varsize(em, elem)) {
        em->bind_node = n;
        declare_local(em, e->tok, NULL, elem, slot, 0);
    }
    em->loops++;
    uint32_t chan_body = em->chan_body;
    char     chan_recv[CX_MAX];
    snprintf(chan_recv, sizeof chan_recv, "%s", em->chan_recv);
    uint32_t chan_mark = em->chan_mark;
    em->chan_body = turn_ends_in_recv(em, e->b, elem) ? e->b : 0;
    em->chan_mark = body_mark;
    snprintf(em->chan_recv, sizeof em->chan_recv, "%s", c);
    emit_stmts(em, e->b, NULL, 0, 0);
    em->chan_body = chan_body;
    em->chan_mark = chan_mark;
    snprintf(em->chan_recv, sizeof em->chan_recv, "%s", chan_recv);
    em->loops--;
    handle_drops(em, body_mark); /* v's handles, each turn */
    scope_release(em, mark);
    eclose(em);
}

/* ---- select ------------------------------------------------------------------- */

/* select { recv a v => e; send b x ok => e; until t => e; default => e; }: every
 * channel, every sent value and the deadline evaluated first, in order;
 * then the first case ready in source order runs, or default, or the
 * coroutine parks on every case's channel until one completes or the clock
 * reaches the deadline (lang.md 4). The until case is on no channel: its
 * number is the count of the cases that are, which is what the runtime
 * says of a select woken by the clock (lang/crt.c g_timers), and default's
 * is the one after. A channel closing wakes it to
 * try again. Disabled cases keep their index but have no queue. The
 * bodies are an if chain after the choice, so break and continue inside
 * them reach the enclosing loop. A value offered by a send case that did
 * not succeed drops its handles. Each send case's value is
 * checked as send checks one (lang/cmsg.c out_check) where it is
 * evaluated, whichever case runs, so that a dangling link ends the cell
 * whatever the other cases do. */
static const char sel_link[] =
    "select: a link in a send case's value lands on no value of its type";

static int case_until(const struct emitter* em, const struct node* cs) {
    return cs->a != 0 && tok_is(em->ck, cs->tok, "until");
}

void emit_select(struct emitter* em, uint32_t n, const char* dest, uint32_t want) {
    const struct node* e = at(em, n);
    uint32_t           count = 0;
    uint32_t           ndef = 0;
    int                has_default = 0;
    char               chans[FN_PARAMS_MAX][CX_MAX];
    char               vals[FN_PARAMS_MAX][CX_MAX];
    char               sizes[FN_PARAMS_MAX][CX_MAX];
    char               f[CX_MAX];
    uint32_t           offers = scope_mark(em);
    uint32_t           owners[FN_PARAMS_MAX] = { 0 };
    char               until[CX_MAX * 2 + 32];
    char               ok[CX_MAX] = { 0 };
    char               init[CX_MAX * 3 + 48];
    for (uint32_t c = e->a; c != 0; c = at(em, c)->next) {
        const struct node* cs = at(em, c);
        if (cs->a == 0) {
            has_default = 1;
            continue;
        }
        if (case_until(em, cs)) {
            char t[CX_MAX];
            xemit(em, cs->a, t);
            uint32_t dt = ntype(em, cs->a);
            char     deadline[CX_MAX];
            if (dt == TY_NEVER) {
                strcpy(until, "0");
                continue;
            }
            temp_init(em, dt, t, deadline);
            if (ty(em, dt)->kind == TY_OPT)
                snprintf(until, sizeof until, "%s.tag && g_sel_until(%s.v)", deadline, deadline);
            else
                snprintf(until, sizeof until, "g_sel_until(%s)", deadline);
            continue;
        }
        if (count == FN_PARAMS_MAX) {
            check_error(em->ck, 4, "Limit", "more than %u cases", FN_PARAMS_MAX);
            return;
        }
        uint32_t ct = ntype(em, cs->a);
        int      recv = cs->b == 0;
        int      optional = ty(em, ct)->kind == TY_OPT;
        char     v[CX_MAX];
        xemit(em, cs->a, v);
        if (optional) {
            char endpoint[CX_MAX];
            temp_init(em, ct, v, endpoint);
            ct = ty(em, ct)->a;
            snprintf(init, sizeof init, "%s.tag ? %s.v : 0", endpoint, endpoint);
            temp_init(em, ct, init, chans[count]);
        } else {
            temp_init(em, ct, v, chans[count]);
        }
        uint32_t elem = recv ? ntype(em, cs->d) : ty(em, ct)->a;
        uint32_t skip = 0;
        if (!recv) {
            if (!ok[0])
                temp_init(em, TY_BOOL, "1", ok);
            if (optional) {
                /* Jump over preparation in the same C scope. Even a select
                 * with default (no coroutine frame) needs the offer live. */
                skip = label_new(em);
                eline(em, "if (!%s) goto disabled%u;", chans[count], skip);
            }
        }
        int diverges = !recv && ntype(em, cs->b) == TY_NEVER;
        if (diverges) {
            eline(em, "(void)%s;", chans[count]);
            xemit(em, cs->b, v);
        } else if (recv && varsize(em, elem)) {
            /* the case's binding, on its own stack: the value lands there */
            char cb[CX_MAX];
            char k[CX_MAX];
            if (!stack_expr(em, cs->d, k)) {
                check_error(em->ck, E_STACKS, "Stacks", "a received value has no stack");
                return;
            }
            ctype(em, elem, cb);
            stack_ptr(em, elem, k, is_holder(em->st, elem) ? STACK_HEADER : STACK_DEFERRED, init);
            strcat(cb, "*");
            temp_c(em, cb, init, vals[count]);
            held_init(em, elem, vals[count]);
        } else if (recv) {
            temp_new(em, elem, vals[count]);
        } else if (varsize(em, elem)) {
            xemit(em, cs->b, v);
            send_slot(em, c, elem, ntype(em, cs->b), v, vals[count], sizes[count], sel_link);
            consume(em, cs->b);
        } else {
            char addr[CX_MAX + 1];
            xemit(em, cs->b, v);
            coerce(em, v, ntype(em, cs->b), elem, v);
            temp_init(em, elem, v, vals[count]);
            value_size(em, elem, vals[count], sizes[count]);
            snprintf(addr, sizeof addr, "&%s", vals[count]);
            out_check(em, elem, addr, sel_link);
            consume(em, cs->b);
        }
        if (skip)
            eline(em, "disabled%u: ;", skip);
        /* An early exit in a later operand must also drop prepared offers. */
        if (!recv && !diverges && has_handle(em->st, elem)) {
            struct ebind* offer = bind_local(em, 0, "", elem, vals[count]);
            owners[count] = em->bind_count;
            snprintf(init, sizeof init, "!%s", chans[count]);
            temp_init(em, TY_BOOL, optional ? init : "0", offer->mflag);
        }
        if (recv) {
            const char* v = vals[count];
            if (varsize(em, elem)) {
                eline(em, "memset(%s, 0, sizeof *%s);", v, v);
            } else {
                eline(em, "memset(&%s, 0, sizeof %s);", v, v);
            }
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
        if (case_until(em, cs)) {
            eline(em, "if (%s < 0 && %s) {", f, until);
            em->indent++;
            eline(em, "%s = %u;", f, ndef);
            eclose(em);
            continue;
        }
        /* A diverging offer can reach the choice only when disabled. */
        if (cs->b && ntype(em, cs->b) == TY_NEVER) {
            eline(em, "if (%s < 0) g_register(0, NULL, 0, 0);", f);
            count++;
            continue;
        }
        uint32_t ct = ntype(em, cs->a);
        if (ty(em, ct)->kind == TY_OPT) {
            ct = ty(em, ct)->a;
            eline(em, "if (%s < 0 && !%s) g_register(0, NULL, 0, 0); else", f, chans[count]);
        }
        if (ty(em, ct)->kind == TY_CELL) {
            eline(
                em,
                "if (%s < 0 && g_sel_cell(%s, &%s.v, &%s.tag)) {",
                f,
                chans[count],
                vals[count],
                vals[count]);
        } else if (cs->b == 0) {
            const char* op = varsize(em, ntype(em, cs->d)) ? "->" : ".";
            eline(
                em,
                "if (%s < 0 && g_sel_recv(%s, &%s%sv, %d, &%s%stag)) {",
                f,
                chans[count],
                vals[count],
                op,
                has_default || cs->next != 0,
                vals[count],
                op);
        } else {
            eline(
                em,
                "if (%s < 0 && g_sel_send(%s, %s%s, %s, &%s)) {",
                f,
                chans[count],
                varsize(em, ty(em, ct)->a) ? "" : "&",
                vals[count],
                sizes[count],
                ok);
        }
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
        eline(em, "%s = %u;", f, ndef + 1);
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
    /* Only a successful send transferred its offer. */
    for (uint32_t j = 0; j < count; j++) {
        if (owners[j]) {
            const struct ebind* offer = &em->binds[owners[j] - 1];
            eline(em, "if (%s == %u && %s) %s = 1;", f, j, ok, offer->mflag);
        }
    }
    handle_drops(em, offers);
    scope_release(em, offers);
    count = 0;
    uint32_t i = 0;
    for (uint32_t c = e->a; c != 0; c = at(em, c)->next, i++) {
        const struct node* cs = at(em, c);
        uint32_t           mark = scope_mark(em);
        uint32_t           k = cs->a == 0 ? ndef + 1 : case_until(em, cs) ? ndef : count;
        eline(em, "%sif (%s == %u) {", i == 0 ? "" : "} else ", f, k);
        em->indent++;
        if (cs->a != 0 && !case_until(em, cs)) {
            uint32_t    t = ntype(em, cs->d);
            const char* value = cs->b == 0 ? vals[count] : ok;
            if (varsize(em, t)) {
                bind_local(em, at(em, cs->d)->tok, NULL, t, value);
                flag_declare(em, em->bind_count - 1);
            } else {
                em->bind_node = cs->d;
                declare_local(em, at(em, cs->d)->tok, NULL, t, value, 0);
            }
            count++;
        }
        semit(em, cs->c, dest, want);
        scope_end(em, mark, cs->c, dest, want);
        em->indent--;
    }
    eline(em, "%s{", i == 0 ? "" : "} else ");
    em->indent++;
    emit_fail(em, "no case");
    eclose(em);
}
