/* lang/cstack.c: the variable-size values of the Garden app language on
 * their data stacks (docs/lang.md 3, docs/stacks.md; docs/lang_plan.md A5).
 * lang/stacks.c gave every variable-size local, parameter copied in and
 * temporary a stack of its own while it is live, so the one value on a
 * stack is at the stack's base and is always on top: its C variable is a
 * pointer to the base, a growable value grows by writing past its length
 * and adding one. The runtime maps a missing page on first touch. The next
 * value on the stack starts at the base again.
 *
 * Decision: the tops are kept nowhere. With one value per stack, a stack's
 * top is the end of its value, computed from the value's length when push
 * or trim needs it (g_size_T), so there is neither a static per stack nor
 * an array to keep in step with the values. A dead coroutine buffer offers
 * its mapped pages for reclaim. Explicit trim revokes the tail.
 *
 * Here: a value built where it goes (vemit: a construction field by field,
 * a place by a copy, a branch form by building in each branch), a new value
 * in a value position built on the temporary stack lang/roots.c gave the
 * node (xnew), the empty value, the copies, push, trim, map, and the links
 * (an offset from the field's own address, lang.md 2). */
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

static uint8_t tok_kind(const struct emitter* em, uint32_t tok) {
    return em->ck->u->toks[tok].kind;
}

static int is_link_type(const struct emitter* em, uint32_t t) {
    const struct type* x = ty(em, t);
    if (x->kind == TY_OPT) {
        x = ty(em, x->a);
    }
    return x->kind == TY_LINK;
}

/* ---- sizes, copies, stacks ------------------------------------------------- */

void size_expr(struct emitter* em, uint32_t t, const char* p, char* out) {
    char tn[CX_MAX];
    tname(em, t, tn);
    if (strlen(p) + strlen(tn) + 12 > CX_MAX) {
        char cb[CX_MAX];
        char tp[CX_MAX];
        ctype(em, t, cb);
        strcat(cb, "*");
        temp_c(em, cb, p, tp);
        snprintf(out, CX_MAX, "g_size_%s(%s)", tn, tp);
        return;
    }
    snprintf(out, CX_MAX, "g_size_%s(%s)", tn, p);
}

void copy_line(struct emitter* em, uint32_t t, const char* dst, const char* src) {
    char sz[CX_MAX];
    if (is_holder(em->st, t)) {
        /* the record and its live elements (lang/emit.c holder_fns) */
        eline(em, "g_hcopy_%s(%s, %s);", tname(em, t, sz), dst, src);
        return;
    }
    size_expr(em, t, src, sz);
    eline(em, "g_copy(%s, %s, %s);", dst, src, sz);
}

void stack_ptr(struct emitter* em, uint32_t t, const char* k, enum stack_use use, char* out) {
    char cb[CX_MAX];
    ctype(em, t, cb);
    if (use == STACK_BUFFER) {
        snprintf(out, CX_MAX, "(%s*)g_buffer(%s)", cb, k);
        return;
    }
    snprintf(
        out,
        CX_MAX,
        "(%s*)%s(%s, %d)",
        cb,
        is_holder(em->st, t) ? "G_HELD" : "g_stack",
        k,
        use == STACK_HEADER);
}

void held_init(struct emitter* em, uint32_t t, const char* p) {
    if (!is_holder(em->st, t)) {
        return;
    }
    if (ty(em, t)->kind == TY_VEC) {
        eline(em, "g_held_init(%s, (uint64_t)(uintptr_t)%s - 8 + G_HELD_SPLIT);", p, p);
        return;
    }
    eline(em, "g_held_init(%s, (uint64_t)(uintptr_t)(%s + 1));", p, p);
}

static void tuple_field_copy(struct emitter* em, uint32_t t, const char* value, const char* k) {
    char init[CX_MAX], cb[CX_MAX], dst[CX_MAX];
    stack_ptr(em, t, k, STACK_HEADER, init);
    ctype(em, t, cb);
    strcat(cb, "*");
    temp_c(em, cb, init, dst);
    eline(em, "if (%s != %s) {", dst, value);
    em->indent++;
    held_init(em, t, dst);
    copy_line(em, t, dst, value);
    eline(em, "%s = %s;", value, dst);
    eclose(em);
}

/* The pointers of an owned tuple header name its field stacks even under
 * None. A write through a reference can thus find the same destination
 * as a named assignment. Only a present field touches the backing. */
