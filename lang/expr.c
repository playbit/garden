/* lang/expr.c: the expressions of the Garden app language (docs/lang.md
 * section 2, "Expressions and statements" and "Binding and references",
 * section 4 for the coroutine forms). check_expr types one expression
 * against what its context expects, so that a literal takes the type of
 * its place and "0" is a float where a float is expected; it reports what
 * is a place and whether writing to it is allowed, which is what
 * assignment, "ref" and a ref parameter need. Statement position (X_STMT)
 * is where a bool or opt may not be dropped (lang.md 4, "Failure is
 * explicit"). The coroutine forms are typed and not analyzed: suspension is
 * A6. Decisions where lang.md leaves a rule open are marked "Decision:". */
#include <stdio.h>
#include <string.h>
#include "lang/check.h"

static const struct node* at(const struct checker* ck, uint32_t n) {
    return &ck->u->nodes[n];
}

static uint8_t tok_kind(const struct checker* ck, uint32_t tok) {
    return ck->u->toks[tok].kind;
}

static int is_upper(const struct checker* ck, uint32_t tok) {
    return tok_kind(ck, tok) == T_UPPER;
}

void type_error(struct checker* ck, uint32_t expected, uint32_t got) {
    if (expected == TY_ERR || got == TY_ERR) {
        return; /* reported where it failed */
    }
    char x[TYPE_STR_MAX];
    char y[TYPE_STR_MAX];
    check_error(
        ck, 8, "Type", "expected %s, got %s", type_str(ck, expected, x), type_str(ck, got, y));
}

/* Why a place may not be written: the binding at its root. */
void immutable_error(struct checker* ck, const struct place* pl) {
    if (pl->slice) {
        check_error(ck, 14, "Immutable", "an element of a slice, which is read-only");
        return;
    }
    if (pl->bind == 0) {
        check_error(ck, 14, "Immutable", "not writable");
        return;
    }
    const struct bind* b = &ck->scope[pl->bind];
    const char*        what = b->kind == B_PARAM ? "a parameter" : "a let";
    const char*        name = b->word != NULL ? b->word : tok_text(ck, b->tok);
    int                len = b->word != NULL ? (int)strlen(name) : tok_len(ck, b->tok);
    check_error(ck, 14, "Immutable", "%.*s is %s", len, name, what);
}

/* The value parameters whose storage the place n may lie in are written
 * through a view. The caller gives such a parameter a value of its own
 * (lang/roots.c arg_copied), since the caller's must not change. A choice
 * may be either of its places. Bound: a turn moves into n, no deeper than
 * PARSE_DEPTH_MAX. */
static void param_keep(struct checker* ck, uint32_t n) {
    for (;;) {
        const struct node* e = at(ck, n);
        switch (e->kind) {
            case N_NAME: {
                uint32_t b = scope_find(ck, e->tok);
                if (b != 0 && ck->scope[b].kind == B_NARROW) {
                    b = ck->scope[b].node;
                }
                if (b != 0 && (ck->scope[b].kind == B_PARAM || ck->scope[b].kind == B_BLOCK_PARAM))
                {
                    uint32_t tok = ck->scope[b].tok;
                    ck->kept[tok / 8] |= (uint8_t)(1u << (tok % 8));
                }
                return;
            }
            case N_PREFIX:
                if (ck->u->toks[e->tok].kind != T_TRY) {
                    return;
                }
                n = e->a;
                break;
            case N_FIELD:
            case N_INDEX: n = e->a; break;
            case N_IF:
            case N_IFLET:
                param_keep(ck, e->b);
                if (e->c == 0) {
                    return;
                }
                n = e->c;
                break;
            case N_MATCH:
                for (uint32_t arm = e->b; arm != 0; arm = at(ck, arm)->next) {
                    param_keep(ck, at(ck, arm)->b);
                }
                return;
            case N_SELECT:
                for (uint32_t c = e->a; c != 0; c = at(ck, c)->next) {
                    param_keep(ck, at(ck, c)->c);
                }
                return;
            case N_BLOCK:
                n = e->b;
                if (n == 0) {
                    return;
                }
                while (at(ck, n)->next != 0) {
                    n = at(ck, n)->next;
                }
                break;
            default: return;
        }
    }
}

/* A deprecated field is read and never written (lang.md 3, "A type that
 * changed"): an assignment to it or into it, a ref of it, an argument at a
 * ref parameter, a view of it (view_lent, check_index), a push or a trim
 * of it. E037. An in field and the handle one names are written by their
 * record's construction alone (lang.md 2, "Binding and references"), so
 * that the view stays the handle's: the same writes are E014. n is the
 * place's expression. */
void field_write(struct checker* ck, uint32_t n, const struct place* pl) {
    param_keep(ck, n);
    if (pl->dep != 0) {
        uint32_t rec = ck->defs[pl->dep_rec].tok;
        uint32_t f = at(ck, pl->dep)->tok;
        check_error(
            ck,
            37,
            "Deprecated",
            "%.*s.%.*s is read and never written",
            tok_len(ck, rec),
            tok_text(ck, rec),
            tok_len(ck, f),
            tok_text(ck, f));
        return;
    }
    if (pl->made != 0) {
        uint32_t rec = ck->defs[pl->made_rec].tok;
        uint32_t f = at(ck, pl->made)->tok;
        check_error(
            ck,
            14,
            "Immutable",
            "%.*s.%.*s is set where %.*s is made",
            tok_len(ck, rec),
            tok_text(ck, rec),
            tok_len(ck, f),
            tok_text(ck, f),
            tok_len(ck, rec),
            tok_text(ck, rec));
    }
}

/* An array or a buffer where a view is expected, or an opt view as its
 * Some, becomes a view of it, which is written through (lang.md 2,
 * "Types"): of a deprecated field, E037. A view handed on writes no field
 * that holds it, as a reference does not, and a let may lend a view
 * (lang.md 2, "Binding and references"): writable is not asked. check_expr
 * asks this of the type its context expects, which reaches the value
 * through a block or a branch; a context whose type has variables expects
 * none and asks it of the type unification found (check_arg, cons_field). */
void view_lent(struct checker* ck, uint32_t n, uint32_t want, uint32_t t, const struct place* pl) {
    if (t == TY_ERR || t == TY_NEVER) {
        return;
    }
    uint32_t v = want;
    while (ck->types[v].kind == TY_OPT && ck->types[t].kind != TY_OPT) {
        v = ck->types[v].a;
    }
    if (ck->types[v].kind == TY_VIEW && ck->types[type_through(ck, t)].kind != TY_VIEW
        && type_fits(ck, t, want, 0))
    {
        if (pl->slice)
            immutable_error(ck, pl);
        else
            field_write(ck, n, pl);
    }
}

/* Whether field f of a rec's fields is written by its construction alone:
 * an in field, or the handle one names. */
static int made_field(const struct checker* ck, uint32_t fields, uint32_t f) {
    if (at(ck, f)->b != 0) {
        return 1;
    }
    for (uint32_t p = fields; p != 0; p = at(ck, p)->next) {
        if (at(ck, p)->b != 0 && tok_eq(ck, at(ck, p)->b, at(ck, f)->tok)) {
            return 1;
        }
    }
    return 0;
}

/* ---- literals ---------------------------------------------------------- */

/* An integer or decimal literal, with or without a minus (lang.md 2,
 * "Lexical": typed by context). A number with a unit is none: its unit
 * types it. */
static int is_literal(const struct checker* ck, uint32_t n) {
    const struct node* e = at(ck, n);
    if (e->kind == N_INT || e->kind == N_DEC) {
        return e->a == 0;
    }
    return e->kind == N_UNARY && tok_kind(ck, e->tok) == T_MINUS && is_literal(ck, e->a);
}

static int all_literal(const struct checker* ck, uint32_t n);

/* One value of a branching form to all_literal: 1 when it is all literal,
 * 0 when it is not, and 2 when it never arrives, a return or a panic,
 * which says nothing of the form's value. */
static int literal_arm(const struct checker* ck, uint32_t n) {
    if (n == 0) {
        return 0;
    }
    return ck->ntype[n] == TY_NEVER ? 2 : all_literal(ck, n);
}

/* Whether every value the checked expression n may have is a literal's:
 * literals under minus and the operators, or an if, a block, a match or a
 * select of such. It is then a number of no type of its own, which a
 * product may give the named type its place expects (check_binary).
 * Decision: anything not listed here is not all literal, which only ever
 * refuses: a product that is taken for one becomes a quantity with no
 * unit near. Bound: as deep as the parser nested the expression. */
static int all_literal(const struct checker* ck, uint32_t n) {
    const struct node* e = at(ck, n);
    uint8_t            op = tok_kind(ck, e->tok);
    int                some = 0;
    switch (e->kind) {
        case N_INT:
        case N_DEC:   return e->a == 0;
        case N_UNARY: return op == T_MINUS && all_literal(ck, e->a);
        case N_BINARY:
            return op != T_ANDAND && op != T_OROR && op != T_EQEQ && op != T_NE && op != T_LT
                && op != T_LE && op != T_GT && op != T_GE && all_literal(ck, e->a)
                && all_literal(ck, e->b);
        case N_BLOCK: {
            uint32_t last = e->b;
            while (last != 0 && at(ck, last)->next != 0) {
                last = at(ck, last)->next;
            }
            return e->a == 0 && last != 0 && all_literal(ck, last);
        }
        case N_IF:
        case N_IFLET: {
            int then = literal_arm(ck, e->b);
            int other = literal_arm(ck, e->c);
            return then != 0 && other != 0 && (then == 1 || other == 1);
        }
        case N_MATCH:
            for (uint32_t arm = e->b; arm != 0; arm = at(ck, arm)->next) {
                int v = literal_arm(ck, at(ck, arm)->b);
                if (v == 0) {
                    return 0;
                }
                some |= v == 1;
            }
            return some;
        case N_SELECT:
            for (uint32_t c = e->a; c != 0; c = at(ck, c)->next) {
                int v = literal_arm(ck, at(ck, c)->c);
                if (v == 0) {
                    return 0;
                }
                some |= v == 1;
            }
            return some;
        default: return 0;
    }
}

