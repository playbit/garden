/* lang/out.h: where lang's library says things (docs/source_plan.md L3b):
 * an operation's answer and what is wrong, each through a sink its
 * embedder gives, so that no file of the library names a stream of the
 * process. On the Mac the command line binds the answer to stdout and
 * what is wrong to stderr (lang/main.c, lang/cmdgraph.c); in the source
 * cell they are records on a Channel and its log.
 *
 * A sink takes bytes in the order they are said; a line may come in more
 * than one write. It cannot refuse them: what it does with bytes it cannot
 * pass on is its embedder's to say. */
#ifndef LANG_OUT_H
#define LANG_OUT_H

#include <stdarg.h>
#include <stdint.h>

/* The most one out_printf writes: a line of lang's, with names of at most
 * DEF_STR_MAX bytes (lang/check.h), paths and hashes. A text of any
 * length, a definition's, a comment or a rendering, goes through out_bytes
 * or out_put, never through a "%s". */
#define OUT_LINE_MAX 8192u

struct out {
    void (*write)(void* arg, const char* bytes, uint32_t len);
    void* arg;
};

void out_bytes(struct out* o, const char* bytes, uint32_t len);
/* A NUL-terminated string, of any length. */
void out_put(struct out* o, const char* s);
void out_char(struct out* o, char c);
/* a, b and c one after another, each a NUL-terminated string of any
 * length: a line that holds what a caller gave, a name or a path, which
 * nothing has bounded yet. */
void out_put3(struct out* o, const char* a, const char* b, const char* c);
/* Formatted as printf formats, into OUT_LINE_MAX bytes: a result longer
 * than that is a bug of lang's, which is said through o before the process
 * aborts. */
void out_printf(struct out* o, const char* fmt, ...) __attribute__((format(printf, 2, 3)));
void out_vprintf(struct out* o, const char* fmt, va_list ap);

#endif
