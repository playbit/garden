/* lang/cexpr.c: the expressions and statements of the Garden app language
 * as C (docs/lang_plan.md A4), one function per node kind, mirroring
 * lang/expr.c's shape and reading the type the checker left on each node.
 * xemit emits the statements that compute an expression and names its
 * value as a C expression with no side effects, so that the value can be
 * read more than once and the order of evaluation is the order of the
 * statements; semit emits an expression as a statement whose value goes
 * to a destination, which is how a block, an if or a match becomes a
 * value without C's statement expressions. The calls are in lang/ccall.c.
 * Decisions where the plan leaves a choice open are marked "Decision:". */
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

static int is_unit(uint32_t t) {
    return t == TY_UNIT || t == TY_NEVER || t == TY_ERR;
}

/* ref T, view T, opt of those: the C value is a pointer or a pair. */
static int is_ref_type(const struct emitter* em, uint32_t t) {
    return type_is_reference(em->ck, t);
}

void emit_fail(struct emitter* em, const char* what) {
    fail_line(em, what);
}

/* ---- literals ---------------------------------------------------------- */

static int is_literal(const struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    if (e->kind == N_INT || e->kind == N_DEC) {
        return 1;
    }
    return e->kind == N_UNARY && tok_kind(em, e->tok) == T_MINUS && is_literal(em, e->a);
}

/* An integer or decimal literal, under any number of minus signs, as a C
 * literal of its checked type: the outermost node carries the type. */
static void xliteral(struct emitter* em, uint32_t n, char* out) {
    uint32_t t = ntype(em, n);
    int      negative = 0;
    uint32_t inner = n;
    char     cb[CX_MAX];
    /* Bound: a literal nests at most as deep as the parser allowed. */
    while (at(em, inner)->kind == N_UNARY) {
        negative = !negative;
        inner = at(em, inner)->a;
    }
    const struct tok* tk = &em->ck->u->toks[at(em, inner)->tok];
    const char*       text = em->ck->u->src + tk->off;
    const char*       sign = negative ? "-" : "";
    ctype(em, t, cb);
    if (type_is_float(t)) {
        if (at(em, inner)->kind == N_DEC) {
            snprintf(
                out, CX_MAX, "(%s)%s%.*s%s", cb, sign, (int)tk->len, text, t == TY_F32 ? "f" : "");
            return;
        }
        uint64_t v = 0;
        tok_u64(em->ck, at(em, inner)->tok, &v);
        snprintf(out, CX_MAX, "(%s)%s%llu.0", cb, sign, (unsigned long long)v);
        return;
    }
    uint64_t mag = 0;
    tok_u64(em->ck, at(em, inner)->tok, &mag);
    if (t == TY_INT && negative && mag == (1ull << 63)) {
        strcpy(out, "(-9223372036854775807LL - 1)");
        return;
    }
    int is_unsigned = t == TY_BYTE || t == TY_U16 || t == TY_U32 || t == TY_U64;
    snprintf(
        out, CX_MAX, "(%s)%s%llu%s", cb, sign, (unsigned long long)mag, is_unsigned ? "ULL" : "LL");
}

/* The value of a backslash escape, or -1. Decision: the escapes are \n,
 * \t, \r, \0, \" and \\, and no other. */
static int escape_value(char c) {
    switch (c) {
        case 'n':  return '\n';
        case 't':  return '\t';
        case 'r':  return '\r';
        case '0':  return 0;
        case '"':  return '"';
        case '\\': return '\\';
        default:   return -1;
    }
}

/* A string literal as static data in A3's layout for an arr byte: a length
 * then the bytes (lang.md 2, "Types"). Decision: the data is static and
 * writable, since the literal is rooted in static data (lang/roots.c) and
 * a view of it may be written through until there is a read-only
 * reference; a write changes what the literal reads as from then on. */
static void xstr(struct emitter* em, uint32_t n, char* out) {
    const struct tok* tk = &em->ck->u->toks[at(em, n)->tok];
    const char*       s = em->ck->u->src + tk->off + 1; /* inside the quotes */
    uint32_t          len = tk->len - 2;
    uint32_t          count = 0;
    for (uint32_t i = 0; i < len; i++) {
        if (s[i] == '\\') {
            if (i + 1 >= len || escape_value(s[i + 1]) < 0) {
                check_error(
                    em->ck, 10, "Literal", "unknown escape \\%c", i + 1 < len ? s[i + 1] : ' ');
                break;
            }
            i++;
        }
        count++;
    }
    uint32_t id = ++em->strings;
    eline(
        em,
        "static struct { int64_t len; uint8_t b[%u]; } s%u = { %u, {",
        count > 0 ? count : 1,
        id,
        count);
    for (uint32_t i = 0, k = 0; i < len; i++, k++) {
        int c = (uint8_t)s[i];
        if (s[i] == '\\' && i + 1 < len) {
            c = escape_value(s[i + 1]);
            i++;
        }
        eprintf(em, "%s%d%s", k % 20 == 0 ? "    " : " ", c, i + 1 < len ? "," : "");
        if (k % 20 == 19 || i + 1 >= len) {
            eput(em, "\n");
        }
    }
    eline(em, "} };");
    snprintf(out, CX_MAX, "s%u", id);
}

