/* cell/div.c: __udivti3, the 128-bit unsigned division the compiler calls
 * on its own, since aarch64 divides at most 64 bits in one instruction.
 * Clang's loop vectorizer calls it for the trip count of an inner loop
 * whose start and step change with the outer loop, which it computes 128
 * bits wide (lang/test/build_stride.g). compiler-rt, which has it
 * elsewhere, is not linked into a cell (AGENTS.md 5).
 *
 * Operands that fit in 64 bits, as such a count's usually do, take the
 * hardware udiv. Wider ones divide a bit at a time: the divisor shifted up
 * to the dividend's top bit, then at most 128 rounds of compare, subtract
 * and shift. cell/test/div_test.c runs both on the host. A zero divisor is
 * the caller's bug and ends the cell. */
#include "cell/cell.h"

typedef unsigned __int128 u128;

u128 __udivti3(u128 n, u128 d);

/* The zero bits above x's top bit, x not 0. */
static uint32_t clz128(u128 x) {
    uint64_t hi = (uint64_t)(x >> 64);
    if (hi != 0) {
        return (uint32_t)__builtin_clzll(hi);
    }
    return 64 + (uint32_t)__builtin_clzll((uint64_t)x);
}

u128 __udivti3(u128 n, u128 d) {
    cell_assert(d != 0);
    if ((n >> 64) == 0 && (d >> 64) == 0) {
        return (uint64_t)n / (uint64_t)d;
    }
    if (n < d) {
        return 0;
    }
    uint32_t shift = clz128(d) - clz128(n); /* 0 to 127, since n >= d */
    u128     r = n;
    u128     s = d << shift;
    u128     q = 0;
    for (uint32_t i = 0; i <= shift; i++) {
        q <<= 1;
        if (r >= s) {
            r -= s;
            q |= 1;
        }
        s >>= 1;
    }
    cell_assert(r < d);
    return q;
}
