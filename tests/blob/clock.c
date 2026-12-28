/* Give ordinary file creation reproducible descriptor timestamps in the blob fixture. */
#include "cell/cell.h"

int64_t real_hcall(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f);

int64_t hcall(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    if (op == SYS_OP_TIME && a == 0)
        return INT64_C(1796081973493784113);
    return real_hcall(op, a, b, c, d, e, f);
}
