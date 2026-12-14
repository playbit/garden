#include "lib/aes.h"
#include <arm_neon.h>

/* AESE adds the key before SubBytes and ShiftRows. The last round
 * omits MixColumns and the last key is a separate AddRoundKey. */
int aes_encrypt(
    const uint8_t* keys, int64_t size, const uint8_t* block, int64_t len, uint8_t out[16]) {
    if ((size != 176 && size != 240) || len != 16)
        return 0;
    uint8x16_t x = vld1q_u8(block);
    for (int64_t i = 0; i < size - 32; i += 16)
        x = vaesmcq_u8(vaeseq_u8(x, vld1q_u8(keys + i)));
    x = vaeseq_u8(x, vld1q_u8(keys + size - 32));
    vst1q_u8(out, veorq_u8(x, vld1q_u8(keys + size - 16)));
    return 1;
}

/* NIST SP 800-38D, Algorithm 1. The high bit of the first word
 * represents 1. Reverse each word so PMULL bit i represents x^i.
 * All operands have fixed width and the reduction is unconditional. */
void ghash_multiply(uint64_t xhi, uint64_t xlo, uint64_t hhi, uint64_t hlo, uint64_t out[2]) {
    uint64_t  a = __builtin_bitreverse64(xhi);
    uint64_t  b = __builtin_bitreverse64(xlo);
    uint64_t  c = __builtin_bitreverse64(hhi);
    uint64_t  d = __builtin_bitreverse64(hlo);
    poly128_t low = vmull_p64(a, c);
    poly128_t high = vmull_p64(b, d);
    poly128_t middle = vmull_p64(a ^ b, c ^ d) ^ low ^ high;
    low ^= middle << 64;
    high ^= middle >> 64;

    /* Replace x^128 by x^7 + x^2 + x + 1. The first fold leaves
     * at most seven bits above degree 127, so the second fits. */
    poly128_t carry = (high >> 121) ^ (high >> 126) ^ (high >> 127);
    high ^= carry;
    low ^= high ^ (high << 1) ^ (high << 2) ^ (high << 7);
    out[0] = __builtin_bitreverse64((uint64_t)low);
    out[1] = __builtin_bitreverse64((uint64_t)(low >> 64));
}
