/* Source-only SDK stream. Both machines are little-endian. BUILD_BINARY
 * covers the complete flat image, including any ordered resource manifest.
 * Neither direction carries resource payloads. */
#ifndef GARDEN_BUILD_H
#define GARDEN_BUILD_H
#include <stdint.h>
#define BUILD_MAGIC 0x31444247u /* GBD1 */
enum build_kind { BUILD_INFO = 1, BUILD_C, BUILD_BINARY, BUILD_ERROR };
enum build_stage { BUILD_SERVICE, BUILD_COMPILE, BUILD_LINK, BUILD_FLATTEN };
enum build_failure { BUILD_SETUP = 1, BUILD_IO, BUILD_TIMEOUT, BUILD_OUTPUT };
#define BUILD_C_MAX      (16u << 20)
#define BUILD_BINARY_MAX 16777184u /* a reply's body less its digest */
#define BUILD_DIAG_MAX   8192u
#ifdef GARDEN_PI5_BUILD
    #define BUILD_SECONDS 900 /* cold Home on a Pi 5 exceeds six minutes */
#else
    #define BUILD_SECONDS 120 /* cold Home can take over a minute on the guest CPU */
#endif
struct build_header {
    uint32_t magic, kind, id, size;
};
struct build_error {
    uint32_t stage, status, truncated;
};
_Static_assert(sizeof(struct build_header) == 16, "GBD1 header");
_Static_assert(sizeof(struct build_error) == 12, "GBD1 diagnostic header");
_Static_assert(32 + BUILD_BINARY_MAX == BUILD_C_MAX, "a reply fits the source cell's buffer");
#endif
