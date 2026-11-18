/* lang/fmt.c: the canonical rendering of the Garden app language,
 * docs/lang.md section 2, "Syntax": each definition on one line
 * up to 100 columns, otherwise wrapped at statement boundaries with
 * two-space indentation; a record of more than three fields one field per
 * line; comments before the definition they belong to. Parentheses come
 * from precedence, never from the source, so the rendering is a fixed
 * point: render(parse(render(x))) is render(x).
 *
 * A line's end ends a definition and a statement (lang.md 2,
 * "Semicolons"), and the rendering writes no ";": what follows a statement
 * in its list stands on the next line, so a block of two statements or
 * more, and a match or a select of two arms or more, is wrapped however
 * short it is. The two exceptions: a record of no fields, whose last word
 * ends no line, is "rec;", and a head (below), which is one line whatever
 * it holds, parts the items of a list with "; ".
 *
 * A reference to a definition is written in one of three forms (lang.md 2,
 * "Namespaces and files"). As written, for a text alone. Short, for a file
 * of the tree: the fewest words of the definition's namespace that still
 * resolve to it from here, which lang/resolve.c counted, or the full name
 * where no such form reads back as the definition. Full: "@" and
 * every word from the root, "@scene.put", a root definition's being
 * "@name": what the source graph stores and the text hash is over
 * (lang/hash.c), so that what a definition means does not depend on what
 * else exists. A local, a field, a builtin, a type variable and the
 * definition's own name are written as they are in every form, so the "@"
 * is what tells a definition from a field of a local of its namespace's
 * name, and a root definition from a builtin of its name.
 * A file of the tree keeps its entries in the order they were written:
 * its definitions, each with the comments before it, and its free
 * comments, which belong to no definition and the first of which, at the
 * top, is the namespace's. An empty line stands before and after a free
 * comment, and between two definitions unless both are of one kind, a line
 * each and without a comment. The order is the namespace's, as the source
 * graph keeps it (docs/source.md 4), so the file is a function of the
 * namespace. A text alone keeps its order too, with no empty lines.
 *
 * Wrapping: a definition is rendered flat first; when the line passes 100
 * columns or holds a list of two items or more it is rendered again with
 * F_WRAP, which breaks every block, match and select directly inside it
 * one item per line, and each item tries flat in turn at its own
 * indentation. */
#include <string.h>
#include "lang/ast.h"

#define COLUMNS 100u
#define INDENT  2u

#define F_WRAP 1u /* blocks, matches and selects break, one item per line */
#define F_NB                                                    \
    2u /* a "{" would end the expression: a for, while or match \
          header; a construction or a block gets parentheses */
#define F_DANGLE                                               \
    4u /* an if without else gets parentheses: the then branch \
          of an if with one */
#define F_UPPER                                                   \
    8u /* after an upper-case name: Name { begins a construction  \
          (upper_name), so a block gets parentheses, at the start \
          of what follows too */

/* Precedence, loosest first; a child whose level is below what its place
 * needs is parenthesized. An if is open to the right and gets level 0. */
enum {
    P_STMT = 0,
    P_OR,
    P_AND,
    P_CMP,
    P_RANGE,
    P_BOR,
    P_XOR,
    P_BAND,
    P_SHIFT,
    P_ADD,
    P_MUL,
    P_UNARY,
    P_PREFIX,
    P_APP,
    P_ATOM
};

struct fmt {
    struct unit*  u;
    uint32_t      line_start; /* u->out offset where the current line began */
    enum fmt_form form;
    int           own;   /* the definition being rendered is a move's: its own name is renamed */
    int           multi; /* the flat rendering under way holds a list of two items or more */
};

/* ---- output ----------------------------------------------------------- */

static void put(struct fmt* f, const char* s, uint32_t len) {
    struct unit* u = f->u;
    if (u->out_len + len > OUT_MAX) {
        u->out_overflow = 1;
        return;
    }
    memcpy(u->out + u->out_len, s, len);
    u->out_len += len;
}

static void put_s(struct fmt* f, const char* s) {
    put(f, s, (uint32_t)strlen(s));
}

static void put_tok(struct fmt* f, uint32_t tok) {
    const struct tok* t = &f->u->toks[tok];
    put(f, f->u->src + t->off, t->len);
}

static const struct node* at(const struct fmt* f, uint32_t n);

/* A reference to a definition: the name at tok of node n, with the
 * qualifier it was written with or 0. */
