/* lang/cexpr.c: the expressions and statements of the Garden app language
 * as C (docs/lang_plan.md A4), one function per node kind, mirroring
 * lang/expr.c's shape and reading the type the checker left on each node.
 * xemit emits the statements that compute an expression and names its
 * value as a C expression with no side effects, so that the value can be
 * read more than once and the order of evaluation is the order of the
 * statements. A possible Memory read is captured immediately. Any other
 * place's expression is read where it is used, so an
 * operand evaluated before one that may run code is read into a
 * temporary first (xoperand), and a place that is checked, an index's
 * base, an assignment's place and a push's slot, is emitted after the
 * parts that may change it (lang.md 2, "The order of evaluation"); semit
 * emits an expression as a statement whose value goes
 * to a destination, which is how a block, an if or a match becomes a
 * value without C's statement expressions. The calls are in lang/ccall.c;
 * the variable-size values, built on their data stacks where they go, in
 * lang/cstack.c: here a variable-size place is a pointer to its value, and
 * a new one in a value position is built on a temporary stack (xnew); the
 * coroutine forms of lang.md 4 in lang/cco.c. Every variable is declared
 * through cvar (lang/emit.c), which makes it a frame field inside a
 * coroutine. A value holding a handle that a let, an assignment, an
 * argument, a field, a push, a send or a return takes from a binding is
 * consumed there (consume, lang/emit.c), so the binding's exit drops
 * nothing; what a scope still holds at its exit is dropped (handle_drops).
 * Decisions where the plan leaves a choice open are marked "Decision:". */
#include <stdio.h>
#include <string.h>
#include "lang/emit.h"
#include "lang/num.h"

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

/* Only the innermost option can use a null pointer for None.
 * A surrounding option needs its own tag, even for Some None. */
static int ref_payload(const struct emitter* em, uint32_t t) {
    return ty(em, t)->kind == TY_REF || ty(em, t)->kind == TY_VIEW;
}

/* Whether v, an opt of the reference type inner, is Some (or None): the
 * pointer, or the offset of a link, against zero; a view is a pair, and
 * its data pointer is what None leaves null (lang/emit.c, ctype). */
static void ref_test(struct emitter* em, uint32_t inner, const char* v, int some, char* test) {
    snprintf(
        test,
        CX_MAX,
        "%s%s %s 0",
        v,
        ty(em, inner)->kind == TY_VIEW ? ".data" : "",
        some ? "!=" : "==");
}

void emit_fail(struct emitter* em, const char* what) {
    fail_line(em, what);
}

/* ---- the order of evaluation -------------------------------------------- */

static int is_literal(const struct emitter* em, uint32_t n);

/* Whether n is a call of the builtin named name. */
int is_builtin_call(struct emitter* em, uint32_t n, const char* name) {
    const struct node* e = at(em, n);
    if (e->kind != N_CALL || at(em, e->a)->kind != N_NAME) {
        return 0;
    }
    uint32_t s = builtin_of(em->ck, n);
    return s && strcmp(sys_at(s)->name, name) == 0;
}

/* Whether evaluating n may run code that writes what an operand before it
 * names (lang.md 2, "The order of evaluation"): a call, a block, a branch,
 * an assignment, a push or trim, a suspension, a move out of a field. A
 * literal, a name, a field, an index, an operator, a conversion, Some and
 * a construction of such operands only read, or end the cell. */
int may_run(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    /* Bound: the walk descends the operands, which the parser bounded in
     * depth. */
    switch (e->kind) {
        case N_INT:
        case N_DEC:
        case N_STR:
        case N_BOOL:
        case N_NAME:   return 0;
        case N_FIELD:  return is_taken(em->st, n) || may_run(em, e->a);
        case N_INDEX:  return is_taken(em->st, n) || may_run(em, e->a) || may_run(em, e->b);
        case N_RANGE:
        case N_BINARY: return may_run(em, e->a) || may_run(em, e->b);
        case N_UNARY:
        case N_NAMED:  return may_run(em, e->a);
        case N_CONS:   return may_run_list(em, e->a); /* its fields */
        case N_CALL:   {
            uint32_t tok = at(em, e->a)->tok;
            if (em->ck->u->toks[tok].kind != T_UPPER) {
                if (bind_find(em, tok) != 0 || names_lookup(em->ck, tok) != 0) {
                    return 1;
                }
                uint32_t s = sys_lookup(tok_text(em->ck, tok), (uint32_t)tok_len(em->ck, tok));
                if (s != 0 && sys_at(s)->special == SB_EMPTY) {
                    return 0; /* an empty buffer or array: its operand is a type */
                }
                if (s == 0 || sys_at(s)->special != SB_CONV) {
                    return 1;
                }
            }
            return may_run_list(em, e->b); /* Some v, or a conversion */
        }
        default: return 1;
    }
}

/* may_run of any of the operands n.. of a list. */
int may_run_list(struct emitter* em, uint32_t n) {
    /* Bound: a list is as long as the parser bounded it. */
    for (; n != 0; n = at(em, n)->next) {
        if (may_run(em, n)) {
            return 1;
        }
    }
    return 0;
}

/* An operand evaluated before others, later_runs when one of them may run
 * code (may_run): its value read into a temporary there, so that the
 * value is the one it had when it was evaluated. A literal is its value,
 * and a variable-size value is its pointer, read in place. */
void xoperand(struct emitter* em, uint32_t n, int later_runs, char* out) {
    xemit(em, n, out);
    uint32_t t = ntype(em, n);
    if (!later_runs || out[0] == 0 || is_unit(t) || is_literal(em, n) || at(em, n)->kind == N_BOOL
        || varsize(em, t))
    {
        return;
    }
    char tmp[CX_MAX];
    temp_init(em, t, out, tmp);
    strcpy(out, tmp);
}

/* ---- literals ---------------------------------------------------------- */

static int is_literal(const struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    if (e->kind == N_INT || e->kind == N_DEC) {
        return e->a == 0; /* a number with a unit is folded, not written out (xunit) */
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
        tok_u64(em->ck->u, at(em, inner)->tok, &v);
        snprintf(out, CX_MAX, "(%s)%s%llu.0", cb, sign, (unsigned long long)v);
        return;
    }
    uint64_t mag = 0;
    tok_u64(em->ck->u, at(em, inner)->tok, &mag);
    if (t == TY_INT && negative && mag == (1ull << 63)) {
        strcpy(out, "(-9223372036854775807LL - 1)");
        return;
    }
    int is_unsigned = t == TY_BYTE || t == TY_U16 || t == TY_U32 || t == TY_U64;
    snprintf(
        out, CX_MAX, "(%s)%s%llu%s", cb, sign, (unsigned long long)mag, is_unsigned ? "ULL" : "LL");
}

/* The bytes a string token denotes, counted; an unknown escape is reported
 * where it stands. */
static uint32_t str_count(struct emitter* em, const struct tok* tk) {
    const char* s = em->ck->u->src + tk->off + 1; /* inside the quotes */
    uint32_t    len = tk->len - 2;
    uint32_t    count = 0;
    for (uint32_t i = 0; i < len; i++) {
        if (s[i] == '\\') {
            if (i + 1 >= len || str_escape(s[i + 1]) < 0) {
                check_error(
                    em->ck, 10, "Literal", "unknown escape \\%c", i + 1 < len ? s[i + 1] : ' ');
                break;
            }
            i++;
        }
        count++;
    }
    return count;
}

/* The bytes of a string token as C initializers, 20 to a line, k counting
 * them across the tokens of one literal of total bytes. */
static void str_bytes(struct emitter* em, const struct tok* tk, uint32_t* k, uint32_t total) {
    const char* s = em->ck->u->src + tk->off + 1;
    uint32_t    len = tk->len - 2;
    for (uint32_t i = 0; i < len && *k < total; i++, (*k)++) {
        int c = (uint8_t)s[i];
        if (s[i] == '\\' && i + 1 < len) {
            c = str_escape(s[i + 1]);
            i++;
        }
        eprintf(em, "%s%d%s", *k % 20 == 0 ? "    " : " ", c, *k + 1 < total ? "," : "");
        if (*k % 20 == 19 || *k + 1 == total) {
            eput(em, "\n");
        }
    }
}

/* String literals as static data: the bytes alone, read-only, since a
 * literal is a str (lang.md 3, "Slices"), which nothing writes through;
 * the count literals n.. joined as one, which is what a print of literals
 * alone writes (lang/ccall.c xprint). data names the bytes and len their
 * count. */
void xstr_cat(struct emitter* em, uint32_t n, uint32_t count, char* data, char* len) {
    const struct tok* toks = em->ck->u->toks;
    uint32_t          total = 0;
    uint32_t          k = 0;
    uint32_t          a = n;
    for (uint32_t i = 0; i < count && a != 0; i++, a = at(em, a)->next) {
        uint32_t tk = str_literal_tok(em->ck, a); /* the caller checked: a literal */
        total += tk != 0 ? str_count(em, &toks[tk]) : 0;
    }
    uint32_t id = ++em->strings;
    if (total == 0) {
        eline(em, "static const uint8_t s%u[1] = { 0 };", id);
    } else {
        eline(em, "static const uint8_t s%u[%u] = {", id, total);
        a = n;
        for (uint32_t i = 0; i < count && a != 0; i++, a = at(em, a)->next) {
            uint32_t tk = str_literal_tok(em->ck, a);
            if (tk != 0) {
                str_bytes(em, &toks[tk], &k, total);
            }
        }
        eline(em, "};");
    }
    snprintf(data, CX_MAX, "s%u", id);
    snprintf(len, CX_MAX, "(int64_t)%u", total);
}

/* A string literal where its value is read: a str borrowing its static
 * bytes, which binding it copies none of (lang.md 3, "Slices"). */
static void xstr(struct emitter* em, uint32_t n, char* out) {
    char data[CX_MAX];
    char len[CX_MAX];
    char init[CX_MAX * 2 + 24];
    xstr_cat(em, n, 1, data, len);
    snprintf(init, sizeof init, "g_slice_lend(%s, %s)", data, len);
    temp_init(em, type_new(em->ck, TY_SLICE, TY_BYTE, 0), init, out);
}

/* ---- names, fields, indexes ------------------------------------------- */

/* The zero value of an opt or an enum constructor without fields: a
 * cleared temporary with the tag set (Decision: memset, so that no byte of
 * it is indeterminate). */
