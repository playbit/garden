/* lang/lex.c: the lexer of the Garden app language, docs/lang.md section 2,
 * "Lexical". One pass over the bytes, one token per step. A line's end after a token that can end a
 * statement is a ";" (lang.md 2, "Semicolons"), a token of no text. The
 * parser is the only reader. */
#include <string.h>
#include "lang/lex.h"

static const char* const keywords[T_KW_END - T_KW_FIRST] = {
    "fn",    "type",  "rec",   "enum",     "global", "persist", "const",   "let",
    "var",   "ref",   "copy",  "if",       "then",   "else",    "for",     "in",
    "loop",  "while", "break", "continue", "return", "from",    "match",   "assert",
    "panic", "try",   "go",    "await",    "spawn",  "select",  "default", "raw",
    "asm",   "at",    "align", "section",  "true",   "false",   "use",
};

static int is_lower(char c) {
    return c >= 'a' && c <= 'z';
}

static int is_upper(char c) {
    return c >= 'A' && c <= 'Z';
}

static int is_digit(char c) {
    return c >= '0' && c <= '9';
}

static int is_hex(char c) {
    return is_digit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

static int is_alnum(char c) {
    return is_lower(c) || is_upper(c) || is_digit(c);
}

/* The keyword kind of the lower word at src[off..off+len), or T_LOWER. */
static uint8_t word_kind(const char* src, uint32_t off, uint32_t len) {
    for (uint32_t k = 0; k < T_KW_END - T_KW_FIRST; k++) {
        const char* kw = keywords[k];
        uint32_t    i = 0;
        while (i < len && kw[i] != 0 && kw[i] == src[off + i]) {
            i++;
        }
        if (i == len && kw[i] == 0) {
            return (uint8_t)(T_KW_FIRST + k);
        }
    }
    return T_LOWER;
}

/* Whether the letters at src[i..) may be a unit's name directly after a
 * decimal number (lang.md 2, "Lexical"): an upper word, or a lower word
 * that is no keyword and runs into no capital. */
static int unit_word(const char* src, uint32_t len, uint32_t i) {
    uint32_t n = 0;
    if (is_upper(src[i])) {
        return 1;
    }
    while (i + n < len && (is_lower(src[i + n]) || is_digit(src[i + n]))) {
        n++;
    }
    return n != 0 && !(i + n < len && is_upper(src[i + n])) && word_kind(src, i, n) == T_LOWER;
}

/* A number: digits, 0x and hex digits, or digits "." digits. A word right
 * after a decimal number is its unit, a token of its own that the parser
 * reads with the number, "12ms". Letters that are no unit's name, a keyword
 * or anything after hex digits, make the whole run one T_ERROR, so that
 * 12then is reported rather than read as 12 and then. */
static uint32_t lex_number(const char* src, uint32_t len, uint32_t i, uint8_t* kind) {
    uint32_t start = i;
    int      hex = 0;
    *kind = T_INT;
    if (src[i] == '0' && i + 1 < len && src[i + 1] == 'x') {
        hex = 1;
        i += 2;
        uint32_t digits = i;
        while (i < len && is_hex(src[i])) {
            i++;
        }
        if (i == digits) {
            *kind = T_ERROR;
        }
    } else {
        while (i < len && is_digit(src[i])) {
            i++;
        }
        if (i + 1 < len && src[i] == '.' && is_digit(src[i + 1])) {
            *kind = T_DEC;
            i++;
            while (i < len && is_digit(src[i])) {
                i++;
            }
        }
    }
    if (i < len && is_alnum(src[i]) && (hex || !unit_word(src, len, i))) {
        *kind = T_ERROR;
        while (i < len && is_alnum(src[i])) {
            i++;
        }
    }
    return i - start;
}

/* A string from its opening quote to its closing one. A backslash keeps the
 * byte after it, whatever it is; the renderer copies the text as written.
 * A line end before the closing quote is an error. */
static uint32_t lex_string(const char* src, uint32_t len, uint32_t i, uint8_t* kind) {
    uint32_t start = i;
    i++;
    while (i < len && src[i] != '"' && src[i] != '\n') {
        if (src[i] == '\\' && i + 1 < len && src[i + 1] != '\n') {
            i++;
        }
        i++;
    }
    if (i < len && src[i] == '"') {
        *kind = T_STR;
        i++;
    } else {
        *kind = T_ERROR;
    }
    return i - start;
}

/* One- or two-character punctuation; 0 when c begins none. */
static uint8_t lex_punct(char c, char next, uint32_t* out_len) {
    *out_len = 1;
    switch (c) {
        case '(': return T_LPAREN;
        case ')': return T_RPAREN;
        case '{': return T_LBRACE;
        case '}': return T_RBRACE;
        case '[': return T_LBRACKET;
        case ']': return T_RBRACKET;
        case '#': return T_HASH;
        case ',': return T_COMMA;
        case ';': return T_SEMI;
        case '+': return T_PLUS;
        case '*': return T_STAR;
        case '/': return T_SLASH;
        case '%': return T_PERCENT;
        case '^': return T_CARET;
        case '.':
            if (next == '.') {
                *out_len = 2;
                return T_DOTDOT;
            }
            return T_DOT;
        case '=':
            if (next == '=') {
                *out_len = 2;
                return T_EQEQ;
            }
            if (next == '>') {
                *out_len = 2;
                return T_FATARROW;
            }
            return T_EQ;
        case '-':
            if (next == '>') {
                *out_len = 2;
                return T_ARROW;
            }
            return T_MINUS;
        case '!':
            if (next == '=') {
                *out_len = 2;
                return T_NE;
            }
            return T_BANG;
        case '<':
            if (next == '=') {
                *out_len = 2;
                return T_LE;
            }
            if (next == '<') {
                *out_len = 2;
                return T_SHL;
            }
            return T_LT;
        case '>':
            if (next == '=') {
                *out_len = 2;
                return T_GE;
            }
            if (next == '>') {
                *out_len = 2;
                return T_SHR;
            }
            return T_GT;
        case '&':
            if (next == '&') {
                *out_len = 2;
                return T_ANDAND;
            }
            return T_AMP;
        case '|':
            if (next == '|') {
                *out_len = 2;
                return T_OROR;
            }
            return T_BAR;
        case '@':
            /* a full name's mark, and nothing else: "@ x" and "@1" are errors */
            return is_lower(next) || is_upper(next) || next == '`' ? T_FULL : 0;
        default: return 0;
    }
}

/* Whether a line that ends after a token of kind k ends what the token is
 * the last of (lang.md 2, "Semicolons"): Go's rule, a name, a literal, one
 * of the keywords that stand alone or a closing bracket. Every statement
 * and every definition ends in one of these, but a record of no fields,
 * whose last token is rec. And what is no token: it is reported wherever it
 * stands, and its line's end lets the parser find the definition after it. */
static int ends_line(uint8_t k) {
    switch (k) {
        case T_ERROR:
        case T_LOWER:
        case T_USE:      /* also an identifier in stored definitions predating the keyword */
        case T_UPPER:
        case T_INT:
        case T_DEC:
        case T_STR:
        case T_TRUE:
        case T_FALSE:
        case T_BREAK:
        case T_CONTINUE:
        case T_RETURN:
        case T_RPAREN:
        case T_RBRACKET:
        case T_RBRACE:   return 1;
        default:         return 0;
    }
}

uint32_t lex(
    const char* src,
    uint32_t    len,
    uint32_t    base,
    struct tok* toks,
    uint32_t    max,
    uint32_t*   quotes) {
    uint32_t n = 0;
    uint32_t i = 0;
    uint32_t line = 1;
    int      ends = 0; /* the token before this one is on this line and ends_line */
    /* Bound: every step consumes at least one byte, clears ends or returns. */
    while (n < max) {
        uint32_t end = i; /* where the token before this one ended */
        uint32_t end_line = line;
        while (i < len && (src[i] == ' ' || src[i] == '\t' || src[i] == '\r' || src[i] == '\n')) {
            if (src[i] == '\n') {
                line++;
            }
            i++;
        }
        struct tok  counted;
        struct tok* t = toks ? &toks[n] : &counted;
        t->off = i;
        t->line = line;
        t->len = 0;
        t->kind = T_EOF;
        t->qual = 0;
        t->full = 0;
        char c = i < len ? src[i] : 0;
        char next = i + 1 < len ? src[i + 1] : 0;
        int  comment = c == '-' && next == '-';
        if (ends && (line != end_line || i == len || comment)) {
            /* The line ends after that token, at its end, at the file's or
             * at a comment, which runs to the line's end: a ";" of no text
             * directly after the token, before the comment. */
            t->kind = T_SEMI;
            t->off = end + base;
            t->line = end_line;
            ends = 0;
            n++;
            continue;
        }
        if (i == len) {
            t->off += base;
            return n + 1;
        }
        if (comment) {
            t->kind = T_COMMENT;
            while (i + t->len < len && src[i + t->len] != '\n') {
                t->len++;
            }
        } else if (c == '`' && len - i >= 5 && !memcmp(src + i, "`use`", 5)) {
            /* A projection can still spell the identifier in an older source object. */
            t->kind = T_LOWER;
            t->off++;
            t->len = 3;
            i += 2; /* opening and closing quotes */
            *quotes += 2;
        } else if (is_lower(c)) {
            while (i + t->len < len && (is_lower(src[i + t->len]) || is_digit(src[i + t->len]))) {
                t->len++;
            }
            t->kind = word_kind(src, i, t->len);
            if (i + t->len < len && is_upper(src[i + t->len])) {
                t->kind = T_ERROR; /* a lower word may not contain capitals */
                while (i + t->len < len && is_alnum(src[i + t->len])) {
                    t->len++;
                }
            }
        } else if (is_upper(c)) {
            /* Decision (A6d): an upper word may hold underscores, so that a
             * constant can be spelled as the C header it mirrors spells it
             * (KIND_POINTER); a lower word still may not. */
            t->kind = T_UPPER;
            while (i + t->len < len && (is_alnum(src[i + t->len]) || src[i + t->len] == '_')) {
                t->len++;
            }
        } else if (is_digit(c)) {
            t->len = lex_number(src, len, i, &t->kind);
        } else if (c == '"') {
            t->len = lex_string(src, len, i, &t->kind);
        } else {
            t->kind = lex_punct(c, next, &t->len);
            if (t->kind == 0) {
                t->kind = T_ERROR;
                t->len = 1;
                /* Keep a UTF-8 sequence whole so the message shows the character. */
                while (i + t->len < len && (src[i + t->len] & 0xC0) == 0x80) {
                    t->len++;
                }
            }
        }
        i += t->len;
        t->off += base;
        ends = ends_line(t->kind);
        n++;
    }
    return 0;
}