static void put_ref(struct fmt* f, uint32_t n, uint32_t tok, uint32_t qual) {
    const struct unit* u = f->u;
    uint32_t           ns = f->form != FMT_WRITTEN && u->ref_ns != NULL ? u->ref_ns[n] : 0;
    if (ns != 0 && f->form == FMT_FULL) {
        const struct tok* t = &u->toks[tok];
        /* Bound: a move's renames, a definition and its constructors. */
        for (uint32_t i = 0; i < u->rename_count; i++) {
            const struct fmt_rename* r = &u->renames[i];
            if (r->ns == ns && strlen(r->name) == t->len
                && memcmp(r->name, u->src + t->off, t->len) == 0)
            {
                put_s(f, "@");
                put_s(f, r->to);
                return;
            }
        }
    }
    if (ns == 0) {
        /* as written: a full name keeps its "@", and one of nothing stays
         * what it was in every form */
        if (u->toks[qual != 0 ? at(f, qual)->tok : tok].full) {
            put_s(f, "@");
        }
        for (uint32_t q = qual; q != 0; q = at(f, q)->next) {
            put_tok(f, at(f, q)->tok);
            put_s(f, ".");
        }
        put_tok(f, tok);
        return;
    }
    uint32_t chain[NS_DEPTH_MAX];
    uint32_t count = 0;
    for (; ns > NS_ROOT && count < NS_DEPTH_MAX; ns = u->nss[ns].parent) {
        chain[count++] = ns; /* innermost first */
    }
    if (f->form == FMT_SHORT && u->ref_keep[n] != REF_KEEP_FULL) {
        count = u->ref_keep[n];
    } else {
        put_s(f, "@"); /* the full form, and a short form that nothing shorter reads back as */
    }
    for (uint32_t i = count; i > 0; i--) {
        put_s(f, u->paths + u->nss[chain[i - 1]].name);
        put_s(f, ".");
    }
    put_tok(f, tok);
}

/* The function a "return ... from" leaves: its name, as the move that
 * renames the function being rendered writes it. */
static void put_from(struct fmt* f, uint32_t tok) {
    const struct unit* u = f->u;
    if (f->own) {
        const struct tok* a = &u->toks[tok];
        const struct tok* b = &u->toks[u->nodes[u->rename_node].tok];
        if (a->len == b->len && memcmp(u->src + a->off, u->src + b->off, a->len) == 0) {
            put_s(f, u->rename_name);
            return;
        }
    }
    put_tok(f, tok);
}

static void newline(struct fmt* f, uint32_t indent) {
    put_s(f, "\n");
    f->line_start = f->u->out_len;
    for (uint32_t i = 0; i < indent * INDENT; i++) {
        put_s(f, " ");
    }
}

static uint32_t col(const struct fmt* f) {
    return f->u->out_len - f->line_start;
}

static const struct node* at(const struct fmt* f, uint32_t n) {
    return &f->u->nodes[n];
}

/* ---- types ------------------------------------------------------------ */

static void fmt_type(struct fmt* f, uint32_t n);

static void fmt_type_list(struct fmt* f, uint32_t n) {
    for (; n != 0; n = at(f, n)->next) {
        fmt_type(f, n);
        if (at(f, n)->next != 0) {
            put_s(f, ", ");
        }
    }
}

static void fmt_type(struct fmt* f, uint32_t n) {
    const struct node* t = at(f, n);
    switch (t->kind) {
        case N_TPRIM: put_tok(f, t->tok); break;
        case N_TNAME: put_ref(f, n, t->tok, t->a); break;
        case N_TCON:
            put_tok(f, t->tok);
            put_s(f, " ");
            fmt_type(f, t->a);
            break;
        case N_TFIX:
            put_tok(f, t->tok);
            put_s(f, " ");
            if (at(f, t->a)->kind == N_NAME) {
                put_ref(f, t->a, at(f, t->a)->tok, at(f, t->a)->a); /* a constant */
            } else {
                put_tok(f, at(f, t->a)->tok);
            }
            put_s(f, " ");
            fmt_type(f, t->b);
            break;
        case N_TFN:
            put_s(f, "(fn");
            if (t->a != 0) {
                put_s(f, " ");
                fmt_type_list(f, t->a);
            }
            if (t->b != 0) {
                put_s(f, " -> ");
                fmt_type_list(f, t->b);
            }
            put_s(f, ")");
            break;
        default: break;
    }
}

/* name type, name type: fn parameters and fields, with the leading space. */
static void fmt_params(struct fmt* f, uint32_t n) {
    for (; n != 0; n = at(f, n)->next) {
        put_s(f, " ");
        put_tok(f, at(f, n)->tok);
        if (at(f, n)->a != 0) {
            put_s(f, " ");
            fmt_type(f, at(f, n)->a);
        }
        if (at(f, n)->b != 0) {
            put_s(f, " in ");
            put_tok(f, at(f, n)->b);
        }
        if (at(f, n)->flags & NF_DEPRECATED) {
            put_s(f, " deprecated");
        }
        if (at(f, n)->next != 0) {
            put_s(f, ",");
        }
    }
}

/* ---- expressions ------------------------------------------------------ */

