/* lang/check.c: the checker of the Garden app language (docs/lang_plan.md
 * A2): the definitions, their signatures, the instances of generic
 * functions and the call graph. lang/expr.c holds the expressions. The
 * rules are those of lang.md section 2 ("Binding and references") and 4;
 * the diagnostics are lang.md section 5's, one line each, E<code>
 * <definition>:<statement> <Kind> <details>, with the codes continuing from
 * the parser's E005. Decisions where lang.md leaves a rule open are marked
 * "Decision:".
 *
 * What is checked is the program: the roots and what they reach, found by
 * lang/resolve.c before the checker starts, each definition checked in the
 * order reached, or earlier when something checked refers to it. A
 * function without type
 * variables or block parameters is one instance; one with them is an
 * instance per distinct use, keyed by the types bound and the blocks
 * passed, each checked once (monomorphization, lang.md 2). Instances and
 * blocks are the nodes of the call graph, where a cycle is an error since
 * there is no recursion (lang.md 3).
 *
 * Bounded recursion (Tier B): check_def nests at most PARSE_DEPTH_MAX deep
 * through types, and the expression walk as deep as the tree the parser
 * bounded. */
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lang/check.h"

/* ---- tokens and messages ---------------------------------------------- */

int tok_len(const struct checker* ck, uint32_t tok) {
    uint32_t len = ck->u->toks[tok].len;
    return (int)(len < 32 ? len : 32);
}

const char* tok_text(const struct checker* ck, uint32_t tok) {
    return ck->u->src + ck->u->toks[tok].off;
}

int tok_is(const struct checker* ck, uint32_t tok, const char* word) {
    const struct tok* t = &ck->u->toks[tok];
    const char*       s = ck->u->src + t->off;
    /* the first byte rules out most words before strlen counts them */
    if (t->len != 0 && s[0] != word[0]) {
        return 0;
    }
    return t->len == strlen(word) && memcmp(s, word, t->len) == 0;
}

int tok_eq(const struct checker* ck, uint32_t a, uint32_t b) {
    const struct tok* x = &ck->u->toks[a];
    const struct tok* y = &ck->u->toks[b];
    return x->len == y->len && memcmp(ck->u->src + x->off, ck->u->src + y->off, x->len) == 0;
}

static void check_line(
    struct checker* ck,
    int             code,
    const char*     kind,
    const char*     after,
    const char*     fmt,
    va_list         ap) {
    struct out* err = ck->u->err;
    char        name[DEF_STR_MAX];
    ck->errors++;
    if (ck->said != NULL) {
        uint32_t of = def_inst_of(ck, ck->def); /* an instance's errors are its generic type's */
        uint8_t* said = &ck->said[of != 0 ? of : ck->def];
        if (*said >= SAID_ELSEWHERE) {
            return;
        }
        *said = code == 38 && *said != SAID_NOW ? SAID_UNUSED : SAID_NOW;
    }
    out_printf(
        err,
        "E%03d %s:%u %s ",
        code,
        ck->def != 0 ? def_str(ck, ck->def, name) : "?",
        ck->stmt,
        kind);
    out_vprintf(err, fmt, ap);
    out_put(err, after);
    out_char(err, '\n');
}

bool pending_name(const struct checker* ck, uint32_t tok) {
    if (ck->u->toks[tok].qual || ck->u->toks[tok].full || tok_is(ck, tok, "it")) {
        return false;
    }
    uint32_t ns = ck->def != 0 ? ck->defs[ck->def].ns : NS_ROOT;
    return ns_child(ck->u, ns, tok_text(ck, tok), ck->u->toks[tok].len) == 0;
}

void check_error(struct checker* ck, int code, const char* kind, const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    check_line(ck, code, kind, "", fmt, ap);
    va_end(ap);
}

void said_elsewhere(struct checker* ck) {
    if (ck->said != NULL && ck->def != 0 && ck->said[ck->def] < SAID_NOW) {
        ck->said[ck->def] = SAID_ELSEWHERE;
    }
}

void check_unresolved(struct checker* ck, bool pending, const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    check_line(ck, 7, "Unresolved", pending ? " (pending)" : " (final)", fmt, ap);
    va_end(ap);
}

/* ---- definitions ------------------------------------------------------ */

/* The type of a field or parameter node, resolved once and cached on the
 * node. Fields are resolved by check_def of their type, outside any
 * instance, so a letter in one is an unknown type, but in a generic type's
 * own fields, tdef's, where it is a parameter of the type. */
static uint32_t field_type_in(struct checker* ck, uint32_t tdef, uint32_t param) {
    uint32_t tn = ck->u->nodes[param].a;
    if (tn == 0) {
        return TY_ERR;
    }
    if (ck->ntype[tn] == 0) {
        uint32_t inst = ck->inst;
        uint32_t sigfn = ck->sigfn;
        uint32_t saved_tdef = ck->tdef;
        uint32_t saved_def = ck->def;
        uint32_t saved_stmt = ck->stmt;
        ck->inst = 0;
        ck->sigfn = 0;
        ck->tdef = tdef;
        if (tdef != 0) {
            /* a generic type's field as written, which an instance may ask
             * for before the type's own check: its errors are the type's */
            ck->def = tdef;
            ck->stmt = 0;
        }
        ck->ntype[tn] = (uint16_t)resolve_type(ck, tn);
        ck->inst = inst;
        ck->sigfn = sigfn;
        ck->tdef = saved_tdef;
        ck->def = saved_def;
        ck->stmt = saved_stmt;
    }
    if (ck->ntype[tn] == TY_ERR) {
        said_elsewhere(ck);
    }
    return ck->ntype[tn];
}

uint32_t field_type(struct checker* ck, uint32_t param) {
    uint32_t t = field_type_in(ck, 0, param);
    if (ck->structural && ck->types[t].has_var) {
        /* A bug in the compiler: a pass after the checker read a field of a
         * generic type as written, where it reads an instance's
         * (def_in_type). Never emit or hash a parameter. */
        out_printf(ck->u->err, "lang: internal: a field of a generic type read as written\n");
        exit(2);
    }
    return t;
}

uint32_t field_pattern(struct checker* ck, uint32_t d, uint32_t param) {
    return field_type_in(ck, ck->defs[d].nvars != 0 ? d : 0, param);
}

