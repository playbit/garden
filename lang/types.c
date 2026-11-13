/* lang/types.c: the types of the Garden app language (docs/lang.md section
 * 2, "Types"), interned in one table so that a type is an index and two
 * types are equal when their indices are. Resolution turns a type node of
 * the tree into an index; fits and unify decide what may be passed, bound
 * or assigned where (lang.md 2, "Binding and references"); subst fills a
 * generic function's variables with an instance's bindings. */
#include <string.h>
#include "lang/check.h"

static const char* const scalar_names[TY_CELL + 1] = {
    "none", "?",   "no value", "never", "int", "byte", "float", "bool",
    "i8",   "i16", "i32",      "u16",   "u32", "u64",  "f32",   "cell",
};

/* ---- the table -------------------------------------------------------- */

void types_init(struct checker* ck) {
    /* The scalars first, so that a scalar's id is its kind. */
    memset(ck->type_buckets, 0, sizeof ck->type_buckets);
    for (uint32_t k = 0; k <= TY_CELL; k++) {
        struct type* t = &ck->types[k];
        memset(t, 0, sizeof *t);
        t->kind = (uint8_t)k;
    }
    ck->type_count = TY_CELL + 1;
}

/* Whether the fields of a type of this kind are types (a, or a and b). */
static int kind_has_elem(uint8_t kind) {
    switch (kind) {
        case TY_FIX:
        case TY_ARR:
        case TY_BOUND:
        case TY_VEC:
        case TY_VIEW:
        case TY_REF:
        case TY_LINK:
        case TY_OPT:
        case TY_PACKED:
        case TY_WCHAN:
        case TY_RCHAN:
        case TY_TASK:
        case TY_FN:
        case TY_TUPLE:
        case TY_LIST:   return 1;
        default:        return 0;
    }
}

static int kind_has_b(uint8_t kind) {
    return kind == TY_FN || kind == TY_LIST;
}

uint32_t type_new(struct checker* ck, uint8_t kind, uint32_t a, uint32_t b) {
    if (kind <= TY_CELL) {
        return kind; /* a scalar is its own id */
    }
    if (kind_has_elem(kind) && (a == TY_ERR || (kind_has_b(kind) && b == TY_ERR))) {
        return TY_ERR; /* what failed stays failed */
    }
    uint32_t h = (kind * 2654435761u ^ a * 40503u ^ b * 2246822519u) & (TYPES_MAX - 1);
    for (uint32_t t = ck->type_buckets[h]; t != 0; t = ck->types[t].chain) {
        const struct type* ty = &ck->types[t];
        if (ty->kind == kind && ty->a == a && ty->b == b) {
            return t;
        }
    }
    if (ck->type_count == TYPES_MAX) {
        check_error(ck, 4, "Limit", "more than %u types", TYPES_MAX);
        return TY_ERR;
    }
    uint32_t     t = ck->type_count++;
    struct type* ty = &ck->types[t];
    ty->kind = kind;
    ty->a = a;
    ty->b = b;
    ty->has_var =
        kind == TY_VAR
        || (kind_has_elem(kind)
            && (ck->types[a].has_var || (kind_has_b(kind) && ck->types[b].has_var)));
    ty->chain = ck->type_buckets[h];
    ck->type_buckets[h] = t;
    return t;
}

/* The list of items[0..count), built from the end. */
uint32_t type_list(struct checker* ck, const uint32_t* items, uint32_t count) {
    uint32_t l = 0;
    for (uint32_t i = count; i > 0; i--) {
        l = type_new(ck, TY_LIST, items[i - 1], l);
    }
    return l;
}

uint32_t type_of_def(struct checker* ck, uint32_t d) {
    const struct node* n = &ck->u->nodes[ck->defs[d].node];
    uint8_t            k = ck->u->nodes[n->a].kind == N_REC ? TY_REC : TY_ENUM;
    return type_new(ck, k, d, 0);
}