static int prec(const struct fmt* f, uint32_t n) {
    const struct node* e = at(f, n);
    switch (e->kind) {
        case N_BINARY:
            switch (f->u->toks[e->tok].kind) {
                case T_OROR:    return P_OR;
                case T_ANDAND:  return P_AND;
                case T_BAR:     return P_BOR;
                case T_CARET:   return P_XOR;
                case T_AMP:     return P_BAND;
                case T_SHL:
                case T_SHR:     return P_SHIFT;
                case T_PLUS:
                case T_MINUS:   return P_ADD;
                case T_STAR:
                case T_SLASH:
                case T_PERCENT: return P_MUL;
                default:        return P_CMP;
            }
        case N_RANGE:    return P_RANGE;
        case N_UNARY:    return P_UNARY;
        case N_PREFIX:
        case N_AWAIT:
        case N_AT:
        case N_ASM:
        case N_MATCH:
        case N_SELECT:
        case N_LOOP:
        case N_WHILE:
        case N_FOR:      return P_PREFIX;
        case N_CALL:     return P_APP;
        case N_IF:
        case N_IFLET:
        case N_MULTI:
        case N_LET:
        case N_ASSIGN:
        case N_RETURN:
        case N_BREAK:
        case N_CONTINUE:
        case N_ASSERT:
        case N_PANIC:    return P_STMT;
        default:         return P_ATOM;
    }
}

static void fmt_expr(struct fmt* f, uint32_t n, int need, uint32_t flags, uint32_t indent);

/* A statement, an arm or a case. Flat without F_WRAP; with it, on a line
 * of its own whose indentation the caller emitted: flat if it fits and
 * holds no list of two items or more, else with its blocks broken. */
static void fmt_item(struct fmt* f, uint32_t n, uint32_t flags, uint32_t indent);

/* The statements of a block, the arms of a match or the cases of a select,
 * after the "{" and a block's parameters, to the "}". With F_WRAP a line
 * each, which ends it; without, on the one line with "; " between two,
 * which is noted (f->multi), since a file's form has no ";" and whoever
 * began the flat rendering wraps it instead. */
static void fmt_items(struct fmt* f, uint32_t items, uint32_t flags, uint32_t indent) {
    if (items == 0) {
        put_s(f, " }");
        return;
    }
    for (uint32_t i = items; i != 0; i = at(f, i)->next) {
        if (flags & F_WRAP) {
            newline(f, indent + 1);
        } else if (i == items) {
            put_s(f, " ");
        } else {
            put_s(f, "; ");
            f->multi = 1;
        }
        fmt_item(f, i, flags, indent + 1);
    }
    if (flags & F_WRAP) {
        newline(f, indent);
    } else {
        put_s(f, " ");
    }
    put_s(f, "}");
}

static void fmt_block(struct fmt* f, uint32_t n, uint32_t flags, uint32_t indent) {
    const struct node* b = at(f, n);
    put_s(f, "{");
    for (uint32_t p = b->a; p != 0; p = at(f, p)->next) {
        put_s(f, " ");
        put_tok(f, at(f, p)->tok);
        if (at(f, p)->next == 0) {
            put_s(f, " =>");
        }
    }
    fmt_items(f, b->b, flags, indent);
}

static void fmt_names(struct fmt* f, uint32_t n, const char* sep) {
    for (; n != 0; n = at(f, n)->next) {
        put_tok(f, at(f, n)->tok);
        if (at(f, n)->next != 0) {
            put_s(f, sep);
        }
    }
}

static void fmt_if(struct fmt* f, const struct node* e, uint32_t flags, uint32_t indent) {
    uint32_t keep = flags & (F_WRAP | F_NB);
    put_s(f, "if ");
    if (e->kind == N_IFLET) {
        put_s(f, "let ");
        put_tok(f, e->tok);
        put_s(f, " = ");
    }
    fmt_expr(f, e->a, P_STMT, keep, indent);
    put_s(f, " then ");
    fmt_expr(f, e->b, P_STMT, keep | (e->c != 0 ? F_DANGLE : 0), indent);
    if (e->c != 0) {
        put_s(f, " else ");
        fmt_expr(f, e->c, P_STMT, flags, indent);
    }
}

/* Whether n is an upper-case name, a variant's, a constant's or a type's,
 * qualified or not: the parser reads one followed by "{" as a construction
 * (lang/parse.c parse_atom), so what comes after it in a call, the head's
 * argument or the next one, does not begin with a block. */
static int upper_name(const struct fmt* f, uint32_t n) {
    return at(f, n)->kind == N_NAME && f->u->toks[at(f, n)->tok].kind == T_UPPER;
}

