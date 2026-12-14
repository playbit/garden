/* lang/call.c: the calls of the Garden app language (docs/lang.md section
 * 2, "Definitions" and "Expressions and statements"): a function of the
 * program, instantiated per distinct use with its type variables bound by
 * the arguments and its block parameters filled by trailing blocks; a call
 * through a fn-typed parameter; the builtins and the sys surface of
 * lang/sys.c; spawn coro and spawn cell; and construction, "Item { 1, 0 }". A type
 * written where an expression is ("channel int", "buffer Item") is read here
 * too. Decisions where lang.md leaves a rule open are marked "Decision:". */
#include <stdio.h>
#include <string.h>
#include "lang/check.h"

static const struct node* at(const struct checker* ck, uint32_t n) {
    return &ck->u->nodes[n];
}

static int is_upper(const struct checker* ck, uint32_t tok) {
    return ck->u->toks[tok].kind == T_UPPER;
}

/* ---- types written as expressions ------------------------------------- */

/* A type written where an expression is, as the argument of channel,
 * endpoint and decode, or the empty value "buffer Item": a run of name
 * atoms read with the type grammar. c is the current node of the argument
 * list. After arr or buffer the next atom is the count when it is a
 * literal or a constant and the element type when it is anything else,
 * so "channel arr Item DEPTH" is a channel of arr Item of depth DEPTH and
 * "channel arr N Item" one of arr N Item, unbuffered; lang/resolve.c
 * type_run reads the run by the same rule. A lower-case name that is no
 * type word, before a type, is read as a count that is none
 * (const_miscount): "channel arr n Item" with a local n is refused for its
 * count, and Item is still its element type. */
static uint32_t type_from_exprs(struct checker* ck, uint32_t* c);
static uint32_t type_from_word(struct checker* ck, uint32_t tok, uint32_t* c);

/* A type in parentheses where a type is written as an expression, which
 * the parser made a call (lang/parse.c parse_atom): a generic type's name
 * and its arguments, "(Pair int (opt str))", each argument one word or a
 * type in parentheses, as in a type (lang.md 2, "Types"); or, where arg
 * says it is such an argument, a type word and what it takes, "(opt str)".
 * The type is left on the node, where the hash reads it (lang/hash.c
 * put_list). lang/resolve.c paren_type walks the same nodes. */
static uint32_t paren_type(struct checker* ck, uint32_t n, int arg) {
    const struct node* e = at(ck, n);
    uint32_t           tok = at(ck, e->a)->tok;
    uint32_t           t;
    if (at(ck, e->a)->kind != N_NAME || (!arg && !is_upper(ck, tok))) {
        check_error(ck, 8, "Type", "expected a type");
        return TY_ERR;
    }
    if (!is_upper(ck, tok)) {
        uint32_t rest = e->b; /* what the word takes */
        t = type_from_word(ck, tok, &rest);
        if (rest != 0 && t != TY_ERR) {
            check_error(ck, 8, "Type", "one type stands in the parentheses");
            t = TY_ERR;
        }
        return t;
    }
    uint32_t args[FN_VARS_MAX];
    uint32_t count = 0;
    uint32_t a = e->b;
    int      failed = 0;
    /* Bound: each turn consumes an argument. */
    while (a != 0) {
        uint32_t next = at(ck, a)->next;
        uint32_t c = a;
        if (count == FN_VARS_MAX) {
            check_error(ck, 4, "Limit", "more than %u type arguments", FN_VARS_MAX);
            return TY_ERR;
        }
        uint32_t x = at(ck, a)->kind == N_CALL ? paren_type(ck, a, 1) : type_from_exprs(ck, &c);
        if (at(ck, a)->kind != N_CALL && c != next && x != TY_ERR) {
            check_error(
                ck,
                8,
                "Type",
                "a type argument is one word: write (%.*s ...) in parentheses",
                tok_len(ck, at(ck, a)->tok),
                tok_text(ck, at(ck, a)->tok));
            x = TY_ERR;
        }
        failed |= x == TY_ERR;
        args[count++] = x;
        /* what is no name was refused where it stands, and is stepped over */
        a = at(ck, a)->kind == N_CALL || c == a ? next : c;
    }
    if (failed) {
        return TY_ERR; /* an argument that failed: said */
    }
    t = resolve_type_app(ck, tok, args, count);
    ck->ntype[n] = (uint16_t)t;
    return t;
}

static uint32_t type_from_exprs(struct checker* ck, uint32_t* c) {
    uint32_t n = *c;
    if (n != 0 && at(ck, n)->kind == N_CALL) {
        *c = at(ck, n)->next;
        return paren_type(ck, n, 0);
    }
    if (n == 0 || at(ck, n)->kind != N_NAME) {
        check_error(ck, 8, "Type", "expected a type");
        return TY_ERR;
    }
    *c = at(ck, n)->next;
    return type_from_word(ck, at(ck, n)->tok, c);
}

/* The type the word at tok begins, the atoms it takes read from *c. */
static uint32_t type_from_word(struct checker* ck, uint32_t tok, uint32_t* c) {
    if (is_upper(ck, tok)) {
        return resolve_type_name(ck, tok);
    }
    if (ck->u->toks[tok].qual || names_lookup(ck, tok) != 0) {
        /* A definition named as a type word hides the word here, as one
         * named as a builtin hides the builtin: lib.buffer, and buffer
         * where a definition buffer is in sight, are that definition and
         * no type.
         * The resolver has it as a reference, so the checker must too. A
         * local of the word's name hides nothing: both passes read the
         * word (lang/resolve.c types_follow). */
        check_error(
            ck,
            5,
            "UnknownType",
            "\"%.*s\" is a definition here, not a type",
            tok_len(ck, tok),
            tok_text(ck, tok));
        return TY_ERR;
    }
    static const struct {
        const char* word;
        uint8_t     kind;
    } cons[] = {
        { "arr", TY_ARR },     { "buffer", TY_VEC },  { "view", TY_VIEW },
        { "ref", TY_REF },     { "link", TY_LINK },   { "opt", TY_OPT },
        { "wchan", TY_WCHAN }, { "rchan", TY_RCHAN }, { "packed", TY_PACKED },
        { "task", TY_TASK },   { "prog", TY_PROG },   { "obj", TY_OBJ },
        { "opened", TY_OPEN }, { "slice", TY_SLICE },
    };
    for (uint32_t i = 0; i < sizeof cons / sizeof cons[0]; i++) {
        if (!tok_is(ck, tok, cons[i].word)) {
            continue;
        }
        if ((cons[i].kind == TY_ARR || cons[i].kind == TY_VEC)
            && (const_is_count(ck, *c) || const_miscount(ck, *c)))
        {
            /* A count refused still ends at its element type, so that what
             * follows the type is read as what it is. */
            uint32_t count = const_count(ck, *c, UINT32_MAX);
            *c = at(ck, *c)->next;
            uint32_t elem = type_from_exprs(ck, c);
            if (count == 0) {
                return TY_ERR;
            }
            return type_new(ck, type_counted(cons[i].kind), elem, count);
        }
        return type_new(ck, cons[i].kind, type_from_exprs(ck, c), 0);
    }
    if (tok_is(ck, tok, "cap")) {
        uint32_t k = *c;
        if (k == 0 || at(ck, k)->kind != N_NAME) {
            check_error(
                ck,
                5,
                "UnknownType",
                "cap takes Memory, Channel, Any, Display, Input or Clipboard");
            return TY_ERR;
        }
        *c = at(ck, k)->next;
        return resolve_cap_name(ck, at(ck, k)->tok);
    }
    return resolve_type_name(ck, tok);
}

/* ---- calls --------------------------------------------------------------- */

uint32_t count_list(const struct checker* ck, uint32_t n) {
    uint32_t count = 0;
    for (; n != 0; n = at(ck, n)->next) {
        count++;
    }
    return count;
}

uint32_t count_types(const struct checker* ck, uint32_t l) {
    uint32_t count = 0;
    for (; l != 0; l = ck->types[l].b) {
        count++;
    }
    return count;
}

/* A variable of a generic type or function met with two types, or a value
 * that does not fit: said. */
static void unify_error(struct checker* ck, uint32_t pat, uint32_t t, const uint32_t* bindings) {
    if (ck->conflict != 0) {
        uint32_t k = ck->conflict - 1;
        char     x[TYPE_STR_MAX];
        char     y[TYPE_STR_MAX];
        char     v[TYPE_STR_MAX];
        type_str(ck, type_new(ck, TY_VAR, k, 0), v);
        check_error(
            ck,
            11,
            "Generic",
            "%s is %s and %s",
            v,
            type_str(ck, bindings[k], x),
            type_str(ck, ck->conflict_with, y)); /* the part of t it met, not all of t */
    } else {
        type_error(ck, type_subst(ck, pat, bindings), t);
    }
}

/* One argument against its parameter's type, which may hold the callee's
 * variables: unification binds them. */
static void check_arg(struct checker* ck, uint32_t arg, uint32_t pat, uint32_t* bindings) {
    uint32_t     ps = type_subst(ck, pat, bindings);
    struct place pl;
    if (at(ck, arg)->kind == N_BLOCK) {
        char buf[TYPE_STR_MAX];
        check_error(ck, 8, "Type", "expected %s, got a block", type_str(ck, ps, buf));
        return;
    }
    /* What is bound so far is the context a literal takes its type from;
     * a slice T, which that leaves out, reads a range (check_index). */
    uint32_t context = ck->types[ps].has_var ? 0 : ps;
    uint32_t t = check_expr(ck, arg, context, ck->types[ps].kind == TY_SLICE ? X_READ : 0, &pl);
    ck->conflict = 0;
    if (!type_unify(ck, pat, t, bindings, pl.is_place)) {
        unify_error(ck, pat, t, bindings);
        return;
    }
    /* An argument referenced implicitly at a ref parameter, or at an opt
     * ref one as its Some, is written through it (lang.md 2: "References
     * are read-write"), so it must be writable. */
    uint32_t pr = ps;
    if (ck->types[ps].kind == TY_OPT && ck->types[t].kind != TY_OPT) {
        pr = ck->types[ps].a;
    }
    if (ck->types[pr].kind == TY_REF && ck->types[t].kind != TY_REF && t != TY_ERR && !pl.writable)
    {
        immutable_error(ck, &pl);
    }
    if (ck->types[pr].kind == TY_REF && ck->types[t].kind != TY_REF && t != TY_ERR) {
        field_write(ck, &pl);
    }
    /* An array or a buffer lent at a view parameter is written through it:
     * check_expr asked that of a parameter without variables, and this asks
     * it of one with them, view T, as unification filled it. */
    if (ck->types[ps].has_var) {
        view_lent(ck, type_subst(ck, pat, bindings), t, &pl);
    }
}

