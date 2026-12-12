/* tests/pong: docs/m1.md section 3 and docs/mailbox.md 11, with tests/ping on
 * the boot Channel. pong WAITs; the first message carries a READ-only
 * capability to ping's Memory object, a clone that moved, and a 16-byte
 * greeting. pong maps the object, verifies the pattern, replies with one
 * byte. Then it replies one byte to every message until a zero-length
 * one, and exits 0: to a 'b' with the reply and the WAIT for the next
 * message in one doorbell (cell_msg_send_wait, docs/mailbox.md 3), so that
 * a round is one exit a side where it is two; standing on the Channel
 * until a message's byte is 'c', from which it pulls instead, a MSG_RECV
 * of one credit pushed before each WAIT and flushed by its doorbell
 * (docs/mailbox.md 4), so that the pull costs no exit. Bedrock's summary shows
 * both. While ping fills its object,
 * pong is inside WAIT and is not run: its exit count shows that too.
 * ping's last message, the zero-length one, is read after ping has
 * exited: what is queued is delivered after the last sender is gone. */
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

/* Must match tests/ping. */
static uint64_t pattern(uint64_t i) {
    return (i * 0x9E3779B97F4A7C15ull) ^ 0x70696E6770696E67ull;
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t ep = (int64_t)boot->boot_cap;
    if (ep == 0) {
        fail("no boot Channel: run ping and pong together");
    }
    const struct sys_event* e = cell_event_wait();
    if (e->size != 16 || e->ncaps != 1) {
        fail("the first message");
    }
    static const char greeting[] = "ping to pong 16B"; /* 16 bytes sent, no terminator */
    for (uint64_t i = 0; i < sizeof greeting - 1; i++) {
        if (e->payload[i] != (uint8_t)greeting[i]) {
            fail("the greeting");
        }
    }
    int64_t rc = (int64_t)e->caps[0];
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
    if (cell_msg_send(ep, "p", 1, NULL, 0, 0) != 0) {
        fail("the first reply");
    }
    int counted = 0;
    for (;;) {
        if (counted) {
            cell_msg_recv(ep, 1); /* flushed by the WAIT's doorbell */
        }
        e = cell_event_wait(); /* no WAIT of its own after a batched reply */
        if (e->kind != SYS_EVENT_MESSAGE) {
            fail("an event that is not a message");
        }
        uint32_t size = e->size;
        uint8_t  how = size == 0 ? 0 : e->payload[0];
        if (how == 'c') {
            counted = 1;
        }
        cell_event_done();
        if (size == 0) {
            break; /* ping is done */
        }
        int64_t sent = how == 'b' ? cell_msg_send_wait(ep, "p", 1, NULL, 0, 0)
                                  : cell_msg_send(ep, "p", 1, NULL, 0, 0);
        if (sent != 0) {
            fail("reply in the loop");
        }
    }
    SAY("pong: ok\n");
    cell_exit(0);
}
