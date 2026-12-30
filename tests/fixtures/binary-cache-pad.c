/* 2 MiB more of constants for tests/binary-cache.py's gateway. A linker drops
 * what no code reads, so every event reads a byte of them. */
#include "cell/cell.h"

const uint8_t binary_cache_pad[2 << 20] = { 1 };

const struct sys_event* __real_cell_event_next(void);

const struct sys_event* __wrap_cell_event_next(void) {
    cell_assert(*(const volatile uint8_t*)binary_cache_pad == 1);
    return __real_cell_event_next();
}
