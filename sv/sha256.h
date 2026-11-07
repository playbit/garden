/* sv/sha256.h: the hash of lib/sha256.h on this host: whether the host has
 * the instructions, and the self-test at the store's open (docs/m2.md 9). */
#ifndef SV_SHA256_H
#define SV_SHA256_H

#include <stdint.h>

#include "lib/sha256.h"

/* Whether the instructions are there: HWCAP_SHA2 in the auxiliary vector. */
int sha256_supported(uint64_t hwcap);

/* The FIPS 180-4 test vectors through sha256; terminates sv if one fails. */
void sha256_selftest(void);

#endif /* SV_SHA256_H */
