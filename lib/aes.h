#ifndef LIB_AES_H
#define LIB_AES_H

#include <stdint.h>

/* Encrypt one block with an expanded FIPS 197 AES-128 or AES-256 key.
 * Return zero for an invalid schedule or block size. */
int aes_encrypt(
    const uint8_t* keys, int64_t size, const uint8_t* block, int64_t len, uint8_t out[16]);

/* GHASH field product in wire bit order, high word first. */
void ghash_multiply(uint64_t xhi, uint64_t xlo, uint64_t hhi, uint64_t hlo, uint64_t out[2]);

#endif
