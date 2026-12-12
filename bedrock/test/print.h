/* The diagnostic formatter's Linux calls in the host test. */
#ifndef BEDROCK_TEST_PRINT_H
#define BEDROCK_TEST_PRINT_H

#include <stdint.h>

#define LINUX_EINTR  4
#define LINUX_EFAULT 14

int64_t        linux_write(int64_t fd, const void* buf, uint64_t n);
_Noreturn void linux_exit_group(int64_t code);

#endif