/* ---- names, fields, indexes ------------------------------------------- */

/* The zero value of an opt or an enum constructor without fields: a
 * cleared temporary with the tag set (Decision: memset, so that no byte of
 * it is indeterminate). */
static void xzero(struct emitter* em, uint32_t t, uint32_t tag, char* out) {
    const struct type* x = ty(em, t);
    char               cb[CX_MAX];
    if (x->kind == TY_OPT && ty(em, x->a)->kind == TY_REF) {
        snprintf(out, CX_MAX, "(%s)0", ctype(em, x->a, cb));
        return;
    }
    temp_new(em, t, out);
    eline(em, "memset(&%s, 0, sizeof %s);", out, out);
    if (x->kind == TY_ENUM) {
        eline(em, "%s.tag = %u;", out, tag);
    }
}

static void xname(struct emitter* em, uint32_t n, char* out) {
    uint32_t tok = at(em, n)->tok;
    char     name[40];
    if (tok_kind(em, tok) == T_UPPER) {
        if (tok_is(em->ck, tok, "None")) {
            xzero(em, ntype(em, n), 0, out);
            return;
        }
        uint32_t d = names_lookup(em->ck, tok);
        uint32_t tag = 0;
        if (d != 0) {
            uint32_t body = at(em, at(em, em->ck->defs[em->ck->defs[d].owner].node)->a)->a;
            for (uint32_t v = body; v != 0 && v != em->ck->defs[d].node; v = at(em, v)->next) {
                tag++;
            }
        }
        xzero(em, ntype(em, n), tag, out);
        return;
    }
    uint32_t b = bind_find(em, tok);
    if (b != 0) {
        const struct ebind* eb = &em->binds[b];
        if (eb->kind == EB_NARROW) {
            const struct ebind* base = &em->binds[eb->node];
            if (is_ref_type(em, eb->type)) {
                snprintf(out, CX_MAX, "%s", base->cname);
            } else {
                snprintf(out, CX_MAX, "%s.v", base->cname);
            }
            return;
        }
        snprintf(out, CX_MAX, "%s", eb->cname);
        return;
    }
    snprintf(out, CX_MAX, "gv_%s", tok_cstr(em, tok, name));
}

/* The base of a field or index, read through a reference: "(*p)". */
static void through(struct emitter* em, uint32_t n, char* out, uint32_t* t) {
    xemit(em, n, out);
    *t = ntype(em, n);
    if (ty(em, *t)->kind == TY_REF) {
        char tmp[CX_MAX];
        snprintf(tmp, sizeof tmp, "(*%s)", out);
        strcpy(out, tmp);
        *t = ty(em, *t)->a;
    }
}

/* A place grown by a suffix; when the text would overflow, the base is
 * taken by address into a pointer first, so that it stays a place. */
static void place_grow(struct emitter* em, uint32_t base_type, char* base, const char* suffix) {
    if (strlen(base) + strlen(suffix) + 8 > CX_MAX) {
        char cb[CX_MAX];
        char p[CX_MAX];
        char init[CX_MAX + 4];
        snprintf(init, sizeof init, "&%s", base);
        snprintf(p, sizeof p, "t%u", ++em->temps);
        eline(em, "%s* %s = %s;", ctype(em, base_type, cb), p, init);
        snprintf(base, CX_MAX, "(*%s)", p);
    }
    strcat(base, suffix);
}

int view_parts(struct emitter* em, const char* s, uint32_t t, char* data, char* len) {
    switch (ty(em, t)->kind) {
        case TY_FIX:
            snprintf(data, CX_MAX, "%s.a", s);
            snprintf(len, CX_MAX, "(int64_t)%u", ty(em, t)->b);
            return 1;
        case TY_VIEW:
            snprintf(data, CX_MAX, "%s.data", s);
            snprintf(len, CX_MAX, "%s.len", s);
            return 1;
        case TY_ARR: /* a string literal: the only arr A4 holds */
            snprintf(data, CX_MAX, "%s.b", s);
            snprintf(len, CX_MAX, "%s.len", s);
            return 1;
        default: return type_refused(em, t) || 1 ? 0 : 0;
    }
}

static void xfield(struct emitter* em, uint32_t n, char* out) {
    const struct node* e = at(em, n);
    uint32_t           bt;
    char               name[40];
    char               suffix[48];
    through(em, e->a, out, &bt);
    if (type_is_sized(em->ck, bt) && tok_is(em->ck, e->tok, "len")) {
        char data[CX_MAX];
        char len[CX_MAX];
        if (view_parts(em, out, bt, data, len)) {
            strcpy(out, len);
        }
        return;
    }
    if (ty(em, bt)->kind != TY_REC) {
        return; /* reported by the checker */
    }
    snprintf(suffix, sizeof suffix, ".f_%s", tok_cstr(em, e->tok, name));
    type_refused(em, ntype(em, n));
    place_grow(em, bt, out, suffix);
}

