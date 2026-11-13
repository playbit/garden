/* lang/cstack.c: the variable-size values of the Garden app language on
 * their data stacks (docs/lang.md 3, docs/stacks.md; docs/lang_plan.md A5).
 * lang/stacks.c gave every variable-size local, parameter copied in and
 * temporary a stack of its own while it is live, so the one value on a
 * stack is at the stack's base and is always on top: its C variable is a
 * pointer to the base, a growable value grows by writing past its length
 * and adding one, with no check, since the runtime maps the page at the
 * first touch (cell/stack.c), and a scope's exit is no work at all: the
 * next value on that stack starts at the base again.
 *
 * Decision: the tops are kept nowhere. With one value per stack, a stack's
 * top is the end of its value, computed from the value's length when push
 * or trim needs it (g_size_T), so there is neither a static per stack nor
 * an array to keep in step with the values, and nothing to store at a
 * scope's exit. The pages a value touched stay mapped for the stack's next
 * value; trim is the one explicit way to give them back.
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
    size_expr(em, t, src, sz);
    eline(em, "g_copy(%s, %s, %s);", dst, src, sz);
}

void declare_stack_local(
    struct emitter* em, uint32_t tok, const char* word, uint32_t type, uint32_t node, char* out) {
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
    snprintf(init, sizeof init, "(%s*)G_STACK(%s)", cb, k);
    strcat(cb, "*");
    cvar(em, cb, name, init, out);
    eline(em, "(void)%s;", out);
    bind_local(em, tok, word, type, out);
    flag_declare(em, em->bind_count - 1);
}

void param_copy(
    struct emitter* em,
    uint32_t        tok,
    const char*     word,
    uint32_t        type,
    uint32_t        node,
    const char*     src) {
    char v[CX_MAX];
    declare_stack_local(em, tok, word, type, node, v);
    copy_line(em, type, v, src);
}

/* The empty value: an arr or vec of length 0; a rec, opt or enum with its
 * fixed prefix cleared (the first variant, None) and its variable-size
 * part empty, so that no byte read by a copy is indeterminate. */
