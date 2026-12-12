/* tests/stack: the data stacks test (docs/stacks.md, docs/lang_plan.md B1).
 * Two stacks declared; 1 MiB written on stack 0 and a page on stack 1, both
 * read back; stack 0 trimmed to a page, the pool's count showing the pages
 * came back and the kept page its words, then touched above the trim so
 * that it grows again, and read back. Then the numbers of docs/stacks.md 7
 * on stack 1: touches of pages whose RAM the cell never touched, including
 * their first touch of backing RAM; a trim; the same pages again on recycled RAM;
 * growing by 1 MiB, and the same 1 MiB written when mapped. Exit 0. */
#include "cell/cell.h"

const uint32_t cell_stack_count = 2;

#define MIB        (1024u * 1024u)
#define PAGE       SYS_PAGE_SIZE
#define GROW_PAGES 4096 /* 16 MiB: across 8 blocks of RAM */
#define SLOW_NS    10000
#define MID_NS     1000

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

static void put_hex(uint64_t v) {
    static const char digits[] = "0123456789abcdef";
    char              buf[18] = "0x";
    for (uint64_t i = 0; i < 16; i++) {
        buf[2 + i] = digits[(v >> (60 - 4 * i)) & 0xf];
    }
    cell_write(buf, sizeof buf);
}

/* ticks * 1e9 / freq without overflowing 64 bits. */
static uint64_t ns(uint64_t ticks) {
    return (ticks / freq) * 1000000000u + ((ticks % freq) * 1000000000u) / freq;
}

static void fail(const char* what) {
    put_str("stack: FAILED: ");
    put_str(what);
    put_str("\n");
    cell_exit(1);
}

static uint64_t pattern(uint64_t i, uint64_t salt) {
    return (i * 0x9E3779B97F4A7C15ull) ^ salt; /* neither zero nor the index */
}

static void write_words(volatile uint64_t* p, uint64_t first, uint64_t count, uint64_t salt) {
    for (uint64_t i = first; i < first + count; i++) {
        p[i] = pattern(i, salt);
    }
}

static void check_words(
    volatile uint64_t* p, uint64_t first, uint64_t count, uint64_t salt, const char* what) {
    for (uint64_t i = first; i < first + count; i++) {
        if (p[i] != pattern(i, salt)) {
            fail(what);
        }
    }
}

struct timing {
    uint64_t total; /* ticks */
    uint64_t max;   /* the slowest page, ticks */
    uint64_t slow;  /* pages over SLOW_NS */
    uint64_t mid;   /* pages over MID_NS and up to SLOW_NS */
};

/* One byte written per page, pages [first, first + count) of the stack at
 * base, each timed. */
static struct timing touch_pages(volatile uint8_t* base, uint64_t first, uint64_t count) {
    struct timing t = { 0, 0, 0, 0 };
    for (uint64_t p = first; p < first + count; p++) {
        uint64_t t0 = cell_ticks();
        base[p * PAGE] = 1;
        uint64_t d = cell_ticks() - t0;
        t.total += d;
        if (d > t.max) {
            t.max = d;
        }
        if (ns(d) > SLOW_NS) {
            t.slow++;
        } else if (ns(d) > MID_NS) {
            t.mid++;
        }
    }
    return t;
}

static void report_pages(const char* what, uint64_t count, struct timing t) {
    put_str("stack: ");
    put_str(what);
    put_str(": ");
    put_u64(count);
    put_str(" pages touched in ");
    put_u64(t.total);
    put_str(" ticks, ");
    put_u64(ns(t.total) / count);
    put_str(" ns per page; the slowest ");
    put_u64(ns(t.max));
    put_str(" ns, ");
    put_u64(t.slow);
    put_str(" over 10 us, ");
    put_u64(t.mid);
    put_str(" over 1 us\n");
}

static void check_pool(uint64_t before, uint64_t after, uint64_t expected, const char* what) {
    if (after - before != expected) {
        put_str("stack: the pool went from ");
        put_u64(before);
        put_str(" to ");
        put_u64(after);
        put_str("\n");
        fail(what);
    }
}