/* xs[i] with 0 <= i < len checked, xs[lo..hi] as a view with 0 <= lo <= hi
 * <= len checked: every index is bounds-checked (lang.md 5; the removal
 * of checks a linear fact proves is later, with a measurement). Decision:
 * a view, its length, its indexing and a slice of a fix or a view are
 * fixed-size work and are emitted here rather than waiting for A5, since
 * write takes a view and the prelude's printers write a slice of a digit
 * buffer; a view of anything else is A5's. */
static void xindex(struct emitter* em, uint32_t n, char* out) {
    const struct node* e = at(em, n);
    uint32_t           bt;
    char               base[CX_MAX];
    char               data[CX_MAX];
    char               len[CX_MAX];
    through(em, e->a, base, &bt);
    if (!view_parts(em, base, bt, data, len)) {
        strcpy(out, "0");
        return;
    }
    if (at(em, e->b)->kind == N_RANGE) {
        char lo[CX_MAX];
        char hi[CX_MAX];
        char vb[CX_MAX];
        xemit(em, at(em, e->b)->a, lo);
        xemit(em, at(em, e->b)->b, hi);
        eline(em, "if (!(%s >= 0 && %s <= %s && %s <= %s)) {", lo, lo, hi, hi, len);
        em->indent++;
        emit_fail(em, "slice out of bounds");
        eclose(em);
        temp_new(em, ntype(em, n), out);
        ctype(em, ntype(em, n), vb);
        eline(em, "%s.data = %s + %s;", out, data, lo);
        eline(em, "%s.len = %s - %s;", out, hi, lo);
        return;
    }
    char i[CX_MAX];
    xemit(em, e->b, i);
    eline(em, "if (!(%s >= 0 && %s < %s)) {", i, i, len);
    em->indent++;
    emit_fail(em, "index out of bounds");
    eclose(em);
    type_refused(em, ntype(em, n));
    if (strlen(data) + strlen(i) + 4 > CX_MAX) {
        char tmp[CX_MAX];
        temp_init(em, TY_INT, i, tmp);
        strcpy(i, tmp);
    }
    snprintf(out, CX_MAX, "%s[%s]", data, i);
}

/* ---- conversions --------------------------------------------------------- */

void coerce(struct emitter* em, const char* s, uint32_t from, uint32_t to, char* out) {
    const struct type* t = ty(em, to);
    char               tmp[CX_MAX];
    char               data[CX_MAX];
    char               len[CX_MAX];
    snprintf(tmp, sizeof tmp, "%s", s);
    if (from == to || to == TY_NONE || to == TY_ERR || from == TY_ERR || from == TY_NEVER) {
        strcpy(out, tmp);
        return;
    }
    switch (t->kind) {
        case TY_OPT:
            if (ty(em, from)->kind == TY_OPT || is_ref_type(em, t->a)) {
                strcpy(out, tmp); /* a reference is its own opt: 0 for None */
                return;
            }
            coerce(em, tmp, from, t->a, tmp);
            temp_new(em, to, out);
            eline(em, "memset(&%s, 0, sizeof %s);", out, out);
            eline(em, "%s.tag = 1;", out);
            eline(em, "%s.v = %s;", out, tmp);
            return;
        case TY_REF:
            if (ty(em, from)->kind == TY_REF) {
                strcpy(out, tmp);
                return;
            }
            snprintf(out, CX_MAX, "&%s", tmp); /* a place at a ref parameter */
            return;
        case TY_VIEW: {
            uint32_t v = type_through(em->ck, from);
            if (ty(em, from)->kind == TY_REF) {
                snprintf(tmp, sizeof tmp, "(*%s)", s);
            }
            if (!view_parts(em, tmp, v, data, len)) {
                strcpy(out, "0");
                return;
            }
            temp_new(em, to, out);
            eline(em, "%s.data = %s;", out, data);
            eline(em, "%s.len = %s;", out, len);
            return;
        }
        case TY_PACKED:
            type_refused(em, to);
            strcpy(out, tmp);
            return;
        default: strcpy(out, tmp); return;
    }
}

/* ---- operators ----------------------------------------------------------- */

static const char* min_literal(uint32_t t) {
    switch (t) {
        case TY_INT: return "(-9223372036854775807LL - 1)";
        case TY_I8:  return "(-128)";
        case TY_I16: return "(-32768)";
        case TY_I32: return "(-2147483647 - 1)";
        default:     return NULL;
    }
}

/* Checked arithmetic (lang.md 2: "Integer arithmetic is checked"): an
 * overflow, a zero divisor and the one quotient that overflows end the
 * cell at the site; floats are IEEE and never trap. */
static void xarith(struct emitter* em, uint32_t n, char* out) {
    const struct node* e = at(em, n);
    uint32_t           t = ntype(em, n);
    uint8_t            op = tok_kind(em, e->tok);
    char               a[CX_MAX];
    char               b[CX_MAX];
    xemit(em, e->a, a);
    xemit(em, e->b, b);
    const char* sym =
        op == T_PLUS    ? "+"
        : op == T_MINUS ? "-"
        : op == T_STAR  ? "*"
        : op == T_SLASH
            ? "/"
            : "%";
    if (type_is_float(t)) {
        char init[CX_MAX * 2 + 8];
        snprintf(init, sizeof init, "%s %s %s", a, sym, b);
        temp_init(em, t, init, out);
        return;
    }
    temp_new(em, t, out);
    if (op == T_SLASH || op == T_PERCENT) {
        const char* min = min_literal(t);
        eline(em, "if (%s == 0) {", b);
        em->indent++;
        emit_fail(em, "division by zero");
        eclose(em);
        if (min != NULL) {
            eline(em, "if (%s == %s && %s == -1) {", a, min, b);
            em->indent++;
            emit_fail(em, "overflow");
            eclose(em);
        }
        eline(em, "%s = %s %s %s;", out, a, sym, b);
        return;
    }
    const char* fn = op == T_PLUS ? "add" : op == T_MINUS ? "sub" : "mul";
    eline(em, "if (__builtin_%s_overflow(%s, %s, &%s)) {", fn, a, b, out);
    em->indent++;
    emit_fail(em, "overflow");
    eclose(em);
}

