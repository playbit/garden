/* lang/parse.c: the parser of the Garden app language, the grammar of
 * docs/lang.md section 2 by recursive descent with a nesting limit. Every
 * function returns a node index, 0 on failure after reporting one line in
 * the format of lang.md section 5; the caller returns 0 in turn. After an
 * error the parser skips to the next definition (a ";" followed by fn,
 * type, global, persist, const or raw) and goes on, so a file reports one
 * error per wrong definition. A ";" is the character or the end of a line
 * the lexer read as one (lang.md 2, "Semicolons"); the parser tells them
 * apart to name what it got, and to pass over a line's end before an
 * enum's "|" or an if's else.
 *
 * Decisions where lang.md leaves the grammar open are marked "Decision:".
 */
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include "lang/check.h"

/* Where a "{" ends the expression it follows, as p->nobrace. */
enum {
    NB_NONE,  /* nowhere: it begins an atom, a block or a construction */
    NB_BLOCK, /* where its braces close where a branch ends: an if's condition */
    NB_ALL,   /* also after an upper-case name: a for, while or match header */
};

struct parser {
    struct unit* u;
    uint32_t     file;         /* the file being parsed */
    uint32_t     pos;          /* the current token */
    uint32_t     depth;        /* nesting of expressions, blocks and types */
    uint32_t     def;          /* the definition being parsed, 0 between them */
    uint32_t     stmt;         /* the statement index for messages, 0 in a header */
    int          top;          /* the next block is the definition's outermost one */
    int          nobrace;      /* where a "{" ends the expression, NB_* */
    int          failed;       /* the current definition failed; unwinding */
    int          fatal;        /* a limit was hit; the parse stops */
    int          tree;         /* the file is one of the tree: it has free comments */
    uint32_t     pending_head; /* comments not yet owned by a definition */
    uint32_t     pending_tail;
    uint32_t     def_tail; /* the tail of the current definition's comments */
    uint32_t     errors;
};

/* ---- tokens --------------------------------------------------------- */

static const struct tok* tok_at(const struct parser* p, uint32_t i) {
    if (i >= p->u->tok_count) {
        i = p->u->tok_count - 1; /* T_EOF */
    }
    if (p->u->cursor_edge != 0 && i + 1 >= p->u->cursor_edge) {
        /* What the parser decides from here on, a continuation can change. */
        p->u->cursor_read = true;
    }
    return &p->u->toks[i];
}

static uint8_t kind(const struct parser* p) {
    if (p->failed) {
        return T_EOF; /* ends every loop while unwinding */
    }
    return tok_at(p, p->pos)->kind;
}

static uint8_t kind_at(const struct parser* p, uint32_t i) {
    return tok_at(p, i)->kind;
}

/* The line breaks from token a to token b, which comes after it. */
static uint32_t lines_between(const struct parser* p, uint32_t a, uint32_t b) {
    return lex_lines(p->u->src, tok_at(p, a)->off, tok_at(p, b)->off);
}

static int tok_is_word(const struct parser* p, uint32_t i, const char* word) {
    const struct tok* t = tok_at(p, i);
    return t->kind == T_LOWER && t->len == strlen(word)
        && memcmp(p->u->src + t->off, word, t->len) == 0;
}

static void append(struct parser* p, uint32_t* head, uint32_t* tail, uint32_t n) {
    if (n == 0) {
        return; /* a failed node; the caller is unwinding */
    }
    if (*head == 0) {
        *head = n;
    } else {
        p->u->nodes[*tail].next = n;
    }
    *tail = n;
}

/* ---- errors ----------------------------------------------------------- */

/* The start of a report's line, up to its details: 0 when the definition
 * has one already, since a failed definition says one line. */
static int report_begin(struct parser* p, int code, const char* what) {
    if (p->failed) {
        return 0;
    }
    if (p->errors == 0 && p->u->cursor_edge != 0) {
        /* Before this report reads a token of its own. */
        p->u->cursor_final = !p->u->cursor_read;
    }
    p->failed = 1;
    p->errors++;
    /* The definition by its full name: its namespace, then its name when
     * the parser has it, else "?". A definition with no name yet in a
     * file of the tree, one of many files and of many definitions, is
     * placed by the line of its file after the message; a text is the one
     * file its reader named. */
    char               ns[NS_DEPTH_MAX * (NAME_MAX_BYTES + 1)];
    const struct file* file = &p->u->files[p->file];
    struct out*        err = p->u->err;
    out_printf(err, "E%03d ", code);
    ns_str(p->u, file->ns, ns, sizeof ns);
    if (ns[0] != 0) {
        out_printf(err, "%s.", ns);
    }
    const struct node* d = p->def != 0 ? &p->u->nodes[p->def] : NULL;
    if (d != NULL && d->tok != 0) {
        const struct tok* t = tok_at(p, d->tok);
        out_bytes(err, p->u->src + t->off, t->len);
    } else {
        out_put(err, "?");
    }
    out_printf(err, ":%u %s ", p->stmt, what);
    return 1;
}

/* The end of a report's line: its place, for a definition with no name. */
static void report_end(struct parser* p) {
    const struct file* file = &p->u->files[p->file];
    const struct node* d = p->def != 0 ? &p->u->nodes[p->def] : NULL;
    struct out*        err = p->u->err;
    if ((d == NULL || d->tok == 0) && !(p->u->has_text && p->file == 0)) {
        out_printf(
            err, ", line %u of ", 1 + lex_lines(p->u->src, file->src_off, tok_at(p, p->pos)->off));
        out_put(err, p->u->paths + file->path);
    }
    out_char(err, '\n');
}

static void report(struct parser* p, int code, const char* what, const char* fmt, ...) {
    if (!report_begin(p, code, what)) {
        return;
    }
    va_list ap;
    va_start(ap, fmt);
    out_vprintf(p->u->err, fmt, ap);
    va_end(ap);
    report_end(p);
}

/* A report whose details are the text of token t, which nothing bounds,
 * between before and after: up to a NUL in it, as "%.*s" writes one. */
static void report_token(
    struct parser* p,
    int            code,
    const char*    what,
    const char*    before,
    uint32_t       t,
    const char*    after) {
    const char* s = p->u->src + tok_at(p, t)->off;
    const char* nul = memchr(s, 0, tok_at(p, t)->len);
    if (!report_begin(p, code, what)) {
        return;
    }
    out_put(p->u->err, before);
    out_bytes(p->u->err, s, nul != NULL ? (uint32_t)(nul - s) : tok_at(p, t)->len);
    out_put(p->u->err, after);
    report_end(p);
}

/* "expected X, got Y", where Y is the current token. */
static void unexpected(struct parser* p, const char* expected) {
    const struct tok* t = tok_at(p, p->pos);
    switch (t->kind) {
        case T_EOF: report(p, 1, "Unexpected", "expected %s, got end of file", expected); break;
        case T_STR: report(p, 1, "Unexpected", "expected %s, got a string", expected); break;
        case T_SEMI:
            /* a ";" of no text is a line's end (lang/lex.c) */
            report(
                p,
                1,
                "Unexpected",
                t->len == 0 ? "expected %s, got the end of the line" : "expected %s, got \";\"",
                expected);
            break;
        case T_ERROR: {
            const char* s = p->u->src + t->off;
            if (s[0] == '"') {
                report(p, 2, "Lexical", "unterminated string");
            } else if (s[0] >= '0' && s[0] <= '9') {
                report_token(p, 2, "Lexical", "bad number \"", p->pos, "\"");
            } else {
                report_token(p, 2, "Lexical", "bad character \"", p->pos, "\"");
            }
            break;
        }
        default: {
            /* Decision (A6d): a keyword in the way is named as one, wherever it
             * stands, since the reader must pick another word (lang.md 2). */
            uint32_t    n = t->len < 32 ? t->len : 32;
            const char* keyword = t->kind >= T_KW_FIRST && t->kind < T_KW_END ? "the keyword " : "";
            report(
                p,
                1,
                "Unexpected",
                "expected %s, got %s\"%.*s\"",
                expected,
                keyword,
                (int)n,
                p->u->src + t->off);
            break;
        }
    }
}

/* The value of an integer literal, decimal or 0x. 0 when it overflows. */
int tok_u64(const struct unit* u, uint32_t tok, uint64_t* v) {
    const struct tok* t = &u->toks[tok];
    const char*       s = u->src + t->off;
    uint64_t          x = 0;
    if (t->len > 2 && s[0] == '0' && s[1] == 'x') {
        for (uint32_t i = 2; i < t->len; i++) {
            char     c = s[i];
            uint64_t d =
                c <= '9'   ? (uint64_t)(c - '0')
                : c <= 'F' ? (uint64_t)(c - 'A' + 10)
                           : (uint64_t)(c - 'a' + 10);
            if (x >> 60) {
                return 0;
            }
            x = x * 16 + d;
        }
    } else {
        for (uint32_t i = 0; i < t->len; i++) {
            uint64_t d = (uint64_t)(s[i] - '0');
            if (x > (UINT64_MAX - d) / 10) {
                return 0;
            }
            x = x * 10 + d;
        }
    }
    *v = x;
    return 1;
}

/* ---- the cursor ------------------------------------------------------- */

/* Gives the comments at the cursor to the current definition, or to the
 * pending list between definitions, and moves past them. With beside, only
 * the comments on the line of token a. */
static void collect_comments(struct parser* p, bool beside, uint32_t a) {
    while (kind_at(p, p->pos) == T_COMMENT && (!beside || lines_between(p, a, p->pos) == 0)) {
        if (!unit_node_room(p->u)) {
            report(p, 4, "Limit", "more than %u nodes", AST_NODES_MAX);
            p->fatal = 1;
            return;
        }
        uint32_t     c = p->u->node_count++;
        struct node* n = &p->u->nodes[c];
        memset(n, 0, sizeof *n);
        n->kind = N_COMMENT;
        n->tok = p->pos;
        if (p->def != 0) {
            append(p, &p->u->nodes[p->def].d, &p->def_tail, c);
        } else {
            append(p, &p->pending_head, &p->pending_tail, c);
        }
        p->pos++;
    }
}

/* Moves past the current token and the comments after it. */
static void advance(struct parser* p) {
    if (p->failed) {
        return;
    }
    p->pos++;
    collect_comments(p, false, 0);
}

static int accept(struct parser* p, uint8_t k) {
    if (kind(p) != k) {
        return 0;
    }
    advance(p);
    return 1;
}

/* Consumes a token of kind k and returns its index, or reports and returns 0. */
static uint32_t expect(struct parser* p, uint8_t k, const char* what) {
    if (kind(p) != k) {
        unexpected(p, what);
        return 0;
    }
    uint32_t i = p->pos;
    advance(p);
    return i;
}

static uint32_t node(struct parser* p, uint8_t k, uint32_t tok) {
    if (p->failed) {
        return 0;
    }
    if (!unit_node_room(p->u)) {
        report(p, 4, "Limit", "more than %u nodes", AST_NODES_MAX);
        p->fatal = 1;
        return 0;
    }
    uint32_t     i = p->u->node_count++;
    struct node* n = &p->u->nodes[i];
    memset(n, 0, sizeof *n);
    n->kind = k;
    n->tok = tok;
    return i;
}

