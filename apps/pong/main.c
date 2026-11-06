/* apps/pong: docs/m1.md section 3, with apps/ping on the boot Channel.
 * pong WAITs; the first message carries a READ-only capability to ping's
 * Memory object and a 16-byte greeting. pong maps the object, verifies the
 * pattern, replies with one byte. Then it replies one byte to every message
 * until a zero-length one, and exits 0. While ping fills its object, pong is
 * inside WAIT and is not run: its exit count in sv's summary shows it. */
#include "cell/cell.h"

#define SAY(s)   cell_write(s, sizeof s - 1)
#define MEM_SIZE 65536

static void fail(const char* what) {
    SAY("pong: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* Must match apps/ping. */
static uint64_t pattern(uint64_t i) {
    return (i * 0x9E3779B97F4A7C15ull) ^ 0x70696E6770696E67ull;
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t ep = (int64_t)boot->boot_cap;
    if (ep == 0) {
        fail("no boot Channel: run ping and pong together");
    }
    const struct sys_event* e = cell_event_wait();
    if (e->size != 16 || e->cap == 0) {
        fail("the first message");
    }
    static const char greeting[] = "ping to pong 16B"; /* 16 bytes sent, no terminator */
    for (uint64_t i = 0; i < sizeof greeting - 1; i++) {
        if (e->payload[i] != (uint8_t)greeting[i]) {
            fail("the greeting");
        }
    }
    int64_t rc = (int64_t)e->cap;
    cell_event_done();
    struct sys_mem_info info;
    volatile uint64_t*  p = cell_mem_map(rc, &info);
    if (p == NULL || info.size != MEM_SIZE || info.rights != SYS_RIGHT_READ) {
        fail("mapping the received capability");
    }
    for (uint64_t i = 0; i < MEM_SIZE / sizeof(uint64_t); i++) {
        if (p[i] != pattern(i)) {
            fail("the pattern");
        }
    }
    SAY("pong: the pattern checks out\n");
    if (cell_msg_send(ep, "p", 1, 0, 0) != 0) {
        fail("the first reply");
    }
    for (;;) {
        e = cell_event_wait();
        uint32_t size = e->size;
        cell_event_done();
        if (size == 0) {
            break; /* ping is done */
        }
        if (cell_msg_send(ep, "p", 1, 0, 0) != 0) {
            fail("reply in the loop");
        }
    }
    SAY("pong: ok\n");
    cell_exit(0);
}
