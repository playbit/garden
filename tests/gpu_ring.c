/* tests/gpu_ring: the GPU ring's test (docs/m7.md 3; cell/gpu.h), run as the
 * cell gpu= names: ./run.sh gpu=0 _build/tests/gpu_ring.bin. Init sends it
 * the ring, a Memory object, and its end of the GPU port's Channel. It maps
 * the ring, waits for vzrun's hello, and sends a GPU_WIRE with no bytes for
 * a stream it never opened: the answer is GPU_GONE with GPU_GONE_NO_STREAM,
 * which is a frame out and a frame back through the two queues with no
 * wire server in between (tests/gpu_client is the test of those). Then the
 * numbers: that round trip with both sides awake, with vzrun asleep, with
 * both asleep and woken by a knock each way, and with the receive every
 * holder of the ring uses, which spins GPU_SPIN_NS and then sleeps. Then
 * more frames sent than the queue toward the cell holds answers, before one
 * is taken: vzrun waits for room and every answer arrives in order. Last,
 * an index that is not one, put while the queue toward the cell is full:
 * vzrun closes the ring with no room to say so in a frame, and the cell,
 * its answers taken, reads in the ring's header that it is closed where
 * it would have slept.
 * The cell's exit count in Bedrock's summary shows that the ring's traffic
 * leaves the cell only for a knock. */
#include "cell/cell.h"
#include "cell/gpu.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define AWAKE  20000u /* round trips with nobody asleep */
#define ASLEEP 500u   /* round trips with both sides asleep before each */
/* More answers than the queue toward the cell holds, 131,072 of 16 bytes:
 * vzrun has to wait for room until the cell takes them. */
#define FLOOD 140000u
/* As many answers as that queue holds, exactly. */
#define FULL (GPU_QUEUE / 16u)

static struct gpu_ring* ring;
static uint8_t*         to_host;
static const uint8_t*   to_cell;
static int64_t          port; /* the GPU port's Channel */
static uint64_t         knocks_sent, knocks_heard;

static void fail(const char* what) {
    SAY("gpu_ring: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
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

static uint64_t ns(uint64_t ticks) {
    return ticks * 1000000000ull / cell_ticks_per_second();
}

/* A knock of vzrun's: a message of any size on the GPU Channel. */
static void hear(void) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || (int64_t)e->endpoint != port) {
        fail("an event that is not a knock on the GPU port");
    }
    cell_event_done();
    cell_msg_recv(port, 1);
    knocks_heard++;
}

static void send(uint16_t kind, uint16_t stream) {
    struct gpu_frame f = { .size = 0, .kind = kind, .stream = stream };
    for (;;) {
        int r = gpu_put(to_host, &ring->to_host, &f, NULL);
        if (r == GPU_BAD) {
            fail("vzrun's index is not one");
        }
        if (r == 1) {
            break;
        }
        if (gpu_load(&ring->hello.closed) != 0) {
            fail("vzrun closed the ring while a frame waited for room");
        }
    }
    if (gpu_knock(&ring->to_host)) {
        if (cell_msg_send(port, "k", 1, NULL, 0, 0) != 0) {
            fail("the knock");
        }
        knocks_sent++;
    }
}

/* Takes a frame, spinning spin_ns on an empty queue before sleeping; with
 * UINT64_MAX it never sleeps. 1 with the frame; 0 when the queue is empty
 * and vzrun has closed the ring: it answers nothing more. Its last
 * GPU_GONE may still arrive after a 0, when it had room for one, since it
 * stores closed first; a holder does not wait for it. closed is looked at
 * whenever the queue is found empty, which is what keeps a reader from
 * sleeping on a closed ring: a reader that sleeps found the queue empty
 * with closed clear, and a close after that has room for its last frame
 * and knocks. The look with asleep set is a second one that this
 * argument does not need. */
