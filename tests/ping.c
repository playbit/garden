/* tests/ping: docs/m1.md section 3 and docs/mailbox.md 11, with tests/pong on
 * the boot Channel. ping creates a 64 KiB Memory object, maps it, fills it
 * with a pattern, sends a READ clone of its capability (keeping WRITE) and
 * a 16-byte message to pong, and WAITs for pong's one-byte reply, the send
 * and the WAIT in one doorbell. Then the measurement, three times:
 * ROUND_TRIPS times send one byte and WAIT for the reply, first standing
 * on the Channel as every cell starts, two doorbells a round; then
 * batched, the send and the WAIT in one doorbell (cell_msg_send_wait,
 * docs/mailbox.md 3); then counted, a MSG_RECV of one credit pushed before
 * each round's send and flushed by the same doorbell (docs/mailbox.md 4).
 * The byte says which, so that pong answers the same way. The three
 * numbers are printed. A zero-length message tells pong to exit. */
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

/* Must match tests/pong. */
static uint64_t pattern(uint64_t i) {
    return (i * 0x9E3779B97F4A7C15ull) ^ 0x70696E6770696E67ull;
}

/* ticks * 1e9 / freq without overflowing 64 bits. */
static uint64_t ticks_to_ns(uint64_t ticks, uint64_t freq) {
    return (ticks / freq) * 1000000000u + ((ticks % freq) * 1000000000u) / freq;
}

/* ROUND_TRIPS round trips of the byte b: 's' standing, 'b' with the send
 * and the WAIT in one doorbell, 'c' counted, pulling one message per
 * round; the ns per round trip. */
static uint64_t round_trips(int64_t ep, char b) {
    uint64_t freq = cell_ticks_per_second();
    uint64_t t0 = cell_ticks();
    for (uint64_t i = 0; i < ROUND_TRIPS; i++) {
        if (b == 'c') {
            cell_msg_recv(ep, 1); /* flushed by the send's doorbell */
        }
        int64_t sent = b == 'b' ? cell_msg_send_wait(ep, &b, 1, NULL, 0, 0)
                                : cell_msg_send(ep, &b, 1, NULL, 0, 0);
        if (sent != 0) {
            fail("send in the loop");
        }
        const struct sys_event* e = cell_event_wait(); /* no WAIT of its own after a batched send */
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
    uint64_t n = 0;
    while (how[n] != 0) {
        n++;
    }
    cell_write(how, n);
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
    int64_t ro = cell_cap_clone(mem, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    if (ro <= 0) {
        fail("CAP_CLONE");
    }
    static const char greeting[] = "ping to pong 16B"; /* 16 bytes sent, no terminator */
    if (cell_msg_send_wait(ep, greeting, sizeof greeting - 1, &ro, 1, 0) != 0) {
        fail("sending the capability");
    }
    const struct sys_event* e = cell_event_wait();
    if (e->size != 1 || e->payload[0] != 'p') {
        fail("pong's first reply");
    }
    cell_event_done();
    SAY("ping: pong has the pattern\n");

    /* A refused send pushed ahead of a send and its WAIT, all in one
     * doorbell: the WAIT goes by the latest send, which pong takes, and
     * waits for the answer (docs/mailbox.md 3). Handle 0 names nothing. */
    hcall_push(SYS_OP_MSG_SEND, 0, 0, 0, 0, 0, 0);
    if (cell_msg_send_wait(ep, "s", 1, NULL, 0, 0) != 0) {
        fail("a send and its WAIT behind a refused send");
    }
    e = cell_event_wait();
    if (e->size != 1 || e->payload[0] != 'p') {
        fail("pong's answer behind a refused send");
    }
    cell_event_done();

    report("standing", round_trips(ep, 's'));
    report("batched", round_trips(ep, 'b'));
    report("counted", round_trips(ep, 'c'));

    if (cell_msg_send(ep, NULL, 0, NULL, 0, 0) != 0) {
        fail("telling pong to exit");
    }
    SAY("ping: ok\n");
    cell_exit(0);
}