/* The type a literal takes from what is expected: through an opt, since a
 * T is an opt T; none when nothing numeric is expected. Decision: with no
 * context an integer literal is an int and a decimal a float. A named type
 * of a number is one: "type Count = int;" types a literal as a Count, the
 * scalar's operators take two Counts and give one (type_scalar), and a
 * Count and an int are not added, as two types are not. */
static uint32_t literal_target(const struct checker* ck, uint32_t expected) {
    if (ck->types[expected].kind == TY_OPT) {
        expected = ck->types[expected].a;
    }
    return type_is_numeric(type_scalar(ck, expected)) ? expected : 0;
}

/* The number type an operator's operands are expected to be, from what is
 * expected of its result; none when that is no number. An opt of a named
 * number is that named number: "2 + 3" where an opt Count is wanted was an
 * int that fitted the Count across its name, and a number does not fit
 * where its named number is wanted (lang/types.c across), so the operands take the name as
 * a single literal there does (literal_target). Decision: only of a named
 * number, so that an opt of a plain one is typed as it was. */
static uint32_t number_hint(const struct checker* ck, uint32_t expected) {
    if (ck->types[expected].kind == TY_INT_OPERAND)
        return expected;
    const struct type* x = &ck->types[expected];
    if (x->kind == TY_OPT && ck->types[x->a].name != 0 && type_is_numeric(type_scalar(ck, x->a))) {
        return x->a;
    }
    return type_is_numeric(type_scalar(ck, expected)) ? expected : 0;
}

static int int_fits(uint32_t t, int negative, uint64_t mag) {
    switch (t) {
        case TY_INT:  return negative ? mag <= (1ull << 63) : mag <= INT64_MAX;
        case TY_BYTE: return !negative && mag <= 255;
        case TY_I8:   return negative ? mag <= 128 : mag <= 127;
        case TY_I16:  return negative ? mag <= 32768 : mag <= 32767;
        case TY_I32:  return negative ? mag <= 2147483648ull : mag <= 2147483647ull;
        case TY_U16:  return !negative && mag <= 65535;
        case TY_U32:  return !negative && mag <= 4294967295ull;
        case TY_U64:  return !negative;
        default:      return 1; /* a float takes any integer */
    }
}

static uint32_t check_literal(struct checker* ck, uint32_t n, uint32_t expected, int negative) {
    const struct node* e = at(ck, n);
    if (ck->types[expected].kind == TY_INT_OPERAND)
        expected = e->kind == N_DEC ? TY_FLOAT : ck->types[expected].a;
    uint32_t    t = literal_target(ck, expected);
    const char* text = tok_text(ck, e->tok);
    int         len = tok_len(ck, e->tok);
    if (e->kind == N_DEC) {
        if (t == 0 || type_is_float(type_scalar(ck, t))) {
            return t == 0 ? TY_FLOAT : t;
        }
        char buf[TYPE_STR_MAX];
        check_error(
            ck,
            10,
            "Literal",
            "%s%.*s is not %s",
            negative ? "-" : "",
            len,
            text,
            type_str(ck, t, buf));
        return TY_ERR;
    }
    uint64_t mag = 0;
    bool     guessed = t == 0;
    if (guessed) {
        t = TY_INT;
    }
    if (!tok_u64(ck->u, e->tok, &mag) || !int_fits(type_scalar(ck, t), negative, mag)) {
        if (guessed && said_unsure(ck)) {
            return TY_ERR;
        }
        char buf[TYPE_STR_MAX];
        check_error(
            ck,
            10,
            "Literal",
            "%s%.*s does not fit %s",
            negative ? "-" : "",
            len,
            text,
            type_str(ck, t, buf));
        return TY_ERR;
    }
    return t;
}

/* ---- names, fields, indexes --------------------------------------------- */

static uint32_t check_name(
    struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags, struct place* pl) {
    uint32_t    tok = at(ck, n)->tok;
    int         len = tok_len(ck, tok);
    const char* text = tok_text(ck, tok);
    if (is_upper(ck, tok)) {
        if (tok_is(ck, tok, "None") && !ck->u->toks[tok].qual) {
            if (ck->types[expected].kind == TY_OPT) {
                return expected;
            }
            if (expected != TY_ERR) {
                check_error(ck, 10, "Literal", "None fits no context");
            }
            return TY_ERR;
        }
        uint32_t d = names_lookup(ck, tok);
        if (d == 0) {
            check_unresolved(ck, pending_name(ck, tok), "%.*s", len, text);
            return TY_ERR;
        }
        if (ck->defs[d].kind == D_VARIANT) {
            check_def(ck, ck->defs[d].owner);
            if (at(ck, ck->defs[d].node)->a != 0) {
                check_error(ck, 8, "Type", "%.*s is constructed with { }", len, text);
                return TY_ERR;
            }
            if (ck->defs[ck->defs[d].owner].nvars != 0) {
                /* a generic enum's variant without fields: of the instance
                 * the place wants, as None is of the opt it wants */
                uint32_t bindings[FN_VARS_MAX] = { 0 };
                generic_wanted(ck, ck->defs[d].owner, expected, bindings);
                return generic_result(ck, ck->defs[d].owner, bindings, tok);
            }
            return type_of_def(ck, ck->defs[d].owner);
        }
        if (ck->defs[d].kind == D_CONST) {
            /* a constant is a value and no place: it has no storage (lang.md 2) */
            if (ck->defs[d].state == DS_CHECKING) {
                const_cycle(ck, d);
                return TY_ERR;
            }
            check_def(ck, d);
            return ck->defs[d].type;
        }
        check_error(ck, 8, "Type", "%.*s is a type, not a value", len, text);
        return TY_ERR;
    }
    uint32_t b = scope_find(ck, tok);
    if (b != 0) {
        uint32_t root = ck->scope[b].kind == B_NARROW ? ck->scope[b].node : b;
        uint32_t t = ck->scope[b].type;
        if (ck->types[t].kind == TY_FN) {
            check_error(ck, 15, "Escape", "%.*s is a function, not a value", len, text);
            return TY_ERR;
        }
        if (!(flags & X_ASSIGN_TARGET) || ck->scope[root].kind != B_VAR)
            ck->scope[root].unused_stmt = 0;
        pl->bind = root;
        pl->is_place = 1;
        pl->writable = ck->scope[root].kind == B_VAR || type_is_reference(ck, t);
        return t;
    }
    uint32_t d = names_lookup(ck, tok);
    if (d != 0) {
        switch (ck->defs[d].kind) {
            case D_GLOBAL:
            case D_PERSIST:
                check_def(ck, d);
                if (ck->defs[d].kind == D_PERSIST) {
                    persist_named(ck, d, 0);
                }
                pl->def = d;
                pl->is_place = 1;
                pl->writable = 1;
                return ck->defs[d].type;
            case D_FN:
                check_error(ck, 15, "Escape", "%.*s is a function, not a value", len, text);
                return TY_ERR;
            case D_CONST:
                /* a constant of a lower word (lang.md 2, "Units") */
                check_error(
                    ck,
                    8,
                    "Type",
                    "%.*s is a unit, named after a number: 1%.*s",
                    len,
                    text,
                    len,
                    text);
                return TY_ERR;
            default:
                check_error(ck, 8, "Type", "%.*s is a type, not a value", len, text);
                return TY_ERR;
        }
    }
    if (sys_lookup(text, (uint32_t)len) != 0) {
        check_error(ck, 15, "Escape", "%.*s is a function, not a value", len, text);
        return TY_ERR;
    }
    check_unresolved(ck, pending_name(ck, tok), "%.*s", len, text);
    return TY_ERR;
}

/* The field of a rec with this name, or 0. */
static uint32_t find_field(const struct checker* ck, uint32_t fields, uint32_t tok) {
    for (uint32_t p = fields; p != 0; p = at(ck, p)->next) {
        if (tok_eq(ck, at(ck, p)->tok, tok)) {
            return p;
        }
    }
    return 0;
}

/* What reading a field gives: a link reads as a ref (lang.md 2). */
uint32_t read_type(struct checker* ck, uint32_t t) {
    const struct type* ty = &ck->types[t];
    if (ty->kind == TY_LINK) {
        return type_new(ck, TY_REF, ty->a, 0);
    }
    if (ty->kind == TY_OPT && ck->types[ty->a].kind == TY_LINK) {
        return type_new(ck, TY_OPT, type_new(ck, TY_REF, ck->types[ty->a].a, 0), 0);
    }
    return t;
}

static uint32_t check_field(struct checker* ck, uint32_t n, struct place* pl) {
    const struct node* e = at(ck, n);
    struct place       bp;
    uint32_t           base = check_expr(ck, e->a, 0, X_OBJ_PLACE | X_READ, &bp);
    if (base == TY_ERR) {
        return TY_ERR;
    }
    uint32_t through = type_through(ck, base);
    int      via_ref = through != base;
    char     buf[TYPE_STR_MAX];
    /* Decision: the length of a sized value is its field "len", as the
     * tree example reads pool.len; there is no len function. */
    if (type_is_sized(ck, through) && tok_is(ck, e->tok, "len")) {
        return TY_INT;
    }
    if (ck->types[through].kind != TY_REC) {
        check_error(
            ck,
            8,
            "Type",
            "no field %.*s in %s",
            tok_len(ck, e->tok),
            tok_text(ck, e->tok),
            type_str(ck, through, buf));
        return TY_ERR;
    }
    uint32_t d = ck->types[through].a;
    uint32_t fields = at(ck, at(ck, ck->defs[d].node)->a)->a;
    uint32_t f = find_field(ck, fields, e->tok);
    if (f == 0) {
        check_error(
            ck,
            8,
            "Type",
            "no field %.*s in %s",
            tok_len(ck, e->tok),
            tok_text(ck, e->tok),
            type_str(ck, through, buf));
        return TY_ERR;
    }
    *pl = bp;
    pl->is_place = 1;
    pl->writable = bp.writable || via_ref;
    if (pl->dep == 0 && (at(ck, f)->flags & NF_DEPRECATED)) {
        pl->dep = f;
        pl->dep_rec = d;
    }
    if (via_ref) {
        pl->made = 0; /* a write through the reference is the referenced record's */
    }
    if (pl->made == 0 && made_field(ck, fields, f)) {
        pl->made = f;
        pl->made_rec = d;
    }
    uint32_t narrowed = scope_field_type(ck, n); /* check_cond */
    return narrowed != 0 ? narrowed : read_type(ck, field_type(ck, f));
}

