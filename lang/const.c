/* lang/const.c: the named constants of the Garden app language (docs/lang.md
 * section 2, "Definitions"; docs/lang_plan.md A6d), and the zero values a
 * named construction gives the fields it leaves out (lang.md 2,
 * "Expressions and statements", and 3). A constant is "const NAME T = e;":
 * T a scalar type, or arr byte for a named string literal, and e an
 * expression of literals, other constants and the operators, folded here
 * with checked arithmetic, so that an overflow or a division by zero in it
 * is a compile error naming the constant rather than a fault at run time.
 * T may also be a rec whose fields are scalars, buffer n byte and prog T,
 * and e a construction of it, each field folded.
 * A constant has no storage and no address: the emitter writes the
 * folded value as a C literal where the name stands (lang/cexpr.c), and
 * refuses a constant of a rec, which no program reads yet. The checker
 * types e as it types any expression (lang/expr.c), so a literal in it
 * takes the constant's type, and the fold reads the types it left on the
 * nodes. Decisions where lang.md leaves a rule open are marked "Decision:". */
#include <stdio.h>
#include <string.h>
#include "lang/check.h"
#include "lang/num.h"

static const struct node* at(const struct checker* ck, uint32_t n) {
    return &ck->u->nodes[n];
}

/* A folded value, in the type the checker gave its node: i for the signed
 * integer types and bool, u for the unsigned ones, f for the floats. */
struct cval {
    uint32_t type;
    int64_t  i;
    uint64_t u;
    double   f;
};

static int is_signed(uint32_t t) {
    return t == TY_INT || t == TY_I8 || t == TY_I16 || t == TY_I32;
}

/* A constant's type: a scalar (not a cell, which is a handle). */
static int is_scalar(uint32_t t) {
    return t == TY_BOOL || type_is_numeric(t);
}

static int is_str_type(const struct checker* ck, uint32_t t) {
    return ck->types[t].kind == TY_SLICE && ck->types[t].a == TY_BYTE;
}

/* Whether v lies in the range of its type after an operation computed in
 * 64 bits. */
static int in_range(const struct cval* v) {
    switch (v->type) {
        case TY_I8:   return v->i >= -128 && v->i <= 127;
        case TY_I16:  return v->i >= -32768 && v->i <= 32767;
        case TY_I32:  return v->i >= -2147483647 - 1 && v->i <= 2147483647;
        case TY_BYTE: return v->u <= 255;
        case TY_U16:  return v->u <= 65535;
        case TY_U32:  return v->u <= 4294967295ull;
        default:      return 1;
    }
}

static int overflow(struct checker* ck, uint32_t t) {
    char buf[TYPE_STR_MAX];
    check_error(ck, 10, "Literal", "overflow in %s", type_str(ck, t, buf));
    return 0;
}

/* ---- the fold --------------------------------------------------------- */

static int fold(struct checker* ck, uint32_t n, struct cval* out);

/* A literal, under any number of minus signs, as the type t the checker
 * gave the outermost node. */
static int fold_literal(struct checker* ck, uint32_t n, uint32_t t, struct cval* out) {
    int      negative = 0;
    uint32_t inner = n;
    t = type_scalar(ck, t); /* a value is folded as its scalar, a named one's too */
    /* Bound: a literal nests at most as deep as the parser allowed. */
    while (at(ck, inner)->kind == N_UNARY) {
        negative = !negative;
        inner = at(ck, inner)->a;
    }
    memset(out, 0, sizeof *out);
    out->type = t;
    if (at(ck, inner)->kind == N_DEC) {
        const struct tok* tk = &ck->u->toks[at(ck, inner)->tok];
        out->f = num_parse(ck->u->src + tk->off, tk->len);
        out->f = negative ? -out->f : out->f;
        return 1;
    }
    uint64_t mag = 0;
    tok_u64(ck->u, at(ck, inner)->tok, &mag); /* the checker saw that it fits */
    if (type_is_float(t)) {
        out->f = negative ? -(double)mag : (double)mag;
    } else if (is_signed(t)) {
        out->i = negative ? (mag == (1ull << 63) ? INT64_MIN : -(int64_t)mag) : (int64_t)mag;
    } else {
        out->u = mag;
    }
    return 1;
}

static int fold_name(struct checker* ck, uint32_t n, struct cval* out) {
    uint32_t tok = at(ck, n)->tok;
    uint32_t d = ck->u->toks[tok].kind == T_UPPER ? names_lookup(ck, tok) : 0;
    if (d == 0 || ck->defs[d].kind != D_CONST) {
        check_error(
            ck, 10, "Literal", "%.*s is not a constant", tok_len(ck, tok), tok_text(ck, tok));
        return 0;
    }
    const struct def* def = &ck->defs[d];
    if (def->type == TY_ERR || is_str_type(ck, def->type)) {
        return 0; /* reported where it failed, or a string in a number */
    }
    memset(out, 0, sizeof *out);
    out->type = type_scalar(ck, def->type);
    if (type_is_float(out->type)) {
        memcpy(&out->f, &def->value, sizeof out->f);
    } else if (type_is_unsigned(out->type)) {
        out->u = def->value;
    } else {
        memcpy(&out->i, &def->value, sizeof out->i);
    }
    return 1;
}

