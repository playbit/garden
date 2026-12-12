/* lib/sha256.h: SHA-256 on the Arm SHA-256 instructions, FIPS 180-4. The
 * second thing Bedrock and the cells share after cell/sys.h (docs/m4.md 3): a
 * content address is a definition both sides must agree on, so the store's
 * revisions (docs/m2.md 1) and the compositor's resources are named by the
 * same function. Freestanding: no host, no runtime, only memcpy and memset
 * from whoever links it. Needs the SHA2 extension, which the ISA baseline
 * has (cell/sys.h); Bedrock checks the host for it (bedrock/sha256.h). */
#ifndef LIB_SHA256_H
#define LIB_SHA256_H

#include <stdint.h>

#define SHA256_SIZE 32

/* out = SHA-256 of the len bytes at data. */
void sha256(const void* data, uint64_t len, uint8_t out[SHA256_SIZE]);

/* The same in parts, for the tree's chunk hashes (docs/kvt.md 2): init,
 * any number of updates, final. */
struct sha256 {
    uint32_t state[8];
    uint8_t  block[64]; /* bytes not yet compressed */
    uint64_t length;    /* bytes so far */
    uint32_t fill;      /* of them, in block */
};
void sha256_init(struct sha256* h);
void sha256_update(struct sha256* h, const void* data, uint64_t len);
void sha256_final(struct sha256* h, uint8_t out[SHA256_SIZE]);

#endif /* LIB_SHA256_H */