static void tuple_leaf(
    struct emitter* em,
    const char*     base,
    uint32_t        t,
    const char*     value,
    const char*     home,
    uint64_t*       slots,
    const char*     present) {
    char k[CX_MAX], cb[CX_MAX];
    if (home) {
        snprintf(k, sizeof k, "((uintptr_t)%s - SYS_DATA_STACK_VA) / SYS_DATA_STACK_STRIDE", home);
    } else {
        if (!*slots) {
            check_error(em->ck, E_STACKS, "Stacks", "tuple field has no stack");
            return;
        }
        uint32_t n = (uint32_t)__builtin_ctzll(*slots);
        *slots &= *slots - 1;
        snprintf(k, sizeof k, "%s + %u", base, n);
    }
    if (present) {
        eline(em, "if (%s) {", present);
        em->indent++;
    }
    tuple_field_copy(em, t, value, k);
    if (present) {
        eclose(em);
        eline(em, "else {");
        em->indent++;
        if (home) {
            eline(em, "%s = %s;", value, home);
        } else {
            ctype(em, t, cb);
            strcat(cb, "*");
            eline(
                em,
                "%s = (%s)((uint8_t*)cell_stack_base(%s) + %u);",
                value,
                cb,
                k,
                is_holder(em->st, t) ? 8u : 0u);
        }
        eclose(em);
    }
}

/* Shorten long nested field paths before adding the next component. */
static const char* tuple_path(
    struct emitter* em, uint32_t t, const char* value, char* short_value) {
    if (!value || strlen(value) < CX_MAX - 80) {
        return value;
    }
    char init[CX_MAX + 8], cb[CX_MAX], dst[CX_MAX];
    snprintf(init, sizeof init, "&(%s)", value);
    ctype(em, t, cb);
    strcat(cb, "*");
    temp_c(em, cb, init, dst);
    snprintf(short_value, CX_MAX, "(*%s)", dst);
    return short_value;
}

enum tuple_pass { TUPLE_COPY, TUPLE_MARK, TUPLE_FINISH };

static void finish_field(
    struct emitter* em, uint32_t t, const char* value, const char* present, enum tuple_pass pass) {
    if (present) {
        eline(em, "if (%s) {", present);
        em->indent++;
    }
    if (pass == TUPLE_MARK) {
        eline(em, "(void)g_result_slot(co, %s, &result_slots, 0);", value);
    } else {
        eopen(em);
        eline(em, "int32_t k = g_result_slot(co, %s, &result_slots, 1);", value);
        eline(em, "if (k >= 0) {");
        em->indent++;
        tuple_field_copy(em, t, value, "(uint32_t)k");
        eclose(em);
        eclose(em);
    }
    if (present) {
        eclose(em);
    }
}

/* A new owner uses slots from the layout walk. An existing owner keeps
 * the pointers from its old header. Their order is the tuple's field order. */
static void tuple_copy(
    struct emitter* em,
    const char*     base,
    uint32_t        t,
    const char*     value,
    const char*     home,
    uint64_t*       slots,
    const char*     present,
    enum tuple_pass pass) {
    const struct type* x = ty(em, t);
    if (varsize(em, t)) {
        if (pass == TUPLE_COPY) {
            tuple_leaf(em, base, t, value, home, slots, present);
        } else {
            finish_field(em, t, value, present, pass);
        }
        return;
    }
    if (!tinfo_get(em->st, t, 0)->tuple_parts) {
        return;
    }
    char short_value[CX_MAX], short_home[CX_MAX], part[CX_MAX], old[CX_MAX];
    value = tuple_path(em, t, value, short_value);
    home = tuple_path(em, t, home, short_home);
    if (x->kind == TY_OPT) {
        char test[CX_MAX * 2 + 16], active[CX_MAX];
        snprintf(
            test, sizeof test, "%s%s%s.tag", present ? present : "", present ? " && " : "", value);
        temp_c(em, "int", test, active);
        snprintf(part, sizeof part, "%s.v", value);
        if (home) {
            snprintf(old, sizeof old, "%s.v", home);
        }
        tuple_copy(em, base, x->a, part, home ? old : NULL, slots, active, pass);
        return;
    }
    uint32_t i = 0;
    for (uint32_t l = x->a; l; l = ty(em, l)->b, i++) {
        snprintf(part, sizeof part, "%s.r%u", value, i);
        if (home) {
            snprintf(old, sizeof old, "%s.r%u", home, i);
        }
        tuple_copy(em, base, ty(em, l)->a, part, home ? old : NULL, slots, present, pass);
    }
}

void finish_tuple(struct emitter* em, uint32_t type, const char* value) {
    eline(em, "uint64_t result_slots = ~(uint64_t)0;");
    if (tinfo_get(em->st, type, 0)->tuple_parts > 1) {
        tuple_copy(em, NULL, type, value, NULL, NULL, NULL, TUPLE_MARK);
    }
    tuple_copy(em, NULL, type, value, NULL, NULL, NULL, TUPLE_FINISH);
}

