/* The host ring test's Linux seam for bedrock/stdout.c. */
#ifndef BEDROCK_TEST_STDOUT_H
#define BEDROCK_TEST_STDOUT_H

#include <stdint.h>

#define LINUX_EINTR  4
#define LINUX_EAGAIN 11

int64_t linux_futex_wait(volatile uint32_t* word, uint32_t value);
int64_t linux_futex_wake(volatile uint32_t* word, uint32_t count);

#endif /* BEDROCK_TEST_STDOUT_H */
