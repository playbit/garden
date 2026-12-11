/* sv/print.h: unbuffered output helpers. sv's own messages go to stderr;
 * only cell WRITE payloads go to stdout (sv/main.c). */
#ifndef SV_PRINT_H
#define SV_PRINT_H

#include "sv/host.h"

#define SV_STDOUT 1

/* Writes all n bytes, retrying short writes and EINTR. 0 or -errno. */
int64_t write_all(int64_t fd, const void* buf, uint64_t n);
/* The same for cell stdout, serialized without using the supervisor lock. */
int64_t write_stdout(const void* buf, uint64_t n);

/* These terminate sv (exit 2) if the write fails: a diagnostic that cannot
 * be delivered leaves nothing else to do. */
void print_i64(int64_t fd, int64_t v);  /* decimal with sign */
void print_hex(int64_t fd, uint64_t v); /* 0x and 16 hex digits */

#endif /* SV_PRINT_H */