void assign_value(
    struct emitter* em, uint32_t type, const char* dst, const char* src, int indirect) {
    if (indirect && tinfo_get(em->st, type, 0)->mapped) {
        char cb[CX_MAX];
        ctype(em, type, cb);
        if (type_is_numeric(type))
            eline(
                em,
                "__atomic_store((volatile %s*)&%s, &(%s){%s}, __ATOMIC_RELAXED);",
                cb,
                dst,
                cb,
                src);
        else
            eline(em, "*(volatile %s*)&%s = %s;", cb, dst, src);
        return;
    }
    char home[CX_MAX];
    int  parts = tinfo_get(em->st, type, 0)->tuple_parts;
    if (parts) {
        temp_init(em, type, dst, home);
    }
    eline(em, "%s = %s;", dst, src);
    if (parts) {
        tuple_copy(em, NULL, type, dst, home, NULL, NULL, TUPLE_COPY);
    }
}

void copy_tuple_parts(
    struct emitter* em,
    uint32_t        g,
    uint32_t        node,
    int             binding,
    uint32_t        type,
    const char*     value,
    const char*     base) {
    if (!tinfo_get(em->st, type, 0)->tuple_parts) {
        return;
    }
    for (uint32_t i = em->st->ginfo[g].items; i; i = em->st->items[i].next) {
        const struct item* it = &em->st->items[i];
        if (it->node == node && it->parts && (it->tok != 0) == binding) {
            uint64_t slots = it->parts;
            tuple_copy(em, base, type, value, NULL, &slots, NULL, TUPLE_COPY);
            return;
        }
    }
    check_error(em->ck, E_STACKS, "Stacks", "tuple has no backing stacks");
}

void local_tuple_parts(
    struct emitter*      em,
    const struct eframe* fr,
    uint32_t             node,
    int                  binding,
    uint32_t             type,
    const char*          value) {
    char base[40];
    if (fr->dyn) {
        snprintf(base, sizeof base, "co->sbase + %u", fr->rel_base);
    } else {
        snprintf(base, sizeof base, "%u", em->st->ginfo[fr->gnode].base);
    }
    copy_tuple_parts(em, fr->gnode, node, binding, type, value, base);
}

void declare_stack_local(
    struct emitter* em,
    uint32_t        tok,
    const char*     word,
    uint32_t        type,
    uint32_t        node,
    enum stack_use  use,
    char*           out) {
    char cb[CX_MAX];
    char name[CX_MAX];
    char k[CX_MAX];
    char init[CX_MAX * 2];
    local_name(em, tok, word, name);
    if (!stack_expr(em, node != 0 ? node : em->bind_node, k)) {
        check_error(em->ck, E_STACKS, "Stacks", "%s has no stack", name); /* an item is missing */
        strcpy(k, "0");
    }
    ctype(em, type, cb);
    stack_ptr(em, type, k, use, init);
    strcat(cb, "*");
    cvar(em, cb, name, init, out);
    eline(em, "(void)%s;", out);
    struct ebind*        b = bind_local(em, tok, word, type, out);
    const struct eframe* fr = frame_top(em);
    if (use == STACK_BUFFER && fr->dyn) {
        uint32_t item = stack_item(em->st, fr->gnode, node);
        uint32_t relative = fr->rel_base + em->st->items[item].stack;
        /* A spawn coro root that needs more stacks can compile. Starting it fails
         * before any of its locals run. Only real stack numbers fit an offer. */
        if (item && relative < STACKS_MAX) {
            b->buffer_item = item;
            b->buffer = (uint8_t)(relative + 1);
        }
    }
    flag_declare(em, em->bind_count - 1);
}

void param_bind(
    struct emitter* em,
    uint32_t        tok,
    const char*     word,
    uint32_t        type,
    uint32_t        node,
    const char*     src) {
    char v[CX_MAX];
    /* A parameter its body writes through a view needs a copy (lang/expr.c
     * param_keep). A block in a global's initializer has no stack for one. */
    uint32_t name_tok = tok != 0 ? tok : at(em, node)->tok;
    int      kept = em->ck->kept[name_tok / 8] >> (name_tok % 8) & 1;
    if (kept || item_stack(em, frame_top(em)->gnode, node) != NO_STACK) {
        declare_stack_local(em, tok, word, type, node, STACK_HEADER, v);
        held_init(em, type, v);
        copy_line(em, type, v, src);
        return;
    }
    char cb[CX_MAX];
    char name[CX_MAX];
    ctype(em, type, cb);
    strcat(cb, "*");
    local_name(em, tok, word, name);
    cvar(em, cb, name, src, v);
    eline(em, "(void)%s;", v);
    bind_local(em, tok, word, type, v);
    flag_declare(em, em->bind_count - 1);
}

/* Make room for the next projection and its use. With nested options
 * a chain of address expressions can exceed CX_MAX before the type
 * depth limit. Save the pointer without copying the payload. */