static void xzero(struct emitter* em, uint32_t t, uint64_t tag, char* out) {
    const struct type* x = ty(em, t);
    char               cb[CX_MAX];
    if (x->kind == TY_OPT && (ty(em, x->a)->kind == TY_REF || ty(em, x->a)->kind == TY_LINK)) {
        snprintf(out, CX_MAX, "(%s)0", ctype(em, x->a, cb));
        return;
    }
    temp_new(em, t, out);
    eline(em, "memset(&%s, 0, sizeof %s);", out, out);
    if (x->kind == TY_ENUM) {
        eline(em, "%s.tag = %lluu;", out, (unsigned long long)tag);
    }
}

/* A folded scalar of type t, its bits as a constant keeps them (struct
 * def.value), as a C literal of that type. */
static void xscalar(struct emitter* em, uint32_t t, uint64_t bits, char* out) {
    char cb[CX_MAX];
    ctype(em, t, cb);
    if (type_is_float(t)) {
        double f;
        char   g[NUM_G17_MAX];
        memcpy(&f, &bits, sizeof f);
        num_g17(f, g); /* "%.17g", by lang's own code (lang/num.h) */
        snprintf(out, CX_MAX, "(%s)%s", cb, g);
        if (strpbrk(g, ".en") == NULL) {
            strcat(out, ".0"); /* an integral double stays a floating literal */
        }
        return;
    }
    if (t == TY_BYTE || t == TY_U16 || t == TY_U32 || t == TY_U64) {
        snprintf(out, CX_MAX, "(%s)%lluULL", cb, (unsigned long long)bits);
        return;
    }
    int64_t i;
    memcpy(&i, &bits, sizeof i);
    if (t == TY_BOOL) {
        snprintf(out, CX_MAX, "(%s)%d", cb, i != 0);
    } else if (i == INT64_MIN) {
        strcpy(out, "(-9223372036854775807LL - 1)");
    } else {
        snprintf(out, CX_MAX, "(%s)%lldLL", cb, (long long)i);
    }
}

bool build_constant(struct emitter* em, uint32_t d) {
    uint32_t t = em->ck->defs[d].type;
    if (ty(em, t)->kind == TY_REC) {
        char name[DEF_STR_MAX];
        refuse(
            em,
            E_PROG,
            "Prog",
            "%s: a constant of a record, which no program reads yet",
            def_str(em->ck, d, name));
        return false;
    }
    return true;
}

/* A constant where its name stands: the folded value as a C literal of its
 * type, since a constant has no storage (lang.md 2; lang/const.c); a
 * string constant is its literal, emitted as the literal would be. A
 * constant of a rec cannot yet be emitted in a program. */
static void xconst(struct emitter* em, uint32_t d, char* out) {
    const struct def* def = &em->ck->defs[d];
    uint32_t          t = def->type;
    if (t == TY_ERR) {
        strcpy(out, "0");
        return;
    }
    if (!build_constant(em, d)) {
        strcpy(out, "0");
        return;
    }
    uint8_t blob[32];
    if (const_blob(em->ck, d, blob)) {
        /* a blob constant: its slot's slice, a store blob's mapped at the
         * cell's first use of it (lang/emit.c, emit_assets) */
        uint32_t slot = 0;
        while (slot < em->blob_count && memcmp(em->blobs[slot], blob, 32) != 0) {
            slot++;
        }
        snprintf(out, CX_MAX, "(*g_blob(%u))", slot);
        return;
    }
    if (ty(em, t)->kind == TY_SLICE) {
        xstr(em, (uint32_t)def->value, out); /* a string constant: its literal */
        return;
    }
    xscalar(em, t, def->value, out);
}

/* A number with a unit, "12ms": the folded product as a C literal of the
 * unit's type (lang.md 2, "Units"; lang/const.c). */
static void xunit(struct emitter* em, uint32_t n, char* out) {
    xscalar(em, ntype(em, n), unit_bits(em->ck, n), out);
}

static void xname(struct emitter* em, uint32_t n, char* out, int borrow) {
    uint32_t tok = at(em, n)->tok;
    char     name[40];
    if (tok_kind(em, tok) == T_UPPER) {
        uint32_t d = names_lookup(em->ck, tok);
        if (d != 0 && em->ck->defs[d].kind == D_CONST) {
            xconst(em, d, out);
            return;
        }
        if (varsize(em, ntype(em, n))) {
            xnew(em, n, out); /* None or a fieldless variant of a sized type */
            return;
        }
        if (tok_is(em->ck, tok, "None")) {
            xzero(em, ntype(em, n), 0, out);
            return;
        }
        uint64_t tag = d != 0 ? variant_tag(em->ck->u, em->ck->defs[d].node) : 0;
        xzero(em, ntype(em, n), tag, out);
        return;
    }
    uint32_t b = bind_find(em, tok);
    if (b != 0) {
        const struct ebind* eb = &em->binds[b];
        if (eb->kind == EB_NARROW) {
            const struct ebind* base = &em->binds[eb->node];
            if (ref_payload(em, eb->type)) {
                snprintf(out, CX_MAX, "%s", base->cname);
            } else if (varsize(em, eb->type)) {
                snprintf(out, CX_MAX, "(&%s->v)", base->cname);
            } else {
                snprintf(out, CX_MAX, "%s.v", base->cname);
            }
            return;
        }
        snprintf(out, CX_MAX, "%s", eb->cname);
        return;
    }
    uint32_t d = names_lookup(em->ck, tok);
    def_cstr(em, d, name);
    if (em->ck->defs[d].needs_init) {
        char why[96];
        snprintf(
            why,
            sizeof why,
            "global %.*s used before initialization",
            tok_len(em->ck, tok),
            tok_text(em->ck, tok));
        eline(em, "if (!g_ready_%s) {", name);
        em->indent++;
        fail_line(em, why);
        eclose(em);
    }
    if (em->ck->defs[d].kind == D_PERSIST && ty(em, ntype(em, n))->kind == TY_SLICE) {
        if (!borrow) {
            snprintf(out, CX_MAX, "(*gv_%s)", name);
            return;
        }
        char init[CX_MAX];
        snprintf(init, sizeof init, "g_slice_borrow(gv_%s)", name);
        temp_init(em, ntype(em, n), init, out);
        return;
    }
    snprintf(out, CX_MAX, "gv_%s", name);
}

static void xraw(struct emitter* em, uint32_t n, char* out);

/* The base of a field or index, read through a reference: "(*p)" for a
 * fixed-size value; a variable-size one is its pointer either way. */
void through(struct emitter* em, uint32_t n, char* out, uint32_t* t) {
    xraw(em, n, out);
    *t = ntype(em, n);
    if (ty(em, *t)->kind == TY_REF) {
        *t = ty(em, *t)->a;
        if (!varsize(em, *t)) {
            char tmp[CX_MAX];
            snprintf(tmp, sizeof tmp, "(*%s)", out);
            strcpy(out, tmp);
        }
    }
}

const char* lvalue(struct emitter* em, const char* s, uint32_t t, char* buf) {
    if (varsize(em, t)) {
        snprintf(buf, CX_MAX, "(*%s)", s);
    } else {
        snprintf(buf, CX_MAX, "%s", s);
    }
    return buf;
}

/* A place grown by a suffix; when the text would overflow, the base is
 * taken by address into a pointer first, so that it stays a place. */
static void place_grow(struct emitter* em, uint32_t base_type, char* base, const char* suffix) {
    if (strlen(base) + strlen(suffix) + 8 > CX_MAX) {
        char cb[CX_MAX];
        char p[CX_MAX];
        char init[CX_MAX + 4];
        snprintf(init, sizeof init, "&%s", base);
        ctype(em, base_type, cb);
        strcat(cb, "*");
        temp_c(em, cb, init, p);
        snprintf(base, CX_MAX, "(*%s)", p);
    }
    strcat(base, suffix);
}

/* An arr or buffer without a count is a pointer to its length, with the
 * elements following it in memory (lang.md 3); one with a count holds
 * them inline. */
int view_parts(struct emitter* em, const char* s, uint32_t t, char* data, char* len) {
    char cb[CX_MAX];
    char lv[CX_MAX];
    switch (ty(em, t)->kind) {
        case TY_FIX:
            /* a holder of slices is its pointer (lang/stacks.c is_holder) */
            snprintf(data, CX_MAX, "%s.a", lvalue(em, s, t, lv));
            snprintf(len, CX_MAX, "(int64_t)%u", ty(em, t)->b);
            return 1;
        case TY_BOUND:
            snprintf(data, CX_MAX, "%s.b", s);
            snprintf(len, CX_MAX, "%s.len", s);
            return 1;
        case TY_VIEW:
            snprintf(data, CX_MAX, "%s.data", s);
            snprintf(len, CX_MAX, "%s.len", s);
            return 1;
        case TY_SLICE:
            /* a borrow, its elements read where the head says (lang/emit.c
             * slice_decl): s is an lvalue, a local or a temporary */
            snprintf(data, CX_MAX, "((%s*)g_slice_data(&%s))", ctype(em, ty(em, t)->a, cb), s);
            snprintf(len, CX_MAX, "g_slice_len(&%s)", s);
            return 1;
        case TY_ARR:
        case TY_VEC:
            snprintf(data, CX_MAX, "((%s*)(%s + 1))", ctype(em, ty(em, t)->a, cb), s);
            snprintf(len, CX_MAX, "%s->len", s);
            return 1;
        default: type_refused(em, t); return 0;
    }
}

static void xindex_at(struct emitter* em, uint32_t n, char* out, int raw, uint32_t* decl);

/* A slice read out of a field or an element, the place at out: a borrow
 * of what it holds into a temporary (lang/emit.c slice_decl), since a
 * holder's slice is an offset from its own address, which a copy of its
 * 16 bytes would not keep. */
static void slice_read(struct emitter* em, uint32_t t, char* out) {
    char init[CX_MAX + 24];
    snprintf(init, sizeof init, "g_slice_borrow(&%s)", out);
    temp_init(em, t, init, out);
}

/* The declared type of the field tok of the rec t, or TY_ERR. */
static uint32_t field_decl(struct emitter* em, uint32_t t, uint32_t tok) {
    if (ty(em, t)->kind != TY_REC) {
        return TY_ERR;
    }
    uint32_t fields = at(em, at(em, em->ck->defs[ty(em, t)->a].node)->a)->a;
    for (uint32_t p = fields; p != 0; p = at(em, p)->next) {
        if (tok_eq(em->ck, at(em, p)->tok, tok)) {
            return field_type(em->ck, p);
        }
    }
    return TY_ERR;
}

/* x.f as the field's own lvalue, with its declared type: a link field is
 * its int32_t here, read as a reference by xfield. */
