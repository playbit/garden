/* Re-link the same G first cell with a refused confirmation. Exercise
 * Bedrock's actual refusal after both slot edits have been prepared. */
#include "cell/cell.h"

/* On the first attempt let the confirming read observe the previous
 * build of the same source. Keep the attempt number unchanged. */
int64_t __real_cell_space_read(int64_t, int64_t, uint8_t*, int64_t);

int64_t __wrap_cell_space_read(int64_t space, int64_t block, uint8_t* dst, int64_t size) {
    int64_t n = __real_cell_space_read(space, block, dst, size);
    if (n == SYS_BOOT_SLOTS && block == SYS_BOOT_SLOT_CURRENT && size == SYS_BLOCK_SIZE) {
        struct sys_boot_slot current;
        memcpy(&current, dst, sizeof current);
        if (current.attempts == 1) {
            cell_assert(__real_cell_space_read(space, SYS_BOOT_SLOT_GOOD, dst, size) == n);
            struct sys_boot_slot good;
            memcpy(&good, dst, sizeof good);
            cell_assert(!memcmp(current.root, good.root, 32));
            cell_assert(memcmp(current.binding, good.binding, 32));
            good.attempts = current.attempts;
            memcpy(dst, &good, sizeof good);
            cell_write("stale binding\n", 14);
        }
    }
    return n;
}

int64_t __real_hcall_flags(
    uint32_t, uint32_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t);

int64_t __wrap_hcall_flags(
    uint32_t op,
    uint32_t flags,
    uint64_t a,
    uint64_t b,
    uint64_t c,
    uint64_t d,
    uint64_t e,
    uint64_t f) {
    if (op == SYS_OP_COMMIT) {
        cell_assert(b == 1 && flags == SYS_COMMIT_SYNC);
        int64_t r = __real_hcall_flags(op, flags, a, b, c, d, e, 1);
        cell_assert(r == SYS_E_INVALID);
        cell_write("refused commit\n", 15);
        return r;
    }
    return __real_hcall_flags(op, flags, a, b, c, d, e, f);
}