void option_part(struct emitter* em, uint32_t t, const char* base, char* out) {
    char ptr[CX_MAX];
    if (!varsize(em, t)) {
        if (strlen(base) <= CX_MAX / 2) {
            snprintf(out, CX_MAX, "%s.v", base);
            return;
        }
        char cb[CX_MAX], ct[CX_MAX], init[CX_MAX];
        snprintf(ct, sizeof ct, "%s*", ctype(em, t, cb));
        snprintf(init, sizeof init, "&%s", base);
        temp_c(em, ct, init, ptr);
        eline(em, "(void)%s;", ptr);
        snprintf(out, CX_MAX, "%s->v", ptr);
        return;
    }
    if (strlen(base) > CX_MAX / 2) {
        temp_init(em, t, base, ptr);
        eline(em, "(void)%s;", ptr);
        base = ptr;
    }
    snprintf(out, CX_MAX, "(&%s->v)", base);
}

/* The empty value: an arr or buffer of length 0; a rec, opt or enum with its
 * fixed prefix cleared (tag zero, None) and its variable-size
 * part empty, so that no byte read by a copy is indeterminate. */
void vzero(struct emitter* em, uint32_t t, const char* dst) {
    const struct type* x = ty(em, t);
    char               part[CX_MAX];
    char               name[40];
    switch (x->kind) {
        case TY_ARR:
        case TY_VEC:
            eline(em, "%s->len = 0;", dst);
            held_init(em, t, dst); /* a buffer of slices: its second part empty too */
            return;
        case TY_FIX: eline(em, "memset(%s, 0, sizeof *%s);", dst, dst); return;
        case TY_OPT:
            eline(em, "memset(%s, 0, sizeof *%s);", dst, dst);
            option_part(em, t, dst, part);
            vzero(em, x->a, part);
            return;
        case TY_REC: {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            uint32_t           last = 0;
            for (uint32_t p = body->a; p != 0; p = at(em, p)->next) {
                last = p;
            }
            eline(em, "memset(%s, 0, sizeof *%s);", dst, dst);
            if (last != 0 && varsize(em, field_type(em->ck, last))) {
                snprintf(
                    part, sizeof part, "(&%s->f_%s)", dst, tok_cstr(em, at(em, last)->tok, name));
                vzero(em, field_type(em->ck, last), part);
            }
            return;
        }
        case TY_ENUM:
        case TY_PACKED: {
            uint32_t           e = x->kind == TY_PACKED ? x->a : t;
            const struct node* body = at(em, at(em, em->ck->defs[ty(em, e)->a].node)->a);
            uint32_t           last = 0;
            char               vn[40];
            eline(em, "memset(%s, 0, sizeof *%s);", dst, dst);
            uint32_t zero = enum_zero_variant(em->ck->u, body);
            for (uint32_t p = zero != 0 ? at(em, zero)->a : 0; p != 0; p = at(em, p)->next) {
                last = p;
            }
            if (last != 0 && varsize(em, field_type(em->ck, last))) {
                snprintf(
                    part,
                    sizeof part,
                    "(&%s->u.%s.f_%s)",
                    dst,
                    tok_cstr(em, at(em, zero)->tok, vn),
                    tok_cstr(em, at(em, last)->tok, name));
                vzero(em, field_type(em->ck, last), part);
            }
            return;
        }
        default: type_refused(em, t); return;
    }
}

void xnew(struct emitter* em, uint32_t n, char* out) {
    uint32_t t = ntype(em, n);
    char     cb[CX_MAX];
    char     k[CX_MAX];
    if (!stack_expr(em, n, k)) {
        char buf[TYPE_STR_MAX];
        check_error(
            em->ck, E_STACKS, "Stacks", "a value of %s has no stack", type_str(em->ck, t, buf));
        strcpy(out, "0");
        return;
    }
    char init[CX_MAX * 2];
    ctype(em, t, cb);
    stack_ptr(em, t, k, is_holder(em->st, t) || !may_run(em, n), init);
    strcat(cb, "*");
    temp_c(em, cb, init, out);
    held_init(em, t, out);
    vemit(em, n, out, t);
}

void arg_copy(struct emitter* em, uint32_t n, char* v) {
    uint32_t t = ntype(em, n);
    char     cb[CX_MAX];
    char     k[CX_MAX];
    char     init[CX_MAX];
    char     out[CX_MAX];
    if (!item_expr(em, copy_item(em->st, frame_top(em)->gnode, n), k)) {
        return;
    }
    stack_ptr(em, t, k, STACK_HEADER, init);
    ctype(em, t, cb);
    strcat(cb, "*");
    temp_c(em, cb, init, out);
    held_init(em, t, out);
    copy_line(em, t, out, v);
    strcpy(v, out);
}

/* ---- building a value where it goes ------------------------------------------ */

/* copy v, a view or a slice, as an arr at dst: the length, then each
 * element. */