/* The type of a result list: no value, the one type, or a tuple. */
uint32_t type_results(struct checker* ck, uint32_t list) {
    if (list == 0) {
        return TY_UNIT;
    }
    if (ck->types[list].b == 0) {
        return ck->types[list].a;
    }
    return type_new(ck, TY_TUPLE, list, 0);
}

/* What a reference reaches: references are transparent (lang.md 2). */
uint32_t type_through(const struct checker* ck, uint32_t t) {
    if (ck->types[t].kind == TY_REF) {
        return ck->types[t].a;
    }
    return t;
}

int type_is_integer(uint32_t t) {
    return t == TY_INT || t == TY_BYTE || (t >= TY_I8 && t <= TY_U64);
}

int type_is_unsigned(uint32_t t) {
    return t == TY_BYTE || t == TY_U16 || t == TY_U32 || t == TY_U64;
}

int type_is_float(uint32_t t) {
    return t == TY_FLOAT || t == TY_F32;
}

int type_is_numeric(uint32_t t) {
    return type_is_integer(t) || type_is_float(t);
}

/* Something with elements and a length: indexed, sliced, iterated. */
int type_is_sized(const struct checker* ck, uint32_t t) {
    switch (ck->types[t].kind) {
        case TY_FIX:
        case TY_ARR:
        case TY_BOUND:
        case TY_VEC:
        case TY_VIEW:  return 1;
        default:       return 0;
    }
}

/* A reference type: ref T, view T, opt ref T (lang.md 2, "Binding and
 * references"). Binding one aliases; assigning one retargets. */
int type_is_reference(const struct checker* ck, uint32_t t) {
    const struct type* ty = &ck->types[t];
    if (ty->kind == TY_OPT) {
        ty = &ck->types[ty->a];
    }
    return ty->kind == TY_REF || ty->kind == TY_VIEW;
}

int type_is_bool_or_opt(const struct checker* ck, uint32_t t) {
    return t == TY_BOOL || ck->types[t].kind == TY_OPT;
}

/* A handle (lang.md 4, "Handles are single-owner"): what a holder has is a
 * right, counted by the runtime or by sv, so a value of this type moves
 * rather than copies and drops at its binding's scope exit. */
int type_is_handle(const struct checker* ck, uint32_t t) {
    switch (ck->types[t].kind) {
        case TY_WCHAN:
        case TY_RCHAN:
        case TY_TASK:
        case TY_CAP:
        case TY_CELL:  return 1;
        default:       return 0;
    }
}

/* Whether t holds a handle at any depth: through fields, variants,
 * elements, an opt or a packed. Bounded by the depth types nest through
 * definitions; a type that holds itself was reported by the stacks pass. */
static int holds_handle(struct checker* ck, uint32_t t, uint32_t depth) {
    const struct type* ty = &ck->types[t];
    if (depth > PARSE_DEPTH_MAX || type_is_handle(ck, t)) {
        return depth <= PARSE_DEPTH_MAX;
    }
    switch (ty->kind) {
        case TY_FIX:
        case TY_ARR:
        case TY_BOUND:
        case TY_VEC:
        case TY_OPT:
        case TY_PACKED: return holds_handle(ck, ty->a, depth + 1);
        case TY_TUPLE:
            for (uint32_t l = ty->a; l != 0; l = ck->types[l].b) {
                if (holds_handle(ck, ck->types[l].a, depth + 1)) {
                    return 1;
                }
            }
            return 0;
        case TY_REC:
        case TY_ENUM: {
            const struct node* body = &ck->u->nodes[ck->u->nodes[ck->defs[ty->a].node].a];
            for (uint32_t v = body->a; v != 0; v = ck->u->nodes[v].next) {
                uint32_t fields = body->kind == N_REC ? v : ck->u->nodes[v].a;
                for (uint32_t p = fields; p != 0; p = ck->u->nodes[p].next) {
                    if (holds_handle(ck, field_type(ck, p), depth + 1)) {
                        return 1;
                    }
                }
                if (body->kind == N_REC) {
                    break;
                }
            }
            return 0;
        }
        default: return 0;
    }
}

