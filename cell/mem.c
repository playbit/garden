/* Private memory operations. The shared ones are in cell/runtime/mem.c. */
#include "cell/cell.h"

/* A 64-bit word at any address that may alias any object. */
typedef uint64_t __attribute__((may_alias, aligned(1))) word;

/* An overlapping move with the destination below the source, of 16 bytes
 * or more: pairs stored upward from the first byte. A store at offset i
 * overwrites only source bytes below i + 16 - (s - d), which the loads
 * have passed, and each round loads all it stores before its first store.
 * The last 16 bytes are loaded before anything is stored and stored last,
 * over the last pair, so that the end is touched last as in memcpy. */
static void move_up(uint8_t* d, const uint8_t* s, size_t n) {
    cell_assert(n >= 16 && (uintptr_t)d < (uintptr_t)s);
    const word* st = (const word*)(const void*)(s + (n - 16));
    uint64_t    t0 = st[0], t1 = st[1];
    /* Whole pairs from 0, ending where the tail begins or inside it:
     * n - 16 <= 16 * pairs <= n - 1. */
    size_t pairs = (n - 1) / 16;
    cell_assert(16 * pairs + 16 >= n && 16 * pairs < n);
    word*       q = (word*)(void*)d;
    const word* r = (const word*)(const void*)s;
    /* Bound: pairs / 4 rounds of four pairs, then pairs % 4 single pairs. */
    for (size_t i = 0; i < pairs / 4; i++, q += 8, r += 8) {
        uint64_t w0 = r[0], w1 = r[1], w2 = r[2], w3 = r[3];
        uint64_t w4 = r[4], w5 = r[5], w6 = r[6], w7 = r[7];
        q[0] = w0, q[1] = w1, q[2] = w2, q[3] = w3;
        q[4] = w4, q[5] = w5, q[6] = w6, q[7] = w7;
    }
    for (size_t i = 0; i < pairs % 4; i++, q += 2, r += 2) {
        uint64_t w0 = r[0], w1 = r[1];
        q[0] = w0, q[1] = w1;
    }
    word* dt = (word*)(void*)(d + (n - 16));
    dt[0] = t0, dt[1] = t1;
}

/* An overlapping move with the destination above the source, of 16 bytes
 * or more: pairs stored downward from the end. A store at offset i
 * overwrites only source bytes from i + (d - s) up, which the loads have
 * passed, and each round loads all it stores before its first store. The
 * first 16 bytes are loaded before anything is stored and stored last. */
static void move_down(uint8_t* d, const uint8_t* s, size_t n) {
    cell_assert(n >= 16 && (uintptr_t)d > (uintptr_t)s);
    const word* sh = (const word*)(const void*)s;
    uint64_t    h0 = sh[0], h1 = sh[1];
    size_t      pairs = (n - 1) / 16;
    size_t      at = n; /* the lowest byte stored so far */
    /* Bound: pairs / 4 rounds of four pairs, then pairs % 4 single pairs. */
    for (size_t i = 0; i < pairs / 4; i++) {
        at -= 64;
        word*       q = (word*)(void*)(d + at);
        const word* r = (const word*)(const void*)(s + at);
        uint64_t    w0 = r[0], w1 = r[1], w2 = r[2], w3 = r[3];
        uint64_t    w4 = r[4], w5 = r[5], w6 = r[6], w7 = r[7];
        q[0] = w0, q[1] = w1, q[2] = w2, q[3] = w3;
        q[4] = w4, q[5] = w5, q[6] = w6, q[7] = w7;
    }
    for (size_t i = 0; i < pairs % 4; i++) {
        at -= 16;
        word*       q = (word*)(void*)(d + at);
        const word* r = (const word*)(const void*)(s + at);
        uint64_t    w0 = r[0], w1 = r[1];
        q[0] = w0, q[1] = w1;
    }
    cell_assert(at >= 1 && at <= 16); /* the head pair covers the rest */
    word* dh = (word*)(void*)d;
    dh[0] = h0, dh[1] = h1;
}

/* The compiler calls memmove where it cannot prove a copy's two ranges
 * apart: clang's MemCpyOpt makes a copy through a temporary, T t = *a;
 * *b = t;, one copy from a to b, and a memmove when a and b may overlap,
 * which an address given to an opaque call (any memset under -fno-builtin)
 * or made from an integer (G_STACK) is enough for. Ranges that are one or
 * apart are memcpy's, stored upward. Overlapping ranges are moved in the
 * one order in which no store overwrites a source byte not yet loaded:
 * upward when the destination is below the source, downward when above.
 * That last is the one copy of this file that stores downward, its top
 * first. Its source's last byte is loaded before anything is stored, so a
 * source that runs into unmapped memory faults first, and the first
 * store's last byte is d - s above it, with d - s < n: inside a run's
 * guard slots (lang/croot.c, a slot of 2 MiB or more) for any move no
 * longer than a slot. Below 16 bytes, a loop of bytes in the same order. */
void* memmove(void* dst, const void* src, size_t n) {
    uint8_t*       d = dst;
    const uint8_t* s = src;
    uintptr_t      di = (uintptr_t)d;
    uintptr_t      si = (uintptr_t)s;
    /* Compared by last bytes, as in memcpy, for a range at the top of the
     * address space. */
    if (n == 0 || di == si || di + (n - 1) < si || si + (n - 1) < di) {
        return memcpy(dst, src, n);
    }
    if (n >= 16) {
        if (di < si) {
            move_up(d, s, n);
        } else {
            move_down(d, s, n);
        }
        return dst;
    }
    if (di < si) {
        for (size_t i = 0; i < n; i++) {
            d[i] = s[i];
        }
    } else {
        for (size_t i = n; i > 0; i--) {
            d[i - 1] = s[i - 1];
        }
    }
    return dst;
}

/* Volatile stores are observable even when the object is about to die. */
void cell_erase(void* data, size_t size) {
    volatile unsigned char* dst = data;
    for (size_t i = 0; i < size; i++)
        dst[i] = 0;
}