/* A block filling a fn-typed parameter (lang.md 2: a trailing block is a
 * function value that cannot escape). Checked here, in the scope it is
 * written in, with its parameters typed by the fn type; its calls are the
 * block's own edges in the call graph. Decision: a block with no names
 * binds "it" when the fn type has one parameter, as in "filter xs { it > 0;
 * }"; otherwise it names as many as the fn type has. */
static uint32_t check_block_arg(
    struct checker* ck, uint32_t block, uint32_t pat, uint32_t* bindings, uint32_t bind_def) {
    const struct node* b = at(ck, block);
    uint32_t           fn = type_subst(ck, pat, bindings);
    uint32_t           params = ck->types[fn].a;
    uint32_t           nparams = count_types(ck, params);
    uint32_t           nnames = count_list(ck, b->a);
    if (ck->types[params].has_var) {
        char buf[TYPE_STR_MAX];
        check_error(ck, 11, "Generic", "%s is not known before the block", type_str(ck, fn, buf));
        return 0;
    }
    if (nnames == 0 && nparams == 1) {
        nnames = 1;
    } else if (nnames != nparams) {
        check_error(ck, 9, "Arity", "the block takes %u names, got %u", nparams, nnames);
        return 0;
    }
    uint32_t mark = ck->scope_len;
    uint32_t l = params;
    if (b->a == 0 && nparams == 1) {
        scope_bind_word(ck, B_LET, "it", ck->types[l].a);
    } else {
        for (uint32_t p = b->a; p != 0; p = at(ck, p)->next, l = ck->types[l].b) {
            scope_bind(ck, B_LET, at(ck, p)->tok, ck->types[l].a, 0);
        }
    }
    uint32_t saved_gnode = ck->gnode;
    uint32_t g = block_gnode(ck, block, saved_gnode);
    ck->gnode = g;
    struct frame* fr = &ck->frames[ck->frame_count++];
    fr->kind = FR_BLOCK;
    fr->result = type_results(ck, ck->types[pat].b);
    fr->bindings = bindings;
    fr->bind_def = bind_def;
    fr->loops = ck->loop_count;
    uint32_t result = type_results(ck, ck->types[fn].b);
    uint32_t t;
    if (result == TY_UNIT) {
        t = check_stmts(ck, block, 0, X_STMT, NULL);
    } else {
        struct place pl = { 0 };
        t = check_stmts(ck, block, ck->types[result].has_var ? 0 : result, 0, &pl);
        ck->conflict = 0;
        if (!type_unify(ck, fr->result, t, bindings, 0)) {
            type_error(ck, type_subst(ck, fr->result, bindings), t);
        } else if (ck->types[result].has_var) {
            view_lent(ck, type_subst(ck, fr->result, bindings), t, &pl);
        }
    }
    ck->frame_count--;
    ck->gnode = saved_gnode;
    scope_pop(ck, mark);
    return g;
}

/* The arguments of a call against the parameters of sig: values first,
 * then the blocks, so that a block's parameter types are bound by the
 * arguments before it. blocks collects the block nodes for the instance
 * key; NULL where the callee cannot take one. Returns whether every
 * argument fit. */
static int check_args(
    struct checker* ck,
    uint32_t        args,
    uint32_t        sig,
    uint32_t*       bindings,
    uint32_t*       blocks,
    uint32_t*       nblocks,
    uint32_t        name,
    uint32_t        bind_def) {
    uint32_t params = ck->types[sig].a;
    uint32_t np = count_types(ck, params);
    uint32_t na = count_list(ck, args);
    uint32_t errors = ck->errors;
    if (np != na) {
        check_error(
            ck,
            9,
            "Arity",
            "%.*s takes %u arguments, got %u",
            tok_len(ck, name),
            tok_text(ck, name),
            np,
            na);
        return 0;
    }
    uint32_t a = args;
    for (uint32_t l = params; l != 0; l = ck->types[l].b, a = at(ck, a)->next) {
        if (ck->types[ck->types[l].a].kind != TY_FN) {
            check_arg(ck, a, ck->types[l].a, bindings);
        }
    }
    a = args;
    for (uint32_t l = params; l != 0; l = ck->types[l].b, a = at(ck, a)->next) {
        uint32_t pt = ck->types[l].a;
        if (ck->types[pt].kind != TY_FN) {
            continue;
        }
        if (at(ck, a)->kind != N_BLOCK) {
            char buf[TYPE_STR_MAX];
            check_error(ck, 8, "Type", "expected a block for %s", type_str(ck, pt, buf));
            continue;
        }
        if (blocks == NULL) {
            /* Decision: a fn-typed parameter is only called, never passed
             * on, until a caller needs that. */
            check_error(ck, 15, "Escape", "a block's parameter is a value, not a block");
            continue;
        }
        if (*nblocks == FN_BLOCKS_MAX) {
            check_error(ck, 4, "Limit", "more than %u block parameters", FN_BLOCKS_MAX);
            continue;
        }
        blocks[(*nblocks)++] = check_block_arg(ck, a, pt, bindings, bind_def);
    }
    return ck->errors == errors;
}

/* The result of a call once its arguments bound the variables: an unbound
 * one may still be bound by what the call's context expects. */
static uint32_t call_result(
    struct checker* ck, uint32_t sig, uint32_t* bindings, uint32_t expected, uint32_t name) {
    uint32_t result = type_results(ck, ck->types[sig].b);
    uint32_t r = type_subst(ck, result, bindings);
    if (ck->types[r].has_var && expected != 0) {
        ck->conflict = 0;
        type_unify(
            ck,
            result,
            ck->types[expected].kind == TY_INT_OPERAND ? ck->types[expected].a : expected,
            bindings,
            0);
        r = type_subst(ck, result, bindings);
    }
    if (ck->types[r].has_var) {
        check_error(
            ck,
            11,
            "Generic",
            "the result of %.*s is not determined by the arguments",
            tok_len(ck, name),
            tok_text(ck, name));
        return TY_ERR;
    }
    return r;
}

/* A call of a function of the program: its instance for these bindings and
 * blocks, and an edge to it, marked when spawn coro starts it (the callee runs as a
 * coroutine root, lang/stacks.c). spawn adds no edge, since the function
 * runs in another cell. The instance is kept on the call node for the
 * stacks pass. start is 0 for a call, 1 for spawn coro, 2 for spawn cell. */
static uint32_t call_fn(
    struct checker* ck, uint32_t n, uint32_t d, uint32_t args, uint32_t expected, int start) {
    uint32_t sig = fn_sig(ck, d);
    if (sig == TY_ERR) {
        for (uint32_t a = args; a != 0; a = at(ck, a)->next) {
            if (at(ck, a)->kind != N_BLOCK) {
                check_expr(ck, a, 0, 0, NULL);
            }
        }
        return TY_ERR;
    }
    uint32_t bindings[FN_VARS_MAX] = { 0 };
    uint32_t blocks[FN_BLOCKS_MAX] = { 0 };
    uint32_t nblocks = 0;
    uint32_t name = ck->defs[d].tok;
    uint32_t saved_var_def = ck->var_def;
    ck->var_def = d;
    int      ok = check_args(ck, args, sig, bindings, blocks, &nblocks, name, d);
    uint32_t r = call_result(ck, sig, bindings, expected, name);
    ck->var_def = saved_var_def;
    for (uint32_t k = 0; k < ck->defs[d].nvars; k++) {
        if (bindings[k] == 0 || bindings[k] == TY_ERR) {
            ok = 0; /* reported: nothing to instantiate */
        }
    }
    if (!ok) {
        return r;
    }
    uint32_t g = instance_get(ck, d, bindings, blocks, nblocks);
    ck->ninst[n] = (uint16_t)g;
    if (start != 2) {
        edge_add(ck, ck->gnode, g, start == 1);
    } else {
        spawn_add(ck, ck->gnode, g);
    }
    if (g != 0 && ck->gnode == 0 && ck->def != 0 && ck->defs[ck->def].kind == D_GLOBAL
        && ck->gnodes[g].init == 0)
    {
        ck->gnodes[g].init = ck->def; /* a call no edge records: every cell runs it */
    }
    return r;
}

/* A call through a fn-typed parameter: the block bound to it in this
 * instance is what runs, so the edge goes to the block. */
static uint32_t call_param(struct checker* ck, uint32_t b, uint32_t args, uint32_t name) {
    uint32_t sig = ck->scope[b].type;
    uint32_t none[FN_VARS_MAX] = { 0 };
    check_args(ck, args, sig, none, NULL, NULL, name, 0);
    if (ck->scope[b].node != 0) {
        edge_add(ck, ck->gnode, ck->scope[b].node, 0);
    }
    return type_results(ck, ck->types[sig].b);
}

/* Decision: print takes numbers, bools and bytes (anything a str takes),
 * each argument on its own. */
static int is_printable(struct checker* ck, uint32_t t) {
    uint32_t through = type_scalar(ck, type_through(ck, t));
    return type_is_numeric(through) || through == TY_BOOL
        || type_fits(ck, t, type_new(ck, TY_SLICE, TY_BYTE, 0), 0);
}