int type_has_handle(struct checker* ck, uint32_t t) {
    return t != TY_ERR && holds_handle(ck, t, 0);
}

/* ---- resolution ------------------------------------------------------- */

static uint32_t scalar_of_word(const struct checker* ck, uint32_t tok) {
    for (uint32_t k = TY_INT; k <= TY_CELL; k++) {
        if (tok_is(ck, tok, scalar_names[k])) {
            return k;
        }
    }
    return 0;
}

static uint8_t con_of_word(const struct checker* ck, uint32_t tok) {
    static const struct {
        const char* word;
        uint8_t     kind;
    } cons[] = {
        { "arr", TY_ARR },     { "vec", TY_VEC },   { "view", TY_VIEW },     { "ref", TY_REF },
        { "link", TY_LINK },   { "opt", TY_OPT },   { "packed", TY_PACKED }, { "wchan", TY_WCHAN },
        { "rchan", TY_RCHAN }, { "task", TY_TASK }, { "cap", TY_CAP },       { "fix", TY_FIX },
        { "bound", TY_BOUND },
    };
    for (uint32_t i = 0; i < sizeof cons / sizeof cons[0]; i++) {
        if (tok_is(ck, tok, cons[i].word)) {
            return cons[i].kind;
        }
    }
    return TY_NONE;
}

/* cap Memory, Channel, Any, Display and Input: the capability kinds of cell/sys.h,
 * known by their words; lib.Memory is a definition of lib and no kind. */
uint32_t resolve_cap_name(struct checker* ck, uint32_t tok) {
    if (ck->u->toks[tok].qual) {
        check_error(ck, 5, "UnknownType", "cap takes Memory, Channel, Any, Display or Input");
        return TY_ERR;
    }
    if (tok_is(ck, tok, "Memory")) {
        return type_new(ck, TY_CAP, CAP_MEMORY, 0);
    }
    if (tok_is(ck, tok, "Channel")) {
        return type_new(ck, TY_CAP, CAP_CHANNEL, 0);
    }
    if (tok_is(ck, tok, "Any")) {
        return type_new(ck, TY_CAP, CAP_ANY, 0);
    }
    if (tok_is(ck, tok, "Display")) {
        return type_new(ck, TY_CAP, CAP_DISPLAY, 0);
    }
    if (tok_is(ck, tok, "Input")) {
        return type_new(ck, TY_CAP, CAP_INPUT, 0);
    }
    check_error(ck, 5, "UnknownType", "cap takes Memory, Channel, Any, Display or Input");
    return TY_ERR;
}

static uint32_t cap_of_name(struct checker* ck, uint32_t n) {
    const struct node* t = &ck->u->nodes[n];
    if (t->kind != N_TNAME) {
        check_error(ck, 5, "UnknownType", "cap takes Memory, Channel, Any, Display or Input");
        return TY_ERR;
    }
    return resolve_cap_name(ck, t->tok);
}

/* A single upper-case letter that no definition names is a type variable
 * of the function whose signature it is in (lang.md 2: "fn filter xs view
 * T, keep (fn T -> bool) -> vec T"). Decision: one letter, so that a
 * misspelled type name is an error rather than a silent generic. In a body
 * it is the instance's binding. */
static uint32_t type_variable(struct checker* ck, uint32_t tok) {
    if (ck->sigfn != 0) {
        struct def* d = &ck->defs[ck->sigfn];
        for (uint32_t k = 0; k < d->nvars; k++) {
            if (tok_eq(ck, d->vars[k], tok)) {
                return type_new(ck, TY_VAR, k, 0);
            }
        }
        if (d->nvars == FN_VARS_MAX) {
            check_error(ck, 4, "Limit", "more than %u type variables", FN_VARS_MAX);
            return TY_ERR;
        }
        d->vars[d->nvars] = tok;
        return type_new(ck, TY_VAR, d->nvars++, 0);
    }
    if (ck->inst != 0) {
        const struct gnode* g = &ck->gnodes[ck->inst];
        const struct def*   d = &ck->defs[g->def];
        for (uint32_t k = 0; k < d->nvars; k++) {
            if (tok_eq(ck, d->vars[k], tok)) {
                return g->bindings[k];
            }
        }
    }
    check_error(
        ck, 5, "UnknownType", "\"%.*s\" is not a type", tok_len(ck, tok), tok_text(ck, tok));
    return TY_ERR;
}