static uint32_t check_index(
    struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags, struct place* pl) {
    const struct node* e = at(ck, n);
    int                range = at(ck, e->b)->kind == N_RANGE;
    struct place       bp;
    /* A range of a range is read by it, which lends the place it takes on.
     * A range of a block or a branch takes on no place: what that hands on
     * stays a view made there, to be refused there (X_READ does not reach it). */
    uint32_t bf = X_OBJ_PLACE;
    if (range) {
        bf = at(ck, e->a)->kind == N_INDEX ? X_READ : 0;
    }
    uint32_t base = check_expr(ck, e->a, 0, bf, &bp);
    if (base == TY_ERR) {
        return TY_ERR;
    }
    uint32_t through = type_through(ck, base);
    if (!type_is_sized(ck, through)) {
        char buf[TYPE_STR_MAX];
        check_error(ck, 8, "Type", "cannot index %s", type_str(ck, through, buf));
        return TY_ERR;
    }
    uint32_t elem = ck->types[through].a;
    int      slice = ck->types[through].kind == TY_SLICE;
    if (range) {
        check_expr(ck, e->b, 0, 0, NULL);
        /* a range of a slice is a slice: read-only stays read-only */
        if (slice || bp.slice) {
            return type_new(ck, TY_SLICE, elem, 0);
        }
        /* Any other range is a view, which is written through (lang.md 2,
         * "Types"), so of a deprecated field it is E037 wherever it could be
         * kept, through a block, a branch or a generic value as well, unless
         * it is read: where a slice is expected (lang.md 3, "Slices"), a
         * generic slice T too, or where it stands, copied, printed, looped
         * over or measured (X_READ, which a block or a branch hands to its
         * value as it does statement position) or indexed (X_OBJ_PLACE).
         * Its place carries the field, as an element's does, to a write of
         * an element or a range of it. */
        pl->dep = bp.dep;
        pl->dep_rec = bp.dep_rec;
        if (!(flags & (X_READ | X_OBJ_PLACE)) && ck->types[expected].kind != TY_SLICE) {
            field_write(ck, e->a, pl);
        }
        return type_new(ck, TY_VIEW, elem, 0);
    }
    struct place ip;
    uint32_t     i = check_expr(ck, e->b, TY_INT, 0, &ip);
    if (!type_fits(ck, i, TY_INT, 0)) {
        type_error(ck, TY_INT, i);
    }
    /* Decision: an element reached through a reference, a ref or a view,
     * is written whatever holds the reference (lang.md 2, "References are
     * read-write"), and is no part of the record that holds it. */
    int via = through != base || ck->types[base].kind == TY_VIEW;
    *pl = bp;
    pl->is_place = 1;
    pl->writable = (bp.writable || via) && !slice;
    if (via) {
        pl->made = 0;
    }
    if (slice) {
        pl->slice = 1; /* an element of a slice is never written (lang.md 3, "Slices") */
        pl->dep = 0;
        pl->made = 0;
    }
    return read_type(ck, elem);
}

/* ---- blocks, branches, loops ------------------------------------------- */

/* The statements of a block, in a scope of their own; the last one is the
 * block's value and gets what the block's context expects. */
uint32_t check_stmts(
    struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags, struct place* result) {
    const struct node* b = at(ck, n);
    uint32_t           mark = ck->scope_len;
    uint32_t           t = TY_UNIT;
    uint32_t           i = 0;
    for (uint32_t s = b->b; s != 0; s = at(ck, s)->next) {
        i++;
        if (flags & X_TOP) {
            ck->stmt = i;
        }
        if (at(ck, s)->next == 0) {
            t = check_expr(ck, s, expected, flags & (X_STMT | X_READ), result);
        } else {
            check_expr(ck, s, 0, X_STMT, NULL);
        }
    }
    scope_pop(ck, mark);
    return t;
}

static uint32_t check_block(struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags) {
    if (at(ck, n)->a != 0) {
        check_error(
            ck,
            15,
            "Escape",
            "a block with parameters is a function value, which is only an argument");
        return TY_ERR;
    }
    return check_stmts(ck, n, expected, flags, NULL);
}

/* Whether n is a chain of fields that ends at a name, n.f or n.f.g. */
static int field_chain(const struct checker* ck, uint32_t n) {
    for (uint32_t depth = 0; depth <= PARSE_DEPTH_MAX; depth++) {
        const struct node* e = at(ck, n);
        if (e->kind == N_NAME) {
            return 1;
        }
        if (e->kind != N_FIELD) {
            return 0;
        }
        n = e->a;
    }
    return 0;
}

/* The condition of an if or assert: a bool, or an opt, which narrows the
 * let or parameter it names in what the condition guards, from here to
 * the end of the scope the caller pops; or a field of one, n.f, reached
 * through no reference: a let and a parameter are immutable through their
 * fields and never referenced (lang.md 2), so nothing in the branch can
 * change it, and a handle narrowed there is used in place, map n.f, while
 * the record goes on holding it. Decision: a var is not narrowed, since
 * the branch could reassign it, nor anything reached through a ref, which
 * a callee could change; use if let. Nor a field whose value is itself an
 * opt, opt opt T: the emitter reads a narrowed field as the opt's value
 * when the field is declared opt and typed as something else (lang/cexpr.c
 * xfield), which holds only when narrowing takes one opt away; if let
 * takes the inner one, as it does a name's. */
static void check_cond(struct checker* ck, uint32_t n) {
    struct place pl;
    uint32_t     c = check_expr(ck, n, 0, 0, &pl);
    if (type_scalar(ck, c) == TY_BOOL || c == TY_ERR) {
        return;
    }
    if (ck->types[c].kind != TY_OPT) {
        char buf[TYPE_STR_MAX];
        check_error(ck, 8, "Type", "expected bool or opt, got %s", type_str(ck, c, buf));
        return;
    }
    if (at(ck, n)->kind == N_NAME && pl.bind != 0 && ck->scope[pl.bind].kind != B_VAR) {
        scope_narrow(ck, pl.bind, ck->types[c].a);
        return;
    }
    uint32_t elem = ck->types[c].a;
    if (at(ck, n)->kind == N_FIELD && field_chain(ck, n) && pl.bind != 0 && !pl.writable
        && ck->types[elem].kind != TY_OPT)
    {
        scope_narrow_field(ck, n, elem);
        return;
    }
    /* A value holding a handle that is tested and lies nowhere: the test
     * is all that looks at it, and nothing would drop the handle (the
     * Decision of check_expr's discard rule); if let binds it. It lies
     * somewhere when it is rooted in a binding or a global, or is reached
     * through a ref, which is what writable says of a place with neither
     * root (check_field, check_index): a field or an element of a
     * temporary is a place and lies nowhere. Decision: an element of a
     * view with no name at its root, a slice or a view a call returned,
     * is refused too, though it may lie in a global or the caller's
     * storage: nothing here tells it from a view of a temporary. Binding
     * the view first is the way, as it is for an assignment (E014). */
    int lies = pl.bind != 0 || pl.def != 0 || (pl.is_place && pl.writable);
    if (!lies && type_has_handle(ck, c)) {
        char buf[TYPE_STR_MAX];
        check_error(ck, 13, "Discarded", "%s", type_str(ck, c, buf));
    }
}

/* join_types for the next value of a branching form, the checked node arm
 * of type t, with the type so far. A value that is all literal is a number
 * of no type of its own (all_literal): beside a value of a named number of
 * its scalar it is that named number, whichever came first. It is typed as
 * the scalar where the form is an operand of a product (check_binary), and
 * "(if c then n else 3) * 2" is still a Count for n a Count. lit: whether
 * every value so far is all literal, 1 before the first. */
static uint32_t join_arm(struct checker* ck, uint32_t so_far, int* lit, uint32_t t, uint32_t arm) {
    int was = *lit;
    int is = all_literal(ck, arm);
    if (t != TY_NEVER) {
        *lit = was && is;
    }
    if (so_far != t && was != is && type_is_numeric(type_scalar(ck, t))
        && type_scalar(ck, so_far) == type_scalar(ck, t))
    {
        return was ? t : so_far;
    }
    return join_types(ck, so_far, t);
}

/* An integer conversion lets a known numeric arm type the following arms.
 * Before the first value its context can still infer a generic result. */
static uint32_t arm_hint(const struct checker* ck, uint32_t expected, uint32_t prior, int stmt) {
    if (prior && prior != TY_NEVER && ck->types[expected].kind == TY_INT_OPERAND)
        return prior;
    return expected ? expected : stmt ? 0 : prior;
}

/* Decision: where an if or a match has a value, an arm that is a literal
 * is checked after the arms that are not, so that it takes their type, as
 * a literal operand takes the other side's (check_binary), whichever comes
 * first: in "i16 (if x < 0 then 0 else x)" the 0 is an int as x is and the
 * conversion applies to the int, and in "if c then 0 else n" the 0 is the
 * i16 that n is. A literal names nothing, so checking it outside the scope
 * of the arm's bindings, after the arms that follow it, is the same. */
static uint32_t check_if(struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags) {
    const struct node* e = at(ck, n);
    uint32_t           mark = ck->scope_len;
    uint32_t           stmt = flags & X_STMT;
    uint32_t           arms = flags & (X_STMT | X_READ); /* the if's value is an arm's */
    if (e->kind == N_IFLET) {
        uint32_t v = check_expr(ck, e->a, 0, 0, NULL);
        uint32_t x = TY_ERR;
        if (ck->types[v].kind == TY_OPT) {
            x = ck->types[v].a;
        } else if (v != TY_ERR) {
            char buf[TYPE_STR_MAX];
            check_error(ck, 8, "Type", "if let needs an opt, got %s", type_str(ck, v, buf));
        }
        scope_bind(ck, B_LET, e->tok, x, 0);
    } else {
        check_cond(ck, e->a); /* narrowed until the pop below */
    }
    if (e->c != 0 && !stmt && is_literal(ck, e->b) && !is_literal(ck, e->c)) {
        scope_pop(ck, mark); /* the literal arm last (above) */
        uint32_t et = check_expr(ck, e->c, expected, arms, NULL);
        scope_pop(ck, mark);
        uint32_t tt = check_expr(ck, e->b, arm_hint(ck, expected, et, stmt), arms, NULL);
        int      lit = 1;
        return join_arm(ck, join_arm(ck, TY_NONE, &lit, et, e->c), &lit, tt, e->b);
    }
    uint32_t tt = check_expr(ck, e->b, expected, e->c == 0 ? X_STMT : arms, NULL);
    scope_pop(ck, mark);
    if (e->c == 0) {
        return TY_UNIT;
    }
    uint32_t et = check_expr(ck, e->c, arm_hint(ck, expected, tt, stmt), arms, NULL);
    scope_pop(ck, mark); /* an unbraced else can itself be an assert */
    int lit = 1;
    return stmt ? TY_UNIT : join_arm(ck, join_arm(ck, TY_NONE, &lit, tt, e->b), &lit, et, e->c);
}

