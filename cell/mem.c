/* cell/mem.c: the two builtins the compiler may call in freestanding code,
 * and memcmp, which the key-value store (lib/kv.c) compares keys with. */
#include <stddef.h>
#include <stdint.h>

void* memset(void* dst, int c, size_t n);
void* memcpy(void* restrict dst, const void* restrict src, size_t n);
int   memcmp(const void* a, const void* b, size_t n);

void* memset(void* dst, int c, size_t n) {
    uint8_t* d = dst;
    for (size_t i = 0; i < n; i++) {
        d[i] = (uint8_t)c;
    }
    return dst;
}

void* memcpy(void* restrict dst, const void* restrict src, size_t n) {
    uint8_t*       d = dst;
    const uint8_t* s = src;
    for (size_t i = 0; i < n; i++) {
        d[i] = s[i];
    }
    return dst;
}

int memcmp(const void* a, const void* b, size_t n) {
    const uint8_t* x = a;
    const uint8_t* y = b;
    for (size_t i = 0; i < n; i++) {
        if (x[i] != y[i]) {
            return x[i] < y[i] ? -1 : 1;
        }
    }
    return 0;
}
