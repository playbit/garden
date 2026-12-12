/* tests/membench: the runtime's memset, memcpy and memmove (cell/runtime/mem.c and cell/mem.c),
 * checked, and the first two timed. The check: every length 0 to 300 at
 * every alignment 0 to 15 of the destination, and for memcpy of the source
 * too, with guard bytes on both sides that must be left as they were,
 * memset with three values, the last of them wider than a byte; memmove
 * within one buffer, its source every distance from 80 bytes below the
 * destination to 80 above, which covers both directions of overlap, the
 * same range, ranges apart and every alignment of the source. The times: 64 bytes, 4 KiB, 1 MiB and
 * 4.6 MiB, the size of the struct the app language's compiler clears per
 * build, at a destination and source on 16 bytes and at one and three bytes
 * past it; the best and worst of five passes. Exit 0, or 1 at the first
 * wrong byte. The numbers are docs/measurements/memset-memcpy.md. */
#include "cell/cell.h"

#define CHECK_LEN   300
#define CHECK_ALIGN 16
#define GUARD       32
#define CHECK_SIZE  (GUARD + CHECK_ALIGN + CHECK_LEN + GUARD)
#define MOVE_DIST   80 /* past a round of four pairs and its alignment */
#define MOVE_SIZE   (GUARD + MOVE_DIST + CHECK_ALIGN + CHECK_LEN + MOVE_DIST + GUARD)
#define BIG         (4710u * 1024u) /* 4.6 MiB */
#define PASSES      5

static uint8_t check_dst[CHECK_SIZE] __attribute__((aligned(16)));
static uint8_t check_src[CHECK_SIZE] __attribute__((aligned(16)));
static uint8_t check_move[MOVE_SIZE] __attribute__((aligned(16)));
static uint8_t big_dst[BIG + 64] __attribute__((aligned(16)));
static uint8_t big_src[BIG + 64] __attribute__((aligned(16)));

static uint64_t freq;

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void put_tenths(uint64_t v) {
    put_u64(v / 10);
    char c[2] = { '.', (char)('0' + v % 10) };
    cell_write(c, 2);
}

static void put_byte(uint8_t v) {
    static const char digits[] = "0123456789abcdef";
    char              buf[4] = { '0', 'x', digits[v >> 4], digits[v & 15] };
    cell_write(buf, 4);
}

/* Tenths of a nanosecond in a count of ticks, without overflowing 64 bits. */
static uint64_t tenths_ns(uint64_t ticks) {
    return (ticks / freq) * 10000000000u + ((ticks % freq) * 10000000000u) / freq;
}

/* A byte of the buffers before a call: never the same at neighbouring
 * places, and different for each salt, so that a byte left from an earlier
 * call is not what the next one expects. */
static uint8_t pattern(uint64_t i, uint64_t salt) {
    return (uint8_t)((i * 131u) ^ (salt * 29u) ^ 0x5a);
}

static void wrong(
    const char* op,
    uint64_t    dst_at,
    uint64_t    src_at,
    uint64_t    n,
    uint64_t    i,
    uint8_t     got,
    uint8_t     want) {
    put_str("membench: FAILED: ");
    put_str(op);
    put_str(" to +");
    put_u64(dst_at);
    put_str(" from +");
    put_u64(src_at);
    put_str(", length ");
    put_u64(n);
    put_str(": byte ");
    put_u64(i);
    put_str(" of the buffer is ");
    put_byte(got);
    put_str(", not ");
    put_byte(want);
    put_str("\n");
    cell_exit(1);
}

static uint64_t check_memset(void) {
    static const int values[] = { 0, 0xa5, 0x1c3 }; /* the last stores 0xc3 */
    uint64_t         calls = 0;
    for (uint64_t v = 0; v < sizeof values / sizeof values[0]; v++) {
        for (uint64_t a = 0; a < CHECK_ALIGN; a++) {
            for (uint64_t n = 0; n <= CHECK_LEN; n++) {
                uint64_t salt = n + a * 1000 + v * 100000;
                for (uint64_t i = 0; i < CHECK_SIZE; i++) {
                    check_dst[i] = pattern(i, salt);
                }
                uint8_t* p = check_dst + GUARD + a;
                if (memset(p, values[v], n) != p) {
                    put_str("membench: FAILED: memset did not return its destination\n");
                    cell_exit(1);
                }
                calls++;
                for (uint64_t i = 0; i < CHECK_SIZE; i++) {
                    int     in = i >= GUARD + a && i < GUARD + a + n;
                    uint8_t want = in ? (uint8_t)values[v] : pattern(i, salt);
                    if (check_dst[i] != want) {
                        wrong("memset", a, 0, n, i, check_dst[i], want);
                    }
                }
            }
        }
    }
    return calls;
}