/* -v and !v. Decision: a constant never wraps, so the negation of an
 * unsigned constant other than zero is an overflow. */
static int fold_unary(struct checker* ck, uint32_t n, struct cval* out) {
    const struct node* e = at(ck, n);
    struct cval        v;
    if (!fold(ck, e->a, &v)) {
        return 0;
    }
    *out = v;
    if (ck->u->toks[e->tok].kind == T_BANG) {
        out->i = !v.i;
        return 1;
    }
    if (type_is_float(v.type)) {
        out->f = -v.f;
        return 1;
    }
    if (type_is_unsigned(v.type)) {
        return v.u == 0 || overflow(ck, v.type);
    }
    if (v.i == INT64_MIN) {
        return overflow(ck, v.type);
    }
    out->i = -v.i;
    return in_range(out) || overflow(ck, v.type);
}

/* + - * / % in the operands' type, checked as the emitted C checks them
 * (lang/cexpr.c): an overflow, a zero divisor and the one quotient that
 * overflows are errors; a float result that is infinite is an overflow. */
static int fold_arith(
    struct checker* ck, uint8_t op, struct cval a, struct cval b, struct cval* out) {
    *out = a;
    if (type_is_float(a.type)) {
        if ((op == T_SLASH || op == T_PERCENT) && b.f == 0) {
            check_error(ck, 10, "Literal", "division by zero");
            return 0;
        }
        out->f =
            op == T_PLUS    ? a.f + b.f
            : op == T_MINUS ? a.f - b.f
            : op == T_STAR  ? a.f * b.f
            : op == T_SLASH
                ? a.f / b.f
                : num_fmod(a.f, b.f);
        return !__builtin_isinf(out->f) || overflow(ck, a.type);
    }
    if (op == T_SLASH || op == T_PERCENT) {
        if (is_signed(a.type) ? b.i == 0 : b.u == 0) {
            check_error(ck, 10, "Literal", "division by zero");
            return 0;
        }
        if (is_signed(a.type) && a.i == INT64_MIN && b.i == -1) {
            return overflow(ck, a.type);
        }
        if (is_signed(a.type)) {
            out->i = op == T_SLASH ? a.i / b.i : a.i % b.i;
        } else {
            out->u = op == T_SLASH ? a.u / b.u : a.u % b.u;
        }
        return in_range(out) || overflow(ck, a.type);
    }
    int over;
    if (is_signed(a.type)) {
        over = op == T_PLUS ? __builtin_add_overflow(a.i, b.i, &out->i)
             : op == T_MINUS
                 ? __builtin_sub_overflow(a.i, b.i, &out->i)
                 : __builtin_mul_overflow(a.i, b.i, &out->i);
    } else {
        over = op == T_PLUS ? __builtin_add_overflow(a.u, b.u, &out->u)
             : op == T_MINUS
                 ? __builtin_sub_overflow(a.u, b.u, &out->u)
                 : __builtin_mul_overflow(a.u, b.u, &out->u);
    }
    return (!over && in_range(out)) || overflow(ck, a.type);
}

/* The bits of an unsigned integer type. */
static uint64_t width_of(uint32_t t) {
    return t == TY_BYTE ? 8 : t == TY_U16 ? 16 : t == TY_U32 ? 32 : 64;
}

/* & | ^ << >> on an unsigned type, which the checker saw: a shift's bits
 * past the width go, as the emitted C drops them, and a count of the
 * width or more, which ends a cell at run time, is an error here. */
static int fold_bits(
    struct checker* ck, uint8_t op, struct cval a, struct cval b, struct cval* out) {
    char     buf[TYPE_STR_MAX];
    uint64_t width = width_of(a.type);
    uint64_t mask = width == 64 ? ~0ull : (1ull << width) - 1;
    *out = a;
    if ((op == T_SHL || op == T_SHR) && b.u >= width) {
        check_error(
            ck,
            10,
            "Literal",
            "shift by %llu, the width of %s or more",
            (unsigned long long)b.u,
            type_str(ck, a.type, buf));
        return 0;
    }
    switch (op) {
        case T_AMP:   out->u = a.u & b.u; break;
        case T_BAR:   out->u = a.u | b.u; break;
        case T_CARET: out->u = a.u ^ b.u; break;
        case T_SHL:   out->u = (a.u << b.u) & mask; break;
        default:      out->u = a.u >> b.u; break;
    }
    return 1;
}

/* A comparison of two values of one type, as a bool. */
static int compare(uint8_t op, const struct cval* a, const struct cval* b) {
    int c;
    if (type_is_float(a->type)) {
        c = a->f < b->f ? -1 : a->f > b->f ? 1 : 0;
    } else if (type_is_unsigned(a->type)) {
        c = a->u < b->u ? -1 : a->u > b->u ? 1 : 0;
    } else {
        c = a->i < b->i ? -1 : a->i > b->i ? 1 : 0;
    }
    switch (op) {
        case T_EQEQ: return c == 0;
        case T_NE:   return c != 0;
        case T_LT:   return c < 0;
        case T_LE:   return c <= 0;
        case T_GT:   return c > 0;
        default:     return c >= 0;
    }
}