/* ---- instances of generic types ----------------------------------------- */

/* A copy of node n, a node of its own that no file holds, with no type on
 * it yet: 0, said, when the tree is full. */
static uint32_t node_copy(struct checker* ck, uint32_t n) {
    struct unit* u = ck->u;
    if (!unit_node_room(u)) {
        check_error(ck, 4, "Limit", "more than %u nodes", AST_NODES_MAX);
        return 0;
    }
    if (u->made_nodes == 0) {
        u->made_nodes = u->node_count;
    }
    uint32_t c = u->node_count++;
    u->nodes[c] = u->nodes[n];
    u->nodes[c].next = 0;
    ck->ntype[c] = 0;
    ck->ninst[c] = 0;
    if (u->ref_ns != NULL) {
        u->ref_ns[c] = 0;
        u->ref_keep[c] = 0;
    }
    return c;
}

/* The fields of the instance inst of a generic type: a copy of each field
 * of the list at fields. A copy's type node is an N_TFILL, which names the
 * written field and the instance: field_type resolves it the first time
 * the field's type is asked for (type_instance_field), and caches it on
 * the node as it caches a written field's. Not when the instance is made:
 * a field may go through a named type that is being checked just then,
 * "type L = opt link Node int" for Node's "next L". Returns the list, short
 * of a field when the tree is full, said. */
static uint32_t fields_copy(struct checker* ck, uint32_t inst, uint32_t fields) {
    struct unit* u = ck->u;
    uint32_t     head = 0;
    uint32_t     tail = 0;
    /* Bound: one turn per field. */
    for (uint32_t p = fields; p != 0; p = u->nodes[p].next) {
        uint32_t c = node_copy(ck, p);
        uint32_t tn = c != 0 ? node_copy(ck, u->nodes[p].a) : 0;
        if (tn == 0) {
            return head;
        }
        u->nodes[tn].kind = N_TFILL;
        u->nodes[tn].a = p;
        u->nodes[tn].b = inst;
        u->nodes[tn].c = 0;
        u->nodes[c].a = tn;
        if (tail != 0) {
            u->nodes[tail].next = c;
        } else {
            head = c;
        }
        tail = c;
    }
    return head;
}

uint32_t type_instance_field(struct checker* ck, uint32_t inst, uint32_t param) {
    const struct def* def = &ck->defs[inst];
    uint32_t          bindings[FN_VARS_MAX] = { 0 };
    uint32_t          k = 0;
    for (uint32_t l = def->inst.args; l != 0 && k < FN_VARS_MAX; l = ck->types[l].b) {
        bindings[k++] = ck->types[l].a;
    }
    /* An instance this field makes is one deeper than its own (type_instance). */
    uint32_t saved = ck->inst_depth;
    uint32_t saved_of = ck->inst_field_of;
    ck->inst_depth = def->inst.depth;
    ck->inst_field_of = def->inst.of;
    uint32_t t = type_subst(ck, field_pattern(ck, def->inst.of, param), bindings);
    ck->inst_depth = saved;
    ck->inst_field_of = saved_of;
    return t;
}

uint32_t type_instance(struct checker* ck, uint32_t d, uint32_t args) {
    struct unit* u = ck->u;
    /* Bound: the instances made of d. */
    for (uint32_t i = (uint32_t)ck->defs[d].value; i != 0; i = ck->defs[i].inst.next) {
        if (ck->defs[i].inst.args == args) {
            /* after check_structural the arguments are structures, which
             * several instances may share: the first is the one the code has */
            return ck->structural ? ck->defs[i].inst.canon : i;
        }
    }
    if (ck->inst_refused) {
        return 0; /* said once: every branch of such a type would say it again */
    }
    if (ck->inst_depth == TYPE_INST_DEPTH_MAX) {
        /* the type whose field asks for one more is the one that never ends */
        char name[DEF_STR_MAX];
        check_error(
            ck,
            4,
            "Limit",
            "the instances of %s nest deeper than %u",
            def_str(ck, ck->inst_field_of != 0 ? ck->inst_field_of : d, name),
            TYPE_INST_DEPTH_MAX);
        ck->inst_refused = 1;
        return 0;
    }
    uint32_t body = u->nodes[ck->defs[d].node].a;
    uint32_t variants = 0;
    if (u->nodes[body].kind == N_ENUM) {
        for (uint32_t v = u->nodes[body].a; v != 0; v = u->nodes[v].next) {
            variants++;
        }
    }
    uint32_t def_node = node_copy(ck, ck->defs[d].node);
    uint32_t body_node = def_node != 0 ? node_copy(ck, body) : 0;
    uint32_t i = body_node != 0 ? names_made_room(ck, 1 + variants) : 0;
    if (i == 0) {
        return 0;
    }
    u->nodes[def_node].a = body_node;
    u->nodes[def_node].b = 0; /* no parameters: they are filled */
    u->nodes[def_node].d = 0; /* and no comment */
    u->nodes[body_node].a = 0;
    names_made(ck, i, D_TYPE, def_node, d, 0);
    struct def* inst = &ck->defs[i];
    inst->inst.of = d;
    inst->inst.args = args;
    inst->inst.next = (uint32_t)ck->defs[d].value;
    inst->inst.canon = i;
    inst->inst.site = ck->def;
    inst->inst.stmt = ck->stmt;
    inst->inst.depth = ck->inst_depth + 1; /* 1 where a program names it */
    uint32_t plain = type_plain(ck, args);
    for (uint32_t j = inst->inst.next; j != 0; j = ck->defs[j].inst.next) {
        if (type_plain(ck, ck->defs[j].inst.args) == plain) {
            inst->inst.canon = ck->defs[j].inst.canon;
            break;
        }
    }
    ck->defs[d].value = i;
    if (u->nodes[body].kind == N_REC) {
        uint32_t fields = fields_copy(ck, i, u->nodes[body].a);
        u->nodes[body_node].a = fields;
    } else {
        uint32_t tail = 0;
        uint32_t k = 0;
        /* Bound: one turn per variant. An enum's variants are the
         * definitions after it, in order (lang/names.c), the instance's too. */
        for (uint32_t v = u->nodes[body].a; v != 0; v = u->nodes[v].next, k++) {
            uint32_t c = node_copy(ck, v);
            if (c == 0) {
                break;
            }
            names_made(ck, i + 1 + k, D_VARIANT, c, d + 1 + k, i);
            uint32_t fields = fields_copy(ck, i, u->nodes[v].a);
            u->nodes[c].a = fields;
            if (tail != 0) {
                u->nodes[tail].next = c;
            } else {
                u->nodes[body_node].a = c;
            }
            tail = c;
        }
    }
    program_add(ck, i);
    return i;
}