static void copy_view(struct emitter* em, uint32_t v, const char* dst, uint32_t want) {
    char s[CX_MAX];
    char data[CX_MAX];
    char len[CX_MAX];
    char cb[CX_MAX];
    char i[CX_MAX];
    xemit(em, v, s);
    if (!view_parts(em, s, ntype(em, v), data, len)) {
        return;
    }
    char name[40];
    eline(em, "%s->len = %s;", dst, len);
    snprintf(name, sizeof name, "t%u", ++em->temps);
    for_head(em, name, "0", len, i);
    em->indent++;
    /* The data-stack slot is the private copy. A whole row need not
     * fit on the native stack as well. */
    uint32_t t = ty(em, want)->a;
    char     elem[CX_MAX * 2 + 4];
    char     slot[CX_MAX * 3 + 24];
    snprintf(elem, sizeof elem, "%s[%s]", data, i);
    snprintf(slot, sizeof slot, "((%s*)(%s + 1))[%s]", ctype(em, t, cb), dst, i);
    read_into(em, t, slot, elem);
    eclose(em);
}

/* Some v, or a value where an opt of it is wanted: the tag, then the value
 * built in place. */
static void vemit_some(struct emitter* em, uint32_t v, const char* dst, uint32_t want) {
    char part[CX_MAX];
    eline(em, "memset(%s, 0, sizeof *%s);", dst, dst);
    eline(em, "%s->tag = 1;", dst);
    option_part(em, want, dst, part);
    vemit(em, v, part, ty(em, want)->a);
}

/* A call in a value position: Some, an empty buffer, or a result. */
static void vemit_call(struct emitter* em, uint32_t n, const char* dst, uint32_t want) {
    const struct node* e = at(em, n);
    uint32_t           tok = at(em, e->a)->tok;
    char               p[CX_MAX];
    if (tok_kind(em, tok) == T_UPPER) {
        vemit_some(em, e->b, dst, want);
        return;
    }
    if (bind_find(em, tok) == 0 && names_lookup(em->ck, tok) == 0) {
        uint32_t s = sys_lookup(tok_text(em->ck, tok), (uint32_t)tok_len(em->ck, tok));
        if (s != 0 && sys_at(s)->special == SB_EMPTY) {
            vzero(em, want, dst);
            return;
        }
        if (s != 0 && sys_at(s)->special == SB_DECODE) {
            xdecode(em, n, NULL, dst);
            return;
        }
        if (s != 0 && strcmp(sys_at(s)->name, "encode") == 0) {
            xencode(em, n, dst); /* the bytes built where the arr goes (lang/cmsg.c) */
            return;
        }
    }
    xcall(em, n, p); /* the result, on a stack of the callee (lang.md 3) */
    if (p[0] != 0) {
        copy_line(em, want, dst, p);
    }
}

void vemit(struct emitter* em, uint32_t n, const char* dst, uint32_t want) {
    const struct node* e = at(em, n);
    uint32_t           t = ntype(em, n);
    char               p[CX_MAX];
    char               lv[CX_MAX];
    if (t == TY_ERR || want == TY_ERR) {
        return;
    }
    if (t != want && t != TY_NEVER && ty(em, want)->kind == TY_OPT) {
        vemit_some(em, n, dst, want); /* T where opt T is wanted */
        return;
    }
    if (vemit_co(em, n, dst, want)) {
        return; /* a received or awaited value, straight into the binding */
    }
    if (t != want && ty(em, want)->kind == TY_PACKED) {
        /* an enum value as its packed form: the layout cut at the variant */
        char sz[CX_MAX];
        xemit(em, n, p);
        if (!varsize(em, t)) {
            snprintf(lv, sizeof lv, "(&%s)", p);
            strcpy(p, lv);
        }
        size_expr(em, want, p, sz);
        eline(em, "g_copy(%s, %s, %s);", dst, p, sz);
        return;
    }
    switch (e->kind) {
        case N_NAME:
            if (tok_kind(em, e->tok) == T_UPPER) {
                uint32_t d = names_lookup(em->ck, e->tok);
                if (d != 0 && em->ck->defs[d].kind == D_CONST) {
                    break; /* a string constant: its literal, copied below */
                }
                vzero(em, want, dst); /* None, or a fieldless variant */
                if (d != 0 && !tok_is(em->ck, e->tok, "None")) {
                    eline(
                        em,
                        "%s->tag = %lluu;",
                        dst,
                        (unsigned long long)variant_tag(em->ck->u, em->ck->defs[d].node));
                }
                return;
            }
            break;
        case N_CONS:
            lvalue(em, dst, want, lv);
            xcons(em, n, lv, p);
            return;
        case N_CALL: vemit_call(em, n, dst, want); return;
        case N_PREFIX:
            if (tok_kind(em, e->tok) == T_COPY) {
                uint8_t k = ty(em, ntype(em, e->a))->kind;
                if (k == TY_VIEW || k == TY_SLICE) {
                    copy_view(em, e->a, dst, want);
                } else {
                    xemit(em, e->a, p);
                    copy_line(em, want, dst, p);
                }
                return;
            }
            break;
        case N_IF:
        case N_IFLET:
        case N_MATCH:
        case N_SELECT:
        case N_BLOCK:
            snprintf(lv, sizeof lv, "*%s", dst); /* built in each branch (semit) */
            semit(em, n, lv, want);
            return;
        default: break;
    }
    xemit(em, n, p); /* a place, a literal, or a value on a temporary stack */
    if (p[0] != 0) {
        copy_line(em, want, dst, p);
        consume(em, n); /* a binding copied from gave its handles away */
    }
}