void xplace(struct emitter* em, uint32_t n, char* out, uint32_t* decl) {
    const struct node* e = at(em, n);
    uint32_t           bt;
    char               name[40];
    char               suffix[48];
    char               base[CX_MAX];
    *decl = TY_ERR;
    if (e->kind == N_INDEX) {
        xindex_at(em, n, out, 1, decl);
        return;
    }
    through(em, e->a, base, &bt);
    lvalue(em, base, bt, out);
    *decl = field_decl(em, bt, e->tok);
    if (*decl == TY_ERR) {
        return; /* reported by the checker */
    }
    snprintf(suffix, sizeof suffix, ".f_%s", tok_cstr(em, e->tok, name));
    type_refused(em, *decl);
    place_grow(em, bt, out, suffix);
}

static void xfield(struct emitter* em, uint32_t n, char* out) {
    const struct node* e = at(em, n);
    uint32_t           bt;
    uint32_t           decl;
    char               tmp[CX_MAX];
    if (tok_is(em->ck, e->tok, "len")
        && type_is_sized(em->ck, type_through(em->ck, ntype(em, e->a))))
    {
        char data[CX_MAX];
        char len[CX_MAX];
        through(em, e->a, out, &bt);
        if (view_parts(em, out, bt, data, len))
            strcpy(out, len);
        return;
    }
    xplace(em, n, out, &decl);
    if (decl == TY_ERR) {
        return;
    }
    /* An opt field a condition narrowed (lang/expr.c check_cond) reads as
     * its value, as a narrowed name does (xname, EB_NARROW): the opt of a
     * ref or a view is the pointer or the pair itself, null for None, and
     * any other opt's value is .v. A link's read is the same either way. */
    uint32_t t = ntype(em, n);
    int narrowed = ty(em, decl)->kind == TY_OPT && ty(em, t)->kind != TY_OPT && !is_ref_type(em, t);
    if (ty(em, decl)->kind == TY_SLICE) {
        slice_read(em, decl, out);
        return;
    }
    if (ty(em, decl)->kind == TY_LINK
        || (ty(em, decl)->kind == TY_OPT && ty(em, ty(em, decl)->a)->kind == TY_LINK))
    {
        link_read(em, ntype(em, n), out, out);
    } else if (varsize(em, decl)) {
        snprintf(tmp, sizeof tmp, "(&%s%s)", out, narrowed ? ".v" : "");
        strcpy(out, tmp);
    } else if (narrowed) {
        snprintf(tmp, sizeof tmp, "%s.v", out);
        strcpy(out, tmp);
    }
}

/* Follow an inline field or array to the first indirection. Only there
 * can the place be in a Memory object. The header of a borrow is local. */
static uint32_t indirect(struct emitter* em, uint32_t n) {
    if (at(em, n)->kind == N_FIELD
        && type_is_sized(em->ck, type_through(em->ck, ntype(em, at(em, n)->a))))
        return 0; /* .len reads the local header or a constant */
    while (at(em, n)->kind == N_FIELD || at(em, n)->kind == N_INDEX) {
        n = at(em, n)->a;
        if (type_is_reference(em->ck, ntype(em, n)))
            return ntype(em, n);
    }
    /* copy of a ref dereferences it. A copied slice or view already
     * has its own array, independent of the original header. */
    if (at(em, n)->kind == N_PREFIX && tok_kind(em, at(em, n)->tok) == T_COPY
        && ty(em, ntype(em, at(em, n)->a))->kind == TY_REF)
        return ntype(em, at(em, n)->a);
    return 0;
}

/* xs[i] with 0 <= i < len checked, xs[lo..hi] as a view with 0 <= lo <= hi
 * <= len checked: every index is bounds-checked (lang.md 5; the removal
 * of checks a linear fact proves waits for a measurement that finds one
 * worth removing, docs/measurements/lang-a5-growable-values.md). The base
 * is an arr, a buffer or a view, through a reference or not;
 * every element is fixed-size (lang/stacks.c), so an element is an lvalue.
 * The index is evaluated before the base (lang.md 2, "The order of
 * evaluation"): the base, a slice or an element of a buffer, is checked
 * against the length it has after whatever the index ran, as it is read. */
static void xindex_at(struct emitter* em, uint32_t n, char* out, int raw, uint32_t* decl) {
    const struct node* e = at(em, n);
    uint32_t           bt;
    char               base[CX_MAX];
    char               data[CX_MAX];
    char               len[CX_MAX];
    char               i[CX_MAX];
    *decl = TY_ERR;
    if (at(em, e->b)->kind == N_RANGE) {
        char lo[CX_MAX];
        char hi[CX_MAX];
        char vb[CX_MAX];
        char a[CX_MAX];
        char b[CX_MAX];
        char n_[CX_MAX];
        xoperand(em, at(em, e->b)->a, may_run(em, at(em, e->b)->b), a);
        xemit(em, at(em, e->b)->b, b);
        /* the bounds in temporaries: xs[0..xs.len] compares len with itself */
        temp_init(em, TY_INT, a, lo);
        temp_init(em, TY_INT, b, hi);
        through(em, e->a, base, &bt);
        if (!view_parts(em, base, bt, data, len)) {
            strcpy(out, "0");
            return;
        }
        temp_init(em, TY_INT, len, n_);
        eline(em, "if (!(%s >= 0 && %s <= %s && %s <= %s)) {", lo, lo, hi, hi, n_);
        em->indent++;
        emit_fail(em, "slice out of bounds");
        eclose(em);
        if (ty(em, ntype(em, n))->kind == TY_SLICE) {
            char init[CX_MAX * 6 + 64];
            char cb[CX_MAX];
            snprintf(
                init,
                sizeof init,
                "g_slice_range(&%s, %s + %s, %s - %s, sizeof(%s))",
                ty(em, bt)->kind == TY_SLICE ? base : em->slice_base,
                data,
                lo,
                hi,
                lo,
                ctype(em, ty(em, bt)->a, cb));
            temp_init(em, ntype(em, n), init, out);
            return;
        }
        temp_new(em, ntype(em, n), out);
        ctype(em, ntype(em, n), vb);
        eline(em, "%s.data = %s + %s;", out, data, lo);
        eline(em, "%s.len = %s - %s;", out, hi, lo);
        return;
    }
    xoperand(em, e->b, may_run(em, e->a), i);
    through(em, e->a, base, &bt);
    if (!view_parts(em, base, bt, data, len)) {
        strcpy(out, "0");
        return;
    }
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
    /* The base is evaluated last. Inline fields and indices on the
     * way back out preserve this header for a borrow of the part. */
    if (ty(em, bt)->kind == TY_SLICE)
        strcpy(em->slice_base, base);
    snprintf(out, CX_MAX, "%s[%s]", data, i);
    *decl = type_is_sized(em->ck, bt) ? ty(em, bt)->a : TY_ERR;
    if (raw || *decl == TY_ERR) {
        return;
    }
    if (ty(em, *decl)->kind == TY_SLICE) {
        slice_read(em, *decl, out);
        return;
    }
    if (varsize(em, *decl)) {
        char tmp[CX_MAX];
        snprintf(tmp, sizeof tmp, "(&%s)", out); /* a holder of slices is its pointer */
        strcpy(out, tmp);
        return;
    }
    if (ty(em, *decl)->kind == TY_LINK
        || (ty(em, *decl)->kind == TY_OPT && ty(em, ty(em, *decl)->a)->kind == TY_LINK))
    {
        link_read(em, ntype(em, n), out, out);
    }
}

static void xindex(struct emitter* em, uint32_t n, char* out) {
    uint32_t decl;
    xindex_at(em, n, out, 0, &decl);
}

/* A field or element a move takes (lang/roots.c move_check, lang.md 4):
 * its value into a temporary and the place None, before the value goes,
 * so that no handle is held in two places while it does. */
static void xtake(struct emitter* em, uint32_t n, char* out) {
    /* The mark is the node's, and every instance of a generic function has
     * the node: only one whose type holds a handle takes. */
    if (!is_taken(em->st, n) || ty(em, ntype(em, n))->kind != TY_OPT
        || !has_handle(em->st, ntype(em, n)))
    {
        return;
    }
    char place[CX_MAX];
    strcpy(place, out);
    temp_init(em, ntype(em, n), place, out);
    eline(em, "memset(&%s, 0, sizeof %s);", place, place);
}

/* ---- conversions --------------------------------------------------------- */