uint32_t str_literal_tok(struct checker* ck, uint32_t n) {
    const struct node* e = at(ck, n);
    if (e->kind == N_STR) {
        return e->tok;
    }
    if (e->kind != N_NAME || ck->u->toks[e->tok].kind != T_UPPER) {
        return 0;
    }
    uint32_t d = names_lookup(ck, e->tok);
    if (d == 0 || ck->defs[d].kind != D_CONST || ck->types[ck->defs[d].type].kind != TY_SLICE) {
        return 0;
    }
    const struct node* v = at(ck, (uint32_t)ck->defs[d].value);
    return v->kind == N_STR ? v->tok : 0; /* its literal; a blob's bytes are not the compiler's */
}

/* A print whose arguments are all such literals, which is one write of
 * their one literal (xprint). */
int print_is_literal(struct checker* ck, uint32_t args) {
    if (args == 0) {
        return 0;
    }
    for (uint32_t a = args; a != 0; a = at(ck, a)->next) {
        if (!str_literal_tok(ck, a)) {
            return 0;
        }
    }
    return 1;
}

/* The prelude printer for a numeric width class or a bool. Other
 * printable values are coerced to a byte view for printbytes. */
const char* print_fn(uint32_t through) {
    switch (through) {
        case TY_INT:
        case TY_I8:
        case TY_I16:
        case TY_I32:   return "printint";
        case TY_BYTE:
        case TY_U16:
        case TY_U32:
        case TY_U64:   return "printuint";
        case TY_FLOAT:
        case TY_F32:   return "printfloat";
        case TY_BOOL:  return "printbool";
        default:       return NULL;
    }
}

/* These calls have no syntax nodes. Record them in the same lexical instance
 * as an explicit call, including calls in a global initializer. */
static void print_edge(struct checker* ck, const char* name) {
    uint32_t d = names_find(ck, NS_ROOT, name, (uint32_t)strlen(name));
    if (d == 0 || ck->defs[d].kind != D_FN)
        return; /* emission diagnoses a missing printer */
    check_def(ck, d);
    uint32_t none[FN_VARS_MAX] = { 0 };
    uint32_t g = instance_get(ck, d, none, NULL, 0);
    edge_add(ck, ck->gnode, g, 0);
    if (g && !ck->gnode && ck->def && ck->defs[ck->def].kind == D_GLOBAL && !ck->gnodes[g].init)
        ck->gnodes[g].init = ck->def;
}

/* The gift of sendraw is a Memory capability, which crosses as a READ clone
 * (lang.md 2, "The ABI, generated"), a channel's sending handle, which
 * moves as in a typed message and whose record follows it (lang.md 4), or
 * None. Decision: the sending handle alone, where a C peer's protocol
 * answers: the message brings the place its answer goes to, and the
 * receiver takes it as the opt wchan T field of the message's type. A
 * receiving handle has no caller. A channel end is passed bare, since an
 * opt of one is no opt cap Any (lang/types.c opt_keeps). */
static void check_gift(struct checker* ck, uint32_t args) {
    uint32_t g = args;
    for (uint32_t i = 0; i < 2 && g != 0; i++) {
        g = at(ck, g)->next;
    }
    if (g == 0 || (at(ck, g)->kind == N_NAME && tok_is(ck, at(ck, g)->tok, "None"))) {
        return;
    }
    uint32_t t = ck->ntype[g];
    if (ck->types[t].kind == TY_OPT) {
        t = ck->types[t].a;
    }
    if (ck->types[t].kind == TY_WCHAN) {
        return;
    }
    if (ck->types[t].kind != TY_CAP || ck->types[t].a != CAP_MEMORY) {
        char buf[TYPE_STR_MAX];
        check_error(
            ck,
            8,
            "Type",
            "sendraw's gift is a Memory capability or a channel's sending handle, got %s",
            type_str(ck, t, buf));
    }
}

/* A scalar's name as a function is the checked conversion to it (lang.md 2):
 * int e, u32 e, float e. Decision: the name rather than a word like "as",
 * since it reads as Go's uint32(x) and costs no keyword; the value must be
 * in range after truncation or the cell ends. An integer target types
 * integer literals and leaves decimal literals floating point. */
static uint32_t check_conv(struct checker* ck, uint32_t name, uint32_t args) {
    uint32_t to = resolve_type_name(ck, name);
    char     buf[TYPE_STR_MAX];
    if (count_list(ck, args) != 1) {
        check_error(
            ck,
            9,
            "Arity",
            "%.*s takes 1 argument, got %u",
            tok_len(ck, name),
            tok_text(ck, name),
            count_list(ck, args));
        return TY_ERR;
    }
    uint32_t hint = type_is_integer(to) ? type_new(ck, TY_INT_OPERAND, to, 0) : to;
    uint32_t from = check_expr(ck, args, hint, 0, NULL);
    if (from == TY_ERR || to == TY_ERR) {
        return TY_ERR;
    }
    if (to == type_enum_tag(ck, from)) {
        return to;
    }
    if (!type_is_numeric(type_scalar(ck, from))) {
        check_error(
            ck,
            8,
            "Type",
            "%.*s takes a number, got %s",
            tok_len(ck, name),
            tok_text(ck, name),
            type_str(ck, from, buf));
        return TY_ERR;
    }
    return to;
}

/* std.atomic.store, add, swap and cas take an integer, which
 * the processor reads and writes whole (lang.md 2, "Atomics"): the value
 * after the bytes and the offset gives the type. A reference to one is
 * refused, since its type is the width the emitter writes. */
static void check_atomic(struct checker* ck, const char* name, uint32_t args) {
    uint32_t v = args;
    for (int i = 0; i < 2 && v != 0; i++) {
        v = at(ck, v)->next;
    }
    uint32_t t = v != 0 ? ck->ntype[v] : TY_ERR;
    char     buf[TYPE_STR_MAX];
    if (t != TY_ERR && !type_is_integer(type_scalar(ck, t))) {
        check_error(ck, 8, "Type", "%s takes an integer, got %s", name, type_str(ck, t, buf));
    }
}

/* load T bytes off -> T: a number of type T read from the bytes at off
 * (lang.md 2). Decision: load takes a number type, since a record read
 * from bytes is decoded, which verifies it, and a number needs no check.
 * std.atomic.load T bytes off is the same read, atomic: T an integer type. */
static uint32_t check_load(struct checker* ck, const char* name, uint32_t args) {
    uint32_t c = args;
    uint32_t t = type_from_exprs(ck, &c);
    uint32_t view = type_new(ck, TY_SLICE, TY_BYTE, 0); /* read, never written: a str */
    int      atomic = strcmp(name, "std.atomic.load") == 0;
    char     buf[TYPE_STR_MAX];
    if (t != TY_ERR && atomic && !type_is_integer(type_scalar(ck, t))) {
        check_error(ck, 8, "Type", "%s takes an integer type, got %s", name, type_str(ck, t, buf));
        t = TY_ERR;
    } else if (t != TY_ERR && !type_is_numeric(type_scalar(ck, t))) {
        check_error(ck, 8, "Type", "load takes a number type, got %s", type_str(ck, t, buf));
        t = TY_ERR;
    }
    if (c == 0 || at(ck, c)->next == 0) {
        check_error(ck, 9, "Arity", "%s takes a type, the bytes and an offset", name);
        return TY_ERR;
    }
    uint32_t bt = check_expr(ck, c, view, 0, NULL);
    if (!type_fits(ck, bt, view, 0)) {
        type_error(ck, view, bt);
    }
    c = at(ck, c)->next;
    uint32_t ot = check_expr(ck, c, TY_INT, 0, NULL);
    if (!type_fits(ck, ot, TY_INT, 0)) {
        type_error(ck, TY_INT, ot);
    }
    if (at(ck, c)->next != 0) {
        check_error(ck, 9, "Arity", "%s has too many arguments", name);
    }
    return t;
}

/* ---- endpoint T and prog f ------------------------------------------------- */

/* The token of a type variable of d that the type endpoint call n reads
 * names: a letter of d's signature, which only an instance binds, and no
 * definition's name; 0 for none. d's signature is resolved. */
static uint32_t endpoint_var(const struct checker* ck, uint32_t n, uint32_t d) {
    const struct def* def = &ck->defs[d];
    if (def->kind != D_FN) {
        return 0;
    }
    for (uint32_t a = at(ck, n)->b; a != 0; a = at(ck, a)->next) {
        const struct node* e = at(ck, a);
        if (e->kind != N_NAME || e->a != 0 || !is_upper(ck, e->tok) || ck->u->toks[e->tok].full
            || ck->u->tok_def[e->tok] != 0)
        {
            continue;
        }
        for (uint32_t k = 0; k < def->nvars; k++) {
            if (tok_eq(ck, def->vars[k], e->tok)) {
                return e->tok;
            }
        }
    }
    return 0;
}

/* endpoint T: the cell's boot channel typed, its two handles, the wchan
 * first (lang.md 4): what the cell sends to its peer and what it receives
 * from it. The type is kept on the node once read, where the check of the
 * call finds it: prog_boot reads it before the function it stands in is
 * checked, and what is wrong with it is said once (Decision). A type that
 * names a type variable is read again in each instance, which binds it. */
static uint32_t endpoint_type(struct checker* ck, uint32_t n) {
    if (ck->ntype[n] != 0 && endpoint_var(ck, n, ck->def) == 0) {
        return ck->ntype[n];
    }
    uint32_t c = at(ck, n)->b;
    uint32_t t = type_from_exprs(ck, &c);
    uint32_t r = TY_ERR;
    if (c != 0) {
        check_error(ck, 9, "Arity", "endpoint has too many arguments");
    }
    if (t != TY_ERR) {
        uint32_t handles[2];
        handles[0] = type_new(ck, TY_WCHAN, t, 0);
        handles[1] = type_new(ck, TY_RCHAN, t, 0);
        r = type_new(ck, TY_TUPLE, type_list(ck, handles, 2), 0);
    }
    ck->ntype[n] = (uint16_t)r;
    return r;
}