/* One arm's bound names against the fields of a variant, or of Some. */
static void bind_arm(struct checker* ck, uint32_t names, uint32_t fields, uint32_t opt_elem) {
    uint32_t nn = count_list(ck, names);
    uint32_t nf = opt_elem != 0 ? 1 : count_list(ck, fields);
    if (nn != nf) {
        check_error(ck, 9, "Arity", "the arm binds %u names, the variant has %u fields", nn, nf);
        return;
    }
    uint32_t f = fields;
    for (uint32_t p = names; p != 0; p = at(ck, p)->next) {
        uint32_t t = opt_elem != 0 ? opt_elem : read_type(ck, field_type(ck, f));
        scope_bind(ck, B_LET, at(ck, p)->tok, t, 0);
        if (opt_elem == 0) {
            f = at(ck, f)->next;
        }
    }
}

/* Which case of the enum or option s the head h names: its index among
 * the cases, with *v the variant's node, or VARIANTS_MAX, reported. */
static uint32_t head_case(
    struct checker* ck, uint32_t h, uint32_t s, uint32_t variants, uint32_t opt_elem, uint32_t* v) {
    uint32_t tok = at(ck, h)->tok;
    char     buf[TYPE_STR_MAX];
    uint32_t i = 0;
    *v = 0;
    if (opt_elem != 0) {
        /* x.Some is no opt constructor: a qualified name is a definition's */
        if (at(ck, h)->kind == N_NAME && !ck->u->toks[tok].qual) {
            if (tok_is(ck, tok, "Some")) {
                return 0;
            }
            if (tok_is(ck, tok, "None")) {
                return 1;
            }
        }
        check_error(ck, 8, "Type", "%.*s is not Some or None", tok_len(ck, tok), tok_text(ck, tok));
        return VARIANTS_MAX;
    }
    if (at(ck, h)->kind == N_NAME) {
        for (*v = variants; *v != 0 && !tok_eq(ck, at(ck, *v)->tok, tok); *v = at(ck, *v)->next) {
            i++;
        }
    }
    if (*v == 0) {
        check_error(
            ck,
            8,
            "Type",
            "%.*s is not a variant of %s",
            tok_len(ck, tok),
            tok_text(ck, tok),
            type_str(ck, s, buf));
        return VARIANTS_MAX;
    }
    uint32_t d = names_lookup(ck, tok);
    if (d == 0 || ck->defs[def_in_type(ck, s, d)].node != *v) {
        /* The arm's constructor is a name like any other, found by the
         * rule (lang.md 2, "Namespaces and files"), and the passes after
         * this one take the arm's fields from what it names: it has to
         * name the variant of the value matched, not one of that name in
         * a nearer namespace, or nothing. A type's variants are the
         * definitions after it, in order (lang/names.c). */
        char want[DEF_STR_MAX];
        check_error(
            ck,
            8,
            "Type",
            "%.*s does not name %s here",
            tok_len(ck, tok),
            tok_text(ck, tok),
            def_str(ck, ck->types[s].a + 1 + i, want));
        *v = 0;
        return VARIANTS_MAX;
    }
    return i;
}

/* The bits of a head of a match on a number: a literal as written, a
 * constant as it keeps its value (struct def.value), so that two heads
 * of one type are one value when their bits are. Returns 0 for any other
 * head. */
static int head_bits(struct checker* ck, uint32_t h, uint64_t* bits) {
    const struct node* e = at(ck, h);
    if (e->kind == N_INT) {
        return e->a == 0 && tok_u64(ck->u, e->tok, bits);
    }
    uint32_t d = names_lookup(ck, e->tok);
    if (d == 0 || ck->defs[d].kind != D_CONST) {
        return 0;
    }
    *bits = ck->defs[d].value;
    return 1;
}

/* A head h of a match on the number type s, among the arms from the
 * first: a literal or a constant, typed as the right side of an ==
 * beside the value matched (lang.md 2, "Expressions and statements"),
 * and not a value of a head before it. */
static void head_value(struct checker* ck, uint32_t h, uint32_t s, uint32_t first) {
    uint32_t t = check_expr(ck, h, s, 0, NULL);
    uint64_t bits = 0;
    if (t == TY_ERR) {
        return;
    }
    if (t != s) {
        type_error(ck, s, t);
        return;
    }
    if (!head_bits(ck, h, &bits)) {
        check_error(
            ck,
            10,
            "Literal",
            "%.*s is not a constant",
            tok_len(ck, at(ck, h)->tok),
            tok_text(ck, at(ck, h)->tok));
        return;
    }
    /* Bound: the heads written before h. */
    for (uint32_t arm = first; arm != 0; arm = at(ck, arm)->next) {
        for (uint32_t g = at(ck, arm)->c; g != 0; g = at(ck, g)->next) {
            uint64_t other = 0;
            if (g == h) {
                return;
            }
            if (head_bits(ck, g, &other) && other == bits) {
                check_error(
                    ck,
                    6,
                    "Duplicate",
                    "%.*s is matched twice",
                    tok_len(ck, at(ck, h)->tok),
                    tok_text(ck, at(ck, h)->tok));
                return;
            }
        }
    }
}

/* One arm's heads: values on a number, or cases of an enum or an option,
 * each once, the names an arm of one case binds bound in its scope. */
static void check_heads(
    struct checker* ck,
    uint32_t        arm,
    uint32_t        first,
    uint32_t        s,
    uint32_t        variants,
    uint32_t        opt_elem,
    uint8_t*        covered) {
    const struct node* a = at(ck, arm);
    int                number = variants == 0 && opt_elem == 0;
    if (number && a->a != 0) {
        check_error(ck, 9, "Arity", "a value binds no name");
        for (uint32_t p = a->a; p != 0; p = at(ck, p)->next) {
            scope_bind(ck, B_LET, at(ck, p)->tok, TY_ERR, 0); /* reported once, here */
        }
    }
    for (uint32_t h = a->c; h != 0; h = at(ck, h)->next) {
        uint32_t v = 0;
        uint32_t i = number ? VARIANTS_MAX : head_case(ck, h, s, variants, opt_elem, &v);
        if (number) {
            head_value(ck, h, s, first);
        }
        if (i == VARIANTS_MAX) {
            continue;
        }
        if (covered[i]) {
            check_error(
                ck,
                6,
                "Duplicate",
                "%.*s is matched twice",
                tok_len(ck, at(ck, h)->tok),
                tok_text(ck, at(ck, h)->tok));
        }
        covered[i] = 1;
        if (opt_elem != 0 && i == 1) {
            if (a->a != 0) {
                check_error(ck, 9, "Arity", "None binds no name");
            }
        } else {
            bind_arm(ck, a->a, v != 0 ? at(ck, v)->a : 0, opt_elem);
        }
    }
}

/* Exhaustive (lang.md 2, "Expressions and statements"): every variant has
 * an arm, or _ stands for those that have none, and a match on a number
 * has _; a _ that stands for no case is a case matched twice. */
static void check_exhaustive(
    struct checker* ck,
    uint32_t        s,
    uint32_t        variants,
    uint32_t        opt_elem,
    const uint8_t*  covered,
    int             blank) {
    char     buf[TYPE_STR_MAX];
    char     missing[TYPE_STR_MAX];
    uint32_t len = 0;
    if (variants == 0 && opt_elem == 0) {
        if (!blank) {
            check_error(ck, 12, "NonExhaustive", "%s missing _", type_str(ck, s, buf));
        }
        return;
    }
    if (opt_elem != 0) {
        if (!covered[0]) {
            len += (uint32_t)snprintf(missing + len, sizeof missing - len, "Some");
        }
        if (!covered[1]) {
            len += (uint32_t)snprintf(
                missing + len, sizeof missing - len, "%sNone", len ? ", " : "");
        }
    } else {
        uint32_t i = 0;
        for (uint32_t v = variants; v != 0; v = at(ck, v)->next, i++) {
            if (!covered[i] && len < sizeof missing - 40) {
                len += (uint32_t)snprintf(
                    missing + len,
                    sizeof missing - len,
                    "%s%.*s",
                    len ? ", " : "",
                    tok_len(ck, at(ck, v)->tok),
                    tok_text(ck, at(ck, v)->tok));
            }
        }
    }
    if (blank && len == 0) {
        check_error(
            ck,
            6,
            "Duplicate",
            "_ is matched twice: every case of %s has an arm",
            type_str(ck, s, buf));
    } else if (!blank && len != 0) {
        check_error(ck, 12, "NonExhaustive", "%s missing %s", type_str(ck, s, buf), missing);
    }
}

/* match e { A x => …; 1 | K => …; _ => … }: on an enum, an option or a
 * number (lang.md 2, "Expressions and statements"). */