static void fmt_expr(struct fmt* f, uint32_t n, int need, uint32_t flags, uint32_t indent) {
    const struct node* e = at(f, n);
    int                paren = prec(f, n) < need;
    if ((flags & F_NB) && (e->kind == N_CONS || e->kind == N_BLOCK)) {
        paren = 1;
    }
    if ((flags & F_DANGLE) && (e->kind == N_IF || e->kind == N_IFLET) && e->c == 0) {
        paren = 1;
    }
    if ((flags & F_UPPER) && e->kind == N_BLOCK) {
        paren = 1;
    }
    if (paren) {
        put_s(f, "(");
        flags &= ~(F_NB | F_DANGLE | F_UPPER);
    }
    /* what a closed sub-expression inherits */
    uint32_t keep = flags & (F_WRAP | F_NB | F_UPPER);
    uint32_t wrap = flags & F_WRAP;
    switch (e->kind) {
        case N_INT:
        case N_DEC:
        case N_STR:
        case N_BOOL: put_tok(f, e->tok); break;
        case N_NAME: put_ref(f, n, e->tok, e->a); break;
        case N_MULTI:
            /* an item before a comma is parenthesized when it is open to the
             * right: an if's branch is a statement and would take the rest */
            for (uint32_t a = e->a; a != 0; a = at(f, a)->next) {
                int last = at(f, a)->next == 0;
                fmt_expr(f, a, last ? P_STMT : P_OR, last ? flags : keep, indent);
                if (!last) {
                    put_s(f, ", ");
                }
            }
            break;
        case N_FIELD:
            fmt_expr(f, e->a, P_ATOM, keep, indent);
            put_s(f, ".");
            put_tok(f, e->tok);
            break;
        case N_INDEX:
            fmt_expr(f, e->a, P_ATOM, keep, indent);
            put_s(f, "[");
            fmt_expr(f, e->b, P_STMT, wrap, indent);
            put_s(f, "]");
            break;
        case N_RANGE:
            fmt_expr(f, e->a, P_RANGE + 1, keep, indent);
            put_s(f, "..");
            fmt_expr(f, e->b, P_RANGE + 1, flags, indent);
            break;
        case N_CALL:
            fmt_expr(f, e->a, P_ATOM, keep, indent);
            if (e->b == 0) {
                put_s(f, " ()");
            }
            for (uint32_t a = e->b, before = e->a; a != 0; before = a, a = at(f, a)->next) {
                put_s(f, " ");
                fmt_expr(f, a, P_ATOM, keep | (upper_name(f, before) ? F_UPPER : 0), indent);
            }
            break;
        case N_CONS:
            /* a field that is open to the right (an if, whose branch is a
             * statement) is parenthesized, since a comma would be its own */
            put_ref(f, n, e->tok, e->b);
            put_s(f, " {");
            for (uint32_t a = e->a; a != 0; a = at(f, a)->next) {
                put_s(f, " ");
                if (at(f, a)->kind == N_NAMED) {
                    put_tok(f, at(f, a)->tok);
                    put_s(f, " = ");
                    fmt_expr(f, at(f, a)->a, P_OR, wrap, indent);
                } else {
                    fmt_expr(f, a, P_OR, wrap, indent);
                }
                if (at(f, a)->next != 0) {
                    put_s(f, ",");
                }
            }
            put_s(f, " }");
            break;
        case N_BLOCK: fmt_block(f, n, wrap, indent); break;
        case N_UNARY:
            put_tok(f, e->tok);
            fmt_expr(f, e->a, P_UNARY, flags, indent);
            break;
        case N_BINARY:
            fmt_expr(f, e->a, prec(f, n), keep, indent);
            put_s(f, " ");
            put_tok(f, e->tok);
            put_s(f, " ");
            fmt_expr(f, e->b, prec(f, n) + 1, flags, indent);
            break;
        case N_PREFIX:
            put_tok(f, e->tok);
            put_s(f, " ");
            fmt_expr(f, e->a, P_PREFIX, flags, indent);
            break;
        case N_AWAIT:
            put_s(f, "await ");
            for (uint32_t a = e->a; a != 0; a = at(f, a)->next) {
                fmt_expr(f, a, P_PREFIX, at(f, a)->next != 0 ? keep : flags, indent);
                if (at(f, a)->next != 0) {
                    put_s(f, ", ");
                }
            }
            break;
        case N_AT:
            put_s(f, "at ");
            fmt_expr(f, e->a, P_ATOM, keep, indent);
            put_s(f, " ");
            fmt_type(f, e->b);
            break;
        case N_ASM:
            put_s(f, "asm ");
            put_tok(f, at(f, e->a)->tok);
            for (uint32_t a = e->b; a != 0; a = at(f, a)->next) {
                put_s(f, " ");
                put_tok(f, at(f, a)->tok);
            }
            break;
        case N_IF:
        case N_IFLET: fmt_if(f, e, flags, indent); break;
        case N_MATCH:
            put_s(f, "match ");
            fmt_expr(f, e->a, P_STMT, wrap | F_NB, indent);
            put_s(f, " {");
            fmt_items(f, e->b, wrap, indent);
            break;
        case N_SELECT:
            put_s(f, "select {");
            fmt_items(f, e->a, wrap, indent);
            break;
        case N_LOOP:
            put_s(f, "loop ");
            fmt_block(f, e->a, wrap, indent);
            break;
        case N_WHILE:
            put_s(f, "while ");
            fmt_expr(f, e->a, P_STMT, wrap | F_NB, indent);
            put_s(f, " ");
            fmt_block(f, e->b, wrap, indent);
            break;
        case N_FOR:
            put_s(f, "for ");
            put_tok(f, e->tok);
            put_s(f, " in ");
            fmt_expr(f, e->a, P_STMT, wrap | F_NB, indent);
            put_s(f, " ");
            fmt_block(f, e->b, wrap, indent);
            break;
        case N_LET:
            put_tok(f, e->tok);
            put_s(f, " ");
            fmt_names(f, e->a, ", ");
            put_s(f, " = ");
            fmt_expr(f, e->b, P_STMT, flags, indent);
            break;
        case N_ASSIGN:
            fmt_expr(f, e->a, P_STMT, keep, indent);
            put_s(f, " = ");
            fmt_expr(f, e->b, P_STMT, flags, indent);
            break;
        case N_RETURN:
            put_s(f, "return");
            if (e->a != 0) {
                put_s(f, " ");
                fmt_expr(f, e->a, P_STMT, e->b != 0 ? keep : flags, indent);
            }
            if (e->b != 0) {
                put_s(f, " from ");
                put_from(f, at(f, e->b)->tok);
            }
            break;
        case N_BREAK:    put_s(f, "break"); break;
        case N_CONTINUE: put_s(f, "continue"); break;
        case N_ASSERT:
            put_s(f, "assert ");
            fmt_expr(f, e->a, P_STMT, flags, indent);
            break;
        case N_PANIC:
            put_s(f, "panic ");
            fmt_expr(f, e->a, P_STMT, flags, indent);
            break;
        default: break;
    }
    if (paren) {
        put_s(f, ")");
    }
}