/* A leaf whose text is the current token. */
static uint32_t leaf(struct parser* p, uint8_t k) {
    uint32_t n = node(p, k, p->pos);
    advance(p);
    return n;
}

/* Whether token b begins where token a ends, with nothing between. */
static int adjacent(const struct parser* p, uint32_t a, uint32_t b) {
    return p->u->toks[a].off + p->u->toks[a].len == p->u->toks[b].off;
}

/* Whether a unit's name begins at the cursor, directly after the number at
 * token lit (lang.md 2, "Units"): a word or an "@" with nothing between. */
static int unit_follows(const struct parser* p, uint32_t lit) {
    return p->pos == lit + 1 && adjacent(p, lit, p->pos)
        && (kind(p) == T_FULL || kind(p) == T_LOWER || kind(p) == T_UPPER);
}

/* A number where no expression stands, a count, a tag or an alignment: a
 * leaf of the current token. It takes no unit, so a word directly after it
 * is refused rather than read as what follows, "arr 4Foo". */
static uint32_t leaf_number(struct parser* p) {
    uint32_t lit = p->pos;
    uint32_t n = leaf(p, N_INT);
    if (n != 0 && unit_follows(p, lit)) {
        report(p, 2, "Lexical", "a number takes a unit in an expression alone");
        return 0;
    }
    return n;
}

static int enter(struct parser* p) {
    if (p->depth == PARSE_DEPTH_MAX) {
        report(p, 3, "Nesting", "deeper than %u", PARSE_DEPTH_MAX);
        return 0;
    }
    p->depth++;
    return 1;
}

static void leave(struct parser* p) {
    p->depth--;
}

/* ---- qualified names -------------------------------------------------- */

/* The namespace words before a qualified upper name, "scene.ui." of
 * "scene.ui.Rect", as a list of N_NAME; the cursor is left at the name.
 * Called at a lower word that a "." follows. */
static int parse_qualifier(struct parser* p, uint32_t* head) {
    uint32_t tail = 0;
    *head = 0;
    /* A draft can retain missing words beyond the deepest real namespace. */
    while (kind(p) == T_LOWER) {
        append(p, head, &tail, leaf(p, N_NAME));
        if (expect(p, T_DOT, "\".\"") == 0) {
            return 0;
        }
    }
    if (kind(p) != T_UPPER) {
        unexpected(p, "a name");
        return 0;
    }
    p->u->toks[p->pos].qual = 1;
    return 1;
}

/* Whether the cursor is at the first word of a qualified name. */
static int at_qualified(const struct parser* p) {
    return kind(p) == T_LOWER && kind_at(p, p->pos + 1) == T_DOT;
}

/* An "@" where a reference to a definition may stand (lang.md 2, "A full
 * name is the language's"): the name after it is a full name, which lang/resolve.c
 * reads from the root, and its first word is marked. The lexer made the
 * "@" a token only before a letter, so a word or a keyword follows; a
 * keyword is no name, and the caller says so. Returns whether there was
 * one. An "@" anywhere else is a token no rule expects. */
static int accept_full(struct parser* p) {
    if (kind(p) != T_FULL) {
        return 0;
    }
    advance(p);
    if (kind(p) == T_LOWER || kind(p) == T_UPPER) {
        p->u->toks[p->pos].full = 1;
    }
    return 1;
}

uint32_t chain_qualifier(struct unit* u, uint32_t chain) {
    uint32_t n = chain;
    while (u->nodes[n].kind == N_FIELD)
        n = u->nodes[n].a;
    if (u->nodes[n].kind != N_NAME || u->nodes[n].a != 0
        || u->toks[u->nodes[n].tok].kind != T_LOWER)
    {
        return 0;
    }
    /* Reverse the field links in place after validating the base. Each word
     * already owns a node, including unresolved words in a stored draft. */
    uint32_t next = 0;
    while (chain != n) {
        struct node* field = &u->nodes[chain];
        uint32_t     inner = field->a;
        field->kind = N_NAME;
        field->a = 0;
        field->next = next;
        next = chain;
        chain = inner;
    }
    u->nodes[n].next = next;
    return n;
}

/* ---- types ------------------------------------------------------------ */

static const char* const prim_types[] = {
    "int", "byte", "float", "bool", "i8",   "i16", "i32",
    "u16", "u32",  "u64",   "f32",  "cell", "str", "prog0",
};
static const char* const con_types[] = {
    "view",  "slice", "ref",  "link", "opt", "packed", "cap",
    "wchan", "rchan", "task", "prog", "obj", "opened",
};

static int word_in(const struct parser* p, uint32_t i, const char* const* words, uint32_t count) {
    for (uint32_t k = 0; k < count; k++) {
        if (tok_is_word(p, i, words[k])) {
            return 1;
        }
    }
    return 0;
}

/* The token after i that is no comment. */
static uint32_t code_after(const struct parser* p, uint32_t i) {
    uint32_t j = i + 1;
    while (kind_at(p, j) == T_COMMENT) {
        j++;
    }
    return j;
}

/* Whether a type begins at token i: a type word, a name of a type, a
 * qualified one (its dot directly after its first word, as at_qualified
 * reads it), an "@" or a fn type's "(". */
static int type_at(const struct parser* p, uint32_t i) {
    switch (kind_at(p, i)) {
        case T_UPPER:
        case T_REF:
        case T_FULL:
        case T_LPAREN: return 1;
        case T_LOWER:
            return word_in(p, i, prim_types, sizeof prim_types / sizeof prim_types[0])
                || word_in(p, i, con_types, sizeof con_types / sizeof con_types[0])
                || tok_is_word(p, i, "arr") || tok_is_word(p, i, "buffer")
                || kind_at(p, i + 1) == T_DOT;
        default: return 0;
    }
}

/* Whether the cursor, just after arr or buffer, is at a count: a literal,
 * or a constant's name, "N", "lib.N" or "@lib.N", with a type after it
 * (lang.md 2, "Types": arr n T, buffer n T). A type ends where its last
 * argument ends, and no token that may follow a whole type begins one, in
 * a declaration or after "at addr", so a name with a type after it is the
 * count and one without is the element type: "arr Item" and "arr N Item".
 * The checker then holds the count to be a constant (lang/const.c
 * const_count). A type written as an expression, where a channel's depth
 * or a call's next argument may follow it, is read where names are
 * resolved instead (lang/resolve.c type_run, lang/call.c type_from_exprs). */
static int at_count(const struct parser* p) {
    uint32_t i = p->pos;
    if (kind_at(p, i) == T_INT) {
        return 1;
    }
    if (kind_at(p, i) == T_FULL) {
        i = code_after(p, i);
    }
    /* The qualifier as parse_count reads it: the first word's dot directly
     * after it, as at_qualified asks, and a later word's after the
     * comments parse_qualifier passes. Bound: each turn consumes a word
     * and its dot. */
    if (kind_at(p, i) == T_LOWER && kind_at(p, i + 1) == T_DOT) {
        i = code_after(p, i + 1);
        while (kind_at(p, i) == T_LOWER && kind_at(p, code_after(p, i)) == T_DOT) {
            i = code_after(p, code_after(p, i));
        }
    }
    /* A lower-case name that is no type word, with a type after it, is no
     * type, since none is such a name: it is meant as the count, which the
     * checker refuses with what a count may be, "arr n byte". */
    return (kind_at(p, i) == T_UPPER || (kind_at(p, i) == T_LOWER && !type_at(p, i)))
        && type_at(p, code_after(p, i));
}

/* The count at_count found: a literal, or the name of a constant (A6d),
 * which the checker resolves. */
static uint32_t parse_count(struct parser* p) {
    if (kind(p) == T_INT) {
        return leaf_number(p);
    }
    accept_full(p);
    uint32_t q = 0;
    if (at_qualified(p) && !parse_qualifier(p, &q)) {
        return 0;
    }
    uint32_t count = leaf(p, N_NAME);
    if (count != 0) {
        p->u->nodes[count].a = q;
    }
    return count;
}

static uint32_t parse_type(struct parser* p);
static uint32_t parse_type_in(struct parser* p, int arg);

/* Types separated by commas: the parameters of a fn type and the results
 * after "->", which must be at least one. Decision: a fn type names no
 * parameters, since a block's parameters are named where the block is
 * written ({ a b => ... }). */
static uint32_t parse_type_list(struct parser* p, uint32_t* head, int required) {
    uint32_t tail = 0;
    *head = 0;
    if (kind(p) != T_LOWER && kind(p) != T_UPPER && kind(p) != T_LPAREN && kind(p) != T_REF
        && kind(p) != T_FULL)
    {
        if (required) {
            unexpected(p, "a type");
            return 0;
        }
        return 1; /* empty */
    }
    do {
        uint32_t t = parse_type(p);
        if (t == 0) {
            return 0;
        }
        append(p, head, &tail, t);
    } while (accept(p, T_COMMA));
    return 1;
}

/* The arguments of a type's name, "Pair int (opt str)" (lang.md 2,
 * "Types"): every type that follows the name, each one word or a type in
 * parentheses, as a call's arguments are atoms. No token that may follow a
 * whole type begins one (at_count), so the run ends where the type does;
 * how many the name takes is the checker's to say. */
static int parse_type_args(struct parser* p, uint32_t name) {
    uint32_t tail = 0;
    /* Bound: each turn consumes a token or returns. */
    while (name != 0 && type_at(p, p->pos)) {
        uint32_t a = parse_type_in(p, 1);
        if (a == 0) {
            return 0;
        }
        append(p, &p->u->nodes[name].b, &tail, a);
    }
    return name != 0;
}

static uint32_t parse_type(struct parser* p) {
    return parse_type_in(p, 0);
}

/* arg: the type is an argument of a type's name, one word or a type in
 * parentheses. */