static int fold_binary(struct checker* ck, uint32_t n, struct cval* out) {
    const struct node* e = at(ck, n);
    uint8_t            op = ck->u->toks[e->tok].kind;
    struct cval        a;
    struct cval        b;
    if (!fold(ck, e->a, &a) || !fold(ck, e->b, &b)) {
        return 0;
    }
    if (a.type != b.type) {
        return 0; /* the checker said so; a fold in either type would say a wrong second error */
    }
    memset(out, 0, sizeof *out);
    out->type = TY_BOOL;
    switch (op) {
        case T_ANDAND:  out->i = a.i && b.i; return 1;
        case T_OROR:    out->i = a.i || b.i; return 1;
        case T_PLUS:
        case T_MINUS:
        case T_STAR:
        case T_SLASH:
        case T_PERCENT: return fold_arith(ck, op, a, b, out);
        case T_AMP:
        case T_BAR:
        case T_CARET:
        case T_SHL:
        case T_SHR:     return fold_bits(ck, op, a, b, out);
        default:        out->i = compare(op, &a, &b); return 1;
    }
}

/* ---- units -------------------------------------------------------------- */

/* The decimal a number's token writes, digits / 10^places, without the
 * zeros a fraction ends in. 0 when it passes 64 bits or 18 places. */
static int decimal(const struct checker* ck, uint32_t tok, uint64_t* digits, uint32_t* places) {
    const struct tok* tk = &ck->u->toks[tok];
    const char*       s = ck->u->src + tk->off;
    uint32_t          len = tk->len;
    uint32_t          dot = len;
    uint64_t          v = 0;
    for (uint32_t i = 0; i < len; i++) {
        if (s[i] == '.') {
            dot = i;
        }
    }
    while (dot < len && s[len - 1] == '0') {
        len--;
    }
    for (uint32_t i = 0; i < len; i++) {
        if (i != dot
            && (__builtin_mul_overflow(v, 10ull, &v)
                || __builtin_add_overflow(v, (uint64_t)(s[i] - '0'), &v)))
        {
            return 0;
        }
    }
    *digits = v;
    *places = dot < len ? len - dot - 1 : 0;
    return *places <= 18;
}

/* Bound: Euclid's steps, fewer than 100 for 64 bits. */
static uint64_t gcd(uint64_t a, uint64_t b) {
    while (b != 0) {
        uint64_t r = a % b;
        a = b;
        b = r;
    }
    return a;
}

enum unit_result { UNIT_OK, UNIT_PARTIAL, UNIT_OVERFLOW, UNIT_DIGITS };

/* The number with a unit at n, which the checker passed (check_unit): the
 * number times the unit's constant, in the constant's type (lang.md 2,
 * "Units"). For an integer the product is taken in decimal and exactly, so
 * 2.5ms is 2,500,000 of a Duration that counts nanoseconds and 0.5ns is no
 * Duration: UNIT_PARTIAL. Decision: the factors shared with the power of ten
 * are divided out before the product, so that it needs no more than 64
 * bits and no division the cell's lang would have to bring (lang/cell).
 * The number's own digits are read in 64 bits, with at most 18 after the
 * point: UNIT_DIGITS past that, whatever the product would be.
 * A float is the two rounded and multiplied, as "1.5 * UNIT" would be. */
static enum unit_result unit_fold(struct checker* ck, uint32_t n, struct cval* out) {
    const struct node* e = at(ck, n);
    const struct def*  def = &ck->defs[names_lookup(ck, at(ck, e->a)->tok)];
    const struct tok*  tk = &ck->u->toks[e->tok];
    uint64_t           digits = 0;
    uint32_t           places = 0;
    memset(out, 0, sizeof *out);
    out->type = type_scalar(ck, def->type);
    if (type_is_float(out->type)) {
        double scale;
        memcpy(&scale, &def->value, sizeof scale);
        /* the nearest double of the digits, however many, with or without a point */
        out->f = scale * num_parse(ck->u->src + tk->off, tk->len);
        return __builtin_isinf(out->f) ? UNIT_OVERFLOW : UNIT_OK;
    }
    if (!decimal(ck, e->tok, &digits, &places)) {
        return UNIT_DIGITS;
    }
    int      negative = 0;
    uint64_t scale = def->value;
    if (is_signed(out->type)) {
        int64_t i;
        memcpy(&i, &def->value, sizeof i);
        negative = i < 0;
        scale = negative ? 0 - (uint64_t)i : (uint64_t)i;
    }
    uint64_t den = 1;
    for (uint32_t k = 0; k < places; k++) {
        den *= 10; /* at most 10^18 (decimal) */
    }
    uint64_t g = gcd(scale, den);
    scale /= g;
    den /= g;
    g = gcd(digits, den);
    digits /= g;
    den /= g;
    if (den != 1) {
        return UNIT_PARTIAL;
    }
    uint64_t mag;
    if (__builtin_mul_overflow(digits, scale, &mag)) {
        return UNIT_OVERFLOW;
    }
    if (!is_signed(out->type)) {
        out->u = mag;
    } else if (mag > (negative ? 1ull << 63 : (uint64_t)INT64_MAX)) {
        return UNIT_OVERFLOW;
    } else {
        out->i = negative ? (mag == 1ull << 63 ? INT64_MIN : -(int64_t)mag) : (int64_t)mag;
    }
    return in_range(out) ? UNIT_OK : UNIT_OVERFLOW;
}

