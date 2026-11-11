/* lang/fmt.c: the canonical rendering of the Garden app language,
 * docs/lang.md section 2, "Syntax": each definition on one line
 * up to 100 columns, otherwise wrapped at statement boundaries with
 * two-space indentation; a record of more than three fields one field per
 * line; comments before the definition they belong to. Parentheses come
 * from precedence, never from the source, so the rendering is a fixed
 * point: render(parse(render(x))) is render(x).
 *
 * A reference to a definition is written in one of three forms (lang.md 2,
 * "Namespaces and files"). As written, for a text alone. Short, for a file
 * of the tree: the fewest words of the definition's namespace that still
 * resolve to it from here, which lang/resolve.c counted. Full: every word
 * from the root, what the source graph stores and hashes, so that what a
 * definition means does not depend on what else exists. A local, a field,
 * a builtin, a type variable and the definition's own name are written as
 * they are in every form.
 * A file of the tree begins with its namespace's comment, the comments at
 * its top and those after its last definition, and an empty line; then its
 * definitions in the order of their names' bytes, each with the comments
 * before it, and an empty line between two unless both are of one kind,
 * a line each and without a comment: a namespace is a comment and a set of
 * names, and the source graph keeps no other order (docs/source.md 4), so the file is a function of
 * the namespace alone. A text alone keeps the order it was written in and its comments where they
 * were. Decision: the full form is refused, with a message, where a local has the name of the first
 * word of a full name: "scene.put" would read as a field of the local scene. How the hashed bytes
 * tell the two apart is for the step that hashes them (docs/source_plan.md L2).
 *
 * Wrapping: a definition is rendered flat first; when the line passes 100
 * columns it is rendered again with F_WRAP, which breaks every block, match
 * and select directly inside it one item per line, and each item tries flat
 * in turn at its own indentation. */
#include <stdio.h>
#include <stdlib.h>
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

/* Precedence, loosest first; a child whose level is below what its place
 * needs is parenthesized. An if is open to the right and gets level 0. */
enum { P_STMT = 0, P_OR, P_AND, P_CMP, P_RANGE, P_ADD, P_MUL, P_UNARY, P_PREFIX, P_APP, P_ATOM };