/* Every field of every instance typed, so that the passes after the
 * checker meet no instance in the making and make none: an instance's
 * fields are typed when first asked for, and one no code has read yet is
 * read here. A field may make an instance, below the ones made so far,
 * which the walk then comes to: bounded by the definitions' table and by
 * TYPE_INST_DEPTH_MAX, an instance's errors said where it was first named.
 * After an error some fields stay untyped, which no pass reads: the passes
 * after the checker run on a clean check alone. */
static void fill_instances(struct checker* ck) {
    const struct unit* u = ck->u;
    uint32_t           errors = ck->errors;
    /* An error here ends the walk: a type whose instances never end, or
     * that fill a table, is said once, not once a branch. */
    for (uint32_t d = DEFS_MAX; d > ck->made_first && ck->errors == errors; d--) {
        uint32_t i = d - 1;
        if (def_inst_of(ck, i) == 0) {
            continue; /* a variant: its fields are reached from its enum */
        }
        const struct node* body = &u->nodes[u->nodes[ck->defs[i].node].a];
        ck->def = ck->defs[i].inst.site;
        ck->stmt = ck->defs[i].inst.stmt;
        for (uint32_t v = body->a; v != 0; v = u->nodes[v].next) {
            uint32_t fields = body->kind == N_REC ? v : u->nodes[v].a;
            for (uint32_t p = fields; p != 0; p = u->nodes[p].next) {
                field_type(ck, p);
            }
            if (body->kind == N_REC) {
                break;
            }
        }
    }
    ck->def = 0;
    ck->stmt = 0;
}

/* A field's "in g": f is a view of a rec, rooted in the field g, a cap
 * Memory before it (lang.md 2, "Binding and references"). Decision: g is
 * no opt, so that it leaves the record only with the record, and comes
 * before f, as a name is defined before it is used. */
static void check_in(struct checker* ck, uint32_t fields, uint32_t p, int rec) {
    const struct node* f = &ck->u->nodes[p];
    uint32_t           g = 0;
    if (!rec) {
        check_error(
            ck,
            8,
            "Type",
            "%.*s in %.*s: in is for a rec's field, not a variant's",
            tok_len(ck, f->tok),
            tok_text(ck, f->tok),
            tok_len(ck, f->b),
            tok_text(ck, f->b));
        return;
    }
    uint32_t ft = field_type(ck, p);
    if (ft != TY_ERR && ck->types[ft].kind != TY_VIEW) {
        char buf[TYPE_STR_MAX];
        check_error(
            ck,
            8,
            "Type",
            "%.*s in %.*s: in follows a view, got %s",
            tok_len(ck, f->tok),
            tok_text(ck, f->tok),
            tok_len(ck, f->b),
            tok_text(ck, f->b),
            type_str(ck, ft, buf));
        return;
    }
    for (uint32_t q = fields; q != p; q = ck->u->nodes[q].next) {
        if (tok_eq(ck, ck->u->nodes[q].tok, f->b)) {
            g = q;
        }
    }
    uint32_t gt = g != 0 ? field_type(ck, g) : TY_ERR;
    if (g == 0 || gt == TY_ERR || ck->types[gt].kind != TY_CAP || ck->types[gt].a != CAP_MEMORY) {
        check_error(
            ck,
            8,
            "Type",
            "%.*s in %.*s names no cap Memory field before it",
            tok_len(ck, f->tok),
            tok_text(ck, f->tok),
            tok_len(ck, f->b),
            tok_text(ck, f->b));
    }
}

/* The fields of a rec or a variant: each type resolved, each name once. */
static void check_fields(struct checker* ck, uint32_t fields, int rec) {
    for (uint32_t p = fields; p != 0; p = ck->u->nodes[p].next) {
        field_pattern(ck, ck->def, p); /* a generic type's with its parameters as variables */
        if (ck->u->nodes[p].b != 0) {
            check_in(ck, fields, p, rec);
        }
        for (uint32_t q = fields; q != p; q = ck->u->nodes[q].next) {
            if (tok_eq(ck, ck->u->nodes[q].tok, ck->u->nodes[p].tok)) {
                uint32_t tok = ck->u->nodes[p].tok;
                check_error(
                    ck,
                    6,
                    "Duplicate",
                    "field %.*s is defined twice",
                    tok_len(ck, tok),
                    tok_text(ck, tok));
                break;
            }
        }
    }
}

/* A point, "type MonoTime = point Duration" (lang.md 2, "Points"): a named
 * number of its span's scalar, which the operators hold to a point's rule
 * (lang/expr.c point_binary). Its span is a named number that is no point:
 * a difference of two points is a quantity, and a plain number would be
 * one with no name to keep it from the point. */
static void check_point(struct checker* ck, uint32_t d, uint32_t tn) {
    uint32_t s = resolve_type(ck, ck->u->nodes[tn].a);
    if (s == TY_ERR) {
        ck->defs[d].type = TY_ERR;
        return;
    }
    if (ck->types[s].name == 0 || !type_is_numeric(type_scalar(ck, s)) || type_span(ck, s) != 0) {
        char buf[TYPE_STR_MAX];
        check_error(
            ck,
            8,
            "Type",
            "a point is of a named number that is no point, got %s",
            type_str(ck, s, buf));
        ck->defs[d].type = TY_ERR;
        return;
    }
    ck->defs[d].span = s;
    ck->defs[d].type = type_scalar(ck, s);
}

/* A named type, "type Msg = arr byte;": its structure, which is any type
 * but the name of one (lang.md 2, "Definitions"). A named type of a rec,
 * an enum or another named type would be a second name for a nominal
 * type. Types built from names are fine: "type L = opt link Node;". */
