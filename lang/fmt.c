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
 * where no such form reads back as the definition, or where that form
 * would join the number before it (joins_number). Full: "@" and
 * every word from the root, "@scene.put", a root definition's being
 * "@name": what the source graph stores and the text hash is over
 * (lang/hash.c), so that what a definition means does not depend on what
 * else exists. A local, a field, a builtin, a type variable and the
 * definition's own name are written as they are in every form, so the "@"
 * is what tells a definition from a field of a local of its namespace's
 * name, and a root definition from a builtin of its name. A construction
 * that is an argument at a parameter of its type, where braces read back
 * as one, is written with no name in the short form (nameless); the full
 * form writes the name, a construction written with none its type's.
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
 * indentation.
 *
 * A definition shown at a width (fmt_shown, fmt_head with columns; lang
 * show) is laid out for a reader, never stored: the same wrapping at that
 * width, and in the broken rendering, F_WRAP's, whatever still passes it
 * breaks where a line may go on (lang.md 2, "Semicolons"): a record's
 * fields, an enum's variants and a construction's fields a line each, a
 * fn's parameters a line each after the first, two deeper, and an
 * expression after an operator, "=", "then", "else" or "=>", one deeper.
 * A call's arguments stand side by side and a line that ends after one
 * ends the statement, so a call breaks only inside an argument. Every
 * break is decided on a flat rendering of what follows it, so the
 * loosest comes first. With no width, f->fit is 0 and none of this runs:
 * the canonical form, which the text hash is over, is unchanged. */
#include <stdio.h>
#include <string.h>
#include "lang/project.h"
#include "lang/ast.h"

#define COLUMNS 100u
#define INDENT  2u

#define F_IN    128u /* a prefix on the right could absorb the following in clause */
#define F_BODY  64u  /* a leading brace would start the function block */
#define F_COMMA 32u  /* an await on the right would absorb the following comma */
#define F_WRAP  1u   /* blocks, matches and selects break, one item per line */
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
#define F_CHAIN                                                \
    16u /* fitting: an else if on a line of its own, where the \
           else ifs after it stand too */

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
    struct projection* projection; /* only while projecting one definition */
    struct unit*       u;
    uint32_t           line_start;  /* u->out offset where the current line began */
    uint32_t           line_quotes; /* editable identifier delimiters emitted on this line */
    enum fmt_form      form;
    int                own; /* the definition being rendered is a move's: its own name is renamed */
    int                multi;  /* the flat rendering under way holds a list of two items or more */
    uint32_t           width;  /* the columns a line is to fit, COLUMNS for the canonical form */
    int                fit;    /* a width was asked for: lists and expressions break to fit it */
    int                apart;  /* a name that would join the number before it is kept apart */
    int                joined; /* without apart: one was not (fmt_code) */
    uint32_t           tail;   /* fitting: the columns that follow the expression rendered on its */
                               /* line, " then" after a condition, " &&" after a left operand */
};

/* A place in the rendering to come back to: where u->out ended and where
 * its line began. */
