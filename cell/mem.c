/* cell/mem.c: the three memory builtins the compiler may call in
 * freestanding code, memset, memcpy and memmove, and memcmp, which the
 * key-value store (lib/kv.c) compares keys with.
 *
 * memset and memcpy move 16 bytes at a time, a pair of 64-bit words that
 * the compiler writes as one stp (and memcpy reads as one ldp). A call of
 * 16 bytes or more stores its first and its last 16 bytes as one pair each,
 * at whatever alignment they have, and the pairs between them at addresses
 * on 16 bytes, so that none of those straddles a cache line. The three
 * overlap, and every byte stored is one of the call's. Below 16 bytes a
 * call is a loop of bytes. Decision: the stores go up, the last pair after
 * the body, so that the first store past a mapping is at its end: a run
 * that grows (cell/space.c) ends with guard slots, and a copy that
 * runs past it must touch the guard before anything after it. A word is
 * loaded and stored at any alignment in the cell's normal memory. The file is
 * compiled with -mgeneral-regs-only, since the exception path calls it,
 * and -fno-builtin, which keeps the compiler from turning a loop here into
 * a call to itself. The numbers are docs/measurements/memset-memcpy.md. */
#include "cell/cell.h"

/* A 64-bit word at any address that may alias any object. */
typedef uint64_t __attribute__((may_alias, aligned(1))) word;

/* The first address on 16 bytes after p, as an offset from p: 1 to 16. A
 * call's body of pairs starts there, the head pair having stored up to it. */
static size_t body_start(const uint8_t* p) {
    return 16 - ((uintptr_t)p & 15);
}

void* memset(void* dst, int c, size_t n) {
    uint8_t* d = dst;
    uint8_t  b = (uint8_t)c;
    if (n < 16) {
        for (size_t i = 0; i < n; i++) {
            d[i] = b;
        }
        return dst;
    }
    uint64_t w = (uint64_t)b * 0x0101010101010101u;
    word*    head = (word*)(void*)d;
    word*    tail = (word*)(void*)(d + (n - 16));
    head[0] = w, head[1] = w;
    size_t at = body_start(d);
    if (at >= n - 16) {
        tail[0] = w, tail[1] = w;
        return dst; /* the head and the tail met */
    }
    /* Whole pairs from at, the last reaching into the tail and never past
     * it: at + 16 * pairs <= n - 1. */
    size_t pairs = (n - 16 - at + 15) / 16;
    cell_assert(((uintptr_t)(d + at) & 15) == 0 && at + 16 * pairs < n);
    word* q = (word*)(void*)(d + at);
    /* Bound: pairs / 4 rounds of four pairs, then pairs % 4 single pairs. */
    for (size_t i = 0; i < pairs / 4; i++, q += 8) {
        q[0] = w, q[1] = w, q[2] = w, q[3] = w;
        q[4] = w, q[5] = w, q[6] = w, q[7] = w;
    }
    for (size_t i = 0; i < pairs % 4; i++, q += 2) {
        q[0] = w, q[1] = w;
    }
    tail[0] = w, tail[1] = w;
    return dst;
}

void* memcpy(void* restrict dst, const void* restrict src, size_t n) {
    uint8_t*       d = dst;
    const uint8_t* s = src;
    uintptr_t      di = (uintptr_t)d;
    uintptr_t      si = (uintptr_t)s;
    /* The restrict contract: the two ranges do not overlap. One object both
     * ways is let through, since a compiler's struct copy may call memcpy
     * so. Compared by last bytes, so that a range may end at the top of the
     * address space. */
    cell_assert(n == 0 || di == si || di + (n - 1) < si || si + (n - 1) < di);
    if (n < 16) {
        for (size_t i = 0; i < n; i++) {
            d[i] = s[i];
        }
        return dst;
    }
    const word* sh = (const word*)(const void*)s;
    const word* st = (const word*)(const void*)(s + (n - 16));
    uint64_t    h0 = sh[0], h1 = sh[1], t0 = st[0], t1 = st[1];
    word*       dh = (word*)(void*)d;
    word*       dt = (word*)(void*)(d + (n - 16));
    dh[0] = h0, dh[1] = h1;
    size_t at = body_start(d);
    if (at >= n - 16) {
        dt[0] = t0, dt[1] = t1;
        return dst; /* the head and the tail met */
    }
    /* Whole pairs from at, the last reaching into the tail and never past
     * it: at + 16 * pairs <= n - 1. */
    size_t pairs = (n - 16 - at + 15) / 16;
    cell_assert(((uintptr_t)(d + at) & 15) == 0 && at + 16 * pairs < n);
    word*       q = (word*)(void*)(d + at);
    const word* r = (const word*)(const void*)(s + at);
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
    dt[0] = t0, dt[1] = t1;
    return dst;
}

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

/* Volatile stores are observable even when the object is about to die. */
void cell_erase(void* data, size_t size) {
    volatile unsigned char* dst = data;
    for (size_t i = 0; i < size; i++)
        dst[i] = 0;
}
