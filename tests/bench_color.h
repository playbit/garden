/* A reproducible spread of opaque linear P3 colors for the scene benchmarks. */
#include <stdint.h>

static inline uint64_t bench_color(uint32_t i) {
    uint32_t x = i * 0x9E3779B1u;
    _Float16 rgba[4] = {
        ((x >> 24) & 255) / 255.0f,
        ((x >> 16) & 255) / 255.0f,
        ((x >> 8) & 255) / 255.0f,
        1,
    };
    uint64_t bits;
    __builtin_memcpy(&bits, rgba, sizeof bits);
    return bits;
}
