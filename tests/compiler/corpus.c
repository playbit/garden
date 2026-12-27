/* N3. Run identical, disjoint memory operations through the selected
 * runtime. Derive the expected bytes without any memory primitives. */
#include "cell/cell.h"

extern uintptr_t probe_abi(void* dst, uintptr_t arg, size_t n, uintptr_t fn);

static void number(uint32_t x) {
    char     buf[11];
    unsigned n = sizeof buf;
    do {
        buf[--n] = (char)('0' + x % 10);
        x /= 10;
    } while (x);
    buf[--n] = ' ';
    cell_write(buf + n, sizeof buf - n);
}

static uint32_t count;
static bool     edited;
static uint8_t *x, *y;
static uint32_t seed, size;

static _Noreturn void mismatch(const char* what, uint32_t offset) {
    unsigned n = 0;
    while (what[n])
        n++;
    cell_write(what, n);
    cell_write(" seed n x%16 y%16 index", 23);
    number(seed);
    number(size);
    number((uintptr_t)x % 16);
    number((uintptr_t)y % 16);
    number(offset);
    cell_write("\n", 1);
    cell_exit(1);
}

static void compare(uint32_t i) {
    y[i] ^= 128;
    int want = x[i] < y[i] ? -1 : 1;
    if (memcmp(x, y, size) != want || memcmp(y, x, size) != -want)
        mismatch("memcmp unequal", i);
    y[i] ^= 128;
}

static void check(bool seeded) {
    for (uint32_t i = 0; i < size; i++)
        x[i] = y[i] = (uint8_t)(i + seed);
    if (memcmp(x, y, size))
        mismatch("memcmp equal", 0);
    if (size && !seeded) {
        compare(0);
        compare(size / 2);
        compare(size - 1);
    } else if (size && (seed & 1)) {
        compare((seed >> 8) % size);
    }
    for (uint32_t i = 0; i < size; i++) {
        if (x[i] != (uint8_t)(i + seed) || x[i] != y[i])
            mismatch("memcmp changed input", i);
        y[i] = (uint8_t)~x[i];
    }
    if (memcpy(y, x, size) != y)
        mismatch("memcpy return", 0);
    for (uint32_t i = 0; i < size; i++) {
        uint8_t b = (uint8_t)(i + seed);
        if (x[i] != b)
            mismatch("memcpy changed source", i);
        if (edited && size == 31 && i == 8 && b == 103)
            b = 71;
        if (y[i] != b)
            mismatch("memcpy destination", i);
        /* Match the evaluator's fresh memset input. Copied byte zero
         * already equals the fill byte and would hide a missed store. */
        y[i] = (uint8_t)~x[i];
    }
    if (memset(y, (int)seed, size) != y)
        mismatch("memset return", 0);
    for (uint32_t i = 0; i < size; i++)
        if (y[i] != (uint8_t)seed || x[i] != (uint8_t)(i + seed))
            mismatch("memset bytes", i);
    count++;
}

static void guarded(uint8_t* left, uint8_t* right, bool seeded) {
    for (int i = 1; i <= 16; i++) {
        left[-i] = right[-i] = 0x66;
        left[size + i - 1] = right[size + i - 1] = 0x99;
    }
    x = left;
    y = right;
    check(seeded);
    for (int i = 1; i <= 16; i++)
        if (left[-i] != 0x66 || right[-i] != 0x66 || left[size + i - 1] != 0x99
            || right[size + i - 1] != 0x99)
            mismatch("guard", i);
}

void cell_main(const struct sys_boot_info* boot) {
    edited = boot->flags & SYS_CELL_DISCARD;
    /* Reserve a gap on both sides of each buffer, then revoke the gap
     * handles. An access one byte beyond either edge faults the caller. */
    int64_t  h[5];
    uint8_t* mapped[5];
    for (int i = 0; i < 5; i++) {
        h[i] = cell_mem_create(SYS_MAP_ALIGN);
        cell_assert(h[i] > 0);
        mapped[i] = cell_mem_map(h[i], NULL);
        cell_assert(
            mapped[i] && (!i || (uintptr_t)mapped[i] == (uintptr_t)mapped[i - 1] + SYS_MAP_ALIGN));
    }
    for (int i = 0; i < 5; i += 2)
        cell_assert(cell_cap_drop(h[i]) == 0);
    uint8_t *a = mapped[1], *b = mapped[3];
    cell_assert(probe_abi(a, 0xaabbccdd, 17, (uintptr_t)memset) == (uintptr_t)a);
    cell_assert(probe_abi(b, (uintptr_t)a, 17, (uintptr_t)memcpy) == (uintptr_t)b);
    cell_assert((int)probe_abi(a, (uintptr_t)b, 17, (uintptr_t)memcmp) == 0 && b[16] == 0xdd);
    for (uint32_t k = 0; k < 261; k++) {
        size = k < 258 ? k : 4095 + k - 258;
        seed = 0x8000005f; /* byte 8 is 103 */
        x = a;
        y = b;
        check(false);
        x = a + SYS_MAP_ALIGN - size;
        y = b + SYS_MAP_ALIGN - size;
        check(false);
        for (uint32_t i = 0; i < 16; i++) {
            for (uint32_t j = 0; j < 16; j++) {
                seed = 0xdeadbe00 | (i << 4) | j;
                guarded(a + 16 + i, b + 16 + j, false);
            }
        }
    }
    seed = 0x12345678;
    for (unsigned k = 0; k < 10000; k++) {
        seed ^= seed << 13;
        seed ^= seed >> 17;
        seed ^= seed << 5;
        size = seed % 4098;
        guarded(a + 16 + ((seed >> 16) & 15), b + 16 + ((seed >> 20) & 15), true);
    }
    for (int i = 1; i < 5; i += 2)
        cell_assert(cell_cap_drop(h[i]) == 0);
    cell_write("native corpus passed", 20);
    number(count);
    cell_write("\n", 1);
    cell_exit(0);
}