static void check_named(struct checker* ck, uint32_t d) {
    uint32_t tn = ck->u->nodes[ck->defs[d].node].a;
    if (ck->u->nodes[tn].kind == N_TCON && tok_is(ck, ck->u->nodes[tn].tok, "point")) {
        check_point(ck, d, tn);
        return;
    }
    uint32_t t = resolve_type(ck, tn);
    if (t != TY_ERR && ck->u->nodes[tn].kind == N_TNAME) {
        const struct type* x = &ck->types[t];
        char               buf[TYPE_STR_MAX];
        check_error(
            ck,
            8,
            "Type",
            "a named type is no second name for the %s %s",
            x->name != 0 ? "named type"
            : x->kind == TY_REC
                ? "rec"
                : "enum",
            type_str(ck, t, buf));
        t = TY_ERR;
    }
    ck->defs[d].type = t;
}

static void check_type_def(struct checker* ck, uint32_t d) {
    const struct node* body = &ck->u->nodes[ck->u->nodes[ck->defs[d].node].a];
    if (type_def_named(ck, d)) {
        if (ck->u->nodes[ck->defs[d].node].b != 0) {
            /* Decision: a rec or an enum takes parameters, whose instance
             * is a definition; a named type's would be a name for a
             * structure that differs by its arguments, which waits for
             * something that needs it. */
            check_error(ck, 8, "Type", "a named type takes no parameters: a rec or an enum does");
            ck->defs[d].type = TY_ERR;
            return;
        }
        check_named(ck, d);
        return;
    }
    if (body->kind == N_REC) {
        check_fields(ck, body->a, 1);
        return;
    }
    uint32_t count = 0;
    for (uint32_t v = body->a; v != 0; v = ck->u->nodes[v].next) {
        if (++count > VARIANTS_MAX) {
            check_error(ck, 4, "Limit", "more than %u variants", VARIANTS_MAX);
            return;
        }
        if (body->b) {
            uint64_t tag = variant_tag(ck->u, v);
            for (uint32_t p = body->a; p != v; p = ck->u->nodes[p].next) {
                if (variant_tag(ck->u, p) == tag) {
                    check_error(ck, 8, "Type", "duplicate enum tag %llu", (unsigned long long)tag);
                    return;
                }
            }
        }
        check_fields(ck, ck->u->nodes[v].a, 0);
    }
}

/* A function's signature as a TY_FN whose variables are the letters of its
 * signature and its untyped parameters, in order of appearance. */
uint32_t fn_sig(struct checker* ck, uint32_t d) {
    struct def* def = &ck->defs[d];
    if (def->type != 0) {
        return def->type;
    }
    uint32_t saved_def = ck->def;
    uint32_t saved_stmt = ck->stmt;
    uint32_t saved_inst = ck->inst;
    ck->def = d;
    ck->stmt = 0;
    ck->inst = 0;
    ck->sigfn = d;
    const struct node* fn = &ck->u->nodes[def->node];
    uint32_t           items[FN_PARAMS_MAX];
    uint32_t           count = 0;
    uint32_t           failed = 0;
    for (uint32_t p = fn->a; p != 0; p = ck->u->nodes[p].next) {
        if (count == FN_PARAMS_MAX) {
            check_error(ck, 4, "Limit", "more than %u parameters", FN_PARAMS_MAX);
            failed = 1;
            break;
        }
        const struct node* param = &ck->u->nodes[p];
        for (uint32_t q = fn->a; q != p; q = ck->u->nodes[q].next) {
            if (tok_eq(ck, ck->u->nodes[q].tok, param->tok)) {
                check_error(
                    ck,
                    6,
                    "Duplicate",
                    "parameter %.*s is defined twice",
                    tok_len(ck, param->tok),
                    tok_text(ck, param->tok));
                failed = 1;
            }
        }
        uint32_t t;
        if (param->a == 0) {
            /* An untyped parameter is a generic one (lang.md 2): a variable
             * of its own, named after it for messages. */
            if (def->nvars == FN_VARS_MAX) {
                check_error(ck, 4, "Limit", "more than %u type variables", FN_VARS_MAX);
                failed = 1;
                t = TY_ERR;
            } else {
                def->vars[def->nvars] = param->tok;
                t = type_new(ck, TY_VAR, def->nvars++, 0);
            }
        } else {
            t = resolve_type(ck, param->a);
        }
        ck->ntype[p] = (uint16_t)t;
        items[count++] = t;
        if (t == TY_ERR) {
            failed = 1;
        }
    }
    uint32_t params = type_list(ck, items, count);
    count = 0;
    for (uint32_t r = fn->b; r != 0; r = ck->u->nodes[r].next) {
        if (count == FN_PARAMS_MAX) {
            check_error(ck, 4, "Limit", "more than %u results", FN_PARAMS_MAX);
            failed = 1;
            break;
        }
        items[count++] = resolve_type(ck, r);
        if (items[count - 1] == TY_ERR) {
            failed = 1;
        }
    }
    uint32_t results = type_list(ck, items, count);
    def->type = failed ? TY_ERR : type_new(ck, TY_FN, params, results);
    ck->sigfn = 0;
    ck->def = saved_def;
    ck->stmt = saved_stmt;
    ck->inst = saved_inst;
    return def->type;
}

/* Whether a parameter of the signature is a block: one with a fn type. */
static uint32_t sig_blocks(const struct checker* ck, uint32_t sig) {
    uint32_t n = 0;
    if (sig == TY_ERR) {
        return 0;
    }
    for (uint32_t l = ck->types[sig].a; l != 0; l = ck->types[l].b) {
        if (ck->types[ck->types[l].a].kind == TY_FN) {
            n++;
        }
    }
    return n;
}

static void check_global(struct checker* ck, uint32_t d) {
    const struct node* g = &ck->u->nodes[ck->defs[d].node];
    uint32_t           t = resolve_type(ck, g->a);
    ck->defs[d].type = t;
    ck->defs[d].needs_init = t != TY_ERR && !global_has_zero(ck, t);
    if (g->b == 0 && ck->defs[d].needs_init) {
        char x[TYPE_STR_MAX];
        check_error(ck, 9, "Missing", "%s has no zero value", type_str(ck, t, x));
    }
    if (g->b == 0 || t == TY_ERR) {
        return;
    }
    ck->stmt = 1;
    struct place pl;
    uint32_t     v = check_expr(ck, g->b, t, 0, &pl);
    if (!type_fits(ck, v, t, 0)) {
        char x[TYPE_STR_MAX];
        char y[TYPE_STR_MAX];
        check_error(ck, 8, "Type", "expected %s, got %s", type_str(ck, t, x), type_str(ck, v, y));
    }
}