static uint32_t check_match(struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags) {
    const struct node* e = at(ck, n);
    uint32_t           stmt = flags & X_STMT;
    uint32_t           arms = flags & (X_STMT | X_READ); /* as check_if */
    uint32_t           s = type_through(ck, check_expr(ck, e->a, 0, 0, NULL));
    char               buf[TYPE_STR_MAX];
    if (ck->types[s].kind == TY_PACKED) {
        s = ck->types[s].a;
    }
    uint32_t variants = 0;
    uint32_t opt_elem = 0;
    if (ck->types[s].kind == TY_ENUM) {
        variants = at(ck, at(ck, ck->defs[ck->types[s].a].node)->a)->a;
    } else if (ck->types[s].kind == TY_OPT) {
        opt_elem = ck->types[s].a;
    } else if (!type_is_integer(type_scalar(ck, s)) || type_span(ck, s) != 0) {
        if (s != TY_ERR) {
            check_error(ck, 8, "Type", "match on %s", type_str(ck, s, buf));
        }
        return TY_ERR;
    }
    uint8_t covered[VARIANTS_MAX];
    memset(covered, 0, sizeof covered);
    uint32_t result = TY_NONE;
    int      blank = 0;
    int      lit = 1;  /* every arm's value so far is all literal (join_arm) */
    int      last = 0; /* the literal arms last (check_if) */
    uint32_t first = e->b != 0 ? at(ck, e->b)->b : 0;
    for (uint32_t arm = e->b; arm != 0 && !stmt && first != 0; arm = at(ck, arm)->next) {
        uint32_t b = at(ck, arm)->b;
        last |= is_literal(ck, first) && b != 0 && !is_literal(ck, b);
    }
    for (uint32_t arm = e->b; arm != 0; arm = at(ck, arm)->next) {
        const struct node* a = at(ck, arm);
        uint32_t           mark = ck->scope_len;
        blank |= a->c == 0;
        check_heads(ck, arm, e->b, s, variants, opt_elem, covered);
        if (last && a->b != 0 && is_literal(ck, a->b)) {
            scope_pop(ck, mark);
            continue;
        }
        uint32_t t = check_expr(ck, a->b, arm_hint(ck, expected, result, stmt), arms, NULL);
        scope_pop(ck, mark);
        if (!stmt) {
            result = join_arm(ck, result, &lit, t, a->b);
        }
    }
    for (uint32_t arm = e->b; arm != 0 && last; arm = at(ck, arm)->next) {
        uint32_t b = at(ck, arm)->b;
        if (b != 0 && is_literal(ck, b)) {
            uint32_t t = check_expr(ck, b, arm_hint(ck, expected, result, stmt), arms, NULL);
            result = join_arm(ck, result, &lit, t, b);
        }
    }
    check_exhaustive(ck, s, variants, opt_elem, covered, blank);
    return stmt ? TY_UNIT : result == TY_NONE ? TY_UNIT : result;
}

/* select { recv a v => e; send b x ok => e; until t => e; default => e; }: cases
 * typed like recv and send, and at most one until, whose deadline is a
 * reading of the clock, what monotime gives (lang.md 4). */
static uint32_t check_select(struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags) {
    uint32_t stmt = flags & X_STMT;
    uint32_t arms = flags & (X_STMT | X_READ); /* as check_if */
    uint32_t result = TY_NONE;
    int      lit = 1; /* every arm's value so far is all literal (join_arm) */
    int      untils = 0;
    char     buf[TYPE_STR_MAX];
    if (at(ck, n)->a == 0) {
        /* Decision: a select with no cases would wait for nothing forever;
         * lang.md 4's "runs the first case that is ready" has no case. */
        check_error(ck, 34, "Select", "select has no cases");
        return TY_ERR;
    }
    for (uint32_t c = at(ck, n)->a; c != 0; c = at(ck, c)->next) {
        const struct node* cs = at(ck, c);
        uint32_t           mark = ck->scope_len;
        if (cs->a != 0 && tok_is(ck, cs->tok, "until")) {
            uint32_t want = sys_monotime(ck);
            uint32_t hint = at(ck, cs->a)->kind == N_INT ? want : type_new(ck, TY_OPT, want, 0);
            uint32_t t = check_expr(ck, cs->a, hint, 0, NULL);
            if (ck->types[t].kind == TY_OPT)
                t = ck->types[t].a;
            if (want != TY_ERR && !type_fits(ck, t, want, 0)) {
                type_error(ck, want, t);
            }
            if (untils++ == 1) {
                /* Decision: the earlier of two deadlines is one deadline, and
                 * the coroutine keeps one (lang/crt.c g_sel_until). */
                check_error(ck, 34, "Select", "select has more than one until case");
            }
        } else if (cs->a != 0) {
            uint32_t ch = check_expr(ck, cs->a, 0, 0, NULL);
            uint32_t elem = TY_ERR;
            uint8_t  want = tok_is(ck, cs->tok, "await") ? TY_CELL : cs->b ? TY_WCHAN : TY_RCHAN;
            if (ck->types[ch].kind == TY_OPT)
                ch = ck->types[ch].a;
            if (ck->types[ch].kind == want) {
                elem = want == TY_CELL ? TY_INT : ck->types[ch].a;
            } else if (ch != TY_ERR) {
                check_error(
                    ck,
                    8,
                    "Type",
                    "%.*s on %s",
                    tok_len(ck, cs->tok),
                    tok_text(ck, cs->tok),
                    type_str(ck, ch, buf));
            }
            uint32_t binding = TY_BOOL;
            if (cs->b == 0) {
                binding = type_new(ck, TY_OPT, elem, 0);
            } else {
                uint32_t v = check_expr(ck, cs->b, elem, 0, NULL);
                if (!type_fits(ck, v, elem, 0))
                    type_error(ck, elem, v);
            }
            ck->ntype[cs->d] = (uint16_t)binding;
            scope_bind(ck, B_LET, at(ck, cs->d)->tok, binding, 0);
        }
        uint32_t t = check_expr(ck, cs->c, arm_hint(ck, expected, result, stmt), arms, NULL);
        scope_pop(ck, mark);
        if (!stmt) {
            result = join_arm(ck, result, &lit, t, cs->c);
        }
    }
    return stmt ? TY_UNIT : result == TY_NONE ? TY_UNIT : result;
}

static int loop_enter(struct checker* ck) {
    if (ck->loop_count == PARSE_DEPTH_MAX) {
        check_error(ck, 4, "Limit", "loops nest deeper than %u", PARSE_DEPTH_MAX);
        return 0;
    }
    ck->loops[ck->loop_count++] = 0;
    return 1;
}

static uint32_t check_loop(struct checker* ck, uint32_t n) {
    const struct node* e = at(ck, n);
    if (!loop_enter(ck)) {
        return TY_ERR;
    }
    uint32_t mark = ck->scope_len;
    if (e->kind == N_WHILE) {
        uint32_t c = check_expr(ck, e->a, TY_BOOL, 0, NULL);
        if (!type_fits(ck, c, TY_BOOL, 0)) {
            type_error(ck, TY_BOOL, c);
        }
    } else if (e->kind == N_FOR) {
        uint32_t it = check_expr(ck, e->a, 0, X_READ, NULL);
        uint32_t through = type_through(ck, it);
        uint32_t x = TY_ERR;
        /* Decision: for binds each element by value, each received value,
         * or each int of a range. */
        if (ck->types[it].kind == TY_RANGE) {
            x = TY_INT;
        } else if (ck->types[it].kind == TY_RCHAN) {
            x = ck->types[it].a;
        } else if (type_is_sized(ck, through)) {
            x = read_type(ck, ck->types[through].a);
        } else if (it != TY_ERR) {
            char buf[TYPE_STR_MAX];
            check_error(ck, 8, "Type", "for over %s", type_str(ck, it, buf));
        }
        int writable = (e->flags & NF_FOR_VAR) != 0;
        if (writable && ck->types[it].kind != TY_RCHAN && it != TY_ERR) {
            check_error(ck, 8, "Type", "for var needs a receive channel");
        }
        scope_bind(ck, writable ? B_VAR : B_LET, e->tok, x, 0);
    }
    check_expr(ck, e->kind == N_LOOP ? e->a : e->b, 0, X_STMT, NULL);
    scope_pop(ck, mark);
    int broke = ck->loops[--ck->loop_count];
    return e->kind == N_LOOP && !broke ? TY_NEVER : TY_UNIT;
}

/* ---- statements --------------------------------------------------------- */

static uint32_t check_let(struct checker* ck, uint32_t n) {
    const struct node* e = at(ck, n);
    uint8_t            kind = tok_kind(ck, e->tok) == T_VAR ? B_VAR : B_LET;
    uint32_t           names = count_list(ck, e->a);
    struct place       pl;
    uint32_t           v = check_expr(ck, e->b, 0, 0, &pl);
    uint32_t           values = ck->types[v].kind == TY_TUPLE ? count_types(ck, ck->types[v].a) : 1;
    if (v == TY_UNIT || v == TY_NEVER) {
        check_error(
            ck,
            8,
            "Type",
            "%.*s has no value",
            tok_len(ck, at(ck, e->a)->tok),
            tok_text(ck, at(ck, e->a)->tok));
        v = TY_ERR;
    } else if (ck->types[v].kind == TY_RANGE) {
        check_error(ck, 8, "Type", "a range is not a value");
        v = TY_ERR;
    } else if (values != names && v != TY_ERR) {
        check_error(
            ck,
            9,
            "Arity",
            "%u value%s for %u name%s",
            values,
            values == 1 ? "" : "s",
            names,
            names == 1 ? "" : "s");
        v = TY_ERR;
    }
    uint32_t l = ck->types[v].kind == TY_TUPLE ? ck->types[v].a : 0;
    for (uint32_t p = e->a; p != 0; p = at(ck, p)->next) {
        uint32_t t = v;
        if (l != 0) {
            t = ck->types[l].a;
            l = ck->types[l].b;
        }
        scope_bind(ck, kind, at(ck, p)->tok, t, 0);
    }
    return TY_UNIT;
}

/* x = e, x.f = e, xs[i] = e (lang.md 2, "Binding and references"). A var of
 * reference type retargets when e is a reference and writes through when
 * e is a value; a let reference writes through and is never retargeted;
 * anything else needs a writable place and a value that fits. */
