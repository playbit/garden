#ifndef LIB_AES_H
#define LIB_AES_H

#include <stdint.h>

/* Encrypt one block with an expanded FIPS 197 AES-128 or AES-256 key.
 * Return zero for an invalid schedule or block size. */
int aes_encrypt(
    const uint8_t* keys, int64_t size, const uint8_t* block, int64_t len, uint8_t out[16]);

#endif
