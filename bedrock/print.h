/* bedrock/print.h: console output helpers. Bedrock's own messages go to stderr;
 * only cell WRITE payloads go to stdout (bedrock/main.c). */
#ifndef BEDROCK_PRINT_H
#define BEDROCK_PRINT_H

#include "bedrock/host.h"

#define BEDROCK_STDOUT 1

/* A diagnostic is one console record even when built by several print calls.
 * One page (4096 bytes including newline) holds the largest boot line and
 * its description. Overlong diagnostics end in "...\n". */
struct print_line {
    char     buf[4096];
    uint32_t n;
    bool     overflow;
};
struct print_line* bedrock_print_line(void); /* exclusively the calling thread's */
void               print_bytes(int64_t fd, const char* bytes, uint64_t n);

/* Writes all n bytes, retrying short writes and EINTR. 0 or -errno. */
int64_t write_all(int64_t fd, const void* buf, uint64_t n);
/* Serialize complete records on each output device across short writes. */
int64_t        write_record(int64_t fd, const void* buf, uint64_t n);
extern bool    bedrock_boot_report;     /* set at startup when fd 2 reaches the boot-report port */
_Noreturn void print_lock_failed(void); /* a broken record lock cannot print through itself */

/* One drain at a time for init, registered under bedrock_lock before it unlocks.
 * Fatal init shutdown waits for that output to finish before powering off. */
void init_stdout_begin(void);
void init_stdout_end(void);
void init_stdout_wait(void);

/* These terminate Bedrock (exit 2) if the write fails: a diagnostic that cannot
 * be delivered leaves nothing else to do. */
void print_i64(int64_t fd, int64_t v);  /* decimal with sign */
void print_hex(int64_t fd, uint64_t v); /* 0x and 16 hex digits */

#endif /* BEDROCK_PRINT_H */