static void xbinary(struct emitter* em, uint32_t n, char* out) {
    const struct node* e = at(em, n);
    uint8_t            op = tok_kind(em, e->tok);
    char               a[CX_MAX];
    char               b[CX_MAX];
    char               init[CX_MAX * 2 + 16];
    if (op == T_ANDAND || op == T_OROR) {
        /* short-circuit: the right side runs only when it decides */
        xemit(em, e->a, a);
        temp_init(em, TY_BOOL, a, out);
        eline(em, "if (%s%s) {", op == T_ANDAND ? "" : "!", out);
        em->indent++;
        xemit(em, e->b, b);
        eline(em, "%s = %s;", out, b);
        eclose(em);
        return;
    }
    if (op == T_PLUS || op == T_MINUS || op == T_STAR || op == T_SLASH || op == T_PERCENT) {
        xarith(em, n, out);
        return;
    }
    xemit(em, e->a, a);
    xemit(em, e->b, b);
    const char* sym =
        op == T_EQEQ ? "=="
        : op == T_NE ? "!="
        : op == T_LT ? "<"
        : op == T_LE ? "<="
        : op == T_GT ? ">"
                     : ">=";
    snprintf(init, sizeof init, "(uint8_t)(%s %s %s)", a, sym, b);
    temp_init(em, TY_BOOL, init, out);
}

static void xunary(struct emitter* em, uint32_t n, char* out) {
    const struct node* e = at(em, n);
    char               a[CX_MAX];
    char               init[CX_MAX + 16];
    if (tok_kind(em, e->tok) == T_BANG) {
        xemit(em, e->a, a);
        snprintf(init, sizeof init, "(uint8_t)!%s", a);
        temp_init(em, TY_BOOL, init, out);
        return;
    }
    if (is_literal(em, n)) {
        xliteral(em, n, out);
        return;
    }
    uint32_t t = ntype(em, n);
    xemit(em, e->a, a);
    if (type_is_float(t)) {
        snprintf(init, sizeof init, "-%s", a);
        temp_init(em, t, init, out);
        return;
    }
    temp_new(em, t, out);
    eline(em, "if (__builtin_sub_overflow(0, %s, &%s)) {", a, out);
    em->indent++;
    emit_fail(em, "overflow");
    eclose(em);
}

/* ---- construction and the prefix words ------------------------------------ */

/* Item { 1, 0 }, Circle { r }: a temporary with every field assigned, a
 * variant with its tag; an enum is cleared first so no byte is
 * indeterminate. */
static void xcons(struct emitter* em, uint32_t n, char* out) {
    const struct node* e = at(em, n);
    uint32_t           d = names_lookup(em->ck, e->tok);
    uint32_t           t = ntype(em, n);
    uint32_t           fields = 0;
    uint32_t           tag = 0;
    char               prefix[CX_MAX];
    char               name[40];
    if (d == 0 || t == TY_ERR) {
        strcpy(out, "0");
        return;
    }
    temp_new(em, t, out);
    if (em->ck->defs[d].kind == D_VARIANT) {
        uint32_t body = at(em, at(em, em->ck->defs[em->ck->defs[d].owner].node)->a)->a;
        for (uint32_t v = body; v != 0 && v != em->ck->defs[d].node; v = at(em, v)->next) {
            tag++;
        }
        fields = at(em, em->ck->defs[d].node)->a;
        eline(em, "memset(&%s, 0, sizeof %s);", out, out);
        eline(em, "%s.tag = %u;", out, tag);
        snprintf(prefix, sizeof prefix, "%s.u.%s.", out, tok_cstr(em, e->tok, name));
    } else {
        fields = at(em, at(em, em->ck->defs[d].node)->a)->a;
        snprintf(prefix, sizeof prefix, "%s.", out);
    }
    uint32_t f = fields;
    for (uint32_t a = e->a; a != 0; a = at(em, a)->next) {
        uint32_t value = at(em, a)->kind == N_NAMED ? at(em, a)->a : a;
        uint32_t field = f;
        char     v[CX_MAX];
        if (at(em, a)->kind == N_NAMED) {
            for (field = fields; field != 0 && !tok_eq(em->ck, at(em, field)->tok, at(em, a)->tok);
                 field = at(em, field)->next)
            {}
        } else if (f != 0) {
            f = at(em, f)->next;
        }
        if (field == 0) {
            continue;
        }
        uint32_t ft = field_type(em->ck, field);
        type_refused(em, ft);
        xemit(em, value, v);
        coerce(em, v, ntype(em, value), ft, v);
        eline(em, "%sf_%s = %s;", prefix, tok_cstr(em, at(em, field)->tok, name), v);
    }
}