/* A number with a unit, "12ms": the name directly after it is a constant
 * of a number, and the value is the number of them, typed as the constant
 * is, whatever the context expects. */
uint32_t check_unit(struct checker* ck, uint32_t n) {
    const struct node* e = at(ck, n);
    uint32_t           tok = at(ck, e->a)->tok;
    const struct tok*  first = &ck->u->toks[e->tok];
    int                len = (int)(ck->u->toks[tok].off + ck->u->toks[tok].len - first->off);
    const char*        text = ck->u->src + first->off; /* the number and its unit, as written */
    uint32_t           d = names_lookup(ck, tok);
    char               buf[TYPE_STR_MAX];
    char               scalar[TYPE_STR_MAX];
    if (d == 0) {
        check_unresolved(ck, pending_name(ck, tok), "%.*s", tok_len(ck, tok), tok_text(ck, tok));
        return TY_ERR;
    }
    if (ck->defs[d].kind == D_CONST && ck->defs[d].state == DS_CHECKING) {
        const_cycle(ck, d);
        return TY_ERR;
    }
    if (ck->defs[d].kind == D_CONST) {
        check_def(ck, d);
    }
    uint32_t t = ck->defs[d].kind == D_CONST ? ck->defs[d].type : 0;
    if (t == TY_ERR) {
        return TY_ERR; /* reported where it failed */
    }
    if (t == 0 || !type_is_numeric(type_scalar(ck, t))) {
        /* by its full name: it may hide the unit meant, the prelude's ns
         * under a function ns of this namespace, which is then "@ns" */
        char name[DEF_STR_MAX];
        check_error(
            ck,
            10,
            "Literal",
            "%s is no unit: a unit is a constant of a number",
            def_str(ck, d, name));
        return TY_ERR;
    }
    if (type_span(ck, t) != 0) {
        /* five of a moment is no moment: a point is reached by a span from
         * another (lang.md 2, "Points") */
        char name[DEF_STR_MAX];
        check_error(
            ck,
            10,
            "Literal",
            "%s is no unit: it is a %s, a point, which has none",
            def_str(ck, d, name),
            type_str(ck, t, buf));
        return TY_ERR;
    }
    struct cval cv;
    switch (unit_fold(ck, n, &cv)) {
        case UNIT_OK: return t;
        case UNIT_PARTIAL:
            check_error(
                ck,
                10,
                "Literal",
                "%.*s is not whole: %s is %s",
                len,
                text,
                type_str(ck, t, buf),
                type_str(ck, cv.type, scalar));
            return TY_ERR;
        case UNIT_DIGITS:
            check_error(
                ck,
                10,
                "Literal",
                "%.*s has more digits than a unit takes: 64 bits of them, 18 after the point",
                len,
                text);
            return TY_ERR;
        default:
            check_error(ck, 10, "Literal", "%.*s does not fit %s", len, text, type_str(ck, t, buf));
            return TY_ERR;
    }
}

/* The value of n, an expression the checker typed: literals, constants and
 * the operators fold; anything else is not constant. */
static int fold(struct checker* ck, uint32_t n, struct cval* out) {
    const struct node* e = at(ck, n);
    switch (e->kind) {
        case N_INT:
        case N_DEC:
            if (e->a != 0) {
                return unit_fold(ck, n, out) == UNIT_OK; /* check_unit said what is wrong */
            }
            return fold_literal(ck, n, ck->ntype[n], out);
        case N_BOOL:
            memset(out, 0, sizeof *out);
            out->type = TY_BOOL;
            out->i = tok_is(ck, e->tok, "true");
            return 1;
        case N_NAME:  return fold_name(ck, n, out);
        case N_UNARY: {
            /* A literal under minus signs is typed as a whole (lang/expr.c),
             * so it is read as a whole. */
            uint32_t inner = e->a;
            while (at(ck, inner)->kind == N_UNARY) {
                inner = at(ck, inner)->a;
            }
            if ((at(ck, inner)->kind == N_INT || at(ck, inner)->kind == N_DEC)
                && at(ck, inner)->a == 0)
            {
                return fold_literal(ck, n, ck->ntype[n], out);
            }
            return fold_unary(ck, n, out);
        }
        case N_BINARY: return fold_binary(ck, n, out);
        default:
            check_error(ck, 10, "Literal", "a constant is literals, constants and operators");
            return 0;
    }
}

/* A folded scalar's bits, as a constant of type t keeps them (struct
 * def.value). */
static uint64_t cval_bits(const struct checker* ck, uint32_t t, const struct cval* cv) {
    uint64_t bits;
    if (type_is_float(type_scalar(ck, t))) {
        memcpy(&bits, &cv->f, sizeof bits);
    } else if (type_is_unsigned(type_scalar(ck, t))) {
        bits = cv->u;
    } else {
        memcpy(&bits, &cv->i, sizeof bits);
    }
    return bits;
}

uint64_t unit_bits(struct checker* ck, uint32_t n) {
    struct cval cv;
    unit_fold(ck, n, &cv); /* the checker saw that it folds */
    return cval_bits(ck, cv.type, &cv);
}

/* ---- strings ------------------------------------------------------------ */

