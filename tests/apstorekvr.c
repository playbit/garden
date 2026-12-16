/* An ordinary KVR fixture, started with RECV on the AP control Channel.
 * The catalog key is SHA256("garden.fixture.apstorekvr.v1") and G's
 * structural boot hash for rchan arr byte. No selection grant reaches AP here. */
#include "cell/cell.h"
#include "cell/kvr.h"
static const struct sys_program target __attribute__((used, section(".garden.program"))) = {
    .magic = SYS_PROGRAM_MAGIC,
    .direction = SYS_RIGHT_RECV,
    .key = { { 0x5b, 0x5d, 0x76, 0x96, 0x54, 0x27, 0x6d, 0xed, 0x0d, 0x0e, 0xd7,
               0x5c, 0x2e, 0x99, 0xe0, 0x09, 0x06, 0x5b, 0x12, 0xee, 0x4f, 0x9a,
               0x45, 0xf7, 0x27, 0xd5, 0x8f, 0x29, 0xec, 0x29, 0x61, 0x28 },
             { 0x01, 0x05, 0xc4, 0xec, 0xb4, 0x5b, 0x97, 0x3d, 0xcd, 0x07, 0x4f,
               0xef, 0x62, 0x0e, 0x7a, 0x4b, 0x5e, 0x9d, 0x6e, 0xd5, 0xd4, 0x7f,
               0xcb, 0x44, 0x2b, 0x31, 0xd8, 0xc3, 0x6e, 0xf2, 0x96, 0x81 } },
};

static uint8_t       leaf[8193], received[sizeof leaf];
static int64_t       data, retired, probe;
static uint64_t      generation, queued_at, retry_at;
static const uint8_t logical[16] = {
    0x9e, 0xb9, 0xcc, 0xb2, 0xdd, 0xcf, 0xee, 0xe2, 0x37, 0x53, 0x84, 0x95, 0x6f, 0x89, 0xd5, 0x55
};
static uint8_t remote[16], local[16];

static void show(const char* label, uint32_t n) {
    static const char digits[] = "0123456789abcdef";
    char              line[128];
    cell_assert(n + 68 <= sizeof line);
    memcpy(line, label, n);
    cell_assert(generation < 10);
    line[n++] = (char)('0' + generation);
    if (data) {
        for (unsigned id = 0; id < 2; id++) {
            line[n++] = ' ';
            const uint8_t* p = id ? remote : local;
            for (unsigned i = 0; i < 16; i++) {
                line[n++] = digits[p[i] >> 4];
                line[n++] = digits[p[i] & 15];
            }
        }
    }
    line[n++] = '\n';
    cell_write(line, n);
}

static void send_leaf(void) {
    int64_t  m = cell_mem_create(3 * SYS_PAGE_SIZE);
    uint32_t size = sizeof leaf;
    memcpy(leaf, &size, 4);
    leaf[4] = 5; /* KVTS LEAVES with one synthetic entry */
    leaf[10] = leaf[12] = 1;
    uint32_t entry = size - 19;
    memcpy(leaf + 14, &entry, 4);
    leaf[18] = 1;
    leaf[size - 1] = 42;
    /* The hash is the independent fixture vector for key 01, zero clock
     * and flags, and the value ending in 2a. Check it with the real parser. */
    const uint8_t digest[32] = {
        0x1b, 0xa5, 0x21, 0x4e, 0x83, 0xf2, 0x03, 0xa7, 0x38, 0xb5, 0x2b,
        0x94, 0xe6, 0xe1, 0x28, 0xe7, 0x0f, 0xfd, 0xe0, 0x6d, 0x9b, 0x2a,
        0xaf, 0xda, 0x74, 0x97, 0x68, 0x2d, 0xf5, 0x45, 0x4a, 0xc7
    };
    memcpy(leaf + 19, digest, sizeof digest);
    static struct kvt tree;
    struct kvt_entry  parsed;
    uint8_t           hash_key[32];
    uint64_t          id[2], replica;
    memcpy(id, logical, sizeof id);
    cell_space_tree_key(id, hash_key, &replica);
    cell_assert(kvt_leaf_check(&tree, hash_key, leaf + 18, 1, leaf + 19, entry, &parsed));
    cell_assert(m > 0 && cell_mem_copy(m, 0, leaf, size, SYS_RIGHT_WRITE));
    struct sys_attachment mem = { (uint64_t)m, SYS_RIGHT_READ, SYS_CAP_MOVE };
    cell_assert(cell_msg_send_attached(data, &size, 4, &mem, 1, 0) >= 0);
}

