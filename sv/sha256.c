/* sv/sha256.c: SHA-256 (FIPS 180-4) on the Arm SHA-256 instructions
 * SHA256H, SHA256H2, SHA256SU0 and SHA256SU1 (Arm ARM C7.2, the SHA2
 * extension, FEAT_SHA256) through the compiler's intrinsics; only this
 * file is compiled for them. One shot: the store hashes whole tables,
 * superblocks and revisions. sv refuses to open a store on a machine
 * without the instructions (sv/store.c). */
#include "sv/sha256.h"

#include <arm_neon.h>

#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/sv.h"

/* FIPS 180-4 section 4.2.2: the first 32 bits of the fractional parts of
 * the cube roots of the first 64 primes. */
static const uint32_t K[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

/* Section 5.3.3: the initial hash value. */
static const uint32_t H0[8] = {
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
};

int sha256_supported(uint64_t hwcap) {
    return (hwcap & LINUX_HWCAP_SHA2) != 0;
}

/* Compresses count 64-byte blocks into state. The message schedule lives
 * in four vectors of four words; round group i (four rounds) consumes
 * schedule words 4i..4i+3 and, for the first twelve groups, extends the
 * schedule four words further with SHA256SU0 and SHA256SU1. */
__attribute__((target("sha2"))) static void compress(
    uint32_t state[8], const uint8_t* block, uint64_t count) {
    uint32x4_t s0 = vld1q_u32(state);
    uint32x4_t s1 = vld1q_u32(state + 4);
    for (uint64_t n = 0; n < count; n++, block += 64) {
        uint32x4_t m[4];
        for (uint32_t j = 0; j < 4; j++) { /* the message, big-endian words */
            m[j] = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(block + 16 * j)));
        }
        uint32x4_t a = s0;
        uint32x4_t b = s1;
        uint32x4_t t = vaddq_u32(m[0], vld1q_u32(K));
        for (uint32_t i = 0; i < 16; i++) {
            uint32x4_t next = i < 15 ? vaddq_u32(m[(i + 1) & 3], vld1q_u32(K + 4 * (i + 1))) : t;
            if (i < 12) {
                m[i & 3] = vsha256su0q_u32(m[i & 3], m[(i + 1) & 3]);
            }
            uint32x4_t prev = a;
            a = vsha256hq_u32(a, b, t);
            b = vsha256h2q_u32(b, prev, t);
            if (i < 12) {
                m[i & 3] = vsha256su1q_u32(m[i & 3], m[(i + 2) & 3], m[(i + 3) & 3]);
            }
            t = next;
        }
        s0 = vaddq_u32(s0, a);
        s1 = vaddq_u32(s1, b);
    }
    vst1q_u32(state, s0);
    vst1q_u32(state + 4, s1);
}

void sha256(const void* data, uint64_t len, uint8_t out[SHA256_SIZE]) {
    uint32_t state[8];
    memcpy(state, H0, sizeof state);
    const uint8_t* p = data;
    uint64_t       full = len / 64;
    compress(state, p, full);
    /* Section 5.1.1: the rest, a 1 bit, zeros, and the length in bits as a
     * big-endian 64-bit word, in one block or two. */
    uint8_t  tail[128];
    uint64_t rest = len - full * 64;
    memset(tail, 0, sizeof tail);
    memcpy(tail, p + full * 64, rest);
    tail[rest] = 0x80;
    uint64_t blocks = rest < 56 ? 1 : 2;
    uint64_t bits = len * 8;
    for (uint32_t i = 0; i < 8; i++) {
        tail[blocks * 64 - 1 - i] = (uint8_t)(bits >> (8 * i));
    }
    compress(state, tail, blocks);
    for (uint32_t i = 0; i < 8; i++) { /* big-endian words out */
        out[4 * i] = (uint8_t)(state[i] >> 24);
        out[4 * i + 1] = (uint8_t)(state[i] >> 16);
        out[4 * i + 2] = (uint8_t)(state[i] >> 8);
        out[4 * i + 3] = (uint8_t)state[i];
    }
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
        sv_die("sha256: the one-block test vector fails");
    }
    sha256(two, sizeof two - 1, h);
    if (memcmp(h, two_hash, SHA256_SIZE) != 0) {
        sv_die("sha256: the two-block test vector fails");
    }
}