static uint32_t parse_type_in(struct parser* p, int arg) {
    if (!enter(p)) {
        return 0;
    }
    uint32_t n = 0;
    if (accept_full(p) && kind(p) != T_UPPER && !at_qualified(p)) {
        unexpected(p, "a type's full name"); /* "@int": a lower word alone is no type's name */
        leave(p);
        return 0;
    }
    switch (kind(p)) {
        case T_UPPER:
            n = leaf(p, N_TNAME);
            if (!arg && !parse_type_args(p, n)) {
                n = 0;
            }
            break;
        case T_REF: /* ref is a keyword as a prefix and a constructor as a type */
        case T_LOWER:
            if (at_qualified(p)) {
                /* Decision: a lower word before a "." is a namespace, whatever
                 * the word: "buffer.Item" is Item of the namespace buffer. */
                uint32_t q = 0;
                if (parse_qualifier(p, &q)) {
                    n = leaf(p, N_TNAME);
                    if (n != 0) {
                        p->u->nodes[n].a = q;
                    }
                    if (!arg && !parse_type_args(p, n)) {
                        n = 0;
                    }
                }
            } else if (word_in(p, p->pos, prim_types, sizeof prim_types / sizeof prim_types[0])) {
                n = leaf(p, N_TPRIM);
            } else if (
                kind(p) == T_REF
                || word_in(p, p->pos, con_types, sizeof con_types / sizeof con_types[0])
                || tok_is_word(p, p->pos, "arr") || tok_is_word(p, p->pos, "buffer"))
            {
                if (arg) {
                    report_token(
                        p,
                        1,
                        "Unexpected",
                        "a type argument is one word: write (",
                        p->pos,
                        " ...) in parentheses");
                    break;
                }
                int array = tok_is_word(p, p->pos, "arr") || tok_is_word(p, p->pos, "buffer");
                n = leaf(p, N_TCON);
                uint32_t count = 0;
                if (n != 0 && array && at_count(p)) {
                    p->u->nodes[n].kind = N_TFIX; /* arr n T, buffer n T */
                    count = parse_count(p);
                    if (count == 0) {
                        n = 0;
                        break;
                    }
                }
                uint32_t elem = parse_type(p);
                if (elem == 0) {
                    n = 0;
                } else if (count != 0) {
                    p->u->nodes[n].a = count;
                    p->u->nodes[n].b = elem;
                } else {
                    p->u->nodes[n].a = elem;
                }
            } else {
                report_token(p, 5, "UnknownType", "\"", p->pos, "\" is not a type");
            }
            break;
        case T_LPAREN: {
            if (kind_at(p, p->pos + 1) != T_FN) {
                /* A type in parentheses, an argument of a type's name or
                 * what arr and buffer hold, "buffer (Box int)": the type
                 * itself, and the renderer writes the parentheses where
                 * the type read without them is another (lang/fmt.c). */
                advance(p);
                n = parse_type_in(p, 0);
                if (n != 0 && expect(p, T_RPAREN, "\")\"") == 0) {
                    n = 0;
                }
                break;
            }
            n = node(p, N_TFN, p->pos);
            advance(p);
            if (expect(p, T_FN, "\"fn\"") == 0) {
                n = 0;
                break;
            }
            uint32_t params = 0;
            uint32_t results = 0;
            if (parse_type_list(p, &params, 0) == 0) {
                n = 0;
                break;
            }
            if (accept(p, T_ARROW) && parse_type_list(p, &results, 1) == 0) {
                n = 0;
                break;
            }
            if (expect(p, T_RPAREN, "\")\"") == 0) {
                n = 0;
                break;
            }
            p->u->nodes[n].a = params;
            p->u->nodes[n].b = results;
            break;
        }
        default: unexpected(p, "a type"); break;
    }
    leave(p);
    return n;
}

/* ---- definitions ------------------------------------------------------ */

/* name [type] (, name [type])*: fn parameters, record fields, variant
 * fields. A type is absent when the next token ends the parameter; only
 * fn parameters may lack one (a generic parameter, lang.md 2). A field's
 * type may be followed by in and a field's name, the field a view is
 * rooted in (lang.md 2, "Binding and references"), and then by the word
 * deprecated, which is no reserved word: nothing else follows a type
 * there (lang.md 3, "A type that changed"). The name's token is the
 * field's b. */
static int parse_params(struct parser* p, uint32_t* head, int typed) {
    uint32_t tail = 0;
    *head = 0;
    while (kind(p) == T_LOWER) {
        uint32_t n = leaf(p, N_PARAM);
        uint8_t  k = kind(p);
        int      ends = k == T_COMMA || k == T_ARROW || k == T_EQ || k == T_SEMI || k == T_BAR
                     || k == T_RPAREN;
        if (!ends || typed) {
            uint32_t t = parse_type(p);
            if (t == 0) {
                return 0;
            }
            p->u->nodes[n].a = t;
            if (typed && accept(p, T_IN)) {
                uint32_t in = expect(p, T_LOWER, "a field's name");
                if (in == 0) {
                    return 0;
                }
                p->u->nodes[n].b = in;
            }
            if (typed && tok_is_word(p, p->pos, "deprecated")) {
                p->u->nodes[n].flags |= NF_DEPRECATED;
                advance(p);
            }
        }
        append(p, head, &tail, n);
        if (!accept(p, T_COMMA)) {
            return 1;
        }
        if (kind(p) != T_LOWER) {
            unexpected(p, "a parameter");
            return 0;
        }
    }
    return 1;
}

static uint32_t parse_expr(struct parser* p);
static uint32_t parse_values(struct parser* p);

static uint32_t parse_fn(struct parser* p, uint32_t d) {
    advance(p); /* fn */
    uint32_t name = expect(p, T_LOWER, "a name");
    if (name == 0) {
        return 0;
    }
    struct node* n = &p->u->nodes[d];
    n->tok = name;
    uint32_t params = 0;
    uint32_t results = 0;
    if (parse_params(p, &params, 0) == 0) {
        return 0;
    }
    if (accept(p, T_ARROW) && parse_type_list(p, &results, 1) == 0) {
        return 0;
    }
    uint32_t body = 0;
    if (accept(p, T_EQ)) {
        p->stmt = 1;
        p->top = kind(p) == T_LBRACE;
        body = parse_values(p);
        p->top = 0;
        if (body == 0) {
            return 0;
        }
    } else if (p->u->nodes[d].flags & NF_SCRUB) {
        report(p, 2, "Syntax", "scrub fn requires a body");
        return 0;
    }
    n = &p->u->nodes[d];
    n->a = params;
    n->b = results;
    n->c = body;
    return d;
}

uint64_t variant_tag(const struct unit* u, uint32_t v) {
    const struct node* n = &u->nodes[v];
    uint64_t           tag = n->d;
    if (n->b != 0) {
        tok_u64(u, u->nodes[n->b].tok, &tag); /* parse_variant saw that it fits */
    }
    return tag;
}

/* The unsigned integer types an enum's tag may be (lang.md 2, "Explicit
 * enum tags"), each with the largest tag it holds. */
static const struct tag_type {
    const char* word;
    uint64_t    max;
} tag_types[] = {
    { "byte", UINT8_MAX },
    { "u16", UINT16_MAX },
    { "u32", UINT32_MAX },
    { "u64", UINT64_MAX },
};

static const struct tag_type* tag_type_at(const struct parser* p, uint32_t i) {
    for (uint32_t k = 0; k < sizeof tag_types / sizeof tag_types[0]; k++) {
        if (tok_is_word(p, i, tag_types[k].word)) {
            return &tag_types[k];
        }
    }
    return NULL;
}

/* A variant of an enum: of an explicitly tagged one when tagged names its
 * tag type, else the index'th of an ordinary one. */
static uint32_t parse_variant(struct parser* p, const struct tag_type* tagged, uint32_t index) {
    uint32_t v = node(p, N_VARIANT, p->pos);
    if (expect(p, T_UPPER, "a variant") == 0) {
        return 0;
    }
    if (tagged != NULL) {
        if (expect(p, T_HASH, "\"#\"") == 0) {
            return 0;
        }
        uint32_t lit = expect(p, T_INT, "an unsigned integer tag");
        uint64_t tag;
        if (lit == 0) {
            return 0;
        }
        if (!tok_u64(p->u, lit, &tag) || tag > tagged->max) {
            char after[24];
            snprintf(after, sizeof after, " does not fit %s", tagged->word);
            report_token(p, 10, "Literal", "", lit, after);
            return 0;
        }
        if (unit_follows(p, lit)) {
            report(p, 2, "Lexical", "a number takes a unit in an expression alone");
            return 0;
        }
        p->u->nodes[v].b = node(p, N_INT, lit);
    } else {
        p->u->nodes[v].d = index;
    }
    uint32_t fields = 0;
    if (parse_params(p, &fields, 1) == 0) {
        return 0;
    }
    p->u->nodes[v].a = fields;
    return v;
}

static uint32_t parse_type_def(struct parser* p, uint32_t d) {
    advance(p); /* type */
    uint32_t name = expect(p, T_UPPER, "a type name");
    if (name == 0) {
        return 0;
    }
    p->u->nodes[d].tok = name;
    /* The parameters of a generic type, "type Pair A B = rec a A, b B"
     * (lang.md 2, "Definitions"): one upper-case letter each, as a
     * function's type variables are. */
    uint32_t params = 0;
    uint32_t params_tail = 0;
    while (kind(p) == T_UPPER) {
        if (tok_at(p, p->pos)->len != 1) {
            report_token(
                p,
                1,
                "Unexpected",
                "a type parameter is one upper-case letter, got \"",
                p->pos,
                "\"");
            return 0;
        }
        append(p, &params, &params_tail, leaf(p, N_TNAME));
    }
    p->u->nodes[d].b = params;
    if (expect(p, T_EQ, "\"=\"") == 0) {
        return 0;
    }
    uint32_t body = 0;
    if (kind(p) == T_REC) {
        body = leaf(p, N_REC);
        uint32_t fields = 0;
        if (parse_params(p, &fields, 1) == 0) {
            return 0;
        }
        p->u->nodes[body].a = fields;
    } else if (kind(p) == T_ENUM) {
        body = leaf(p, N_ENUM);
        uint32_t               head = 0;
        uint32_t               tail = 0;
        const struct tag_type* tagged = NULL;
        if (accept(p, T_HASH)) {
            /* enum#T: T is the tag's type and every variant writes its tag */
            tagged = tag_type_at(p, p->pos);
            if (tagged == NULL) {
                unexpected(p, "a tag type, one of byte, u16, u32 and u64");
                return 0;
            }
            p->u->nodes[body].b = leaf(p, N_TPRIM);
            if (kind(p) == T_SEMI && tok_at(p, p->pos)->len == 0) {
                advance(p);
            }
        }
        uint32_t index = 0;
        do {
            uint32_t v = parse_variant(p, tagged, index++);
            if (v == 0) {
                return 0;
            }
            append(p, &head, &tail, v);
            if (kind(p) == T_SEMI && tok_at(p, p->pos)->len == 0
                && kind_at(p, code_after(p, p->pos)) == T_BAR)
            {
                advance(p);
            }
        } while (accept(p, T_BAR));
        p->u->nodes[body].a = head;
    } else if (
        kind(p) == T_LOWER && tok_is_word(p, p->pos, "point") && kind_at(p, p->pos + 1) != T_DOT
        && type_at(p, code_after(p, p->pos)))
    {
        /* A point: "type MonoTime = point Duration" (lang.md 2, "Points"),
         * the word with a type after it; alone it is the name it was.
         * Decision: point is a word here alone, directly after a type
         * definition's "=", and no type word anywhere else, so that it
         * stays a name for everything else; "point.T" is still T of a
         * namespace point. The checker says what a point is of. */
        body = leaf(p, N_TCON);
        uint32_t span = body != 0 ? parse_type(p) : 0;
        if (span == 0) {
            return 0;
        }
        p->u->nodes[body].a = span;
    } else {
        body = parse_type(p); /* a named type: "type Msg = arr byte" */
        if (body == 0) {
            return 0;
        }
    }
    p->u->nodes[d].a = body;
    return d;
}