static void control(const struct sys_event* e) {
    uint32_t header[2];
    uint64_t serial;
    if (!generation && e->size == 5 && e->ncaps == 1) {
        int64_t port = (int64_t)e->caps[0];
        if (!memcmp(e->payload, "close", 5)) {
            cell_assert(!probe);
            probe = port;
        } else {
            cell_assert(probe && !memcmp(e->payload, "ready", 5));
            uint8_t ready = 42;
            cell_assert(!cell_msg_send(port, &ready, 1, NULL, 0, 0));
            cell_assert(!cell_cap_drop(port) && !cell_cap_drop(probe));
            probe = 0;
        }
        return;
    }
    cell_assert(e->size >= 16);
    memcpy(header, e->payload, 8);
    memcpy(&serial, e->payload + 8, 8);
    cell_assert(!header[1]);
    if (header[0] == 3) {
        cell_assert(e->size == 16 && !e->ncaps && serial == generation && data);
        if (retired)
            cell_assert(!cell_cap_drop(retired));
        if (queued_at)
            cell_assert(cell_ticks() - queued_at < 10 * cell_ticks_per_second());
        retired = data;
        data = 0;
        show("fixture End ", sizeof("fixture End ") - 1);
        return;
    }
    cell_assert(header[0] == 2 && e->size == 56 && e->ncaps == 1 && serial > generation && !data);
    uint64_t account_generation;
    memcpy(&account_generation, e->payload + 16, 8);
    cell_assert(account_generation == 1);
    generation = serial;
    data = (int64_t)e->caps[0];
    cell_msg_recv(data, 1);
    memcpy(local, e->payload + 24, 16);
    memcpy(remote, e->payload + 40, 16);
    cell_assert(cell_cap_clone(data, SYS_RIGHT_RECV) == SYS_E_RIGHTS);
    uint8_t hello[26] = { 26, 0, 0, 0, 100 };
    memcpy(hello + 8, local, 16);
    hello[24] = 2;
    if (retired) {
        cell_assert(cell_msg_send(retired, hello, sizeof hello, NULL, 0, 0) == SYS_E_CLOSED);
        cell_write(
            "fixture old endpoint rejected delayed HELLO\n",
            sizeof("fixture old endpoint rejected delayed HELLO\n") - 1);
    }
    show("fixture Pair ", sizeof("fixture Pair ") - 1);
    cell_assert(cell_msg_send(data, hello, sizeof hello, NULL, 0, 0) >= 0);
    send_leaf();
    if (generation == 1) {
        uint8_t retry = KVR_STORAGE_RETRY;
        retry_at = cell_ticks();
        cell_assert(cell_msg_send(data, &retry, sizeof retry, NULL, 0, 0) >= 0);
    }
}

void cell_main(const struct sys_boot_info* boot) {
    int hello = 0;
    cell_assert(!boot->boot_cap);
    const struct sys_event* first = cell_event_wait();
    cell_assert(
        first->kind == SYS_EVENT_MESSAGE && !first->endpoint && first->size == 8
        && first->ncaps == 1 && first->entry_kinds == SYS_ENTRY_READER);
    uint64_t inbox = first->caps[0];
    cell_msg_recv((int64_t)inbox, 1);
    cell_event_done();
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == inbox) {
            control(e);
            cell_msg_recv((int64_t)inbox, 1);
            hello = 0;
        } else if (e->kind == SYS_EVENT_MESSAGE && data && e->endpoint == (uint64_t)data) {
            if (e->size == 1 && !e->ncaps && e->payload[0] == KVR_STORAGE_RETRY) {
                cell_assert(
                    generation == 1 && retry_at
                    && cell_ticks() - retry_at >= 2 * cell_ticks_per_second());
                retry_at = 0;
                show(
                    "fixture storage retry on pair ", sizeof("fixture storage retry on pair ") - 1);
            } else if (!hello) {
                cell_assert(
                    e->size == 26 && !e->ncaps && e->payload[0] == 26 && e->payload[4] == 100);
                cell_assert(!memcmp(e->payload + 8, remote, 16) && e->payload[24] == 2);
                hello = 1;
            } else {
                uint32_t size;
                cell_assert(e->size == 4 && e->ncaps == 1);
                memcpy(&size, e->payload, 4);
                int64_t m = (int64_t)e->caps[0];
                cell_assert(
                    size == sizeof leaf && cell_mem_copy(m, 0, received, size, SYS_RIGHT_READ));
                cell_assert(!memcmp(received, leaf, size));
                cell_assert(!cell_mem_copy(m, 0, received, 1, SYS_RIGHT_WRITE));
                cell_assert(cell_cap_clone(m, SYS_RIGHT_READ) == SYS_E_RIGHTS && !cell_cap_drop(m));
                show(
                    "fixture endpoint received 8193 bytes on pair ",
                    sizeof("fixture endpoint received 8193 bytes on pair ") - 1);
                if (generation == 2) {
                    /* The relay holds the OPEN receipt. OVER is queued behind
                     * it when the host replaces the local account. */
                    uint8_t open[24] = { 24, 0, 0, 0, 101 };
                    memcpy(open + 8, logical, 16);
                    queued_at = cell_ticks();
                    uint8_t over[8] = { 8, 0, 0, 0, 104 };
                    cell_assert(cell_msg_send(data, open, sizeof open, NULL, 0, 0) >= 0);
                    cell_assert(cell_msg_send(data, over, sizeof over, NULL, 0, 0) >= 0);
                    cell_write(
                        "fixture queued OPEN and OVER\n",
                        sizeof("fixture queued OPEN and OVER\n") - 1);
                }
            }
            cell_msg_recv(data, 1);
        } else if (e->kind == SYS_EVENT_CLOSED && e->endpoint == inbox) {
            return;
        }
        cell_event_done();
    }
}
