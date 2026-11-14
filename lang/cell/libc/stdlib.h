/* lang/cell/libc/stdlib.h: what of stdlib.h lang calls in a cell
 * (lang/cell/libc.c). */
#ifndef LANG_CELL_STDLIB_H
#define LANG_CELL_STDLIB_H

#include <stddef.h>

_Noreturn void abort(void);
_Noreturn void exit(int code);
void           qsort(void* base, size_t n, size_t size, int (*cmp)(const void*, const void*));

#endif
