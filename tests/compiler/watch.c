/* The same caller on two labels. Only the witness is started with discard.
 * A 31-byte copy with a lowercase g at offset eight exercises edited.g. */
#include "cell/cell.h"

void cell_main(const struct sys_boot_info* boot) {
    uint8_t src[31] = { [8] = 103 }, dst[31];
    for (;;) {
        cell_assert(memcpy(dst, src, sizeof src) == dst);
        cell_assert(dst[8] == 103 || dst[8] == 71);
        if (boot->flags & SYS_CELL_DISCARD) {
            cell_assert(dst[8] == 103);
            cell_write("witness 103\n", 12);
        } else if (dst[8] == 103) {
            cell_write("edited 103\n", 11);
        } else {
            cell_write("edited 71\n", 10);
        }
        uint64_t now = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
        cell_wait_until(now + 100000000);
    }
}
