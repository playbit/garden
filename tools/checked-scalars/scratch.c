/* In a separate build, bracket just the synchronous reader. Count pool
 * pages including group tables, and requested Memory bytes while live.
 * There are no coroutine starts or pool runs inside these calls. */
#include "cell/cell.h"

static uint64_t initial, peak, objects;
static int64_t  handle[8];
static uint64_t size[8];

static void sample(void) {
    uint64_t left = cell_pool_free();
    cell_assert(left <= initial);
    uint64_t bytes = (initial - left) * SYS_PAGE_SIZE + objects;
    if (bytes > peak)
        peak = bytes;
}

static void begin_read(void) {
    /* A service reuses pages on the second request. Keep the same
     * pre-check reference even when both clients use one checker. */
    static uint64_t first;
    if (!first)
        first = cell_pool_free();
    initial = first;
    peak = 0;
    sample();
}

static void end_read(void) {
    cell_assert(objects == 0);
    initial = 0;
    char     line[32] = "scratch ";
    uint64_t scale = 1, n = 8;
    while (scale <= peak / 10)
        scale *= 10;
    while (scale) {
        line[n++] = (char)('0' + peak / scale % 10);
        scale /= 10;
    }
    line[n++] = '\n';
    cell_write(line, n);
}

int64_t __real_cell_stack_fault(uint64_t);
int64_t __wrap_cell_stack_fault(uint64_t address) {
    int64_t result = __real_cell_stack_fault(address);
    if (initial)
        sample();
    return result;
}

int64_t __real_hcall(uint32_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t);
int64_t __wrap_hcall(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    int64_t result = __real_hcall(op, a, b, c, d, e, f);
    if (initial && op == SYS_OP_MEM_CREATE && result > 0) {
        unsigned i = 0;
        while (i < 8 && handle[i])
            i++;
        cell_assert(i < 8);
        handle[i] = result;
        size[i] = a;
        objects += a;
        sample();
    }
    if (initial && op == SYS_OP_CAP_DROP && result == 0) {
        for (unsigned i = 0; i < 8; i++) {
            if (handle[i] && (uint64_t)handle[i] == a) {
                objects -= size[i];
                handle[i] = 0;
            }
        }
    }
    return result;
}
