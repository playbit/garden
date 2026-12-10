/* The gateway with 2 MiB of data that it reads once: a role of more than
 * 1 MiB for a root (tests/binary-cache.py). */
#define cell_main gateway_main
#include "apps/gateway.c"
#undef cell_main

static volatile uint8_t ballast[2u << 20] = { 1 };

void cell_main(const struct sys_boot_info* boot);
void cell_main(const struct sys_boot_info* boot) {
    if (ballast[0] != 1 || ballast[sizeof ballast - 1] != 0) {
        cell_exit(1);
    }
    gateway_main(boot);
}
