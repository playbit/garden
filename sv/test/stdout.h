/* The host ring test's Linux seam for sv/stdout.c. */
#ifndef SV_TEST_STDOUT_H
#define SV_TEST_STDOUT_H

#include <stdint.h>

int64_t linux_futex_wait(volatile uint32_t* word, uint32_t value);
int64_t linux_futex_wake(volatile uint32_t* word, uint32_t count);

#endif /* SV_TEST_STDOUT_H */