/* Decision: align and section follow the type, in that order, each at most
 * once; the initializer may be absent, which is zero. */
static uint32_t parse_global(struct parser* p, uint32_t d) {
    advance(p); /* global */
    uint32_t name = expect(p, T_LOWER, "a name");
    if (name == 0) {
        return 0;
    }
    p->u->nodes[d].tok = name;
    uint32_t type = parse_type(p);
    if (type == 0) {
        return 0;
    }
    uint32_t attrs = 0;
    uint32_t tail = 0;
    if (kind(p) == T_ALIGN) {
        uint32_t a = leaf(p, N_ALIGN);
        if (kind(p) != T_INT) {
            unexpected(p, "an alignment");
            return 0;
        }
        p->u->nodes[a].a = leaf_number(p);
        if (p->u->nodes[a].a == 0) {
            return 0;
        }
        append(p, &attrs, &tail, a);
    }
    if (kind(p) == T_SECTION) {
        uint32_t s = leaf(p, N_SECTION);
        if (kind(p) != T_STR) {
            unexpected(p, "a section name");
            return 0;
        }
        p->u->nodes[s].a = leaf(p, N_STR);
        append(p, &attrs, &tail, s);
    }
    uint32_t init = 0;
    if (accept(p, T_EQ)) {
        p->stmt = 1;
        init = parse_expr(p);
        if (init == 0) {
            return 0;
        }
    }
    struct node* n = &p->u->nodes[d];
    n->a = type;
    n->b = init;
    n->c = attrs;
    return d;
}

/* The Blob ID the string token tok spells in base58 (lang.md 2, "Blobs"):
 * 1, or 0 when it is not the base58 of 32 bytes. */
int blob_id(const struct unit* u, uint32_t tok, uint8_t out[32]) {
    const struct tok* t = &u->toks[tok];
    if (t->kind != T_STR || t->len < 2)
        return 0;
    const char* s = u->src + t->off + 1;
    if (t->len > 4 && s[0] == '.' && s[1] == '/') {
        for (uint32_t i = 0; i < u->blob_count; i++) {
            const struct blob_file* b = &u->blob_files[i];
            if (b->path_len == t->len - 4 && !memcmp(s + 2, b->path, b->path_len)) {
                memcpy(out, b->id, 32);
                return 1;
            }
        }
        return 0;
    }
    return base58_decode32(s, t->len - 2, out);
}

/* const NAME T = e (lang.md 2, "Definitions"): a named constant. The name
 * is an upper word, since it shares the top-level namespace with types and
 * variants, or a lower word for a unit written as it is spoken, "ms", which
 * is named only after a number (lang.md 2, "Units"); the type and the
 * value are the checker's to judge. */
static uint32_t parse_const(struct parser* p, uint32_t d) {
    advance(p); /* const */
    if (kind(p) != T_UPPER && kind(p) != T_LOWER) {
        unexpected(p, "a constant name");
        return 0;
    }
    uint32_t name = p->pos;
    advance(p);
    p->u->nodes[d].tok = name;
    uint32_t type = parse_type(p);
    if (type == 0 || expect(p, T_EQ, "\"=\"") == 0) {
        return 0;
    }
    p->stmt = 1;
    uint32_t value = 0;
    if (tok_is_word(p, p->pos, "blob") && kind_at(p, p->pos + 1) == T_STR) {
        /* blob "id" (lang.md 2, "Blobs"): a word here alone, directly after
         * the "=" of a constant and before a string literal. */
        advance(p);
        uint8_t id[32];
        if (!blob_id(p->u, p->pos, id)) {
            report(
                p,
                10,
                "Literal",
                p->u->blob_files
                    ? "expected an exact Blob ID or a file available in this revision"
                    : "a blob id is the base58 of 32 bytes");
            return 0;
        }
        value = leaf(p, N_BLOB);
    } else {
        value = parse_expr(p);
    }
    if (value == 0) {
        return 0;
    }
    struct node* n = &p->u->nodes[d];
    n->a = type;
    n->b = value;
    return d;
}

/* persist name T (lang.md 3, "Persistent roots"): a root of any type, which
 * the checker and the stacks pass judge. */
static uint32_t parse_persist(struct parser* p, uint32_t d) {
    advance(p); /* persist */
    uint32_t name = expect(p, T_LOWER, "a name");
    if (name == 0) {
        return 0;
    }
    p->u->nodes[d].tok = name;
    uint32_t type = parse_type(p);
    if (type == 0) {
        return 0;
    }
    p->u->nodes[d].a = type;
    if (accept(p, T_IN)) {
        p->u->nodes[d].b = expect(p, T_LOWER, "a storage namespace");
        if (p->u->nodes[d].b == 0) {
            return 0;
        }
    }
    return d;
}

/* ---- expressions ------------------------------------------------------ */

static uint32_t parse_stmt(struct parser* p);
static uint32_t parse_block(struct parser* p);

/* Whether the braces that open at pos close where a branch ends: before a
 * ";" (a line's end among them), an else, a "}" or the end. In an if's
 * condition such a "{" begins the then branch; any other continues the
 * condition, as a construction (cons, after an upper-case name) or a block
 * argument, and is followed by then or by more of it, as the text of an if
 * always was before. */
static int ends_branch(const struct parser* p, uint32_t pos, int cons) {
    /* The tokens before the cursor's edge, read without marking the cursor:
     * a block parses alike as a block argument and as a then branch, so only
     * the token after its "}" decides, and that is read with kind_at, which
     * marks it. A construction's fields do not parse as a block does: one
     * the edge cuts is read as a construction, as before, and the cursor
     * marked, since its "}" can still make it the then branch. */
    uint32_t end = p->u->tok_count;
    if (p->u->cursor_edge != 0 && p->u->cursor_edge - 1 < end) {
        end = p->u->cursor_edge - 1;
    }
    uint32_t depth = 0;
    uint32_t k = pos;
    /* Bound: the tokens to the end, the edge or the next definition, which
     * a brace never spans, so that a parse with unclosed braces stays
     * linear in its definitions. */
    for (; k < end; k++) {
        uint8_t t = p->u->toks[k].kind;
        if (t == T_LBRACE) {
            depth++;
        } else if (t == T_RBRACE && --depth == 0) {
            break;
        } else if (t == T_SEMI && k + 1 < end) {
            /* Where recover() resumes (starts_def): a ";" and a definition's
             * keyword, or scrub fn. Each read is before the edge and marks
             * nothing. */
            uint8_t d = p->u->toks[k + 1].kind;
            if (d == T_FN || d == T_TYPE || d == T_GLOBAL || d == T_PERSIST || d == T_CONST
                || d == T_RAW
                || (k + 2 < end && tok_is_word(p, k + 1, "scrub")
                    && p->u->toks[k + 2].kind == T_FN))
            {
                return 1;
            }
        }
    }
    if (k >= end && end < p->u->tok_count && cons) {
        (void)tok_at(p, end); /* the edge: what follows decides */
        return 0;
    }
    if (k >= end) {
        return 1; /* unclosed: an error either way, or the edge inside a block */
    }
    uint8_t next = kind_at(p, k + 1);
    return next == T_SEMI || next == T_ELSE || next == T_RBRACE || next == T_EOF;
}

/* Whether a "{" here continues the expression, as a block argument or, after
 * an upper-case name, a construction: anywhere but a for, while or match
 * header, and in an if's condition unless it begins the then branch. */
static int takes_brace(const struct parser* p, int cons) {
    return p->nobrace == NB_NONE || (p->nobrace == NB_BLOCK && !ends_branch(p, p->pos, cons));
}

/* Whether the current token can begin an atom: a literal, a name, "(" or a
 * block where one continues the expression (takes_brace). */
static int starts_atom(const struct parser* p) {
    switch (kind(p)) {
        case T_LOWER:
        case T_UPPER:
        case T_INT:
        case T_DEC:
        case T_STR:
        case T_TRUE:
        case T_FALSE:
        case T_FULL:
        case T_LPAREN: return 1;
        case T_LBRACE: return takes_brace(p, 0);
        default:       return 0;
    }
}

/* Whether the current token can begin an expression: an atom, a unary
 * operator or a keyword form. */
static int starts_expr(const struct parser* p) {
    switch (kind(p)) {
        case T_MINUS:
        case T_BANG:
        case T_TRY:
        case T_REF:
        case T_COPY:
        case T_GO:
        case T_SPAWN:
        case T_AWAIT:
        case T_AT:
        case T_ASM:
        case T_IF:
        case T_MATCH:
        case T_SELECT:
        case T_LOOP:
        case T_WHILE:
        case T_FOR:    return 1;
        default:       return starts_atom(p);
    }
}

/* Item { 1, 0 } or Item { id = 1, w = 0 }, after the type name. */
static uint32_t parse_cons(struct parser* p, uint32_t name) {
    uint32_t c = node(p, N_CONS, name);
    advance(p); /* { */
    int saved = p->nobrace;
    p->nobrace = NB_NONE;
    uint32_t head = 0;
    uint32_t tail = 0;
    int      compact = 0;
    while (kind(p) != T_RBRACE && kind(p) != T_EOF) {
        uint32_t e = parse_expr(p);
        if (e == 0) {
            return 0;
        }
        if (kind(p) == T_EQ || kind(p) == T_COLON) {
            compact |= kind(p) == T_COLON;
            /* a field's name: one lower word, and no reference, so no "@" */
            if (p->u->nodes[e].kind != N_NAME || kind_at(p, p->u->nodes[e].tok) != T_LOWER
                || p->u->toks[p->u->nodes[e].tok].full)
            {
                unexpected(p, "\",\" or \"}\"");
                return 0;
            }
            uint32_t named = node(p, N_NAMED, p->u->nodes[e].tok);
            advance(p); /* = or : */
            uint32_t v = parse_expr(p);
            if (v == 0) {
                return 0;
            }
            p->u->nodes[named].a = v;
            e = named;
        }
        append(p, &head, &tail, e);
        if (!accept(p, T_COMMA)) {
            break;
        }
    }
    p->nobrace = saved;
    if (expect(p, T_RBRACE, "\"}\"") == 0) {
        return 0;
    }
    /* Job { pixels: lend m, lo, hi } has the same tree and full form
     * as Job { pixels = lend m, lo = lo, hi = hi }. Leave positional
     * constructions and the existing check for mixed fields alone. */
    if (compact) {
        for (uint32_t* a = &head; *a; a = &p->u->nodes[*a].next) {
            struct node* v = &p->u->nodes[*a];
            if (v->kind != N_NAME || kind_at(p, v->tok) != T_LOWER || v->a
                || p->u->toks[v->tok].full)
                continue;
            uint32_t field = node(p, N_NAMED, v->tok);
            if (!field)
                return 0;
            p->u->nodes[field].a = *a;
            p->u->nodes[field].next = v->next;
            v->next = 0;
            *a = field;
        }
    }
    p->u->nodes[c].a = head;
    return c;
}