/* try e: the value, or a failed check on false or None. */
static void xtry(struct emitter* em, uint32_t n, char* out) {
    uint32_t v = at(em, n)->a;
    uint32_t vt = ntype(em, v);
    char     s[CX_MAX];
    xemit(em, v, s);
    if (vt == TY_BOOL) {
        eline(em, "if (!%s) {", s);
        em->indent++;
        emit_fail(em, "try failed");
        eclose(em);
        out[0] = 0;
        return;
    }
    if (ty(em, vt)->kind != TY_OPT) {
        strcpy(out, "0");
        return;
    }
    if (is_ref_type(em, ty(em, vt)->a)) {
        eline(em, "if (%s == 0) {", s);
        em->indent++;
        emit_fail(em, "try failed");
        eclose(em);
        strcpy(out, s);
        return;
    }
    eline(em, "if (!%s.tag) {", s);
    em->indent++;
    emit_fail(em, "try failed");
    eclose(em);
    snprintf(out, CX_MAX, "%s.v", s);
}

static void xprefix(struct emitter* em, uint32_t n, char* out) {
    const struct node* e = at(em, n);
    char               v[CX_MAX];
    switch (tok_kind(em, e->tok)) {
        case T_TRY: xtry(em, n, out); return;
        case T_REF:
            xemit(em, e->a, v);
            if (ty(em, ntype(em, e->a))->kind == TY_REF) {
                strcpy(out, v);
            } else {
                snprintf(out, CX_MAX, "&%s", v);
            }
            return;
        case T_COPY:
            xemit(em, e->a, v);
            if (ty(em, ntype(em, e->a))->kind == TY_REF) {
                snprintf(out, CX_MAX, "(*%s)", v);
            } else {
                type_refused(em, ntype(em, n)); /* copy of a view: an arr */
                strcpy(out, "0");
            }
            return;
        case T_GO:
            refuse(em, E_COROUTINE, "Coroutine", "go (A6)");
            strcpy(out, "0");
            return;
        default:
            refuse(em, E_ACTOR, "Actor", "spawn (A7)");
            strcpy(out, "0");
            return;
    }
}

/* ---- the expression walk ---------------------------------------------------- */

void xemit(struct emitter* em, uint32_t n, char* out) {
    const struct node* e = at(em, n);
    uint32_t           t = ntype(em, n);
    out[0] = 0;
    switch (e->kind) {
        case N_INT:
        case N_DEC:    xliteral(em, n, out); return;
        case N_STR:    xstr(em, n, out); return;
        case N_BOOL:   snprintf(out, CX_MAX, "(uint8_t)%u", tok_kind(em, e->tok) == T_TRUE); return;
        case N_NAME:   xname(em, n, out); return;
        case N_FIELD:  xfield(em, n, out); return;
        case N_INDEX:  xindex(em, n, out); return;
        case N_CALL:   xcall(em, n, out); return;
        case N_CONS:   xcons(em, n, out); return;
        case N_UNARY:  xunary(em, n, out); return;
        case N_BINARY: xbinary(em, n, out); return;
        case N_PREFIX: xprefix(em, n, out); return;
        case N_AWAIT:
            refuse(em, E_COROUTINE, "Coroutine", "await (A6)");
            strcpy(out, "0");
            return;
        case N_AT:
            refuse(em, E_RAW, "Raw", "at (A9)");
            strcpy(out, "0");
            return;
        case N_ASM: refuse(em, E_RAW, "Raw", "asm (A9)"); return;
        case N_SELECT:
            refuse(em, E_COROUTINE, "Coroutine", "select (A6)");
            strcpy(out, "0");
            return;
        case N_RANGE: strcpy(out, "0"); return; /* reported by the checker */
        default:      break;
    }
    /* A block, a branch, a loop or a statement: its value through a
     * temporary when it has one. */
    if (is_unit(t)) {
        semit(em, n, NULL, 0);
        return;
    }
    temp_new(em, t, out);
    semit(em, n, out, t);
}

/* ---- statements ---------------------------------------------------------------- */

void declare_local(
    struct emitter* em, uint32_t tok, const char* word, uint32_t type, const char* init, int mut) {
    char cb[CX_MAX];
    char name[CX_MAX];
    local_name(em, tok, word, name);
    type_refused(em, type);
    eline(em, "%s %s = %s;", ctype(em, type, cb), name, init);
    eline(em, "(void)%s;", name);
    struct ebind* b = bind_local(em, tok, word, type, name);
    b->mutable = (uint8_t)mut;
}

/* let x = e; var x = e; let a, b = f; (lang.md 2, "Binding and
 * references"): a value is copied, a reference aliases; C does both with
 * one initializer, since a reference is a pointer. */