/* ---- push, trim, map ------------------------------------------------------- */

/* The slot of push xs: past the end of a buffer on its stack, where the
 * runtime maps the page, or of a counted buffer with room, checked; out
 * names a pointer to it, p and b the buffer for push_len. */
static void push_slot(struct emitter* em, uint32_t xs, char* out, char* p, char* b) {
    uint32_t xt;
    char     cb[CX_MAX];
    char     pt[CX_MAX];
    char     init[CX_MAX * 2 + 32];
    through(em, xs, p, &xt);
    ctype(em, ty(em, xt)->a, cb);
    snprintf(pt, sizeof pt, "%s*", cb);
    if (ty(em, xt)->kind == TY_VEC) {
        if (is_holder(em->st, xt)) {
            /* the elements in the stack's first half, their slices' in the
             * second (lang/emit.c slice_decl) */
            eline(em, "if ((uint64_t)%s->len >= g_rows_room(%s) / sizeof(%s)) {", p, p, cb);
            em->indent++;
            emit_fail(em, "buffer past half its stack");
            eclose(em);
        }
        snprintf(init, sizeof init, "((%s*)(%s + 1)) + %s->len", cb, p, p);
        temp_c(em, pt, init, out);
        if (em->co->conc && !is_holder(em->st, xt)) {
            /* A reference can lead to another coroutine's cached buffer.
             * Claim newly entered pages before the first store to the slot. */
            eline(em, "g_claim_push(%s, sizeof *%s);", out, out);
        }
        return;
    }
    lvalue(em, p, xt, b);
    eline(em, "if (!(%s.len < %u)) {", b, ty(em, xt)->b);
    em->indent++;
    emit_fail(em, "buffer full");
    eclose(em);
    snprintf(init, sizeof init, "&%s.b[%s.len]", b, b);
    temp_c(em, pt, init, out);
}

static void push_len(struct emitter* em, uint32_t xt, const char* p, const char* b) {
    if (ty(em, xt)->kind == TY_VEC) {
        eline(em, "%s->len += 1;", p);
    } else {
        eline(em, "%s.len += 1;", b);
    }
}

/* push xs Item { ... }: the values, then the slot, then the stores into
 * it, in place, since a link in it is an offset from its final address. */
static void push_cons(struct emitter* em, uint32_t n, uint32_t xt, char* out) {
    uint32_t xs = at(em, n)->b;
    uint32_t v = at(em, xs)->next;
    char     vals[FIELDS_MAX][CNAME_MAX];
    char     p[CX_MAX];
    char     b[CX_MAX];
    char     slot[CX_MAX];
    if (!cons_values(em, v, vals)) {
        return;
    }
    push_slot(em, xs, out, p, b);
    snprintf(slot, sizeof slot, "(*%s)", out);
    if (ntype(em, v) != ty(em, xt)->a && ty(em, ty(em, xt)->a)->kind == TY_OPT) {
        /* an element of opt Item takes the value as Some (lang.md 2) */
        eline(em, "memset(&%s, 0, sizeof %s);", slot, slot);
        eline(em, "%s.tag = 1;", slot);
        strcat(slot, ".v");
    }
    cons_store(em, v, vals, slot);
    push_len(em, xt, p, b);
}

/* push xs v of a holder, an element whose slices' elements go behind the
 * buffer's top: built where it goes, after the slot, a construction in
 * place as any other value is (lang/roots.c holds the buffer while the
 * value is walked, so the value shrinks nothing). A value that pushes
 * onto the buffer, which no rule sees through a call, took the slot, and
 * the cell ends where the length says so, rather than lose the element. */
static void push_holder(struct emitter* em, uint32_t n, uint32_t xt, char* out) {
    uint32_t xs = at(em, n)->b;
    uint32_t v = at(em, xs)->next;
    char     p[CX_MAX];
    char     b[CX_MAX];
    char     len[CX_MAX];
    char     before[CX_MAX];
    char     slot[CX_MAX];
    char     val[CX_MAX];
    push_slot(em, xs, out, p, b);
    if (ty(em, xt)->kind == TY_VEC) {
        snprintf(len, sizeof len, "(int64_t)%s->len", p);
    } else {
        snprintf(len, sizeof len, "(int64_t)%s.len", b);
    }
    temp_init(em, TY_INT, len, before);
    if (at(em, v)->kind == N_CONS && ntype(em, v) == ty(em, xt)->a) {
        snprintf(slot, sizeof slot, "(*%s)", out);
        xcons(em, v, slot, val); /* in place: a link in it is from here */
    } else {
        vemit(em, v, out, ty(em, xt)->a); /* of opt Item, Some built in place */
    }
    eline(em, "if (%s != %s) {", len, before);
    em->indent++;
    emit_fail(em, "buffer grown while its element was built");
    eclose(em);
    push_len(em, xt, p, b);
}

