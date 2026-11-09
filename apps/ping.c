/* apps/ping: docs/m1.md section 3 and docs/mailbox.md 11, with apps/pong on
 * the boot Channel. ping creates a 64 KiB Memory object, maps it, fills it
 * with a pattern, sends a READ clone of its capability (keeping WRITE) and
 * a 16-byte message to pong, and WAITs for pong's one-byte reply. Then the
 * measurement, twice: ROUND_TRIPS times send one byte and WAIT for the
 * reply, first standing on the Channel as every cell starts, then counted,
 * a MSG_RECV of one credit pushed before each round's send and flushed by
 * the same doorbell (docs/mailbox.md 4); the byte says which, so that pong
 * pulls the same way. Both numbers are printed. A zero-length message tells
 * pong to exit. */
#include "cell/cell.h"

#define SAY(s)      cell_write(s, sizeof s - 1)
#define MEM_SIZE    65536
#define ROUND_TRIPS 1000

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void fail(const char* what) {
    SAY("ping: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* Must match apps/pong. */
static uint64_t pattern(uint64_t i) {
    return (i * 0x9E3779B97F4A7C15ull) ^ 0x70696E6770696E67ull;
}

/* ticks * 1e9 / freq without overflowing 64 bits. */
static uint64_t ticks_to_ns(uint64_t ticks, uint64_t freq) {
    return (ticks / freq) * 1000000000u + ((ticks % freq) * 1000000000u) / freq;
}

/* ROUND_TRIPS round trips of the byte b, pulling one message per round
 * when counted; the ns per round trip. */
static uint64_t round_trips(int64_t ep, char b, int counted) {
    uint64_t freq = cell_ticks_per_second();
    uint64_t t0 = cell_ticks();
    for (uint64_t i = 0; i < ROUND_TRIPS; i++) {
        if (counted) {
            cell_msg_recv(ep, 1); /* flushed by the send's doorbell */
        }
        if (cell_msg_send(ep, &b, 1, NULL, 0, 0) != 0) {
            fail("send in the loop");
        }
        const struct sys_event* e = cell_event_wait();
        if (e->kind != SYS_EVENT_MESSAGE || e->size != 1) {
            fail("reply in the loop");
        }
        cell_event_done();
    }
    return ticks_to_ns(cell_ticks() - t0, freq);
}

static void report(const char* how, uint64_t ns) {
    SAY("ping: ");
    put_u64(ROUND_TRIPS);
    SAY(" round trips ");
    cell_write(how, how[0] == 's' ? 8 : 7);
    SAY(" in ");
    put_u64(ns / 1000000u);
    SAY(" ms: ");
    put_u64(ns / ROUND_TRIPS);
    SAY(" ns per round trip\n");
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t ep = (int64_t)boot->boot_cap;
    if (ep == 0) {
        fail("no boot Channel: run ping and pong together");
    }
    int64_t mem = cell_mem_create(MEM_SIZE);
    if (mem <= 0) {
        fail("MEM_CREATE");
    }
    volatile uint64_t* p = cell_mem_map(mem, NULL);
    if (p == NULL) {
        fail("MEM_MAP");
    }
    for (uint64_t i = 0; i < MEM_SIZE / sizeof(uint64_t); i++) {
        p[i] = pattern(i);
    }
    int64_t ro = cell_cap_clone(mem, SYS_RIGHT_READ);
    if (ro <= 0) {
        fail("CAP_CLONE");
    }
    static const char greeting[] = "ping to pong 16B"; /* 16 bytes sent, no terminator */
    if (cell_msg_send(ep, greeting, sizeof greeting - 1, &ro, 1, 0) != 0) {
        fail("sending the capability");
    }
    const struct sys_event* e = cell_event_wait();
    if (e->size != 1 || e->payload[0] != 'p') {
        fail("pong's first reply");
    }
    cell_event_done();
    SAY("ping: pong has the pattern\n");

    report("standing", round_trips(ep, 'p', 0));
    report("counted", round_trips(ep, 'c', 1));

    if (cell_msg_send(ep, NULL, 0, NULL, 0, 0) != 0) {
        fail("telling pong to exit");
    }
    SAY("ping: ok\n");
    cell_exit(0);
}
