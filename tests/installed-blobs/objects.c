/* The fixture's read-only origin. Private filesystem records, including every
 * verified range cache key, use the production runtime. */
#include "cell/cell.h"

extern const uint8_t origin_start[], origin_end[];
int64_t              __real_cell_record_read(
    const uint8_t* key, int64_t key_size, int64_t offset, uint8_t* into, int64_t count);

int64_t __wrap_cell_record_read(
    const uint8_t* key, int64_t key_size, int64_t offset, uint8_t* into, int64_t count) {
    const uint8_t* end = origin_end;
    for (const uint8_t* p = origin_start; p < end;) {
        uint64_t size;
        cell_assert(end - p >= 40);
        memcpy(&size, p + 32, sizeof(size));
        cell_assert(size <= (uint64_t)(end - p - 40));
        if (key_size == 32 && !memcmp(key, p, 32)) {
            if (offset < 0 || count < 0 || (uint64_t)offset > size
                || (uint64_t)count > size - (uint64_t)offset)
                return SYS_E_INVALID;
            memcpy(into, p + 40 + offset, (size_t)count);
            return (int64_t)size;
        }
        p += 40 + size;
    }
    return __real_cell_record_read(key, key_size, offset, into, count);
}
