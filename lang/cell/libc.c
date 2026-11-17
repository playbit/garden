/* lang/cell/libc.c: the few functions of a C library that lang/ calls, for
 * the source cell (apps/source.c), which runs lang's library in a cell,
 * where there is no C library (docs/source_plan.md G1). It is temporary:
 * it goes when lang is written in the language. It formats and handles
 * strings, and nothing more: lang says what it says through its sinks
 * (lang/out.h), which the source cell turns into records on its Channel,
 * and a cell has one log (cell_write), where abort and exit say what they
 * say. There are no streams here.
 *
 * The formatter takes what lang's formats use: %s with a precision or
 * with "*" for one, %c, %d, %i, %u and %x with the lengths l and ll, a
 * width and the flag 0, and %%. Anything else is a bug in lang, which ends
 * the cell with a line naming the format.
 *
 * qsort is a heap sort: the comparators lang gives it each order by a key
 * no two elements share (lang/graph.c, lang/merge.c), so that any correct
 * sort gives the order the Mac's C library gives, and a heap sort needs no
 * memory and has a bound. */
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "cell/cell.h"

/* ---- the end ------------------------------------------------------------ */

static void say(const char* s) {
    cell_write(s, strlen(s));
}

/* What the embedder says before the cell ends: the source cell's answer
 * not yet sent, which holds what lang said last (apps/source.c), the one
 * binary this library is linked into. */
void lang_cell_last_words(void);

void abort(void) {
    lang_cell_last_words();
    say("source: lang aborted\n");
    __builtin_trap(); /* a fault record: a bug, whose place the record names */
}

void exit(int code) {
    lang_cell_last_words();
    say("source: lang exited\n");
    cell_exit(code);
}

/* ---- strings ------------------------------------------------------------ */

size_t strlen(const char* s) {
    size_t n = 0;
    while (s[n] != 0) { /* Bound: the string's NUL */
        n++;
    }
    return n;
}

int strcmp(const char* a, const char* b) {
    size_t i = 0;
    while (a[i] != 0 && a[i] == b[i]) { /* Bound: a's NUL */
        i++;
    }
    return (int)(uint8_t)a[i] - (int)(uint8_t)b[i];
}

int strncmp(const char* a, const char* b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        if (a[i] != b[i] || a[i] == 0) {
            return (int)(uint8_t)a[i] - (int)(uint8_t)b[i];
        }
    }
    return 0;
}

char* strchr(const char* s, int c) {
    for (size_t i = 0;; i++) { /* Bound: s's NUL */
        if (s[i] == (char)c) {
            return (char*)s + i;
        }
        if (s[i] == 0) {
            return NULL;
        }
    }
}

char* strrchr(const char* s, int c) {
    const char* last = NULL;
    for (size_t i = 0;; i++) { /* Bound: s's NUL */
        if (s[i] == (char)c) {
            last = s + i;
        }
        if (s[i] == 0) {
            return (char*)last;
        }
    }
}

char* strstr(const char* s, const char* t) {
    size_t n = strlen(t);
    for (size_t i = 0; s[i] != 0 || n == 0; i++) { /* Bound: s's NUL */
        if (strncmp(s + i, t, n) == 0) {
            return (char*)s + i;
        }
    }
    return NULL;
}

char* strpbrk(const char* s, const char* set) {
    for (size_t i = 0; s[i] != 0; i++) {
        if (strchr(set, s[i]) != NULL) {
            return (char*)s + i;
        }
    }
    return NULL;
}

char* strcpy(char* dst, const char* src) {
    memcpy(dst, src, strlen(src) + 1);
    return dst;
}

char* strcat(char* dst, const char* src) {
    strcpy(dst + strlen(dst), src);
    return dst;
}

char* strncat(char* dst, const char* src, size_t n) {
    size_t d = strlen(dst);
    size_t i = 0;
    for (; i < n && src[i] != 0; i++) {
        dst[d + i] = src[i];
    }
    dst[d + i] = 0;
    return dst;
}

void* memchr(const void* s, int c, size_t n) {
    const uint8_t* p = s;
    for (size_t i = 0; i < n; i++) {
        if (p[i] == (uint8_t)c) {
            return (void*)(p + i);
        }
    }
    return NULL;
}

/* ---- qsort -------------------------------------------------------------- */

static void swap(uint8_t* a, uint8_t* b, size_t size) {
    for (size_t i = 0; i < size; i++) {
        uint8_t t = a[i];
        a[i] = b[i];
        b[i] = t;
    }
}

