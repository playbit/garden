/* tests/hello: the first app and the M0 benchmark. docs/project.md section 4,
 * "tests/hello/main.c": greeting, 1,000,000 synchronous NOPs, 1,000 batches
 * of 1,000 pushed NOPs with one doorbell each, both timed with CNTVCT_EL0
 * and cross-checked against the host's CLOCK, then exit 0. */
#include "cell/cell.h"

#define SYNC_CALLS 1000000
#define BATCHES    1000
#define BATCH_SIZE 1000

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

static int64_t clock_ns(void) {
    return hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
}

/* ticks * 1e9 / freq without overflowing 64 bits. */
static uint64_t ticks_to_ns(uint64_t ticks, uint64_t freq) {
    return (ticks / freq) * 1000000000u + ((ticks % freq) * 1000000000u) / freq;
}

static void report(
    const char* name,
    uint64_t    ops,
    uint64_t    ticks,
    uint64_t    freq,
    int64_t     clock_delta,
    const char* unit) {
    uint64_t ns = ticks_to_ns(ticks, freq);
    put_str(name);
    put_str(": ");
    put_u64(ops);
    put_str(" ops in ");
    put_u64(ns / 1000000u);
    put_str(" ms (CLOCK says ");
    put_u64((uint64_t)clock_delta / 1000000u);
    put_str(" ms): ");
    put_u64(ns / ops);
    put_str(" ns ");
    put_str(unit);
    put_str("\n");
}

static void fail(const char* what) {
    put_str("hello: ");
    put_str(what);
    put_str("\n");
    cell_exit(1);
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    put_str("hello from cell\n");
    uint64_t freq = cell_ticks_per_second();
    if (freq == 0) {
        fail("CNTFRQ_EL0 is zero");
    }

    /* Synchronous: one slot, one doorbell, per call. */
    int64_t  c0 = clock_ns();
    uint64_t t0 = cell_ticks();
    for (uint64_t i = 0; i < SYNC_CALLS; i++) {
        if (hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0) != 0) {
            fail("NOP returned an error");
        }
    }
    uint64_t t1 = cell_ticks();
    int64_t  c1 = clock_ns();
    report("sync", SYNC_CALLS, t1 - t0, freq, c1 - c0, "per round trip");

    /* Batched: BATCH_SIZE pushed slots, then one doorbell. */
    c0 = clock_ns();
    t0 = cell_ticks();
    for (uint64_t b = 0; b < BATCHES; b++) {
        for (uint64_t i = 0; i < BATCH_SIZE; i++) {
            hcall_push(SYS_OP_NOP, 0, 0, 0, 0, 0, 0);
        }
        hcall_flush();
    }
    t1 = cell_ticks();
    c1 = clock_ns();
    report("batched", BATCHES * BATCH_SIZE, t1 - t0, freq, c1 - c0, "per op");

    put_str("counter frequency: ");
    put_u64(freq);
    put_str(" Hz\n");
    cell_exit(0);
}