static void emit_let(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    uint32_t           vt = ntype(em, e->b);
    int                mut = tok_kind(em, e->tok) == T_VAR;
    char               v[CX_MAX];
    char               part[CX_MAX];
    xemit(em, e->b, v);
    if (ty(em, vt)->kind != TY_TUPLE) {
        declare_local(em, at(em, e->a)->tok, NULL, vt, v, mut);
        return;
    }
    uint32_t l = ty(em, vt)->a;
    uint32_t i = 0;
    for (uint32_t p = e->a; p != 0 && l != 0; p = at(em, p)->next, l = ty(em, l)->b, i++) {
        snprintf(part, sizeof part, "%s.r%u", v, i);
        declare_local(em, at(em, p)->tok, NULL, ty(em, l)->a, part, mut);
    }
}

/* x = e, x.f = e, xs[i] = e: a var of reference type retargets to a
 * reference and writes through to a value (lang.md 2). */
static void emit_assign(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    uint32_t           b = at(em, e->a)->kind == N_NAME ? bind_find(em, at(em, e->a)->tok) : 0;
    char               p[CX_MAX];
    char               v[CX_MAX];
    if (b != 0 && em->binds[b].kind == EB_LOCAL && is_ref_type(em, em->binds[b].type)) {
        const struct ebind* eb = &em->binds[b];
        uint32_t            vt = ntype(em, e->b);
        xemit(em, e->b, v);
        if (is_ref_type(em, vt)) {
            coerce(em, v, vt, eb->type, v);
            eline(em, "%s = %s;", eb->cname, v);
            return;
        }
        uint32_t target = ty(em, eb->type)->kind == TY_REF ? ty(em, eb->type)->a : TY_ERR;
        coerce(em, v, vt, target, v);
        eline(em, "*%s = %s;", eb->cname, v);
        return;
    }
    xemit(em, e->a, p);
    xemit(em, e->b, v);
    coerce(em, v, ntype(em, e->b), ntype(em, e->a), v);
    eline(em, "%s = %s;", p, v);
}

/* return e, return e from f: in a C function a return; in an inlined
 * instance or block the frame's destination and a jump to its end. */
void emit_return(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    uint32_t           f = em->frame_count - 1;
    if (e->b != 0) {
        /* from: the enclosing definition's frame, past the blocks */
        while (em->frames[f].kind == EF_BLOCK) {
            f = em->frames[f].lexical;
        }
    }
    struct eframe* fr = &em->frames[f];
    char           tmp[CX_MAX];
    if (fr->kind == EF_FN) {
        if (e->a == 0 || is_unit(fr->result)) {
            if (e->a != 0) {
                semit(em, e->a, NULL, 0);
            }
            eline(em, "return;");
            return;
        }
        temp_new(em, fr->result, tmp);
        semit(em, e->a, tmp, fr->result);
        eline(em, "return %s;", tmp);
        return;
    }
    if (e->a != 0) {
        semit(em, e->a, is_unit(fr->result) ? NULL : fr->dest, fr->result);
    }
    fr->label_used = 1;
    eline(em, "goto L%u;", fr->label);
}

/* The test of a bool or opt condition, and the binding an opt condition
 * narrows (lang/expr.c check_cond): a let or parameter named bare. */
static uint32_t emit_cond(struct emitter* em, uint32_t n, char* test) {
    uint32_t t = ntype(em, n);
    char     c[CX_MAX];
    xemit(em, n, c);
    if (t == TY_BOOL || ty(em, t)->kind != TY_OPT) {
        snprintf(test, CX_MAX, "%s", c);
        return 0;
    }
    if (is_ref_type(em, ty(em, t)->a)) {
        snprintf(test, CX_MAX, "%s != 0", c);
    } else {
        snprintf(test, CX_MAX, "%s.tag", c);
    }
    if (at(em, n)->kind != N_NAME) {
        return 0;
    }
    uint32_t b = bind_find(em, at(em, n)->tok);
    if (b == 0 || em->binds[b].kind != EB_LOCAL || em->binds[b].mutable) {
        return 0;
    }
    return b;
}

static void emit_if(struct emitter* em, uint32_t n, const char* dest, uint32_t want) {
    const struct node* e = at(em, n);
    uint32_t           mark = scope_mark(em);
    char               test[CX_MAX];
    char               part[CX_MAX];
    if (e->kind == N_IFLET) {
        uint32_t vt = ntype(em, e->a);
        uint32_t inner = ty(em, vt)->kind == TY_OPT ? ty(em, vt)->a : TY_ERR;
        char     v[CX_MAX];
        xemit(em, e->a, v);
        if (is_ref_type(em, inner)) {
            snprintf(test, sizeof test, "%s != 0", v);
            snprintf(part, sizeof part, "%s", v);
        } else {
            snprintf(test, sizeof test, "%s.tag", v);
            snprintf(part, sizeof part, "%s.v", v);
        }
        eline(em, "if (%s) {", test);
        em->indent++;
        declare_local(em, e->tok, NULL, inner, part, 0);
    } else {
        uint32_t narrowed = emit_cond(em, e->a, test);
        eline(em, "if (%s) {", test);
        em->indent++;
        if (narrowed != 0) {
            bind_narrow(em, narrowed, ty(em, em->binds[narrowed].type)->a);
        }
    }
    semit(em, e->b, e->c == 0 ? NULL : dest, want);
    scope_release(em, mark);
    em->indent--;
    if (e->c == 0) {
        eline(em, "}");
        return;
    }
    eline(em, "} else {");
    em->indent++;
    semit(em, e->c, dest, want);
    eclose(em);
}

