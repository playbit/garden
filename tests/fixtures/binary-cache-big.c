/* A binary of more than 3 MiB (tests/binary-cache.py). The test writes a
 * pattern over its 3 MiB of data after the build, and the cell checks the
 * pattern byte for byte, so that a block or a page of the binary that went
 * wrong on its way through the cache is seen. */
#include "cell/cell.h"

#define FILL (3u << 20)
/* The test finds the mark and writes the pattern after it. */
static volatile uint8_t fill[16 + FILL] = "binary-cache-big";

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    for (uint32_t i = 0; i < FILL; i++) {
        if (fill[16 + i] != (uint8_t)(i * 7 + (i >> 12) * 13 + (i >> 21))) {
            cell_write("big: a byte is not the one pushed\n", 34);
            cell_exit(1);
        }
    }
    cell_write("big: 3145728 bytes as pushed\n", 29);
}