static int receive(struct gpu_frame* f, struct gpu_gone* gone, uint64_t spin_ns) {
    uint64_t start = cell_ticks();
    for (;;) {
        int r = gpu_get(to_cell, &ring->to_cell, f, gone, sizeof *gone);
        if (r == GPU_BAD) {
            fail("a frame or an index of vzrun's that is not one");
        }
        if (r == 1) {
            return 1;
        }
        if (gpu_load(&ring->hello.closed) != 0
            && gpu_load(&ring->to_cell.head) == ring->to_cell.tail)
        {
            return 0;
        }
        if (spin_ns == UINT64_MAX || ns(cell_ticks() - start) < spin_ns) {
            continue;
        }
        if (gpu_sleep(&ring->to_cell)) {
            if (gpu_load(&ring->hello.closed) != 0) {
                gpu_wake(&ring->to_cell);
                continue; /* the check above ends it, or takes a last frame first */
            }
            hear();
            gpu_wake(&ring->to_cell);
        }
        start = cell_ticks();
    }
}

/* A frame for a stream that is not open, and the answer that says so. */
static void round_trip(uint16_t stream, uint64_t spin_ns) {
    struct gpu_frame f;
    struct gpu_gone  gone;
    send(GPU_WIRE, stream);
    if (!receive(&f, &gone, spin_ns)) {
        fail("vzrun closed the ring");
    }
    if (f.kind != GPU_GONE || f.stream != stream || f.size != sizeof gone
        || gone.reason != GPU_GONE_NO_STREAM)
    {
        fail("the answer to a GPU_WIRE for no stream");
    }
}

/* The same with the cell asleep for the answer whatever vzrun's pace: it
 * says so before it asks, knocks and waits in one doorbell, and is woken
 * by vzrun's knock. What a holder of the ring does when it has nothing
 * else to do. */
static void round_trip_asleep(uint16_t stream) {
    struct gpu_frame f = { .size = 0, .kind = GPU_WIRE, .stream = stream };
    struct gpu_gone  gone;
    if (!gpu_sleep(&ring->to_cell)) {
        fail("a frame nobody asked for");
    }
    if (gpu_put(to_host, &ring->to_host, &f, NULL) != 1) {
        fail("no room in an empty queue");
    }
    if (gpu_knock(&ring->to_host)) {
        if (cell_msg_send_wait(port, "k", 1, NULL, 0, 0) != 0) {
            fail("the knock");
        }
        knocks_sent++;
    }
    hear(); /* vzrun's knock: it saw us asleep when it put its answer */
    gpu_wake(&ring->to_cell);
    if (!receive(&f, &gone, UINT64_MAX)) {
        fail("vzrun closed the ring");
    }
    if (f.kind != GPU_GONE || f.stream != stream || gone.reason != GPU_GONE_NO_STREAM) {
        fail("the answer to a GPU_WIRE for no stream");
    }
}

static void say_trips(const char* what, uint64_t whatlen, uint64_t ticks, uint64_t n) {
    SAY("gpu_ring: ");
    cell_write(what, whatlen);
    SAY(": ");
    put_u64(ns(ticks) / n);
    SAY(" ns per round trip, ");
    put_u64(n);
    SAY(" of them\n");
}
#define SAY_TRIPS(what, ticks, n) say_trips(what, sizeof what - 1, ticks, n)

