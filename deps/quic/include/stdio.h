#pragma once
#include "lang/cell/libc/stdio.h"
/* Only unused debug dumps in ngtcp2 refer to host streams. */
typedef struct quic_file FILE;
extern FILE*             stderr;
int                      fprintf(FILE*, const char*, ...);