/* The builtin named by a resolved call head, including a device declaration. */
uint32_t builtin_of(const struct checker* ck, uint32_t n) {
    const struct node* h = at(ck, at(ck, n)->a);
    const struct unit* u = ck->u;
    if (h->kind != N_NAME || u->toks[h->tok].kind != T_LOWER || u->tok_local[h->tok])
        return 0;
    uint32_t d = u->tok_def[h->tok];
    if (d && d != UINT32_MAX)
        return ck->defs[d].builtin;
    if (h->a || u->toks[h->tok].full || d == UINT32_MAX) {
        return 0;
    }
    return sys_lookup(tok_text(ck, h->tok), u->toks[h->tok].len);
}

/* What prog_boot carries through its walk of the program rooted at f. */
struct boot {
    uint32_t f;
    uint32_t def; /* where the prog stands, for its messages */
    uint32_t stmt;
    uint32_t type;     /* the first endpoint's T, names intact; 0 before one */
    uint32_t in;       /* the definition that endpoint stands in */
    uint32_t queued;   /* the definitions in ck->boot_queue */
    int      required; /* a prog expression requires a concrete, unique boot type */
    int      failed;
};

/* d queued, when the walk has not met it. */
static void boot_visit(struct checker* ck, struct boot* b, uint32_t d) {
    if (ck->defs[d].kind == D_VARIANT) {
        d = ck->defs[d].owner;
    }
    if (ck->defs[d].boot_seen == b->f) {
        return;
    }
    ck->defs[d].boot_seen = b->f;
    ck->boot_queue[b->queued++] = d; /* bounded by DEFS_MAX: each definition once */
}

/* The endpoint call n, in d at its statement stmt: its T, read in d as d's
 * check reads it, the first one found or the same type as that one. */
static void boot_endpoint(
    struct checker* ck, struct boot* b, uint32_t n, uint32_t d, uint32_t stmt) {
    char name[DEF_STR_MAX];
    char in[DEF_STR_MAX];
    if (ck->defs[d].kind == D_FN && fn_sig(ck, d) == TY_ERR) {
        b->failed = 1; /* said at d's signature */
        return;
    }
    uint32_t var = endpoint_var(ck, n, d);
    if (var != 0) {
        b->failed = 1;
        if (!b->required)
            return;
        check_error(
            ck,
            11,
            "Generic",
            "prog %s: the boot channel's messages in %s name %.*s, a type variable",
            def_str(ck, b->f, name),
            def_str(ck, d, in),
            tok_len(ck, var),
            tok_text(ck, var));
        return;
    }
    uint32_t inst = ck->inst;
    uint32_t sigfn = ck->sigfn;
    ck->def = d;
    ck->stmt = stmt;
    ck->inst = 0;
    ck->sigfn = 0;
    uint32_t t = endpoint_type(ck, n);
    ck->def = b->def;
    ck->stmt = b->stmt;
    ck->inst = inst;
    ck->sigfn = sigfn;
    if (t == TY_ERR) {
        b->failed = 1; /* said at the endpoint */
        return;
    }
    uint32_t msg = ck->types[ck->types[ck->types[t].a].a].a; /* the tuple's wchan's element */
    if (b->type == 0) {
        b->type = msg;
        b->in = d;
    } else if (msg != b->type) {
        b->failed = 1;
        if (!b->required)
            return;
        char x[TYPE_STR_MAX];
        char y[TYPE_STR_MAX];
        char first[DEF_STR_MAX];
        check_error(
            ck,
            8,
            "Type",
            "prog %s: the boot channel's messages are %s in %s and %s in %s",
            def_str(ck, b->f, name),
            type_str(ck, b->type, x),
            def_str(ck, b->in, first),
            type_str(ck, msg, y),
            def_str(ck, d, in));
    }
}

static void boot_list(struct checker* ck, struct boot* b, uint32_t n, uint32_t d, uint32_t stmt);

/* The node n of d at its statement stmt: a reference queued, an endpoint
 * read, and the nodes under it, but for a prog's argument, which is
 * another program's root. Bounded recursion: as deep as the tree the
 * parser bounded. */
static void boot_node(struct checker* ck, struct boot* b, uint32_t n, uint32_t d, uint32_t stmt) {
    const struct node* e = at(ck, n);
    if (e->kind == N_USE)
        return;
    if (ck->u->ref_ns[n] != 0) {
        boot_visit(ck, b, ck->u->tok_def[e->tok]);
    }
    uint32_t s = e->kind == N_CALL ? builtin_of(ck, n) : 0;
    if (s != 0 && sys_at(s)->special == SB_PROG) {
        return;
    }
    if (s != 0 && sys_at(s)->special == SB_ENDPOINT) {
        boot_endpoint(ck, b, n, d, stmt);
        return;
    }
    boot_list(ck, b, e->a, d, stmt);
    if (e->kind != N_PARAM) /* A field's "in" name is a token, not a node. */
        boot_list(ck, b, e->b, d, stmt);
    boot_list(ck, b, e->c, d, stmt);
}

static void boot_list(struct checker* ck, struct boot* b, uint32_t n, uint32_t d, uint32_t stmt) {
    for (; n != 0 && !b->failed; n = at(ck, n)->next) {
        boot_node(ck, b, n, d, stmt);
    }
}

/* What the definition d refers to and the endpoints it reads, each at the
 * statement the checker counts it in: a function's outermost block
 * numbers them from 1, a body that is one expression and a value are 1. */
static void boot_def(struct checker* ck, struct boot* b, uint32_t d) {
    const struct node* n = at(ck, ck->defs[d].node);
    uint32_t           stmt = 1;
    switch (n->kind) {
        case N_FN:
            boot_list(ck, b, n->a, d, 0);
            boot_list(ck, b, n->b, d, 0);
            if (n->c == 0 || at(ck, n->c)->kind != N_BLOCK) {
                boot_list(ck, b, n->c, d, 1);
                break;
            }
            for (uint32_t s = at(ck, n->c)->b; s != 0 && !b->failed; s = at(ck, s)->next) {
                boot_node(ck, b, s, d, stmt++);
            }
            break;
        case N_GLOBAL:
        case N_CONST:
            boot_list(ck, b, n->a, d, 0);
            boot_list(ck, b, n->b, d, 1);
            boot_list(ck, b, n->c, d, 0);
            break;
        case N_TYPE:
        case N_PERSIST: boot_list(ck, b, n->a, d, 0); break;
        default:        break;
    }
}

/* The boot type of the program rooted at f, names intact: the T of every
 * endpoint T in what f reaches by reference (lang/resolve.c: calls, spawn coro,
 * spawn, globals and their initializers, constants, types), and not
 * through a prog, whose program is another's (docs/source.md 11). None is
 * arr byte, what a C binary is to the checker; two different types are
 * refused, as the emitter refuses them in one program (lang/cmsg.c
 * xendpoint), and so is one that names a type variable, which no program
 * has. A prog expression requires this type where it stands. A separately
 * built entry with no such type can still run, but cannot be enrolled.
 * Decision: read from the resolver's tables after program_reach, each
 * reference a node the resolver marked (unit.ref_ns), which a local does
 * not hide; a walk of the definitions reached, each once (struct def,
 * boot_seen), in a queue of the checker's, so nothing is allocated and
 * the resolver keeps no table for it. The printers print expands to, which
 * the resolver adds with no reference (reach_printers), are not followed:
 * they are the prelude's, and write to the console.
 * Messages are said where the prog stands, once, since the type is kept:
 * the endpoint's own in its function. */
uint32_t prog_boot(struct checker* ck, uint32_t f, int required) {
    struct def* def = &ck->defs[f];
    struct boot b;
    if (def->boot != 0) {
        return def->boot;
    }
    memset(&b, 0, sizeof b);
    b.f = f;
    b.required = required;
    b.def = ck->def;
    b.stmt = ck->stmt;
    boot_visit(ck, &b, f);
    for (uint32_t i = 0; i < b.queued && !b.failed; i++) {
        boot_def(ck, &b, ck->boot_queue[i]);
    }
    def->boot = b.failed ? TY_ERR : b.type != 0 ? b.type : type_new(ck, TY_ARR, TY_BYTE, 0);
    return def->boot;
}

/* What a definition that is no function is, for a message. */
static const char* def_kind_word(uint8_t kind) {
    switch (kind) {
        case D_TYPE:    return "a type";
        case D_GLOBAL:  return "a global";
        case D_PERSIST: return "a persistent root";
        case D_CONST:   return "a constant";
        case D_VARIANT: return "a variant";
        default:        return "no function";
    }
}

/* The function prog's one argument names as a call's head is named, or 0,
 * said, when it names none. */
static uint32_t prog_fn(struct checker* ck, uint32_t args) {
    if (count_list(ck, args) != 1) {
        check_error(ck, 9, "Arity", "prog takes 1 argument, got %u", count_list(ck, args));
        return 0;
    }
    const struct node* a = at(ck, args);
    if (a->kind != N_NAME) {
        check_error(ck, 8, "Type", "prog takes a function by its name");
        return 0;
    }
    int         len = tok_len(ck, a->tok);
    const char* text = tok_text(ck, a->tok);
    uint32_t    f = names_lookup(ck, a->tok);
    if (scope_find(ck, a->tok) != 0) {
        check_error(ck, 8, "Type", "prog takes a function, and %.*s is a local", len, text);
    } else if ((f == 0 && sys_lookup(text, ck->u->toks[a->tok].len) != 0) || ck->defs[f].builtin) {
        check_error(
            ck, 8, "Type", "prog takes a function of the tree, and %.*s is a builtin", len, text);
    } else if (f == 0) {
        check_unresolved(ck, pending_name(ck, a->tok), "%.*s", len, text);
    } else if (ck->defs[f].kind != D_FN) {
        check_error(
            ck,
            8,
            "Type",
            "prog takes a function, and %.*s is %s",
            len,
            text,
            def_kind_word(ck->defs[f].kind));
    } else {
        return f;
    }
    return 0;
}

