/* G2 transport trial. python3 tests/buildport.py boots this cell with the
 * raw peer port as its boot Channel and checks the bytes on the Mac. */
#include "cell/cell.h"

#define BYTES  (200 * 1024)
#define SAY(s) cell_write(s, sizeof(s) - 1)
static uint8_t outgoing[BYTES], expected[BYTES];
static int64_t port;

static void send(const void* bytes, uint32_t size) {
    if (cell_msg_send(port, bytes, size, NULL, 0, 0) != 0) {
        SAY("buildport: send failed\n");
        cell_exit(1);
    }
}

/* A console read may finish anywhere in the payload. The Mac waits for
 * the reply to each phase before writing the next one. */
static void receive(const uint8_t* expected_bytes, uint32_t size) {
    for (uint32_t at = 0; at < size;) {
        cell_msg_recv(port, 1);
        const struct sys_event* e = cell_event_wait();
        if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)port || e->ncaps || !e->size
            || e->size > size - at || memcmp(e->payload, expected_bytes + at, e->size) != 0)
        {
            SAY("buildport: unexpected bytes or event\n");
            cell_exit(1);
        }
        at += e->size;
        cell_event_done();
    }
}

void cell_main(const struct sys_boot_info* boot) {
    port = (int64_t)boot->boot_cap;
    for (uint32_t i = 0; i < BYTES; i++) {
        outgoing[i] = (uint8_t)((i * 37) ^ (i >> 8) ^ (i >> 16));
        expected[i] = outgoing[i] ^ 0xa5;
    }
    send("R", 1);
    receive((const uint8_t*)"?", 1);
    for (uint32_t at = 0; at < BYTES;) {
        uint32_t n = BYTES - at < SYS_MSG_MAX ? BYTES - at : SYS_MSG_MAX;
        send(outgoing + at, n);
        at += n;
    }
    receive(expected, BYTES);
    send("K", 1);
    receive((const uint8_t*)"!", 1);
    SAY("buildport: verified\n");
}
