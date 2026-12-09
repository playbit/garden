/* Base58 of a 32-byte id, as every hash and id a person sees is written
 * (docs/home.md 2): the number the bytes make, most significant first, in
 * digits of 58, and a "1" for each leading zero byte. So 32 bytes have one
 * spelling, of 32 to 44 digits. */
#include <string.h>
#include "lang/ast.h"

static const char ALPHABET[] = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";

void base58_encode32(const uint8_t in[32], char out[45]) {
    uint8_t  digits[44] = { 0 }; /* least significant first */
    uint32_t n = 0, zeros = 0;
    while (zeros < 32 && in[zeros] == 0) {
        zeros++;
    }
    for (uint32_t i = zeros; i < 32; i++) {
        uint32_t carry = in[i];
        for (uint32_t j = 0; j < n; j++) {
            carry += (uint32_t)digits[j] * 256;
            digits[j] = (uint8_t)(carry % 58);
            carry /= 58;
        }
        /* Bound: 58^44 > 256^32, so 32 bytes never need a 45th digit. */
        while (carry != 0) {
            digits[n++] = (uint8_t)(carry % 58);
            carry /= 58;
        }
    }
    uint32_t len = 0;
    for (uint32_t i = 0; i < zeros; i++) {
        out[len++] = '1';
    }
    for (uint32_t i = n; i > 0; i--) {
        out[len++] = ALPHABET[digits[i - 1]];
    }
    out[len] = 0;
}

int base58_decode32(const char* s, uint32_t len, uint8_t out[32]) {
    uint8_t  bytes[33] = { 0 }; /* least significant first, one to catch overflow */
    uint32_t n = 0, zeros = 0;
    if (len == 0 || len > 44) {
        return 0;
    }
    while (zeros < len && s[zeros] == '1') {
        zeros++;
    }
    for (uint32_t i = zeros; i < len; i++) {
        const char* at = s[i] != 0 ? strchr(ALPHABET, s[i]) : NULL;
        if (at == NULL) {
            return 0;
        }
        uint32_t carry = (uint32_t)(at - ALPHABET);
        for (uint32_t j = 0; j < n; j++) {
            carry += (uint32_t)bytes[j] * 58;
            bytes[j] = (uint8_t)carry;
            carry >>= 8;
        }
        while (carry != 0) {
            if (n == 33) {
                return 0;
            }
            bytes[n++] = (uint8_t)carry;
            carry >>= 8;
        }
    }
    if (zeros + n != 32) {
        return 0;
    }
    memset(out, 0, zeros);
    for (uint32_t i = 0; i < n; i++) {
        out[zeros + i] = bytes[n - 1 - i];
    }
    return 1;
}