/* push xs v -> ref T (lang.md 2): the element written past the end, then
 * the length. The value is built before the slot is taken (lang.md 2,
 * "The order of evaluation"), so that a value that trims xs, or pushes
 * onto it, runs before the end is read and a counted buffer's room is
 * checked; but a holder's (push_holder). The reference is to the new
 * element, and a slice's is the new element borrowed. */
void xpush(struct emitter* em, uint32_t n, char* out) {
    uint32_t xs = at(em, n)->b;
    uint32_t v = at(em, xs)->next;
    uint32_t xt = type_through(em->ck, ntype(em, xs));
    char     p[CX_MAX];
    char     b[CX_MAX];
    char     val[CX_MAX];
    char     slot[CX_MAX];
    out[0] = 0;
    if (xt == TY_ERR) {
        return;
    }
    uint32_t elem = ty(em, xt)->a;
    if (varsize(em, elem)) {
        push_holder(em, n, xt, out);
        return;
    }
    if (at(em, v)->kind == N_CONS) {
        push_cons(em, n, xt, out);
        return;
    }
    if (ty(em, elem)->kind == TY_SLICE) {
        char init[CX_MAX + 24];
        xoperand(em, v, may_run(em, xs), val);
        push_slot(em, xs, out, p, b);
        snprintf(slot, sizeof slot, "(*%s)", out);
        slice_store(em, slot, val, ntype(em, v), elem);
        push_len(em, xt, p, b);
        snprintf(init, sizeof init, "g_slice_borrow(%s)", out);
        temp_init(em, elem, init, out);
        return;
    }
    xas(em, v, elem, val);
    if (may_run(em, xs)) {
        char tmp[CX_MAX];
        temp_init(em, elem, val, tmp); /* the value before the buffer's expression runs */
        strcpy(val, tmp);
    }
    push_slot(em, xs, out, p, b);
    eline(em, "(*%s) = %s;", out, val);
    consume(em, v); /* the buffer holds the handles now */
    push_len(em, xt, p, b);
}

/* trim xs: the value is empty again and the pages of its stack above its
 * header go back to the pool (cell_stack_trim); the references into it
 * the checker refused to keep live (E022). A counted buffer only empties. */
void xtrim(struct emitter* em, uint32_t n) {
    uint32_t xs = at(em, n)->b;
    uint32_t xt;
    char     p[CX_MAX];
    char     b[CX_MAX];
    through(em, xs, p, &xt);
    if (xt == TY_ERR) {
        return;
    }
    if (has_handle(em->st, ty(em, xt)->a)) {
        handle_drop(em, xt, p, ty(em, xt)->kind == TY_VEC); /* the elements' handles first */
    }
    if (ty(em, xt)->kind == TY_VEC) {
        eline(em, "%s->len = 0;", p);
        eline(em, "g_trim(%s + 1);", p);
        held_init(em, xt, p); /* its slices' part empty again */
        return;
    }
    eline(em, "%s.len = 0;", lvalue(em, p, xt, b));
}

/* One grant per handle. The byte form keeps its historical permissions.
 * For a typed mapping check the actual grant, including on imported caps.
 * Every plain type's alignment divides the page and its own size. */
void xmap(struct emitter* em, uint32_t n, char* out) {
    uint32_t a = at(em, n)->b;
    int      typed = at(em, a)->next != 0;
    while (at(em, a)->next)
        a = at(em, a)->next;
    uint32_t result = ntype(em, n);
    int      slice = ty(em, result)->kind == TY_SLICE;
    uint32_t elem = ty(em, slice ? result : ty(em, result)->a)->a;
    uint32_t stride = tinfo_get(em->st, elem, 0)->size;
    char     v[CX_MAX];
    char     info[CX_MAX];
    char     p[CX_MAX];
    char     init[CX_MAX * 2 + 24];
    xemit(em, a, v);
    temp_c(em, "struct sys_mem_info", NULL, info);
    snprintf(init, sizeof init, "cell_mem_map(%s, &%s)", v, info);
    temp_c(em, "void*", init, p);
    if (typed) {
        const char* rights = slice ? "SYS_RIGHT_READ" : "(SYS_RIGHT_READ | SYS_RIGHT_WRITE)";
        eline(
            em,
            "if (%s && ((%s.rights & %s) != %s || %s.size %% %uu)) %s = 0;",
            p,
            info,
            rights,
            rights,
            info,
            stride,
            p);
    }
    temp_new(em, result, out);
    if (slice) {
        eline(
            em,
            "%s = %s ? g_slice_lend(%s, %s.size / %uu) : (struct g_slice){0};",
            out,
            p,
            p,
            info,
            stride);
    } else {
        eline(em, "%s.data = %s;", out, p);
        eline(em, "%s.len = %s ? (int64_t)(%s.size / %uu) : 0;", out, p, info, stride);
    }
}

