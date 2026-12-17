/* N6.2. The checker assigns one slot per simultaneously live value and
 * places ordinary callees above their callers. A stack has no separate
 * top. Its length lives in the first eight bytes. Growth maps on touch,
 * and reusing a slot only requires writing the new value at its base. */
#include "cell/cell.h"

/* As in lang/emit.c for programs with the scheduler. The cell runtime
 * validates this strong definition at startup and services first touches. */
const uint32_t cell_stack_count = SYS_DATA_STACKS_MAX;

void* app_stack(int64_t slot) {
    cell_assert((uint64_t)slot < cell_stack_count);
    return cell_stack_base((uint32_t)slot);
}

/* Array and buffer parameters and results are private copies. The source
 * can also be a borrowed range, including an empty or overlapping one. */
void* app_stack_copy(int64_t* dst, const void* src, int64_t n, int64_t stride, int64_t header) {
    cell_assert(
        n >= 0 && stride > 0
        && (uint64_t)n <= (SYS_DATA_STACK_SIZE - sizeof *dst) / (uint64_t)stride);
    /* The selected runtime sees the complete array assignment, including
     * its length. A slice or a fixed array supplies only elements. */
    if (header) {
        if (dst != src)
            memmove(dst, src, sizeof *dst + (size_t)n * (size_t)stride);
        return dst;
    }
    if (n && dst + 1 != src)
        memmove(dst + 1, src, (size_t)n * (size_t)stride);
    *dst = n;
    return dst;
}

/* A growable buffer may be the last field of a larger value. Preserve
 * the containing prefix and the length, just as g_trim in lang/emit.c. */
void app_stack_trim(int64_t* dst) {
    uint64_t off = (uintptr_t)(dst + 1) - SYS_DATA_STACK_VA;
    uint64_t slot = off / SYS_DATA_STACK_STRIDE;
    uint64_t end = off % SYS_DATA_STACK_STRIDE;
    cell_assert(slot < cell_stack_count && end >= sizeof *dst && end <= SYS_DATA_STACK_SIZE);
    *dst = 0;
    cell_stack_trim((uint32_t)slot, end);
}