/* Decision: the escapes are \n, \t, \r, \0, \" and \\, and no other. */
int str_escape(char c) {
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

uint32_t str_decode(const struct checker* ck, uint32_t n, uint8_t* out, uint32_t max) {
    const struct tok* tk = &ck->u->toks[at(ck, n)->tok];
    const char*       s = ck->u->src + tk->off + 1; /* inside the quotes */
    uint32_t          len = tk->len - 2;
    uint32_t          count = 0;
    for (uint32_t i = 0; i < len; i++, count++) {
        int c = (uint8_t)s[i];
        if (s[i] == '\\') {
            c = i + 1 < len ? str_escape(s[i + 1]) : -1;
            if (c < 0) {
                return UINT32_MAX;
            }
            i++;
        }
        if (count < max) {
            out[count] = (uint8_t)c;
        }
    }
    return count;
}

/* ---- constants of a rec --------------------------------------------------- */

int const_field(const struct checker* ck, uint32_t t) {
    const struct type* x = &ck->types[t];
    if (is_scalar(type_scalar(ck, t))) {
        return CF_SCALAR;
    }
    if (x->kind == TY_BOUND && type_scalar(ck, x->a) == TY_BYTE) {
        return CF_BOUND;
    }
    return x->kind == TY_PROG ? CF_PROG : CF_NONE;
}

static uint32_t rec_fields(const struct checker* ck, uint32_t t) {
    return at(ck, at(ck, ck->defs[ck->types[t].a].node)->a)->a;
}

/* The string literal a buffer n byte field's value v is: v itself, or the
 * literal of the string constant v names; 0 for anything else. */
uint32_t str_node(struct checker* ck, uint32_t v) {
    if (at(ck, v)->kind == N_STR) {
        return v;
    }
    uint32_t tok = at(ck, v)->tok;
    uint32_t d =
        at(ck, v)->kind == N_NAME && ck->u->toks[tok].kind == T_UPPER ? names_lookup(ck, tok) : 0;
    if (d == 0 || ck->defs[d].kind != D_CONST || !is_str_type(ck, ck->defs[d].type)) {
        return 0;
    }
    uint32_t lit = (uint32_t)ck->defs[d].value;
    return at(ck, lit)->kind == N_STR ? lit : 0; /* a blob's bytes are not the compiler's */
}

int const_blob(const struct checker* ck, uint32_t d, uint8_t id[32]) {
    const struct def* def = &ck->defs[d];
    if (def->kind != D_CONST || def->type == TY_ERR || ck->types[def->type].kind != TY_SLICE) {
        return 0;
    }
    const struct node* v = &ck->u->nodes[(uint32_t)def->value];
    return v->kind == N_BLOB && blob_id(ck->u, v->tok, id);
}

/* Field f of a constant's construction, of type ft, whose value is v,
 * folded into *out as checker.cfields keeps it; 0 when it is no constant,
 * said, or failed where it was said. */
static int fold_field(struct checker* ck, uint32_t f, uint32_t ft, uint32_t v, uint64_t* out) {
    int         flen = tok_len(ck, at(ck, f)->tok);
    const char* fname = tok_text(ck, at(ck, f)->tok);
    if (ck->ntype[v] == TY_ERR) {
        return 0; /* a constant or a prog that failed, said where it failed */
    }
    switch (const_field(ck, ft)) {
        case CF_SCALAR: {
            struct cval cv;
            if (!fold(ck, v, &cv)) {
                return 0;
            }
            *out = cval_bits(ck, ft, &cv);
            return 1;
        }
        case CF_BOUND: {
            uint32_t s = str_node(ck, v);
            uint32_t len = s != 0 ? str_decode(ck, s, NULL, 0) : 0;
            if (s == 0) {
                check_error(
                    ck,
                    10,
                    "Literal",
                    "field %.*s is a string literal or a string constant",
                    flen,
                    fname);
            } else if (len == UINT32_MAX) {
                check_error(ck, 10, "Literal", "field %.*s holds an unknown escape", flen, fname);
            } else if (len > ck->types[ft].b) {
                check_error(
                    ck,
                    10,
                    "Literal",
                    "field %.*s holds at most %u bytes, got %u",
                    flen,
                    fname,
                    ck->types[ft].b,
                    len);
            } else {
                *out = s;
                return 1;
            }
            return 0;
        }
        case CF_PROG: {
            uint32_t b = at(ck, v)->kind == N_CALL ? builtin_of(ck, v) : 0;
            if (b == 0 || sys_at(b)->special != SB_PROG) {
                check_error(ck, 10, "Literal", "field %.*s is a prog f", flen, fname);
                return 0;
            }
            *out = ck->ninst[v];
            return 1;
        }
        default: return 0; /* refused with the rec's fields */
    }
}

/* A constant of a rec (docs/lang.md 2): each field of the rec a scalar,
 * a buffer n byte or a prog T, and the value a construction of it, checked
 * as any construction is but that a buffer n byte field takes a string
 * (X_CONST, lang/call.c check_cons); then each field folded, a scalar as a
 * scalar constant's value, a string of at most n bytes, a prog f.
 * Decision: the folded fields are kept in the checker's table, in field
 * order from def.value, so that the hasher and other readers
 * can use the value with nothing folded again and nothing
 * allocated: a scalar's bits as def.value keeps a scalar constant's, a
 * buffer's string literal (N_STR, its own or a string constant's) and 0 for
 * the empty buffer, a prog's instance of the program's root function and 0
 * for the zero prog; a field the construction leaves out is 0, its type's
 * zero. A nested rec, a counted arr, an enum and every other field wait for a
 * constant that needs one. */
static void check_const_rec(struct checker* ck, uint32_t d, uint32_t t) {
    struct def*        def = &ck->defs[d];
    const struct node* c = at(ck, def->node);
    const struct node* e = at(ck, c->b);
    char               buf[TYPE_STR_MAX];
    char               rec[TYPE_STR_MAX];
    struct place       pl;
    uint32_t           nf = 0;
    for (uint32_t p = rec_fields(ck, t); p != 0; p = at(ck, p)->next, nf++) {
        uint32_t ft = field_type(ck, p);
        if (ft == TY_ERR) {
            return; /* said at the rec */
        }
        if (const_field(ck, ft) == CF_NONE) {
            check_error(
                ck,
                8,
                "Type",
                "a constant of %s: field %.*s is %s, which waits for a constant that needs one",
                type_str(ck, t, rec),
                tok_len(ck, at(ck, p)->tok),
                tok_text(ck, at(ck, p)->tok),
                type_str(ck, ft, buf));
            return;
        }
    }
    uint32_t errors = ck->errors;
    uint32_t v = check_expr(ck, c->b, t, e->kind == N_CONS ? X_CONST : 0, &pl);
    if (v == TY_ERR || ck->errors != errors) {
        return;
    }
    if (!type_fits(ck, v, t, 0)) {
        type_error(ck, t, v);
        return;
    }
    if (e->kind != N_CONS) {
        check_error(ck, 10, "Literal", "a constant of a rec is a construction of it");
        return;
    }
    if (nf > CFIELDS_MAX - ck->cfield_count) {
        check_error(
            ck, 4, "Limit", "more than %u slots for record constants and sourceof", CFIELDS_MAX);
        return;
    }
    uint64_t* fields = &ck->cfields[ck->cfield_count];
    memset(fields, 0, sizeof fields[0] * nf);
    /* Bound: the construction's fields, which check_cons matched to the
     * rec's, named or each in its place. */
    uint32_t place = 0;
    for (uint32_t a = e->a; a != 0; a = at(ck, a)->next, place++) {
        uint32_t named = at(ck, a)->kind == N_NAMED;
        uint32_t i = 0;
        uint32_t f = rec_fields(ck, t);
        while (named ? !tok_eq(ck, at(ck, f)->tok, at(ck, a)->tok) : i != place) {
            f = at(ck, f)->next;
            i++;
        }
        if (!fold_field(ck, f, field_type(ck, f), named ? at(ck, a)->a : a, &fields[i])) {
            return;
        }
    }
    def->value = ck->cfield_count;
    ck->cfield_count += nf;
    def->type = t;
}

/* ---- a value as text ---------------------------------------------------- */

static void scalar_text(const struct checker* ck, uint32_t t, uint64_t bits, struct out* out) {
    uint32_t s = type_scalar(ck, t);
    if (type_is_float(s)) {
        double v;
        char   text[NUM_G17_MAX];
        memcpy(&v, &bits, sizeof v);
        num_shortest(v, s == TY_F32, text);
        out_put(out, text);
    } else if (s == TY_BOOL) {
        out_put(out, bits ? "true" : "false");
    } else if (type_is_unsigned(s)) {
        out_printf(out, "%llu", (unsigned long long)bits);
    } else {
        out_printf(out, "%lld", (long long)bits);
    }
}

static void node_text(const struct checker* ck, uint32_t n, struct out* out) {
    uint32_t tok = at(ck, n)->tok;
    out_bytes(out, tok_text(ck, tok), (uint32_t)tok_len(ck, tok));
}

static void field_text(struct checker* ck, uint32_t t, uint64_t v, struct out* out) {
    char name[DEF_STR_MAX];
    switch (const_field(ck, t)) {
        case CF_SCALAR: scalar_text(ck, t, v, out); break;
        case CF_BOUND:
            if (v == 0) {
                out_put(out, "\"\"");
            } else {
                node_text(ck, (uint32_t)v, out);
            }
            break;
        case CF_PROG:
            out_put3(out, "prog", v ? " " : "", v ? def_str(ck, ck->gnodes[v].def, name) : "");
            break;
        default: break; /* check_const_rec passes no other */
    }
}

bool const_text(struct checker* ck, uint32_t d, struct out* out) {
    const struct def* def = &ck->defs[d];
    if (def->kind != D_CONST || def->state != DS_DONE || !def->type || def->type == TY_ERR) {
        return false;
    }
    if (ck->types[def->type].kind == TY_REC) {
        const uint64_t* v = &ck->cfields[def->value];
        const char*     before = "{ ";
        for (uint32_t f = rec_fields(ck, def->type); f != 0; f = at(ck, f)->next, before = ", ") {
            out_put(out, before);
            node_text(ck, f, out);
            out_put(out, " = ");
            field_text(ck, field_type(ck, f), *v++, out);
        }
        out_put(out, before[0] == ',' ? " }" : "{ }");
    } else if (is_str_type(ck, def->type)) {
        uint32_t n = (uint32_t)def->value;
        out_put(out, at(ck, n)->kind == N_BLOB ? "blob " : "");
        node_text(ck, n, out);
    } else {
        scalar_text(ck, def->type, def->value, out);
    }
    return true;
}

/* ---- the definition ----------------------------------------------------- */

/* The constant's type, then its value typed against it as any expression
 * is and folded. Decision: the type is a scalar, so that the value is a C
 * literal, or arr byte, a named string literal, whose value is the literal
 * itself and whose every use is that literal, or a blob, or a rec of those a
 * constant's field may be (check_const_rec); a constant of an enum or
 * anything else waits for a program that wants one. */
void check_const(struct checker* ck, uint32_t d) {
    struct def*        def = &ck->defs[d];
    const struct node* c = at(ck, def->node);
    uint32_t           t = resolve_type(ck, c->a);
    char               buf[TYPE_STR_MAX];
    def->type = TY_ERR; /* until folded: a use of a failed constant is silent */
    if (t == TY_ERR) {
        return;
    }
    ck->stmt = 1;
    if (ck->types[t].kind == TY_REC) {
        check_const_rec(ck, d, t);
        return;
    }
    if (!is_scalar(type_scalar(ck, t)) && !is_str_type(ck, t)) {
        check_error(
            ck, 8, "Type", "a constant is a scalar, a str or a rec, not %s", type_str(ck, t, buf));
        return;
    }
    if (at(ck, c->b)->kind == N_BLOB) {
        /* blob "id": the bytes the id names, which the cell is lent at its
         * start (lang.md 2, "Blobs"); every use is that slice */
        if (!is_str_type(ck, t)) {
            check_error(ck, 8, "Type", "a blob is a str, not %s", type_str(ck, t, buf));
            return;
        }
        def->value = c->b;
        def->type = t;
        return;
    }
    struct place pl;
    uint32_t     v = check_expr(ck, c->b, t, 0, &pl);
    if (v == TY_ERR) {
        return;
    }
    if (!type_fits(ck, v, t, 0)) {
        type_error(ck, t, v);
        return;
    }
    if (is_str_type(ck, t)) {
        if (at(ck, c->b)->kind != N_STR) {
            check_error(ck, 10, "Literal", "a string constant is a string literal");
            return;
        }
        def->value = c->b;
        def->type = t;
        return;
    }
    struct cval cv;
    if (!fold(ck, c->b, &cv)) {
        return;
    }
    def->value = cval_bits(ck, t, &cv);
    def->type = t;
}

/* A constant named while it is being checked, through the constants and
 * globals between: the cycle from it back to itself, reported at it, as
 * E017 reports a cycle of calls (lang.md 5). */
void const_cycle(struct checker* ck, uint32_t d) {
    char     msg[512];
    uint32_t len = 0;
    uint32_t first = 0;
    while (first < ck->depth && ck->chain[first] != d) {
        first++;
    }
    for (uint32_t k = first; k <= ck->depth; k++) {
        uint32_t tok = ck->defs[k < ck->depth ? ck->chain[k] : d].tok;
        int      n = snprintf(
            msg + len,
            sizeof msg - len,
            "%s%.*s",
            len == 0 ? "" : " -> ",
            tok_len(ck, tok),
            tok_text(ck, tok));
        if (n < 0 || (uint32_t)n >= sizeof msg - len) {
            break;
        }
        len += (uint32_t)n;
    }
    uint32_t saved_def = ck->def;
    uint32_t saved_stmt = ck->stmt;
    ck->def = d;
    ck->stmt = 1;
    check_error(ck, 17, "Recursion", "%s", msg);
    ck->def = saved_def;
    ck->stmt = saved_stmt;
}

/* ---- counts ------------------------------------------------------------- */

int const_is_count(struct checker* ck, uint32_t n) {
    if (n == 0) {
        return 0;
    }
    if (at(ck, n)->kind == N_INT) {
        return 1; /* with a unit too, which const_count refuses by name */
    }
    if (at(ck, n)->kind != N_NAME || ck->u->toks[at(ck, n)->tok].kind != T_UPPER) {
        return 0;
    }
    uint32_t d = names_lookup(ck, at(ck, n)->tok);
    return d != 0 && ck->defs[d].kind == D_CONST;
}

/* Whether a type begins at the argument n: a name of upper case that
 * names no constant, or a type word with no qualifier. A constant after a
 * type written as an expression is the builtin's own argument, a channel's
 * depth or the value decode and load take, so "channel arr item DEPTH" has
 * item, a type's name mistyped, as its element type, refused as no type.
 * In a declaration nothing follows a type, so there lang/parse.c type_at
 * takes any name of upper case to begin one, and "arr item DEPTH" refuses
 * item as no count. */
static int type_begins(struct checker* ck, uint32_t n) {
    if (n == 0 || at(ck, n)->kind != N_NAME || const_is_count(ck, n)) {
        return 0;
    }
    const struct tok* t = &ck->u->toks[at(ck, n)->tok];
    return t->kind == T_UPPER
        || (t->kind == T_LOWER && !t->qual && !t->full && type_word_at(ck, at(ck, n)->tok));
}

int const_miscount(struct checker* ck, uint32_t n) {
    if (n == 0 || at(ck, n)->kind != N_NAME) {
        return 0;
    }
    const struct tok* t = &ck->u->toks[at(ck, n)->tok];
    return t->kind == T_LOWER && !t->qual && !t->full && !type_word_at(ck, at(ck, n)->tok)
        && type_begins(ck, at(ck, n)->next);
}

uint32_t const_count(struct checker* ck, uint32_t n, uint64_t max) {
    uint64_t v = 0;
    int      ok = 0;
    if (n != 0 && at(ck, n)->kind == N_INT) {
        ok = at(ck, n)->a == 0 && tok_u64(ck->u, at(ck, n)->tok, &v);
    } else if (n != 0 && at(ck, n)->kind == N_NAME && ck->u->toks[at(ck, n)->tok].kind == T_UPPER) {
        uint32_t d = names_lookup(ck, at(ck, n)->tok);
        if (d != 0 && ck->defs[d].kind == D_CONST) {
            if (ck->defs[d].state == DS_CHECKING) {
                const_cycle(ck, d);
                return 0;
            }
            check_def(ck, d);
            uint32_t t = ck->defs[d].type;
            if (t == TY_ERR) {
                return 0; /* reported where it failed */
            }
            if (type_is_integer(type_scalar(ck, t))) {
                int64_t i;
                memcpy(&i, &ck->defs[d].value, sizeof i);
                ok = type_is_unsigned(type_scalar(ck, t)) || i >= 0;
                v = ck->defs[d].value;
            }
        }
    }
    if (!ok || v == 0 || v > max) {
        if (n != 0 && at(ck, n)->kind == N_INT && at(ck, n)->a != 0) {
            check_error(
                ck,
                10,
                "Literal",
                "a count from 1 to %llu takes no unit: a literal or a constant",
                (unsigned long long)max);
        } else if (
            n != 0 && at(ck, n)->kind == N_NAME && ck->u->toks[at(ck, n)->tok].kind == T_UPPER
            && names_lookup(ck, at(ck, n)->tok) != 0
            && ck->defs[names_lookup(ck, at(ck, n)->tok)].kind == D_TYPE
            && ck->defs[names_lookup(ck, at(ck, n)->tok)].nvars != 0)
        {
            /* "buffer Box int": a name before a type is the count
             * (lang.md 2, "Types"), which a generic type before its
             * arguments is not */
            check_error(
                ck,
                10,
                "Literal",
                "%.*s is a generic type where a count stands: write it and its arguments in "
                "parentheses",
                tok_len(ck, at(ck, n)->tok),
                tok_text(ck, at(ck, n)->tok));
        } else if (n != 0) {
            check_error(
                ck,
                10,
                "Literal",
                "%.*s is not a count from 1 to %llu: a literal or a constant",
                tok_len(ck, at(ck, n)->tok),
                tok_text(ck, at(ck, n)->tok),
                (unsigned long long)max);
        } else {
            check_error(
                ck,
                10,
                "Literal",
                "a count from 1 to %llu is missing: a literal or a constant",
                (unsigned long long)max);
        }
        return 0;
    }
    ck->ntype[n] = TY_INT;
    return (uint32_t)v;
}

/* ---- zero values ---------------------------------------------------------- */

/* Bounded by the depth types nest through definitions; a type that holds
 * itself is reported by the stacks pass. Decision: the zero value of a type
 * is its all-zero bytes when those are a value of it. An ordinary enum zeroes to
 * its first variant with that variant's fields zero, whether or not the
 * variant has fields; a bare link has none, since 0 is no offset to a value
 * and the type has no None. Globals without an initializer historically allow
 * empty handles and links. A Program needs an entry even in a global,
 * and every live explicitly tagged enum still needs a zero tag. */
static int has_zero(struct checker* ck, uint32_t t, uint32_t depth, int global) {
    const struct type* ty = &ck->types[t];
    if (depth > PARSE_DEPTH_MAX) {
        return 0;
    }
    switch (ty->kind) {
        case TY_INT:
        case TY_BYTE:
        case TY_FLOAT:
        case TY_BOOL:
        case TY_I8:
        case TY_I16:
        case TY_I32:
        case TY_U16:
        case TY_U32:
        case TY_U64:
        case TY_F32:
        case TY_OPT:
        case TY_ARR:
        case TY_BOUND:
        case TY_VEC:
        case TY_SLICE:   /* sixteen zero bytes, the empty slice (lang.md 3, "Slices") */
        case TY_OBJ:
        case TY_PROG:
        case TY_ERR:     return 1; /* a field's type that already failed, said there */
        case TY_PROGRAM: return 0;
        case TY_FIX:
        case TY_PACKED:  return has_zero(ck, ty->a, depth + 1, global);
        case TY_REC:
        case TY_ENUM:    {
            const struct node* body = at(ck, at(ck, ck->defs[ty->a].node)->a);
            uint32_t           fields = body->a;
            if (body->kind == N_ENUM) {
                uint32_t zero = enum_zero_variant(ck->u, body);
                if (zero == 0) {
                    return 0;
                }
                fields = at(ck, zero)->a;
            }
            for (uint32_t p = fields; p != 0; p = at(ck, p)->next) {
                if (!has_zero(ck, field_type(ck, p), depth + 1, global)) {
                    return 0;
                }
            }
            return 1;
        }
        default: return global;
    }
}

int type_has_zero(struct checker* ck, uint32_t t) {
    return has_zero(ck, t, 0, 0);
}

int global_has_zero(struct checker* ck, uint32_t t) {
    return has_zero(ck, t, 0, 1);
}