static uint32_t resolve_name(struct checker* ck, uint32_t tok) {
    uint32_t d = names_lookup(ck, tok);
    if (d != 0 && ck->defs[d].kind == D_TYPE) {
        if (ck->defs[d].state == DS_NEW) {
            check_def(ck, d);
        }
        return type_of_def(ck, d);
    }
    if (d == 0 && tok_len(ck, tok) == 1) {
        return type_variable(ck, tok);
    }
    check_error(
        ck, 5, "UnknownType", "\"%.*s\" is not a type", tok_len(ck, tok), tok_text(ck, tok));
    return TY_ERR;
}

/* The type one word names: a scalar, a definition or a variable. */
uint32_t resolve_type_name(struct checker* ck, uint32_t tok) {
    if (ck->u->toks[tok].kind == T_UPPER) {
        return resolve_name(ck, tok);
    }
    uint32_t s = scalar_of_word(ck, tok);
    if (s == 0) {
        check_error(
            ck, 5, "UnknownType", "\"%.*s\" is not a type", tok_len(ck, tok), tok_text(ck, tok));
        return TY_ERR;
    }
    return s;
}

/* The type a type node names. Bounded by the parser's nesting limit. */
uint32_t resolve_type(struct checker* ck, uint32_t n) {
    const struct node* t = &ck->u->nodes[n];
    switch (t->kind) {
        case N_TPRIM: {
            uint32_t s = scalar_of_word(ck, t->tok);
            if (s == 0) {
                check_error(
                    ck,
                    5,
                    "UnknownType",
                    "\"%.*s\" is not a type",
                    tok_len(ck, t->tok),
                    tok_text(ck, t->tok));
                return TY_ERR;
            }
            return s;
        }
        case N_TNAME: return resolve_name(ck, t->tok);
        case N_TCON:  {
            uint8_t k = con_of_word(ck, t->tok);
            if (k == TY_CAP) {
                return cap_of_name(ck, t->a);
            }
            uint32_t elem = resolve_type(ck, t->a);
            if (elem == TY_ERR) {
                return TY_ERR;
            }
            if (k == TY_PACKED && ck->types[elem].kind != TY_ENUM) {
                char buf[TYPE_STR_MAX];
                check_error(ck, 8, "Type", "packed needs an enum, got %s", type_str(ck, elem, buf));
                return TY_ERR;
            }
            return type_new(ck, k, elem, 0);
        }
        case N_TFIX: {
            uint32_t count = const_count(ck, t->a, UINT32_MAX); /* a literal or a constant */
            if (count == 0) {
                return TY_ERR;
            }
            uint32_t elem = resolve_type(ck, t->b);
            return type_new(ck, con_of_word(ck, t->tok), elem, count);
        }
        case N_TFN: {
            uint32_t items[FN_PARAMS_MAX];
            uint32_t count = 0;
            for (uint32_t p = t->a; p != 0; p = ck->u->nodes[p].next) {
                if (count == FN_PARAMS_MAX) {
                    check_error(ck, 4, "Limit", "more than %u parameters", FN_PARAMS_MAX);
                    return TY_ERR;
                }
                items[count++] = resolve_type(ck, p);
            }
            uint32_t params = type_list(ck, items, count);
            count = 0;
            for (uint32_t r = t->b; r != 0; r = ck->u->nodes[r].next) {
                if (count == FN_PARAMS_MAX) {
                    check_error(ck, 4, "Limit", "more than %u results", FN_PARAMS_MAX);
                    return TY_ERR;
                }
                items[count++] = resolve_type(ck, r);
            }
            uint32_t results = type_list(ck, items, count);
            if (params == TY_ERR || results == TY_ERR) {
                return TY_ERR;
            }
            return type_new(ck, TY_FN, params, results);
        }
        default: check_error(ck, 5, "UnknownType", "not a type"); return TY_ERR;
    }
}

