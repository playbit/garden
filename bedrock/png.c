/* bedrock/png.c: see bedrock/png.h. The signature, IHDR, one IDAT holding a zlib
 * stream of stored deflate blocks, IEND; CRC-32 per chunk, Adler-32 on
 * the stream. Nothing is compressed: the dumps are for eyes and hashes. */
#include "bedrock/png.h"

#include <stddef.h>

#include "bedrock/print.h"

#define BLOCK_MAX 65535 /* bytes in one stored deflate block */

static uint32_t crc_table[256];
static int      crc_ready;

/* The CRC-32 of PNG: the polynomial 0xEDB88320, reflected, as RFC 2083
 * annex D gives it. */
static void crc_init(void) {
    for (uint32_t n = 0; n < 256; n++) {
        uint32_t c = n;
        for (uint32_t k = 0; k < 8; k++) {
            c = (c & 1) != 0 ? 0xEDB88320u ^ (c >> 1) : c >> 1;
        }
        crc_table[n] = c;
    }
    crc_ready = 1;
}

static uint32_t crc_update(uint32_t crc, const uint8_t* p, uint64_t n) {
    for (uint64_t i = 0; i < n; i++) {
        crc = crc_table[(crc ^ p[i]) & 0xff] ^ (crc >> 8);
    }
    return crc;
}

static void be32(uint8_t* p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)v;
}

/* A whole chunk: its length, type, data and CRC. */
static int64_t chunk(int64_t fd, const char* type, const uint8_t* data, uint32_t n) {
    uint8_t head[8];
    be32(head, n);
    for (uint32_t i = 0; i < 4; i++) {
        head[4 + i] = (uint8_t)type[i];
    }
    uint32_t crc = crc_update(crc_update(0xFFFFFFFFu, head + 4, 4), data, n) ^ 0xFFFFFFFFu;
    uint8_t  tail[4];
    be32(tail, crc);
    int64_t r = write_all(fd, head, sizeof head);
    if (r >= 0 && n != 0) {
        r = write_all(fd, data, n);
    }
    if (r >= 0) {
        r = write_all(fd, tail, sizeof tail);
    }
    return r;
}

/* The IDAT chunk, streamed: the zlib header, the stored blocks, the
 * Adler-32, with the CRC running over all of it. */
static int64_t idat(int64_t fd, const uint8_t* scanlines, uint64_t size) {
    uint64_t blocks = (size + BLOCK_MAX - 1) / BLOCK_MAX;
    uint64_t length = 2 + blocks * 5 + size + 4;
    uint8_t  head[8] = { 0, 0, 0, 0, 'I', 'D', 'A', 'T' };
    be32(head, (uint32_t)length);
    int64_t r = write_all(fd, head, sizeof head);
    if (r < 0) {
        return r;
    }
    uint32_t             crc = crc_update(0xFFFFFFFFu, head + 4, 4);
    static const uint8_t zlib[2] = { 0x78, 0x01 }; /* deflate, 32 KiB window, no dictionary */
    crc = crc_update(crc, zlib, sizeof zlib);
    r = write_all(fd, zlib, sizeof zlib);
    uint64_t a = 1;
    uint64_t b = 0;
    /* Bound: blocks, each BLOCK_MAX bytes but the last. */
    for (uint64_t off = 0; r >= 0 && off < size; off += BLOCK_MAX) {
        uint64_t n = size - off < BLOCK_MAX ? size - off : BLOCK_MAX;
        uint8_t  bh[5] = {
            off + n == size ? 1 : 0, (uint8_t)n, (uint8_t)(n >> 8), (uint8_t)~n, (uint8_t)(~n >> 8)
        };
        crc = crc_update(crc_update(crc, bh, sizeof bh), scanlines + off, n);
        for (uint64_t i = 0; i < n; i++) { /* Adler-32: a and b fit a uint64_t over one block */
            a += scanlines[off + i];
            b += a;
        }
        a %= 65521;
        b %= 65521;
        r = write_all(fd, bh, sizeof bh);
        if (r >= 0) {
            r = write_all(fd, scanlines + off, n);
        }
    }
    if (r < 0) {
        return r;
    }
    uint8_t tail[8];
    be32(tail, (uint32_t)((b << 16) | a));
    crc = crc_update(crc, tail, 4) ^ 0xFFFFFFFFu;
    be32(tail + 4, crc);
    return write_all(fd, tail, sizeof tail);
}

int64_t png_write(int64_t fd, const uint8_t* scanlines, uint64_t size, uint32_t w, uint32_t h) {
    if (!crc_ready) {
        crc_init();
    }
    static const uint8_t signature[8] = { 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A };
    int64_t              r = write_all(fd, signature, sizeof signature);
    if (r < 0) {
        return r;
    }
    uint8_t ihdr[13];
    be32(ihdr, w);
    be32(ihdr + 4, h);
    ihdr[8] = 8;  /* bits per sample */
    ihdr[9] = 2;  /* color type: RGB */
    ihdr[10] = 0; /* compression: deflate */
    ihdr[11] = 0; /* filter method 0 */
    ihdr[12] = 0; /* no interlace */
    r = chunk(fd, "IHDR", ihdr, sizeof ihdr);
    if (r >= 0) {
        r = idat(fd, scanlines, size);
    }
    if (r >= 0) {
        r = chunk(fd, "IEND", NULL, 0);
    }
    return r;
}
