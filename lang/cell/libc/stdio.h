/* lang/cell/libc/stdio.h: what of stdio.h lang calls in a cell, formatting
 * alone (lang/cell/libc.c): there are no streams. */
#ifndef LANG_CELL_STDIO_H
#define LANG_CELL_STDIO_H

#include <stdarg.h>
#include <stddef.h>

int snprintf(char* buf, size_t max, const char* fmt, ...) __attribute__((format(printf, 3, 4)));
int vsnprintf(char* buf, size_t max, const char* fmt, va_list ap)
    __attribute__((format(printf, 3, 0)));

#endif
