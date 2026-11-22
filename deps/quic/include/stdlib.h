#pragma once
#include <stddef.h>
void* malloc(size_t);
void* calloc(size_t, size_t);
void* realloc(void*, size_t);
void  free(void*);
/* The source cell and transport cell report their own fatal errors. */
#define abort quic_abort
_Noreturn void quic_abort(void);
int            atoi(const char*);
long           strtol(const char*, char**, int);
