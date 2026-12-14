/* Exercise Bedrock queues directly, independent of G's Channel placement. */
#include "cell/cell.h"

enum { CHANNELS = 256, DEPTH = 8, VALUES = 32768 };
static int64_t tx[CHANNELS], rx[CHANNELS];
static uint8_t data[SYS_MSG_MAX];

static void check(int ok) {
    if (!ok) {
        cell_write("io_pool failed\n", 15);
        cell_exit(1);
    }
}

static void number(uint64_t n) {
    char     digits[20];
    uint32_t i = sizeof digits;
    do {
        digits[--i] = (char)('0' + n % 10);
        n /= 10;
    } while (n);
    cell_write(digits + i, sizeof digits - i);
}

static void fill(uint32_t i, uint32_t count, uint32_t size) {
    for (uint32_t j = 0; j < count; j++) {
        data[0] = (uint8_t)i;
        data[size - 1] = (uint8_t)j;
        check(cell_msg_send(tx[i], data, size, NULL, 0, SYS_MSG_NOW) == 0);
    }
}

static void drain(uint32_t i, uint32_t count, uint32_t size, const uint64_t* seq) {
    for (uint32_t first = 0; first < count;) {
        uint32_t n = seq ? DEPTH : count;
        check(hcall(SYS_OP_MSG_RECV, (uint64_t)rx[i], n, 0, 0, 0, 0) == 0);
        for (uint32_t j = 0; j < n; j++) {
            const struct sys_event* e = cell_event_next();
            check(
                e && e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)rx[i]
                && e->size == size && e->payload[0] == i && e->payload[size - 1] == first + j);
            if (seq && first)
                check(e->seq == seq[j]);
            cell_event_done();
            if (seq && !first) {
                e = cell_event_next();
                check(
                    e && e->kind == SYS_EVENT_TAKEN && e->endpoint == (uint64_t)tx[i]
                    && e->size == sizeof(uint64_t)
                    && !memcmp(e->payload, &seq[j], sizeof(uint64_t)));
                cell_event_done();
            }
        }
        first += n;
    }
}

static void batch(uint32_t width, uint32_t count, uint32_t size) {
    for (uint32_t i = 0; i < width; i++)
        fill(i, count, size);
    /* Sample queue occupancy and private pages here in measurement builds. */
    check(hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0) > 0);
    for (uint32_t i = 0; i < width; i++)
        drain(i, count, size, NULL);
}

/* All buffers full, and every pending slot held by the first 16 FIFOs.
 * The first pull from each fills a CQ with eight messages and eight
 * TAKEN events. The promoted messages must still arrive in order. */
static void saturated(uint32_t size) {
    enum {
        ROUNDS = 16,
        FULL = SYS_SENDS_PENDING_MAX / DEPTH,
        TOTAL = CHANNELS * DEPTH + SYS_SENDS_PENDING_MAX
    };
    uint64_t seq[FULL][DEPTH];
    uint64_t start = 0;
    for (uint32_t round = 0; round <= ROUNDS; round++) {
        if (round == 1)
            start = cell_ticks();
        for (uint32_t i = 0; i < CHANNELS; i++) {
            fill(i, DEPTH, size);
            if (i >= FULL)
                continue;
            for (uint32_t j = 0; j < DEPTH; j++) {
                data[size - 1] = (uint8_t)(DEPTH + j);
                int64_t result = cell_msg_send(tx[i], data, size, NULL, 0, 0);
                check(result > 0);
                seq[i][j] = (uint64_t)result;
            }
        }
        check(cell_msg_send(tx[0], data, size, NULL, 0, 0) == SYS_E_FULL);
        check(cell_msg_send(tx[FULL], data, size, NULL, 0, 0) == SYS_E_FULL);
        if (!round)
            check(hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0) > 0);
        for (uint32_t i = 0; i < FULL; i++)
            drain(i, 2 * DEPTH, size, seq[i]);
        for (uint32_t i = FULL; i < CHANNELS; i++)
            drain(i, DEPTH, size, NULL);
    }
    uint64_t elapsed = cell_ticks() - start;
    cell_write("io_pool saturated bytes ", sizeof "io_pool saturated bytes " - 1);
    number(size);
    cell_write(" ns/value ", 10);
    number(elapsed * 1000000000 / cell_ticks_per_second() / (ROUNDS * TOTAL));
    cell_write("\n", 1);
}

static void measure(uint32_t count, uint32_t size) {
    uint64_t start = cell_ticks();
    for (uint32_t i = 0; i < VALUES / count; i++) {
        fill(0, count, size);
        drain(0, count, size, NULL);
    }
    uint64_t elapsed = cell_ticks() - start;
    cell_write("io_pool bytes ", 14);
    number(size);
    cell_write(" batch ", 7);
    number(count);
    cell_write(" ns/value ", 10);
    number(elapsed * 1000000000 / cell_ticks_per_second() / VALUES);
    cell_write("\n", 1);
}

static void open_channels(uint32_t depth) {
    uint64_t start = cell_ticks();
    for (uint32_t i = 0; i < CHANNELS; i++) {
        tx[i] = cell_channel_create(depth, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &rx[i]);
        check(tx[i] > 0 && rx[i] > 0);
        check(hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)rx[i], 0, 0, 0, 0, 0) == 0);
    }
    uint64_t elapsed = cell_ticks() - start;
    cell_write("io_pool create and count ns/pair ", sizeof "io_pool create and count ns/pair " - 1);
    number(elapsed * 1000000000 / cell_ticks_per_second() / CHANNELS);
    cell_write("\n", 1);
}

static void close_channels(void) {
    for (uint32_t i = 0; i < CHANNELS; i++)
        check(cell_cap_drop(tx[i]) == 0 && cell_cap_drop(rx[i]) == 0);
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    open_channels(DEPTH);
    batch(0, 0, 0);
    batch(1, 1, 16);
    batch(2, DEPTH, 16); /* both buffers must fill before either read */
    batch(CHANNELS, 1, 16);
    batch(CHANNELS, DEPTH, 16);
    saturated(16);
    batch(CHANNELS, DEPTH, SYS_MSG_MAX);
    saturated(SYS_MSG_MAX);
    measure(1, 16);
    measure(DEPTH, 16);
    measure(1, SYS_MSG_MAX);
    measure(DEPTH, SYS_MSG_MAX);
    close_channels();
    open_channels(DEPTH); /* repeat with the object table already grown */
    close_channels();
    open_channels(SYS_CHANNEL_DEPTH);
    batch(CHANNELS, SYS_CHANNEL_DEPTH, SYS_MSG_MAX);
    close_channels();
    cell_exit(0);
}
