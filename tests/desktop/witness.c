/* Volatile state the recovery harness samples on either side of the fault. */
#include "cell/cell.h"

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    uint64_t count = 0;
    uint64_t next = 0;
    uint64_t freq;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(freq));
    for (;;) {
        uint64_t now;
        __asm__ volatile("mrs %0, cntvct_el0" : "=r"(now));
        if (now >= next) {
            count++;
            next = now + freq / 4;
            char     line[] = "recovery witness 0000000000000000\n";
            uint64_t value = count;
            for (uint32_t i = 0; i < 16; i++) {
                line[sizeof line - 3 - i] = "0123456789abcdef"[value & 15];
                value >>= 4;
            }
            cell_write(line, sizeof line - 1);
        }
    }
}