/* The unit of the number at token lit (lang.md 2, "Units"): the name of a
 * constant written directly after it, "12ms", as any reference to a
 * definition is written, "12@ms", "12lib.KB", with nothing between the
 * words. An N_NAME with its qualifier. The words are a name whatever local
 * has one of them: nothing else can stand there. */
static uint32_t parse_unit(struct parser* p, uint32_t lit) {
    uint32_t head = 0;
    uint32_t tail = 0;
    uint32_t count = 0;
    uint32_t prev = lit;
    if (kind(p) == T_FULL) {
        prev = p->pos;
        accept_full(p);
    }
    /* Bound: every turn consumes a word, NS_DEPTH_MAX of them at most. */
    for (;;) {
        uint32_t w = p->pos;
        if ((kind(p) != T_LOWER && kind(p) != T_UPPER) || !adjacent(p, prev, w)) {
            unexpected(p, "a unit's name");
            return 0;
        }
        uint32_t after = w + 2;
        int      more = kind(p) == T_LOWER && kind_at(p, w + 1) == T_DOT && adjacent(p, w, w + 1)
                     && (kind_at(p, after) == T_LOWER || kind_at(p, after) == T_UPPER)
                     && adjacent(p, w + 1, after);
        if (!more) {
            const struct tok* number = &p->u->toks[lit];
            p->u->toks[w].qual = head != 0;
            p->u->toks[w].zero = number->len == 1 && p->u->src[number->off] == '0';
            uint32_t n = leaf(p, N_NAME);
            if (n != 0) {
                p->u->nodes[n].a = head;
            }
            return n;
        }
        if (++count > NS_DEPTH_MAX) {
            report(p, 4, "Limit", "a name of more than %u namespaces", NS_DEPTH_MAX);
            return 0;
        }
        append(p, &head, &tail, leaf(p, N_NAME));
        prev = p->pos;
        advance(p); /* . */
    }
}

/* A literal, a name, a construction, a parenthesized expression or a block,
 * with any number of .field and [index] after it. */
static uint32_t parse_atom(struct parser* p) {
    uint32_t n = 0;
    if (accept_full(p) && kind(p) != T_LOWER && kind(p) != T_UPPER) {
        unexpected(p, "a name");
        return 0;
    }
    switch (kind(p)) {
        case T_INT:
        case T_DEC: {
            uint32_t lit = p->pos;
            n = leaf(p, kind(p) == T_INT ? N_INT : N_DEC);
            if (n != 0 && unit_follows(p, lit)) {
                /* The lexer refused a word run into hex digits, which may be
                 * digits themselves; an "@" is none, so it is refused here. */
                if (p->u->toks[lit].len > 1 && p->u->src[p->u->toks[lit].off + 1] == 'x') {
                    report(p, 2, "Lexical", "a hexadecimal number takes no unit");
                    return 0;
                }
                uint32_t unit = parse_unit(p, lit);
                if (unit == 0) {
                    return 0;
                }
                p->u->nodes[n].a = unit;
            }
            break;
        }
        case T_STR:   n = leaf(p, N_STR); break;
        case T_TRUE:
        case T_FALSE: n = leaf(p, N_BOOL); break;
        case T_LOWER: n = leaf(p, N_NAME); break;
        case T_UPPER:
            n = leaf(p, N_NAME);
            if (kind(p) == T_LBRACE && takes_brace(p, 1)) {
                n = parse_cons(p, p->u->nodes[n].tok);
            }
            break;
        case T_LPAREN: {
            if (!enter(p)) {
                return 0;
            }
            advance(p);
            int saved = p->nobrace;
            p->nobrace = NB_NONE;
            n = parse_expr(p);
            p->nobrace = saved;
            if (n != 0 && expect(p, T_RPAREN, "\")\"") == 0) {
                n = 0;
            }
            leave(p);
            break;
        }
        case T_LBRACE: n = parse_block(p); break;
        default:       unexpected(p, "an expression"); return 0;
    }
    while (n != 0 && (kind(p) == T_DOT || kind(p) == T_LBRACKET)) {
        if (kind(p) == T_DOT) {
            advance(p);
            if (kind(p) == T_UPPER) {
                /* scene.MsgPresent, scene.Rect { }: an upper word is no
                 * field, so what stands before it is its namespace. */
                uint32_t q = chain_qualifier(p->u, n);
                if (q == 0) {
                    unexpected(p, "a field name");
                    return 0;
                }
                uint32_t name = p->pos;
                p->u->toks[name].qual = 1;
                n = leaf(p, N_NAME);
                if (n != 0 && kind(p) == T_LBRACE && takes_brace(p, 1)) {
                    n = parse_cons(p, name);
                    if (n != 0) {
                        p->u->nodes[n].b = q;
                    }
                } else if (n != 0) {
                    p->u->nodes[n].a = q;
                }
                continue;
            }
            uint32_t f = expect(p, T_LOWER, "a field name");
            if (f == 0) {
                return 0;
            }
            uint32_t m = node(p, N_FIELD, f);
            p->u->nodes[m].a = n;
            n = m;
        } else {
            if (!enter(p)) {
                return 0;
            }
            uint32_t m = node(p, N_INDEX, p->pos);
            advance(p);
            int saved = p->nobrace;
            p->nobrace = NB_NONE;
            uint32_t i = parse_expr(p);
            p->nobrace = saved;
            if (i == 0 || expect(p, T_RBRACKET, "\"]\"") == 0) {
                return 0;
            }
            p->u->nodes[m].a = n;
            p->u->nodes[m].b = i;
            n = m;
            leave(p);
        }
    }
    return n;
}

/* Application by juxtaposition: f a b, or f () for no arguments. The head
 * and the arguments are atoms; a keyword form is parenthesized. */
static uint32_t parse_app(struct parser* p) {
    uint32_t head = parse_atom(p);
    if (head == 0) {
        return 0;
    }
    if (kind(p) == T_LPAREN && kind_at(p, p->pos + 1) == T_RPAREN) {
        uint32_t c = node(p, N_CALL, p->pos);
        advance(p);
        advance(p);
        p->u->nodes[c].a = head;
        return c;
    }
    uint32_t args = 0;
    uint32_t tail = 0;
    while (starts_atom(p)) {
        uint32_t a = parse_atom(p);
        if (a == 0) {
            return 0;
        }
        append(p, &args, &tail, a);
    }
    if (args == 0) {
        return head;
    }
    uint32_t c = node(p, N_CALL, p->u->nodes[head].tok);
    p->u->nodes[c].a = head;
    p->u->nodes[c].b = args;
    return c;
}

static int binding_token(uint8_t k) {
    return k == T_LOWER || k == T_BLANK;
}

static uint32_t parse_binding(struct parser* p) {
    return expect(p, kind(p) == T_BLANK ? T_BLANK : T_LOWER, "a name");
}

static uint32_t parse_if(struct parser* p) {
    uint32_t n;
    advance(p); /* if */
    if (kind(p) == T_LET) {
        advance(p);
        uint32_t name = parse_binding(p);
        if (name == 0 || expect(p, T_EQ, "\"=\"") == 0) {
            return 0;
        }
        n = node(p, N_IFLET, name);
    } else {
        n = node(p, N_IF, p->pos);
    }
    /* Decision (lang.md 2): a "{" whose braces close where a branch ends
     * (ends_branch) ends the condition and begins the then branch, as if
     * then stood before it; any other is a construction or a block argument,
     * as before. The then branch is read as anywhere but in a for, while or
     * match header, as it always was: an if in a condition takes a block
     * argument in its then branch, and one in a header does not. */
    int saved = p->nobrace;
    p->nobrace = NB_BLOCK;
    uint32_t cond = parse_expr(p);
    p->nobrace = saved;
    if (cond == 0 || (kind(p) != T_LBRACE && expect(p, T_THEN, "\"then\"") == 0)) {
        return 0;
    }
    p->nobrace = saved == NB_ALL ? NB_ALL : NB_NONE;
    uint32_t then = parse_stmt(p);
    p->nobrace = saved;
    if (then == 0) {
        return 0;
    }
    /* Decision (lang.md 2, "Semicolons"): no statement begins with else, so
     * a line that does continues this if, the nearest one still open, and
     * the ";" its line break supplied is passed over. One the text wrote
     * ends the if. */
    if (kind(p) == T_SEMI && tok_at(p, p->pos)->len == 0
        && kind_at(p, code_after(p, p->pos)) == T_ELSE)
    {
        advance(p);
    }
    uint32_t els = 0;
    if (accept(p, T_ELSE)) {
        els = parse_stmt(p);
        if (els == 0) {
            return 0;
        }
    }
    struct node* m = &p->u->nodes[n];
    m->a = cond;
    m->b = then;
    m->c = els;
    return n;
}

/* The expression between a keyword and the "{" of its body. */
static uint32_t parse_header(struct parser* p) {
    int saved = p->nobrace;
    p->nobrace = NB_ALL;
    uint32_t e = parse_expr(p);
    p->nobrace = saved;
    return e;
}

/* What stands where a ";" is wanted, for a message. */
#define END_OF_LINE "the end of the line or \";\""

/* The ";" after a statement, an arm or a case. It may be left out before
 * the "}" that closes the list, so that a list fits on a line (lang.md 2,
 * "Semicolons"). */
static int end_item(struct parser* p) {
    return kind(p) == T_RBRACE || expect(p, T_SEMI, END_OF_LINE) != 0;
}

/* An arm's head: an integer literal, or an upper name, perhaps qualified or
 * full, which names a variant or a constant (lang/expr.c check_match says
 * which). Decision: no expression; a head is what a reader matches by eye,
 * a number or a name, and anything else is written as an if. */
static uint32_t parse_head(struct parser* p) {
    if (kind(p) == T_INT) {
        return leaf(p, N_INT);
    }
    uint32_t q = 0;
    accept_full(p);
    if (at_qualified(p) && !parse_qualifier(p, &q)) {
        return 0;
    }
    if (kind(p) != T_UPPER) {
        unexpected(p, "a constructor, a constant or a number");
        return 0;
    }
    uint32_t n = leaf(p, N_NAME);
    if (n != 0) {
        p->u->nodes[n].a = q;
    }
    return n;
}

/* Pat a b => stmt, A | B => stmt or _ => stmt: one arm. Decision: a head is
 * a constructor and the names it binds, flat, or values that bind none, a
 * literal or a constant, joined by "|"; nothing else is matched on. "_"
 * matches what no other arm does, so it is the last. */