void vzero(struct emitter* em, uint32_t t, const char* dst) {
    const struct type* x = ty(em, t);
    char               part[CX_MAX];
    char               name[40];
    switch (x->kind) {
        case TY_ARR:
        case TY_VEC: eline(em, "%s->len = 0;", dst); return;
        case TY_OPT:
            eline(em, "memset(%s, 0, sizeof *%s);", dst, dst);
            snprintf(part, sizeof part, "(&%s->v)", dst);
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
            for (uint32_t p = body->a != 0 ? at(em, body->a)->a : 0; p != 0; p = at(em, p)->next) {
                last = p;
            }
            if (last != 0 && varsize(em, field_type(em->ck, last))) {
                snprintf(
                    part,
                    sizeof part,
                    "(&%s->u.%s.f_%s)",
                    dst,
                    tok_cstr(em, at(em, body->a)->tok, vn),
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
    snprintf(init, sizeof init, "(%s*)G_STACK(%s)", cb, k);
    strcat(cb, "*");
    temp_c(em, cb, init, out);
    vemit(em, n, out, t);
}

/* ---- building a value where it goes ------------------------------------------ */

/* The tag of a variant constructor, by its position in its enum. */
static uint32_t variant_tag(struct emitter* em, uint32_t d) {
    uint32_t body = at(em, at(em, em->ck->defs[em->ck->defs[d].owner].node)->a)->a;
    uint32_t tag = 0;
    for (uint32_t v = body; v != 0 && v != em->ck->defs[d].node; v = at(em, v)->next) {
        tag++;
    }
    return tag;
}

/* copy v, a view, as an arr at dst: the length, then each element. */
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
    eline(em, "((%s*)(%s + 1))[%s] = %s[%s];", ctype(em, ty(em, want)->a, cb), dst, i, data, i);
    eclose(em);
}

/* Some v, or a value where an opt of it is wanted: the tag, then the value
 * built in place. */
static void vemit_some(struct emitter* em, uint32_t v, const char* dst, uint32_t want) {
    char part[CX_MAX];
    eline(em, "memset(%s, 0, sizeof *%s);", dst, dst);
    eline(em, "%s->tag = 1;", dst);
    snprintf(part, sizeof part, "(&%s->v)", dst);
    vemit(em, v, part, ty(em, want)->a);
}

/* A call in a value position: Some, an empty vec, or a result. */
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
    if (vemit_co(em, n, dst, want)) {
        return; /* a received or awaited value, straight into the binding */
    }
    if (t != want && t != TY_NEVER && ty(em, want)->kind == TY_OPT) {
        vemit_some(em, n, dst, want); /* T where opt T is wanted */
        return;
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
                    eline(em, "%s->tag = %u;", dst, variant_tag(em, d));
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
                if (ty(em, ntype(em, e->a))->kind == TY_VIEW) {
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

/* push xs v -> ref T (lang.md 2): the element written past the end, into a
 * vec on its stack, where the runtime maps the page, or into a bound with
 * room; then the length. The reference is to the new element. */
void xpush(struct emitter* em, uint32_t n, char* out) {
    uint32_t xs = at(em, n)->b;
    uint32_t v = at(em, xs)->next;
    uint32_t xt;
    char     p[CX_MAX];
    char     b[CX_MAX];
    char     cb[CX_MAX];
    char     slot[CX_MAX];
    char     val[CX_MAX];
    out[0] = 0;
    through(em, xs, p, &xt);
    if (xt == TY_ERR) {
        return;
    }
    uint32_t elem = ty(em, xt)->a;
    char     pt[CX_MAX];
    char     init[CX_MAX * 2 + 32];
    ctype(em, elem, cb);
    snprintf(pt, sizeof pt, "%s*", cb);
    if (ty(em, xt)->kind == TY_VEC) {
        snprintf(init, sizeof init, "((%s*)(%s + 1)) + %s->len", cb, p, p);
        temp_c(em, pt, init, out);
    } else {
        lvalue(em, p, xt, b);
        eline(em, "if (!(%s.len < %u)) {", b, ty(em, xt)->b);
        em->indent++;
        emit_fail(em, "bound full");
        eclose(em);
        snprintf(init, sizeof init, "&%s.b[%s.len]", b, b);
        temp_c(em, pt, init, out);
    }
    snprintf(slot, sizeof slot, "(*%s)", out);
    if (at(em, v)->kind == N_CONS) {
        xcons(em, v, slot, val); /* in place: a link in it is from here */
    } else {
        xemit(em, v, val);
        coerce(em, val, ntype(em, v), elem, val);
        eline(em, "%s = %s;", slot, val);
        consume(em, v); /* the vec holds the handles now */
    }
    if (ty(em, xt)->kind == TY_VEC) {
        eline(em, "%s->len += 1;", p);
    } else {
        eline(em, "%s.len += 1;", b);
    }
}

/* trim xs: the value is empty again and the pages of its stack above its
 * header go back to the pool (cell_stack_trim); the references into it
 * the checker refused to keep live (E022). A bound only empties. */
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
        return;
    }
    eline(em, "%s.len = 0;", lvalue(em, p, xt, b));
}

/* g_map, into the declarations once. A map asks sv and installs the pages
 * of the object, one doorbell and a TLB invalidation a page, which a map
 * of the same handle did again for the same address, 30 us for a page and
 * 152 for 4 MiB (docs/measurements/lang-map-cache.md). Decision: the
 * program keeps the view it got, by the slot of the handle, and a map
 * again is the view from there. sv gives no slot's generation twice
 * (cell/sys.h), so the entry of a handle dropped or moved out of the cell
 * never answers for the slot's next handle and needs no clearing; and a
 * program cannot name a handle it no longer holds (docs/lang.md 4), so the
 * view it finds is the one sv would map again. */
static void need_map(struct emitter* em) {
    if (em->rt_map) {
        return;
    }
    em->rt_map = 1;
    ebuf_put(
        &em->decls,
        "/* map's views by the slot of the handle (lang/cstack.c need_map). */\n"
        "static struct {\n"
        "    int64_t  h;\n"
        "    uint8_t* data;\n"
        "    int64_t  len;\n"
        "} g_maps[SYS_CAP_SLOTS];\n"
        "\n"
        "/* h's object mapped: its bytes, their count at *len; NULL and 0 when sv\n"
        " * refused. */\n"
        "static __attribute__((unused)) uint8_t* g_map(int64_t h, int64_t* len) {\n"
        "    uint64_t i = SYS_HANDLE_INDEX((uint64_t)h);\n"
        "    if (h > 0 && i < SYS_CAP_SLOTS && g_maps[i].h == h) {\n"
        "        *len = g_maps[i].len;\n"
        "        return g_maps[i].data;\n"
        "    }\n"
        "    struct sys_mem_info info;\n"
        "    uint8_t* p = (uint8_t*)cell_mem_map(h, &info);\n"
        "    if (p == (uint8_t*)0) {\n"
        "        *len = 0;\n"
        "        return p;\n"
        "    }\n"
        "    if (h <= 0 || i >= SYS_CAP_SLOTS) {\n"
        "        G_FAIL(\"map: sv mapped a handle outside its table\\n\");\n"
        "    }\n"
        "    g_maps[i].h = h;\n"
        "    g_maps[i].data = p;\n"
        "    g_maps[i].len = (int64_t)info.size;\n"
        "    *len = g_maps[i].len;\n"
        "    return p;\n"
        "}\n");
}

/* map m -> opt view byte: the object mapped by the runtime
 * (cell/mmu_window.c) at the address and size sv reported, or None when sv
 * refused: no room left in the cell's window region for an object of its
 * size, which is its sender's choice, or no mapping left of those a cell
 * may hold at once. A handle mapped before is its view again, with no call
 * (need_map). */
void xmap(struct emitter* em, uint32_t n, char* out) {
    char v[CX_MAX];
    need_map(em);
    xemit(em, at(em, n)->b, v);
    temp_new(em, ntype(em, n), out); /* an opt view is the view, its data null for None */
    eline(em, "%s.data = g_map(%s, &%s.len);", out, v, out);
}

/* displaymap d k -> opt view byte: the Display's frame buffer k mapped as
 * a Memory object is (cell/mmu_window.c), at the address and size sv
 * reported, the same address again for a buffer mapped before; None when
 * sv refused: a buffer that is not 0 or 1, or a Display that is the
 * sender's word and none, or holds no WRITE. */
void xdisplaymap(struct emitter* em, uint32_t n, char* out) {
    uint32_t h = at(em, n)->b;
    char     v[CX_MAX];
    char     k[CX_MAX];
    char     info[CX_MAX];
    char     p[CX_MAX];
    char     init[CX_MAX * 3 + 48];
    xemit(em, h, v);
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

/* displaypresent d k -> opt int: buffer k is the next frame, its number
 * the result; None when sv refused: the frame before it is not on screen
 * yet (SYS_E_FULL), which a frame event says when it is, a buffer that is
 * not 0 or 1, or a Display that is none or holds no WRITE. */
void xdisplaypresent(struct emitter* em, uint32_t n, char* out) {
    uint32_t h = at(em, n)->b;
    char     v[CX_MAX];
    char     k[CX_MAX];
    char     r[CX_MAX];
    char     init[CX_MAX * 3 + 48];
    xemit(em, h, v);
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
void link_write(struct emitter* em, const char* f, const char* v, uint32_t vt) {
    if (is_link_type(em, vt)) {
        eline(em, "%s = 0;", f);
        return;
    }
    eline(em, "g_link_put(&%s, %s);", f, v);
}