static uint32_t check_assign(struct checker* ck, uint32_t n) {
    const struct node* e = at(ck, n);
    struct place       pl;
    uint32_t           pt = check_expr(ck, e->a, 0, X_ASSIGN_TARGET, &pl);
    if (pt == TY_ERR) {
        check_expr(ck, e->b, 0, 0, NULL);
        return TY_UNIT;
    }
    if (!pl.is_place) {
        check_error(ck, 19, "Place", "not a place");
        check_expr(ck, e->b, 0, 0, NULL);
        return TY_UNIT;
    }
    field_write(ck, e->a, &pl);
    /* Narrowing changes the place type, never the binding's mutability. */
    if (at(ck, e->a)->kind == N_NAME && pl.bind != 0 && type_is_reference(ck, pt)) {
        const struct bind* b = &ck->scope[pl.bind];
        uint32_t           target = ck->types[pt].kind == TY_REF ? ck->types[pt].a : 0;
        struct place       vp;
        if (target != 0 && is_literal(ck, e->b)) {
            ck->scope[pl.bind].unused_stmt = 0; /* write through the reference */
            uint32_t v = check_expr(ck, e->b, target, 0, &vp);
            if (!type_fits(ck, v, target, 0)) {
                type_error(ck, target, v);
            }
            return TY_UNIT;
        }
        uint32_t v = check_expr(ck, e->b, 0, 0, &vp);
        if (v == TY_ERR) {
            return TY_UNIT;
        }
        if (type_is_reference(ck, v)) {
            if (b->kind != B_VAR) {
                const char* what = b->kind == B_PARAM ? "a parameter" : "a let reference";
                check_error(
                    ck,
                    14,
                    "Immutable",
                    "%.*s is %s",
                    tok_len(ck, b->tok),
                    tok_text(ck, b->tok),
                    what);
            } else if (!type_fits(ck, v, pt, 0)) {
                type_error(ck, pt, v);
            }
            return TY_UNIT;
        }
        ck->scope[pl.bind].unused_stmt = 0; /* write through the reference */
        if (target == 0) {
            type_error(ck, pt, v);
        } else if (!type_fits(ck, v, target, 0)) {
            type_error(ck, target, v);
        }
        return TY_UNIT;
    }
    if (!pl.writable) {
        immutable_error(ck, &pl);
    }
    struct place vp;
    uint32_t     v = check_expr(ck, e->b, pt, 0, &vp);
    if (!type_fits(ck, v, pt, 0)) {
        type_error(ck, pt, v);
    }
    return TY_UNIT;
}

/* return e, return e from f (lang.md 2). Decision: a return in a block
 * returns from the block; from names the enclosing definition, the one
 * whose body holds the block, which is the call the block is part of. */
static uint32_t check_return(struct checker* ck, uint32_t n) {
    const struct node* e = at(ck, n);
    if (ck->frame_count == 0) {
        check_error(ck, 20, "Flow", "return outside a function");
        return TY_NEVER;
    }
    struct frame* fr = &ck->frames[ck->frame_count - 1];
    if (e->b != 0) {
        uint32_t tok = at(ck, e->b)->tok;
        if (fr->kind != FR_BLOCK) {
            check_error(ck, 16, "ReturnFrom", "not inside a block");
        } else if (ck->inst == 0 || !tok_eq(ck, tok, ck->defs[ck->gnodes[ck->inst].def].tok)) {
            check_error(
                ck,
                16,
                "ReturnFrom",
                "%.*s is not the enclosing function",
                tok_len(ck, tok),
                tok_text(ck, tok));
        }
        fr = &ck->frames[0];
    }
    uint32_t result = fr->bindings != NULL ? type_subst(ck, fr->result, fr->bindings) : fr->result;
    if (e->a == 0) {
        if (result != TY_UNIT && result != TY_ERR) {
            char buf[TYPE_STR_MAX];
            check_error(ck, 8, "Type", "expected %s, got no value", type_str(ck, result, buf));
        }
        return TY_NEVER;
    }
    struct place pl;
    uint32_t     v = check_expr(ck, e->a, ck->types[result].has_var ? 0 : result, 0, &pl);
    if (result == TY_UNIT) {
        if (v != TY_UNIT && v != TY_NEVER) {
            type_error(ck, TY_UNIT, v);
        }
        return TY_NEVER;
    }
    uint32_t saved_var_def = ck->var_def;
    ck->var_def = fr->bind_def;
    ck->conflict = 0;
    if (fr->bindings != NULL
            ? !type_unify(ck, fr->result, v, fr->bindings, 0)
            : !type_fits(ck, v, result, 0))
    {
        type_error(ck, result, v);
    } else if (fr->bindings && ck->types[result].has_var) {
        view_lent(ck, e->a, type_subst(ck, fr->result, fr->bindings), v, &pl);
    }
    ck->var_def = saved_var_def;
    return TY_NEVER;
}

/* Decision: break and continue do not leave a block that is a function
 * value; they need a loop of their own. */
static uint32_t check_jump(struct checker* ck, uint32_t n) {
    int      is_break = at(ck, n)->kind == N_BREAK;
    uint32_t base = ck->frame_count != 0 ? ck->frames[ck->frame_count - 1].loops : 0;
    if (ck->loop_count <= base) {
        check_error(ck, 20, "Flow", "%s outside a loop", is_break ? "break" : "continue");
        return TY_NEVER;
    }
    if (is_break) {
        ck->loops[ck->loop_count - 1] = 1;
    }
    return TY_NEVER;
}

/* ---- the prefix words ---------------------------------------------------- */

static uint32_t check_prefix(struct checker* ck, uint32_t n, struct place* pl) {
    const struct node* e = at(ck, n);
    char               buf[TYPE_STR_MAX];
    switch (tok_kind(ck, e->tok)) {
        case T_TRY: {
            /* Decision: try on a bool has no value, since it consumes the
             * bool (lang.md 4); try on an opt T is the T. */
            uint32_t v = check_expr(ck, e->a, 0, 0, NULL);
            if (type_scalar(ck, v) == TY_BOOL) {
                return TY_UNIT;
            }
            if (ck->types[v].kind == TY_OPT) {
                return ck->types[v].a;
            }
            if (v != TY_ERR) {
                check_error(ck, 8, "Type", "try takes a bool or opt, got %s", type_str(ck, v, buf));
            }
            return TY_ERR;
        }
        case T_REF: {
            struct place vp;
            uint32_t     v = check_expr(ck, e->a, 0, 0, &vp);
            if (v == TY_ERR) {
                return TY_ERR;
            }
            if (ck->types[v].kind == TY_REF) {
                /* ref r keeps the borrow, but is a value. Retargeting must
                 * name r so the binding and root checks both see it. */
                *pl = vp;
                pl->is_place = 0;
                return v;
            }
            if (!vp.is_place) {
                check_error(ck, 19, "Place", "ref needs a place");
                return TY_ERR;
            }
            /* Decision: a reference is read-write (lang.md 2), so it is
             * taken of a writable place: a var, a global, or through a
             * reference; a let value and a parameter are not referenced,
             * and their fields are not written. */
            if (!vp.writable) {
                immutable_error(ck, &vp);
            }
            field_write(ck, e->a, &vp);
            return type_new(ck, TY_REF, v, 0);
        }
        case T_COPY: {
            /* Decision: copy of a view is an arr of its elements, and so is
             * copy of a slice, for a program that wants to write them
             * (lang.md 3, "Slices"). */
            uint32_t v = check_expr(ck, e->a, 0, X_READ, NULL);
            if (ck->types[v].kind == TY_REF) {
                return ck->types[v].a;
            }
            if (ck->types[v].kind == TY_VIEW || ck->types[v].kind == TY_SLICE) {
                return type_new(ck, TY_ARR, ck->types[v].a, 0);
            }
            if (v != TY_ERR) {
                check_error(ck, 8, "Type", "copy takes a reference, got %s", type_str(ck, v, buf));
            }
            return TY_ERR;
        }
        case T_SPAWN: return check_start(ck, n, e->flags & NF_SPAWN_KIND);
        default:      return TY_ERR;
    }
}

/* await t, await a, b (lang.md 4): the task's result, as opt T, or bool for
 * a task without one. Decision: cancellation is a value, so await yields
 * None (false) to a canceled coroutine and Some (true) otherwise; a task
 * is awaited once, and a second await yields None too. */
static uint32_t check_await(struct checker* ck, uint32_t n) {
    uint32_t items[FN_PARAMS_MAX];
    uint32_t count = 0;
    char     buf[TYPE_STR_MAX];
    for (uint32_t a = at(ck, n)->a; a != 0; a = at(ck, a)->next) {
        uint32_t t = check_expr(ck, a, 0, 0, NULL);
        if (count == FN_PARAMS_MAX) {
            check_error(ck, 4, "Limit", "await of more than %u tasks", FN_PARAMS_MAX);
            return TY_ERR;
        }
        if (type_lendable(&ck->types[t])) {
            if (at(ck, a)->kind != N_NAME || count || at(ck, a)->next) {
                check_error(ck, 19, "Place", "await a lent binding on its own");
                return TY_ERR;
            }
            return TY_UNIT;
        }
        if (ck->types[t].kind == TY_CELL) {
            items[count++] = type_new(ck, TY_OPT, TY_INT, 0);
        } else if (ck->types[t].kind == TY_TASK) {
            uint32_t r = ck->types[t].a;
            items[count++] = r == TY_UNIT ? TY_BOOL : type_new(ck, TY_OPT, r, 0);
        } else {
            if (t != TY_ERR) {
                check_error(
                    ck,
                    8,
                    "Type",
                    "await takes a task, cell, lent Memory or lent Display, got %s",
                    type_str(ck, t, buf));
            }
            items[count++] = TY_ERR;
        }
    }
    if (count == 1) {
        return items[0];
    }
    return type_new(ck, TY_TUPLE, type_list(ck, items, count), 0);
}

/* ---- operators ----------------------------------------------------------- */

static int is_compare(uint8_t op) {
    return op == T_EQEQ || op == T_NE || op == T_LT || op == T_LE || op == T_GT || op == T_GE;
}

/* What an operand of op is expected to be where t is expected of the whole
 * or is the other operand's type: the scalar in a product or a quotient,
 * and in arithmetic a point's span, never the point (lang.md 2, "Points").
 * Decision: a literal has no type but its context's, so literals that took
 * a point's name from there could not be told from a point: "(1 + 1) + d"
 * where a point is wanted would be a point plus a span, a timeout made a
 * deadline with no point written. With the span expected, an operand of
 * arithmetic has a point's type only when it is one, and the 5 of "t + 5"
 * is five of the span. Two points are compared, so there a literal beside
 * a point is the point. */