/* One arm's names bound to the variant's fields, read out of the
 * scrutinee as a let copies them. */
static void bind_arm(struct emitter* em, uint32_t arm, const char* s, uint32_t opt_elem) {
    const struct node* a = at(em, arm);
    char               part[CX_MAX];
    char               name[40];
    if (opt_elem != 0) {
        if (a->a != 0) {
            snprintf(part, sizeof part, is_ref_type(em, opt_elem) ? "%s" : "%s.v", s);
            declare_local(em, at(em, a->a)->tok, NULL, opt_elem, part, 0);
        }
        return;
    }
    uint32_t d = names_lookup(em->ck, a->tok);
    uint32_t f = d != 0 ? at(em, em->ck->defs[d].node)->a : 0;
    for (uint32_t p = a->a; p != 0 && f != 0; p = at(em, p)->next, f = at(em, f)->next) {
        uint32_t ft = field_type(em->ck, f);
        snprintf(part, sizeof part, "%s.u.%s.f_%s", s, tok_cstr(em, a->tok, name), "");
        tok_cstr(em, at(em, f)->tok, name);
        strncat(part, name, sizeof part - strlen(part) - 1);
        declare_local(em, at(em, p)->tok, NULL, read_type(em->ck, ft), part, 0);
    }
}

/* match as a chain of ifs on the tag, in source order (Decision: not a
 * switch, so that break and continue inside an arm reach the enclosing
 * loop); the arm that no tag reaches is a failed check, which
 * exhaustiveness makes unreachable. */
static void emit_match(struct emitter* em, uint32_t n, const char* dest, uint32_t want) {
    const struct node* e = at(em, n);
    uint32_t           st;
    char               s[CX_MAX];
    char               test[CX_MAX];
    through(em, e->a, s, &st);
    uint32_t opt_elem = ty(em, st)->kind == TY_OPT ? ty(em, st)->a : 0;
    uint32_t variants =
        ty(em, st)->kind == TY_ENUM ? at(em, at(em, em->ck->defs[ty(em, st)->a].node)->a)->a : 0;
    if (opt_elem == 0 && variants == 0) {
        type_refused(em, st);
        return;
    }
    for (uint32_t arm = e->b; arm != 0; arm = at(em, arm)->next) {
        const struct node* a = at(em, arm);
        uint32_t           mark = scope_mark(em);
        if (opt_elem != 0) {
            int some = tok_is(em->ck, a->tok, "Some");
            if (is_ref_type(em, opt_elem)) {
                snprintf(test, sizeof test, "%s %s 0", s, some ? "!=" : "==");
            } else {
                snprintf(test, sizeof test, "%s%s.tag", some ? "" : "!", s);
            }
        } else {
            uint32_t i = 0;
            for (uint32_t v = variants; v != 0 && !tok_eq(em->ck, at(em, v)->tok, a->tok);
                 v = at(em, v)->next)
            {
                i++;
            }
            snprintf(test, sizeof test, "%s.tag == %u", s, i);
        }
        eline(em, "%sif (%s) {", arm == e->b ? "" : "} else ", test);
        em->indent++;
        bind_arm(em, arm, s, opt_elem);
        semit(em, a->b, dest, want);
        scope_release(em, mark);
        em->indent--;
    }
    eline(em, "%s{", e->b == 0 ? "" : "} else ");
    em->indent++;
    emit_fail(em, "no arm");
    eclose(em);
}

/* for x in lo..hi, for x in xs over a fix or a view (each element copied),
 * loop and while: C loops, so break and continue are C's. */
void emit_loop(struct emitter* em, uint32_t n, int pushed) {
    const struct node* e = at(em, n);
    uint32_t           mark = scope_mark(em);
    uint32_t           body = e->kind == N_LOOP ? e->a : e->b;
    char               a[CX_MAX];
    char               b[CX_MAX];
    char               name[CX_MAX];
    if (e->kind == N_FOR && at(em, e->a)->kind == N_RANGE) {
        char lo[CX_MAX];
        char hi[CX_MAX];
        xemit(em, at(em, e->a)->a, lo);
        xemit(em, at(em, e->a)->b, hi);
        temp_init(em, TY_INT, lo, a);
        temp_init(em, TY_INT, hi, b);
        local_name(em, e->tok, NULL, name);
        eline(em, "for (int64_t %s = %s; %s < %s; %s++) {", name, a, name, b, name);
        em->indent++;
        bind_local(em, e->tok, NULL, TY_INT, name);
    } else if (e->kind == N_FOR) {
        uint32_t it;
        char     data[CX_MAX];
        char     len[CX_MAX];
        char     elem[CX_MAX];
        through(em, e->a, a, &it);
        if (ty(em, it)->kind == TY_CHAN) {
            refuse(em, E_COROUTINE, "Coroutine", "for over a chan (A6)");
            return;
        }
        if (!view_parts(em, a, it, data, len)) {
            return;
        }
        temp_init(em, TY_INT, len, b);
        snprintf(name, sizeof name, "t%u", ++em->temps);
        eline(em, "for (int64_t %s = 0; %s < %s; %s++) {", name, name, b, name);
        em->indent++;
        snprintf(elem, sizeof elem, "%s[%s]", data, name);
        declare_local(em, e->tok, NULL, read_type(em->ck, ty(em, it)->a), elem, 0);
    } else {
        eline(em, "for (;;) {");
        em->indent++;
        if (e->kind == N_WHILE) {
            xemit(em, e->a, a);
            eline(em, "if (!%s) {", a);
            em->indent++;
            eline(em, "break;");
            eclose(em);
        }
    }
    em->loops++;
    if (pushed) {
        for (uint32_t s = at(em, body)->b; s != 0; s = at(em, s)->next) {
            push_emit(em, s);
        }
    } else {
        emit_stmts(em, body, NULL, 0, 0);
    }
    em->loops--;
    scope_release(em, mark);
    eclose(em);
}

