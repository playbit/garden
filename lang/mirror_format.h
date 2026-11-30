/* The framed import stream shared by graph admission and the source cell. */
#ifndef LANG_MIRROR_FORMAT_H
#define LANG_MIRROR_FORMAT_H

#include <stdint.h>

#define SOURCE_IMPORT_MAX (8u << 20) /* G files, named resource bytes and frame headers */

/* An import frame is this header, path, contents, then zeros to 8 bytes.
 * An AGENT_SOURCE_FILE export record holds the header, path and a chunk
 * of the contents; the reader concatenates records for the same path. */
#define SOURCE_FILE_ASSET UINT32_C(0x80000000) /* path_len: raw declared asset */
struct source_file {
    uint32_t path_len;
    uint32_t len;
};
_Static_assert(sizeof(struct source_file) == 8, "mirror file header");

#endif
