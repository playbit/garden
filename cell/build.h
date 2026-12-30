/* Bounds on a build inside Garden, for Source and init. */
#ifndef GARDEN_BUILD_H
#define GARDEN_BUILD_H
#include <stdint.h>
#define BUILD_C_MAX (16u << 20) /* Source's buffer for the compiler's input */
#define BUILD_BINARY_MAX                                                                           \
    16777184u /* what a build's result may carry; the compiler's own limit is SYS_PROGRAM_SIZE_MAX \
               */
#define BUILD_SECONDS 120 /* cold Home can take over a minute on the guest CPU */
#endif