/* The functional half: write, read back, trim, grow again, read back. */
static void test(volatile uint64_t* s0, volatile uint64_t* s1) {
    uint64_t words = MIB / 8;
    uint64_t free0 = cell_pool_free();
    uint64_t start = cell_ticks();
    for (uint64_t off = 0; off < MIB; off += PAGE) {
        ((volatile uint8_t*)s0)[off] = 1;
    }
    uint64_t elapsed = cell_ticks() - start;
    put_str("stack: growing a fresh stack by 1 MiB: ");
    put_u64(ns(elapsed));
    put_str(" ns\n");
    write_words(s0, 0, words, 1);
    write_words(s1, 0, PAGE / 8, 2);
    check_words(s0, 0, words, 1, "stack 0 read back the wrong words");
    check_words(s1, 0, PAGE / 8, 2, "stack 1 read back the wrong words");
    uint64_t free1 = cell_pool_free();
    /* 256 pages and a directory, a page and a table. */
    check_pool(free1, free0, 256 + 1 + 1 + 1, "the writes took the wrong number of pages");
    put_str("stack: wrote and read back 1 MiB on stack 0 and a page on stack 1; the pool has ");
    put_u64(free1);
    put_str(" pages left\n");

    cell_stack_trim(0, PAGE);
    uint64_t free2 = cell_pool_free();
    check_pool(free1, free2, 255, "the trim gave back the wrong number of pages");
    check_words(s0, 0, PAGE / 8, 1, "the kept page lost its words");
    put_str("stack: trimmed stack 0 to a page: 255 pages back in the pool, the kept page intact\n");

    write_words(s0, PAGE / 8, words - PAGE / 8, 3);
    check_words(s0, 0, PAGE / 8, 1, "the kept page lost its words after the regrowth");
    check_words(
        s0, PAGE / 8, words - PAGE / 8, 3, "stack 0 read back the wrong words after the regrowth");
    check_pool(cell_pool_free(), free2, 255, "the regrowth took the wrong number of pages");
    put_str("stack: grew stack 0 to 1 MiB again above the trim and read it back\n");
}

/* The measurements of docs/stacks.md 7, on stack 1 above its first page. */
static void measure(volatile uint8_t* s1) {
    uint64_t t0 = cell_ticks();
    uint64_t t1 = cell_ticks();
    s1[0] = 2;
    uint64_t t2 = cell_ticks();
    put_str("stack: the timer: ");
    put_u64(t1 - t0);
    put_str(" ticks between two reads; a mapped page touched in ");
    put_u64(t2 - t1);
    put_str(" ticks\n");

    uint64_t      free0 = cell_pool_free();
    struct timing fresh = touch_pages(s1, 1, GROW_PAGES);
    check_pool(
        cell_pool_free(),
        free0,
        GROW_PAGES + GROW_PAGES / 512,
        "the growth took the wrong number of pages");
    report_pages("fresh RAM, the host's faults too", GROW_PAGES, fresh);

    t0 = cell_ticks();
    cell_stack_trim(1, PAGE);
    t1 = cell_ticks();
    check_pool(
        free0 - GROW_PAGES - GROW_PAGES / 512,
        cell_pool_free(),
        GROW_PAGES + GROW_PAGES / 512,
        "the trim gave back the wrong number of pages");
    put_str("stack: the trim of ");
    put_u64(GROW_PAGES);
    put_str(" pages and ");
    put_u64(GROW_PAGES / 512);
    put_str(" directories: ");
    put_u64(t1 - t0);
    put_str(" ticks, ");
    put_u64(ns(t1 - t0));
    put_str(" ns\n");

    struct timing again = touch_pages(s1, 1, GROW_PAGES);
    report_pages("the same pages again on recycled RAM", GROW_PAGES, again);
    cell_stack_trim(1, PAGE);

    uint64_t pages = MIB / PAGE;
    t0 = cell_ticks();
    for (uint64_t p = 1; p <= pages; p++) {
        s1[p * PAGE] = 1;
    }
    t1 = cell_ticks();
    for (uint64_t p = 1; p <= pages; p++) {
        s1[p * PAGE] = 1;
    }
    t2 = cell_ticks();
    put_str("stack: growing by 1 MiB: ");
    put_u64(pages);
    put_str(" pages touched in ");
    put_u64(t1 - t0);
    put_str(" ticks, ");
    put_u64(ns(t1 - t0));
    put_str(" ns; the same pages touched when mapped in ");
    put_u64(t2 - t1);
    put_str(" ticks, ");
    put_u64(ns(t2 - t1));
    put_str(" ns\n");
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    freq = cell_ticks_per_second();
    if (freq == 0) {
        fail("CNTFRQ_EL0 is zero");
    }
    volatile uint64_t* s0 = cell_stack_base(0);
    volatile uint64_t* s1 = cell_stack_base(1);
    put_str("stack: ");
    put_u64(cell_stack_count);
    put_str(" stacks declared, stack 0 at ");
    put_hex((uint64_t)(uintptr_t)s0);
    put_str(", stack 1 at ");
    put_hex((uint64_t)(uintptr_t)s1);
    put_str("; the pool has ");
    put_u64(cell_pool_free());
    put_str(" pages\n");
    test(s0, s1);
    measure((volatile uint8_t*)s1);
    /* Leave a hole above the retained MiB. Only the far page and its
     * directory return to the pool; Bedrock must release just one alias. */
    uint64_t free0 = cell_pool_free();
    s0[8 * MIB / sizeof *s0] = 1;
    cell_stack_trim(0, MIB);
    if (cell_pool_free() != free0 || s0[0] != pattern(0, 1)) {
        fail("sparse trim lost a kept page or did not release the far page");
    }
    put_str("stack: ok\n");
    cell_exit(0);
}