void value_conversion(struct emitter* em, uint32_t from, uint32_t to) {
    const struct type* t = ty(em, to);
    if (varsize(em, to) && from != to) {
        /* Decision: a variable-size opt or packed value is built only
         * where it goes (a binding, a field, a pushed element, an
         * assignment, lang/cstack.c); converting a value to one in a
         * value position would need a stack lang/stacks.c did not
         * give it. An explicit Some is a new value, which has one. */
        char x[TYPE_STR_MAX];
        char y[TYPE_STR_MAX];
        check_error(
            em->ck,
            E_STACKS,
            "Stacks",
            "%s converted to %s here needs %s",
            type_str(em->ck, from, x),
            type_str(em->ck, to, y),
            t->kind == TY_OPT ? "an explicit Some" : "a binding first");
    }
}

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
            if (ty(em, from)->kind == TY_OPT && ty(em, ty(em, from)->a)->kind == TY_CAP
                && ty(em, t->a)->kind == TY_CAP)
            {
                /* an opt of another kind of capability (cap Memory where
                 * cap Any is wanted): the same handle in the other struct */
                temp_new(em, to, out);
                eline(em, "%s.tag = %s.tag;", out, tmp);
                eline(em, "%s.v = %s.v;", out, tmp);
                return;
            }
            /* Some of an option adds an outer tag. Only pass an
             * existing option through when it is not the payload. */
            if ((ty(em, from)->kind == TY_OPT && from != t->a) || ty(em, t->a)->kind == TY_LINK) {
                strcpy(out, tmp);
                return;
            }
            if (ref_payload(em, t->a)) {
                /* a reference is its own opt, 0 for None: Some is the
                 * reference, so a sized value becomes its view and a place
                 * its ref as where the reference itself is wanted */
                coerce(em, tmp, from, t->a, out);
                return;
            }
            if (varsize(em, to)) {
                break; /* refused below: built only where it goes */
            }
            coerce(em, tmp, from, t->a, tmp);
            temp_new(em, to, out);
            eline(em, "memset(&%s, 0, sizeof %s);", out, out);
            eline(em, "%s.tag = 1;", out);
            eline(em, "%s.v = %s;", out, tmp);
            return;
        case TY_REF:
            if (ty(em, from)->kind == TY_REF || varsize(em, from)) {
                strcpy(out, tmp); /* a variable-size place is its pointer */
                return;
            }
            snprintf(out, CX_MAX, "&%s", tmp); /* a place at a ref parameter */
            return;
        case TY_VIEW: {
            uint32_t v = type_through(em->ck, from);
            if (ty(em, from)->kind == TY_REF && !varsize(em, v)) {
                snprintf(tmp, sizeof tmp, "(*%s)", s);
            }
            if (!view_parts(em, tmp, v, data, len)) {
                strcpy(out, "0");
                return;
            }
            temp_new(em, to, out);
            if (ty(em, v)->kind == TY_SLICE) {
                /* the emitter's own reading of a slice as bytes, which the
                 * checker never lets a program write through */
                char cb[CX_MAX];
                eline(em, "%s.data = (%s*)%s;", out, ctype(em, t->a, cb), data);
            } else {
                eline(em, "%s.data = %s;", out, data);
            }
            eline(em, "%s.len = %s;", out, len);
            return;
        }
        case TY_SLICE: {
            /* an arr, a buffer or a view borrowed as a slice (lang.md 3) */
            uint32_t v = type_through(em->ck, from);
            char     init[CX_MAX * 2 + 24];
            if (ty(em, v)->kind == TY_SLICE) {
                strcpy(out, tmp);
                return;
            }
            if (ty(em, from)->kind == TY_REF && !varsize(em, v)) {
                snprintf(tmp, sizeof tmp, "(*%s)", s);
            }
            if (!view_parts(em, tmp, v, data, len)) {
                strcpy(out, "0");
                return;
            }
            snprintf(init, sizeof init, "g_slice_lend(%s, %s)", data, len);
            temp_init(em, to, init, out);
            return;
        }
        case TY_TUPLE:
            if (ty(em, from)->kind == TY_TUPLE) {
                /* two results as two of other types, a part at a time: a
                 * call's arr byte where the result wants a str (lang/roots.c
                 * as_borrow roots it) */
                uint32_t fl = ty(em, from)->a;
                uint32_t tl = t->a;
                uint32_t i = 0;
                char     part[CX_MAX];
                char     src[CX_MAX];
                temp_new(em, to, out);
                for (; fl != 0 && tl != 0; fl = ty(em, fl)->b, tl = ty(em, tl)->b, i++) {
                    snprintf(src, sizeof src, "%s.r%u", tmp, i);
                    coerce(em, src, ty(em, fl)->a, ty(em, tl)->a, part);
                    eline(em, "%s.r%u = %s;", out, i, part);
                }
                return;
            }
            break;
        case TY_LINK:
            /* a reference into a link field: only emit_assign and xcons
             * know the field's address (lang/cstack.c) */
            check_error(em->ck, E_STACKS, "Stacks", "a link is stored only into a field");
            strcpy(out, "0");
            return;
        default: break;
    }
    value_conversion(em, from, to);
    strcpy(out, tmp);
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
    xoperand(em, e->a, may_run(em, e->b), a);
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

/* & | ^ << >> on an unsigned type (lang.md 2): C's, cast back to the
 * type, since C promotes a byte and a u16 to int, where the widest
 * shift, 0xffff << 15, still fits. A shift drops the bits it moves past
 * the width, and a count of the width or more ends the cell at the site,
 * as a zero divisor does, where C's behavior is undefined. */