static uint32_t parse_arm(struct parser* p) {
    uint32_t arm = node(p, N_ARM, p->pos);
    uint32_t heads = 0;
    uint32_t tail = 0;
    uint32_t count = 0;
    if (!accept(p, T_BLANK)) {
        do {
            uint32_t h = parse_head(p);
            if (h == 0) {
                return 0;
            }
            append(p, &heads, &tail, h);
            count++;
        } while (accept(p, T_BAR));
        p->u->nodes[arm].tok = p->u->nodes[heads].tok;
    }
    uint32_t names = 0;
    tail = 0;
    while (count == 1 && p->u->nodes[heads].kind == N_NAME && binding_token(kind(p))) {
        append(p, &names, &tail, leaf(p, N_NAME));
    }
    if (expect(p, T_FATARROW, "\"=>\"") == 0) {
        return 0;
    }
    uint32_t body = parse_stmt(p);
    if (body == 0 || !end_item(p)) {
        return 0;
    }
    if (heads == 0 && kind(p) != T_RBRACE) {
        unexpected(p, "\"}\": _ is the last arm");
        return 0;
    }
    p->u->nodes[arm].a = names;
    p->u->nodes[arm].b = body;
    p->u->nodes[arm].c = heads;
    return arm;
}

static uint32_t parse_match(struct parser* p) {
    uint32_t n = node(p, N_MATCH, p->pos);
    advance(p);
    uint32_t e = parse_header(p);
    if (e == 0 || expect(p, T_LBRACE, "\"{\"") == 0 || !enter(p)) {
        return 0;
    }
    int saved = p->nobrace;
    p->nobrace = NB_NONE;
    uint32_t arms = 0;
    uint32_t tail = 0;
    while (kind(p) != T_RBRACE && kind(p) != T_EOF) {
        uint32_t arm = parse_arm(p);
        if (arm == 0) {
            return 0;
        }
        append(p, &arms, &tail, arm);
    }
    p->nobrace = saved;
    if (expect(p, T_RBRACE, "\"}\"") == 0) {
        return 0;
    }
    leave(p);
    p->u->nodes[n].a = e;
    p->u->nodes[n].b = arms;
    return n;
}

/* recv ch x => stmt, send ch v ok => stmt, await child v => stmt, until t => stmt or default =>
 * stmt: one case. until is a word only here, as recv and send are. */
static uint32_t parse_case(struct parser* p) {
    uint32_t c = node(p, N_CASE, p->pos);
    uint32_t chan = 0;
    uint32_t arg = 0;
    if (kind(p) == T_DEFAULT) {
        advance(p);
    } else if (
        kind(p) == T_AWAIT || tok_is_word(p, p->pos, "recv") || tok_is_word(p, p->pos, "send"))
    {
        int send = tok_is_word(p, p->pos, "send");
        advance(p);
        chan = parse_atom(p);
        if (chan == 0)
            return 0;
        if (send) {
            arg = parse_atom(p);
            if (arg == 0)
                return 0;
        }
        if (!binding_token(kind(p))) {
            unexpected(p, "a name");
            return 0;
        }
        uint32_t result = leaf(p, N_NAME);
        p->u->nodes[c].d = result;
    } else if (tok_is_word(p, p->pos, "until")) {
        advance(p);
        chan = parse_atom(p); /* the deadline */
        if (chan == 0) {
            return 0;
        }
    } else {
        unexpected(p, "\"recv\", \"send\", \"await\", \"until\" or \"default\"");
        return 0;
    }
    if (expect(p, T_FATARROW, "\"=>\"") == 0) {
        return 0;
    }
    uint32_t body = parse_stmt(p);
    if (body == 0 || !end_item(p)) {
        return 0;
    }
    struct node* m = &p->u->nodes[c];
    m->a = chan;
    m->b = arg;
    m->c = body;
    return c;
}

static uint32_t parse_select(struct parser* p) {
    uint32_t n = node(p, N_SELECT, p->pos);
    advance(p);
    if (expect(p, T_LBRACE, "\"{\"") == 0 || !enter(p)) {
        return 0;
    }
    int saved = p->nobrace;
    p->nobrace = NB_NONE;
    uint32_t cases = 0;
    uint32_t tail = 0;
    while (kind(p) != T_RBRACE && kind(p) != T_EOF) {
        uint32_t c = parse_case(p);
        if (c == 0) {
            return 0;
        }
        append(p, &cases, &tail, c);
    }
    p->nobrace = saved;
    if (expect(p, T_RBRACE, "\"}\"") == 0) {
        return 0;
    }
    leave(p);
    p->u->nodes[n].a = cases;
    return n;
}

static uint32_t parse_loop(struct parser* p) {
    uint32_t n = node(p, N_LOOP, p->pos);
    advance(p);
    if (kind(p) != T_LBRACE) {
        unexpected(p, "\"{\"");
        return 0;
    }
    uint32_t b = parse_block(p);
    if (b == 0) {
        return 0;
    }
    p->u->nodes[n].a = b;
    return n;
}

static uint32_t parse_while(struct parser* p) {
    uint32_t n = node(p, N_WHILE, p->pos);
    advance(p);
    uint32_t cond = parse_header(p);
    if (cond == 0) {
        return 0;
    }
    if (kind(p) != T_LBRACE) {
        unexpected(p, "\"{\"");
        return 0;
    }
    uint32_t b = parse_block(p);
    if (b == 0) {
        return 0;
    }
    p->u->nodes[n].a = cond;
    p->u->nodes[n].b = b;
    return n;
}

static uint32_t parse_for(struct parser* p) {
    advance(p); /* for */
    int      writable = accept(p, T_VAR);
    uint32_t name = parse_binding(p);
    if (name == 0 || expect(p, T_IN, "\"in\"") == 0) {
        return 0;
    }
    uint32_t n = node(p, N_FOR, name);
    if (writable) {
        p->u->nodes[n].flags |= NF_FOR_VAR;
    }
    uint32_t e = parse_header(p);
    if (e == 0) {
        return 0;
    }
    if (kind(p) != T_LBRACE) {
        unexpected(p, "\"{\"");
        return 0;
    }
    uint32_t b = parse_block(p);
    if (b == 0) {
        return 0;
    }
    p->u->nodes[n].a = e;
    p->u->nodes[n].b = b;
    return n;
}

/* The kind word after spawn (lang.md 4): coro, cell or prog, as NF_SPAWN_*,
 * or 0. The words are kind words in this position only, so cell stays a
 * type and prog a builtin everywhere else. */
static uint8_t spawn_kind(const struct parser* p) {
    if (kind(p) != T_LOWER || p->u->toks[p->pos].full) {
        return 0;
    }
    if (tok_is_word(p, p->pos, "coro")) {
        return NF_SPAWN_CORO;
    }
    if (tok_is_word(p, p->pos, "cell")) {
        return NF_SPAWN_CELL;
    }
    return tok_is_word(p, p->pos, "prog") ? NF_SPAWN_PROG : 0;
}

/* spawn prog f "name" value: the target f becomes "prog f" made of the kind
 * word at word, the tree spawn (prog f) "name" value had, so that every pass
 * after this one reads a program spawn as it did. Whether f names a
 * function or a value of type prog T is known only to the resolver, which
 * takes the prog away again for a value (lang/resolve.c spawn_target). a
 * is what followed the kind word: the target alone or its application to
 * the name and the argument. */
static uint32_t prog_target(struct parser* p, uint32_t a, uint32_t word) {
    int      applied = p->u->nodes[a].kind == N_CALL;
    uint32_t target = applied ? p->u->nodes[a].a : a;
    uint32_t call = node(p, N_CALL, word);
    uint32_t name = node(p, N_NAME, word);
    if (call == 0 || name == 0) {
        return 0;
    }
    p->u->nodes[call].flags = NF_PROG_TARGET;
    p->u->nodes[call].a = name;
    p->u->nodes[call].b = target;
    if (!applied) {
        a = node(p, N_CALL, word);
        if (!a)
            return 0;
    }
    p->u->nodes[a].a = call;
    return a;
}

/* The keyword forms and the prefix words, which bind tighter than the
 * operators and looser than application: try f x is try (f x). */
static uint32_t parse_prefix(struct parser* p) {
    switch (kind(p)) {
        case T_GO:
            /* Decision (lang.md 4, "Coroutines"): go stays a keyword, so
             * that a program written for it is told the new form. */
            report(p, 1, "Unexpected", "go f args is written spawn coro f args");
            return 0;
        case T_TRY:
        case T_REF:
        case T_COPY:
        case T_SPAWN: {
            uint32_t n = leaf(p, N_PREFIX);
            uint8_t  k = 0;
            uint32_t word = 0;
            if (p->u->toks[p->u->nodes[n].tok].kind == T_SPAWN) {
                k = spawn_kind(p);
                if (k == 0) {
                    unexpected(p, "coro, cell or prog after spawn");
                    return 0;
                }
                word = p->pos;
                advance(p);
                p->u->nodes[n].flags = k;
            }
            uint32_t a = parse_prefix(p);
            if (a == 0) {
                return 0;
            }
            if (k == NF_SPAWN_PROG) {
                a = prog_target(p, a, word);
                if (a == 0) {
                    return 0;
                }
            }
            if (k != NF_SPAWN_CORO && accept(p, T_IN)) {
                uint32_t tail = 0;
                do {
                    if (kind(p) != T_LOWER) {
                        unexpected(p, "a storage namespace");
                        return 0;
                    }
                    uint32_t binding = leaf(p, N_NAME);
                    append(p, &p->u->nodes[n].b, &tail, binding);
                } while (kind(p) == T_LOWER);
            }
            p->u->nodes[n].a = a;
            return n;
        }
        case T_AWAIT: {
            uint32_t n = leaf(p, N_AWAIT);
            uint32_t head = 0;
            uint32_t tail = 0;
            do {
                uint32_t a = parse_prefix(p);
                if (a == 0) {
                    return 0;
                }
                append(p, &head, &tail, a);
            } while (accept(p, T_COMMA));
            p->u->nodes[n].a = head;
            return n;
        }
        case T_AT: {
            uint32_t n = leaf(p, N_AT);
            uint32_t a = parse_atom(p);
            if (a == 0) {
                return 0;
            }
            uint32_t t = parse_type(p);
            if (t == 0) {
                return 0;
            }
            p->u->nodes[n].a = a;
            p->u->nodes[n].b = t;
            return n;
        }
        case T_ASM: {
            uint32_t n = leaf(p, N_ASM);
            if (kind(p) != T_STR) {
                unexpected(p, "a string");
                return 0;
            }
            p->u->nodes[n].a = leaf(p, N_STR);
            uint32_t tail = 0;
            while (kind(p) == T_LOWER) {
                append(p, &p->u->nodes[n].b, &tail, leaf(p, N_NAME));
            }
            return n;
        }
        case T_IF:     return parse_if(p);
        case T_MATCH:  return parse_match(p);
        case T_SELECT: return parse_select(p);
        case T_LOOP:   return parse_loop(p);
        case T_WHILE:  return parse_while(p);
        case T_FOR:    return parse_for(p);
        default:       return parse_app(p);
    }
}

static uint32_t parse_unary(struct parser* p) {
    if (kind(p) == T_MINUS || kind(p) == T_BANG) {
        if (!enter(p)) {
            return 0;
        }
        uint32_t n = leaf(p, N_UNARY);
        uint32_t a = parse_unary(p);
        leave(p);
        if (a == 0) {
            return 0;
        }
        p->u->nodes[n].a = a;
        return n;
    }
    return parse_prefix(p);
}