/* prog f: the code hash of the program rooted at f, of the type prog T, T
 * what the program speaks on its boot endpoint (docs/source.md 8, 11). f
 * is a function of the tree with no parameters, since a start gives a
 * program its boot endpoint alone, and no template, which has no code
 * hash. Its instance is kept on the node for the hash (lang/hash.c), with
 * no edge to it: the program runs in a cell of its own, and one that
 * names itself is no recursion. A result or no body is a program's root
 * that a build refuses, which the tree's check says of f as a program
 * (lang/run.c run_tree). */
static uint32_t check_prog(struct checker* ck, uint32_t n, uint32_t args) {
    char     name[DEF_STR_MAX];
    uint32_t f = prog_fn(ck, args);
    uint32_t sig = f != 0 ? fn_sig(ck, f) : TY_ERR;
    if (sig == TY_ERR) {
        return TY_ERR; /* said, at the prog or at f */
    }
    uint32_t params = count_types(ck, ck->types[sig].a);
    int      blocks = 0;
    for (uint32_t l = ck->types[sig].a; l != 0; l = ck->types[l].b) {
        blocks |= ck->types[ck->types[l].a].kind == TY_FN;
    }
    if (ck->defs[f].nvars != 0 || blocks) {
        check_error(
            ck,
            11,
            "Generic",
            "prog %s: a function with type variables or block parameters has no code hash",
            def_str(ck, f, name));
        return TY_ERR;
    }
    if (params != 0) {
        check_error(
            ck,
            9,
            "Arity",
            "prog %s: a program takes no parameters, got %u",
            def_str(ck, f, name),
            params);
        return TY_ERR;
    }
    uint32_t none[FN_VARS_MAX] = { 0 };
    uint32_t boot = prog_boot(ck, f, 1);
    if (!ck->executable)
        ck->ninst[n] = (uint16_t)instance_get(ck, f, none, NULL, 0);
    if (boot == TY_ERR) {
        return TY_ERR;
    }
    uint32_t t = type_new(ck, TY_PROG, boot, 0);
    return ck->structural ? type_plain(ck, t) : t; /* a check again, after check_structural */
}

