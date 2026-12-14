/* On a 256 MiB disk the checked promises fill the device. Larger
 * fixtures can fit the whole range. Last live close returns the space. */
#ifndef TESTS_STORE_PRESSURE_H
#define TESTS_STORE_PRESSURE_H
#include "cell/cell.h"

static int64_t store_pressure(uint32_t count, uint32_t* admitted) {
    uint64_t id[2];
    int64_t  h = cell_space_create(cell_store_handle(), count, SYS_SPACE_PRIVATE, id);
    cell_assert(h > 0);
    uint8_t* p = cell_space_map(h, 0, count);
    cell_assert(p && !cell_record_retry(1));
    uint32_t i = 0;
    for (; i < count; i++) {
        int64_t r = cell_space_prepare(p + i * SYS_BLOCK_SIZE);
        if (r == SYS_E_DISK_FULL)
            break;
        cell_assert(!r);
    }
    if (admitted)
        *admitted = i;
    else
        cell_assert(i < count);
    return h;
}
#endif