/* std.display.map d k -> opt view byte: the Display's frame buffer k mapped as
 * a Memory object is (cell/window.c), at the address and size Bedrock
 * reported, the same address again for a buffer mapped before; None when
 * Bedrock refused: a buffer that is not 0 or 1, or a Display that is the
 * sender's word and none, or holds no WRITE. */
void xdisplaymap(struct emitter* em, uint32_t n, char* out) {
    uint32_t h = at(em, n)->b;
    char     v[CX_MAX];
    char     k[CX_MAX];
    char     info[CX_MAX];
    char     p[CX_MAX];
    char     init[CX_MAX * 3 + 48];
    xoperand(em, h, may_run(em, at(em, h)->next), v);
    xemit(em, at(em, h)->next, k);
    temp_c(em, "struct sys_mem_info", NULL, info);
    snprintf(
        init,
        sizeof init,
        "%s < 0 || %s > 1 ? (void*)0 : cell_display_map(%s, (uint32_t)%s, &%s)",
        k,
        k,
        v,
        k,
        info);
    temp_c(em, "void*", init, p);
    temp_new(em, ntype(em, n), out); /* an opt view is the view, its data null for None */
    eline(em, "%s.data = (uint8_t*)%s;", out, p);
    eline(em, "%s.len = %s == (void*)0 ? 0 : (int64_t)%s.size;", out, p, info);
}

/* std.display.present d k -> opt int: buffer k is the next frame, its number
 * the result; None when Bedrock refused: the frame before it is not on screen
 * yet (SYS_E_FULL), which a frame event says when it is, a buffer that is
 * not 0 or 1, or a Display that is none or holds no WRITE. */
void xdisplaypresent(struct emitter* em, uint32_t n, char* out) {
    uint32_t h = at(em, n)->b;
    char     v[CX_MAX];
    char     k[CX_MAX];
    char     r[CX_MAX];
    char     init[CX_MAX * 3 + 48];
    xoperand(em, h, may_run(em, at(em, h)->next), v);
    xemit(em, at(em, h)->next, k);
    snprintf(
        init,
        sizeof init,
        "%s < 0 || %s > 1 ? SYS_E_INVALID : cell_display_present(%s, (uint32_t)%s)",
        k,
        k,
        v,
        k);
    temp_init(em, TY_INT, init, r);
    temp_new(em, ntype(em, n), out);
    eline(em, "%s.tag = (uint8_t)(%s >= 0);", out, r);
    eline(em, "%s.v = %s.tag ? %s : 0;", out, out, r);
}

void xempty(struct emitter* em, uint32_t n, char* out) {
    if (varsize(em, ntype(em, n))) {
        xnew(em, n, out);
        return;
    }
    temp_new(em, ntype(em, n), out);
    eline(em, "memset(&%s, 0, sizeof %s);", out, out);
}

/* ---- links ------------------------------------------------------------------- */

void link_read(struct emitter* em, uint32_t t, const char* f, char* out) {
    uint32_t r = ty(em, t)->kind == TY_OPT ? ty(em, t)->a : t;
    char     cb[CX_MAX];
    char     field[CX_MAX];
    snprintf(field, sizeof field, "%s", f);
    if (ty(em, r)->kind != TY_REF || is_link_type(em, t)) {
        strcpy(out, "0"); /* reported by the checker */
        return;
    }
    snprintf(out, CX_MAX, "((%s*)g_link_get(&%s))", ctype(em, ty(em, r)->a, cb), field);
}

/* A reference stored into the link field at f; None, the one value of a
 * link type an expression can have (xzero), is the offset 0. */
void slice_store(struct emitter* em, const char* f, const char* v, uint32_t vt, uint32_t st) {
    char s[CX_MAX];
    char cb[CX_MAX];
    coerce(em, v, vt, st, s); /* a borrow: a local, a temporary or a literal's */
    eline(
        em,
        "g_slice_put(&%s, g_slice_data(&%s), g_slice_len(&%s), (int64_t)sizeof(%s));",
        f,
        s,
        s,
        ctype(em, ty(em, st)->a, cb));
}

void link_write(struct emitter* em, const char* f, const char* v, uint32_t vt) {
    if (is_link_type(em, vt)) {
        eline(em, "%s = 0;", f);
        return;
    }
    eline(em, "g_link_put(&%s, %s);", f, v);
}