/* persist name T: any type here; which types may persist, flat and with a
 * zero value, is the stacks pass's to say, since flatness is (lang/stacks.c
 * walk_defs). */
static void check_persist(struct checker* ck, uint32_t d) {
    const struct node* p = &ck->u->nodes[ck->defs[d].node];
    ck->defs[d].type = resolve_type(ck, p->a);
    uint32_t name = p->b;
    if (name && ck->u->toks[name].len > NAME_MAX_BYTES) {
        check_error(ck, 4, "Limit", "a storage namespace longer than %u bytes", NAME_MAX_BYTES);
    } else if (ck->root && !storage_mask(ck, name)) {
        /* Standalone builds include unused declarations too. Only a use
         * (persist_named) adds the slot to an entry's access masks. */
        if (ck->storage_count == 32) {
            check_error(ck, 4, "Limit", "more than 31 bound storage namespaces");
        } else {
            ck->storage_names[ck->storage_count++] = name;
        }
    }
}

/* Checks a definition once: a type's fields, a global's initializer, a
 * persistent root's type, a constant's type and value (lang/const.c), a
 * function's signature and, when it has no variables and no block
 * parameters, its one instance. */
void check_def(struct checker* ck, uint32_t d) {
    struct def* def = &ck->defs[d];
    if (def->state != DS_NEW) {
        return;
    }
    if (ck->depth == PARSE_DEPTH_MAX) {
        check_error(ck, 4, "Limit", "definitions nest deeper than %u", PARSE_DEPTH_MAX);
        return;
    }
    def->state = DS_CHECKING;
    ck->chain[ck->depth] = d;
    uint32_t     saved_def = ck->def;
    uint32_t     saved_stmt = ck->stmt;
    uint32_t     saved_inst = ck->inst;
    uint32_t     saved_gnode = ck->gnode;
    uint32_t     saved_sigfn = ck->sigfn;
    uint32_t     saved_tdef = ck->tdef;
    struct bind* saved_scope = ck->scope;
    uint32_t     saved_len = ck->scope_len;
    uint32_t     saved_frames = ck->frame_count;
    uint32_t     saved_loops = ck->loop_count;
    ck->depth++;
    ck->def = d;
    ck->stmt = 0;
    ck->inst = 0;
    ck->gnode = 0;
    ck->sigfn = 0;
    ck->tdef = 0;
    /* Rendering and type checking are separate passes. A nested definition
     * gets its own binding table when its caller has locals to preserve. */
    _Static_assert(PARSE_DEPTH_MAX * sizeof ck->outer_scope <= OUT_MAX, "nested scopes fit");
    if (saved_len > 1) {
        ck->scope = (struct bind*)(void*)ck->u->out + (ck->depth - 1) * SCOPE_MAX;
    }
    ck->scope_len = 1;
    ck->frame_count = 0;
    ck->loop_count = 0;
    switch (def->kind) {
        case D_TYPE:    check_type_def(ck, d); break;
        case D_GLOBAL:  check_global(ck, d); break;
        case D_PERSIST: check_persist(ck, d); break;
        case D_CONST:   check_const(ck, d); break;
        case D_FN:      {
            /* Decision: a function with type variables or block parameters
             * is checked once per use, as an instance, so one never called
             * is not checked; a function without a body is a builtin's
             * declaration (lang/names.c declare), which has no instance. */
            uint32_t sig = fn_sig(ck, d);
            if (def->builtin) {
                sys_check_decl(ck, def->builtin - 1, d, sig);
                break;
            }
            if (sig != TY_ERR && def->nvars == 0 && sig_blocks(ck, sig) == 0
                && ck->u->nodes[def->node].c != 0)
            {
                uint32_t none[FN_VARS_MAX] = { 0 };
                def->rooted = 1;
                instance_get(ck, d, none, NULL, 0);
            }
            break;
        }
        case D_VARIANT: check_def(ck, def->owner); break;
        default:        break;
    }
    ck->depth--;
    ck->loop_count = saved_loops;
    ck->frame_count = saved_frames;
    scope_pop(ck, 1);
    ck->scope = saved_scope;
    ck->scope_len = saved_len;
    ck->tdef = saved_tdef;
    ck->sigfn = saved_sigfn;
    ck->gnode = saved_gnode;
    ck->inst = saved_inst;
    ck->stmt = saved_stmt;
    ck->def = saved_def;
    def->state = DS_DONE;
}

/* ---- instances and the call graph ------------------------------------- */

static uint32_t gnode_new(struct checker* ck) {
    if (ck->gnode_count == GNODES_MAX) {
        check_error(ck, 4, "Limit", "more than %u instances", GNODES_MAX);
        return 0;
    }
    uint32_t      g = ck->gnode_count++;
    struct gnode* gn = &ck->gnodes[g];
    memset(gn, 0, sizeof *gn);
    return g;
}

/* The bucket of an instance, by what tells it apart. */
static uint32_t instance_hash(
    uint32_t d, const uint32_t* bindings, const uint32_t* blocks, uint32_t nblocks) {
    uint32_t h = d * 2654435761u;
    for (uint32_t k = 0; k < FN_VARS_MAX; k++) {
        h = (h ^ bindings[k]) * 16777619u;
    }
    for (uint32_t k = 0; k < nblocks; k++) {
        h = (h ^ blocks[k]) * 16777619u;
    }
    return h & (GNODES_MAX - 1);
}

/* The bucket of a block's graph node. */
static uint32_t block_hash(uint32_t block) {
    return (block * 2246822519u) & (GNODES_MAX - 1);
}

/* The instance of d with these bindings and blocks, made when new and, when
 * the function has a body, queued for its check. */