/* The binary operators of lang.md 2, loosest first; level 3 (range) is
 * not associative, the others associate to the left. The bit operators
 * bind tighter than the comparisons and the range, and among themselves
 * and against + - as in C, so that f & M != 0 is (f & M) != 0. */
#define BINARY_LEVEL_TOP 9
static int binary_level(uint8_t k) {
    switch (k) {
        case T_OROR:    return 0;
        case T_ANDAND:  return 1;
        case T_EQEQ:
        case T_NE:
        case T_LT:
        case T_LE:
        case T_GT:
        case T_GE:      return 2;
        case T_DOTDOT:  return 3;
        case T_BAR:     return 4;
        case T_CARET:   return 5;
        case T_AMP:     return 6;
        case T_SHL:
        case T_SHR:     return 7;
        case T_PLUS:
        case T_MINUS:   return 8;
        case T_STAR:
        case T_SLASH:
        case T_PERCENT: return BINARY_LEVEL_TOP;
        default:        return -1;
    }
}

static uint32_t parse_binary(struct parser* p, int level) {
    if (level > BINARY_LEVEL_TOP) {
        return parse_unary(p);
    }
    uint32_t left = parse_binary(p, level + 1);
    if (left == 0) {
        return 0;
    }
    /* Bound: each turn consumes an operator token. */
    while (binary_level(kind(p)) == level) {
        uint32_t n = leaf(p, level == 3 ? N_RANGE : N_BINARY);
        uint32_t right = parse_binary(p, level + 1);
        if (right == 0) {
            return 0;
        }
        p->u->nodes[n].a = left;
        p->u->nodes[n].b = right;
        left = n;
        if (level == 3) {
            break;
        }
    }
    return left;
}

static uint32_t parse_expr(struct parser* p) {
    if (!enter(p)) {
        return 0;
    }
    uint32_t e = parse_binary(p, 0);
    leave(p);
    return e;
}

/* Decision: the two results of a fn are written "a, b" where a statement
 * is: a fn body, a return, an expression statement. Nowhere else. */
static uint32_t parse_values(struct parser* p) {
    uint32_t e = parse_expr(p);
    if (e == 0 || kind(p) != T_COMMA) {
        return e;
    }
    uint32_t n = node(p, N_MULTI, p->u->nodes[e].tok);
    uint32_t tail = 0;
    append(p, &p->u->nodes[n].a, &tail, e);
    while (accept(p, T_COMMA)) {
        e = parse_expr(p);
        if (e == 0) {
            return 0;
        }
        append(p, &p->u->nodes[n].a, &tail, e);
    }
    return n;
}

/* ---- statements and blocks -------------------------------------------- */

/* A statement without its end: let, var, return, break, continue, assert,
 * panic, an assignment or an expression. Also what follows then, else
 * and =>. */
static uint32_t parse_stmt(struct parser* p) {
    switch (kind(p)) {
        case T_LET:
        case T_VAR: {
            uint32_t n = leaf(p, N_LET);
            uint32_t names = 0;
            uint32_t tail = 0;
            do {
                if (!binding_token(kind(p))) {
                    unexpected(p, "a name");
                    return 0;
                }
                append(p, &names, &tail, leaf(p, N_NAME));
            } while (accept(p, T_COMMA));
            if (expect(p, T_EQ, "\"=\"") == 0) {
                return 0;
            }
            uint32_t v = parse_expr(p);
            if (v == 0) {
                return 0;
            }
            p->u->nodes[n].a = names;
            p->u->nodes[n].b = v;
            return n;
        }
        case T_RETURN: {
            uint32_t n = leaf(p, N_RETURN);
            if (starts_expr(p)) {
                uint32_t v = parse_values(p);
                if (v == 0) {
                    return 0;
                }
                p->u->nodes[n].a = v;
            }
            if (accept(p, T_FROM)) {
                if (kind(p) != T_LOWER) {
                    unexpected(p, "a function name");
                    return 0;
                }
                p->u->nodes[n].b = leaf(p, N_NAME);
            }
            return n;
        }
        case T_BREAK:    return leaf(p, N_BREAK);
        case T_CONTINUE: return leaf(p, N_CONTINUE);
        case T_ASSERT:
        case T_PANIC:    {
            uint32_t n = leaf(p, kind(p) == T_ASSERT ? N_ASSERT : N_PANIC);
            uint32_t v = parse_expr(p);
            if (v == 0) {
                return 0;
            }
            p->u->nodes[n].a = v;
            return n;
        }
        default: {
            uint32_t e = parse_values(p);
            if (e == 0) {
                return 0;
            }
            if (kind(p) != T_EQ) {
                return e;
            }
            if (p->u->nodes[e].kind == N_MULTI) {
                unexpected(p, END_OF_LINE);
                return 0;
            }
            uint32_t n = leaf(p, N_ASSIGN);
            uint32_t v = parse_expr(p);
            if (v == 0) {
                return 0;
            }
            p->u->nodes[n].a = e;
            p->u->nodes[n].b = v;
            return n;
        }
    }
}

/* One or more namespace paths. Each path has the same qualifier list as a
 * reference, with its last word naming the binding. */
static uint32_t parse_use(struct parser* p) {
    uint32_t n = leaf(p, N_USE);
    uint32_t tail = 0;
    do {
        accept_full(p);
        uint32_t qual = 0;
        uint32_t last = 0;
        for (uint32_t depth = 1;; depth++) {
            uint32_t tok = expect(p, T_LOWER, "a namespace name");
            if (tok == 0) {
                return 0;
            }
            if (depth > NS_DEPTH_MAX) {
                report(p, 4, "Limit", "a name of more than %u namespaces", NS_DEPTH_MAX);
                return 0;
            }
            if (!accept(p, T_DOT)) {
                uint32_t path = node(p, N_NS_PATH, tok);
                p->u->nodes[path].a = qual;
                append(p, &p->u->nodes[n].a, &tail, path);
                break;
            }
            append(p, &qual, &last, node(p, N_NAME, tok));
        }
    } while (kind(p) == T_LOWER || kind(p) == T_FULL);
    return n;
}

uint32_t block_next_item(const struct unit* u, uint32_t* statements, uint32_t* uses) {
    uint32_t* list = statements;
    if (*uses && (!*statements || u->nodes[*uses].tok < u->nodes[*statements].tok)) {
        list = uses;
    }
    uint32_t item = *list;
    *list = u->nodes[item].next;
    return item;
}

/* Whether the statement s, the first of the block at n, is a field of a
 * construction that names no type: an assignment to a bare name, in a
 * block with no parameters and no use. */
static int bare_field(const struct parser* p, uint32_t n, uint32_t s) {
    const struct node* b = &p->u->nodes[n];
    const struct node* e = &p->u->nodes[s];
    if (b->a != 0 || b->c != 0 || e->kind != N_ASSIGN) {
        return 0;
    }
    const struct node* place = &p->u->nodes[e->a];
    const struct tok*  t = &p->u->toks[place->tok];
    return place->kind == N_NAME && place->a == 0 && t->kind == T_LOWER && !t->full;
}

/* { a = 1, b = 2 }: a construction that names no type, which the resolver
 * gives the type of the parameter it is an argument at (lang/resolve.c
 * bare_cons). The block at n turns into it at the "," after its first
 * statement, the assignment first, which turns into its first field; the
 * rest are fields too, and a "," may end them. A block cannot hold a ","
 * there, so no block reads otherwise. "{ }" and "{ a = 1 }" stay blocks:
 * the resolver turns one into a construction where a parameter wants a
 * value. */
static uint32_t parse_bare_cons(struct parser* p, uint32_t n, uint32_t first) {
    struct node* f = &p->u->nodes[first];
    f->kind = N_NAMED;
    f->tok = p->u->nodes[f->a].tok;
    f->a = f->b;
    f->b = 0;
    uint32_t tail = first;
    while (accept(p, T_COMMA) && kind(p) != T_RBRACE) {
        uint32_t name = expect(p, T_LOWER, "a field's name");
        if (name == 0 || expect(p, T_EQ, "\"=\"") == 0) {
            return 0;
        }
        uint32_t named = node(p, N_NAMED, name);
        uint32_t v = parse_expr(p);
        if (named == 0 || v == 0) {
            return 0;
        }
        p->u->nodes[named].a = v;
        append(p, &first, &tail, named);
    }
    if (expect(p, T_RBRACE, "\",\" or \"}\"") == 0) {
        return 0;
    }
    struct node* c = &p->u->nodes[n];
    c->kind = N_CONS;
    c->flags = NF_CONS_BARE;
    c->a = first;
    return n;
}

/* { stmt; stmt } or { a b => stmt }: the parameters are the lower words
 * before a "=>" right after the "{". */
static uint32_t parse_block(struct parser* p) {
    if (!enter(p)) {
        return 0;
    }
    uint32_t n = node(p, N_BLOCK, p->pos);
    advance(p); /* { */
    uint32_t k = p->pos;
    while (binding_token(kind_at(p, k))) {
        k++;
    }
    if (k > p->pos && kind_at(p, k) == T_FATARROW) {
        uint32_t tail = 0;
        while (binding_token(kind(p))) {
            append(p, &p->u->nodes[n].a, &tail, leaf(p, N_NAME));
        }
        advance(p); /* => */
    }
    int saved = p->nobrace;
    int top = p->top;
    p->nobrace = NB_NONE;
    p->top = 0;
    uint32_t stmts = 0;
    uint32_t tail = 0;
    uint32_t use_tail = 0;
    uint32_t i = 1;
    while (kind(p) != T_RBRACE && kind(p) != T_EOF) {
        if (top) {
            p->stmt = i;
        }
        if (kind(p) == T_USE) {
            uint32_t decl = parse_use(p);
            if (decl == 0 || !end_item(p)) {
                return 0;
            }
            append(p, &p->u->nodes[n].c, &use_tail, decl);
            continue;
        }
        i++;
        uint32_t s = parse_stmt(p);
        if (s != 0 && stmts == 0 && !top && kind(p) == T_COMMA && bare_field(p, n, s)) {
            uint32_t c = parse_bare_cons(p, n, s);
            p->nobrace = saved;
            leave(p);
            return c;
        }
        if (s == 0 || !end_item(p)) {
            return 0;
        }
        append(p, &stmts, &tail, s);
    }
    p->nobrace = saved;
    if (expect(p, T_RBRACE, "\"}\"") == 0) {
        return 0;
    }
    leave(p);
    p->u->nodes[n].b = stmts;
    return n;
}

/* ---- the unit --------------------------------------------------------- */

static int starts_def(const struct parser* p, uint32_t pos) {
    uint8_t k = kind_at(p, pos);
    if (tok_is_word(p, pos, "scrub") && kind_at(p, pos + 1) == T_FN)
        return 1;
    return k == T_FN || k == T_TYPE || k == T_GLOBAL || k == T_PERSIST || k == T_CONST
        || k == T_RAW;
}

/* The token after the run of comments that begins at i: comment lines one
 * after another, none skipped. */
