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
    ck->structural = 0;
    ck->object_types = 0;
}

/* Whether the fields of a type of this kind are types (a, or a and b). */
static int kind_has_elem(uint8_t kind) {
    switch (kind) {
        case TY_FIX:
        case TY_ARR:
        case TY_BOUND:
        case TY_VEC:
        case TY_VIEW:
        case TY_SLICE:
        case TY_REF:
        case TY_LINK:
        case TY_OPT:
        case TY_PACKED:
        case TY_WCHAN:
        case TY_RCHAN:
        case TY_TASK:
        case TY_FN:
        case TY_TUPLE:
        case TY_LIST:
        case TY_OPEN:
        case TY_OBJ:
        case TY_PROGRAM:
        case TY_PROG:    return 1;
        default:         return 0;
    }
}

static int kind_has_b(uint8_t kind) {
    return kind == TY_FN || kind == TY_LIST;
}

/* The type of this kind, a and b under the name, 0 for none, made when new. */
static uint32_t intern(struct checker* ck, uint8_t kind, uint32_t a, uint32_t b, uint32_t name) {
    uint32_t h =
        (kind * 2654435761u ^ a * 40503u ^ b * 2246822519u ^ name * 3266489917u) & (TYPES_MAX - 1);
    for (uint32_t t = ck->type_buckets[h]; t != 0; t = ck->types[t].chain) {
        const struct type* ty = &ck->types[t];
        if (ty->kind == kind && ty->a == a && ty->b == b && ty->name == name) {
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
    ty->name = name;
    ty->plain = 0;
    /* A rec or an enum with a list in b is a generic type's name before
     * arguments with a variable among them, "Pair T int": a pattern, which
     * unify and type_subst read; with none it is an instance, a definition
     * of its own (type_apply). */
    ty->has_var =
        kind == TY_VAR
        || (kind_has_elem(kind)
            && (ck->types[a].has_var || (kind_has_b(kind) && ck->types[b].has_var)))
        || ((kind == TY_REC || kind == TY_ENUM) && b != 0 && ck->types[b].has_var);
    ty->chain = ck->type_buckets[h];
    ck->type_buckets[h] = t;
    return t;
}

uint32_t type_new(struct checker* ck, uint8_t kind, uint32_t a, uint32_t b) {
    if (kind == TY_OBJ || kind == TY_OPEN)
        ck->object_types = 1;
    if (kind <= TY_CELL) {
        return kind; /* a scalar is its own id */
    }
    if (kind_has_elem(kind) && (a == TY_ERR || (kind_has_b(kind) && b == TY_ERR))) {
        return TY_ERR; /* what failed stays failed */
    }
    /* Declarations and expression type operands both construct packed types. */
    if (kind == TY_PACKED) {
        if (ck->types[a].kind != TY_ENUM) {
            char buf[TYPE_STR_MAX];
            check_error(ck, 8, "Type", "packed needs an enum, got %s", type_str(ck, a, buf));
            return TY_ERR;
        }
        /* A fieldless explicitly tagged enum is its tag even when packed. */
        if (type_is_tag_only(ck, a))
            return a;
    }
    return intern(ck, kind, a, b, 0);
}

int type_def_named(const struct checker* ck, uint32_t d) {
    if (ck->defs[d].kind != D_TYPE) {
        return 0;
    }
    uint8_t body = ck->u->nodes[ck->u->nodes[ck->defs[d].node].a].kind;
    return body != N_REC && body != N_ENUM;
}

/* The list of items[0..count), built from the end. */
uint32_t type_list(struct checker* ck, const uint32_t* items, uint32_t count) {
    uint32_t l = 0;
    for (uint32_t i = count; i > 0; i--) {
        l = type_new(ck, TY_LIST, items[i - 1], l);
    }
    return l;
}

/* A rec's or an enum's type is its definition. A named type's is its
 * structure, resolved by check_def, under its name, and after a clean
 * check the structure alone (check_structural). TY_ERR while it fails or
 * is being resolved, which resolve_type_app says. */
uint32_t type_of_def(struct checker* ck, uint32_t d) {
    const struct node* n = &ck->u->nodes[ck->defs[d].node];
    if (!type_def_named(ck, d)) {
        uint8_t k = ck->u->nodes[n->a].kind == N_REC ? TY_REC : TY_ENUM;
        return type_new(ck, k, d, 0);
    }
    uint32_t s = ck->defs[d].type;
    if (s == 0 || s == TY_ERR) {
        said_elsewhere(ck);
        return TY_ERR;
    }
    if (ck->structural) {
        return type_plain(ck, s);
    }
    const struct type* x = &ck->types[s];
    return intern(ck, x->kind, x->a, x->b, d);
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

static uint32_t scalar_of_word(const struct checker* ck, uint32_t tok);

/* The tag type of an explicitly tagged enum, packed or not: byte, u16, u32
 * or u64, as the parser admits. 0 for an ordinary enum and any other type. */
uint32_t type_enum_tag(const struct checker* ck, uint32_t t) {
    const struct type* x = &ck->types[t];
    if (x->kind == TY_PACKED) {
        x = &ck->types[x->a];
    }
    if (x->kind != TY_ENUM) {
        return 0;
    }
    uint32_t tag = ck->u->nodes[ck->u->nodes[ck->defs[x->a].node].a].b;
    return tag != 0 ? scalar_of_word(ck, ck->u->nodes[tag].tok) : 0;
}

/* Fieldless explicit enums support tag equality and have no payload to pack. */
int type_is_tag_only(const struct checker* ck, uint32_t t) {
    if (ck->types[t].kind != TY_ENUM || type_enum_tag(ck, t) == 0) {
        return 0;
    }
    const struct node* nodes = ck->u->nodes;
    const struct node* body = &nodes[nodes[ck->defs[ck->types[t].a].node].a];
    for (uint32_t v = body->a; v != 0; v = nodes[v].next) {
        if (nodes[v].a != 0) {
            return 0;
        }
    }
    return 1;
}

uint32_t enum_zero_variant(const struct unit* u, const struct node* body) {
    for (uint32_t v = body->a; v != 0; v = u->nodes[v].next) {
        if (variant_tag(u, v) == 0) {
            return v;
        }
    }
    return 0;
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
        case TY_VIEW:
        case TY_SLICE: return 1;
        default:       return 0;
    }
}

/* A reference type: ref T, view T, slice T, opt ref T (lang.md 2, "Binding
 * and references"; 3, "Slices"). Binding one aliases; assigning one
 * retargets. A slice is one as a local or a parameter, a borrow; as a
 * field it holds its elements (lang/stacks.c). */
int type_is_reference(const struct checker* ck, uint32_t t) {
    const struct type* ty = &ck->types[t];
    if (ty->kind == TY_OPT) {
        ty = &ck->types[ty->a];
    }
    return ty->kind == TY_REF || ty->kind == TY_VIEW || ty->kind == TY_SLICE;
}

/* Extra option tags change representation, but passing the value
 * still borrows its referent and preserves the original owner. */
int type_borrows(const struct checker* ck, uint32_t t) {
    while (ck->types[t].kind == TY_OPT)
        t = ck->types[t].a;
    return type_is_reference(ck, t);
}

int type_is_bool_or_opt(const struct checker* ck, uint32_t t) {
    return ck->types[t].kind == TY_BOOL || ck->types[t].kind == TY_OPT;
}

/* A handle (lang.md 4, "Handles are single-owner"): what a holder has is a
 * right, counted by the runtime or by Bedrock, so a value of this type moves
 * rather than copies and drops at its binding's scope exit. */
int type_is_handle(const struct checker* ck, uint32_t t) {
    switch (ck->types[t].kind) {
        case TY_WCHAN:
        case TY_RCHAN:
        case TY_TASK:
        case TY_CAP:
        case TY_PROGRAM:
        case TY_OPEN:
        case TY_CELL:    return 1;
        default:         return 0;
    }
}

/* Whether t holds a handle at any depth: through fields, variants,
 * elements, an opt or a packed. Bounded by the depth types nest through
 * definitions; a type that holds itself was reported by the stacks pass. */
static int holds(struct checker* ck, uint32_t t, uint32_t depth, uint8_t kind) {
    const struct type* ty = &ck->types[t];
    if (depth > PARSE_DEPTH_MAX || (kind ? ty->kind == kind : type_is_handle(ck, t))) {
        return depth <= PARSE_DEPTH_MAX;
    }
    switch (ty->kind) {
        case TY_FIX:
        case TY_ARR:
        case TY_BOUND:
        case TY_VEC:
        case TY_OPT:
        case TY_PACKED: return holds(ck, ty->a, depth + 1, kind);
        case TY_TUPLE:
            for (uint32_t l = ty->a; l != 0; l = ck->types[l].b) {
                if (holds(ck, ck->types[l].a, depth + 1, kind)) {
                    return 1;
                }
            }
            return 0;
        case TY_REC:
        case TY_ENUM: {
            if (ty->b != 0) {
                return 0; /* a pattern, as a variable: an instance holds what it holds */
            }
            const struct node* body = &ck->u->nodes[ck->u->nodes[ck->defs[ty->a].node].a];
            for (uint32_t v = body->a; v != 0; v = ck->u->nodes[v].next) {
                uint32_t fields = body->kind == N_REC ? v : ck->u->nodes[v].a;
                for (uint32_t p = fields; p != 0; p = ck->u->nodes[p].next) {
                    if (holds(ck, field_type(ck, p), depth + 1, kind)) {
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

int type_contains(struct checker* ck, uint32_t t, uint8_t kind) {
    return ck->object_types && t != TY_ERR && holds(ck, t, 0, kind);
}

int type_has_handle(struct checker* ck, uint32_t t) {
    return t != TY_ERR && holds(ck, t, 0, 0);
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
        { "arr", TY_ARR },     { "buffer", TY_VEC },    { "view", TY_VIEW },
        { "ref", TY_REF },     { "slice", TY_SLICE },   { "link", TY_LINK },
        { "opt", TY_OPT },     { "packed", TY_PACKED }, { "wchan", TY_WCHAN },
        { "rchan", TY_RCHAN }, { "task", TY_TASK },     { "cap", TY_CAP },
        { "prog", TY_PROG },   { "obj", TY_OBJ },       { "opened", TY_OPEN },
    };
    for (uint32_t i = 0; i < sizeof cons / sizeof cons[0]; i++) {
        if (tok_is(ck, tok, cons[i].word)) {
            return cons[i].kind;
        }
    }
    return TY_NONE;
}

int type_word_at(const struct checker* ck, uint32_t tok) {
    return scalar_of_word(ck, tok) != 0 || con_of_word(ck, tok) != TY_NONE || tok_is(ck, tok, "str")
        || tok_is(ck, tok, "prog0");
}

uint8_t type_counted(uint8_t kind) {
    return kind == TY_ARR ? TY_FIX : TY_BOUND;
}

/* The capability kinds recognized by G,
 * known by their words; lib.Memory is a definition of lib and no kind. */
uint32_t resolve_cap_name(struct checker* ck, uint32_t tok) {
    if (ck->u->toks[tok].qual) {
        check_error(ck, 5, "UnknownType", "cap takes a capability kind, prog T or prog0");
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
    if (tok_is(ck, tok, "Mailbox"))
        return type_new(ck, TY_CAP, CAP_MAILBOX, 0);
    if (tok_is(ck, tok, "Instance"))
        return type_new(ck, TY_CAP, CAP_INSTANCE, 0);
    if (tok_is(ck, tok, "Space"))
        return type_new(ck, TY_CAP, CAP_SPACE, 0);
    if (tok_is(ck, tok, "Clipboard"))
        return type_new(ck, TY_CAP, CAP_CLIPBOARD, 0);
    if (tok_is(ck, tok, "Input")) {
        return type_new(ck, TY_CAP, CAP_INPUT, 0);
    }
    check_error(ck, 5, "UnknownType", "cap takes a capability kind, prog T or prog0");
    return TY_ERR;
}

static uint32_t cap_of_name(struct checker* ck, uint32_t n) {
    const struct node* t = &ck->u->nodes[n];
    if (t->kind != N_TNAME) {
        check_error(ck, 5, "UnknownType", "cap takes a capability kind, prog T or prog0");
        return TY_ERR;
    }
    return resolve_cap_name(ck, t->tok);
}

/* A single upper-case letter that no definition names is a type variable
 * of the function whose signature it is in (lang.md 2: "fn filter xs view
 * T, keep (fn T -> bool) -> buffer T"). Decision: one letter, so that a
 * misspelled type name is an error rather than a silent generic. In a body
 * it is the instance's binding. */
static uint32_t type_variable(struct checker* ck, uint32_t tok) {
    if (ck->tdef != 0) {
        /* in a generic type's fields, a parameter of the type */
        const struct def* d = &ck->defs[ck->tdef];
        for (uint32_t k = 0; k < d->nvars; k++) {
            if (tok_eq(ck, d->vars[k], tok)) {
                return type_new(ck, TY_VAR, k, 0);
            }
        }
    } else if (ck->sigfn != 0) {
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
    } else if (ck->inst != 0) {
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

/* A named type that its own body reaches with no rec or enum in between
 * holds itself and has no layout, "type A = buffer A;": said at it, as the
 * stacks pass says it of a rec (E025). */
static void named_cycle(struct checker* ck, uint32_t d) {
    uint32_t saved_def = ck->def;
    uint32_t saved_stmt = ck->stmt;
    uint32_t tok = ck->defs[d].tok;
    ck->def = d;
    ck->stmt = 0;
    check_error(ck, 25, "Schema", "%.*s contains itself", tok_len(ck, tok), tok_text(ck, tok));
    ck->def = saved_def;
    ck->stmt = saved_stmt;
}

uint32_t def_inst_of(const struct checker* ck, uint32_t d) {
    const struct def* def = &ck->defs[d];
    return def->kind == D_TYPE && def->nvars == 0 ? def->inst.of : 0;
}

uint32_t def_in_type(const struct checker* ck, uint32_t t, uint32_t d) {
    const struct type* x = &ck->types[t];
    if ((x->kind != TY_REC && x->kind != TY_ENUM) || x->b != 0) {
        return d;
    }
    uint32_t of = def_inst_of(ck, x->a);
    if (of == 0) {
        return d;
    }
    if (d == of) {
        return x->a;
    }
    /* an enum's variants are the definitions after it, the instance's too */
    return ck->defs[d].kind == D_VARIANT && ck->defs[d].owner == of ? x->a + (d - of) : d;
}

uint32_t type_apply(struct checker* ck, uint32_t d, const uint32_t* args, uint32_t count) {
    uint8_t  kind = ck->u->nodes[ck->u->nodes[ck->defs[d].node].a].kind == N_REC ? TY_REC : TY_ENUM;
    uint32_t list = type_list(ck, args, count);
    if (list == TY_ERR) {
        return TY_ERR;
    }
    if (ck->types[list].has_var) {
        return intern(ck, kind, d, list, 0);
    }
    uint32_t i = type_instance(ck, d, list);
    return i != 0 ? type_new(ck, kind, i, 0) : TY_ERR;
}

uint32_t resolve_type_app(struct checker* ck, uint32_t tok, const uint32_t* args, uint32_t count) {
    uint32_t d = names_lookup(ck, tok);
    int      len = tok_len(ck, tok);
    if (d != 0 && ck->defs[d].kind == D_TYPE && (type_def_named(ck, d) || ck->defs[d].nvars == 0)
        && count != 0)
    {
        check_error(ck, 9, "Arity", "%.*s takes no type arguments", len, tok_text(ck, tok));
        return TY_ERR;
    }
    if (d != 0 && ck->defs[d].kind == D_TYPE && type_def_named(ck, d)) {
        if (ck->defs[d].state == DS_CHECKING) {
            named_cycle(ck, d);
            return TY_ERR;
        }
        check_def(ck, d); /* its structure, which its type is made of */
        return type_of_def(ck, d);
    }
    if (d != 0 && ck->defs[d].kind == D_TYPE) {
        /* Decision: a rec or an enum that a named type's body names is not
         * checked from there, since its type is its definition alone: a
         * rec whose field names the named type back, "type L = opt link
         * N; type N = rec next L;", would find the named type's structure
         * half made. It is checked where the program reaches it. */
        if (ck->defs[d].state == DS_NEW && !(ck->def != 0 && type_def_named(ck, ck->def))) {
            check_def(ck, d);
        }
        if (ck->defs[d].nvars != count) {
            check_error(
                ck,
                9,
                "Arity",
                "%.*s takes %u type argument%s, got %u",
                len,
                tok_text(ck, tok),
                ck->defs[d].nvars,
                ck->defs[d].nvars == 1 ? "" : "s",
                count);
            return TY_ERR;
        }
        return count == 0 ? type_of_def(ck, d) : type_apply(ck, d, args, count);
    }
    if (d == 0 && len == 1 && count == 0) {
        return type_variable(ck, tok);
    }
    if (d == 0 && len == 1) {
        /* a letter is a type variable or a parameter, which takes none */
        check_error(ck, 9, "Arity", "%.*s takes no type arguments", len, tok_text(ck, tok));
        return TY_ERR;
    }
    check_error(ck, 5, "UnknownType", "\"%.*s\" is not a type", len, tok_text(ck, tok));
    return TY_ERR;
}

/* The type one word names: a scalar, a definition or a variable. */
uint32_t resolve_type_name(struct checker* ck, uint32_t tok) {
    if (ck->u->toks[tok].kind == T_UPPER) {
        return resolve_type_app(ck, tok, NULL, 0);
    }
    if (tok_is(ck, tok, "prog0"))
        return type_new(ck, TY_PROG, TY_UNIT, 0);
    if (tok_is(ck, tok, "str")) {
        return type_new(ck, TY_SLICE, TY_BYTE, 0); /* str is slice byte (lang.md 3, "Slices") */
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
            if (tok_is(ck, t->tok, "prog0"))
                return type_new(ck, TY_PROG, TY_UNIT, 0);
            if (tok_is(ck, t->tok, "str")) {
                return type_new(ck, TY_SLICE, TY_BYTE, 0);
            }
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
        case N_TNAME: {
            uint32_t args[FN_VARS_MAX];
            uint32_t count = 0;
            int      failed = 0;
            for (uint32_t a = t->b; a != 0; a = ck->u->nodes[a].next) {
                if (count == FN_VARS_MAX) {
                    check_error(ck, 4, "Limit", "more than %u type arguments", FN_VARS_MAX);
                    return TY_ERR;
                }
                args[count++] = resolve_type(ck, a);
                failed |= args[count - 1] == TY_ERR;
            }
            if (failed) {
                return TY_ERR; /* an argument that failed: said */
            }
            return resolve_type_app(ck, t->tok, args, count);
        }
        case N_TCON: {
            uint8_t k = con_of_word(ck, t->tok);
            if (k == TY_CAP) {
                const struct node* arg = &ck->u->nodes[t->a];
                if (arg->kind == N_TCON && tok_is(ck, arg->tok, "prog"))
                    return type_new(ck, TY_PROGRAM, resolve_type(ck, arg->a), 0);
                if (arg->kind == N_TPRIM && tok_is(ck, arg->tok, "prog0"))
                    return type_new(ck, TY_PROGRAM, TY_UNIT, 0);
                return cap_of_name(ck, t->a);
            }
            return type_new(ck, k, resolve_type(ck, t->a), 0);
        }
        case N_TFIX: {
            uint32_t count = const_count(ck, t->a, UINT32_MAX); /* a literal or a constant */
            if (count == 0) {
                return TY_ERR;
            }
            uint32_t elem = resolve_type(ck, t->b);
            return type_new(ck, type_counted(con_of_word(ck, t->tok)), elem, count);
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
        case N_TFILL: return type_instance_field(ck, t->b, t->a);
        default:      check_error(ck, 5, "UnknownType", "not a type"); return TY_ERR;
    }
}

/* ---- fits and unify --------------------------------------------------- */

/* A named type's structure as its definition says it, the names inside it
 * kept; t itself for any other type. */
static uint32_t unnamed(const struct checker* ck, uint32_t t) {
    uint32_t d = ck->types[t].name;
    return d != 0 ? ck->defs[d].type : t;
}

/* Whether a value of from fits where to is wanted across a name at the top:
 * one of the two a named type and the other its structure. A named number
 * is a quantity (lang.md 2, "Units"), and fits one way only: it is read as
 * the number it is, a Count where an int is wanted, and a number becomes
 * one by a unit alone, so that an int which counts something else is no
 * Count by passing it. wanted: to is what a place wants of the value. The
 * branches of an if or a match want nothing of each other, and there a
 * quantity and its number fit neither way: read as an int, the branch of
 * "t * (if c then u else n)" would let two quantities be multiplied. */
static int across(const struct checker* ck, uint32_t from, uint32_t to, int wanted) {
    if ((ck->types[from].name != 0) == (ck->types[to].name != 0)
        || unnamed(ck, from) != unnamed(ck, to))
    {
        return 0;
    }
    return (wanted && ck->types[from].name != 0) || !type_is_numeric(unnamed(ck, from));
}

/* Whether a value of from is one of to in the same C type: the same type,
 * across a name, or two opts whose elements are so in turn, so an opt Msg
 * is an opt arr byte under another opt too. Two named types are not. */
static int same_bytes(const struct checker* ck, uint32_t from, uint32_t to, int wanted) {
    const struct type* f = &ck->types[from];
    const struct type* t = &ck->types[to];
    if (from == to || across(ck, from, to, wanted)) {
        return 1;
    }
    if (f->kind != TY_OPT || t->kind != TY_OPT || (f->name != 0 && t->name != 0)) {
        return 0;
    }
    return same_bytes(ck, f->a, t->a, wanted); /* bound: a type's depth */
}

/* Whether an opt of from fits where an opt of to is wanted, from and to the
 * elements: only where the element keeps its bytes (same_bytes) or is a
 * capability as cap Any, since an opt goes over as its tag and payload
 * unchanged (lang/cexpr.c coerce, which copies a capability's handle into
 * the other struct); or a reference as its link, which only a field's
 * store makes, None as the offset 0 (lang/cstack.c). Decision (Rasmus
 * 2026-12-07): any other conversion of the element, an arr as a view, an
 * int as an opt int, a variant as its packed enum, a channel end as a cap,
 * is refused rather than made under the tag; the program unwraps the opt
 * instead. Two named types fit neither way, as in fits. */
static int opt_keeps(const struct checker* ck, uint32_t from, uint32_t to, int wanted) {
    if (from == TY_ERR || from == TY_NEVER || to == TY_ERR || same_bytes(ck, from, to, wanted)) {
        return 1;
    }
    const struct type* f = &ck->types[from];
    const struct type* t = &ck->types[to];
    if (f->name != 0 && t->name != 0) {
        return 0;
    }
    return (f->kind == TY_CAP && t->kind == TY_CAP && t->a == CAP_ANY)
        || (f->kind == TY_REF && t->kind == TY_LINK && f->a == t->a);
}

/* Whether a value of type from may stand where to is expected, with the
 * implicit conversions of lang.md 2: a place at a ref parameter, a sized
 * value as a view of the whole, a T as opt T, a ref T stored into a link T,
 * any capability as cap Any, a wchan or rchan as cap Channel, a variant into packed.
 * Decision: never a reference as its value, whatever its size: that is
 * copy, so a bare ref int in arithmetic is an error. wanted is across's. */
static int fits(struct checker* ck, uint32_t from, uint32_t to, int is_place, int wanted) {
    if (from == to || from == TY_ERR || from == TY_NEVER || to == TY_ERR || to == TY_NONE) {
        return 1;
    }
    const struct type* f = &ck->types[from];
    const struct type* t = &ck->types[to];
    /* A named type is not its structure (lang.md 2, "Definitions"): a value
     * fits across the name at the top, the structure where the named type
     * is wanted and back, and only there, so a wchan Msg is no wchan arr
     * byte; two named types never fit each other. Go's rule for a defined
     * type. Decision: past that, the implicit conversions into a named
     * type are its structure's, so an int fits a named opt int; and an opt
     * fits an opt across its element's name, so an opt Msg fits an opt arr
     * byte (opt_keeps). */
    if (f->name != 0 && t->name != 0) {
        return 0;
    }
    if (across(ck, from, to, wanted)) {
        return 1;
    }
    switch (t->kind) {
        case TY_OPT:
            if (f->kind == TY_OPT) {
                return opt_keeps(ck, f->a, t->a, wanted);
            }
            return fits(ck, from, t->a, is_place, wanted);
        case TY_LINK: return (f->kind == TY_REF || f->kind == TY_LINK) && f->a == t->a;
        case TY_REF:  return f->kind == TY_REF ? f->a == t->a : is_place && from == t->a;
        case TY_VIEW: {
            /* a slice is read-only: never a view, which is written through */
            uint32_t v = type_through(ck, from);
            return type_is_sized(ck, v) && ck->types[v].kind != TY_SLICE && ck->types[v].a == t->a;
        }
        case TY_SLICE: {
            /* an arr, a buffer, a view or a slice borrowed where a slice is
             * expected (lang.md 3, "Slices") */
            uint32_t v = type_through(ck, from);
            return type_is_sized(ck, v) && ck->types[v].a == t->a;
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
                if (!fits(ck, ck->types[a].a, ck->types[b].a, 0, wanted)) {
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

int type_fits(struct checker* ck, uint32_t from, uint32_t to, int is_place) {
    return fits(ck, from, to, is_place, 1);
}

/* fits with variables in pat, which unification binds: bindings[k] is the
 * type of TY_VAR k, 0 until bound. A variable met with a second type sets
 * ck->conflict to k + 1 and ck->conflict_with to that type, and fails. */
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
    if (p->kind == TY_REC || p->kind == TY_ENUM) {
        bind_failed(ck, p->b, bindings); /* a generic type's arguments */
        return;
    }
    bind_failed(ck, p->a, bindings);
    if (kind_has_b(p->kind)) {
        bind_failed(ck, p->b, bindings);
    }
}

/* Variable k met with actual: bound to it when unbound, else the type it
 * is bound to must be actual. Decision: a value fits a variable bound to
 * its named type or to its structure across the name, the binding kept:
 * "send out (encode x)" with out a wchan Msg sends bytes as a Msg. Bound
 * by a value first, the variable is that value's type, and a later part of
 * a type must be it: "fn put v T, ch wchan T" is refused an arr byte and a
 * wchan Msg, which ch first would take. */
static int unify_var(struct checker* ck, uint32_t k, uint32_t actual, uint32_t* bindings, int top) {
    if (bindings[k] == 0) {
        bindings[k] = actual;
        return 1;
    }
    if (bindings[k] == TY_ERR) {
        return 1; /* what a failed value would have bound: said there, and no type to meet */
    }
    if (bindings[k] == actual || (top && across(ck, actual, bindings[k], 1))) {
        return 1;
    }
    ck->conflict = k + 1;
    ck->conflict_with = actual;
    return 0;
}

/* unify for a part of a type: an element, a channel's message type, a
 * reference's target, a fn type's parameters and results, a generic type's
 * arguments. Nothing fits there but the type itself. No conversion of a
 * value reaches inside, an int as an opt int or an arr as a view: a wchan
 * int and a wchan opt int hold different bytes, and the instance of the one
 * is another rec than the instance of the other. A named type is only
 * itself there: a wchan Msg is no wchan arr byte, and no wchan T of a
 * structure. A variable is bound to the type met, and a variable already
 * bound must be it. */
static int unify_exact(struct checker* ck, uint32_t pat, uint32_t actual, uint32_t* bindings) {
    const struct type* p = &ck->types[pat];
    const struct type* a = &ck->types[actual];
    if (actual == TY_ERR) {
        bind_failed(ck, pat, bindings);
        return 1; /* what failed was said */
    }
    if (!p->has_var) {
        return pat == actual;
    }
    if (p->kind == TY_VAR) {
        return unify_var(ck, p->a, actual, bindings, 0);
    }
    if (a->kind != p->kind || a->name != 0) {
        return 0;
    }
    switch (p->kind) {
        case TY_PROGRAM:
        case TY_PROG:
            /* A parameterless entry has no argument type to infer. */
            return a->a != TY_UNIT && unify_exact(ck, p->a, a->a, bindings);
        case TY_REC:
        case TY_ENUM:
            /* a pattern in a pattern: the instance of the same generic type */
            return a->b == 0 && def_inst_of(ck, a->a) == p->a
                && unify_exact(ck, p->b, ck->defs[a->a].inst.args, bindings);
        case TY_FIX:
        case TY_BOUND: return a->b == p->b && unify_exact(ck, p->a, a->a, bindings);
        case TY_FN:
        case TY_LIST:
            return unify_exact(ck, p->a, a->a, bindings) && unify_exact(ck, p->b, a->b, bindings);
        default: return kind_has_elem(p->kind) && unify_exact(ck, p->a, a->a, bindings);
    }
}

/* unify for a value's whole type, which fits as type_fits has it: across
 * a name, a place at a ref, a sized value at a view or a slice, a ref at a
 * link, a variant at its packed enum, a T at an opt T. An opt's element is
 * unified here and then keeps its bytes as fits has it (opt_keeps), and a
 * tuple's elements are values still; every other part of the type is the
 * type itself (unify_exact). */
static int unify(
    struct checker* ck, uint32_t pat, uint32_t actual, uint32_t* bindings, int is_place) {
    const struct type* p = &ck->types[pat];
    const struct type* a = &ck->types[actual];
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
        return unify_var(ck, p->a, actual, bindings, 1);
    }
    switch (p->kind) {
        case TY_OPT:
            if (a->kind == TY_OPT) {
                return unify(ck, p->a, a->a, bindings, 0)
                    && opt_keeps(ck, a->a, type_subst(ck, p->a, bindings), 1);
            }
            return unify(ck, p->a, actual, bindings, is_place);
        case TY_LINK:
            return (a->kind == TY_REF || a->kind == TY_LINK)
                && unify_exact(ck, p->a, a->a, bindings);
        case TY_REF:
            if (a->kind == TY_REF) {
                return unify_exact(ck, p->a, a->a, bindings);
            }
            return is_place && unify_exact(ck, p->a, actual, bindings);
        case TY_VIEW: {
            uint32_t v = type_through(ck, actual);
            return type_is_sized(ck, v) && ck->types[v].kind != TY_SLICE
                && unify_exact(ck, p->a, ck->types[v].a, bindings);
        }
        case TY_SLICE: {
            uint32_t v = type_through(ck, actual);
            return type_is_sized(ck, v) && unify_exact(ck, p->a, ck->types[v].a, bindings);
        }
        case TY_PACKED:
            /* Both packed values and unpacked variants supply the
             * enum instance. Placement checks where packing is allowed. */
            return a->kind == TY_PACKED
                     ? unify_exact(ck, p->a, a->a, bindings)
                     : a->kind == TY_ENUM && unify_exact(ck, p->a, actual, bindings);
        case TY_FIX:
        case TY_BOUND:
            return a->kind == p->kind && a->b == p->b && unify_exact(ck, p->a, a->a, bindings);
        case TY_FN:
            return a->kind == p->kind && unify_exact(ck, p->a, a->a, bindings)
                && unify_exact(ck, p->b, a->b, bindings);
        case TY_TUPLE: {
            if (a->kind != TY_TUPLE) {
                return 0;
            }
            /* Element with element, each a value wherever it stands, as fits
             * has a tuple: after the last variable too. */
            uint32_t pl = p->a;
            uint32_t al = a->a;
            /* Bound: both lists are finite. */
            while (pl != 0 && al != 0) {
                if (!unify(ck, ck->types[pl].a, ck->types[al].a, bindings, 0)) {
                    return 0;
                }
                pl = ck->types[pl].b;
                al = ck->types[al].b;
            }
            return pl == 0 && al == 0;
        }
        case TY_ARR:
        case TY_VEC:
        case TY_WCHAN:
        case TY_RCHAN:
        case TY_TASK:
        case TY_OPEN:
        case TY_OBJ:     return a->kind == p->kind && unify_exact(ck, p->a, a->a, bindings);
        case TY_PROGRAM:
        case TY_PROG:
            return a->kind == p->kind && a->a != TY_UNIT && unify_exact(ck, p->a, a->a, bindings);
        case TY_REC:
        case TY_ENUM: {
            /* A generic type's name before arguments with a variable among
             * them: an instance of that type, argument for argument, each
             * itself, as an element is: a Box Px is no Box int. */
            uint32_t of = a->kind == p->kind && a->b == 0 ? def_inst_of(ck, a->a) : 0;
            return of == p->a && unify_exact(ck, p->b, ck->defs[a->a].inst.args, bindings);
        }
        default: return 0;
    }
}

int type_unify(
    struct checker* ck, uint32_t pat, uint32_t actual, uint32_t* bindings, int is_place) {
    return unify(ck, pat, actual, bindings, is_place);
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
    if (ty->kind == TY_REC || ty->kind == TY_ENUM) {
        /* a generic type's arguments: with none left a variable, its instance */
        uint32_t args[FN_VARS_MAX];
        uint32_t count = 0;
        uint32_t d = ty->a;
        for (uint32_t l = ty->b; l != 0 && count < FN_VARS_MAX; l = ck->types[l].b) {
            args[count++] = type_subst(ck, ck->types[l].a, bindings);
        }
        return type_apply(ck, d, args, count);
    }
    uint32_t a = type_subst(ck, ty->a, bindings);
    uint32_t b = kind_has_b(ty->kind) ? type_subst(ck, ty->b, bindings) : ty->b;
    return type_new(ck, ty->kind, a, b);
}

uint32_t type_plain(struct checker* ck, uint32_t t) {
    const struct type* ty = &ck->types[t];
    if (ty->plain != 0) {
        return ty->plain;
    }
    uint32_t p = t;
    if (ty->name != 0) {
        p = type_plain(ck, ck->defs[ty->name].type);
    } else if (ty->kind == TY_REC || ty->kind == TY_ENUM) {
        /* An instance of a generic type is the first one made with its
         * arguments' structures, so a Box Px and a Box int are one type to
         * the code as an int and a Px are; a pattern keeps its variables. */
        if (ty->b != 0) {
            p = intern(ck, ty->kind, ty->a, type_plain(ck, ty->b), 0);
        } else if (def_inst_of(ck, ty->a) != 0) {
            p = type_new(ck, ty->kind, ck->defs[ty->a].inst.canon, 0);
        }
    } else if (kind_has_elem(ty->kind)) {
        uint32_t a = type_plain(ck, ty->a);
        uint32_t b = kind_has_b(ty->kind) ? type_plain(ck, ty->b) : ty->b;
        p = type_new(ck, ty->kind, a, b);
    }
    ck->types[t].plain = p;
    return p;
}

uint32_t type_scalar(const struct checker* ck, uint32_t t) {
    const struct type* ty = &ck->types[t];
    return ty->name != 0 && ty->kind <= TY_CELL ? ty->kind : t;
}

uint32_t type_span(const struct checker* ck, uint32_t t) {
    uint32_t d = ck->types[t].name;
    return d != 0 ? ck->defs[d].span : 0;
}

const char* type_word(uint8_t kind) {
    static const char* const words[TY_KIND_COUNT] = {
        [TY_ARR] = "arr",     [TY_VEC] = "buffer", [TY_VIEW] = "view",     [TY_REF] = "ref",
        [TY_LINK] = "link",   [TY_OPT] = "opt",    [TY_PACKED] = "packed", [TY_WCHAN] = "wchan",
        [TY_RCHAN] = "rchan", [TY_TASK] = "task",  [TY_FIX] = "arr",       [TY_BOUND] = "buffer",
        [TY_CAP] = "cap",     [TY_OBJ] = "obj",    [TY_OPEN] = "opened",   [TY_PROG] = "prog",
        [TY_SLICE] = "slice",
    };
    if (kind >= TY_INT && kind <= TY_CELL) {
        return scalar_names[kind];
    }
    return kind < TY_KIND_COUNT ? words[kind] : NULL;
}

int type_lendable(const struct type* t) {
    return t->kind == TY_CAP && (t->a == CAP_MEMORY || t->a == CAP_DISPLAY);
}

const char* cap_word(uint32_t kind) {
    switch (kind) {
        case CAP_MEMORY:    return "Memory";
        case CAP_CHANNEL:   return "Channel";
        case CAP_ANY:       return "Any";
        case CAP_DISPLAY:   return "Display";
        case CAP_INPUT:     return "Input";
        case CAP_CLIPBOARD: return "Clipboard";
        case CAP_SPACE:     return "Space";
        case CAP_MAILBOX:   return "Mailbox";
        case CAP_INSTANCE:  return "Instance";
        default:            return NULL;
    }
}

/* ---- the unification of branches -------------------------------------- */

/* The type of two branches: what both fit. Neither branch is a place that
 * wants the other's type, so a quantity and its number make no join. */
uint32_t join_types(struct checker* ck, uint32_t a, uint32_t b) {
    if (a == TY_NEVER || a == TY_NONE) {
        return b;
    }
    if (b == TY_NEVER || b == TY_NONE) {
        return a;
    }
    if (fits(ck, b, a, 0, 0)) {
        return a;
    }
    if (fits(ck, a, b, 0, 0)) {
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
        [TY_ARR] = "arr ",       [TY_VEC] = "buffer ",       [TY_VIEW] = "view ",
        [TY_REF] = "ref ",       [TY_LINK] = "link ",        [TY_OPT] = "opt ",
        [TY_PACKED] = "packed ", [TY_WCHAN] = "wchan ",      [TY_RCHAN] = "rchan ",
        [TY_TASK] = "task ",     [TY_FIX] = "arr ",          [TY_BOUND] = "buffer ",
        [TY_OBJ] = "obj ",       [TY_OPEN] = "opened ",      [TY_PROG] = "prog ",
        [TY_SLICE] = "slice ",   [TY_PROGRAM] = "cap prog ",
    };
    const struct type* ty = &ck->types[t];
    if (depth > PARSE_DEPTH_MAX) {
        tw_puts(w, "...");
        return;
    }
    if (ty->name != 0) {
        uint32_t tok = ck->defs[ty->name].tok; /* written as a rec's name is */
        tw_put(w, tok_text(ck, tok), (uint32_t)tok_len(ck, tok));
        return;
    }
    switch (ty->kind) {
        case TY_REC:
        case TY_ENUM: {
            uint32_t tok = ck->defs[ty->a].tok;
            uint32_t args = ty->b;
            tw_put(w, tok_text(ck, tok), (uint32_t)tok_len(ck, tok));
            if (args == 0 && def_inst_of(ck, ty->a) != 0) {
                args = ck->defs[ty->a].inst.args;
            }
            /* a generic type's arguments, as a program writes them: one
             * word each, or a type in parentheses */
            for (uint32_t l = args; l != 0; l = ck->types[l].b) {
                const struct type* x = &ck->types[ck->types[l].a];
                int                word = x->name != 0 || x->kind <= TY_CELL || x->kind == TY_VAR
                                       || (x->kind == TY_SLICE && x->a == TY_BYTE)
                                       || ((x->kind == TY_REC || x->kind == TY_ENUM) && x->b == 0
                                           && def_inst_of(ck, x->a) == 0);
                tw_puts(w, word ? " " : " (");
                tw_type(ck, w, ck->types[l].a, depth + 1);
                if (!word) {
                    tw_puts(w, ")");
                }
            }
            break;
        }
        case TY_FIX:
        case TY_BOUND:
            tw_puts(w, con_names[ty->kind]);
            tw_num(w, ty->b);
            tw_puts(w, " ");
            tw_type(ck, w, ty->a, depth + 1);
            break;
        case TY_SLICE:
            if (ty->a == TY_BYTE) {
                tw_puts(w, "str"); /* as a program writes it */
                break;
            }
            tw_puts(w, con_names[ty->kind]);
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
        case TY_OPEN:
        case TY_OBJ:
        case TY_PROGRAM:
        case TY_PROG:
            if ((ty->kind == TY_PROG || ty->kind == TY_PROGRAM) && ty->a == TY_UNIT) {
                tw_puts(w, ty->kind == TY_PROGRAM ? "cap prog0" : "prog0");
                break;
            }
            tw_puts(w, con_names[ty->kind]);
            tw_type(ck, w, ty->a, depth + 1);
            break;
        case TY_CAP:
            tw_puts(w, "cap ");
            tw_puts(w, cap_word(ty->a));
            break;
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