/* The head of an arm or a case: "Pat a b => ", "recv ch x => ", "send ch v
 * => ", "default => "; a statement has none. */
static void fmt_item_head(struct fmt* f, uint32_t n, uint32_t flags, uint32_t indent) {
    const struct node* e = at(f, n);
    switch (e->kind) {
        case N_ARM:
            put_ref(f, n, e->tok, e->c);
            for (uint32_t a = e->a; a != 0; a = at(f, a)->next) {
                put_s(f, " ");
                put_tok(f, at(f, a)->tok);
            }
            put_s(f, " => ");
            break;
        case N_CASE:
            put_tok(f, e->tok);
            if (e->a != 0) {
                put_s(f, " ");
                fmt_expr(f, e->a, P_ATOM, flags, indent);
                put_s(f, " ");
                fmt_expr(f, e->b, P_ATOM, flags, indent);
            }
            put_s(f, " => ");
            break;
        default: break;
    }
}

static void fmt_item(struct fmt* f, uint32_t n, uint32_t flags, uint32_t indent) {
    const struct node* e = at(f, n);
    uint32_t           body = e->kind == N_ARM ? e->b : e->kind == N_CASE ? e->c : n;
    uint32_t           mark = f->u->out_len;
    if (flags & F_WRAP) {
        f->multi = 0; /* this item's own flat rendering begins */
    }
    fmt_item_head(f, n, 0, indent);
    fmt_expr(f, body, P_STMT, 0, indent);
    if (!(flags & F_WRAP) || (col(f) <= COLUMNS && !f->multi)) {
        return;
    }
    f->u->out_len = mark;
    fmt_item_head(f, n, F_WRAP, indent);
    fmt_expr(f, body, P_STMT, F_WRAP, indent);
}

/* ---- definitions ------------------------------------------------------ */

/* The text of one line of a comment (lang.md 2, "Lexical"): what follows
 * the "--" and the one space or tab that parts them, without the spaces and
 * tabs at its end. Indentation after that one is the text's own, which is
 * how a nested list and the lines of a code block keep their shape: a
 * comment is Markdown by convention. */
static const char* comment_text(const struct unit* u, uint32_t n, uint32_t* len_out) {
    const struct tok* t = &u->toks[u->nodes[n].tok];
    const char*       s = u->src + t->off + 2; /* after "--" */
    uint32_t          len = t->len - 2;
    while (len > 0 && (s[len - 1] == ' ' || s[len - 1] == '\t' || s[len - 1] == '\r')) {
        len--;
    }
    if (len > 0 && (s[0] == ' ' || s[0] == '\t')) {
        s++;
        len--;
    }
    *len_out = len;
    return s;
}

static void fmt_comment(struct fmt* f, uint32_t n) {
    uint32_t    len = 0;
    const char* s = comment_text(f->u, n, &len);
    put_s(f, "--");
    if (len > 0) {
        put_s(f, " ");
        put(f, s, len);
    }
    newline(f, 0);
}

/* A definition's name where it is defined, or name in its place when one
 * is given: a listing writes the full name there (lang/read.c). */
static void put_name(struct fmt* f, uint32_t tok, const char* name) {
    if (name == NULL && f->own) {
        put_s(f, f->u->rename_name);
    } else if (name != NULL) {
        put_s(f, name);
    } else {
        put_tok(f, tok);
    }
}