static uint32_t call_builtin(
    struct checker* ck, uint32_t s, uint32_t n, uint32_t expected, uint32_t flags) {
    const struct builtin* bi = sys_at(s);
    uint32_t              args = at(ck, n)->b;
    uint32_t              name = at(ck, at(ck, n)->a)->tok;
    char                  buf[TYPE_STR_MAX];
    switch (bi->special) {
        case SB_ERASEBYTES:
        case SB_NONE:       {
            if (ck->sys_sig[s - 1] == TY_ERR) {
                return TY_ERR; /* monotime without its MonoTime: said (lang/sys.c) */
            }
            /* The prelude declares the byte form. With a type before the
             * same handle argument, only the result changes. */
            uint32_t mapped = 0;
            if (!strcmp(bi->name, "map") && args && at(ck, args)->next) {
                uint32_t t = type_from_exprs(ck, &args);
                if (t == TY_ERR)
                    return TY_ERR;
                mapped = ck->types[t].kind == TY_SLICE
                           ? t
                           : type_new(ck, TY_OPT, type_new(ck, TY_VIEW, t, 0), 0);
            }
            uint32_t bindings[FN_VARS_MAX] = { 0 };
            uint32_t saved_var_def = ck->var_def;
            ck->var_def = 0;
            int      ok = check_args(ck, args, ck->sys_sig[s - 1], bindings, NULL, NULL, name, 0);
            uint32_t r = call_result(ck, ck->sys_sig[s - 1], bindings, expected, name);
            ck->var_def = saved_var_def;
            if (ok && strcmp(bi->name, "sendraw") == 0) {
                check_gift(ck, args);
            }
            if (ok && strncmp(bi->name, "std.atomic.", 11) == 0
                && strcmp(bi->name, "std.atomic.fence") != 0)
            {
                check_atomic(ck, bi->name, args);
            }
            if (strncmp(bi->name, "record", 6) == 0) {
                ck->raw_store = 1;
                persist_named(ck, 0, 1);
            }
            return mapped ? mapped : r;
        }
        case SB_LOAD: return check_load(ck, bi->name, args);
        case SB_CONV: return check_conv(ck, name, args);
        case SB_PRINT:
            if (!(flags & X_STMT)) {
                check_error(ck, 8, "Type", "print is a statement");
            }
            if (count_list(ck, args) > PRINT_ARGS_MAX) {
                /* the emitter holds them in a table (lang/ccall.c xprint) */
                check_error(
                    ck,
                    9,
                    "Arity",
                    "print takes at most %u arguments, got %u",
                    PRINT_ARGS_MAX,
                    count_list(ck, args));
                return TY_UNIT;
            }
            for (uint32_t a = args; a != 0; a = at(ck, a)->next) {
                uint32_t t = check_expr(ck, a, 0, X_READ, NULL);
                if (t != TY_ERR && !is_printable(ck, t)) {
                    check_error(ck, 8, "Type", "cannot print %s", type_str(ck, t, buf));
                }
            }
            if (!print_is_literal(ck, args)) {
                for (uint32_t a = args; a != 0; a = at(ck, a)->next) {
                    uint32_t    t = type_through(ck, ck->ntype[a]);
                    const char* fn = print_fn(type_scalar(ck, t));
                    print_edge(ck, fn ? fn : "printbytes");
                }
                print_edge(ck, "printflush");
            }
            return TY_UNIT;
        case SB_PUSH:
        case SB_TRIM: {
            uint32_t want = bi->special == SB_PUSH ? 2 : 1;
            if (count_list(ck, args) != want) {
                check_error(
                    ck,
                    9,
                    "Arity",
                    "%s takes %u arguments, got %u",
                    bi->name,
                    want,
                    count_list(ck, args));
                return TY_ERR;
            }
            struct place pl;
            uint32_t     xs = check_expr(ck, args, 0, 0, &pl);
            uint32_t     through = type_through(ck, xs);
            if (xs == TY_ERR) {
                return TY_ERR;
            }
            if (ck->types[through].kind != TY_VEC && ck->types[through].kind != TY_BOUND) {
                check_error(
                    ck, 8, "Type", "%s needs a buffer, got %s", bi->name, type_str(ck, xs, buf));
                return TY_ERR;
            }
            if (through == xs && !pl.writable) {
                immutable_error(ck, &pl);
            }
            field_write(ck, &pl);
            if (bi->special == SB_TRIM) {
                return TY_UNIT;
            }
            uint32_t     elem = ck->types[through].a;
            struct place vp;
            uint32_t     v = check_expr(ck, at(ck, args)->next, elem, 0, &vp);
            if (!type_fits(ck, v, elem, 0)) {
                type_error(ck, elem, v);
            }
            /* Decision: the new element of a buffer of slices is a borrow of
             * it, since a slice is passed as itself (lang/stacks.c
             * holder_shape): no ref of one. */
            if (ck->types[elem].kind == TY_SLICE) {
                return elem;
            }
            return type_new(ck, TY_REF, elem, 0);
        }
        case SB_BINARY:
        case SB_BEDROCK: {
            struct def* f = &ck->defs[ck->def];
            uint32_t    body = at(ck, f->node)->c;
            bool        binary = bi->special == SB_BINARY;
            if (binary) {
                if (count_list(ck, args) != 1 || at(ck, args)->kind != N_NAME) {
                    check_error(ck, 8, "Type", "binary takes a named digest constant");
                    return TY_ERR;
                }
            } else if (
                f->kind != D_FN || at(ck, f->node)->a || at(ck, body)->kind != N_BLOCK
                || at(ck, body)->b != n || count_list(ck, args) != 1)
            {
                check_error(
                    ck, 8, "Type", "bedrock takes one digest as a root function's first statement");
                return TY_ERR;
            }
            check_expr(ck, args, 0, 0, NULL);
            uint32_t lit = str_node(ck, args);
            uint8_t  digest[32];
            if (!lit || ck->u->toks[at(ck, lit)->tok].len != 66
                || !tree_digest(tok_text(ck, at(ck, lit)->tok) + 1, digest)
                || !memcmp(digest, (uint8_t[32]){ 0 }, 32))
            {
                check_error(
                    ck,
                    10,
                    "Literal",
                    "%s needs a nonzero constant SHA-256 in lowercase hex",
                    bi->name);
                return TY_ERR;
            }
            if (binary) {
                uint32_t d = names_lookup(ck, at(ck, args)->tok);
                ck->defs[d].binary = 1;
                memcpy(ck->program_hash[d], digest, 32);
                return type_new(ck, TY_PROG, type_new(ck, TY_ARR, TY_BYTE, 0), 0);
            }
            f->bedrock = lit;
            return TY_UNIT;
        }
        case SB_ENDPOINT:    return endpoint_type(ck, n);
        case SB_PROG:        return check_prog(ck, n, args);
        case SB_CHANNEL:
        case SB_DECODE:
        case SB_DISPLAYINFO:
        case SB_ENVELOPE:
        case SB_FRAMES:
        case SB_INPUTS:      {
            uint32_t c = args;
            uint32_t t = type_from_exprs(ck, &c);
            if (bi->special == SB_CHANNEL && c != 0) {
                /* Decision: the buffer's count is a literal or a constant,
                 * as a counted arr's or buffer's is, since the buffer is laid out
                 * at compile time (lang.md 4); at least one, "channel T"
                 * being the unbuffered form. */
                if (const_count(ck, c, UINT16_MAX) == 0) {
                    return TY_ERR;
                }
                c = at(ck, c)->next;
            }
            if (bi->special == SB_DECODE) {
                if (c == 0) {
                    check_error(ck, 9, "Arity", "decode takes a type and the bytes");
                    return TY_ERR;
                }
                struct place bp;
                uint32_t     view = type_new(ck, TY_SLICE, TY_BYTE, 0); /* a str */
                uint32_t     bt = check_expr(ck, c, view, 0, &bp);
                if (!type_fits(ck, bt, view, 0)) {
                    type_error(ck, view, bt);
                }
                c = at(ck, c)->next;
            }
            if (bi->special == SB_DISPLAYINFO) {
                /* the type its report is read as, then the Display: used in
                 * place, as map uses a Memory capability */
                if (c == 0) {
                    check_error(ck, 9, "Arity", "std.display.info takes a type and the Display");
                    return TY_ERR;
                }
                uint32_t want = type_new(ck, TY_CAP, CAP_DISPLAY, 0);
                uint32_t dt = check_expr(ck, c, want, 0, NULL);
                if (!type_fits(ck, dt, want, 0)) {
                    type_error(ck, want, dt);
                }
                c = at(ck, c)->next;
            }
            if (c != 0) {
                check_error(ck, 9, "Arity", "%s has too many arguments", bi->name);
            }
            if (t == TY_ERR) {
                return TY_ERR;
            }
            if (bi->special == SB_DECODE || bi->special == SB_DISPLAYINFO) {
                return type_new(ck, TY_OPT, t, 0);
            }
            if (bi->special == SB_ENVELOPE)
                return type_new(ck, TY_OPT, type_new(ck, TY_RCHAN, t, 0), 0);
            if (bi->special == SB_FRAMES || bi->special == SB_INPUTS) {
                return type_new(ck, TY_RCHAN, t, 0); /* the cell's events of a kind, typed */
            }
            /* channel T gives its two handles, the wchan first (lang.md 4), as
             * endpoint T does (endpoint_type). */
            uint32_t handles[2];
            handles[0] = type_new(ck, TY_WCHAN, t, 0);
            handles[1] = type_new(ck, TY_RCHAN, t, 0);
            return type_new(ck, TY_TUPLE, type_list(ck, handles, 2), 0);
        }
        case SB_LEND: {
            if (count_list(ck, args) != 1) {
                check_error(ck, 9, "Arity", "lend takes 1 argument, got %u", count_list(ck, args));
                return TY_ERR;
            }
            struct place pl;
            uint32_t     t = check_expr(ck, args, 0, 0, &pl);
            if (t == TY_ERR)
                return TY_ERR;
            if (at(ck, args)->kind != N_NAME || !pl.bind || ck->scope[pl.bind].type != t
                || ck->scope[pl.bind].kind == B_NARROW || ck->types[t].kind != TY_CAP
                || ck->types[t].a != CAP_MEMORY)
            {
                check_error(ck, 19, "Place", "lend takes a binding that owns cap Memory");
                return TY_ERR;
            }
            return t;
        }
        case SB_CLONE: {
            /* Decision: clone takes a wchan or rchan, the handles whose holders the
             * runtime counts, or a Memory capability, whose clone reads: write
             * rights to an object are exclusive, so a clone never has them
             * (lang.md 4, docs/mailbox.md 5). A task has one awaiter, since the
             * first await frees its frame, and a cell one owner. */
            if (count_list(ck, args) != 1) {
                check_error(ck, 9, "Arity", "clone takes 1 argument, got %u", count_list(ck, args));
                return TY_ERR;
            }
            uint32_t t = check_expr(ck, args, 0, 0, NULL);
            if (t == TY_ERR) {
                return TY_ERR;
            }
            if (ck->types[t].kind != TY_WCHAN && ck->types[t].kind != TY_RCHAN
                && !(ck->types[t].kind == TY_CAP && ck->types[t].a == CAP_MEMORY))
            {
                check_error(
                    ck,
                    8,
                    "Type",
                    "clone takes a wchan, an rchan or a Memory capability, got %s%s",
                    type_str(ck, t, buf),
                    ck->types[t].kind == TY_TASK ? "; a task has one awaiter" : "");
                return TY_ERR;
            }
            return t;
        }
        case SB_DROP: {
            /* drop h: the early drop of a handle, which ends its binding
             * (lang.md 4); lang/roots.c marks the binding and the emitter
             * emits the decrement. Decision: drop takes a local binding by
             * name, since a global lives for the program and a part of a
             * value goes with the whole. */
            if (count_list(ck, args) != 1) {
                check_error(ck, 9, "Arity", "drop takes 1 argument, got %u", count_list(ck, args));
                return TY_ERR;
            }
            struct place pl;
            uint32_t     t = check_expr(ck, args, 0, 0, &pl);
            if (t == TY_ERR) {
                return TY_ERR;
            }
            if (!type_has_handle(ck, t)) {
                check_error(ck, 8, "Type", "drop takes a handle, got %s", type_str(ck, t, buf));
                return TY_ERR;
            }
            if (at(ck, args)->kind != N_NAME || pl.bind == 0 || ck->scope[pl.bind].kind == B_NARROW
                || type_is_reference(ck, ck->scope[pl.bind].type))
            {
                check_error(ck, 19, "Place", "drop takes a binding that holds the handle");
                return TY_ERR;
            }
            return TY_UNIT;
        }
        case SB_OBJREF: {
            if (count_list(ck, args) != 1) {
                check_error(ck, 9, "Arity", "objref takes one open handle");
                return TY_ERR;
            }
            uint32_t t = check_expr(ck, args, 0, 0, NULL);
            if (ck->types[t].kind != TY_OPEN) {
                check_error(ck, 8, "Type", "objref takes an opened object");
                return TY_ERR;
            }
            return type_new(ck, TY_REF, ck->types[t].a, 0);
        }
        case SB_NEWOBJ:
        case SB_MOVEOBJ:
        case SB_OPENOBJ: {
            unsigned count = bi->special == SB_OPENOBJ ? 1 : 2;
            if (count_list(ck, args) != count) {
                check_error(ck, 9, "Arity", "%s takes %u arguments", bi->name, count);
                return TY_ERR;
            }
            uint32_t elem = 0;
            for (uint32_t a = args; a; a = at(ck, a)->next) {
                if (elem && bi->special == SB_NEWOBJ) {
                    uint32_t value = check_expr(ck, a, elem, 0, NULL);
                    if (!type_fits(ck, value, elem, 0))
                        type_error(ck, elem, value);
                    break;
                }
                struct place pl;
                uint32_t     t = check_expr(ck, a, 0, X_OBJ_PLACE, &pl);
                if (ck->types[t].kind != TY_OBJ || at(ck, a)->kind != N_FIELD || !pl.def
                    || ck->defs[pl.def].kind != D_PERSIST)
                {
                    check_error(ck, 19, "Place", "%s takes a persistent object's field", bi->name);
                    return TY_ERR;
                }
                if (elem && elem != ck->types[t].a)
                    type_error(ck, elem, ck->types[t].a);
                elem = ck->types[t].a;
                field_write(ck, &pl);
                persist_named(ck, pl.def, 1); /* the open handle lends a writable reference */
            }
            return bi->special == SB_OPENOBJ
                     ? type_new(ck, TY_OPT, type_new(ck, TY_OPEN, elem, 0), 0)
                     : TY_UNIT;
        }
        case SB_COMMIT:
            /* commit a b: the persistent roots named written back in one
             * transaction of the instance's table and made durable (lang.md
             * 3). Decision: a statement, as print is, of one or more roots,
             * each by its name and whole, since an entry is a root's whole
             * value and an object is committed whole; what lang/stacks.c
             * says of a root holds for it. */
            if (!(flags & X_STMT)) {
                check_error(ck, 8, "Type", "commit is a statement");
            }
            if (args == 0) {
                check_error(ck, 9, "Arity", "commit takes the roots it writes, got none");
            }
            for (uint32_t a = args; a != 0; a = at(ck, a)->next) {
                struct place pl;
                uint32_t     t = check_expr(ck, a, 0, X_OBJ_PLACE, &pl);
                if (t != TY_ERR
                    && (at(ck, a)->kind != N_NAME || pl.def == 0
                        || ck->defs[pl.def].kind != D_PERSIST))
                {
                    check_error(ck, 19, "Place", "commit takes persistent roots, each by its name");
                } else if (t != TY_ERR) {
                    persist_named(ck, pl.def, 1);
                }
            }
            return TY_UNIT;
        case SB_EMPTY: {
            /* Decision: a buffer, or an arr with a count, written as a
             * value is its empty or zero value, as in "var items = buffer Item".
             * An arr of a type with no zero
             * value has none, since its all-zero bytes are no value of it.
             * The count is read as type_from_exprs reads it. */
            uint32_t c = args;
            uint8_t  kind = tok_is(ck, name, "arr") ? TY_ARR : TY_VEC;
            uint32_t t;
            if (const_is_count(ck, c) || const_miscount(ck, c)) {
                uint32_t count = const_count(ck, c, UINT32_MAX);
                c = at(ck, c)->next;
                uint32_t elem = type_from_exprs(ck, &c);
                if (count == 0) {
                    return TY_ERR;
                }
                t = type_new(ck, type_counted(kind), elem, count);
            } else {
                t = type_new(ck, kind, type_from_exprs(ck, &c), 0);
            }
            if (ck->types[t].kind == TY_ARR) {
                char buf[TYPE_STR_MAX];
                check_error(
                    ck,
                    8,
                    "Type",
                    "%s has no empty value: an arr without a count is sized where it is made",
                    type_str(ck, t, buf));
                return TY_ERR;
            }
            if (c != 0) {
                check_error(ck, 9, "Arity", "%s has too many arguments", bi->name);
            }
            if (ck->types[t].kind == TY_FIX && !type_has_zero(ck, t)) {
                char buf[TYPE_STR_MAX];
                check_error(ck, 9, "Arity", "%s has no zero value", type_str(ck, t, buf));
            }
            return t;
        }
        default: return TY_ERR;
    }
}

/* Decision: the head of a call is a name: a function of the program, a
 * fn-typed parameter, a builtin or Some. */