/* Element i of the heap of n sifted down. */
static void sift(
    uint8_t* base, size_t i, size_t n, size_t size, int (*cmp)(const void*, const void*)) {
    for (;;) { /* Bound: the heap's depth */
        size_t l = 2 * i + 1;
        size_t m = i;
        if (l < n && cmp(base + l * size, base + m * size) > 0) {
            m = l;
        }
        if (l + 1 < n && cmp(base + (l + 1) * size, base + m * size) > 0) {
            m = l + 1;
        }
        if (m == i) {
            return;
        }
        swap(base + i * size, base + m * size, size);
        i = m;
    }
}

void qsort(void* p, size_t n, size_t size, int (*cmp)(const void*, const void*)) {
    uint8_t* base = p;
    for (size_t i = n / 2; i > 0; i--) {
        sift(base, i - 1, n, size, cmp);
    }
    for (size_t end = n; end > 1; end--) {
        swap(base, base + (end - 1) * size, size);
        sift(base, 0, end - 1, size, cmp);
    }
}

/* ---- the formatter ------------------------------------------------------ */

/* The output: at most max bytes written, a NUL kept room for; len counts
 * what the whole would be, as snprintf returns it. */
struct sink {
    char*  buf;
    size_t max;
    size_t len;
};

static void emit(struct sink* k, char c) {
    if (k->max != 0 && k->len < k->max - 1) {
        k->buf[k->len] = c;
    }
    k->len++;
}

/* A number's digits in base 10 or 16, padded to width with pad. */
static void number(
    struct sink* k, uint64_t v, int negative, unsigned base, unsigned width, char pad) {
    char     digits[24];
    unsigned n = 0;
    do { /* Bound: 20 digits at most */
        digits[n++] = "0123456789abcdef"[v % base];
        v /= base;
    } while (v != 0);
    unsigned total = n + (negative ? 1u : 0u);
    if (negative && pad == '0') {
        emit(k, '-');
    }
    for (unsigned i = total; i < width; i++) {
        emit(k, pad);
    }
    if (negative && pad != '0') {
        emit(k, '-');
    }
    while (n != 0) {
        emit(k, digits[--n]);
    }
}

static void unknown(const char* fmt) {
    say("source: lang's C library has no conversion for the format: ");
    say(fmt);
    say("\n");
    __builtin_trap();
}

int vsnprintf(char* buf, size_t max, const char* fmt, va_list ap) {
    struct sink k = { buf, max, 0 };
    for (const char* f = fmt; *f != 0; f++) { /* Bound: the format's NUL */
        if (*f != '%') {
            emit(&k, *f);
            continue;
        }
        f++;
        char pad = ' ';
        if (*f == '0') {
            pad = '0';
            f++;
        }
        unsigned width = 0;
        while (*f >= '0' && *f <= '9') {
            width = width * 10 + (unsigned)(*f++ - '0');
        }
        int    has_precision = 0;
        size_t precision = 0;
        if (*f == '.') {
            has_precision = 1;
            f++;
            if (*f == '*') {
                int p = va_arg(ap, int);
                precision = p < 0 ? 0 : (size_t)p;
                f++;
            } else {
                while (*f >= '0' && *f <= '9') {
                    precision = precision * 10 + (size_t)(*f++ - '0');
                }
            }
        }
        int longs = 0;
        while (*f == 'l' && longs < 2) {
            longs++;
            f++;
        }
        switch (*f) {
            case '%': emit(&k, '%'); break;
            case 'c': emit(&k, (char)va_arg(ap, int)); break;
            case 's': {
                const char* s = va_arg(ap, const char*);
                size_t      n = 0;
                while ((!has_precision || n < precision) && s[n] != 0) {
                    n++;
                }
                for (size_t i = n; i < width; i++) {
                    emit(&k, ' ');
                }
                for (size_t i = 0; i < n; i++) {
                    emit(&k, s[i]);
                }
                break;
            }
            case 'd':
            case 'i': {
                int64_t  v = longs == 2 ? va_arg(ap, long long)
                           : longs == 1 ? va_arg(ap, long)
                                        : va_arg(ap, int);
                uint64_t m = v < 0 ? (uint64_t)0 - (uint64_t)v : (uint64_t)v;
                number(&k, m, v < 0, 10, width, pad);
                break;
            }
            case 'u':
            case 'x': {
                uint64_t v =
                    longs == 2   ? va_arg(ap, unsigned long long)
                    : longs == 1 ? va_arg(ap, unsigned long)
                                 : va_arg(ap, unsigned);
                number(&k, v, 0, *f == 'u' ? 10u : 16u, width, pad);
                break;
            }
            default: unknown(fmt); return -1;
        }
    }
    if (max != 0) {
        buf[k.len < max ? k.len : max - 1] = 0;
    }
    return (int)k.len;
}

int snprintf(char* buf, size_t max, const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, max, fmt, ap);
    va_end(ap);
    return n;
}