static void xbits(struct emitter* em, uint32_t n, char* out) {
    const struct node* e = at(em, n);
    uint32_t           t = ntype(em, n);
    uint8_t            op = tok_kind(em, e->tok);
    char               a[CX_MAX];
    char               b[CX_MAX];
    char               ct[CX_MAX];
    char               init[CX_MAX * 3 + 16];
    xoperand(em, e->a, may_run(em, e->b), a);
    xemit(em, e->b, b);
    if (op == T_SHL || op == T_SHR) {
        unsigned width = t == TY_BYTE ? 8 : t == TY_U16 ? 16 : t == TY_U32 ? 32 : 64;
        eline(em, "if (%s >= %u) {", b, width);
        em->indent++;
        emit_fail(em, "shift by the width or more");
        eclose(em);
    }
    const char* sym =
        op == T_AMP     ? "&"
        : op == T_BAR   ? "|"
        : op == T_CARET ? "^"
        : op == T_SHL   ? "<<"
                        : ">>";
    snprintf(init, sizeof init, "(%s)(%s %s %s)", ctype(em, t, ct), a, sym, b);
    temp_init(em, t, init, out);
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
    if (op == T_AMP || op == T_BAR || op == T_CARET || op == T_SHL || op == T_SHR) {
        xbits(em, n, out);
        return;
    }
    xoperand(em, e->a, may_run(em, e->b), a);
    xemit(em, e->b, b);
    const char* sym =
        op == T_EQEQ ? "=="
        : op == T_NE ? "!="
        : op == T_LT ? "<"
        : op == T_LE ? "<="
        : op == T_GT ? ">"
                     : ">=";
    const char* field = type_is_tag_only(em->ck, ntype(em, e->a)) ? ".tag" : "";
    snprintf(init, sizeof init, "(uint8_t)(%s%s %s %s%s)", a, field, sym, b, field);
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

/* The field of a construction's argument a: the next positional one, or
 * the named one; 0 when the checker reported it. */
static uint32_t cons_field(struct emitter* em, uint32_t fields, uint32_t a, uint32_t* next) {
    uint32_t field = *next;
    if (at(em, a)->kind == N_NAMED) {
        for (field = fields; field != 0 && !tok_eq(em->ck, at(em, field)->tok, at(em, a)->tok);
             field = at(em, field)->next)
        {}
        return field;
    }
    if (*next != 0) {
        *next = at(em, *next)->next;
    }
    return field;
}

/* The fields a named construction leaves out, which the checker saw have
 * zero values (lang/const.c), zeroed one by one: a fixed-size field by a
 * memset of the field, a variable-size one by its empty value. Decision:
 * each omitted field alone rather than the whole value at once, so that a
 * given field built in place from the place being assigned over ("x =
 * Item { s = x.s }") is never cleared before it is read; a variant's
 * fixed-size fields were cleared with the variant. */
static void cons_zero(
    struct emitter* em, uint32_t n, uint32_t fields, const char* prefix, int variant) {
    const struct node* e = at(em, n);
    char               place[CX_MAX];
    char               ptr[CX_MAX];
    char               name[40];
    if (e->a != 0 && at(em, e->a)->kind != N_NAMED) {
        return; /* positional: every field is given; "Item { }" names none */
    }
    for (uint32_t f = fields; f != 0; f = at(em, f)->next) {
        int given = 0;
        for (uint32_t a = e->a; a != 0 && !given; a = at(em, a)->next) {
            given = tok_eq(em->ck, at(em, a)->tok, at(em, f)->tok);
        }
        uint32_t ft = field_type(em->ck, f);
        if (given || ft == TY_ERR || (variant && !varsize(em, ft))) {
            continue;
        }
        snprintf(place, sizeof place, "%sf_%s", prefix, tok_cstr(em, at(em, f)->tok, name));
        if (varsize(em, ft)) {
            snprintf(ptr, sizeof ptr, "(&%s)", place);
            vzero(em, ft, ptr);
        } else {
            eline(em, "memset(&%s, 0, sizeof %s);", place, place);
        }
    }
}

/* The definition the construction n builds, its fields and, for a
 * variant, its tag; 0 when the checker reported it. */
static uint32_t cons_def(struct emitter* em, uint32_t n, uint32_t* fields, uint64_t* tag) {
    const struct node* e = at(em, n);
    uint32_t           d = names_lookup(em->ck, e->tok);
    *fields = 0;
    *tag = 0;
    if (d == 0 || ntype(em, n) == TY_ERR) {
        return 0;
    }
    d = def_in_type(em->ck, ntype(em, n), d); /* of a generic type, its instance's fields */
    if (em->ck->defs[d].kind == D_VARIANT) {
        *tag = variant_tag(em->ck->u, em->ck->defs[d].node);
        *fields = at(em, em->ck->defs[d].node)->a;
    } else {
        *fields = at(em, at(em, em->ck->defs[d].node)->a)->a;
    }
    return d;
}

/* Item { 1, 0 }, Circle { r }: every field assigned, a variant with its
 * tag, into dst when given (the value pushed or assigned: in place, since
 * a link in it is an offset from the field's final address) and into a
 * temporary otherwise; an enum is cleared first so no byte is
 * indeterminate; a field a named construction leaves out is zero
 * (cons_zero). Decision: every fixed-size field value is read into a
 * temporary before the first store (cons_values), so that a construction
 * assigned over the place it reads from sees the old value throughout; a
 * variable-size field is the last and is built where it lies
 * (cons_store). A place reached by an index is taken between the two
 * (emit_assign, xpush), after the values ran. */
void xcons(struct emitter* em, uint32_t n, const char* dst, char* out) {
    uint32_t fields;
    uint64_t tag;
    char     vals[FIELDS_MAX][CNAME_MAX];
    if (cons_def(em, n, &fields, &tag) == 0) {
        strcpy(out, "0");
        return;
    }
    if (dst != NULL) {
        snprintf(out, CX_MAX, "%s", dst);
    } else {
        temp_new(em, ntype(em, n), out);
    }
    cons_values(em, n, vals);
    cons_store(em, n, vals, out);
}

int cons_values(struct emitter* em, uint32_t n, char vals[][CNAME_MAX]) {
    const struct node* e = at(em, n);
    uint32_t           fields;
    uint64_t           tag;
    uint32_t           count = 0;
    if (cons_def(em, n, &fields, &tag) == 0) {
        return 0;
    }
    uint32_t next = fields;
    for (uint32_t a = e->a; a != 0 && count < FIELDS_MAX; a = at(em, a)->next, count++) {
        uint32_t value = at(em, a)->kind == N_NAMED ? at(em, a)->a : a;
        uint32_t field = cons_field(em, fields, a, &next);
        char     v[CX_MAX];
        char     tmp[CX_MAX];
        vals[count][0] = 0;
        if (field == 0) {
            continue;
        }
        uint32_t ft = field_type(em->ck, field);
        type_refused(em, ft);
        if (varsize(em, ft)) {
            continue;
        }
        if (ty(em, ft)->kind == TY_LINK
            || (ty(em, ft)->kind == TY_OPT && ty(em, ty(em, ft)->a)->kind == TY_LINK))
        {
            xemit(em, value, v);
            if (is_ref_type(em, ntype(em, value))) {
                temp_init(em, ntype(em, value), v, tmp); /* the reference, stored below */
                strcpy(vals[count], tmp);
            } else {
                strcpy(vals[count], "0"); /* None */
            }
            continue;
        }
        xas(em, value, ft, v);
        temp_init(em, ft, v, tmp);
        strcpy(vals[count], tmp);
    }
    return 1;
}

void cons_store(struct emitter* em, uint32_t n, char vals[][CNAME_MAX], const char* dst) {
    const struct node* e = at(em, n);
    uint32_t           fields;
    uint64_t           tag;
    uint32_t           d = cons_def(em, n, &fields, &tag);
    uint32_t           count = 0;
    char               prefix[CX_MAX];
    char               name[40];
    if (d == 0) {
        return;
    }
    if (em->ck->defs[d].kind == D_VARIANT) {
        snprintf(prefix, sizeof prefix, "%s.u.%s.", dst, tok_cstr(em, e->tok, name));
        eline(em, "memset(&%s, 0, sizeof %s);", dst, dst);
        eline(em, "%s.tag = %lluu;", dst, (unsigned long long)tag);
    } else {
        snprintf(prefix, sizeof prefix, "%s.", dst);
    }
    cons_zero(em, n, fields, prefix, em->ck->defs[d].kind == D_VARIANT);
    uint32_t next = fields;
    for (uint32_t a = e->a; a != 0 && count < FIELDS_MAX; a = at(em, a)->next, count++) {
        uint32_t value = at(em, a)->kind == N_NAMED ? at(em, a)->a : a;
        uint32_t field = cons_field(em, fields, a, &next);
        char     place[CX_MAX];
        if (field == 0) {
            continue;
        }
        uint32_t ft = field_type(em->ck, field);
        snprintf(place, sizeof place, "%sf_%s", prefix, tok_cstr(em, at(em, field)->tok, name));
        if (varsize(em, ft)) {
            char ptr[CX_MAX];
            snprintf(ptr, sizeof ptr, "(&%s)", place);
            vemit(em, value, ptr, ft); /* consumes a binding it copies from */
        } else if (
            ty(em, ft)->kind == TY_LINK
            || (ty(em, ft)->kind == TY_OPT && ty(em, ty(em, ft)->a)->kind == TY_LINK))
        {
            link_write(em, place, vals[count], ntype(em, value));
        } else if (ty(em, ft)->kind == TY_SLICE) {
            slice_store(em, place, vals[count], ft, ft); /* behind the holder's top */
        } else {
            eline(em, "%s = %s;", place, vals[count]);
            consume(em, value);
        }
    }
}

/* try e: the value, or a failed check on false or None; a try of a send or
 * a recv names the channel's state (lang/cco.c). */
static void xtry(struct emitter* em, uint32_t n, char* out) {
    uint32_t v = at(em, n)->a;
    uint32_t vt = ntype(em, v);
    char     s[CX_MAX];
    xemit(em, v, s);
    if (vt == TY_BOOL) {
        eline(em, "if (!%s) {", s);
        em->indent++;
        try_fail(em, v);
        eclose(em);
        out[0] = 0;
        return;
    }
    if (ty(em, vt)->kind != TY_OPT) {
        strcpy(out, "0");
        return;
    }
    if (ref_payload(em, ty(em, vt)->a)) {
        char none[CX_MAX];
        ref_test(em, ty(em, vt)->a, s, 0, none);
        eline(em, "if (%s) {", none);
        em->indent++;
        try_fail(em, v);
        eclose(em);
        strcpy(out, s);
        return;
    }
    if (varsize(em, vt)) {
        eline(em, "if (!%s->tag) {", s);
        em->indent++;
        try_fail(em, v);
        eclose(em);
        snprintf(out, CX_MAX, "(&%s->v)", s);
        return;
    }
    eline(em, "if (!%s.tag) {", s);
    em->indent++;
    try_fail(em, v);
    eclose(em);
    snprintf(out, CX_MAX, "%s.v", s);
}

static void xprefix(struct emitter* em, uint32_t n, char* out) {
    const struct node* e = at(em, n);
    char               v[CX_MAX];
    switch (tok_kind(em, e->tok)) {
        case T_TRY: xtry(em, n, out); return;
        case T_REF:
            xraw(em, e->a, v);
            /* a reference is its own, and a variable-size value is its
             * pointer already (coerce) */
            if (ty(em, ntype(em, e->a))->kind == TY_REF || varsize(em, ntype(em, e->a))) {
                strcpy(out, v);
            } else {
                snprintf(out, CX_MAX, "&%s", v);
            }
            return;
        case T_COPY:
            if (varsize(em, ntype(em, n))) {
                xnew(em, n, out); /* a copy of a sized value, or of a view: an arr */
                return;
            }
            xemit(em, e->a, v);
            snprintf(out, CX_MAX, "(*%s)", v);
            return;
        default:
            if ((e->flags & NF_SPAWN_KIND) == NF_SPAWN_CORO) {
                xgo(em, n, out);
            } else {
                xspawn(em, n, out);
            }
            return;
    }
}

/* ---- the expression walk ---------------------------------------------------- */

/* Capture a value before even a pure operator can repeat its expression
 * (the check and access of xs[indices[i]], for example). Volatile keeps
 * separate reads separate. Relaxed does not publish surrounding writes.
 * A composite is a private copy, with no promise of coherence. */
void read_into(struct emitter* em, uint32_t t, const char* dst, const char* place) {
    if (!tinfo_get(em->st, t, 0)->mapped)
        eline(em, "%s = %s;", dst, place);
    else if (type_is_numeric(t))
        eline(
            em,
            "__atomic_load((volatile __typeof__(%s)*)&%s, &%s, __ATOMIC_RELAXED);",
            dst,
            place,
            dst);
    else
        eline(em, "%s = *(volatile __typeof__(%s)*)&%s;", dst, dst, place);
}

void mapped_read(struct emitter* em, uint32_t t, char* place) {
    if (!tinfo_get(em->st, t, 0)->mapped)
        return;
    char tmp[CX_MAX];
    temp_new(em, t, tmp);
    read_into(em, t, tmp, place);
    strcpy(place, tmp);
}

/* Borrow a place before coercion. A value argument reads it now. */
void xas(struct emitter* em, uint32_t n, uint32_t want, char* out) {
    xraw(em, n, out);
    uint32_t from = ntype(em, n);
    if (from == TY_NEVER && want && !is_unit(want)) {
        /* Unreachable after xraw. Ordinary and coroutine calls still
         * need a well-typed expression for this argument. */
        char cb[CX_MAX];
        snprintf(out, CX_MAX, "(%s){0}", ctype_val(em, want, cb));
        return;
    }
    uint32_t via = indirect(em, n);
    if (via && (!want || !type_is_reference(em->ck, want)))
        mapped_read(em, from, out);
    if (!want || !out[0] || is_unit(from))
        return;
    /* An implicit slice of a fixed array inside a slice borrows just
     * like an explicit range, including the inline-header copy. */
    if (via && ty(em, via)->kind == TY_SLICE && ty(em, from)->kind == TY_FIX
        && ty(em, want)->kind == TY_SLICE)
    {
        char init[CX_MAX * 3 + 96];
        snprintf(
            init,
            sizeof init,
            "g_slice_range(&%s, %s.a, %uu, sizeof(%s.a[0]))",
            em->slice_base,
            out,
            ty(em, from)->b,
            out);
        temp_init(em, want, init, out);
        return;
    }
    coerce(em, out, from, want, out);
}

void xemit(struct emitter* em, uint32_t n, char* out) {
    xas(em, n, 0, out);
}

static void xraw(struct emitter* em, uint32_t n, char* out) {
    const struct node* e = at(em, n);
    uint32_t           t = ntype(em, n);
    out[0] = 0;
    switch (e->kind) {
        case N_INT:
        case N_DEC:
            if (at(em, n)->a != 0) {
                xunit(em, n, out);
            } else {
                xliteral(em, n, out);
            }
            return;
        case N_STR:  xstr(em, n, out); return;
        case N_BOOL: snprintf(out, CX_MAX, "(uint8_t)%u", tok_kind(em, e->tok) == T_TRUE); return;
        case N_NAME: xname(em, n, out, 1); return;
        case N_FIELD:
            xfield(em, n, out);
            xtake(em, n, out);
            return;
        case N_INDEX:
            xindex(em, n, out);
            xtake(em, n, out);
            return;
        case N_CALL:
            if (varsize(em, t)) {
                xnew(em, n, out); /* a new value: a result, Some, or an empty buffer */
                return;
            }
            xcall(em, n, out);
            return;
        case N_CONS:
            if (varsize(em, t)) {
                xnew(em, n, out);
                return;
            }
            xcons(em, n, NULL, out);
            return;
        case N_UNARY:  xunary(em, n, out); return;
        case N_BINARY: xbinary(em, n, out); return;
        case N_PREFIX: xprefix(em, n, out); return;
        case N_AWAIT:  xawait(em, n, out); return;
        case N_AT:
            refuse(em, E_RAW, "Raw", "at (A9)");
            strcpy(out, "0");
            return;
        case N_ASM:   refuse(em, E_RAW, "Raw", "asm (A9)"); return;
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
    type_refused(em, type);
    if (varsize(em, type)) {
        /* the item of the binding's name node, or of the form that binds it */
        declare_stack_local(em, tok, word, type, 0, STACK_HEADER, name);
        held_init(em, type, name);
        copy_line(em, type, name, init);
        em->binds[em->bind_count - 1].mutable = (uint8_t)mut;
        return;
    }
    char cname[CX_MAX];
    local_name(em, tok, word, name);
    cvar(em, ctype(em, type, cb), name, init, cname);
    eline(em, "(void)%s;", cname);
    struct ebind* b = bind_local(em, tok, word, type, cname);
    b->mutable = (uint8_t)mut;
    if (tinfo_get(em->st, type, 0)->tuple_parts) {
        local_tuple_parts(em, frame_top(em), em->bind_node, 1, type, cname);
    }
    flag_declare(em, em->bind_count - 1);
}

/* let x = e; var x = e; let a, b = f; (lang.md 2, "Binding and
 * references"): a value is copied, a reference aliases; C does both with
 * one initializer, since a reference is a pointer. A variable-size value
 * is built on the binding's own stack. */
static void emit_let(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    uint32_t           vt = ntype(em, e->b);
    int                mut = tok_kind(em, e->tok) == T_VAR;
    char               v[CX_MAX];
    char               part[CX_MAX];
    if (varsize(em, vt)) {
        em->bind_node = e->a;
        enum stack_use use =
            is_holder(em->st, vt) || !may_run(em, e->b) ? STACK_HEADER : STACK_DEFERRED;
        if (em->co->conc && ty(em, vt)->kind == TY_VEC && !is_holder(em->st, vt)
            && is_builtin_call(em, e->b, "buffer"))
        {
            use = STACK_BUFFER;
        }
        declare_stack_local(em, at(em, e->a)->tok, NULL, vt, e->a, use, v);
        em->binds[em->bind_count - 1].mutable = (uint8_t)mut;
        held_init(em, vt, v);
        vemit(em, e->b, v, vt); /* consumes a binding it copies from */
        return;
    }
    xemit(em, e->b, v);
    consume(em, e->b); /* one move, including a stored tuple split among several names */
    if (ty(em, vt)->kind != TY_TUPLE) {
        em->bind_node = e->a;
        declare_local(em, at(em, e->a)->tok, NULL, vt, v, mut);
        return;
    }
    uint32_t l = ty(em, vt)->a;
    uint32_t i = 0;
    for (uint32_t p = e->a; p != 0 && l != 0; p = at(em, p)->next, l = ty(em, l)->b, i++) {
        snprintf(part, sizeof part, "%s.r%u", v, i);
        em->bind_node = p;
        declare_local(em, at(em, p)->tok, NULL, ty(em, l)->a, part, mut);
    }
}

/* Before replacing a whole value, withdraw its stack's offer and drop
 * the handles it holds (lang.md 4: a var assigned over). A
 * binding's own flag says whether it still holds its value; ptr says p is
 * the pointer to the value rather than the value. */
static void prepare_overwrite(
    struct emitter* em, uint32_t b, const char* p, uint32_t decl, int ptr) {
    /* Whole-buffer replacement can receive, copy or build an arbitrary extent
     * at p. Only ordinary appends claim their new pages as they grow. */
    if (ptr && em->co->conc && ty(em, decl)->kind == TY_VEC && !is_holder(em->st, decl)) {
        eline(em, "cell_stack_unoffer(%s);", p);
    }
    if (decl == TY_ERR || !has_handle(em->st, decl)) {
        return;
    }
    if (b != 0 && em->binds[b].owns && em->binds[b].mflag[0] != 0) {
        eline(em, "if (!%s) {", em->binds[b].mflag);
        em->indent++;
        handle_drop(em, decl, p, ptr);
        eclose(em);
        eline(em, "%s = 0;", em->binds[b].mflag);
        return;
    }
    handle_drop(em, decl, p, ptr);
}

/* The declared type of a field or an element as a place, which xplace
 * gives, read from the types without emitting the place. */
static uint32_t place_decl(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    uint32_t           bt = type_through(em->ck, ntype(em, e->a));
    if (e->kind == N_FIELD) {
        return field_decl(em, bt, e->tok);
    }
    if (at(em, e->b)->kind == N_RANGE || !type_is_sized(em->ck, bt)) {
        return TY_ERR;
    }
    return ty(em, bt)->a;
}

/* The place an assignment writes: a field or an element as its lvalue,
 * checked here, a name as itself. */
static void assign_place(struct emitter* em, uint32_t n, char* p, uint32_t* decl) {
    if (at(em, n)->kind == N_FIELD || at(em, n)->kind == N_INDEX) {
        xplace(em, n, p, decl);
    } else if (at(em, n)->kind == N_NAME) {
        xname(em, n, p, 0);
    } else {
        xemit(em, n, p);
    }
}

/* x = Item { ... }, xs[i] = Item { ... }: the values, then the place, then
 * the stores into it, in place, since a link in the value is an offset
 * from the field's final address. A place of opt Item takes the value as
 * Some (lang.md 2, "Types"): the option cleared and tagged, the stores
 * into its payload. */
static void assign_cons(struct emitter* em, uint32_t n, uint32_t b, uint32_t decl) {
    const struct node* e = at(em, n);
    char               vals[FIELDS_MAX][CNAME_MAX];
    char               p[CX_MAX];
    if (!cons_values(em, e->b, vals)) {
        return;
    }
    assign_place(em, e->a, p, &decl);
    prepare_overwrite(em, b, p, decl, 0);
    if (ntype(em, e->b) != decl && ty(em, decl)->kind == TY_OPT) {
        eline(em, "memset(&%s, 0, sizeof %s);", p, p);
        eline(em, "%s.tag = 1;", p);
        strcat(p, ".v");
    }
    cons_store(em, e->b, vals, p);
}

/* A construction assigned over a variable-size place that holds handles,
 * at ptr, built there: its values first, then the old handles dropped,
 * then its stores, so that a value that takes or reads a handle of the
 * old one finds it alive; its variable-size fields are built in the
 * stores, after the drop, and lang/roots.c refuses a use of the place in
 * them (lang.md 2, "The order of evaluation"). */
static void rebuild_cons(
    struct emitter* em, uint32_t n, const char* ptr, uint32_t want, uint32_t b) {
    char vals[FIELDS_MAX][CNAME_MAX];
    char lv[CX_MAX];
    if (!cons_values(em, n, vals)) {
        return;
    }
    prepare_overwrite(em, b, ptr, want, 1);
    lvalue(em, ptr, want, lv);
    cons_store(em, n, vals, lv);
}

/* gx = e, gx.f = e, gxs[i] = e over a variable-size place holding
 * handles reached from a global, given a temporary by lang/roots.c
 * walk_assign: the value built there first, then the place, its old
 * handles dropped and the value copied in, with nothing run between the
 * drop and the copy, since a function the value calls may read the
 * global and no rule sees it there (lang.md 2, "The order of
 * evaluation"). 0 for any other assignment. */
static int assign_aside(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    uint32_t           want = type_through(em->ck, ntype(em, e->a));
    uint32_t           decl = want;
    char               k[CX_MAX];
    char               cb[CX_MAX];
    char               init[CX_MAX * 2];
    char               tmp[CX_MAX];
    char               p[CX_MAX];
    if (!stack_expr(em, n, k)) {
        return 0;
    }
    ctype(em, want, cb);
    strcat(cb, "*");
    stack_ptr(em, want, k, is_holder(em->st, want) || !may_run(em, e->b), init);
    temp_c(em, cb, init, tmp);
    held_init(em, want, tmp);
    vemit(em, e->b, tmp, want);
    assign_place(em, e->a, p, &decl);
    if (at(em, e->a)->kind != N_NAME) {
        char lv[CX_MAX];
        snprintf(lv, sizeof lv, "(&%s)", p);
        strcpy(p, lv);
    }
    prepare_overwrite(em, 0, p, want, 1);
    copy_line(em, want, p, tmp);
    return 1;
}

/* x = e, x.f = e, xs[i] = e: a var of reference type retargets to a
 * reference and writes through to a value (lang.md 2). The right side is
 * evaluated before the place (lang.md 2, "The order of evaluation"), so
 * that an element is checked against the length its buffer has after
 * whatever the right side ran, as it is written. A variable-size value is
 * built where its place is, after the place: a binding, a field of one,
 * or an element holding slices, whose value lang/roots.c refuses to
 * shrink the buffer (walk_assign); its old handles are dropped before the
 * value is built, but a construction's values are evaluated before the
 * drop (rebuild_cons), and one reached from a global is built aside
 * (assign_aside). */
static void emit_assign(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    uint32_t           b = at(em, e->a)->kind == N_NAME ? bind_find(em, at(em, e->a)->tok) : 0;
    uint32_t           decl = ntype(em, e->a);
    char               p[CX_MAX];
    char               v[CX_MAX];
    if (b != 0 && em->binds[b].kind == EB_LOCAL && is_ref_type(em, em->binds[b].type)) {
        const struct ebind* eb = &em->binds[b];
        uint32_t            vt = ntype(em, e->b);
        uint32_t target = ty(em, eb->type)->kind == TY_REF ? ty(em, eb->type)->a : TY_ERR;
        if (!is_ref_type(em, vt) && varsize(em, target)) {
            if (at(em, e->b)->kind == N_CONS && vt == target) {
                rebuild_cons(em, e->b, eb->cname, target, 0);
                return;
            }
            prepare_overwrite(em, 0, eb->cname, target, 1);
            vemit(em, e->b, eb->cname, target); /* a value written through */
            return;
        }
        xemit(em, e->b, v);
        if (is_ref_type(em, vt)) {
            coerce(em, v, vt, eb->type, v);
            eline(em, "%s = %s;", eb->cname, v);
            return;
        }
        coerce(em, v, vt, target, v);
        snprintf(p, sizeof p, "(*%s)", eb->cname);
        prepare_overwrite(em, 0, p, target, 0);
        assign_value(em, target, p, v, 1);
        consume(em, e->b);
        return;
    }
    if (assign_aside(em, n)) {
        return;
    }
    if (at(em, e->a)->kind == N_FIELD || at(em, e->a)->kind == N_INDEX) {
        decl = place_decl(em, e->a);
    }
    if (decl == TY_ERR || varsize(em, decl)) {
        assign_place(em, e->a, p, &decl);
        if (decl == TY_ERR) {
            return;
        }
        /* a whole new value: the stack's top is reset and the value rebuilt
         * where it was (lang.md 3), a pointer when the place is a local */
        if (at(em, e->a)->kind != N_NAME) {
            char tmp[CX_MAX];
            snprintf(tmp, sizeof tmp, "(&%s)", p);
            strcpy(p, tmp);
        }
        if (at(em, e->b)->kind == N_CONS && ntype(em, e->b) == decl) {
            rebuild_cons(em, e->b, p, decl, at(em, e->a)->kind == N_NAME ? b : 0);
            return;
        }
        prepare_overwrite(
            em, at(em, e->a)->kind == N_NAME ? b : 0, p, decl, 1); /* p is the pointer */
        vemit(em, e->b, p, decl);
        return;
    }
    if (ty(em, decl)->kind == TY_LINK
        || (ty(em, decl)->kind == TY_OPT && ty(em, ty(em, decl)->a)->kind == TY_LINK))
    {
        xoperand(em, e->b, may_run(em, e->a), v);
        assign_place(em, e->a, p, &decl);
        link_write(em, p, v, ntype(em, e->b));
        return;
    }
    if (at(em, e->b)->kind == N_CONS && !(indirect(em, e->a) && tinfo_get(em->st, decl, 0)->mapped))
    {
        assign_cons(em, n, b, decl);
        return;
    }
    if (ty(em, decl)->kind == TY_SLICE) {
        /* a slice field or element: the new elements behind the holder's
         * top, the old ones left dead (lang.md 3, "Slices") */
        xoperand(em, e->b, may_run(em, e->a), v);
        assign_place(em, e->a, p, &decl);
        slice_store(em, p, v, ntype(em, e->b), decl);
        return;
    }
    xas(em, e->b, decl, v);
    if (may_run(em, e->a) && !is_literal(em, e->b)) {
        char tmp[CX_MAX];
        temp_init(em, decl, v, tmp); /* the value before the place's index runs */
        strcpy(v, tmp);
    }
    assign_place(em, e->a, p, &decl);
    /* The value's binding holds it through place evaluation. Its move
     * mark also protects it when that binding is the destination. */
    consume(em, e->b);
    prepare_overwrite(em, b, p, decl, 0);
    assign_value(em, decl, p, v, indirect(em, e->a));
}

static int stack_result(struct emitter* em, const char* dest, uint32_t want) {
    return dest && *dest && want && !is_unit(want) && stack_result_type(em->st, want, *dest == '*');
}

/* A sized part of a tuple is a pointer even when a call forwards the
 * tuple unchanged. If this stack could supply such a part, keep it only
 * when one of the actual pointers lies in it. Direct borrows have their
 * separate hold from the roots pass. */
static void offer_tuple_stack(struct emitter* em, uint32_t k, const char* dest, uint32_t want) {
    uint32_t guards = 0, part = 0;
    for (uint32_t l = ty(em, want)->a; l; l = ty(em, l)->b, part++) {
        if (varsize(em, ty(em, l)->a)) {
            eline(
                em,
                "if (((uintptr_t)%s.r%u - SYS_DATA_STACK_VA) / SYS_DATA_STACK_STRIDE != co->sbase "
                "+ %u) {",
                dest,
                part,
                k);
            em->indent++;
            guards++;
        }
    }
    eline(em, "cell_stack_idle(co->sbase + %u);", k);
    while (guards) {
        eclose(em);
        guards--;
    }
}

/* A nonlocal exit also gives up every statement it leaves. A return that
 * carries stack storage keeps those slots for its caller's statement. */
void buffer_drops(
    struct emitter* em,
    uint32_t        from,
    struct offers*  stop,
    const char*     dest,
    uint32_t        want,
    uint32_t        site) {
    uint64_t slots = 0, kept = 0, tuple = 0, pending = 0;
    int      transfer = stack_result(em, dest, want);
    uint8_t  tuple_storage = transfer ? tinfo_get(em->st, want, 0)->tuple_storage : TUPLE_INLINE;
    for (uint32_t i = from; i < em->bind_count; i++) {
        if (em->binds[i].buffer) {
            uint32_t item = em->binds[i].buffer_item;
            if (em->st->stored_tuple && em->st->items[item].tuple_source) {
                /* A borrow in a stored tuple can outlive the statement.
                 * Keep its possible sources until stack reuse or retirement. */
                continue;
            }
            uint64_t bit = 1ull << (em->binds[i].buffer - 1);
            slots |= bit;
            if (transfer
                && (stack_held(em->st, item, site)
                    || (tuple_storage == TUPLE_INDIRECT && em->st->items[item].tuple_source)))
            {
                kept |= bit;
            } else if (tuple_storage == TUPLE_DIRECT && stack_held(em->st, item, 0)) {
                tuple |= bit;
            }
        }
    }
    for (struct offers* s = em->statement; s != stop; s = s->outer) {
        pending |= s->slots;
    }
    slots |= pending;
    /* At a coroutine's return all operands have been read, including
     * any borrowed scalar places. A plain sized result has a single
     * storage pointer: only that stack can still belong to it. */
    if (stop || !transfer || tuple_storage || *dest == '*' || !varsize(em, want)
        || has_root(em->st, want) || is_holder(em->st, want))
    {
        kept |= pending;
        pending = 0;
    }
    if (transfer) {
        if (stop) {
            stop->slots |= kept | tuple;
        }
        slots &= ~kept; /* A coroutine root's result stays protected through await. */
    }
    for (uint32_t k = 0; slots; k++, slots >>= 1) {
        if (slots & 1) {
            if (tuple & (1ull << k)) {
                offer_tuple_stack(em, k, dest, want);
            } else if (pending & (1ull << k)) {
                eline(
                    em,
                    "if (((uintptr_t)%s - SYS_DATA_STACK_VA) / SYS_DATA_STACK_STRIDE != co->sbase "
                    "+ %u) {",
                    dest,
                    k);
                em->indent++;
                eline(em, "cell_stack_idle(co->sbase + %u);", k);
                eclose(em);
            } else {
                eline(em, "cell_stack_idle(co->sbase + %u);", k);
            }
        }
    }
}

void scope_end(struct emitter* em, uint32_t mark, uint32_t site, const char* dest, uint32_t want) {
    handle_drops(em, mark);
    buffer_drops(em, mark, em->statement, dest, want, site);
    scope_release(em, mark);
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
    if (fr->kind == EF_FN && !em->co_root) {
        if (e->a == 0 || is_unit(fr->result)) {
            if (e->a != 0) {
                semit(em, e->a, NULL, 0);
            }
            handle_drops(em, fr->mark);
            buffer_drops(em, fr->mark, fr->caller, fr->dest, fr->result, n);
            eline(em, "return;");
            return;
        }
        temp_new(em, fr->result, tmp);
        semit(em, e->a, tmp, fr->result);
        handle_drops(em, fr->mark);
        buffer_drops(em, fr->mark, fr->caller, tmp, fr->result, n);
        eline(em, "return %s;", tmp);
        return;
    }
    if (e->a != 0) {
        semit(em, e->a, is_unit(fr->result) ? NULL : fr->dest, fr->result);
    }
    handle_drops(em, fr->mark);
    buffer_drops(em, fr->mark, fr->caller, fr->dest, fr->result, n);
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
    if (ref_payload(em, ty(em, t)->a)) {
        ref_test(em, ty(em, t)->a, c, 1, test);
    } else if (varsize(em, t)) {
        snprintf(test, CX_MAX, "%s->tag", c);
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
        if (ref_payload(em, inner)) {
            ref_test(em, inner, v, 1, test);
            snprintf(part, sizeof part, "%s", v);
        } else if (varsize(em, vt)) {
            snprintf(test, sizeof test, "%s->tag", v);
            snprintf(part, sizeof part, "(&%s->v)", v);
        } else {
            snprintf(test, sizeof test, "%s.tag", v);
            snprintf(part, sizeof part, "%s.v", v);
        }
        eline(em, "if (%s) {", test);
        em->indent++;
        em->bind_node = n;
        declare_local(em, e->tok, NULL, inner, part, 0);
        if (has_handle(em->st, inner)) {
            consume(em, e->a); /* the opt's value is the name's now */
        }
    } else {
        uint32_t narrowed = emit_cond(em, e->a, test);
        eline(em, "if (%s) {", test);
        em->indent++;
        if (narrowed != 0) {
            bind_narrow(em, narrowed, ty(em, em->binds[narrowed].type)->a);
        }
    }
    semit(em, e->b, e->c == 0 ? NULL : dest, want);
    scope_end(em, mark, e->b, e->c == 0 ? NULL : dest, want);
    em->indent--;
    if (e->c == 0) {
        eline(em, "}");
        return;
    }
    eline(em, "} else {");
    em->indent++;
    semit(em, e->c, dest, want);
    scope_end(em, mark, e->c, dest, want);
    eclose(em);
}

/* One arm's names bound to the variant's fields, read out of the
 * scrutinee as a let copies them; a handle among them is taken out of the
 * scrutinee, which is consumed as a whole (lang/roots.c bind_arm). */
static void bind_arm(
    struct emitter* em, uint32_t arm, uint32_t scrut, const char* s, uint32_t opt_elem) {
    const struct node* a = at(em, arm);
    char               part[CX_MAX];
    char               name[40];
    int                handles = 0;
    if (a->a == 0) {
        return; /* binds no name: a value, a case of none, several or _ */
    }
    if (opt_elem != 0) {
        handles = a->a != 0 && has_handle(em->st, opt_elem);
        if (a->a != 0) {
            snprintf(
                part,
                sizeof part,
                ref_payload(em, opt_elem) ? "%s"
                : varsize(em, opt_elem)
                    ? "(&%s.v)"
                    : "%s.v",
                s);
            em->bind_node = a->a;
            declare_local(em, at(em, a->a)->tok, NULL, opt_elem, part, 0);
        }
        if (handles) {
            consume(em, scrut);
        }
        return;
    }
    uint32_t d = names_lookup(em->ck, a->tok);
    uint32_t st = type_through(em->ck, ntype(em, scrut));
    /* the variant as the enum matched has it: of a generic enum, its instance's */
    d = d != 0 ? def_in_type(em->ck, ty(em, st)->kind == TY_PACKED ? ty(em, st)->a : st, d) : 0;
    uint32_t f = d != 0 ? at(em, em->ck->defs[d].node)->a : 0;
    for (uint32_t p = a->a; p != 0 && f != 0; p = at(em, p)->next, f = at(em, f)->next) {
        uint32_t ft = field_type(em->ck, f);
        char     field[CX_MAX];
        handles |= has_handle(em->st, read_type(em->ck, ft));
        snprintf(field, sizeof field, "%s.u.%s.f_%s", s, tok_cstr(em, a->tok, name), "");
        tok_cstr(em, at(em, f)->tok, name);
        strncat(field, name, sizeof field - strlen(field) - 1);
        if (ty(em, ft)->kind == TY_LINK
            || (ty(em, ft)->kind == TY_OPT && ty(em, ty(em, ft)->a)->kind == TY_LINK))
        {
            link_read(em, read_type(em->ck, ft), field, part);
        } else if (varsize(em, ft)) {
            snprintf(part, sizeof part, "(&%s)", field);
        } else {
            snprintf(part, sizeof part, "%s", field);
        }
        em->bind_node = p;
        declare_local(em, at(em, p)->tok, NULL, read_type(em->ck, ft), part, 0);
    }
    if (handles) {
        consume(em, scrut);
    }
}

/* The test of one head of an arm on the matched value s: its tag on an
 * enum, Some or None on an option, or the value on a number. */
static void head_test(
    struct emitter* em, uint32_t h, const char* s, uint32_t opt_elem, int number, char* out) {
    if (number) {
        char v[CX_MAX];
        xemit(em, h, v); /* a literal or a constant, typed as s (lang/expr.c head_value) */
        snprintf(out, CX_MAX, "%s == %s", s, v);
    } else if (opt_elem != 0) {
        int some = tok_is(em->ck, at(em, h)->tok, "Some");
        if (ref_payload(em, opt_elem)) {
            ref_test(em, opt_elem, s, some, out);
        } else {
            snprintf(out, CX_MAX, "%s%s.tag", some ? "" : "!", s);
        }
    } else {
        uint32_t d = names_lookup(em->ck, at(em, h)->tok);
        snprintf(
            out,
            CX_MAX,
            "%s.tag == %lluu",
            s,
            (unsigned long long)variant_tag(em->ck->u, em->ck->defs[d].node));
    }
}

/* match as a chain of ifs, in source order (Decision: not a switch, so
 * that break and continue inside an arm reach the enclosing loop; clang
 * makes a chain of tests of one value a switch of its own): an arm's
 * heads tested in turn, and _ the last else. Without _, the else that no
 * value reaches is a failed check, which exhaustiveness makes
 * unreachable. */
static void emit_match(struct emitter* em, uint32_t n, const char* dest, uint32_t want) {
    const struct node* e = at(em, n);
    uint32_t           st;
    char               s[CX_MAX];
    char               ptr[CX_MAX];
    char               test[CX_MAX];
    int                blank = 0;
    through(em, e->a, ptr, &st);
    lvalue(em, ptr, st, s);
    if (ty(em, st)->kind == TY_PACKED) {
        st = ty(em, st)->a; /* the enum's layout, cut at the live variant */
    }
    uint32_t opt_elem = ty(em, st)->kind == TY_OPT ? ty(em, st)->a : 0;
    uint32_t variants =
        ty(em, st)->kind == TY_ENUM ? at(em, at(em, em->ck->defs[ty(em, st)->a].node)->a)->a : 0;
    int number = opt_elem == 0 && variants == 0;
    if (number && !type_is_integer(type_scalar(em->ck, st))) {
        type_refused(em, st);
        return;
    }
    if (number && (ty(em, ntype(em, e->a))->kind == TY_REF || indirect(em, e->a)))
        mapped_read(em, st, s); /* every arm tests the same number */
    for (uint32_t arm = e->b; arm != 0; arm = at(em, arm)->next) {
        const struct node* a = at(em, arm);
        uint32_t           mark = scope_mark(em);
        if (a->c == 0) {
            eline(em, "%s{", arm == e->b ? "" : "} else ");
            blank = 1;
        } else {
            /* a head's test a line, each at most one C expression */
            for (uint32_t h = a->c; h != 0; h = at(em, h)->next) {
                head_test(em, h, s, opt_elem, number, test);
                int lone = h == a->c && at(em, h)->next == 0;
                if (lone) {
                    eline(em, "%sif (%s) {", arm == e->b ? "" : "} else ", test);
                } else if (h == a->c) {
                    eline(em, "%sif ((%s)", arm == e->b ? "" : "} else ", test);
                } else {
                    eline(em, "    || (%s)%s", test, at(em, h)->next == 0 ? ") {" : "");
                }
            }
        }
        em->indent++;
        bind_arm(em, arm, e->a, s, opt_elem);
        semit(em, a->b, dest, want);
        scope_end(em, mark, a->b, dest, want);
        em->indent--;
    }
    if (!blank) {
        eline(em, "%s{", e->b == 0 ? "" : "} else ");
        em->indent++;
        emit_fail(em, "no arm");
    } else {
        em->indent++;
    }
    eclose(em);
}

/* for x in lo..hi, for x in xs over a counted arr or a view (each element copied),
 * loop and while: C loops, so break and continue are C's. */
void emit_loop(struct emitter* em, uint32_t n, int pushed) {
    const struct node* e = at(em, n);
    uint32_t           mark = scope_mark(em);
    uint32_t           body = e->kind == N_LOOP ? e->a : e->b;
    char               a[CX_MAX];
    char               b[CX_MAX];
    char               name[CX_MAX];
    if (e->kind == N_FOR && ty(em, ntype(em, e->a))->kind == TY_RCHAN) {
        emit_for_chan(em, n);
        return;
    }
    if (e->kind == N_FOR && at(em, e->a)->kind == N_RANGE) {
        char lo[CX_MAX];
        char hi[CX_MAX];
        char i[CX_MAX];
        xoperand(em, at(em, e->a)->a, may_run(em, at(em, e->a)->b), lo);
        xemit(em, at(em, e->a)->b, hi);
        temp_init(em, TY_INT, lo, a);
        temp_init(em, TY_INT, hi, b);
        local_name(em, e->tok, NULL, name);
        for_head(em, name, a, b, i);
        em->indent++;
        bind_local(em, e->tok, NULL, TY_INT, i);
    } else if (e->kind == N_FOR) {
        uint32_t it = ntype(em, e->a);
        char     data[CX_MAX];
        char     len[CX_MAX];
        char     elem[CX_MAX];
        char     i[CX_MAX];
        /* A row inside a short slice can live in the slice variable
         * itself. Borrow it as a slice so retargeting the variable
         * preserves inline bytes and keeps mapped elements live. */
        if (ty(em, it)->kind == TY_FIX && ty(em, indirect(em, e->a))->kind == TY_SLICE) {
            it = type_new(em->ck, TY_SLICE, ty(em, it)->a, 0);
            xas(em, e->a, it, a);
        } else {
            through(em, e->a, a, &it);
        }
        if (!view_parts(em, a, it, data, len)) {
            return;
        }
        /* Keep the data address with the fixed length, even if the body
         * retargets a view or changes i in rows[i]. Read each element
         * only when its turn comes. */
        if (ty(em, it)->kind == TY_FIX || ty(em, it)->kind == TY_VIEW) {
            char cb[CX_MAX];
            char ptr[CX_MAX];
            ctype(em, ty(em, it)->a, cb);
            strcat(cb, "*");
            temp_c(em, cb, data, ptr);
            strcpy(data, ptr);
        }
        temp_init(em, TY_INT, len, b);
        snprintf(name, sizeof name, "t%u", ++em->temps);
        for_head(em, name, "0", b, i);
        em->indent++;
        if (ty(em, it)->kind != TY_VIEW && ty(em, it)->kind != TY_FIX) {
            /* the elements it had when the loop began, each checked as it
             * is read against the length the body left it: a trim, or a
             * smaller whole new value, ends the loop (lang.md 2, "The
             * order of evaluation") */
            eline(em, "if (%s >= %s) {", i, len);
            em->indent++;
            eline(em, "break;");
            eclose(em);
        }
        snprintf(
            elem,
            sizeof elem,
            "%s%s[%s]%s",
            varsize(em, ty(em, it)->a) ? "(&" : "",
            data,
            i,
            varsize(em, ty(em, it)->a) ? ")" : "");
        if (ty(em, ty(em, it)->a)->kind == TY_SLICE) {
            slice_read(em, ty(em, it)->a, elem); /* a holder's slice, borrowed */
        }
        if (ty(em, it)->kind == TY_VIEW || ty(em, it)->kind == TY_SLICE
            || ty(em, ntype(em, e->a))->kind == TY_REF || indirect(em, e->a))
            mapped_read(em, ty(em, it)->a, elem);
        em->bind_node = n;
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
    /* A header can inline a block with its own loop at this depth.
     * Publish the body's cleanup boundaries only after the header. */
    em->loop_marks[em->loops] = mark;
    em->loop_statement[em->loops] = em->statement;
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
    xas(em, m, view, v);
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
        xas(em, a, dest && l ? ty(em, l)->a : 0, v);
        if (dest != NULL && l != 0) {
            eline(em, "%s.r%u = %s;", dest, i, v);
            if (tuple_arg_snapshot(em->st, ty(em, l)->a, at(em, a)->next)) {
                char field[CX_MAX];
                snprintf(field, sizeof field, "%s.r%u", dest, i);
                local_tuple_parts(em, frame_top(em), a, 0, ty(em, l)->a, field);
            }
            consume(em, a);
        } else if (v[0] != 0 && !is_unit(ntype(em, a))) {
            eline(em, "(void)%s;", v);
        }
        if (l != 0) {
            l = ty(em, l)->b;
        }
    }
}

/* dest is a C lvalue to assign; for a variable-size want it is the pointer
 * to assign, or, written "*p", the value at p to build into (lang/cstack.c
 * descends through branch forms this way). */
void semit(struct emitter* em, uint32_t n, const char* dest, uint32_t want) {
    const struct node* e = at(em, n);
    char               v[CX_MAX];
    switch (e->kind) {
        case N_LET:    emit_let(em, n); return;
        case N_ASSIGN: emit_assign(em, n); return;
        case N_RETURN: emit_return(em, n); return;
        case N_BREAK:
        case N_CONTINUE:
            if (em->loops != 0) {
                handle_drops(em, em->loop_marks[em->loops - 1]);
                buffer_drops(
                    em,
                    em->loop_marks[em->loops - 1],
                    em->loop_statement[em->loops - 1],
                    NULL,
                    0,
                    n);
            }
            eline(em, e->kind == N_BREAK ? "break;" : "continue;");
            return;
        case N_ASSERT: emit_assert(em, n); return;
        case N_PANIC:  emit_panic(em, n); return;
        case N_IF:
        case N_IFLET:  emit_if(em, n, dest, want); return;
        case N_MATCH:  emit_match(em, n, dest, want); return;
        case N_SELECT: emit_select(em, n, dest, want); return;
        case N_MULTI:  emit_multi(em, n, dest, want); return;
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
    if (dest != NULL && dest[0] == '*' && varsize(em, want)) {
        vemit(em, n, dest + 1, want); /* built where the value goes */
        return;
    }
    xas(em, n, dest ? want : 0, v);
    if (v[0] == 0 || is_unit(ntype(em, n))) {
        return;
    }
    if (dest == NULL) {
        eline(em, "(void)%s;", v);
        return;
    }
    eline(em, "%s = %s;", dest, v);
    /* the destination takes the value, but for a branch's value a choice
     * used in place lends, which its place keeps and drops (lang/roots.c
     * inplace_check) */
    if (!is_lent(em->st, n)) {
        consume(em, n);
    }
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
        /* A final borrowed value belongs to the enclosing consumer. Other
         * statements can release every buffer their operands finished with. */
        int           transfer = last && stack_result(em, dest, want);
        struct offers statement = { .outer = em->statement };
        if (!transfer) {
            em->statement = &statement;
        }
        uint32_t run = !last || dest == NULL ? run_emit(em, s, dest != NULL) : 0;
        if (run) {
            skip = run - 1;
        } else {
            send_then(em, block, s, last && dest == NULL);
            semit(em, s, last ? dest : NULL, last ? want : 0);
            em->then_send = 0;
        }
        if (!transfer) {
            buffer_drops(em, em->bind_count, statement.outer, NULL, 0, s);
            em->statement = statement.outer;
        }
    }
    scope_end(em, mark, block, dest, want);
}
