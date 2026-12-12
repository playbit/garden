/* lang/cell/libc/string.h: what of string.h lang calls in a cell: memcpy,
 * memset, memcmp and memmove are the cell runtime's (cell/runtime/mem.c
 * and cell/mem.c), the rest lang/cell/libc.c's. */
#ifndef LANG_CELL_STRING_H
#define LANG_CELL_STRING_H

#include <stddef.h>

void*  memcpy(void* restrict dst, const void* restrict src, size_t n);
void*  memset(void* dst, int c, size_t n);
int    memcmp(const void* a, const void* b, size_t n);
void*  memmove(void* dst, const void* src, size_t n);
void*  memchr(const void* s, int c, size_t n);
size_t strlen(const char* s);
int    strcmp(const char* a, const char* b);
int    strncmp(const char* a, const char* b, size_t n);
char*  strchr(const char* s, int c);
char*  strrchr(const char* s, int c);
char*  strstr(const char* s, const char* t);
char*  strpbrk(const char* s, const char* set);
char*  strcpy(char* dst, const char* src);
char*  strcat(char* dst, const char* src);
char*  strncat(char* dst, const char* src, size_t n);

#endif
