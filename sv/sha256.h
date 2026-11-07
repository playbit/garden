/* sv/sha256.h: SHA-256 on the Arm SHA-256 instructions (docs/m2.md 9). */
#ifndef SV_SHA256_H
#define SV_SHA256_H

#include <stdint.h>

#define SHA256_SIZE 32

/* Whether the instructions are there: HWCAP_SHA2 in the auxiliary vector. */
int sha256_supported(uint64_t hwcap);

/* The FIPS 180-4 test vectors through sha256; terminates sv if one fails. */
void sha256_selftest(void);

/* out = SHA-256 of the len bytes at data. Needs sha256_supported. */
void sha256(const void* data, uint64_t len, uint8_t out[SHA256_SIZE]);

#endif /* SV_SHA256_H */