uint32_t instance_get(
    struct checker* ck,
    uint32_t        d,
    const uint32_t* bindings,
    const uint32_t* blocks,
    uint32_t        nblocks) {
    uint32_t h = instance_hash(d, bindings, blocks, nblocks);
    for (uint32_t g = ck->gnode_buckets[h]; g != 0; g = ck->gnodes[g].chain) {
        const struct gnode* gn = &ck->gnodes[g];
        if (gn->kind == G_FN && gn->def == d && gn->nblocks == nblocks
            && memcmp(gn->bindings, bindings, sizeof gn->bindings) == 0
            && memcmp(gn->blocks, blocks, nblocks * sizeof blocks[0]) == 0)
        {
            return g;
        }
    }
    uint32_t g = gnode_new(ck);
    if (g == 0) {
        return 0;
    }
    struct gnode* gn = &ck->gnodes[g];
    gn->kind = G_FN;
    gn->def = d;
    gn->nblocks = (uint8_t)nblocks;
    memcpy(gn->bindings, bindings, sizeof gn->bindings);
    memcpy(gn->blocks, blocks, nblocks * sizeof blocks[0]);
    gn->chain = ck->gnode_buckets[h];
    ck->gnode_buckets[h] = g;
    if (ck->u->nodes[ck->defs[d].node].c != 0) {
        ck->work[ck->work_tail++] = g; /* bounded by GNODES_MAX: one entry per instance */
    }
    return g;
}

/* Bit zero names the default store. Bound names have a slot per program. */
uint32_t storage_mask(struct checker* ck, uint32_t tok) {
    if (!tok) {
        return 1;
    }
    for (uint32_t i = 1; i < ck->storage_count; i++) {
        if (tok_eq(ck, tok, ck->storage_names[i])) {
            return 1u << i;
        }
    }
    return 0;
}

void persist_named(struct checker* ck, uint32_t d, int write) {
    uint32_t tok = d ? ck->u->nodes[ck->defs[d].node].b : 0;
    uint32_t mask = storage_mask(ck, tok);
    if (ck->gnode) {
        ck->gnodes[ck->gnode].reads |= mask;
        if (write)
            ck->gnodes[ck->gnode].writes |= mask;
    } else if (ck->def && ck->defs[ck->def].kind == D_GLOBAL) {
        ck->init_reads |= mask;
        if (write)
            ck->init_writes |= mask;
    }
}

/* The graph node of a block that is a function value: the calls inside it
 * are its edges, and the instance that calls the block has an edge to it.
 * A block can capture a different callback in each enclosing instance. */
uint32_t block_gnode(struct checker* ck, uint32_t block, uint32_t lexical) {
    uint32_t h = block_hash(block);
    int      seen = 0;
    for (uint32_t g = ck->gnode_buckets[h]; g != 0; g = ck->gnodes[g].chain) {
        const struct gnode* gn = &ck->gnodes[g];
        if (gn->kind == G_BLOCK && gn->def == block) {
            if (gn->lexical == lexical)
                return g;
            seen = 1;
        }
    }
    /* A recursive call may pass the same literal in ever deeper environments.
     * Close that edge so the ordinary cycle check diagnoses the recursion.
     * A function's block arguments were all written in the same scope. */
    if (seen) {
        for (uint32_t g = lexical; g != 0;) {
            const struct gnode* gn = &ck->gnodes[g];
            if (gn->kind == G_BLOCK) {
                if (gn->def == block)
                    return g;
                g = gn->lexical;
            } else {
                for (uint32_t i = 0; i < gn->nblocks; i++) {
                    uint32_t arg = gn->blocks[i];
                    if (ck->gnodes[arg].def == block)
                        return arg;
                }
                g = gn->nblocks ? ck->gnodes[gn->blocks[0]].lexical : 0;
            }
        }
    }
    uint32_t g = gnode_new(ck);
    if (g == 0) {
        return 0;
    }
    ck->gnodes[g].kind = G_BLOCK;
    ck->gnodes[g].lexical = lexical;
    ck->gnodes[g].def = block;
    ck->gnodes[g].chain = ck->gnode_buckets[h];
    ck->gnode_buckets[h] = g;
    return g;
}

void edge_add(struct checker* ck, uint32_t from, uint32_t to, int go) {
    if (from == 0 || to == 0) {
        return; /* a failed node: already reported */
    }
    if (ck->edge_count == EDGES_MAX) {
        check_error(ck, 4, "Limit", "more than %u calls", EDGES_MAX);
        return;
    }
    uint32_t     e = ck->edge_count++;
    struct edge* ed = &ck->edges[e];
    ed->to = to;
    ed->stmt = ck->stmt;
    ed->go = (uint8_t)go;
    ed->next = ck->gnodes[from].edges;
    ck->gnodes[from].edges = e;
}

/* A spawn runs in another cell. Keep its edge on a separate list for
 * lang/program.c to determine which spawns name a cell. */
void spawn_add(struct checker* ck, uint32_t from, uint32_t to) {
    if (from == 0 || to == 0) {
        return; /* a failed node, or a spawn outside a function: reported */
    }
    if (ck->edge_count == EDGES_MAX) {
        check_error(ck, 4, "Limit", "more than %u calls", EDGES_MAX);
        return;
    }
    uint32_t     e = ck->edge_count++;
    struct edge* ed = &ck->edges[e];
    ed->to = to;
    ed->stmt = ck->stmt;
    ed->go = 0;
    ed->next = ck->gnodes[from].spawns;
    ck->gnodes[from].spawns = e;
}

/* Checks the body of an instance: its parameters bound with the instance's
 * types, the body against the result. Also what the stacks pass calls to
 * refresh ntype for a generic instance before walking it: on a clean unit
 * it reports nothing and adds no instance. */
