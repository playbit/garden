/* tests/boundary: a store across the boundary of two space windows lands
 * where the cell made it (docs/m3.md 4). The store leaves the cell when a
 * window it reaches is closed, and Bedrock is told where it faulted, which is
 * the second window's first byte when only that one is closed, not where
 * it starts. A single register's store at the boundary of two blocks with
 * both windows closed, only the first and only the second, the two blocks
 * mapped as neighbours and then apart, with another space's blocks between
 * them in IPA; and the runtime's memcpy across the boundary right after a
 * commit. Every byte around the boundary is read back. Each run leaves
 * three spaces in the store: run it with incognito=1. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define B      ((int64_t)SYS_BLOCK_SIZE)
#define AROUND 32 /* bytes checked on each side of the boundary */

static uint64_t wrong;

static void put_hex8(uint8_t v) {
    static const char d[] = "0123456789abcdef";
    char              buf[3] = { d[v >> 4], d[v & 15], ' ' };
    cell_write(buf, 3);
}

static void say(const char* text) {
    uint64_t n = 0;
    while (text[n] != 0) {
        n++;
    }
    cell_write(text, n);
}

static void fail(const char* what) {
    SAY("boundary: FAILED: ");
    say(what);
    SAY("\n");
    cell_exit(1);
}

static uint8_t pattern(int64_t i) {
    return (uint8_t)(0xA0 + (i & 15));
}

/* The bytes around the boundary at b as filled, and committed: both
 * windows are closed after it. */
static void fill(volatile uint8_t* b, const int64_t* spaces, uint64_t count) {
    for (int64_t i = -AROUND; i < AROUND; i++) {
        b[i] = pattern(i);
    }
    if (cell_commit(spaces, count, SYS_COMMIT_SYNC) <= 0) {
        fail("COMMIT");
    }
}

/* The bytes around the boundary at b are as filled but for the len bytes
 * of v, in memory order, at b + at. */
static void check(const char* what, volatile uint8_t* b, int64_t at, int64_t len, uint64_t v) {
    uint64_t bad = 0;
    for (int64_t i = -AROUND; i < AROUND; i++) {
        uint8_t want = i >= at && i < at + len ? (uint8_t)(v >> (8 * (i - at))) : pattern(i);
        bad += b[i] != want;
    }
    if (bad == 0) {
        return;
    }
    wrong++;
    SAY("boundary: WRONG: ");
    say(what);
    SAY(": ");
    for (int64_t i = -8; i < 12; i++) {
        if (i == 0) {
            SAY("| ");
        }
        put_hex8(b[i]);
    }
    SAY("\n");
}

static void str64(volatile uint8_t* at, uint64_t v) {
    __asm__ volatile("str %0, [%1]" : : "r"(v), "r"(at) : "memory");
}

static void str32(volatile uint8_t* at, uint32_t v) {
    __asm__ volatile("str %w0, [%1]" : : "r"(v), "r"(at) : "memory");
}

#define V64 0x1122334455667788ull
#define V32 0x55667788u

/* The stores at the boundary b of two blocks whose windows a commit of
 * these spaces closes. */
static void stores(volatile uint8_t* b, const int64_t* spaces, uint64_t count) {
    fill(b, spaces, count);
    str64(b - 4, V64);
    check("both windows closed, 8 bytes at 4 below", b, -4, 8, V64);

    fill(b, spaces, count);
    b[64] = 0xEE; /* opens the second window only */
    str64(b - 4, V64);
    check("the first closed, 8 bytes at 4 below", b, -4, 8, V64);

    fill(b, spaces, count);
    b[-64] = 0xEE; /* opens the first window only */
    str64(b - 4, V64);
    check("the second closed, 8 bytes at 4 below", b, -4, 8, V64);

    fill(b, spaces, count);
    b[-64] = 0xEE;
    str64(b - 1, V64);
    check("the second closed, 8 bytes at 1 below", b, -1, 8, V64);

    fill(b, spaces, count);
    b[-64] = 0xEE;
    str32(b - 2, V32);
    check("the second closed, 4 bytes at 2 below", b, -2, 4, V32);
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    uint64_t id[2];

    /* Neighbours: two blocks of one space by one SPACE_MAP. */
    int64_t  near = cell_space_create(cell_store_handle(), 2, 0, id);
    uint8_t* n = near <= 0 ? NULL : cell_space_map(near, 0, 2);
    if (n == NULL) {
        fail("SPACE_CREATE or SPACE_MAP");
    }
    stores(n + B, &near, 1);

    /* The runtime's memcpy across the boundary right after a commit: its
     * first stores open the first window, and the store that straddles
     * the boundary then faults on the second window only. */
    static uint8_t src[64];
    for (uint64_t i = 0; i < sizeof src; i++) {
        src[i] = (uint8_t)(i + 1);
    }
    for (int64_t off = 0; off < 4; off++) {
        fill(n + B, &near, 1);
        memcpy(n + B - 32 - off, src, sizeof src);
        uint64_t                bad = 0;
        const volatile uint8_t* got = n + B - 32 - off;
        for (uint64_t i = 0; i < sizeof src; i++) {
            bad += got[i] != src[i];
        }
        if (bad != 0) {
            wrong++;
            SAY("boundary: WRONG: memcpy of 64 bytes across the boundary\n");
        }
    }

    /* Apart: the two blocks of space one at neighbouring addresses, mapped
     * by two calls with space two's blocks mapped between them, so that
     * the next window in IPA after one's first block is two's. */
    int64_t one = cell_space_create(cell_store_handle(), 2, 0, id);
    int64_t two = cell_space_create(cell_store_handle(), 2, 0, id);
    if (one <= 0 || two <= 0) {
        fail("SPACE_CREATE");
    }
    uint64_t va = cell_space_reserve(one, 2);
    if (va == 0 || cell_space_map_at(one, 0, 1, va, NULL) != 0) {
        fail("reserve or the first map_at");
    }
    volatile uint8_t* q = cell_space_map(two, 0, 2);
    if (q == NULL || cell_space_map_at(one, 1, 1, va + (uint64_t)B, NULL) != 0) {
        fail("the map between or the second map_at");
    }
    /* In IPA two's first block follows one's first and two's second
     * comes before one's second: the bytes a store that took the next
     * window in IPA for the next in the cell's addresses would reach. */
    for (int64_t i = 0; i < AROUND; i++) {
        q[i] = pattern(i);
        q[2 * B - AROUND + i] = pattern(i - AROUND);
    }
    int64_t both[2] = { one, two };
    stores((volatile uint8_t*)va + B, both, 2);
    uint64_t other = 0; /* space two's bytes: none of the stores was its */
    for (int64_t i = 0; i < AROUND; i++) {
        other += q[i] != pattern(i);
        other += q[2 * B - AROUND + i] != pattern(i - AROUND);
    }
    if (other != 0) {
        wrong++;
        SAY("boundary: WRONG: the space mapped between the two blocks was written\n");
    }

    if (wrong != 0) {
        SAY("boundary: FAILED\n");
        cell_exit(1);
    }
    SAY("boundary: ok: 10 stores and 4 copies across a window boundary, every byte as stored\n");
    cell_exit(0);
}