static uint32_t beside(const struct checker* ck, uint8_t op, uint32_t t) {
    if (op == T_STAR || op == T_SLASH) {
        return type_scalar(ck, t);
    }
    if (!is_compare(op) && type_span(ck, t) != 0) {
        return type_span(ck, t);
    }
    return t;
}

/* An operator with a point on a side (lang.md 2, "Points"), the sides'
 * types l and r. A point is a place on a line and its span a distance
 * along it: two points subtract into a span and compare, a span added to a
 * point or taken from it is a point, and nothing else has a type, so that
 * a deadline is never handed a timeout nor two moments added.
 * A side that is all literal and was typed with no point in sight, as the
 * left of "(1 + 2) + t" is, is what a literal there would be: the span in
 * a sum, the point in a comparison. */
static uint32_t point_binary(struct checker* ck, uint32_t n, uint8_t op, uint32_t l, uint32_t r) {
    const struct node* e = at(ck, n);
    int                sum = op == T_PLUS || op == T_MINUS;
    int                compare = is_compare(op);
    uint32_t           p = type_span(ck, l) != 0 ? l : r;
    uint32_t           s = type_span(ck, p);
    uint32_t           lt = l;
    uint32_t           rt = r;
    if (sum || compare) {
        if (lt != p && lt == type_scalar(ck, p) && all_literal(ck, e->a)) {
            lt = sum ? s : p;
        }
        if (rt != p && rt == type_scalar(ck, p) && all_literal(ck, e->b)) {
            rt = sum ? s : p;
        }
    }
    if (compare && lt == rt) {
        return TY_BOOL;
    }
    if (op == T_MINUS && lt == rt) {
        return s; /* how far apart */
    }
    if (sum && lt == p && rt == s) {
        return p;
    }
    if (op == T_PLUS && lt == s && rt == p) {
        return p;
    }
    char a[TYPE_STR_MAX];
    char b[TYPE_STR_MAX];
    char c[TYPE_STR_MAX];
    check_error(
        ck,
        8,
        "Type",
        "%s %.*s %s has no type: a point takes its span, %s, added or taken away, and another of "
        "it taken away or compared",
        type_str(ck, lt, a),
        tok_len(ck, e->tok),
        tok_text(ck, e->tok),
        type_str(ck, rt, b),
        type_str(ck, s, c));
    return compare ? TY_BOOL : TY_ERR;
}

static uint32_t check_binary(struct checker* ck, uint32_t n, uint32_t expected) {
    const struct node* e = at(ck, n);
    uint8_t            op = tok_kind(ck, e->tok);
    char               buf[TYPE_STR_MAX];
    if (op == T_ANDAND || op == T_OROR) {
        uint32_t l = check_expr(ck, e->a, TY_BOOL, 0, NULL);
        uint32_t r = check_expr(ck, e->b, TY_BOOL, 0, NULL);
        if (!type_fits(ck, l, TY_BOOL, 0)) {
            type_error(ck, TY_BOOL, l);
        }
        if (!type_fits(ck, r, TY_BOOL, 0)) {
            type_error(ck, TY_BOOL, r);
        }
        return TY_BOOL;
    }
    int bits = op == T_AMP || op == T_BAR || op == T_CARET || op == T_SHL || op == T_SHR;
    int arith =
        bits || op == T_PLUS || op == T_MINUS || op == T_STAR || op == T_SLASH || op == T_PERCENT;
    uint32_t hint = arith ? number_hint(ck, expected) : 0;
    uint32_t l;
    uint32_t r;
    /* The literal side takes the other side's type (lang.md 2, "Lexical").
     * Decision: an operand of a product or a quotient is expected to be a
     * number of the scalar, never the named number expected of the whole or
     * found on the other side (lang.md 2, "Units"). A literal has no type
     * but its context's, so one that took a quantity's name from there, in
     * a branch, an arm or wherever a form hands its context on, could not
     * be told from the quantity: "10 / t" would pass as how many t go into
     * a Duration, and "t / (if c then 2 else 5)" be a count. With the scalar
     * expected, an operand has a named type only when it is one. */
    int      scale = op == T_STAR || op == T_SLASH;
    uint32_t want = beside(ck, op, hint);
    if (is_literal(ck, e->a) && !is_literal(ck, e->b)) {
        r = check_expr(ck, e->b, want, 0, NULL);
        l = check_expr(ck, e->a, beside(ck, op, r), 0, NULL);
    } else {
        l = check_expr(ck, e->a, want, 0, NULL);
        r = check_expr(ck, e->b, beside(ck, op, l), 0, NULL);
    }
    if (l == TY_ERR || r == TY_ERR) {
        return arith ? TY_ERR : TY_BOOL;
    }
    if (type_span(ck, l) != 0 || type_span(ck, r) != 0) {
        return point_binary(ck, n, op, l, r);
    }
    /* Decision: the bit operators take the unsigned integers alone, both
     * operands of one type as every operator's, the count of a shift too:
     * a signed value has no bits to say, and >> is so always logical. */
    uint32_t ls = type_scalar(ck, l);
    if (bits && !type_is_unsigned(ls)) {
        check_error(
            ck,
            8,
            "Type",
            "%.*s on %s: the bit operators take byte, u16, u32 and u64",
            tok_len(ck, e->tok),
            tok_text(ck, e->tok),
            type_str(ck, l, buf));
        return TY_ERR;
    }
    int ok = type_is_numeric(ls)
          || ((ls == TY_BOOL || type_is_tag_only(ck, l)) && (op == T_EQEQ || op == T_NE));
    if (!ok) {
        check_error(
            ck,
            8,
            "Type",
            "%.*s on %s",
            tok_len(ck, e->tok),
            tok_text(ck, e->tok),
            type_str(ck, l, buf));
        return arith ? TY_ERR : TY_BOOL;
    }
    /* A named number is a quantity (lang.md 2, "Units"): a number of its
     * scalar scales it and it stays what it is, two of one name divide into
     * a number, and their product has no type. */
    int ln = ck->types[l].name != 0 && type_is_numeric(ls);
    int rn = ck->types[r].name != 0 && type_is_numeric(type_scalar(ck, r));
    if (r != l) {
        if (scale && ln != rn && ls == type_scalar(ck, r)) {
            if (ln || op == T_STAR) {
                return ln ? l : r;
            }
            check_error(ck, 8, "Type", "a number / %s has no type", type_str(ck, r, buf));
            return TY_ERR;
        }
        /* A side that is all literal is the quantity the other side is, as
         * a literal there is: "(1 + 2) + k" inside a product, where the
         * sum's literals were expected to be the scalar. */
        if (!scale && ln != rn && ls == type_scalar(ck, r) && all_literal(ck, ln ? e->b : e->a)) {
            return arith ? (ln ? l : r) : TY_BOOL;
        }
        type_error(ck, l, r);
        return arith ? l : TY_BOOL;
    }
    if (scale && ln) {
        if (op == T_SLASH) {
            return ls; /* how many of one are in the other */
        }
        check_error(
            ck,
            8,
            "Type",
            "%s * %s has no type: one side is a number",
            type_str(ck, l, buf),
            type_str(ck, l, buf));
        return TY_ERR;
    }
    /* A product of literals alone is a number of no type of its own, as a
     * literal is: it is the named number its place expects, "const DAY
     * Count = 24 * 60". */
    if (scale && hint != l && type_scalar(ck, hint) == l && all_literal(ck, e->a)
        && all_literal(ck, e->b))
    {
        return hint;
    }
    /* So is any arithmetic of literals alone where a point is expected:
     * they were typed as its span, and are the point as one literal is. */
    if (arith && type_span(ck, hint) != 0 && l == type_span(ck, hint) && all_literal(ck, e->a)
        && all_literal(ck, e->b))
    {
        return hint;
    }
    return arith ? l : TY_BOOL;
}

static uint32_t check_unary(struct checker* ck, uint32_t n, uint32_t expected) {
    const struct node* e = at(ck, n);
    char               buf[TYPE_STR_MAX];
    if (tok_kind(ck, e->tok) == T_BANG) {
        uint32_t v = check_expr(ck, e->a, TY_BOOL, 0, NULL);
        if (!type_fits(ck, v, TY_BOOL, 0)) {
            type_error(ck, TY_BOOL, v);
        }
        return TY_BOOL;
    }
    if (is_literal(ck, e->a)) {
        uint32_t inner = e->a;
        int      negative = 1;
        /* Bound: a literal nests at most as deep as the parser allowed. */
        while (at(ck, inner)->kind == N_UNARY) {
            negative = !negative;
            inner = at(ck, inner)->a;
        }
        return check_literal(ck, inner, expected, negative);
    }
    uint32_t v = check_expr(ck, e->a, number_hint(ck, expected), 0, NULL);
    if (v != TY_ERR && !type_is_numeric(type_scalar(ck, v))) {
        check_error(ck, 8, "Type", "- on %s", type_str(ck, v, buf));
        return TY_ERR;
    }
    if (v != TY_ERR && type_span(ck, v) != 0 && !all_literal(ck, e->a)) {
        /* "-(1 + 2)" is a literal's number, which a point may be, as -3 is */
        check_error(ck, 8, "Type", "- on %s: a point has no opposite", type_str(ck, v, buf));
        return TY_ERR;
    }
    return v;
}

/* ---- the walk ------------------------------------------------------------ */

/* Whether n is one token as written: a name of one word, or a literal. */
static int one_token(const struct checker* ck, uint32_t n) {
    const struct node* e = at(ck, n);
    switch (e->kind) {
        case N_NAME: return e->a == 0 && !ck->u->toks[e->tok].full;
        case N_INT:
        case N_DEC:  return e->a == 0; /* a number with a unit is two tokens or more */
        case N_STR:
        case N_BOOL: return 1;
        default:     return 0;
    }
}

#define COMMA_TEXT_MAX 128u

/* Appends sep and n's token to buf, NUL-terminated; 0 when they do not fit. */
static int comma_put(
    const struct checker* ck, char* buf, uint32_t* len, const char* sep, uint32_t n) {
    const struct tok* t = &ck->u->toks[at(ck, n)->tok];
    uint32_t          s = (uint32_t)strlen(sep);
    if (*len + s + t->len + 1 > COMMA_TEXT_MAX) {
        return 0;
    }
    memcpy(buf + *len, sep, s);
    memcpy(buf + *len + s, ck->u->src + t->off, t->len);
    *len += s + t->len;
    buf[*len] = 0;
    return 1;
}

