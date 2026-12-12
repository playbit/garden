/* bedrock/png.h: a PNG file of an 8-bit RGB image, uncompressed, for the frame
 * dumps of docs/m4.md 2. PNG (RFC 2083) and zlib (RFC 1950 and 1951) are
 * formats, not code. */
#ifndef BEDROCK_PNG_H
#define BEDROCK_PNG_H

#include <stdint.h>

/* Writes to fd a PNG of w x h RGB pixels given as PNG scanlines: per row a
 * filter byte, 0, then w * 3 bytes; size bytes in all. 0, or -errno from
 * the write that failed. */
int64_t png_write(int64_t fd, const uint8_t* scanlines, uint64_t size, uint32_t w, uint32_t h);

#endif /* BEDROCK_PNG_H */