/* Init's two boot messages: the ring and the port's Channel. */
static void take_boot(int64_t boot) {
    int64_t mem = 0;
    cell_msg_recv(boot, 2);
    while (mem == 0 || port == 0) { /* Bound: init sends two */
        const struct sys_event* e = cell_event_wait();
        struct sys_boot_message m;
        if (e->kind != SYS_EVENT_MESSAGE || (int64_t)e->endpoint != boot || e->size != sizeof m
            || e->ncaps != 1)
        {
            fail("a boot message: run with gpu=<this cell>");
        }
        __builtin_memcpy(&m, e->payload, sizeof m);
        if (m.kind == SYS_BOOT_GPU_RING) {
            mem = (int64_t)e->caps[0];
        } else if (m.kind == SYS_BOOT_GPU) {
            port = (int64_t)e->caps[0];
        } else {
            fail("a boot message that is not the GPU's");
        }
        cell_event_done();
    }
    struct sys_mem_info info;
    uint8_t*            base = cell_mem_map(mem, &info);
    if (base == NULL || info.size != GPU_RING_SIZE
        || info.rights != (SYS_RIGHT_READ | SYS_RIGHT_WRITE))
    {
        fail("mapping the ring");
    }
    ring = (struct gpu_ring*)base;
    to_host = base + GPU_PIECE;
    to_cell = base + 2 * GPU_PIECE;
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->boot_cap == 0) {
        fail("no boot Channel: run with gpu=<this cell>");
    }
    take_boot((int64_t)boot->boot_cap);
    cell_msg_recv(port, 1);
    /* vzrun writes the hello when it has mapped the ring, and knocks. */
    while (gpu_load(&ring->hello.magic) != GPU_MAGIC) {
        hear();
    }
    if (ring->hello.version != GPU_VERSION || ring->hello.dawn != GPU_DAWN) {
        fail("a ring of another version");
    }
    SAY("gpu_ring: the ring is mapped and vzrun said hello, version ");
    put_u64(ring->hello.version);
    SAY(", Dawn ");
    put_u64(ring->hello.dawn);
    SAY("\n");

    round_trip(1, GPU_SPIN_NS);
    SAY("gpu_ring: a frame for stream 1, which is not open, and vzrun's answer that it is not\n");

    uint64_t t0 = cell_ticks();
    for (uint32_t i = 0; i < AWAKE; i++) {
        round_trip((uint16_t)(1 + i % 1000), UINT64_MAX);
    }
    SAY_TRIPS("both sides awake", cell_ticks() - t0, AWAKE);

    /* vzrun asleep: the cell waits until vzrun's spin is over, so that its
     * frame finds vzrun asleep, and spins for the answer itself. Then the
     * same with the cell asleep too. */
    uint64_t sent = knocks_sent, heard = knocks_heard, ticks = 0;
    for (uint32_t i = 0; i < ASLEEP; i++) {
        t0 = cell_ticks();
        while (ns(cell_ticks() - t0) < 4 * (uint64_t)GPU_SPIN_NS) {}
        t0 = cell_ticks();
        round_trip((uint16_t)(1 + i % 1000), UINT64_MAX);
        ticks += cell_ticks() - t0;
    }
    SAY_TRIPS("vzrun asleep, the cell spinning", ticks, ASLEEP);
    SAY("gpu_ring: knocks sent ");
    put_u64(knocks_sent - sent);
    SAY(", heard ");
    put_u64(knocks_heard - heard);
    SAY("\n");
    sent = knocks_sent;
    heard = knocks_heard;
    ticks = 0;
    for (uint32_t i = 0; i < ASLEEP; i++) {
        t0 = cell_ticks();
        while (ns(cell_ticks() - t0) < 4 * (uint64_t)GPU_SPIN_NS) {}
        t0 = cell_ticks();
        round_trip_asleep((uint16_t)(1 + i % 1000));
        ticks += cell_ticks() - t0;
    }
    SAY_TRIPS("both sides asleep, a knock each way", ticks, ASLEEP);
    SAY("gpu_ring: knocks sent ");
    put_u64(knocks_sent - sent);
    SAY(", heard ");
    put_u64(knocks_heard - heard);
    SAY("\n");

    t0 = cell_ticks();
    for (uint32_t i = 0; i < AWAKE; i++) {
        round_trip((uint16_t)(1 + i % 1000), GPU_SPIN_NS);
    }
    SAY_TRIPS("back to back, spinning before a sleep", cell_ticks() - t0, AWAKE);

    /* Flow control: every frame sent before one answer is taken. vzrun
     * fills the queue toward the cell and waits; then the cell takes them
     * all, in the order asked. */
    for (uint32_t i = 0; i < FLOOD; i++) {
        send(GPU_WIRE, (uint16_t)(1 + i % 60000));
    }
    /* Not one answer is taken until the queue toward the cell is full, and
     * then for a while longer: vzrun, with answers still to put, is waiting
     * for room. */
    uint64_t f0 = cell_ticks();
    while (gpu_load(&ring->to_cell.head) - ring->to_cell.tail != GPU_QUEUE) {
        if (ns(cell_ticks() - f0) > 5000000000ull) {
            fail("the queue toward the cell did not fill");
        }
    }
    f0 = cell_ticks();
    while (
        ns(cell_ticks() - f0) < 30000000ull) { /* 30 ms: vzrun's pauses up to its longest, twice */
    }
    for (uint32_t i = 0; i < FLOOD; i++) {
        struct gpu_frame a;
        struct gpu_gone  g;
        if (!receive(&a, &g, GPU_SPIN_NS) || a.kind != GPU_GONE
            || a.stream != (uint16_t)(1 + i % 60000) || g.reason != GPU_GONE_NO_STREAM)
        {
            fail("an answer out of order after vzrun waited for room");
        }
    }
    SAY("gpu_ring: ");
    put_u64(FLOOD);
    SAY(" frames sent, the queue toward the cell full for 30 ms, every answer in order\n");

    /* An index that is not one, with the queue toward the cell full: as
     * many frames as that queue holds answers, none taken, until vzrun
     * has put them all and waits for a frame. Then an index that is not a
     * multiple of 8. vzrun closes the ring and has no room to say so in a
     * frame: closed in the header is all there is. The cell takes its
     * answers, and where it would sleep on the empty queue it reads that
     * the ring is closed. */
    for (uint32_t i = 0; i < FULL; i++) {
        send(GPU_WIRE, (uint16_t)(1 + i % 60000));
    }
    f0 = cell_ticks();
    while (gpu_load(&ring->to_cell.head) - ring->to_cell.tail != GPU_QUEUE
           || gpu_load(&ring->to_host.tail) != ring->to_host.head)
    {
        if (ns(cell_ticks() - f0) > 5000000000ull) {
            fail("vzrun did not answer every frame");
        }
    }
    __atomic_store_n(&ring->to_host.head, ring->to_host.head + 4, __ATOMIC_SEQ_CST);
    if (gpu_knock(&ring->to_host) && cell_msg_send(port, "k", 1, NULL, 0, 0) != 0) {
        fail("the knock");
    }
    f0 = cell_ticks();
    while (gpu_load(&ring->hello.closed) == 0) {
        if (ns(cell_ticks() - f0) > 5000000000ull) {
            fail("vzrun did not close the ring");
        }
    }
    if (gpu_load(&ring->to_cell.head) - ring->to_cell.tail != GPU_QUEUE) {
        fail("a frame put into a full queue");
    }
    struct gpu_frame f;
    struct gpu_gone  gone;
    for (uint32_t i = 0; i < FULL; i++) {
        if (!receive(&f, &gone, GPU_SPIN_NS) || f.kind != GPU_GONE
            || f.stream != (uint16_t)(1 + i % 60000) || gone.reason != GPU_GONE_NO_STREAM)
        {
            fail("an answer put before the ring closed");
        }
    }
    if (receive(&f, &gone, GPU_SPIN_NS)) {
        fail("a frame after the ring closed with no room for one");
    }
    if (gpu_load(&ring->hello.closed) != GPU_GONE_PROTOCOL) {
        fail("the reason the ring closed");
    }
    SAY("gpu_ring: an index that is not one, the queue toward the cell full: vzrun closed the\n"
        "gpu_ring: ring, every answer before it was taken, and the cell did not wait for more\n");
    SAY("gpu_ring: ok\n");
    cell_exit(0);
}