struct place {
    uint32_t len;
    uint32_t line_start;
    uint32_t line_quotes;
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

static void put_word(struct fmt* f, const char* word, uint32_t len) {
    if (f->form != FMT_STORED && len == 3 && !memcmp(word, "use", 3)) {
        uint32_t mark = f->u->out_len;
        put_s(f, "`use`");
        if (f->u->out_len > mark)
            f->line_quotes += 2;
    } else
        put(f, word, len);
}

static void put_tok(struct fmt* f, uint32_t tok) {
    const struct tok* t = &f->u->toks[tok];
    if (t->kind == T_LOWER)
        put_word(f, f->u->src + t->off, t->len);
    else
        put(f, f->u->src + t->off, t->len);
}

static const struct node* at(const struct fmt* f, uint32_t n);

/* Write exactly the trailing namespace words selected by the resolver or
 * projector. REF_KEEP_FULL includes the root marker. */
static void put_namespace(struct fmt* f, uint32_t ns, uint8_t words) {
    uint32_t chain[NS_DEPTH_MAX];
    uint32_t count = 0;
    if (words == REF_KEEP_FULL)
        put_s(f, "@");
    while (ns > NS_ROOT && count < words) {
        if (f->form == FMT_STORED && ns == f->u->move_ns) {
            put_s(f, f->u->move_path);
            if (count)
                put_s(f, ".");
            break;
        }
        chain[count++] = ns;
        ns = f->u->nss[ns].parent;
    }
    while (count) {
        const char* name = f->u->paths + f->u->nss[chain[--count]].name;
        put_word(f, name, (uint32_t)strlen(name));
        if (count)
            put_s(f, ".");
    }
}

/* Whether the name at tok, written after words words of ns, would be read
 * as one with the number before it: after the number 0, a first word that
 * begins with x makes a hexadecimal number (lang/lex.c lex_number). Only a
 * unit stands directly after a number. */
static int joins_number(const struct fmt* f, uint32_t tok, uint32_t ns, uint8_t words) {
    const struct unit* u = f->u;
    const char*        first = u->src + u->toks[tok].off;
    if (!u->toks[tok].zero || words == REF_KEEP_FULL) {
        return 0;
    }
    /* Bound: NS_DEPTH_MAX words. */
    for (uint8_t k = 0; k < words; k++) {
        first = u->paths + u->nss[ns].name;
        ns = u->nss[ns].parent;
    }
    return first[0] == 'x';
}

/* A dotted path, as written when unresolved, or by its resolved parent
 * namespace and the number of prefix words needed here. With f->apart, one
 * that would join the number before it is the full name, whose "@" keeps
 * them apart, or begins with an alias that does not join it. The rule is
 * here and not in the resolver's count, which a use that the projection
 * adds takes its path from: no number stands before that. */
static void put_path(struct fmt* f, uint32_t tok, uint32_t qual, uint32_t ns, uint8_t keep) {
    const struct unit* u = f->u;
    if (ns == 0) {
        /* as written: a full name keeps its "@", and one of nothing stays
         * what it was in every form */
        uint32_t prefix = 0;
        if (u->move_ns && f->form == FMT_STORED) {
            /* A relative qualifier may be shadowed by the move even when
             * both the caller and the prefix are outside the moved subtree. */
            while (qual && at(f, qual)->qualifier_ns) {
                prefix = at(f, qual)->qualifier_ns;
                qual = at(f, qual)->next;
            }
        }
        if (prefix) {
            put_namespace(f, prefix, REF_KEEP_FULL);
            put_s(f, ".");
        } else if (qual && at(f, qual)->d && f->form != FMT_WRITTEN) {
            put_namespace(f, at(f, qual)->d, REF_KEEP_FULL);
            put_s(f, ".");
            qual = at(f, qual)->next;
        } else if (u->toks[qual != 0 ? at(f, qual)->tok : tok].full) {
            put_s(f, "@");
        }
        for (uint32_t q = qual; q != 0; q = at(f, q)->next) {
            put_tok(f, at(f, q)->tok);
            put_s(f, ".");
        }
        put_tok(f, tok);
        return;
    }
    uint8_t words = f->form == FMT_SHORT ? keep : REF_KEEP_FULL;
    if (f->apart && joins_number(f, tok, ns, words)) {
        words = REF_KEEP_FULL;
    }
    if (f->projection) {
        uint32_t parent = ns;
        for (uint8_t k = 1; parent > NS_ROOT && k < words; k++) {
            if (f->projection->alias[parent].active && !(f->apart && joins_number(f, tok, ns, k))) {
                words = k;
                break;
            }
            parent = u->nss[parent].parent;
        }
    }
    if (joins_number(f, tok, ns, words)) {
        f->joined = 1;
    }
    put_namespace(f, ns, words);
    if (ns > NS_ROOT && words)
        put_s(f, ".");
    put_tok(f, tok);
}

/* A reference to a definition: the name at tok of node n, with the
 * qualifier it was written with or 0. */
static void put_ref(struct fmt* f, uint32_t n, uint32_t tok, uint32_t qual) {
    const struct unit* u = f->u;
    uint32_t           ns = f->form != FMT_WRITTEN && u->ref_ns != NULL ? u->ref_ns[n] : 0;
    if (ns != 0 && f->form == FMT_STORED) {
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
    put_path(f, tok, qual, ns, ns != 0 ? u->ref_keep[n] : 0);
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
    f->line_quotes = 0;
    for (uint32_t i = 0; i < indent * INDENT; i++) {
        put_s(f, " ");
    }
}

static uint32_t col(const struct fmt* f) {
    /* Canonical line breaks survive the editable spelling of a stored name.
     * A reader asking for a width counts every displayed column. */
    return f->u->out_len - f->line_start - (f->fit ? 0 : f->line_quotes);
}

static struct place here(const struct fmt* f) {
    struct place p = { f->u->out_len, f->line_start, f->line_quotes };
    return p;
}

static void back(struct fmt* f, struct place p) {
    f->u->out_len = p.len;
    f->line_start = p.line_start;
    f->line_quotes = p.line_quotes;
}

/* Whether the line p stands on, from its start to its end or the
 * rendering's, passes the width. */
static int passes(const struct fmt* f, struct place p) {
    const struct unit* u = f->u;
    uint32_t           end = p.len;
    while (end < u->out_len && u->out[end] != '\n') { /* Bound: the bytes rendered */
        end++;
    }
    /* what follows on the line, when the rendering ends there */
    uint32_t after = end == u->out_len ? f->tail : 0;
    return end - p.line_start + after > f->width;
}

/* Sets what follows the expression about to be rendered on its line,
 * f->tail, and returns what it was, for the caller to set back. */
static uint32_t tail_set(struct fmt* f, uint32_t tail) {
    uint32_t was = f->tail;
    f->tail = tail;
    return was;
}

/* Whether the rendering under way breaks what does not fit the width: one
 * was asked for, and this is the rendering kept, the broken one (F_WRAP),
 * not a flat one tried to see whether it fits. */
static int fitting(const struct fmt* f, uint32_t flags) {
    return f->fit && (flags & F_WRAP) != 0;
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

/* Whether the token is the word. */
static int tok_word(const struct fmt* f, uint32_t tok, const char* word) {
    const struct tok* t = &f->u->toks[tok];
    return t->len == strlen(word) && memcmp(f->u->src + t->off, word, t->len) == 0;
}

/* The type at n, in parentheses when it is a name with arguments, or when
 * always says so. */
static void fmt_type_paren(struct fmt* f, uint32_t n, int always) {
    int paren = always || (at(f, n)->kind == N_TNAME && at(f, n)->b != 0);
    if (paren) {
        put_s(f, "(");
    }
    fmt_type(f, n);
    if (paren) {
        put_s(f, ")");
    }
}

static void fmt_type(struct fmt* f, uint32_t n) {
    const struct node* t = at(f, n);
    switch (t->kind) {
        case N_TPRIM: put_tok(f, t->tok); break;
        case N_TNAME:
            put_ref(f, n, t->tok, t->a);
            /* The arguments of a generic type's name: each one word, or a
             * type in parentheses (lang.md 2, "Types"). */
            for (uint32_t a = t->b; a != 0; a = at(f, a)->next) {
                put_s(f, " ");
                fmt_type_paren(f, a, at(f, a)->kind == N_TCON || at(f, a)->kind == N_TFIX);
            }
            break;
        case N_TCON:
            put_tok(f, t->tok);
            put_s(f, " ");
            /* After arr or buffer a name with a type after it is a count
             * (lang/parse.c at_count), so a name with arguments there is
             * written in parentheses: "buffer (Box int)", and "ref Box int". */
            if (tok_word(f, t->tok, "arr") || tok_word(f, t->tok, "buffer")) {
                fmt_type_paren(f, t->a, 0);
            } else {
                fmt_type(f, t->a);
            }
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

/* name type, name type: fn parameters and fields, with the leading space.
 * broken, when it is not 0, is the indentation of a line each for the
 * parameters after the first, which stays on the line: a name ends a line
 * (lang.md 2, "Semicolons"), so the break comes after a ",". */
static void fmt_params(struct fmt* f, uint32_t n, uint32_t broken) {
    for (uint32_t first = n; n != 0; n = at(f, n)->next) {
        if (broken != 0 && n != first) {
            newline(f, broken);
        } else {
            put_s(f, " ");
        }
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

/* Whether e, rendered where u->out ends as the canonical form renders it,
 * fitting nothing, would pass the width on the line it starts on: its
 * blocks broken, so that the line is e's up to its first "{", and what
 * follows e counted when e ends on that line. The rendering is taken
 * back. */
static int trial_passes(struct fmt* f, uint32_t e, int need, uint32_t flags, uint32_t indent) {
    struct place p = here(f);
    int          fit = f->fit;
    int          multi = f->multi;
    f->fit = 0;
    fmt_expr(f, e, need, flags, indent);
    f->fit = fit;
    f->multi = multi;
    int wide = passes(f, p);
    back(f, p);
    return wide;
}

/* " " and e after what goes on to the next line, an operator, "=",
 * "then", "else" or "=>" (lang.md 2, "Semicolons"): on the line, or,
 * fitting a width, on the next one, one deeper, when the line with e on
 * it, unbroken (trial_passes), passes the width; what e breaks inside it
 * is decided after, on the line it stands on. So the loosest break comes
 * first, and "a < b || c < d" breaks at the "||". A block, a construction, and a match, a select
 * or a loop, which end their line with a "{", stay on the line, since
 * their own lines are their breaks: "x = Item {". */
static void fmt_after(struct fmt* f, uint32_t e, int need, uint32_t flags, uint32_t indent) {
    struct place p = here(f);
    put_s(f, " ");
    uint8_t k = at(f, e)->kind;
    int     stays = k == N_BLOCK || k == N_CONS || k == N_MATCH || k == N_SELECT || k == N_LOOP
                 || k == N_WHILE || k == N_FOR;
    if (fitting(f, flags) && !stays && trial_passes(f, e, need, flags, indent)) {
        back(f, p);
        newline(f, indent + 1);
        indent++;
    }
    fmt_expr(f, e, need, flags, indent);
}

/* A statement, an arm or a case. Flat without F_WRAP; with it, on a line
 * of its own whose indentation the caller emitted: flat if it fits and
 * holds no list of two items or more, else with its blocks broken. */
static void fmt_item(struct fmt* f, uint32_t n, uint32_t flags, uint32_t indent);

/* The statements of a block, the arms of a match or the cases of a select,
 * after the "{" and a block's parameters, to the "}". With F_WRAP a line
 * each, which ends it; without, on the one line with "; " between two,
 * which is noted (f->multi), since a file's form has no ";" and whoever
 * began the flat rendering wraps it instead. */
static void fmt_items(
    struct fmt* f, uint32_t items, uint32_t uses, uint32_t block, uint32_t flags, uint32_t indent) {
    if (items == 0 && uses == 0) {
        put_s(f, " }");
        return;
    }
    int                first = 1;
    struct projection* p = f->projection;
    if (p && block) {
        for (uint32_t i = 0; i < p->count; i++) {
            uint32_t              ns = p->order[i];
            struct project_alias* a = &p->alias[ns];
            if (!a->chosen || a->block != block)
                continue;
            int continuation = !first;
            if (first) {
                if (flags & F_WRAP)
                    newline(f, indent + 1);
                else
                    put_s(f, " ");
                put_s(f, "use");
                first = 0;
            }
            struct place mark = here(f);
            put_s(f, " ");
            put_namespace(f, ns, a->path_words);
            if (continuation && (flags & F_WRAP) && col(f) > f->width) {
                back(f, mark);
                newline(f, indent + 1);
                put_s(f, "use ");
                put_namespace(f, ns, a->path_words);
            }
            a->active = 1;
        }
    }
    while (items || uses) {
        uint32_t i = block_next_item(f->u, &items, &uses);
        if (flags & F_WRAP) {
            newline(f, indent + 1);
        } else if (first) {
            put_s(f, " ");
        } else {
            put_s(f, "; ");
            f->multi = 1;
        }
        first = 0;
        fmt_item(f, i, flags, indent + 1);
    }
    if (p && block) {
        for (uint32_t i = 0; i < p->count; i++) {
            struct project_alias* a = &p->alias[p->order[i]];
            if (a->block == block)
                a->active = 0;
        }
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
    fmt_items(f, b->b, f->form == FMT_WRITTEN ? b->c : 0, n, flags, indent);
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
    int      chained = (flags & F_CHAIN) != 0;
    flags &= ~F_CHAIN;
    put_s(f, "if ");
    if (e->kind == N_IFLET) {
        put_s(f, "let ");
        put_tok(f, e->tok);
        put_s(f, " = ");
    }
    uint32_t tail = tail_set(f, at(f, e->b)->kind == N_BLOCK ? 7 : 5); /* " then", " then {" */
    fmt_expr(f, e->a, P_STMT, keep, indent);
    f->tail = e->c != 0 ? 5 : tail; /* " else" */
    put_s(f, " then");
    fmt_after(f, e->b, P_STMT, keep | (e->c != 0 ? F_DANGLE : 0), indent);
    f->tail = tail;
    if (e->c == 0) {
        return;
    }
    put_s(f, " else");
    const struct node* c = at(f, e->c);
    if (c->kind != N_IF && c->kind != N_IFLET) {
        fmt_after(f, e->c, P_STMT, flags, indent);
        return;
    }
    /* An else if: fitting a width, it may go on a line of its own when it
     * has no block to end its line: one deeper than the chain's first if,
     * where the else ifs after it stand too, a column of them, each with
     * its own breaks one deeper than itself. */
    struct place p = here(f);
    put_s(f, " ");
    if (fitting(f, flags) && at(f, c->b)->kind != N_BLOCK
        && trial_passes(f, e->c, P_STMT, flags, indent))
    {
        back(f, p);
        indent = chained ? indent : indent + 1;
        chained = 1;
        newline(f, indent);
    }
    fmt_expr(f, e->c, P_STMT, flags | (chained ? F_CHAIN : 0), indent);
}

/* The expression of a match's, a while's or a for's header, before its
 * " {". */
static void fmt_header(struct fmt* f, uint32_t n, uint32_t flags, uint32_t indent) {
    uint32_t tail = tail_set(f, 2);
    fmt_expr(f, n, P_STMT, flags | F_NB, indent);
    f->tail = tail;
}

/* Whether n is an upper-case name, a variant's, a constant's or a type's,
 * qualified or not: the parser reads one followed by "{" as a construction
 * (lang/parse.c parse_atom), so what comes after it in a call, the head's
 * argument or the next one, does not begin with a block. */
static int upper_name(const struct fmt* f, uint32_t n) {
    return at(f, n)->kind == N_NAME && f->u->toks[at(f, n)->tok].kind == T_UPPER;
}

/* A bare spawn prog target has a synthetic call at the prog token.
 * A prefix target is already a complete operand. Printing it as a
 * callee followed by () would require an extra pair of parentheses. */
static uint32_t prefix_operand(const struct fmt* f, const struct node* e) {
    if ((e->flags & NF_SPAWN_KIND) == NF_SPAWN_PROG) {
        const struct node* app = at(f, e->a);
        if (app->kind == N_CALL) {
            /* Resolution removes the prog wrapper for a value target. */
            const struct node* head = at(f, app->a);
            uint32_t           target =
                head->kind == N_CALL && (head->flags & NF_PROG_TARGET) ? head->b : app->a;
            /* A written call starts at its head or at a following ().
             * Only the inserted call starts before the target. */
            if (app->tok < at(f, target)->tok && prec(f, target) == P_PREFIX)
                return target;
        }
    }
    return e->a;
}

/* A final field can end in an unparenthesized await. Keep the closing
 * brace on that line: adding a comma would need new parentheses, which
 * can take a legal expression past the parser's depth limit. Follow only
 * the right edge on which fmt_expr passes F_COMMA through. */
static int ends_in_await(const struct fmt* f, uint32_t n) {
    int need = P_OR;
    while (prec(f, n) >= need) {
        const struct node* e = at(f, n);
        if (e->kind == N_AWAIT)
            return 1;
        if (e->kind == N_BINARY || e->kind == N_RANGE) {
            need = prec(f, n) + 1;
            n = e->b;
        } else if (e->kind == N_UNARY || (e->kind == N_PREFIX && !e->b)) {
            need = prec(f, n);
            n = e->kind == N_PREFIX ? prefix_operand(f, e) : e->a;
        } else {
            break;
        }
    }
    return 0;
}

/* In a broken list a comma lets the field continue across the newline
 * before the next field or the closing brace. */
static void fmt_cons_fields(
    struct fmt* f, uint32_t n, uint32_t flags, uint32_t indent, int broken) {
    uint32_t tail = f->tail;
    uint32_t inner = broken ? indent + 1 : indent;
    int      single = (at(f, n)->flags & NF_CONS_BARE) && at(f, at(f, n)->a)->next == 0
                   && (f->form == FMT_WRITTEN || !f->u->ref_ns || !f->u->ref_ns[n]);
    for (uint32_t a = at(f, n)->a; a != 0; a = at(f, a)->next) {
        if (broken) {
            newline(f, inner);
        } else {
            put_s(f, " ");
        }
        uint32_t value = at(f, a)->kind == N_NAMED ? at(f, a)->a : a;
        if (broken) {
            if (!single && !at(f, a)->next && ends_in_await(f, value))
                broken = 0;
            f->tail = broken ? 1 : tail + 2; /* "," or " }" and what follows */
        }
        int      comma = at(f, a)->next != 0 || broken || single;
        uint32_t value_flags = flags | (comma ? F_COMMA : 0);
        if (at(f, a)->kind == N_NAMED) {
            put_tok(f, at(f, a)->tok);
            put_s(f, " = ");
        }
        fmt_expr(f, value, P_OR, value_flags, inner);
        if (comma) {
            put_s(f, ",");
        }
    }
    f->tail = tail;
    if (broken) {
        newline(f, indent);
        put_s(f, "}");
    } else {
        put_s(f, " }");
    }
}

/* The columns the arguments after a in its call take on a's line, as the
 * canonical form renders them, fitting nothing: up to the line's end, a
 * block's "{", or the last one's, and then with after, the columns that
 * follow the call. What follows a on its line, for a to break against. The
 * rendering is taken back. It stops at the argument that ends the line or
 * takes the columns past the width, since a line is only ever asked whether
 * it passes the width: a call of n arguments is then rendered in a time
 * that grows with n and the width, where rendering every argument after
 * each one grew with n squared, seconds for a call of tens of thousands. */
static uint32_t rest_columns(
    struct fmt* f, uint32_t a, uint32_t keep, uint32_t indent, uint32_t after) {
    const struct unit* u = f->u;
    struct place       p = here(f);
    int                fit = f->fit;
    int                multi = f->multi;
    uint32_t           end = p.len;
    int                known = 0;
    f->fit = 0;
    /* Bound: the call's arguments. */
    for (uint32_t before = a, r = at(f, a)->next; r != 0 && !known; before = r, r = at(f, r)->next)
    {
        put_s(f, " ");
        fmt_expr(f, r, P_ATOM, keep | (upper_name(f, before) ? F_UPPER : 0), indent);
        while (end < u->out_len && u->out[end] != '\n') { /* Bound: the bytes rendered */
            end++;
        }
        known = end < u->out_len || end - p.len > f->width;
    }
    f->fit = fit;
    f->multi = multi;
    uint32_t columns = end - p.len + (end == u->out_len ? after : 0);
    back(f, p);
    return columns;
}

/* Whether the construction at n is written with no type's name: in the
 * short form, where it is an argument at a parameter of its type
 * (lang/resolve.c short_cons, bare_cons); as written where it was not
 * resolved, or in the written form. */
static int nameless(const struct fmt* f, uint32_t n) {
    const struct unit* u = f->u;
    if (f->form == FMT_WRITTEN || u->ref_ns == NULL || u->ref_ns[n] == 0) {
        return (at(f, n)->flags & NF_CONS_BARE) != 0;
    }
    return f->form == FMT_SHORT && (at(f, n)->flags & NF_CONS_SHORT) != 0;
}

/* Item { id = 1, w = 0 }, or { id = 1, w = 0 } (nameless). One written with
 * no name has its type's name from the type's definition (lang/resolve.c
 * bare_cons). Fitting a width, the fields break a line each when the line
 * with all of the construction on it, unbroken, passes it. */
static void fmt_cons(struct fmt* f, uint32_t n, uint32_t flags, uint32_t indent) {
    const struct node* e = at(f, n);
    int                broken = 0;
    if (nameless(f, n)) {
        put_s(f, "{");
    } else {
        put_ref(f, n, e->flags & NF_CONS_BARE ? e->d : e->tok, e->b);
        put_s(f, " {");
    }
    if (fitting(f, flags) && e->a != 0) {
        struct place p = here(f);
        int          multi = f->multi;
        f->fit = 0;
        fmt_cons_fields(f, n, flags, indent, 0);
        f->fit = 1;
        f->multi = multi;
        broken = passes(f, p);
        back(f, p);
    }
    fmt_cons_fields(f, n, flags, indent, broken);
}

static void fmt_expr(struct fmt* f, uint32_t n, int need, uint32_t flags, uint32_t indent) {
    const struct node* e = at(f, n);
    int                paren = prec(f, n) < need || ((flags & F_COMMA) && e->kind == N_AWAIT);
    if ((flags & F_IN) && e->kind == N_PREFIX && !e->b
        && (e->flags & NF_SPAWN_KIND) != NF_SPAWN_CORO)
        paren = 1;
    if ((flags & F_BODY) && e->kind == N_CONS && nameless(f, n))
        paren = 1;
    if ((flags & F_NB) && (e->kind == N_CONS || e->kind == N_BLOCK)) {
        paren = 1;
    }
    if ((flags & F_DANGLE) && (e->kind == N_IF || e->kind == N_IFLET) && e->c == 0) {
        paren = 1;
    }
    if ((flags & F_UPPER) && (e->kind == N_BLOCK || (e->kind == N_CONS && nameless(f, n)))) {
        paren = 1; /* braces that name no type are its */
    }
    uint32_t tail = f->tail;
    if (paren) {
        put_s(f, "(");
        flags &= ~(F_NB | F_DANGLE | F_UPPER | F_COMMA | F_BODY | F_IN);
        f->tail = tail + 1; /* the ")" */
    }
    uint32_t leading = flags & F_BODY;
    flags &= ~F_BODY;
    /* what a closed sub-expression inherits */
    uint32_t keep = flags & (F_WRAP | F_NB | F_UPPER);
    uint32_t wrap = flags & F_WRAP;
    switch (e->kind) {
        case N_INT:
        case N_DEC:
            put_tok(f, e->tok);
            if (e->a != 0) {
                /* its unit, a reference directly after it: 12ms, 12@ms */
                put_ref(f, e->a, at(f, e->a)->tok, at(f, e->a)->a);
            }
            break;
        case N_BLOB: {
            put_s(f, "blob ");
            uint8_t id[32];
            if (f->form == FMT_STORED && f->u->blob_files && blob_id(f->u, e->tok, id)) {
                char word[45];
                base58_encode32(id, word);
                put_s(f, "\"");
                put_s(f, word);
                put_s(f, "\"");
            } else
                put_tok(f, e->tok);
            break;
        }
        case N_STR:
        case N_BOOL: put_tok(f, e->tok); break;
        case N_NAME: put_ref(f, n, e->tok, e->a); break;
        case N_MULTI:
            /* an item before a comma is parenthesized when it is open to the
             * right: an if's branch is a statement and would take the rest */
            for (uint32_t a = e->a; a != 0; a = at(f, a)->next) {
                int      last = at(f, a)->next == 0;
                uint32_t item = last ? flags : keep | F_COMMA;
                fmt_expr(f, a, last ? P_STMT : P_OR, item | (a == e->a ? leading : 0), indent);
                if (!last) {
                    put_s(f, ", ");
                }
            }
            break;
        case N_FIELD: {
            const struct node* base = at(f, e->a);
            int                unit = (base->kind == N_INT || base->kind == N_DEC) && base->a;
            fmt_expr(f, e->a, P_ATOM, keep | leading, indent);
            put_s(f, unit ? " ." : ".");
            put_tok(f, e->tok);
            break;
        }
        case N_INDEX:
            fmt_expr(f, e->a, P_ATOM, keep | leading, indent);
            put_s(f, "[");
            fmt_expr(f, e->b, P_STMT, wrap, indent);
            put_s(f, "]");
            break;
        case N_RANGE:
            fmt_expr(f, e->a, P_RANGE + 1, keep | leading, indent);
            put_s(f, "..");
            fmt_expr(f, e->b, P_RANGE + 1, flags, indent);
            break;
        case N_CALL: {
            if (e->flags & NF_PROG_TARGET) {
                /* spawn prog f: the prog is the kind word, written by the spawn */
                fmt_expr(f, e->b, P_ATOM, keep, indent);
                break;
            }
            uint32_t after = f->tail; /* what follows the call */
            uint32_t head = e->a;
            if (at(f, head)->kind == N_CALL && (at(f, head)->flags & NF_PROG_TARGET)) {
                head = at(f, head)->b; /* spawn prog f "name" end */
            }
            fmt_expr(f, head, P_ATOM, keep | leading, indent);
            if (e->b == 0) {
                put_s(f, " ()");
            }
            for (uint32_t a = e->b, before = head; a != 0; before = a, a = at(f, a)->next) {
                put_s(f, " ");
                /* what follows an argument on its line is the arguments after it */
                if (fitting(f, flags) && at(f, a)->next != 0) {
                    f->tail = rest_columns(f, a, keep, indent, after);
                }
                fmt_expr(f, a, P_ATOM, keep | (upper_name(f, before) ? F_UPPER : 0), indent);
                f->tail = after;
            }
            break;
        }
        case N_CONS:  fmt_cons(f, n, wrap, indent); break;
        case N_BLOCK: fmt_block(f, n, wrap, indent); break;
        case N_UNARY: {
            /* "--" begins a comment (lang.md 2, "Lexical"), so a minus
             * before a negation, of a name or of a number, is kept apart
             * from its minus: "- -x", as "a - -b" is. At this precedence
             * only a negation begins with a minus: a binary or a range
             * here is parenthesized, and a number has no sign. */
            const struct node* a = at(f, e->a);
            put_tok(f, e->tok);
            if (f->u->toks[e->tok].kind == T_MINUS && a->kind == N_UNARY
                && f->u->toks[a->tok].kind == T_MINUS)
            {
                put_s(f, " ");
            }
            fmt_expr(f, e->a, P_UNARY, flags, indent);
            break;
        }
        case N_BINARY: {
            uint32_t tail = tail_set(f, f->u->toks[e->tok].len + 1); /* " op" */
            fmt_expr(f, e->a, prec(f, n), keep | leading, indent);
            f->tail = tail;
            put_s(f, " ");
            put_tok(f, e->tok);
            fmt_after(f, e->b, prec(f, n) + 1, flags, indent);
            break;
        }
        case N_PREFIX: {
            static const char* const kinds[] = { "", " coro", " cell", " prog" };
            put_tok(f, e->tok);
            put_s(f, kinds[e->flags & NF_SPAWN_KIND]);
            put_s(f, " ");
            /* The in clause separates the operand from a following comma. */
            fmt_expr(f, prefix_operand(f, e), P_PREFIX, e->b != 0 ? keep | F_IN : flags, indent);
            for (uint32_t p = e->b; p != 0; p = at(f, p)->next) {
                put_s(f, p == e->b ? " in " : " ");
                put_tok(f, at(f, p)->tok);
            }
            break;
        }
        case N_AWAIT:
            put_s(f, "await ");
            for (uint32_t a = e->a; a != 0; a = at(f, a)->next) {
                fmt_expr(f, a, P_PREFIX, at(f, a)->next != 0 ? keep | F_COMMA : flags, indent);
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
            fmt_header(f, e->a, wrap, indent);
            put_s(f, " {");
            fmt_items(f, e->b, 0, 0, wrap, indent);
            break;
        case N_SELECT:
            put_s(f, "select {");
            fmt_items(f, e->a, 0, 0, wrap, indent);
            break;
        case N_LOOP:
            put_s(f, "loop ");
            fmt_expr(f, e->a, P_STMT, wrap, indent);
            break;
        case N_WHILE:
            put_s(f, "while ");
            fmt_header(f, e->a, wrap, indent);
            put_s(f, " ");
            fmt_expr(f, e->b, P_STMT, wrap, indent);
            break;
        case N_FOR:
            put_s(f, e->flags & NF_FOR_VAR ? "for var " : "for ");
            put_tok(f, e->tok);
            put_s(f, " in ");
            fmt_header(f, e->a, wrap, indent);
            put_s(f, " ");
            fmt_expr(f, e->b, P_STMT, wrap, indent);
            break;
        case N_LET:
            put_tok(f, e->tok);
            put_s(f, " ");
            fmt_names(f, e->a, ", ");
            put_s(f, " =");
            fmt_after(f, e->b, P_STMT, flags, indent);
            break;
        case N_ASSIGN:
            fmt_expr(f, e->a, P_STMT, keep, indent);
            put_s(f, " =");
            fmt_after(f, e->b, P_STMT, flags, indent);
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
    f->tail = tail;
}

/* The head of an arm or a case: "Pat a b =>", "A | 2 =>", "_ =>", "recv
 * ch x =>", "send ch v =>", "default =>"; a statement has none. */
static void fmt_item_head(struct fmt* f, uint32_t n, uint32_t flags, uint32_t indent) {
    const struct node* e = at(f, n);
    switch (e->kind) {
        case N_ARM:
            if (e->c == 0) {
                put_s(f, "_");
            }
            for (uint32_t h = e->c; h != 0; h = at(f, h)->next) {
                if (h != e->c) {
                    put_s(f, " | ");
                }
                fmt_expr(f, h, P_ATOM, flags, indent);
            }
            for (uint32_t a = e->a; a != 0; a = at(f, a)->next) {
                put_s(f, " ");
                put_tok(f, at(f, a)->tok);
            }
            put_s(f, " =>");
            break;
        case N_CASE:
            put_tok(f, e->tok);
            if (e->a != 0) {
                put_s(f, " ");
                fmt_expr(f, e->a, P_ATOM, flags, indent);
            }
            if (e->b != 0) {
                put_s(f, " ");
                fmt_expr(f, e->b, P_ATOM, flags | (upper_name(f, e->a) ? F_UPPER : 0), indent);
            }
            if (e->d != 0) {
                put_s(f, " ");
                put_tok(f, at(f, e->d)->tok);
            }
            put_s(f, " =>");
            break;
        default: break;
    }
}

/* An item's head and its body: a statement's body is itself, an arm's and
 * a case's come after the "=>". */
static void fmt_item_parts(struct fmt* f, uint32_t n, uint32_t flags, uint32_t indent) {
    const struct node* e = at(f, n);
    if (e->kind == N_USE) {
        put_s(f, "use");
        for (uint32_t p = e->a; p; p = at(f, p)->next) {
            const struct node* path = at(f, p);
            put_s(f, " ");
            put_path(f, path->tok, path->a, 0, 0);
        }
        return;
    }
    fmt_item_head(f, n, flags, indent);
    if (e->kind == N_ARM || e->kind == N_CASE) {
        fmt_after(f, e->kind == N_ARM ? e->b : e->c, P_STMT, flags, indent);
    } else {
        fmt_expr(f, n, P_STMT, flags, indent);
    }
}

static void fmt_item(struct fmt* f, uint32_t n, uint32_t flags, uint32_t indent) {
    struct place mark = here(f);
    uint32_t     tail = tail_set(f, 0); /* an item ends its line */
    if (flags & F_WRAP) {
        f->multi = 0; /* this item's own flat rendering begins */
    }
    fmt_item_parts(f, n, 0, indent);
    if ((flags & F_WRAP) && (col(f) > f->width || f->multi)) {
        back(f, mark);
        fmt_item_parts(f, n, F_WRAP, indent);
    }
    f->tail = tail;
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
        fmt_params(f, fields, 0);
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

/* An enum's variants, on the line or with broken a line each, one deeper,
 * a "|" after each but the last: a variant ends a line, a "|" goes on. A
 * broken variant whose line still passes the width has its fields after
 * the first a line each, one deeper again, as a function's parameters. */
static void fmt_variants(struct fmt* f, const struct node* body, int broken) {
    put_s(f, "enum");
    if (body->b) {
        put_s(f, "#");
        put_tok(f, at(f, body->b)->tok);
    }
    for (uint32_t v = body->a; v != 0; v = at(f, v)->next) {
        if (broken) {
            newline(f, 1);
        } else {
            put_s(f, " ");
        }
        put_tok(f, at(f, v)->tok);
        if (body->b) {
            put_s(f, "#");
            put_tok(f, at(f, at(f, v)->b)->tok);
        }
        struct place p = here(f);
        fmt_params(f, at(f, v)->a, 0);
        if (broken && f->fit && col(f) + (at(f, v)->next != 0 ? 2 : 0) > f->width) {
            back(f, p);
            fmt_params(f, at(f, v)->a, 2);
        }
        if (at(f, v)->next != 0) {
            put_s(f, " |");
        }
    }
}

/* A type. flat: a record's fields on the one line however many they are,
 * which is how a listing writes it. Fitting a width, a record's fields and
 * an enum's variants break a line each, too, when the line passes it. */
static void fmt_type_def(struct fmt* f, const struct node* d, const char* name, int flat) {
    const struct node* body = at(f, d->a);
    put_s(f, "type ");
    put_name(f, d->tok, name);
    for (uint32_t v = d->b; v != 0; v = at(f, v)->next) {
        put_s(f, " "); /* a generic type's parameters, a letter each */
        put_tok(f, at(f, v)->tok);
    }
    put_s(f, " = ");
    struct place p = here(f);
    if (body->kind == N_REC) {
        uint32_t count = 0;
        for (uint32_t q = body->a; q != 0; q = at(f, q)->next) {
            count++;
        }
        put_s(f, "rec");
        fmt_fields(f, body->a, count > 3 && !flat);
        if ((count <= 3 || flat) && count != 0 && f->fit && passes(f, p)) {
            back(f, p);
            put_s(f, "rec");
            fmt_fields(f, body->a, 1);
        }
    } else if (body->kind != N_ENUM) {
        fmt_type(f, d->a); /* a named type's structure */
    } else {
        fmt_variants(f, body, 0);
        if (f->fit && passes(f, p)) {
            back(f, p);
            fmt_variants(f, body, 1);
        }
    }
}

static void fmt_persist(struct fmt* f, const struct node* d, const char* name) {
    put_s(f, "persist ");
    put_name(f, d->tok, name);
    put_s(f, " ");
    fmt_type(f, d->a);
    if (d->b != 0) {
        put_s(f, " in ");
        put_tok(f, d->b);
    }
}

/* Whether d is a fn of two parameters or more, whose parameters can break. */
static int params_break(const struct fmt* f, const struct node* d) {
    return d->kind == N_FN && d->a != 0 && at(f, d->a)->next != 0;
}

/* The header of a fn, global or const: what stands before its body or its
 * value. broken: a fn's parameters after the first a line each, two deeper
 * than the fn, which tells them from its body's statements. */
static void fmt_def_head(struct fmt* f, const struct node* d, const char* name, int broken) {
    if (d->kind == N_CONST) {
        put_s(f, "const ");
        put_name(f, d->tok, name);
        put_s(f, " ");
        fmt_type(f, d->a);
    } else if (d->kind == N_FN) {
        if (d->flags & NF_SCRUB) {
            put_s(f, "scrub ");
        }
        if (d->flags & NF_RAW) {
            put_s(f, "raw ");
        }
        put_s(f, "fn ");
        put_name(f, d->tok, name);
        fmt_params(f, d->a, broken ? 2 : 0);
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

/* A fn, global or const's header and its body, broken as fmt_def_head
 * says. */
static void fmt_def_parts(struct fmt* f, const struct node* d, uint32_t flags, int broken) {
    uint32_t body = d->kind == N_FN ? d->c : d->b; /* a global's or a const's value is b */
    fmt_def_head(f, d, NULL, broken);
    if (body != 0) {
        put_s(f, " =");
        fmt_after(f, body, P_STMT, flags | (d->kind == N_FN ? F_BODY : 0), 0);
    }
}

/* A fn, global or const: its header and its body, flat or wrapped; fitting
 * a width, a fn's parameters break when the head's line passes it with
 * what its body leaves there, " = {" or " = match x {". */
static void fmt_def_body(struct fmt* f, const struct node* d, uint32_t flags) {
    struct place p = here(f);
    fmt_def_parts(f, d, flags, 0);
    if (fitting(f, flags) && params_break(f, d) && passes(f, p)) {
        back(f, p);
        fmt_def_parts(f, d, flags, 1);
    }
}

static void render_body(struct fmt* f, const struct node* d) {
    struct place mark = here(f);
    f->multi = 0;
    fmt_def_body(f, d, 0);
    if (col(f) > f->width || f->multi) {
        back(f, mark);
        fmt_def_body(f, d, F_WRAP);
    }
}

struct render_size {
    uint32_t bytes, source_bytes, tokens;
};

/* Trial output follows the already rendered text. Count the same bytes and
 * implicit semicolons that import will charge, then discard the trial.
 * Show uses the canonical width here so its aliases agree with export. */
static struct render_size render_size(struct fmt f, const struct node* d) {
    struct unit* u = f.u;
    uint32_t     mark = u->out_len;
    int          overflow = u->out_overflow;
    f.width = COLUMNS;
    f.fit = 0;
    f.tail = 0;
    f.line_start = mark;
    f.line_quotes = 0;
    u->out_overflow = 0;
    render_body(&f, d);
    struct render_size size = { UINT32_MAX, UINT32_MAX, UINT32_MAX };
    if (!u->out_overflow) {
        uint32_t quotes = 0;
        size.bytes = u->out_len - mark;
        size.tokens = lex(u->out + mark, size.bytes, 0, NULL, UINT32_MAX, &quotes);
        size.source_bytes = size.bytes - quotes;
    }
    u->out_len = mark;
    u->out_overflow = overflow;
    return size;
}

static void choose_aliases(struct fmt* f, uint32_t n) {
    static struct projection p; /* one compiler invocation renders one definition at a time */
    project_candidates(&p, f->u, n);
    const struct node* d = at(f, n);
    uint32_t           best = 0;
    struct render_size stored = { 0 };
    for (uint32_t i = 0; i < p.count; i++) {
        uint32_t              ns = p.order[i];
        struct project_alias* a = &p.alias[ns];
        if (a->blocked || !a->block || a->occurrences < 2)
            continue;
        const char* name = f->u->paths + f->u->nss[ns].name;
        for (uint32_t j = 0; j < i; j++) {
            uint32_t                    other = p.order[j];
            const struct project_alias* b = &p.alias[other];
            if (b->chosen && a->begin <= b->end && b->begin <= a->end
                && !strcmp(name, f->u->paths + f->u->nss[other].name))
            {
                a->blocked = 1;
                break;
            }
        }
        if (a->blocked)
            continue;
        if (!best) {
            struct fmt full = *f;
            full.form = FMT_STORED;
            stored = render_size(full, d);
            best = render_size(*f, d).bytes;
        }
        f->projection = &p;
        a->chosen = 1;
        struct render_size size = render_size(*f, d);
        if (size.bytes < best && size.source_bytes <= stored.source_bytes
            && size.tokens <= stored.tokens)
            best = size.bytes;
        else
            a->chosen = 0;
    }
}

/* A fn, global or const, with the aliases chosen for its short form. */
static void render_aliased(struct fmt* f, uint32_t n) {
    if (f->form == FMT_SHORT)
        choose_aliases(f, n);
    render_body(f, at(f, n));
    f->projection = NULL;
}

/* A fn, global or const, rendered again with f->apart when a name in it
 * joined the number before it. The choice of aliases goes by the sizes of
 * trial renderings, and f->apart changes them, also for a name that an
 * alias tried later keeps apart. A definition that does not need it is so
 * what it would be without it, its aliases with it. */
static void fmt_code(struct fmt* f, uint32_t n) {
    struct place start = here(f);
    f->apart = 0;
    f->joined = 0;
    render_aliased(f, n);
    f->apart = 1;
    if (f->joined) {
        back(f, start);
        render_aliased(f, n);
    }
}

static void fmt_def(struct fmt* f, uint32_t n) {
    const struct node* d = at(f, n);
    f->own = f->form == FMT_STORED && f->u->rename_name != NULL && n == f->u->rename_node;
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
        default:        fmt_code(f, n); break;
    }
    newline(f, 0);
}

static void fmt_begin(struct fmt* f, struct unit* u, enum fmt_form form) {
    f->u = u;
    f->projection = NULL;
    f->line_start = 0;
    f->line_quotes = 0;
    f->form = form;
    f->own = 0;
    f->multi = 0;
    f->width = COLUMNS;
    f->fit = 0;
    f->tail = 0;
    f->apart = 1;
    f->joined = 0;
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

uint32_t fmt_columns(const char* word) {
    uint32_t n = 0;
    uint32_t i = 0;
    /* Bound: a digit a turn, four at most, which hold more than the most. */
    for (; word[i] >= '0' && word[i] <= '9' && i < 4; i++) {
        n = n * 10 + (uint32_t)(word[i] - '0');
    }
    if (i == 0 || word[i] != 0 || n < FMT_COLUMNS_MIN || n > FMT_COLUMNS_MAX) {
        return 0;
    }
    return n;
}

void fmt_shown(struct unit* u, uint32_t def, uint32_t columns) {
    struct fmt f;
    fmt_begin(&f, u, FMT_SHORT);
    if (columns != 0) {
        f.width = columns;
        f.fit = 1;
    }
    fmt_def(&f, def);
}

/* ---- listings (lang/main.c, lang/read.c) --------------------------------- */

/* The head of a definition on one line: all of it but a function's body and
 * a global's value. A type and a constant are whole: a record's fields and
 * a constant's value are what a reader of the name needs. Fitting a width,
 * its lists and its value break to fit it, as a definition's do. */
static void head(struct fmt* f, uint32_t n, const char* name) {
    const struct node* d = at(f, n);
    switch (d->kind) {
        case N_TYPE:    fmt_type_def(f, d, name, 1); break;
        case N_PERSIST: fmt_persist(f, d, name); break;
        case N_CONST:
            fmt_def_head(f, d, name, 0);
            put_s(f, " =");
            fmt_after(f, d->b, P_STMT, f->fit ? F_WRAP : 0, 0);
            break;
        default: {
            struct place p = here(f);
            fmt_def_head(f, d, name, 0);
            if (f->fit && params_break(f, d) && passes(f, p)) {
                back(f, p);
                fmt_def_head(f, d, name, 1);
            }
            break;
        }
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
    f->projection = NULL;
    f->line_start = u->out_len;
    f->line_quotes = 0;
    f->form = FMT_SHORT;
    f->own = 0;
    f->multi = 0;
    f->width = COLUMNS;
    f->fit = 0;
    f->tail = 0;
    f->apart = 1;
    f->joined = 0;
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

void fmt_head(struct unit* u, uint32_t def, const char* name, uint32_t columns) {
    struct fmt f;
    fmt_more(&f, u);
    if (columns != 0) {
        f.width = columns;
        f.fit = 1;
    }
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
            /* The name column is a lookup key. Only the signature uses G spelling. */
            const struct tok* t = &u->toks[u->nodes[e].tok];
            memcpy(name, u->src + t->off, t->len); /* names.c checked NAME_MAX_BYTES */
            name[t->len] = 0;
            head(&f, e, name);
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
        put_s(&f, u->nss[child].is_binary ? "binary " : "namespace ");
        put_s(&f, ns_str(u, child, name, sizeof name));
        put_sentence(&f, ns_comment(u, child));
        newline(&f, 0);
    }
}
