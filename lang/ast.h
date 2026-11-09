/* lang/ast.h: the syntax tree of the Garden app language and the arena that
 * holds it: the one data structure of the compiler (docs/lang_plan.md 2).
 * A node is an index into one array, never a pointer, so a definition's
 * subtree can be hashed, rendered and compared by index. Index 0 is "none".
 * Lists (fields, parameters, arguments, statements, arms) link through
 * `next`; a node is in at most one list. Text (a name, a literal, a comment)
 * is the token's slice of the source. */
#ifndef LANG_AST_H
#define LANG_AST_H

#include <stdint.h>
#include "lang/lex.h"

enum node_kind {
    N_NONE,
    /* The unit and its definitions. Every definition keeps the comments
     * that precede it, and those inside it, in d (lang.md 2, "Lexical"). */
    N_UNIT,    /* a = definitions, b = comments after the last definition */
    N_COMMENT, /* tok = the comment */
    N_TYPE,    /* tok = name, a = N_REC or N_ENUM, d = comments */
    N_FN,      /* tok = name, a = params (N_PARAM), b = result types, c = body or
                  0 for a declaration, d = comments, flags & NF_RAW */
    N_GLOBAL,  /* tok = name, a = type, b = initializer or 0, c = attributes
                  (N_ALIGN, N_SECTION), d = comments */
    N_PERSIST, /* tok = name, a = type (N_TNAME), b = block count (N_INT), d = comments */
    N_CONST,   /* tok = name (an upper word), a = type, b = value, d = comments */
    N_REC,     /* a = fields (N_PARAM, each with a type) */
    N_ENUM,    /* a = variants */
    N_VARIANT, /* tok = constructor, a = fields (N_PARAM, each with a type) */
    N_PARAM,   /* tok = name, a = type, or 0 for a generic fn parameter */
    N_ALIGN,   /* a = N_INT */
    N_SECTION, /* a = N_STR */
    /* Types: prefix words of fixed arity (lang.md 2, "Types"). */
    N_TPRIM, /* tok = int byte float bool i8 i16 i32 u16 u32 u64 f32 cell */
    N_TNAME, /* tok = a rec, enum or generic name */
    N_TCON,  /* tok = arr vec view ref link opt packed cap wchan rchan task, a = argument */
    N_TFIX,  /* tok = fix or bound, a = count (N_INT, or N_NAME of a constant), b = element type */
    N_TFN,   /* a = parameter types, b = result types: (fn T, U -> V) */
    /* Expressions. */
    N_INT,
    N_DEC,
    N_STR,
    N_BOOL,
    N_NAME,   /* tok = a lower or upper word */
    N_MULTI,  /* a = values: "a, b", the two results of a fn, where a statement
                 is (lang.md 2, "Definitions") */
    N_FIELD,  /* a = base, tok = field name */
    N_INDEX,  /* a = base, b = index, an N_RANGE for a slice */
    N_RANGE,  /* a = low, b = high */
    N_CALL,   /* a = head, b = arguments; no arguments is the call "f ()" */
    N_CONS,   /* tok = type name, a = fields: expressions or N_NAMED */
    N_NAMED,  /* tok = field name, a = value */
    N_BLOCK,  /* a = parameters (N_NAME) of a function value, b = statements */
    N_UNARY,  /* tok = - or !, a = operand */
    N_BINARY, /* tok = operator, a = left, b = right */
    N_PREFIX, /* tok = try ref copy go spawn, a = operand */
    N_AWAIT,  /* a = operands */
    N_AT,     /* a = address, b = type */
    N_ASM,    /* a = N_STR, b = operands (N_NAME) */
    N_IF,     /* a = condition, b = then, c = else or 0 */
    N_IFLET,  /* tok = name, a = expression, b = then, c = else or 0 */
    N_MATCH,  /* a = scrutinee, b = arms */
    N_ARM,    /* tok = constructor, a = bound names (N_NAME), b = body */
    N_SELECT, /* a = cases */
    N_CASE,   /* tok = recv, send or default; a = channel, b = the name bound
                 (recv) or the value sent (send), c = body */
    N_LOOP,   /* a = block */
    N_WHILE,  /* a = condition, b = block */
    N_FOR,    /* tok = name, a = iterated, b = block */
    /* Statements, also the bodies of then, else and => (lang.md 2). */
    N_LET,    /* tok = let or var, a = names (N_NAME), b = value */
    N_ASSIGN, /* a = place, b = value */
    N_RETURN, /* a = value or 0, b = the N_NAME after from, or 0 */
    N_BREAK,
    N_CONTINUE,
    N_ASSERT, /* a = condition */
    N_PANIC,  /* a = message */
    N_KIND_COUNT
};

#define NF_RAW 1u /* N_FN: a raw fn */

struct node {
    uint8_t  kind;
    uint8_t  flags;
    uint32_t tok; /* the token that names or begins the node */
    uint32_t a;
    uint32_t b;
    uint32_t c;
    uint32_t d;
    uint32_t next;
};

/* The size a unit may reach: one source file is at most 1 MiB, and the
 * tree of a file has fewer nodes than the file has tokens. */
#define SRC_MAX         (1u << 20)
#define AST_NODES_MAX   LEX_TOKENS_MAX
#define OUT_MAX         (4u * SRC_MAX) /* the rendering adds spaces, never much */
#define PARSE_DEPTH_MAX 64u            /* nested expressions, blocks and types */

/* One compile: the source, its tokens, its nodes and the rendering, all in
 * one allocation made at start and released at exit. */
struct unit {
    char*        src;
    uint32_t     src_len;
    uint32_t     user_len; /* the program's bytes of src; what follows is the prelude */
    struct tok*  toks;
    uint32_t     tok_count;
    struct node* nodes;
    uint32_t     node_count;
    uint32_t     root; /* the N_UNIT */
    char*        out;
    uint32_t     out_len;
    int          out_overflow; /* the rendering did not fit OUT_MAX */
};

/* Builds the tree of u->toks into u->nodes. Prints one line per syntax error
 * to stderr in the format of lang.md section 5 and returns the error count;
 * after an error inside a definition it resumes at the next one. */
uint32_t parse(struct unit* u);

/* Renders u->root canonically into u->out (lang.md 2, "Syntax"). Sets
 * u->out_overflow when it does not fit. */
void fmt_unit(struct unit* u);

#endif