static void fmt_fields(struct fmt* f, uint32_t fields, int broken) {
    if (!broken) {
        fmt_params(f, fields);
        return;
    }
    for (uint32_t p = fields; p != 0; p = at(f, p)->next) {
        newline(f, 1);
        put_tok(f, at(f, p)->tok);
        put_s(f, " ");
        fmt_type(f, at(f, p)->a);
        if (at(f, p)->b != 0) {
            put_s(f, " in ");
            put_tok(f, at(f, p)->b);
        }
        if (at(f, p)->flags & NF_DEPRECATED) {
            put_s(f, " deprecated");
        }
        if (at(f, p)->next != 0) {
            put_s(f, ",");
        }
    }
}

/* A type. flat: a record's fields on the one line however many they are,
 * which is how a listing writes it. */
static void fmt_type_def(struct fmt* f, const struct node* d, const char* name, int flat) {
    const struct node* body = at(f, d->a);
    put_s(f, "type ");
    put_name(f, d->tok, name);
    put_s(f, " = ");
    if (body->kind == N_REC) {
        uint32_t count = 0;
        for (uint32_t p = body->a; p != 0; p = at(f, p)->next) {
            count++;
        }
        put_s(f, "rec");
        fmt_fields(f, body->a, count > 3 && !flat);
    } else if (body->kind != N_ENUM) {
        fmt_type(f, d->a); /* a named type's structure */
    } else {
        put_s(f, "enum ");
        for (uint32_t v = body->a; v != 0; v = at(f, v)->next) {
            put_tok(f, at(f, v)->tok);
            fmt_params(f, at(f, v)->a);
            if (at(f, v)->next != 0) {
                put_s(f, " | ");
            }
        }
    }
}

static void fmt_persist(struct fmt* f, const struct node* d, const char* name) {
    put_s(f, "persist ");
    put_name(f, d->tok, name);
    put_s(f, " ");
    fmt_type(f, d->a);
}

/* The header of a fn, global or const: what stands before its body or its
 * value. */
static void fmt_def_head(struct fmt* f, const struct node* d, const char* name) {
    if (d->kind == N_CONST) {
        put_s(f, "const ");
        put_name(f, d->tok, name);
        put_s(f, " ");
        fmt_type(f, d->a);
    } else if (d->kind == N_FN) {
        if (d->flags & NF_RAW) {
            put_s(f, "raw ");
        }
        put_s(f, "fn ");
        put_name(f, d->tok, name);
        fmt_params(f, d->a);
        if (d->b != 0) {
            put_s(f, " -> ");
            fmt_type_list(f, d->b);
        }
    } else {
        put_s(f, "global ");
        put_name(f, d->tok, name);
        put_s(f, " ");
        fmt_type(f, d->a);
        for (uint32_t a = d->c; a != 0; a = at(f, a)->next) {
            put_s(f, at(f, a)->kind == N_ALIGN ? " align " : " section ");
            put_tok(f, at(f, at(f, a)->a)->tok);
        }
    }
}

/* A fn, global or const: its header and its body, flat or wrapped. */
static void fmt_def_body(struct fmt* f, const struct node* d, uint32_t flags) {
    fmt_def_head(f, d, NULL);
    uint32_t body = d->kind == N_FN ? d->c : d->b; /* a global's or a const's value is b */
    if (body != 0) {
        put_s(f, " = ");
        fmt_expr(f, body, P_STMT, flags, 0);
    }
}

static void fmt_def(struct fmt* f, uint32_t n) {
    const struct node* d = at(f, n);
    f->own = f->form == FMT_FULL && f->u->rename_name != NULL && n == f->u->rename_node;
    for (uint32_t c = d->d; c != 0; c = at(f, c)->next) {
        fmt_comment(f, c);
    }
    switch (d->kind) {
        case N_TYPE:
            fmt_type_def(f, d, NULL, 0);
            if (at(f, d->a)->kind == N_REC && at(f, d->a)->a == 0) {
                /* a line that ends after rec goes on with the fields
                 * (lang/lex.c ends_line), so a record of none says its end */
                put_s(f, ";");
            }
            break;
        case N_PERSIST: fmt_persist(f, d, NULL); break;
        default:        {
            uint32_t mark = f->u->out_len;
            f->multi = 0;
            fmt_def_body(f, d, 0);
            if (col(f) > COLUMNS || f->multi) {
                f->u->out_len = mark;
                fmt_def_body(f, d, F_WRAP);
            }
            break;
        }
    }
    newline(f, 0);
}

static void fmt_begin(struct fmt* f, struct unit* u, enum fmt_form form) {
    f->u = u;
    f->line_start = 0;
    f->form = form;
    f->own = 0;
    f->multi = 0;
    u->out_len = 0;
    u->out_overflow = 0;
}

/* Whether an empty line parts two definitions that follow one another in a
 * file of the tree, by what they are: when they are of different kinds, a
 * type and a constant, or either has a comment. fmt_file adds the third
 * reason, that either takes more than one line. So a run of one kind, a
 * line each and nothing to say, a table of constants, stays together, and
 * whatever is larger stands apart. */