/* ---- fits and unify --------------------------------------------------- */

/* Whether a value of type from may stand where to is expected, with the
 * implicit conversions of lang.md 2: a place at a ref parameter, a sized
 * value as a view of the whole, a T as opt T, a ref T stored into a link T,
 * any capability as cap Any, a wchan or rchan as cap Channel, a variant into packed.
 * Decision: never a reference as its value, whatever its size: that is
 * copy, so a bare ref int in arithmetic is an error. */
int type_fits(struct checker* ck, uint32_t from, uint32_t to, int is_place) {
    if (from == to || from == TY_ERR || from == TY_NEVER || to == TY_ERR || to == TY_NONE) {
        return 1;
    }
    const struct type* f = &ck->types[from];
    const struct type* t = &ck->types[to];
    switch (t->kind) {
        case TY_OPT:
            if (f->kind == TY_OPT) {
                return type_fits(ck, f->a, t->a, 0);
            }
            return type_fits(ck, from, t->a, is_place);
        case TY_LINK: return (f->kind == TY_REF || f->kind == TY_LINK) && f->a == t->a;
        case TY_REF:  return f->kind == TY_REF ? f->a == t->a : is_place && from == t->a;
        case TY_VIEW: {
            uint32_t v = type_through(ck, from);
            return (type_is_sized(ck, v)) && ck->types[v].a == t->a;
        }
        case TY_CAP:
            return t->a == CAP_ANY
                     ? f->kind == TY_CAP || f->kind == TY_WCHAN || f->kind == TY_RCHAN
                     : t->a == CAP_CHANNEL && (f->kind == TY_WCHAN || f->kind == TY_RCHAN);
        case TY_PACKED: return f->kind == TY_ENUM && from == t->a;
        case TY_TUPLE:  {
            if (f->kind != TY_TUPLE) {
                return 0;
            }
            uint32_t a = f->a;
            uint32_t b = t->a;
            /* Bound: both lists are finite. */
            while (a != 0 && b != 0) {
                if (!type_fits(ck, ck->types[a].a, ck->types[b].a, 0)) {
                    return 0;
                }
                a = ck->types[a].b;
                b = ck->types[b].b;
            }
            return a == 0 && b == 0;
        }
        default: return 0;
    }
}

/* fits with variables in pat, which unification binds: bindings[k] is the
 * type of TY_VAR k, 0 until bound. A variable met with a second type sets
 * ck->conflict to k + 1 and fails. */
/* Binds every unbound variable of pat to TY_ERR: what an argument that
 * failed would have bound stays failed, and nothing is reported twice. */
static void bind_failed(struct checker* ck, uint32_t pat, uint32_t* bindings) {
    const struct type* p = &ck->types[pat];
    if (!p->has_var) {
        return;
    }
    if (p->kind == TY_VAR) {
        if (bindings[p->a] == 0) {
            bindings[p->a] = TY_ERR;
        }
        return;
    }
    bind_failed(ck, p->a, bindings);
    if (kind_has_b(p->kind)) {
        bind_failed(ck, p->b, bindings);
    }
}