struct fmt {
    struct unit*  u;
    uint32_t      line_start; /* u->out offset where the current line began */
    enum fmt_form form;
    uint32_t      hidden; /* FMT_FULL: the token of a name a local hides the namespace of */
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
    if (ns == 0) {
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
    if (f->form == FMT_SHORT) {
        count = u->ref_keep[n] & ~REF_HIDDEN;
    } else if ((u->ref_keep[n] & REF_HIDDEN) && f->hidden == 0) {
        f->hidden = tok;
    }
    for (uint32_t i = count; i > 0; i--) {
        put_s(f, u->paths + u->nss[chain[i - 1]].name);
        put_s(f, ".");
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

/* A statement, an arm or a case with its ";". Flat without F_WRAP; with
 * it, on a line of its own whose indentation the caller emitted: flat if
 * it fits, else with its blocks broken. */
static void fmt_item(struct fmt* f, uint32_t n, uint32_t flags, uint32_t indent);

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
    if (b->b == 0) {
        put_s(f, " }");
        return;
    }
    for (uint32_t s = b->b; s != 0; s = at(f, s)->next) {
        if (flags & F_WRAP) {
            newline(f, indent + 1);
        } else {
            put_s(f, " ");
        }
        fmt_item(f, s, flags, indent + 1);
    }
    if (flags & F_WRAP) {
        newline(f, indent);
    } else {
        put_s(f, " ");
    }
    put_s(f, "}");
}

/* The arms of a match or the cases of a select, after the "{". */
static void fmt_items(struct fmt* f, uint32_t items, uint32_t flags, uint32_t indent) {
    if (items == 0) {
        put_s(f, " }");
        return;
    }
    for (uint32_t i = items; i != 0; i = at(f, i)->next) {
        if (flags & F_WRAP) {
            newline(f, indent + 1);
        } else {
            put_s(f, " ");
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

static void fmt_expr(struct fmt* f, uint32_t n, int need, uint32_t flags, uint32_t indent) {
    const struct node* e = at(f, n);
    int                paren = prec(f, n) < need;
    if ((flags & F_NB) && (e->kind == N_CONS || e->kind == N_BLOCK)) {
        paren = 1;
    }
    if ((flags & F_DANGLE) && (e->kind == N_IF || e->kind == N_IFLET) && e->c == 0) {
        paren = 1;
    }
    if (paren) {
        put_s(f, "(");
        flags &= ~(F_NB | F_DANGLE);
    }
    uint32_t keep = flags & (F_WRAP | F_NB); /* what a closed sub-expression inherits */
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
            for (uint32_t a = e->b; a != 0; a = at(f, a)->next) {
                put_s(f, " ");
                fmt_expr(f, a, P_ATOM, keep, indent);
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
                put_tok(f, at(f, e->b)->tok);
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
static void fmt_item_head(struct fmt* f, uint32_t n, uint32_t indent) {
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
                fmt_expr(f, e->a, P_ATOM, 0, indent);
                put_s(f, " ");
                fmt_expr(f, e->b, P_ATOM, 0, indent);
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
    fmt_item_head(f, n, indent);
    fmt_expr(f, body, P_STMT, 0, indent);
    put_s(f, ";");
    if (!(flags & F_WRAP) || col(f) <= COLUMNS) {
        return;
    }
    f->u->out_len = mark;
    fmt_item_head(f, n, indent);
    fmt_expr(f, body, P_STMT, F_WRAP, indent);
    put_s(f, ";");
}

/* ---- definitions ------------------------------------------------------ */

/* One line of a comment (lang.md 2, "Lexical"): what follows the "--" and
 * the one space or tab that parts them, without the spaces and tabs at its
 * end. Indentation after that one is the text's own, which is how a nested
 * list and the lines of a code block keep their shape: a comment is
 * Markdown by convention. */
static void fmt_comment(struct fmt* f, uint32_t n) {
    const struct tok* t = &f->u->toks[at(f, n)->tok];
    const char*       s = f->u->src + t->off + 2; /* after "--" */
    uint32_t          len = t->len - 2;
    while (len > 0 && (s[len - 1] == ' ' || s[len - 1] == '\t' || s[len - 1] == '\r')) {
        len--;
    }
    if (len > 0 && (s[0] == ' ' || s[0] == '\t')) {
        s++;
        len--;
    }
    put_s(f, "--");
    if (len > 0) {
        put_s(f, " ");
        put(f, s, len);
    }
    newline(f, 0);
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
        if (at(f, p)->next != 0) {
            put_s(f, ",");
        }
    }
}

static void fmt_type_def(struct fmt* f, const struct node* d) {
    const struct node* body = at(f, d->a);
    put_s(f, "type ");
    put_tok(f, d->tok);
    put_s(f, " = ");
    if (body->kind == N_REC) {
        uint32_t count = 0;
        for (uint32_t p = body->a; p != 0; p = at(f, p)->next) {
            count++;
        }
        put_s(f, "rec");
        fmt_fields(f, body->a, count > 3);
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
    put_s(f, ";");
}

/* The header of a fn, global or const and its body, flat or wrapped. */
static void fmt_def_body(struct fmt* f, const struct node* d, uint32_t flags) {
    if (d->kind == N_CONST) {
        put_s(f, "const ");
        put_tok(f, d->tok);
        put_s(f, " ");
        fmt_type(f, d->a);
    } else if (d->kind == N_FN) {
        if (d->flags & NF_RAW) {
            put_s(f, "raw ");
        }
        put_s(f, "fn ");
        put_tok(f, d->tok);
        fmt_params(f, d->a);
        if (d->b != 0) {
            put_s(f, " -> ");
            fmt_type_list(f, d->b);
        }
    } else {
        put_s(f, "global ");
        put_tok(f, d->tok);
        put_s(f, " ");
        fmt_type(f, d->a);
        for (uint32_t a = d->c; a != 0; a = at(f, a)->next) {
            put_s(f, at(f, a)->kind == N_ALIGN ? " align " : " section ");
            put_tok(f, at(f, at(f, a)->a)->tok);
        }
    }
    uint32_t body = d->kind == N_FN ? d->c : d->b; /* a global's or a const's value is b */
    if (body != 0) {
        put_s(f, " = ");
        fmt_expr(f, body, P_STMT, flags, 0);
    }
    put_s(f, ";");
}

static void fmt_def(struct fmt* f, uint32_t n) {
    const struct node* d = at(f, n);
    for (uint32_t c = d->d; c != 0; c = at(f, c)->next) {
        fmt_comment(f, c);
    }
    switch (d->kind) {
        case N_TYPE: fmt_type_def(f, d); break;
        case N_PERSIST:
            put_s(f, "persist ");
            put_tok(f, d->tok);
            put_s(f, " ");
            fmt_type(f, d->a);
            put_s(f, " ");
            put_tok(f, at(f, d->b)->tok);
            put_s(f, ";");
            break;
        default: {
            uint32_t mark = f->u->out_len;
            fmt_def_body(f, d, 0);
            if (col(f) > COLUMNS) {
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
    f->hidden = 0;
    u->out_len = 0;
    u->out_overflow = 0;
}

/* 0, said, when the full form met a name it cannot write; what names
 * the file or the definition rendered. */
static int fmt_end(const struct fmt* f, const char* what) {
    const struct unit* u = f->u;
    if (f->hidden != 0) {
        const struct tok* t = &u->toks[f->hidden];
        fprintf(
            stderr,
            "lang: %s: the full form cannot name %.*s: a local has the name of its namespace\n",
            what,
            (int)t->len,
            u->src + t->off);
        return 0;
    }
    return 1;
}

/* qsort takes no argument for its order: the unit whose names it compares. */
static const struct unit* order_unit;

/* By the bytes of the names, a shorter name before one it begins; two of
 * one name, which the checker refuses, in the order written. */
static int def_order(const void* a, const void* b) {
    uint32_t          da = *(const uint32_t*)a;
    uint32_t          db = *(const uint32_t*)b;
    const struct tok* ta = &order_unit->toks[order_unit->nodes[da].tok];
    const struct tok* tb = &order_unit->toks[order_unit->nodes[db].tok];
    int               c = memcmp(
        order_unit->src + ta->off,
        order_unit->src + tb->off,
        ta->len < tb->len ? ta->len : tb->len);
    if (c != 0) {
        return c;
    }
    if (ta->len != tb->len) {
        return ta->len < tb->len ? -1 : 1;
    }
    return da < db ? -1 : da > db;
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

int fmt_file(struct unit* u, uint32_t file, enum fmt_form form) {
    /* One file's definitions at a time, so static; the parser keeps a file
     * within NS_DEFS_MAX. */
    static uint32_t order[NS_DEFS_MAX];
    uint32_t        count = 0;
    struct fmt      f;
    fmt_begin(&f, u, form);
    for (uint32_t d = u->files[file].defs; d != 0 && count < NS_DEFS_MAX; d = u->nodes[d].next) {
        order[count++] = d;
    }
    uint32_t tail = u->files[file].tail;
    if (form != FMT_WRITTEN) {
        order_unit = u;
        qsort(order, count, sizeof order[0], def_order);
        /* the namespace's comment: the top's lines, then the end's */
        uint32_t head = u->files[file].head;
        for (uint32_t c = head; c != 0; c = u->nodes[c].next) {
            fmt_comment(&f, c);
        }
        for (uint32_t c = tail; c != 0; c = u->nodes[c].next) {
            fmt_comment(&f, c);
        }
        if ((head != 0 || tail != 0) && count != 0) {
            newline(&f, 0); /* the empty line that ends it */
        }
        tail = 0;
    }
    int before_long = 0; /* the definition before took more than one line */
    for (uint32_t i = 0; i < count; i++) {
        /* Rendered to see how long it is, and once more after the empty
         * line when one parts it from the definition before. */
        uint32_t mark = u->out_len;
        fmt_def(&f, order[i]);
        int is_long = lines_from(u, mark) > 1;
        if (i != 0 && form != FMT_WRITTEN
            && (before_long || is_long || parted(u, order[i - 1], order[i])))
        {
            u->out_len = mark;
            newline(&f, 0);
            fmt_def(&f, order[i]);
        }
        before_long = is_long;
    }
    for (uint32_t c = tail; c != 0; c = u->nodes[c].next) {
        fmt_comment(&f, c);
    }
    return fmt_end(&f, u->paths + u->files[file].path);
}

int fmt_one(struct unit* u, uint32_t file, uint32_t def, enum fmt_form form) {
    struct fmt f;
    fmt_begin(&f, u, form);
    fmt_def(&f, def);
    /* the definition by its full name */
    char              what[NS_DEPTH_MAX * (NAME_MAX_BYTES + 1) + NAME_MAX_BYTES + 1];
    const struct tok* t = &u->toks[u->nodes[def].tok];
    ns_str(u, u->files[file].ns, what, sizeof what);
    size_t len = strlen(what);
    snprintf(
        what + len, sizeof what - len, "%s%.*s", len != 0 ? "." : "", (int)t->len, u->src + t->off);
    return fmt_end(&f, what);
}