static uint32_t run_end(const struct parser* p, uint32_t i) {
    uint32_t end = i + 1;
    /* Bound: the comment tokens of the file. */
    while (kind_at(p, end) == T_COMMENT && lines_between(p, end - 1, end) == 1) {
        end++;
    }
    return end;
}

/* Whether an empty line or the file's end follows the run that ends before
 * end, and no definition on the next line. */
static int run_ends_free(const struct parser* p, uint32_t end) {
    return kind_at(p, end) == T_EOF || lines_between(p, end - 1, end) != 1;
}

/* Collects the comments from the cursor to end, a line each. */
static void take_run(struct parser* p, uint32_t end) {
    /* Bound: the lines of the run. */
    while (p->pos < end && !p->fatal) {
        collect_comments(p, true, p->pos);
    }
}

static uint32_t parse_def(struct parser* p) {
    uint8_t  k = kind(p);
    uint32_t d = 0;
    switch (k) {
        case T_LOWER:
            if (!tok_is_word(p, p->pos, "scrub"))
                break;
            /* fall through */
        case T_RAW:
            d = node(p, N_FN, 0);
            p->u->nodes[d].flags |= k == T_RAW ? NF_RAW : NF_SCRUB;
            advance(p);
            if (kind(p) != T_FN) {
                p->def = d;
                unexpected(p, "\"fn\"");
                return 0;
            }
            break;
        case T_FN:      d = node(p, N_FN, 0); break;
        case T_TYPE:    d = node(p, N_TYPE, 0); break;
        case T_GLOBAL:  d = node(p, N_GLOBAL, 0); break;
        case T_PERSIST: d = node(p, N_PERSIST, 0); break;
        case T_CONST:   d = node(p, N_CONST, 0); break;
        default:        break;
    }
    if (d == 0) {
        return 0;
    }
    /* The comments before the definition are its first comments; those
     * inside it follow (advance appends them). */
    p->def = d;
    p->u->nodes[d].d = p->pending_head;
    p->def_tail = p->pending_tail;
    p->pending_head = 0;
    p->pending_tail = 0;
    p->stmt = 0;
    uint32_t r = 0;
    switch (p->u->nodes[d].kind) {
        case N_FN:      r = parse_fn(p, d); break;
        case N_TYPE:    r = parse_type_def(p, d); break;
        case N_GLOBAL:  r = parse_global(p, d); break;
        case N_PERSIST: r = parse_persist(p, d); break;
        case N_CONST:   r = parse_const(p, d); break;
        default:        break;
    }
    if (r == 0) {
        return 0;
    }
    if (kind(p) != T_SEMI) {
        unexpected(p, END_OF_LINE);
        return 0;
    }
    /* Decision: a comment on the line of the ";", which is the line the
     * definition ends on when its end is the ";", is the definition's; the
     * comments on the lines after it are the caller's to place. */
    uint32_t semi = p->pos;
    p->pos++;
    uint32_t beside = p->pos;
    collect_comments(p, true, semi);
    /* In a file of the tree a comment beside the ";" goes on over the
     * comment lines directly under it when an empty line or the file's
     * end follows them: one comment written over several lines, not a
     * free comment after the definition. */
    if (p->tree && p->pos != beside && kind_at(p, p->pos) == T_COMMENT
        && lines_between(p, semi, p->pos) == 1 && run_ends_free(p, run_end(p, p->pos)))
    {
        take_run(p, run_end(p, p->pos));
    }
    p->def = 0;
    p->stmt = 0;
    return d;
}

/* After an error: to the token after the next ";" that a definition keyword
 * follows, or to the end. Comments on the way are dropped, since a unit
 * with an error is never rendered. The next definition starts at depth 0:
 * a failed one returns from its blocks and brackets without leave(). */
static void recover(struct parser* p) {
    p->failed = 0;
    p->def = 0;
    p->stmt = 0;
    p->depth = 0;
    while (kind(p) != T_EOF) {
        if (kind(p) == T_SEMI && starts_def(p, p->pos + 1)) {
            p->pos++;
            return;
        }
        p->pos++;
    }
}

/* The free comments at the cursor of a file of the tree (lang.md 2,
 * "Namespaces and files"): comment lines one after another, none skipped,
 * that an empty line or the file's end follows belong to no definition.
 * Each such run is an entry of the file where it stands, appended to the
 * list, and the first entry of a file, when it is one, is the namespace's
 * comment. Lines that anything else follows on the next line are left at
 * the cursor: they are the next definition's, as every comment before a
 * definition is. Returns the entries made. */
static uint32_t free_comments(struct parser* p, uint32_t* list, uint32_t* list_tail) {
    uint32_t made = 0;
    /* Bound: each turn takes at least one comment token of the file. */
    while (kind(p) == T_COMMENT && !p->fatal) {
        uint32_t end = run_end(p, p->pos);
        if (!run_ends_free(p, end)) {
            break;
        }
        uint32_t n = node(p, N_FREE, p->pos);
        take_run(p, end);
        if (n == 0) {
            break;
        }
        p->u->nodes[n].a = p->pending_head;
        p->pending_head = 0;
        p->pending_tail = 0;
        append(p, list, list_tail, n);
        made++;
    }
    return made;
}

uint32_t parse(struct unit* u) {
    tree_finish(u);
    struct parser p;
    memset(&p, 0, sizeof p);
    p.u = u;
    unit_parse_begin(u);
    uint32_t none = node(&p, N_NONE, 0); /* index 0 is "none" */
    (void)none;
    for (uint32_t f = 0; f < u->file_count && !p.fatal; f++) {
        struct file* file = &u->files[f];
        uint32_t     before = p.errors;
        p.file = f;
        p.pos = file->tok_first;
        p.depth = 0;
        p.def = 0;
        p.stmt = 0;
        p.top = 0;
        p.nobrace = NB_NONE;
        p.failed = 0;
        p.pending_head = 0;
        p.pending_tail = 0;
        /* A text keeps every comment with the definition after it; a file
         * of the tree has free comments as well. */
        p.tree = !(u->has_text && f == 0);
        uint32_t entries = 0;
        uint32_t tail = 0;
        uint32_t count = p.tree ? free_comments(&p, &entries, &tail) : 0;
        collect_comments(&p, false, 0);
        while (kind(&p) != T_EOF && !p.fatal && count <= NS_ENTRIES_MAX) {
            if (!starts_def(&p, p.pos)) {
                unexpected(&p, "a definition");
                recover(&p);
                continue;
            }
            uint32_t d = parse_def(&p);
            if (d == 0) {
                recover(&p);
                continue;
            }
            append(&p, &entries, &tail, d);
            count += 1 + (p.tree ? free_comments(&p, &entries, &tail) : 0);
            collect_comments(&p, false, 0);
        }
        if (count > NS_ENTRIES_MAX && !p.fatal) {
            /* a namespace's limit (docs/source.md 4) */
            p.failed = 0;
            report(
                &p,
                4,
                "Limit",
                "more than %u definitions and free comments in one file",
                NS_ENTRIES_MAX);
            p.fatal = 1;
        }
        file->entries = entries;
        file->tail = p.pending_head;
        file->errors = p.errors - before;
    }
    return p.errors;
}

/* ---- the cursor ------------------------------------------------------- */

/* Whether a token at the text's end can become another as the text goes
 * on: a word, a number, an operator that begins a longer one ("-" of "->",
 * "=" of "==" and "=>"), and what the lexer could not finish that more text
 * may: a string, a number ("0x", or one run into a word still being
 * written), a quote ("`" of "`use`") or a full name's "@". Of those some
 * stay errors whatever follows ("0xg"), which read as viable: a miss, never
 * a false refusal. A bracket, a comma, "_", a closed string or a character
 * that begins no token is final as it stands. */
static bool cursor_grows(const struct unit* u, const struct tok* t) {
    char c = u->src[t->off];
    switch (t->kind) {
        case T_ERROR: return c == '"' || c == '`' || c == '@' || (c >= '0' && c <= '9');
        case T_LOWER:
        case T_UPPER:
        case T_INT:
        case T_DEC:
        case T_DOT:
        case T_EQ:
        case T_MINUS:
        case T_BANG:
        case T_LT:
        case T_GT:
        case T_AMP:
        case T_BAR:   return true;
        default:      return t->kind >= T_KW_FIRST && t->kind < T_KW_END;
    }
}

/* The first token of file f that a continuation of its text can change:
 * the last token when it touches the text's end and can grow, or what it
 * runs on from and more text can join it to, a number ("12m" may become
 * "12ms") or a quote ("`us" may become "`use`"); else the ";" the
 * end of input supplied after it ("if c" may go on "then"); else T_EOF. A
 * ";" of a newline and a comment the text wrote stay what they are. */
static uint32_t cursor_edge_of(const struct unit* u, const struct file* f) {
    uint32_t first = f->tok_first;
    uint32_t eof = u->tok_count - 1;
    uint32_t end = f->src_off + f->src_len;
    if (eof == first) {
        return eof;
    }
    uint32_t          e = eof - 1;
    const struct tok* t = &u->toks[e];
    uint32_t          otherwise = eof;
    if (t->kind == T_COMMENT) {
        return eof;
    }
    if (t->kind == T_SEMI && t->len == 0) {
        if (lex_lines(u->src, t->off, u->toks[eof].off) != 0) {
            return eof; /* a newline's */
        }
        if (e == first) {
            return e;
        }
        otherwise = e; /* the end of input's, which a continuation of the line takes back */
        e--;
        t = &u->toks[e];
    }
    if (t->off + t->len != end || !cursor_grows(u, t)) {
        return otherwise;
    }
    /* Bound: a quote and a number before the word at most. A quote joins
     * while what follows it to the end can still become "`use`", the one
     * word the lexer reads quoted (lang/lex.c). */
    for (uint32_t i = 0; i < 2 && e > first; i++) {
        const struct tok* n = &u->toks[e - 1];
        bool              quote = n->kind == T_ERROR && u->src[n->off] == '`' && end - n->off < 5
                               && memcmp(u->src + n->off, "`use`", end - n->off) == 0;
        bool              joins = n->kind == T_INT || n->kind == T_DEC || quote;
        if (!joins || n->off + n->len != u->toks[e].off) {
            break;
        }
        e--;
    }
    return e;
}

enum cursor_verdict cursor_viable(struct unit* u, const char* text, uint32_t len) {
    uint32_t room = 0;
    tree_begin(u);
    char* at = tree_room(u, &room);
    if (at == NULL || len > room) {
        return CURSOR_REFUSED;
    }
    memcpy(at, text, len);
    struct file* f = tree_file(u, NS_ROOT, "cursor", len);
    if (f == NULL) {
        return CURSOR_REFUSED;
    }
    u->has_text = 1;
    u->cursor_edge = cursor_edge_of(u, f) + 1;
    u->cursor_read = false;
    u->cursor_final = false;
    uint32_t errors = parse(u);
    u->cursor_edge = 0;
    if (errors == 0) {
        return CURSOR_COMPLETE;
    }
    return u->cursor_final ? CURSOR_FINAL : CURSOR_VIABLE;
}