static int parted(const struct unit* u, uint32_t a, uint32_t b) {
    return u->nodes[a].kind != u->nodes[b].kind || u->nodes[a].d != 0 || u->nodes[b].d != 0;
}

/* The lines of u->out from the offset from to its end. */
static uint32_t lines_from(const struct unit* u, uint32_t from) {
    uint32_t lines = 0;
    for (uint32_t i = from; i < u->out_len; i++) {
        lines += u->out[i] == '\n';
    }
    return lines;
}

/* Whether a free comment says nothing: every line of it a bare "--". */
int fmt_free_empty(const struct unit* u, uint32_t e) {
    for (uint32_t c = u->nodes[e].a; c != 0; c = u->nodes[c].next) {
        const struct tok* t = &u->toks[u->nodes[c].tok];
        /* Bound: the bytes of the line. */
        for (uint32_t i = 2; i < t->len; i++) {
            char ch = u->src[t->off + i];
            if (ch != ' ' && ch != '\t' && ch != '\r') {
                return 0;
            }
        }
    }
    return 1;
}

void fmt_file(struct unit* u, uint32_t file, enum fmt_form form) {
    struct fmt f;
    fmt_begin(&f, u, form);
    uint32_t first = u->files[file].entries;
    /* An empty comment at the top says that the namespace has none and
     * that the free comment after it is a heading; with no free comment
     * after it there is nothing to tell apart, and it is not written. */
    if (first != 0 && u->nodes[first].kind == N_FREE && fmt_free_empty(u, first)
        && (u->nodes[first].next == 0 || u->nodes[u->nodes[first].next].kind != N_FREE))
    {
        first = u->nodes[first].next;
    }
    uint32_t before = 0;      /* the entry before, 0 at the first */
    int      before_long = 0; /* it is a definition that took more than one line */
    /* Bound: the file's entries, which the parser counted. */
    for (uint32_t e = first; e != 0; before = e, e = u->nodes[e].next) {
        if (u->nodes[e].kind == N_FREE) {
            /* An empty line parts it from a definition before it and from
             * whatever follows it, which is what makes it free. */
            if (before != 0 && u->nodes[before].kind != N_FREE) {
                newline(&f, 0);
            }
            if (e == first && fmt_free_empty(u, e)) {
                /* the empty comment at the top has one form */
                put_s(&f, "--");
                newline(&f, 0);
            } else {
                for (uint32_t c = u->nodes[e].a; c != 0; c = u->nodes[c].next) {
                    fmt_comment(&f, c);
                }
            }
            if (u->nodes[e].next != 0) {
                newline(&f, 0);
            }
            before_long = 0;
            continue;
        }
        /* Rendered to see how long it is, and once more after the empty
         * line when one parts it from the definition before. */
        uint32_t mark = u->out_len;
        fmt_def(&f, e);
        int is_long = lines_from(u, mark) > 1;
        if (before != 0 && u->nodes[before].kind != N_FREE && form != FMT_WRITTEN
            && (before_long || is_long || parted(u, before, e)))
        {
            u->out_len = mark;
            newline(&f, 0);
            fmt_def(&f, e);
        }
        before_long = is_long;
    }
    for (uint32_t c = u->files[file].tail; c != 0; c = u->nodes[c].next) {
        fmt_comment(&f, c);
    }
}

void fmt_one(struct unit* u, uint32_t def, enum fmt_form form) {
    struct fmt f;
    fmt_begin(&f, u, form);
    fmt_def(&f, def);
}

/* ---- listings (lang/main.c, lang/read.c) --------------------------------- */

/* The head of a definition on one line: all of it but a function's body and
 * a global's value. A type and a constant are whole: a record's fields and
 * a constant's value are what a reader of the name needs. */
static void head(struct fmt* f, uint32_t n, const char* name) {
    const struct node* d = at(f, n);
    switch (d->kind) {
        case N_TYPE:    fmt_type_def(f, d, name, 1); break;
        case N_PERSIST: fmt_persist(f, d, name); break;
        case N_CONST:
            fmt_def_head(f, d, name);
            put_s(f, " = ");
            fmt_expr(f, d->b, P_STMT, 0, 0);
            break;
        default: fmt_def_head(f, d, name); break;
    }
}

/* The first sentence of a comment, lines its lines: the text up to the
 * first ".", "!" or "?" that a space or the line's end follows, the mark
 * with it, or the whole first paragraph when it has none; the lines joined
 * by a space. Returns whether there was any text.
 * Decision: a mark inside a sentence, "e.g. this", ends it early. A listing
 * says what a definition is in a line; the whole comment is show's. */