int type_unify(
    struct checker* ck, uint32_t pat, uint32_t actual, uint32_t* bindings, int is_place) {
    const struct type* p = &ck->types[pat];
    if (!p->has_var) {
        return type_fits(ck, actual, pat, is_place);
    }
    if (actual == TY_ERR) {
        bind_failed(ck, pat, bindings);
        return 1;
    }
    if (actual == TY_NEVER) {
        return 1;
    }
    if (p->kind == TY_VAR) {
        if (bindings[p->a] == 0) {
            bindings[p->a] = actual;
            return 1;
        }
        if (bindings[p->a] == actual) {
            return 1;
        }
        ck->conflict = p->a + 1;
        return 0;
    }
    const struct type* a = &ck->types[actual];
    switch (p->kind) {
        case TY_OPT:
            if (a->kind == TY_OPT) {
                return type_unify(ck, p->a, a->a, bindings, 0);
            }
            return type_unify(ck, p->a, actual, bindings, is_place);
        case TY_LINK:
            return (a->kind == TY_REF || a->kind == TY_LINK)
                && type_unify(ck, p->a, a->a, bindings, 0);
        case TY_REF:
            if (a->kind == TY_REF) {
                return type_unify(ck, p->a, a->a, bindings, 0);
            }
            return is_place && type_unify(ck, p->a, actual, bindings, 0);
        case TY_VIEW: {
            uint32_t v = type_through(ck, actual);
            return type_is_sized(ck, v) && type_unify(ck, p->a, ck->types[v].a, bindings, 0);
        }
        case TY_PACKED: return a->kind == TY_ENUM && type_unify(ck, p->a, actual, bindings, 0);
        case TY_FIX:
        case TY_BOUND:
            return a->kind == p->kind && a->b == p->b && type_unify(ck, p->a, a->a, bindings, 0);
        case TY_FN:
        case TY_LIST:
            return a->kind == p->kind && type_unify(ck, p->a, a->a, bindings, 0)
                && type_unify(ck, p->b, a->b, bindings, 0);
        case TY_TUPLE:
        case TY_ARR:
        case TY_VEC:
        case TY_WCHAN:
        case TY_RCHAN:
        case TY_TASK:  return a->kind == p->kind && type_unify(ck, p->a, a->a, bindings, 0);
        default:       return 0;
    }
}

/* t with every bound variable replaced. An unbound one stays. */
uint32_t type_subst(struct checker* ck, uint32_t t, const uint32_t* bindings) {
    const struct type* ty = &ck->types[t];
    if (!ty->has_var) {
        return t;
    }
    if (ty->kind == TY_VAR) {
        return bindings[ty->a] != 0 ? bindings[ty->a] : t;
    }
    uint32_t a = type_subst(ck, ty->a, bindings);
    uint32_t b = kind_has_b(ty->kind) ? type_subst(ck, ty->b, bindings) : ty->b;
    return type_new(ck, ty->kind, a, b);
}

/* ---- the unification of branches -------------------------------------- */

/* The type of two branches: what both fit. */
uint32_t join_types(struct checker* ck, uint32_t a, uint32_t b) {
    if (a == TY_NEVER || a == TY_NONE) {
        return b;
    }
    if (b == TY_NEVER || b == TY_NONE) {
        return a;
    }
    if (type_fits(ck, b, a, 0)) {
        return a;
    }
    if (type_fits(ck, a, b, 0)) {
        return b;
    }
    char x[TYPE_STR_MAX];
    char y[TYPE_STR_MAX];
    check_error(ck, 8, "Type", "expected %s, got %s", type_str(ck, a, x), type_str(ck, b, y));
    return TY_ERR;
}

/* ---- rendering -------------------------------------------------------- */

struct tw {
    char*    buf;
    uint32_t len;
};

static void tw_put(struct tw* w, const char* s, uint32_t n) {
    if (w->len + n + 4 > TYPE_STR_MAX) {
        if (w->len + 4 <= TYPE_STR_MAX) {
            memcpy(w->buf + w->len, "...", 3);
            w->len += 3;
        }
        return;
    }
    memcpy(w->buf + w->len, s, n);
    w->len += n;
}

static void tw_puts(struct tw* w, const char* s) {
    tw_put(w, s, (uint32_t)strlen(s));
}

