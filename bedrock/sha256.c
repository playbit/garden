/* bedrock/sha256.c: see bedrock/sha256.h; the hash itself is lib/sha256.c, shared
 * with the cells. */
#include "bedrock/sha256.h"

#include "bedrock/linux.h"
#include "bedrock/mem.h"
#include "bedrock/print.h"
#include "bedrock/bedrock.h"

int sha256_supported(uint64_t hwcap) {
    return (hwcap & LINUX_HWCAP_SHA2) != 0;
}

/* One block with a short tail and one whose tail needs the second block. */
void sha256_selftest(void) {
    static const char    abc[] = "abc";
    static const uint8_t abc_hash[SHA256_SIZE] = {
        0xba, 0x78, 0x16, 0xbf, 0x8f, 0x01, 0xcf, 0xea, 0x41, 0x41, 0x40,
        0xde, 0x5d, 0xae, 0x22, 0x23, 0xb0, 0x03, 0x61, 0xa3, 0x96, 0x17,
        0x7a, 0x9c, 0xb4, 0x10, 0xff, 0x61, 0xf2, 0x00, 0x15, 0xad,
    };
    static const char    two[] = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
    static const uint8_t two_hash[SHA256_SIZE] = {
        0x24, 0x8d, 0x6a, 0x61, 0xd2, 0x06, 0x38, 0xb8, 0xe5, 0xc0, 0x26,
        0x93, 0x0c, 0x3e, 0x60, 0x39, 0xa3, 0x3c, 0xe4, 0x59, 0x64, 0xff,
        0x21, 0x67, 0xf6, 0xec, 0xed, 0xd4, 0x19, 0xdb, 0x06, 0xc1,
    };
    uint8_t h[SHA256_SIZE];
    sha256(abc, sizeof abc - 1, h);
    if (memcmp(h, abc_hash, SHA256_SIZE) != 0) {
        bedrock_die("sha256: the one-block test vector fails");
    }
    sha256(two, sizeof two - 1, h);
    if (memcmp(h, two_hash, SHA256_SIZE) != 0) {
        bedrock_die("sha256: the two-block test vector fails");
    }
}