static uint64_t check_memcpy(void) {
    uint64_t calls = 0;
    for (uint64_t i = 0; i < CHECK_SIZE; i++) {
        check_src[i] = pattern(i, 7777777);
    }
    for (uint64_t a = 0; a < CHECK_ALIGN; a++) {
        for (uint64_t b = 0; b < CHECK_ALIGN; b++) {
            for (uint64_t n = 0; n <= CHECK_LEN; n++) {
                uint64_t salt = n + a * 1000 + b * 100000;
                for (uint64_t i = 0; i < CHECK_SIZE; i++) {
                    check_dst[i] = pattern(i, salt);
                }
                uint8_t* p = check_dst + GUARD + a;
                if (memcpy(p, check_src + GUARD + b, n) != p) {
                    put_str("membench: FAILED: memcpy did not return its destination\n");
                    cell_exit(1);
                }
                calls++;
                for (uint64_t i = 0; i < CHECK_SIZE; i++) {
                    int     in = i >= GUARD + a && i < GUARD + a + n;
                    uint8_t want = in ? check_src[i - a + b] : pattern(i, salt);
                    if (check_dst[i] != want) {
                        wrong("memcpy", a, b, n, i, check_dst[i], want);
                    }
                }
            }
            for (uint64_t i = 0; i < CHECK_SIZE; i++) {
                if (check_src[i] != pattern(i, 7777777)) {
                    wrong(
                        "memcpy (its source)",
                        a,
                        b,
                        CHECK_LEN,
                        i,
                        check_src[i],
                        pattern(i, 7777777));
                }
            }
        }
    }
    return calls;
}

/* memmove within check_move: the destination at alignment a past the
 * buffer's middle part, the source delta bytes from it. A failure names
 * both as offsets in the buffer. */
static uint64_t check_memmove(void) {
    uint64_t calls = 0;
    for (uint64_t a = 0; a < CHECK_ALIGN; a++) {
        for (int64_t delta = -MOVE_DIST; delta <= MOVE_DIST; delta++) {
            uint64_t dst_at = GUARD + MOVE_DIST + a;
            uint64_t src_at = (uint64_t)((int64_t)dst_at + delta);
            for (uint64_t n = 0; n <= CHECK_LEN; n++) {
                uint64_t salt = n + a * 1000 + (uint64_t)(delta + MOVE_DIST) * 100000;
                for (uint64_t i = 0; i < MOVE_SIZE; i++) {
                    check_move[i] = pattern(i, salt);
                }
                uint8_t* p = check_move + dst_at;
                if (memmove(p, check_move + src_at, n) != p) {
                    put_str("membench: FAILED: memmove did not return its destination\n");
                    cell_exit(1);
                }
                calls++;
                for (uint64_t i = 0; i < MOVE_SIZE; i++) {
                    int     in = i >= dst_at && i < dst_at + n;
                    uint8_t want = in ? pattern(i - dst_at + src_at, salt) : pattern(i, salt);
                    if (check_move[i] != want) {
                        wrong("memmove", dst_at, src_at, n, i, check_move[i], want);
                    }
                }
            }
        }
    }
    return calls;
}

struct size {
    const char* name;
    uint64_t    bytes;
    uint64_t    calls; /* a pass */
};

static const struct size sizes[] = {
    { "64 B", 64, 200000 },
    { "4 KiB", 4096, 20000 },
    { "1 MiB", 1024 * 1024, 100 },
    { "4.6 MiB", BIG, 20 },
};

/* One row: PASSES passes of s->calls calls, the best and the worst. */
static void time_row(int copy, const struct size* s, uint64_t dst_at, uint64_t src_at) {
    uint64_t best = ~(uint64_t)0;
    uint64_t worst = 0;
    for (uint64_t pass = 0; pass < PASSES; pass++) {
        uint64_t t0 = cell_ticks();
        for (uint64_t c = 0; c < s->calls; c++) {
            if (copy) {
                memcpy(big_dst + dst_at, big_src + src_at, s->bytes);
            } else {
                memset(big_dst + dst_at, 0, s->bytes);
            }
        }
        uint64_t t = cell_ticks() - t0;
        best = t < best ? t : best;
        worst = t > worst ? t : worst;
    }
    uint64_t best10 = tenths_ns(best);
    put_str(copy ? "memcpy " : "memset ");
    put_str(s->name);
    put_str(
        copy ? (dst_at == 0 ? " to +0 from +0: " : " to +1 from +3: ")
             : (dst_at == 0 ? " at +0: " : " at +1: "));
    put_tenths(best10 / s->calls);
    put_str(" ns a call, ");
    put_tenths(s->bytes * s->calls * 100 / (best10 == 0 ? 1 : best10));
    put_str(" bytes a ns (best of ");
    put_u64(PASSES);
    put_str(" passes of ");
    put_u64(s->calls);
    put_str("; worst ");
    put_tenths(tenths_ns(worst) / s->calls);
    put_str(" ns)\n");
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    freq = cell_ticks_per_second();
    uint64_t sets = check_memset();
    uint64_t copies = check_memcpy();
    uint64_t moves = check_memmove();
    put_str("check: ");
    put_u64(sets);
    put_str(" memsets, ");
    put_u64(copies);
    put_str(" memcpys and ");
    put_u64(moves);
    put_str(
        " memmoves, lengths 0 to 300 at alignments 0 to 15, every byte and guard as it should "
        "be\n");

    /* The first touch of the big buffers, outside the times. */
    for (uint64_t i = 0; i < sizeof big_src; i++) {
        big_src[i] = pattern(i, 1);
    }
    memset(big_dst, 0x11, sizeof big_dst);
    for (uint64_t s = 0; s < sizeof sizes / sizeof sizes[0]; s++) {
        time_row(0, &sizes[s], 0, 0);
        time_row(0, &sizes[s], 1, 0);
        time_row(1, &sizes[s], 0, 0);
        time_row(1, &sizes[s], 1, 3);
    }
    cell_exit(0);
}