static void emit_assert(struct emitter* em, uint32_t n) {
    char     test[CX_MAX];
    uint32_t narrowed = emit_cond(em, at(em, n)->a, test);
    eline(em, "if (!(%s)) {", test);
    em->indent++;
    emit_fail(em, "assert failed");
    eclose(em);
    if (narrowed != 0) { /* until the enclosing block ends, as in check */
        bind_narrow(em, narrowed, ty(em, em->binds[narrowed].type)->a);
    }
}

/* panic m: the message through WRITE, then brk #0, so the fault record's
 * ELR is this site (lang.md 2). */
static void emit_panic(struct emitter* em, uint32_t n) {
    uint32_t m = at(em, n)->a;
    uint32_t view = type_new(em->ck, TY_VIEW, TY_BYTE, 0);
    char     v[CX_MAX];
    xemit(em, m, v);
    coerce(em, v, ntype(em, m), view, v);
    eline(em, "g_write(%s.data, %s.len);", v, v);
    eline(em, "__asm__ volatile(\"brk #0\");");
    eline(em, "__builtin_unreachable();");
}

/* a, b: the two values into the fields of a tuple destination. */
static void emit_multi(struct emitter* em, uint32_t n, const char* dest, uint32_t want) {
    uint32_t l = ty(em, want)->kind == TY_TUPLE ? ty(em, want)->a : 0;
    uint32_t i = 0;
    char     v[CX_MAX];
    for (uint32_t a = at(em, n)->a; a != 0; a = at(em, a)->next, i++) {
        xemit(em, a, v);
        if (dest != NULL && l != 0) {
            coerce(em, v, ntype(em, a), ty(em, l)->a, v);
            eline(em, "%s.r%u = %s;", dest, i, v);
        } else if (v[0] != 0 && !is_unit(ntype(em, a))) {
            eline(em, "(void)%s;", v);
        }
        if (l != 0) {
            l = ty(em, l)->b;
        }
    }
}

void semit(struct emitter* em, uint32_t n, const char* dest, uint32_t want) {
    const struct node* e = at(em, n);
    char               v[CX_MAX];
    switch (e->kind) {
        case N_LET:      emit_let(em, n); return;
        case N_ASSIGN:   emit_assign(em, n); return;
        case N_RETURN:   emit_return(em, n); return;
        case N_BREAK:    eline(em, "break;"); return;
        case N_CONTINUE: eline(em, "continue;"); return;
        case N_ASSERT:   emit_assert(em, n); return;
        case N_PANIC:    emit_panic(em, n); return;
        case N_IF:
        case N_IFLET:    emit_if(em, n, dest, want); return;
        case N_MATCH:    emit_match(em, n, dest, want); return;
        case N_SELECT:   refuse(em, E_COROUTINE, "Coroutine", "select (A6)"); return;
        case N_MULTI:    emit_multi(em, n, dest, want); return;
        case N_BLOCK:
            eopen(em);
            emit_stmts(em, n, dest, want, 0);
            eclose(em);
            return;
        case N_LOOP:
        case N_WHILE:
        case N_FOR:   emit_loop(em, n, 0); return;
        default:      break;
    }
    xemit(em, n, v);
    if (v[0] == 0 || is_unit(ntype(em, n))) {
        return;
    }
    if (dest == NULL) {
        eline(em, "(void)%s;", v);
        return;
    }
    coerce(em, v, ntype(em, n), want, v);
    eline(em, "%s = %s;", dest, v);
}

/* The statements of a block: each in order, the last into dest; a run of
 * sys calls pushed and flushed together (lang/ccall.c). */
void emit_stmts(struct emitter* em, uint32_t block, const char* dest, uint32_t want, int top) {
    uint32_t mark = scope_mark(em);
    uint32_t i = 0;
    uint32_t skip = 0;
    for (uint32_t s = at(em, block)->b; s != 0; s = at(em, s)->next) {
        i++;
        if (top) {
            em->ck->stmt = i;
        }
        if (skip > 0) {
            skip--;
            continue;
        }
        int last = at(em, s)->next == 0;
        if (!last || dest == NULL) {
            uint32_t k = run_emit(em, s);
            if (k != 0) {
                skip = k - 1;
                continue;
            }
        }
        semit(em, s, last ? dest : NULL, last ? want : 0);
    }
    scope_release(em, mark);
}