void check_instance(struct checker* ck, uint32_t g) {
    struct gnode* gn = &ck->gnodes[g];
    uint32_t      d = gn->def;
    uint32_t      sig = ck->defs[d].type;
    if (sig == TY_ERR) {
        return;
    }
    ck->def = d;
    ck->stmt = 0;
    ck->inst = g;
    ck->gnode = g;
    ck->sigfn = 0;
    ck->scope_len = 1;
    ck->frame_count = 0;
    ck->loop_count = 0;
    const struct node* fn = &ck->u->nodes[ck->defs[d].node];
    uint32_t           result = type_subst(ck, type_results(ck, ck->types[sig].b), gn->bindings);
    uint32_t           blocks = 0, bound = 0;
    uint32_t           l = ck->types[sig].a;
    for (uint32_t p = fn->a; p != 0; p = ck->u->nodes[p].next, l = ck->types[l].b) {
        uint32_t t = type_subst(ck, ck->types[l].a, gn->bindings);
        uint32_t block = 0;
        if (ck->types[t].kind == TY_FN) {
            /* A type variable can become a function type after the
             * call checked the written block parameters. */
            if (blocks == FN_BLOCKS_MAX) {
                check_error(ck, 4, "Limit", "more than %u block parameters", FN_BLOCKS_MAX);
                goto done;
            }
            blocks++;
            /* Only written block parameters consumed a literal in check_args. */
            if (ck->types[ck->types[l].a].kind == TY_FN)
                block = gn->blocks[bound++];
        }
        scope_bind(ck, B_PARAM, ck->u->nodes[p].tok, t, block);
    }
    struct frame* fr = &ck->frames[ck->frame_count++];
    fr->kind = FR_FN;
    fr->result = result;
    fr->bindings = NULL;
    fr->bind_def = 0;
    fr->loops = 0;
    ck->stmt = 1;
    /* Decision: the body of a function without a result is in statement
     * position: its value is dropped, so a bool or opt there is an error. */
    struct place pl;
    uint32_t     t = check_expr(
        ck, fn->c, result == TY_UNIT ? 0 : result, result == TY_UNIT ? X_STMT | X_TOP : X_TOP, &pl);
    if (result != TY_UNIT && !type_fits(ck, t, result, 0)) {
        char x[TYPE_STR_MAX];
        char y[TYPE_STR_MAX];
        check_error(
            ck, 8, "Type", "expected %s, got %s", type_str(ck, result, x), type_str(ck, t, y));
    }
done:
    ck->frame_count = 0;
    scope_pop(ck, 1);
    if (ck->said != NULL && (ck->said[d] == SAID_UNUSED || ck->said[d] == SAID_NOW)) {
        ck->said[d] = SAID_BEFORE; /* one use says what is wrong, not each of hundreds */
    }
    ck->inst = 0;
    ck->gnode = 0;
}

/* Checks every instance queued so far, and those their bodies queue. */
static void drain(struct checker* ck) {
    uint32_t saved_def = ck->def;
    uint32_t saved_stmt = ck->stmt;
    /* Bound: each instance is queued once. */
    while (ck->work_head < ck->work_tail) {
        uint32_t g = ck->work[ck->work_head++];
        if (!ck->gnodes[g].checked) {
            ck->gnodes[g].checked = 1;
            check_instance(ck, g);
        }
    }
    ck->def = saved_def;
    ck->stmt = saved_stmt;
}

/* A cycle in the call graph is recursion, which the memory model forbids
 * (lang.md 3). Depth-first over the graph nodes in creation order, with an
 * explicit stack; a back edge is a cycle, reported at the first function
 * of the cycle and the statement where it calls the next. Decision: a
 * function started with "spawn coro" is on the graph, since its frames would grow
 * without bound; one started with "spawn cell" is not, since it runs in another
 * cell. */
static void report_cycle(
    struct checker* ck, const uint32_t* stack, const uint32_t* via, uint32_t from, uint32_t to) {
    char     msg[512];
    uint32_t len = 0;
    uint32_t first = 0;
    uint32_t first_stmt = 0;
    for (uint32_t i = from; i <= to; i++) {
        const struct gnode* gn = &ck->gnodes[stack[i]];
        if (gn->kind != G_FN) {
            continue;
        }
        if (first == 0) {
            first = gn->def;
            first_stmt = ck->edges[via[i]].stmt;
        }
        char name[DEF_STR_MAX];
        int  n = snprintf(
            msg + len,
            sizeof msg - len,
            "%s%s",
            len == 0 ? "" : " -> ",
            def_str(ck, gn->def, name));
        if (n < 0 || (uint32_t)n >= sizeof msg - len) {
            break;
        }
        len += (uint32_t)n;
    }
    if (first == 0) {
        return; /* blocks alone: cannot happen, a block is called by an instance */
    }
    char name[DEF_STR_MAX];
    ck->def = first;
    ck->stmt = first_stmt;
    check_error(ck, 17, "Recursion", "%s -> %s", msg, def_str(ck, first, name));
}

static void check_cycles(struct checker* ck) {
    uint32_t* stack = ck->work; /* the worklist is drained: its array is free */
    uint32_t* via = ck->work + GNODES_MAX / 2;
    for (uint32_t root = 1; root < ck->gnode_count; root++) {
        if (ck->gnodes[root].color != 0) {
            continue;
        }
        uint32_t top = 0;
        stack[0] = root;
        via[0] = ck->gnodes[root].edges;
        ck->gnodes[root].color = 1;
        /* Bound: every turn advances one node's edge cursor or pops it. */
        while (top != UINT32_MAX) {
            uint32_t e = via[top];
            if (e == 0) {
                ck->gnodes[stack[top]].color = 2;
                top--;
                continue;
            }
            uint32_t to = ck->edges[e].to;
            if (ck->gnodes[to].color == 0) {
                if (top + 1 == GNODES_MAX / 2) {
                    check_error(ck, 4, "Limit", "the call graph is deeper than %u", GNODES_MAX / 2);
                    return;
                }
                top++;
                stack[top] = to;
                via[top] = ck->gnodes[to].edges;
                ck->gnodes[to].color = 1;
                continue;
            }
            if (ck->gnodes[to].color == 1) {
                uint32_t from = top;
                while (stack[from] != to) {
                    from--;
                }
                report_cycle(ck, stack, via, from, top);
            }
            via[top] = ck->edges[e].next;
        }
    }
}

/* ---- the driver ------------------------------------------------------- */

