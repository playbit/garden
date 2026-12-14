/* lang/lex.h: the tokens of the Garden app language, docs/lang.md section 2,
 * "Lexical". The lexer turns a whole file into a fixed array of tokens; the
 * parser (lang/parse.c) reads them and reports what it cannot use. A token
 * is an offset and a length into the source, never a copy: names, literals
 * and comments are rendered straight from the source text. */
#ifndef LANG_LEX_H
#define LANG_LEX_H

#include <stdint.h>

enum tok_kind {
    T_EOF,
    T_ERROR,   /* a character that begins no token, an unterminated string or
                  a number run into letters; the parser reports it */
    T_COMMENT, /* "-- ..." to the end of the line, the "--" included */
    T_LOWER,   /* [a-z][a-zA-Z0-9_]*: values, functions, primitive types */
    T_UPPER,   /* [A-Z][a-zA-Z0-9_]*: user types, variant constructors and constants */
    T_INT,     /* decimal digits, or 0x and hex digits */
    T_DEC,     /* digits "." digits */
    T_STR,     /* "...", with backslash escapes kept as written */
    T_LPAREN,
    T_RPAREN,
    T_LBRACE,
    T_RBRACE,
    T_LBRACKET,
    T_RBRACKET,
    T_COMMA,
    T_SEMI, /* ";", or with no text the end of a line after a token that can
               end a statement (lang.md 2, "Semicolons") */
    T_DOT,
    T_DOTDOT,
    T_EQ,
    T_FATARROW, /* => */
    T_ARROW,    /* -> */
    T_BAR,      /* | between enum variants, and the bit operator or */
    T_PLUS,
    T_MINUS,
    T_STAR,
    T_SLASH,
    T_PERCENT,
    T_BANG,
    T_EQEQ,
    T_NE,
    T_LT,
    T_LE,
    T_GT,
    T_GE,
    T_ANDAND,
    T_OROR,
    T_AMP,   /* & */
    T_CARET, /* ^ */
    T_SHL,   /* << */
    T_SHR,   /* >> */
    T_HASH,  /* before an enum's tag type and a variant's explicit tag */
    T_FULL,  /* "@" directly before a letter: the name after it is a full name */
    /* Keywords, in the order of lex.c's table. */
    T_KW_FIRST,
    T_FN = T_KW_FIRST,
    T_TYPE,
    T_REC,
    T_ENUM,
    T_GLOBAL,
    T_PERSIST,
    T_CONST,
    T_LET,
    T_VAR,
    T_REF,
    T_COPY,
    T_IF,
    T_THEN,
    T_ELSE,
    T_FOR,
    T_IN,
    T_LOOP,
    T_WHILE,
    T_BREAK,
    T_CONTINUE,
    T_RETURN,
    T_FROM,
    T_MATCH,
    T_ASSERT,
    T_PANIC,
    T_TRY,
    T_GO,
    T_AWAIT,
    T_SPAWN,
    T_SELECT,
    T_DEFAULT,
    T_RAW,
    T_ASM,
    T_AT,
    T_ALIGN,
    T_SECTION,
    T_TRUE,
    T_FALSE,
    T_USE,
    T_KW_END,
    T_BLANK, /* "_" in a local binding position */
    T_COLON
};

struct tok {
    uint32_t off;  /* byte offset of the first character in the source */
    uint32_t len;  /* bytes; 0 for T_EOF and for a line's end read as a T_SEMI */
    uint8_t  kind; /* enum tok_kind */
    uint8_t  qual; /* the last word of a qualified name, "scene.put": never a local
                      (set by the parser and by lang/resolve.c) */
    uint8_t full;  /* the first word after an "@": the name it begins is a full
                      name, read from the root (set by the parser) */
    uint8_t zero;  /* the name of a unit of the number 0 (set by the parser) */
};

/* Token and text budgets are independent; dense units can exhaust tokens
 * first. A quarter of SRC_MAX: src/'s full forms are about four bytes a token. */
#define LEX_TOKENS_MAX (2304u << 10)

/* Tokenizes src[0..len) into toks, T_EOF last, each token's offset counted
 * from base: a file's place in the unit's text. With NULL toks, only count. Adds the bytes of
 * identifier delimiters to quotes. Returns the token count, or 0 when the file has more than max
 * tokens. Never fails otherwise: what is no token becomes a T_ERROR token for the parser to report
 * in its own format. */
uint32_t lex(
    const char* src, uint32_t len, uint32_t base, struct tok* toks, uint32_t max, uint32_t* quotes);

/* The line breaks in src[from, to). No token holds one, so a token's line
 * is 1 and the breaks from its file's first byte to its offset, and two
 * tokens are on one line when none lies between their offsets. */
uint32_t lex_lines(const char* src, uint32_t from, uint32_t to);

#endif
