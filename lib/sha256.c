/* lib/sha256.c: see lib/sha256.h. FIPS 180-4 sections 5.1.1 (padding),
 * 5.3.3 (the initial hash value), 6.2.2 (the computation); the SHA256H,
 * SHA256H2, SHA256SU0 and SHA256SU1 instructions of the Arm ARM do the
 * rounds and the message schedule four at a time. */
#include "lib/sha256.h"

#include <arm_neon.h>
#include <stddef.h>

void* memcpy(void* restrict dst, const void* restrict src, size_t n);
void* memset(void* dst, int c, size_t n);

/* Section 4.2.2: the round constants. */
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

void sha256_init(struct sha256* h) {
    memcpy(h->state, H0, sizeof h->state);
    h->length = 0;
    h->fill = 0;
}

void sha256_update(struct sha256* h, const void* data, uint64_t len) {
    const uint8_t* p = data;
    h->length += len;
    if (h->fill != 0) { /* fill the block in hand first */
        uint64_t take = 64 - h->fill < len ? 64 - h->fill : len;
        memcpy(h->block + h->fill, p, take);
        h->fill += (uint32_t)take;
        p += take;
        len -= take;
        if (h->fill == 64) {
            compress(h->state, h->block, 1);
            h->fill = 0;
        }
    }
    uint64_t full = len / 64;
    if (full != 0) {
        compress(h->state, p, full);
        p += full * 64;
        len -= full * 64;
    }
    if (len != 0) {
        memcpy(h->block, p, len);
        h->fill = (uint32_t)len;
    }
}

void sha256_final(struct sha256* h, uint8_t out[SHA256_SIZE]) {
    /* Section 5.1.1: the rest, a 1 bit, zeros, and the length in bits as a
     * big-endian 64-bit word, in one block or two. */
    uint8_t tail[128];
    memset(tail, 0, sizeof tail);
    memcpy(tail, h->block, h->fill);
    tail[h->fill] = 0x80;
    uint64_t blocks = h->fill < 56 ? 1 : 2;
    uint64_t bits = h->length * 8;
    for (uint32_t i = 0; i < 8; i++) {
        tail[blocks * 64 - 1 - i] = (uint8_t)(bits >> (8 * i));
    }
    compress(h->state, tail, blocks);
    for (uint32_t i = 0; i < 8; i++) { /* big-endian words out */
        out[4 * i] = (uint8_t)(h->state[i] >> 24);
        out[4 * i + 1] = (uint8_t)(h->state[i] >> 16);
        out[4 * i + 2] = (uint8_t)(h->state[i] >> 8);
        out[4 * i + 3] = (uint8_t)h->state[i];
    }
}

void sha256(const void* data, uint64_t len, uint8_t out[SHA256_SIZE]) {
    struct sha256 h;
    sha256_init(&h);
    sha256_update(&h, data, len);
    sha256_final(&h, out);
}
