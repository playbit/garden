/* sv/mem.h: the three builtins sv provides itself (sv/mem.c). */
#ifndef SV_MEM_H
#define SV_MEM_H

#include <stddef.h>

void* memset(void* dst, int c, size_t n);
void* memcpy(void* restrict dst, const void* restrict src, size_t n);
int   memcmp(const void* a, const void* b, size_t n);

#endif /* SV_MEM_H */