uint32_t check_call(struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags) {
    const struct node* e = at(ck, n);
    if (at(ck, e->a)->kind != N_NAME) {
        check_error(ck, 8, "Type", "the head of a call is a name");
        return TY_ERR;
    }
    uint32_t    tok = at(ck, e->a)->tok;
    int         len = tok_len(ck, tok);
    const char* text = tok_text(ck, tok);
    if (is_upper(ck, tok)) {
        if (tok_is(ck, tok, "Some") && !ck->u->toks[tok].qual) {
            if (count_list(ck, e->b) != 1) {
                check_error(ck, 9, "Arity", "Some takes 1 argument, got %u", count_list(ck, e->b));
                return TY_ERR;
            }
            uint32_t inner = ck->types[expected].kind == TY_OPT ? ck->types[expected].a : 0;
            uint32_t t = check_expr(ck, e->b, inner, 0, NULL);
            if (t == TY_UNIT) {
                check_error(ck, 8, "Type", "Some of no value");
                return TY_ERR;
            }
            return type_new(ck, TY_OPT, t, 0);
        }
        uint32_t d = names_lookup(ck, tok);
        if (d == 0) {
            check_unresolved(ck, pending_name(ck, tok), "%.*s", len, text);
        } else if (ck->defs[d].kind == D_VARIANT) {
            check_error(ck, 8, "Type", "%.*s is constructed with { }", len, text);
        } else {
            check_error(ck, 8, "Type", "%.*s is a type, not a function", len, text);
        }
        return TY_ERR;
    }
    /* spawn prog's kind word is the builtin prog, never a local of its name */
    uint32_t b = (e->flags & NF_PROG_TARGET) ? 0 : scope_find(ck, tok);
    if (b != 0) {
        ck->scope[b].unused_stmt = 0;
        if (ck->types[ck->scope[b].type].kind == TY_FN) {
            return call_param(ck, b, e->b, tok);
        }
        check_error(ck, 8, "Type", "%.*s is not a function", len, text);
        return TY_ERR;
    }
    uint32_t s = builtin_of(ck, n);
    if (s)
        return call_builtin(ck, s, n, expected, flags);
    uint32_t d = names_lookup(ck, tok);
    if (d != 0) {
        if (ck->defs[d].kind == D_FN) {
            return call_fn(ck, n, d, e->b, expected, 0);
        }
        check_error(ck, 8, "Type", "%.*s is not a function", len, text);
        return TY_ERR;
    }
    check_unresolved(ck, pending_name(ck, tok), "%.*s", len, text);
    return TY_ERR;
}

uint32_t spawn_name_node(const struct checker* ck, uint32_t n) {
    const struct node* e = at(ck, n);
    if (at(ck, e->a)->kind != N_CALL) {
        return 0;
    }
    uint32_t first = at(ck, e->a)->b;
    return first != 0 && at(ck, first)->kind == N_STR ? first : 0;
}

/* Remembers the spawn at node n of the pinned program target, once
 * however often the node is checked: false, said, past SITES_MAX. */
static bool site_add(struct checker* ck, uint32_t n, uint32_t target) {
    /* Bound: the sites of one target, SITES_MAX at most. */
    for (uint32_t s = ck->first_site[target]; s != 0; s = ck->sites[s].next) {
        if (ck->sites[s].node == n) {
            return true;
        }
    }
    if (ck->site_count == SITES_MAX + 1) {
        check_error(ck, 4, "Limit", "more than %u spawns of pinned programs", SITES_MAX);
        return false;
    }
    uint32_t s = ck->site_count++;
    ck->sites[s] = (struct program_site){ n, ck->def, ck->stmt, ck->first_site[target] };
    ck->first_site[target] = s;
    return true;
}

/* A spawn's name as written is a word: 1 to SYS_SPAWN_WORD_MAX - 1 bytes of
 * ASCII letters, digits, "-" and "_" between the quotes (cell/sys.h), so
 * that a named cell's name is its spawner's and one word more. 1 when it
 * is one, else reported. */
