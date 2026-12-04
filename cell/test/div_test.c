/* cell/test/div_test.c: the runtime's 128-bit division (cell/div.c) on
 * the host, under ASan and UBSan. A quotient q of n by d is right when
 * q * d <= n < q * d + d, which this checks by multiplication alone: a
 * division here would call the function under test, which the program
 * defines. The operands are the edges of 64 and 128 bits, each by each,
 * and pseudo-random ones of every width up to 128 bits, so that both the
 * 64-bit path and the wide one run. */
#include <stdint.h>
#include <stdio.h>

typedef unsigned __int128 u128;

u128 __udivti3(u128 n, u128 d);

static int failed;

static void check(u128 n, u128 d) {
    u128 q = __udivti3(n, d);
    u128 p;
    if (__builtin_mul_overflow(q, d, &p) || p > n || n - p >= d) {
        printf(
            "div_test: %016llx%016llx / %016llx%016llx gave %016llx%016llx\n",
            (unsigned long long)(n >> 64),
            (unsigned long long)n,
            (unsigned long long)(d >> 64),
            (unsigned long long)d,
            (unsigned long long)(q >> 64),
            (unsigned long long)q);
        failed++;
    }
}

/* xorshift64: the same operands on every run. */
static uint64_t next(uint64_t* s) {
    *s ^= *s << 13;
    *s ^= *s >> 7;
    *s ^= *s << 17;
    return *s;
}

/* A value of `bits` bits at most, 1 to 128. */
static u128 random_bits(uint64_t* s, uint32_t bits) {
    u128 x = (u128)next(s) << 64 | next(s);
    return bits == 128 ? x : x & (((u128)1 << bits) - 1);
}

int main(void) {
    const u128 one = 1;
    const u128 edges[] = {
        0,
        1,
        2,
        3,
        7,
        10,
        (one << 32) - 1,
        one << 32,
        (one << 63) - 1,
        one << 63,
        (one << 63) + 1,
        (one << 64) - 1,
        one << 64,
        (one << 64) + 1,
        (one << 64) + (one << 63),
        (one << 65) - 1,
        (one << 96) + 12345,
        (one << 127) - 1,
        one << 127,
        (one << 127) + 1,
        ~(u128)0 - 1,
        ~(u128)0,
    };
    const uint32_t count = sizeof edges / sizeof edges[0];
    for (uint32_t i = 0; i < count; i++) {
        for (uint32_t j = 0; j < count; j++) {
            if (edges[j] != 0) {
                check(edges[i], edges[j]);
            }
        }
    }
    uint64_t s = 0x9e3779b97f4a7c15ull;
    for (uint32_t i = 0; i < 200000; i++) {
        u128 n = random_bits(&s, 1 + (uint32_t)(next(&s) % 128));
        u128 d = random_bits(&s, 1 + (uint32_t)(next(&s) % 128));
        if (d != 0) {
            check(n, d);
        }
    }
    if (failed != 0) {
        printf("div_test: %d wrong quotients\n", failed);
        return 1;
    }
    return 0;
}
