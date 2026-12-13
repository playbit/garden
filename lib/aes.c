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