static uint32_t begin(struct checker* ck, struct unit* u, int executable) {
    ck->u = u;
    ck->executable = executable;
    ck->whole_text = 0;
    ck->sites = NULL;
    ck->errors = 0;
    ck->def_count = 0;
    ck->made_first = DEFS_MAX;
    ck->inst_depth = 0;
    ck->inst_field_of = 0;
    ck->inst_refused = 0;
    ck->tdef = 0;
    if (u->made_nodes != 0) {
        u->node_count = u->made_nodes; /* the last check's instances go with its definitions */
        u->made_nodes = 0;
    }
    ck->storage_count = 1;
    ck->raw_store = 0;
    ck->init_reads = ck->init_writes = 0;
    ck->gnode_count = 1; /* index 0 is none */
    memset(&ck->gnodes[0], 0, sizeof ck->gnodes[0]);
    memset(ck->gnode_buckets, 0, sizeof ck->gnode_buckets);
    ck->edge_count = 1; /* index 0 ends a list */
    ck->work_head = 0;
    ck->work_tail = 0;
    ck->scope = ck->outer_scope;
    ck->scope_len = 1;
    memset(ck->unused_reported, 0, (u->tok_count + 7) / 8);
    memset(ck->kept, 0, (u->tok_count + 7) / 8);
    ck->frame_count = 0;
    ck->loop_count = 0;
    ck->def = 0;
    ck->stmt = 0;
    ck->sigfn = 0;
    ck->inst = 0;
    ck->gnode = 0;
    ck->depth = 0;
    ck->var_def = 0;
    ck->conflict = 0;
    ck->source_calls = 0;
    if (!executable)
        ck->source_fields = 0;
    ck->cfield_count = ck->source_fields;
    memset(ck->ntype, 0, sizeof ck->ntype[0] * u->node_count);
    memset(ck->ninst, 0, sizeof ck->ninst[0] * u->node_count);
    if (!executable) {
        memset(u->tok_def, 0xFF, sizeof(uint32_t) * u->tok_count);
        memset(u->ref_ns, 0, sizeof u->ref_ns[0] * u->node_count);
        memset(u->ref_keep, 0, u->node_count);
        memset(u->tok_local, 0, sizeof u->tok_local[0] * u->tok_count);
    }
    types_init(ck);
    names_build(ck);
    /* the builtins' signatures are made when a check starts (check): they
     * read the prelude's MonoTime, and a tree may be begun to be read or
     * edited while that does not check yet */
    ck->sys_ready = false;
    memset(ck->sys_sig, 0, sizeof ck->sys_sig);
    return ck->errors;
}

/* Executable reach stops at each prog reference. Its target has its
 * own checked run. Different names can denote the same code or pin. */
uint32_t program_requirements(const struct checker* ck, uint32_t* out, uint32_t capacity) {
    uint32_t count = 0;
    for (uint32_t d = 1; d < ck->def_count; d++) {
        if (!ck->defs[d].named && !ck->defs[d].binary)
            continue;
        uint32_t i = 0;
        while (i < count
               && (ck->defs[out[i]].binary != ck->defs[d].binary
                   || memcmp(ck->program_hash[out[i]], ck->program_hash[d], 32)))
            i++;
        if (i < count)
            continue;
        if (count == capacity)
            return UINT32_MAX;
        out[count++] = d;
    }
    return count;
}

uint32_t check_begin(struct checker* ck, struct unit* u) {
    ck->said = NULL;
    return begin(ck, u, 0);
}

uint32_t check_program_types(struct checker* ck) {
    if (check(ck))
        return ck->errors;
    if (!ck->errors)
        check_structural(ck);
    return ck->errors;
}

uint32_t check_executable(struct checker* ck, uint32_t root, int whole_text) {
    if (begin(ck, ck->u, 1))
        return ck->errors;
    ck->root = root;
    if (whole_text) {
        for (uint32_t d = 1; d < ck->def_count; d++)
            if (ck->defs[d].kind != D_VARIANT && ck->defs[d].file == 0)
                program_add(ck, d);
    } else {
        program_add(ck, root);
    }
    if (program_reach(ck, NULL))
        return ck->errors;
    return check_program_types(ck);
}

uint32_t check(struct checker* ck) {
    if (!ck->sys_ready) {
        ck->sys_ready = true;
        sys_init(ck);
    }
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        check_def(ck, ck->prog[i]);
        drain(ck);
    }
    fill_instances(ck);
    check_cycles(ck);
    return ck->errors;
}

/* The passes after the checker read types from the nodes, the definitions
 * and the instances, and check an instance again to put its types on the
 * nodes (check_instance). Each such type is made its structure here, once,
 * and a named type is made as its structure from here on (type_of_def), so
 * a check again finds the instance it found: an instance's bucket is
 * keyed by its bindings, which are made their structures too. Two
 * instances that differ only by a name, an id called with a Msg and with
 * an arr byte, are then one key, and a lookup finds the later; both have
 * one body, as two types of one structure given to one function have
 * (lang.md 2, "The two hashes"). */
void check_structural(struct checker* ck) {
    for (uint32_t n = 0; n < ck->u->node_count; n++) {
        if (ck->ntype[n] != 0) {
            ck->ntype[n] = (uint16_t)type_plain(ck, ck->ntype[n]);
        }
    }
    for (uint32_t d = 1; d < ck->def_count; d++) {
        if (ck->defs[d].type != 0) {
            ck->defs[d].type = type_plain(ck, ck->defs[d].type);
        }
    }
    for (uint32_t i = 0; i < SYS_MAX; i++) {
        if (ck->sys_sig[i] != 0) {
            ck->sys_sig[i] = type_plain(ck, ck->sys_sig[i]); /* monotime's MonoTime */
        }
    }
    /* An instance of a generic type is found by its arguments, which are
     * made their structures as an instance's bindings are below: a check
     * again then finds the instance the code has (type_instance). */
    for (uint32_t d = ck->made_first; d < DEFS_MAX; d++) {
        if (def_inst_of(ck, d) != 0) {
            ck->defs[d].inst.args = type_plain(ck, ck->defs[d].inst.args);
        }
    }
    memset(ck->gnode_buckets, 0, sizeof ck->gnode_buckets);
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        struct gnode* gn = &ck->gnodes[g];
        uint32_t      h;
        if (gn->kind == G_FN) {
            for (uint32_t k = 0; k < FN_VARS_MAX; k++) {
                if (gn->bindings[k] != 0) {
                    gn->bindings[k] = type_plain(ck, gn->bindings[k]);
                }
            }
            h = instance_hash(gn->def, gn->bindings, gn->blocks, gn->nblocks);
        } else {
            h = block_hash(gn->def);
        }
        gn->chain = ck->gnode_buckets[h];
        ck->gnode_buckets[h] = g;
    }
    ck->structural = 1;
}