static void tw_num(struct tw* w, uint32_t v) {
    char     tmp[12];
    uint32_t i = sizeof tmp;
    do {
        tmp[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    tw_put(w, tmp + i, (uint32_t)(sizeof tmp - i));
}

static void tw_type(struct checker* ck, struct tw* w, uint32_t t, uint32_t depth);

static void tw_list(struct checker* ck, struct tw* w, uint32_t l, uint32_t depth) {
    for (; l != 0; l = ck->types[l].b) {
        tw_type(ck, w, ck->types[l].a, depth);
        if (ck->types[l].b != 0) {
            tw_puts(w, ", ");
        }
    }
}

static void tw_type(struct checker* ck, struct tw* w, uint32_t t, uint32_t depth) {
    static const char* const con_names[TY_KIND_COUNT] = {
        [TY_ARR] = "arr ",     [TY_VEC] = "vec ",   [TY_VIEW] = "view ",     [TY_REF] = "ref ",
        [TY_LINK] = "link ",   [TY_OPT] = "opt ",   [TY_PACKED] = "packed ", [TY_WCHAN] = "wchan ",
        [TY_RCHAN] = "rchan ", [TY_TASK] = "task ", [TY_FIX] = "fix ",       [TY_BOUND] = "bound ",
    };
    static const char* const cap_names[] = {
        "cap Memory", "cap Channel", "cap Any", "cap Display", "cap Input"
    };
    const struct type* ty = &ck->types[t];
    if (depth > PARSE_DEPTH_MAX) {
        tw_puts(w, "...");
        return;
    }
    switch (ty->kind) {
        case TY_REC:
        case TY_ENUM: {
            uint32_t tok = ck->defs[ty->a].tok;
            tw_put(w, tok_text(ck, tok), (uint32_t)tok_len(ck, tok));
            break;
        }
        case TY_FIX:
        case TY_BOUND:
            tw_puts(w, con_names[ty->kind]);
            tw_num(w, ty->b);
            tw_puts(w, " ");
            tw_type(ck, w, ty->a, depth + 1);
            break;
        case TY_ARR:
        case TY_VEC:
        case TY_VIEW:
        case TY_REF:
        case TY_LINK:
        case TY_OPT:
        case TY_PACKED:
        case TY_WCHAN:
        case TY_RCHAN:
        case TY_TASK:
            tw_puts(w, con_names[ty->kind]);
            tw_type(ck, w, ty->a, depth + 1);
            break;
        case TY_CAP: tw_puts(w, cap_names[ty->a]); break;
        case TY_FN:
            tw_puts(w, "(fn");
            if (ty->a != 0) {
                tw_puts(w, " ");
                tw_list(ck, w, ty->a, depth + 1);
            }
            if (ty->b != 0) {
                tw_puts(w, " -> ");
                tw_list(ck, w, ty->b, depth + 1);
            }
            tw_puts(w, ")");
            break;
        case TY_TUPLE: tw_list(ck, w, ty->a, depth + 1); break;
        case TY_LIST:  tw_list(ck, w, t, depth + 1); break;
        case TY_RANGE: tw_puts(w, "a range"); break;
        case TY_VAR:
            if (ck->var_def != 0 && ty->a < ck->defs[ck->var_def].nvars) {
                uint32_t tok = ck->defs[ck->var_def].vars[ty->a];
                tw_put(w, tok_text(ck, tok), (uint32_t)tok_len(ck, tok));
            } else {
                tw_puts(w, ty->a == 0 ? "T" : "U");
            }
            break;
        default: tw_puts(w, ty->kind <= TY_CELL ? scalar_names[ty->kind] : "?"); break;
    }
}

/* Renders t into buf, TYPE_STR_MAX bytes, and returns buf. */
const char* type_str(struct checker* ck, uint32_t t, char* buf) {
    struct tw w;
    w.buf = buf;
    w.len = 0;
    tw_type(ck, &w, t, 0);
    buf[w.len] = 0;
    return buf;
}