static int spawn_word_ok(struct checker* ck, uint32_t s) {
    uint32_t    tok = at(ck, s)->tok;
    const char* text = tok_text(ck, tok);
    uint32_t    len = ck->u->toks[tok].len;
    int         ok = len >= 3 && len - 2 <= SPAWN_WORD_MAX;
    for (uint32_t i = 1; ok && i + 1 < len; i++) {
        char b = text[i];
        ok = (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '-'
          || b == '_';
    }
    if (!ok) {
        check_error(
            ck,
            10,
            "Literal",
            "a spawn's name is 1 to %u letters, digits, - and _, got %.*s",
            SPAWN_WORD_MAX,
            (int)len,
            text);
    }
    return ok;
}

/* spawn coro f a b and spawn cell f a b: f is a function of the program.
 * Decision: a bare f is the call with no arguments, since the word says
 * it is started. Decision: spawn cell starts a function with no result
 * and no block parameter, since it is the main of a cell, which nobody
 * awaits and no block of this cell can run in (lang.md 4, "Cells"). spawn
 * cell f "word" a b names the cell by the word, a string literal no
 * argument can be, since a spawn's arguments are fixed-size. Decision:
 * every spawn of a cell is an opt cell, None when Bedrock answers that the name
 * is held, since whether a spawn names its cell is known only once the
 * program's call graph is whole (lang/croot.c, roots_named), after this
 * check has typed it. spawn prog p "word" end: p a prog, the "prog f" the
 * parser made of a function's name or a value (lang/resolve.c
 * spawn_target), and one channel end of its boot type. kind is the
 * spawn's NF_SPAWN_*. */
uint32_t check_start(struct checker* ck, uint32_t n, int kind) {
    const struct node* e = at(ck, n);
    int                spawn = kind != NF_SPAWN_CORO;
    uint32_t           head = at(ck, e->a)->kind == N_CALL ? at(ck, e->a)->a : e->a;
    uint32_t           args = at(ck, e->a)->kind == N_CALL ? at(ck, e->a)->b : 0;
    uint32_t           d = at(ck, head)->kind == N_NAME ? names_lookup(ck, at(ck, head)->tok) : 0;
    uint32_t           word = spawn ? spawn_name_node(ck, n) : 0;
    if (at(ck, e->a)->kind == N_CALL && (at(ck, e->a)->flags & NF_PROG_TARGET)) {
        head = e->a; /* spawn prog f, with no name and no end */
        args = 0;
        d = 0;
    }
    if (word != 0) {
        if (!spawn_word_ok(ck, word)) {
            return TY_ERR;
        }
        args = at(ck, word)->next;
    }
    int fn = d != 0 && ck->defs[d].kind == D_FN && !ck->defs[d].builtin
          && !ck->u->tok_local[at(ck, head)->tok];
    if (kind == NF_SPAWN_PROG || !fn) {
        if (kind == NF_SPAWN_CORO) {
            check_error(ck, 8, "Type", "spawn coro starts a function of the program");
            return TY_ERR;
        }
        if (kind == NF_SPAWN_CELL) {
            check_error(
                ck,
                8,
                "Type",
                "spawn cell starts a function of the program; a prog is started by spawn prog");
            return TY_ERR;
        }
        uint32_t p = check_expr(ck, head, 0, 0, NULL);
        if (ck->types[p].kind != TY_PROG) {
            if (p != TY_ERR)
                check_error(
                    ck, 8, "Type", "spawn prog takes the main function of a program or a prog");
            return TY_ERR;
        }
        if (!args || at(ck, args)->next) {
            check_error(ck, 9, "Arity", "a program spawn takes one channel end");
            return TY_ERR;
        }
        uint32_t ch = check_expr(ck, args, 0, 0, NULL);
        if ((ck->types[ch].kind != TY_WCHAN && ck->types[ch].kind != TY_RCHAN)
            || ck->types[ch].a != ck->types[p].a)
        {
            check_error(ck, 8, "Type", "the channel end must match the program's boot type");
            return TY_ERR;
        }
        uint32_t builtin = at(ck, head)->kind == N_CALL ? builtin_of(ck, head) : 0;
        if (ck->sites && builtin && sys_at(builtin)->special == SB_PROG
            && !site_add(ck, n, names_lookup(ck, at(ck, at(ck, head)->b)->tok)))
        {
            return TY_ERR;
        }
        ck->gnodes[ck->gnode].spawns_program = 1;
        return type_new(ck, TY_OPT, TY_CELL, 0);
    }
    uint32_t r = call_fn(ck, n, d, args, 0, spawn ? 2 : 1);
    if (r == TY_ERR) {
        return TY_ERR;
    }
    if (spawn && r != TY_UNIT) {
        char buf[TYPE_STR_MAX];
        check_error(
            ck,
            8,
            "Type",
            "spawn cell starts a function with no result, got %s",
            type_str(ck, r, buf));
        return TY_ERR;
    }
    if (spawn && ck->ninst[n] != 0 && ck->gnodes[ck->ninst[n]].nblocks != 0) {
        check_error(ck, 8, "Type", "spawn cell starts a function with no block parameter");
        return TY_ERR;
    }
    return spawn ? type_new(ck, TY_OPT, TY_CELL, 0) : type_new(ck, TY_TASK, r, 0);
}

/* ---- construction ------------------------------------------------------- */

/* In a constant's construction (X_CONST) a buffer n byte field takes a
 * string, which lang/const.c measures and folds, and refuses unless it is
 * a literal or a string constant; nowhere else does a str fit a buffer. */
static int const_string(const struct checker* ck, uint32_t flags, uint32_t from, uint32_t to) {
    const struct type* f = &ck->types[from];
    return (flags & X_CONST) != 0 && const_field(ck, to) == CF_BOUND && f->kind == TY_SLICE
        && type_scalar(ck, f->a) == TY_BYTE;
}

void generic_wanted(struct checker* ck, uint32_t g, uint32_t expected, uint32_t* bindings) {
    const struct type* x = &ck->types[expected];
    /* Bound: an opt and a packed, each at most once before the enum. */
    for (uint32_t i = 0; i < 2 && (x->kind == TY_OPT || x->kind == TY_PACKED); i++) {
        x = &ck->types[x->a];
    }
    if ((x->kind != TY_REC && x->kind != TY_ENUM) || x->b != 0 || def_inst_of(ck, x->a) != g) {
        return;
    }
    uint32_t k = 0;
    for (uint32_t l = ck->defs[x->a].inst.args; l != 0 && k < FN_VARS_MAX; l = ck->types[l].b) {
        bindings[k++] = ck->types[l].a;
    }
}

uint32_t generic_result(struct checker* ck, uint32_t g, uint32_t* bindings, uint32_t tok) {
    uint32_t saved_var_def = ck->var_def;
    ck->var_def = g;
    for (uint32_t k = 0; k < ck->defs[g].nvars; k++) {
        if (bindings[k] == TY_ERR) {
            ck->var_def = saved_var_def;
            return TY_ERR; /* a value that failed: said */
        }
        if (bindings[k] == 0 || ck->types[bindings[k]].has_var) {
            char v[TYPE_STR_MAX];
            char name[DEF_STR_MAX];
            check_error(
                ck,
                11,
                "Generic",
                "%s of %s is not determined by %.*s or by what it is given to",
                type_str(ck, type_new(ck, TY_VAR, k, 0), v),
                def_str(ck, g, name),
                tok_len(ck, tok),
                tok_text(ck, tok));
            ck->var_def = saved_var_def;
            return TY_ERR;
        }
    }
    ck->var_def = saved_var_def;
    return type_apply(ck, g, bindings, ck->defs[g].nvars);
}

/* One field's value, against the field's type. Of a generic type g, not
 * 0, the type is the written one, a pattern whose variables the value
 * binds; what is bound so far is the context a literal takes its type
 * from, as for a generic function's argument (check_arg). A place is no
 * reference here, as in any construction. Returns 0 when the value does
 * not fit the pattern, said: the parameters are then not known. */
static int cons_field(
    struct checker* ck,
    uint32_t        g,
    uint32_t        f,
    uint32_t        value,
    uint32_t*       bindings,
    uint32_t        flags) {
    struct place pl;
    if (g == 0) {
        uint32_t ft = field_type(ck, f);
        uint32_t t = check_expr(ck, value, ft, 0, &pl);
        if (!type_fits(ck, t, ft, 0) && !const_string(ck, flags, t, ft)) {
            type_error(ck, ft, t);
        }
        return 1;
    }
    uint32_t pat = field_pattern(ck, g, f);
    uint32_t want = type_subst(ck, pat, bindings);
    uint32_t context = ck->types[want].has_var ? 0 : want;
    uint32_t read = ck->types[want].kind == TY_SLICE ? X_READ : 0; /* as check_arg */
    uint32_t t = check_expr(ck, value, context, read, &pl);
    ck->conflict = 0;
    if (!type_unify(ck, pat, t, bindings, 0) && !const_string(ck, flags, t, want)) {
        uint32_t saved_var_def = ck->var_def;
        ck->var_def = g; /* the message names the type's parameters */
        unify_error(ck, pat, t, bindings);
        ck->var_def = saved_var_def;
        return 0;
    }
    if (ck->types[want].has_var) {
        view_lent(ck, type_subst(ck, pat, bindings), t, &pl); /* as check_arg */
    }
    return 1;
}

uint32_t check_cons(struct checker* ck, uint32_t n, uint32_t expected, uint32_t flags) {
    const struct node* e = at(ck, n);
    int                bare = (e->flags & NF_CONS_BARE) != 0;
    uint32_t           d = names_lookup(ck, e->tok);
    uint32_t           fields;
    uint32_t           result;
    uint32_t           g = 0; /* the generic type constructed: its parameters are bound here */
    uint32_t           bindings[FN_VARS_MAX] = { 0 };
    int                fit = 1; /* every value fit its field's pattern */
    if (d == 0 && bare) {
        /* Said here and not by the resolver, which found no signature to
         * read: a callee or a parameter's type that names nothing is that
         * name's error, said where it stands (lang/resolve.c
         * signature_wrong). */
        if (!(e->flags & NF_CONS_SAID)) {
            check_error(
                ck,
                8,
                "Type",
                "a construction names its type here: only a function's argument "
                "at a parameter of a named type leaves it out");
        }
        return TY_ERR;
    }
    /* A construction that names no type is of the type its parameter
     * names (lang/resolve.c bare_cons), which its messages name. */
    uint32_t    name = bare ? ck->defs[d].tok : e->tok;
    int         len = tok_len(ck, name);
    const char* text = tok_text(ck, name);
    if (d == 0) {
        check_unresolved(ck, pending_name(ck, e->tok), "%.*s", len, text);
        return TY_ERR;
    }
    if (ck->defs[d].kind == D_VARIANT) {
        check_def(ck, ck->defs[d].owner);
        fields = at(ck, ck->defs[d].node)->a;
        result = type_of_def(ck, ck->defs[d].owner);
        g = ck->defs[ck->defs[d].owner].nvars != 0 ? ck->defs[d].owner : 0;
    } else if (ck->defs[d].kind == D_TYPE) {
        check_def(ck, d);
        const struct node* body = at(ck, at(ck, ck->defs[d].node)->a);
        if (type_def_named(ck, d)) {
            check_error(ck, 8, "Type", "%.*s is a named type, which has no fields", len, text);
            return TY_ERR;
        }
        if (body->kind != N_REC) {
            check_error(ck, 8, "Type", "%.*s is an enum: construct one of its variants", len, text);
            return TY_ERR;
        }
        fields = body->a;
        result = type_of_def(ck, d);
        g = ck->defs[d].nvars != 0 ? d : 0;
    } else {
        check_error(ck, 8, "Type", "%.*s is not a type", len, text);
        return TY_ERR;
    }
    if (g != 0) {
        /* What the place wants binds the parameters first, so that
         * "Ok { 1 }" is a Result int Status where one is wanted, and a
         * field's literal takes its type from it. */
        generic_wanted(ck, g, expected, bindings);
    }
    uint32_t nf = count_list(ck, fields);
    uint32_t na = count_list(ck, e->a);
    uint32_t named = 0;
    for (uint32_t a = e->a; a != 0; a = at(ck, a)->next) {
        named += at(ck, a)->kind == N_NAMED;
    }
    if (nf > FIELDS_MAX) {
        check_error(ck, 4, "Limit", "more than %u fields", FIELDS_MAX);
        return TY_ERR;
    }
    if (named != 0 && named != na) {
        check_error(ck, 8, "Type", "%.*s mixes named and positional fields", len, text);
        return TY_ERR;
    }
    if (named == 0 && (na != 0 || nf == 0)) {
        /* A positional construction gives every field (lang.md 2).
         * Decision: "Item { }" on a type with fields is the named form
         * naming none, so every field is zero, rather than a positional
         * construction short of every field. */
        if (na != nf) {
            check_error(ck, 9, "Arity", "%.*s takes %u fields, got %u", len, text, nf, na);
            return TY_ERR;
        }
        /* Decision: a positional construction would write a deprecated
         * field, so a record with one is constructed by name, the field
         * left out and so its zero (lang.md 3, "A type that changed"). */
        for (uint32_t f = fields; f != 0; f = at(ck, f)->next) {
            if (at(ck, f)->flags & NF_DEPRECATED) {
                check_error(
                    ck,
                    37,
                    "Deprecated",
                    "%.*s has the deprecated field %.*s: construct it by name",
                    len,
                    text,
                    tok_len(ck, at(ck, f)->tok),
                    tok_text(ck, at(ck, f)->tok));
                return TY_ERR;
            }
        }
        uint32_t f = fields;
        for (uint32_t a = e->a; a != 0; a = at(ck, a)->next, f = at(ck, f)->next) {
            fit &= cons_field(ck, g, f, a, bindings, flags);
        }
        if (!fit) {
            return TY_ERR; /* a value that did not fit says nothing of the parameters */
        }
        return g != 0 ? generic_result(ck, g, bindings, e->tok) : result;
    }
    uint8_t given[FIELDS_MAX];
    memset(given, 0, sizeof given);
    for (uint32_t a = e->a; a != 0; a = at(ck, a)->next) {
        uint32_t tok = at(ck, a)->tok;
        uint32_t i = 0;
        uint32_t f = fields;
        for (; f != 0 && !tok_eq(ck, at(ck, f)->tok, tok); f = at(ck, f)->next) {
            i++;
        }
        if (f == 0) {
            check_error(
                ck,
                8,
                "Type",
                "no field %.*s in %.*s",
                tok_len(ck, tok),
                tok_text(ck, tok),
                len,
                text);
            fit &= g == 0; /* of a generic type, what it would have bound is not known */
            continue;
        }
        if (given[i]) {
            check_error(
                ck,
                6,
                "Duplicate",
                "field %.*s is given twice",
                tok_len(ck, tok),
                tok_text(ck, tok));
            continue;
        }
        given[i] = 1;
        if (at(ck, f)->flags & NF_DEPRECATED) {
            check_error(
                ck,
                37,
                "Deprecated",
                "%.*s.%.*s is read and never written",
                len,
                text,
                tok_len(ck, tok),
                tok_text(ck, tok));
        }
        fit &= cons_field(ck, g, f, at(ck, a)->a, bindings, flags);
    }
    if (!fit) {
        return TY_ERR; /* a value that did not fit says nothing of the parameters */
    }
    /* A named construction may leave out a field whose type has a zero
     * value, which the field gets (lang.md 2, 3; A6d); one whose type has
     * none, a reference or a handle or anything holding one, is named. */
    uint32_t i = 0;
    for (uint32_t f = fields; f != 0; f = at(ck, f)->next, i++) {
        uint32_t ft =
            g != 0 ? type_subst(ck, field_pattern(ck, g, f), bindings) : field_type(ck, f);
        if (ck->types[ft].has_var) {
            continue; /* a parameter nothing bound: said below */
        }
        if (!given[i] && ft != TY_ERR && !type_has_zero(ck, ft)) {
            char buf[TYPE_STR_MAX];
            check_error(
                ck,
                9,
                "Arity",
                "%.*s needs field %.*s: %s has no zero value",
                len,
                text,
                tok_len(ck, at(ck, f)->tok),
                tok_text(ck, at(ck, f)->tok),
                type_str(ck, ft, buf));
        }
    }
    return g != 0 ? generic_result(ck, g, bindings, e->tok) : result;
}