/* Values "a, b" where a statement is and nothing takes them, which only a
 * fn's two results may be (lang/parse.c parse_values). Decision: refused
 * (E013), since a comma there reads as one between arguments and is none:
 * "commit a, b" is "commit a" and b thrown away, which lost every root
 * after the first. Where the first value is a call of commit or print,
 * which take any number of arguments, and the call's words and the values
 * after the comma are a token each, the line gives the call the words
 * spell without the commas, which is then held to the builtin's own
 * rules as any call is: "commit a x" with x no root is E019, and a print
 * of more arguments than it takes E009. Elsewhere it gives the rule,
 * since one argument more may be no fix ("drop tx, rx") and a value of
 * more than a token may need parentheses as an argument ("n + 1"). */
static void comma_refused(struct checker* ck, uint32_t n) {
    char     said[COMMA_TEXT_MAX];
    char     meant[COMMA_TEXT_MAX];
    uint32_t said_len = 0;
    uint32_t meant_len = 0;
    uint32_t first = at(ck, n)->a;
    uint32_t s = at(ck, first)->kind == N_CALL ? builtin_of(ck, first) : 0;
    int      fits = s != 0 && (sys_at(s)->special == SB_COMMIT || sys_at(s)->special == SB_PRINT)
                 && at(ck, first)->b != 0 && comma_put(ck, said, &said_len, "", at(ck, first)->a)
                 && comma_put(ck, meant, &meant_len, "", at(ck, first)->a);
    for (uint32_t a = fits ? at(ck, first)->b : 0; a != 0 && fits; a = at(ck, a)->next) {
        fits = one_token(ck, a) && comma_put(ck, said, &said_len, " ", a)
            && comma_put(ck, meant, &meant_len, " ", a);
    }
    for (uint32_t a = fits ? at(ck, first)->next : 0; a != 0 && fits; a = at(ck, a)->next) {
        fits = one_token(ck, a) && comma_put(ck, said, &said_len, ", ", a)
            && comma_put(ck, meant, &meant_len, " ", a);
    }
    if (fits) {
        check_error(ck, 13, "Discarded", "%s: the comma ends the call; write %s", said, meant);
    } else {
        check_error(
            ck,
            13,
            "Discarded",
            "the values after a comma: a call's arguments are separated by spaces, "
            "statements by \";\"");
    }
}

static uint32_t check_multi(struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags) {
    uint32_t items[FN_PARAMS_MAX];
    uint32_t count = 0;
    uint32_t l = ck->types[expected].kind == TY_TUPLE ? ck->types[expected].a : 0;
    if (flags & X_STMT) {
        comma_refused(ck, n);
    }
    for (uint32_t a = at(ck, n)->a; a != 0; a = at(ck, a)->next) {
        if (count == FN_PARAMS_MAX) {
            check_error(ck, 4, "Limit", "more than %u values", FN_PARAMS_MAX);
            return TY_ERR;
        }
        uint32_t want = l != 0 ? ck->types[l].a : 0;
        /* the first value is the statement's, a call of commit or print
         * among them; the others' discard is the line above */
        items[count] = check_expr(ck, a, want, count == 0 ? flags & X_STMT : 0, NULL);
        count++;
        if (l != 0) {
            l = ck->types[l].b;
        }
    }
    /* Values that are taken hold a value each, as a let's binding does:
     * in "let p, q = if c then { note a, b; } ...", note a is a call of
     * no value, written for note a b, and the C of such a pair has a
     * member of type void; a value that never arrives, a block that
     * panics, has no C value to assign either. The line gives the rule of
     * the comma where the value is a call, which is where it misleads. */
    uint32_t a = at(ck, n)->a;
    for (uint32_t i = 0; i < count && !(flags & X_STMT); i++, a = at(ck, a)->next) {
        if (items[i] == TY_UNIT || items[i] == TY_NEVER) {
            check_error(
                ck,
                8,
                "Type",
                "value %u of %u has no value%s",
                i + 1,
                count,
                at(ck, a)->kind == N_CALL ? ": a call's arguments are separated by spaces" : "");
            return TY_ERR;
        }
    }
    return type_new(ck, TY_TUPLE, type_list(ck, items, count), 0);
}

/* Decision: at addr T is a ref T, since a place reached by address is
 * read and written through, never copied by a let. */
static uint32_t check_at(struct checker* ck, uint32_t n, struct place* pl) {
    const struct node* e = at(ck, n);
    uint32_t           addr = check_expr(ck, e->a, TY_INT, 0, NULL);
    if (!type_fits(ck, addr, TY_INT, 0)) {
        type_error(ck, TY_INT, addr);
    }
    uint32_t t = resolve_type(ck, e->b);
    pl->is_place = 1;
    pl->writable = 1;
    return type_new(ck, TY_REF, t, 0);
}

static uint32_t check_asm(struct checker* ck, uint32_t n) {
    for (uint32_t a = at(ck, n)->b; a != 0; a = at(ck, a)->next) {
        check_expr(ck, a, 0, 0, NULL);
    }
    return TY_UNIT;
}

static uint32_t check_assert(struct checker* ck, uint32_t n) {
    check_cond(ck, at(ck, n)->a); /* narrowed until the enclosing block ends */
    return TY_UNIT;
}

static uint32_t check_panic(struct checker* ck, uint32_t n) {
    uint32_t view = type_new(ck, TY_SLICE, TY_BYTE, 0); /* the message: a str */
    uint32_t m = check_expr(ck, at(ck, n)->a, view, 0, NULL);
    if (!type_fits(ck, m, view, 0)) {
        type_error(ck, view, m);
    }
    return TY_NEVER;
}

/* Whether a form passes statement position on to its branches, which then
 * report a dropped bool or opt themselves. */
static int propagates(uint8_t kind) {
    return kind == N_IF || kind == N_IFLET || kind == N_MATCH || kind == N_SELECT || kind == N_BLOCK
        || kind == N_MULTI;
}

uint32_t check_expr(
    struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags, struct place* pl) {
    struct place local;
    if (pl == NULL) {
        pl = &local;
    }
    memset(pl, 0, sizeof *pl);
    const struct node* e = at(ck, n);
    uint32_t           t;
    switch (e->kind) {
        case N_INT:
        case N_DEC:   t = e->a != 0 ? check_unit(ck, n) : check_literal(ck, n, expected, 0); break;
        case N_STR:   t = type_new(ck, TY_SLICE, TY_BYTE, 0); break; /* a str (lang.md 3) */
        case N_BOOL:  t = TY_BOOL; break;
        case N_NAME:  t = check_name(ck, n, expected, flags, pl); break;
        case N_MULTI: t = check_multi(ck, n, expected, flags); break;
        case N_FIELD: t = check_field(ck, n, pl); break;
        case N_INDEX: t = check_index(ck, n, expected, flags, pl); break;
        case N_RANGE: {
            uint32_t lo = check_expr(ck, e->a, TY_INT, 0, NULL);
            uint32_t hi = check_expr(ck, e->b, TY_INT, 0, NULL);
            if (!type_fits(ck, lo, TY_INT, 0)) {
                type_error(ck, TY_INT, lo);
            }
            if (!type_fits(ck, hi, TY_INT, 0)) {
                type_error(ck, TY_INT, hi);
            }
            t = type_new(ck, TY_RANGE, 0, 0);
            break;
        }
        case N_CALL:     t = check_call(ck, n, expected, flags); break;
        case N_CONS:     t = check_cons(ck, n, expected, flags); break;
        case N_BLOCK:    t = check_block(ck, n, expected, flags); break;
        case N_UNARY:    t = check_unary(ck, n, expected); break;
        case N_BINARY:   t = check_binary(ck, n, expected); break;
        case N_PREFIX:   t = check_prefix(ck, n, pl); break;
        case N_AWAIT:    t = check_await(ck, n); break;
        case N_AT:       t = check_at(ck, n, pl); break;
        case N_ASM:      t = check_asm(ck, n); break;
        case N_IF:
        case N_IFLET:    t = check_if(ck, n, expected, flags); break;
        case N_MATCH:    t = check_match(ck, n, expected, flags); break;
        case N_SELECT:   t = check_select(ck, n, expected, flags); break;
        case N_LOOP:
        case N_WHILE:
        case N_FOR:      t = check_loop(ck, n); break;
        case N_LET:      t = check_let(ck, n); break;
        case N_ASSIGN:   t = check_assign(ck, n); break;
        case N_RETURN:   t = check_return(ck, n); break;
        case N_BREAK:
        case N_CONTINUE: t = check_jump(ck, n); break;
        case N_ASSERT:   t = check_assert(ck, n); break;
        case N_PANIC:    t = check_panic(ck, n); break;
        default:
            check_error(ck, 8, "Type", "not an expression");
            t = TY_ERR;
            break;
    }
    if (t == TY_ERR) {
        said_elsewhere(ck);
    }
    view_lent(ck, n, expected, t, pl);
    if (!(flags & X_OBJ_PLACE) && type_contains(ck, t, TY_OBJ)) {
        check_error(ck, 19, "Place", "an owned object field cannot be copied, use moveobj");
        t = TY_ERR;
    }
    /* A bool or opt result cannot be discarded (lang.md 4), and neither can
     * a value holding a handle: nothing would drop it (Decision). */
    if ((flags & X_STMT) && !propagates(e->kind)) {
        uint32_t dropped = type_is_bool_or_opt(ck, t) || type_has_handle(ck, t) ? t : 0;
        if (ck->types[t].kind == TY_TUPLE) {
            for (uint32_t l = ck->types[t].a; l != 0 && dropped == 0; l = ck->types[l].b) {
                uint32_t m = ck->types[l].a;
                dropped = type_is_bool_or_opt(ck, m) || type_has_handle(ck, m) ? m : 0;
            }
        }
        if (dropped != 0) {
            char buf[TYPE_STR_MAX];
            check_error(ck, 13, "Discarded", "%s", type_str(ck, dropped, buf));
        }
    }
    ck->ntype[n] = (uint16_t)t;
    return t;
}
