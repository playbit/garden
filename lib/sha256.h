/* lib/sha256.h: SHA-256 on the Arm SHA-256 instructions, FIPS 180-4. The
 * second thing sv and the cells share after cell/sys.h (docs/m4.md 3): a
 * content address is a definition both sides must agree on, so the store's
 * revisions (docs/m2.md 1) and the compositor's resources are named by the
 * same function. Freestanding: no host, no runtime, only memcpy and memset
 * from whoever links it. Needs the SHA2 extension, which the ISA baseline
 * has (cell/sys.h); sv checks the host for it (sv/sha256.h). */
#ifndef LIB_SHA256_H
#define LIB_SHA256_H

#include <stdint.h>

#define SHA256_SIZE 32

/* out = SHA-256 of the len bytes at data. */
void sha256(const void* data, uint64_t len, uint8_t out[SHA256_SIZE]);

#endif /* LIB_SHA256_H */