static int sentence(struct fmt* f, uint32_t lines) {
    int any = 0;
    for (uint32_t c = lines; c != 0; c = at(f, c)->next) {
        uint32_t    len = 0;
        const char* s = comment_text(f->u, c, &len);
        /* a line's own indentation is its place in the comment, not the
         * sentence's */
        while (len > 0 && (s[0] == ' ' || s[0] == '\t')) {
            s++;
            len--;
        }
        if (len == 0) {
            if (any) {
                break; /* the paragraph ended */
            }
            continue;
        }
        if (any) {
            put_s(f, " ");
        }
        any = 1;
        /* Bound: the bytes of the line. */
        for (uint32_t i = 0; i < len; i++) {
            if ((s[i] == '.' || s[i] == '!' || s[i] == '?') && (i + 1 == len || s[i + 1] == ' ')) {
                put(f, s, i + 1);
                return 1;
            }
        }
        put(f, s, len);
    }
    return any;
}

/* "  -- " and the first sentence of the comment, or nothing without one. */
static void put_sentence(struct fmt* f, uint32_t lines) {
    uint32_t mark = f->u->out_len;
    put_s(f, "  -- ");
    if (!sentence(f, lines)) {
        f->u->out_len = mark;
    }
}

/* The comment of namespace ns: the free comment at the top of its file, its
 * lines; 0 when it has no file or says nothing there. */
static uint32_t ns_comment(const struct unit* u, uint32_t ns) {
    for (uint32_t i = 0; i < u->file_count; i++) {
        uint32_t first = u->files[i].entries;
        if (u->files[i].ns == ns && first != 0 && u->nodes[first].kind == N_FREE
            && !fmt_free_empty(u, first))
        {
            return u->nodes[first].a;
        }
    }
    return 0;
}

/* A rendering continued where u->out ends, in the short form. */
static void fmt_more(struct fmt* f, struct unit* u) {
    f->u = u;
    f->line_start = u->out_len;
    f->form = FMT_SHORT;
    f->own = 0;
    f->multi = 0;
}

void fmt_free(struct unit* u, uint32_t e) {
    struct fmt f;
    fmt_more(&f, u);
    for (uint32_t c = u->nodes[e].a; c != 0; c = u->nodes[c].next) {
        fmt_comment(&f, c);
    }
}

void fmt_start(struct unit* u) {
    u->out_len = 0;
    u->out_overflow = 0;
}

void fmt_text(struct unit* u, const char* s) {
    struct fmt f;
    fmt_more(&f, u);
    put_s(&f, s);
}

void fmt_head(struct unit* u, uint32_t def, const char* name) {
    struct fmt f;
    fmt_more(&f, u);
    head(&f, def, name);
}

void fmt_comments(struct unit* u, uint32_t def) {
    struct fmt f;
    fmt_more(&f, u);
    for (uint32_t c = u->nodes[def].d; c != 0; c = u->nodes[c].next) {
        fmt_comment(&f, c);
    }
}

void fmt_list(struct unit* u, uint32_t ns, const uint8_t* hashes) {
    static const char hex[] = "0123456789abcdef";
    struct fmt        f;
    char              name[NS_DEPTH_MAX * (NAME_MAX_BYTES + 1)];
    int               any = 0;        /* a line was written */
    int               after_free = 0; /* the entry before was a free comment */
    uint32_t          defs = 0;       /* definitions listed so far */
    fmt_begin(&f, u, FMT_SHORT);
    for (uint32_t i = 0; i < u->file_count; i++) {
        if (u->files[i].ns != ns) {
            continue;
        }
        /* Bound: the file's entries, which the parser counted. */
        for (uint32_t e = u->files[i].entries; e != 0; e = u->nodes[e].next) {
            if (e == u->files[i].entries && u->nodes[e].kind == N_FREE && fmt_free_empty(u, e)) {
                continue; /* the mark at the top that the namespace has no comment */
            }
            if (any && (after_free || u->nodes[e].kind == N_FREE)) {
                newline(&f, 0); /* an empty line parts a free comment from its neighbours */
            }
            after_free = u->nodes[e].kind == N_FREE;
            any = 1;
            if (after_free) {
                for (uint32_t c = u->nodes[e].a; c != 0; c = u->nodes[c].next) {
                    fmt_comment(&f, c);
                }
                continue;
            }
            if (hashes != NULL) {
                char digits[2 * 32 + 1];
                for (uint32_t i = 0; i < 32; i++) {
                    digits[2 * i] = hex[hashes[32 * defs + i] >> 4];
                    digits[2 * i + 1] = hex[hashes[32 * defs + i] & 15];
                }
                digits[64] = ' ';
                put(&f, digits, sizeof digits);
            }
            defs++;
            head(&f, e, NULL);
            put_sentence(&f, u->nodes[e].d);
            newline(&f, 0);
        }
    }
    int gap = any; /* an empty line is owed before the first namespace */
    for (uint32_t child = NS_ROOT + 1; child < u->ns_count; child++) {
        if (u->nss[child].parent != ns) {
            continue;
        }
        if (gap) {
            newline(&f, 0);
            gap = 0;
        }
        put_s(&f, "namespace ");
        put_s(&f, ns_str(u, child, name, sizeof name));
        put_sentence(&f, ns_comment(u, child));
        newline(&f, 0);
    }
}
