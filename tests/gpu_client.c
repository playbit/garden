/* tests/gpu_client: a client of the GPU's cell (docs/m7.md 4; cell/gpu.h), and
 * the test of the streams: its boot capability is the Channel to apps/gpu.
 *   ./run.sh gpu=0 _build/apps/gpu.g.bin _build/tests/gpu_client.bin \
 *       _build/tests/gpu_client.bin _build/tests/gpu_client.bin
 * It asks the GPU's cell for its queues, gets them with its stream
 * number, opens the stream and asks Dawn's wire server in vzrun for an
 * adapter, with the bytes Dawn's own wire client sends for that, which
 * src/std/wgpu.g's requestadapter sends too (docs/m7.md 5): the answer has to
 * say success. Those 72 bytes are all the WebGPU this cell speaks: the
 * library, src/std/wgpu.g, is for programs in the language (docs/m7.md 5).
 *
 * What it does next goes by its stream number, so that three of them show
 * the three ends a stream has:
 *   - 2, 6: bytes that are no command. vzrun's server refuses them and the
 *     stream is over: GPU_GONE with GPU_GONE_WIRE.
 *   - 4, 8: a frame of a kind that is not one. The GPU's cell ends the
 *     stream itself: GPU_GONE with GPU_GONE_PROTOCOL.
 *   - odd: it goes on, untouched by the others' ends: ROUNDS more adapters
 *     one at a time, timed; then PIPELINED asked for before one answer is
 *     taken, more answers than the queue toward it holds, so that the
 *     GPU's cell holds a frame until this cell has read on; then FLOODED
 *     asked for as fast as they can be written, more requests than its
 *     own queue holds, so that it waits for room and takes its answers
 *     meanwhile. Every answer arrives, in order.
 *
 * An answer is taken wherever this cell waits, for an answer or for room
 * in its own queue, as cell/gpu.h asks of a writer: a client that only
 * wrote while it waited for room would leave its answers in the GPU
 * cell's queue until that, the ring and then its own queue were full,
 * and nothing would move again. */
#include "cell/cell.h"
#include "cell/gpu.h"

#define SAY(s)    cell_write(s, sizeof s - 1)
#define ROUNDS    200u
#define PIPELINED 6000u
#define FLOODED   60000u

/* InstanceRequestAdapter as Dawn's wire client writes it at chromium/7895
 * for the instance {1, 0}: the command's size, its number, the instance,
 * the event manager {1, 0}, the future's id, the adapter's handle {id, 0},
 * and the options, backend Metal. The future and the adapter's id are set
 * per request. */
static const uint8_t request_adapter[72] = {
    0x48, 0, 0, 0, 0, 0, 0, 0, 0x4b, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0,
    1,    0, 0, 0, 0, 0, 0, 0, 1,    0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0,
    0,    0, 0, 0, 0, 0, 0, 0, 0,    0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0, 0,
};
#define REQUEST_FUTURE  24 /* a uint64_t */
#define REQUEST_ADAPTER 32 /* a uint32_t */
/* ReturnInstanceRequestAdapterCallback, the answer: the command's size, its
 * number, the event manager, the future's id, the status, then the
 * adapter's description. */
#define ANSWER_FUTURE  24 /* a uint64_t */
#define ANSWER_STATUS  32 /* a uint32_t: 1 is success */
#define ANSWER_MINIMUM 40

static int64_t        gpu;  /* the Channel to the GPU's cell */
static uint8_t*       ours; /* this cell's queue, and the GPU cell's toward it */
static const uint8_t* theirs;
static uint32_t       our_head, our_tail;     /* ours: written, and read as the GPU's cell said */
static uint32_t       their_head, their_tail; /* theirs: written as it said, and read */
static uint32_t       told_head, told_tail;
static uint64_t       pending; /* the seq of a note not taken yet, or 0 */
static uint32_t       stream;
static uint32_t       asked, answered; /* adapters: the id of the last asked for and answered */
static uint64_t       answer_bytes;
static uint32_t       gone_reason;               /* of the GPU_GONE that ended the stream, or 0 */
static int            opened;                    /* vzrun answered this cell's GPU_OPEN */
static _Alignas(8) uint8_t frame[GPU_FRAME_MAX]; /* the frame being read */
static uint64_t notes, waited_for_room;

static void put_u64(uint64_t v) {
    char     out[20];
    uint64_t i = sizeof out;
    do {
        out[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(out + i, sizeof out - i);
}

static uint64_t length(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    return n;
}

static void say(const char* what) {
    SAY("gpu_client ");
    put_u64(stream);
    SAY(": ");
    cell_write(what, length(what));
}

static _Noreturn void fail(const char* what) {
    say("FAILED: ");
    cell_write(what, length(what));
    SAY("\n");
    cell_exit(1);
}

static uint64_t ns(uint64_t ticks) {
    return ticks * 1000000000ull / cell_ticks_per_second();
}

/* One event: the GPU cell's note, or the end of a pending send of ours. */
static void take_event(void) {
    const struct sys_event* e = cell_event_wait();
    struct gpu_note         n;
    if ((int64_t)e->endpoint != gpu) {
        fail("an event that is not the GPU cell's");
    }
    if (e->kind == SYS_EVENT_TAKEN) {
        pending = 0;
    } else if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof n) {
        fail("the GPU's cell is gone, or sent what is not a note");
    } else {
        memcpy(&n, e->payload, sizeof n);
        int slots = gpu_note_slots(&n);
        if (n.kind == GPU_NOTE_QUEUE && theirs == NULL && e->ncaps == 2 && slots == 2) {
            struct sys_mem_info mine, its;
            if (n.head != GPU_DAWN) {
                fail("the GPU's cell serves a Dawn this cell was not written against");
            }
            ours = cell_mem_map((int64_t)e->caps[0], &mine);
            theirs = cell_mem_map((int64_t)e->caps[1], &its);
            if (ours == NULL || theirs == NULL || mine.size != GPU_QUEUE || its.size != GPU_QUEUE
                || (mine.rights & SYS_RIGHT_WRITE) == 0)
            {
                fail("mapping the queues");
            }
            stream = n.stream;
        } else if (n.kind == GPU_NOTE_MOVED && theirs != NULL && e->ncaps == 0 && slots == 0) {
            their_head = n.head;
            our_tail = n.tail;
        } else if (n.kind == GPU_NOTE_REFUSED) {
            fail("the GPU's cell refused this cell a stream");
        } else {
            fail("a note of the GPU cell's that is not one");
        }
        cell_msg_recv(gpu, 1);
    }
    cell_event_done();
}

/* The note that is due, if one is and none is under way (cell/gpu.h): the
 * head when it moved, the tail with it or once GPU_NOTE_TAIL are untold.
 * With wait, the cell waits for an event in the same doorbell: for a
 * client that has nothing to do until the GPU's cell says something. */
static void tell(int wait) {
    struct gpu_note n = { .kind = GPU_NOTE_MOVED, .head = our_head, .tail = their_tail };
    if (pending != 0 || (our_head == told_head && their_tail - told_tail < GPU_NOTE_TAIL)) {
        return;
    }
    int64_t r = wait ? cell_msg_send_wait(gpu, &n, sizeof n, NULL, 0, 0)
                     : cell_msg_send(gpu, &n, sizeof n, NULL, 0, 0);
    if (r < 0) {
        fail("a note to the GPU's cell");
    }
    told_head = n.head;
    told_tail = n.tail;
    pending = (uint64_t)r;
    notes++;
}

/* An answer of the server's to an adapter request: the next one asked for,
 * and a success. */
static void adapter_answer(const uint8_t* a, uint64_t size) {
    uint64_t future;
    uint32_t status;
    if (size < ANSWER_MINIMUM) {
        fail("an answer too short to be an adapter's");
    }
    memcpy(&future, a + ANSWER_FUTURE, sizeof future);
    memcpy(&status, a + ANSWER_STATUS, sizeof status);
    if (answered == asked || future != answered + 1 || status != 1) {
        fail("an answer that is not the next request's, or not a success");
    }
    answered++;
    answer_bytes += size;
}

/* The frame that is there, if one is: 1 when one was taken. A GPU_WIRE's
 * commands are answers, each judged; a flush of the server's may hold
 * several. A GPU_GONE ends the stream, its reason in gone_reason. */
static int take_frame(void) {
    struct gpu_frame f;
    int              bad;
    uint32_t next = gpu_frame_read(theirs, their_tail, their_head, &f, frame, sizeof frame, &bad);
    if (bad) {
        fail("a frame or an index of the GPU cell's that is not one");
    }
    if (next == their_tail) {
        return 0;
    }
    their_tail = next;
    if (f.kind == GPU_GONE && f.size == sizeof(struct gpu_gone) && gone_reason == 0) {
        struct gpu_gone g;
        memcpy(&g, frame, sizeof g);
        gone_reason = g.reason;
        return 1;
    }
    if (f.kind == GPU_OPEN && f.size == sizeof(struct gpu_surface) && !opened) {
        opened = 1; /* the answer to this cell's GPU_OPEN: it asked for no surface */
        return 1;
    }
    if (f.kind != GPU_WIRE || gone_reason != 0 || !opened) {
        fail("a frame that is not the answer to GPU_OPEN, a GPU_WIRE after it or the one GPU_GONE");
    }
    for (uint32_t at = 0; at < f.size;) { /* Bound: the frame's commands, 16 bytes or more each */
        uint64_t size;
        memcpy(&size, frame + at, sizeof size);
        if (size < 16 || size % 8 != 0 || size > f.size - at) {
            fail("a command of the server's that does not fit its frame");
        }
        adapter_answer(frame + at, size);
        at += (uint32_t)size;
    }
    return 1;
}

/* Nothing to take and nothing to write: the note that is due, and a sleep
 * until the GPU's cell says something. */
static void wait_for_note(void) {
    tell(1);
    take_event();
}

/* A frame to the GPU's cell. While there is no room it takes what is sent
 * to it, as cell/gpu.h asks of a writer. */
static void send_frame(uint16_t kind, const void* bytes, uint32_t size) {
    struct gpu_frame f = { .size = size, .kind = kind, .stream = 0 };
    for (int waited = 0;; waited = 1) { /* Bound: the GPU's cell reads on */
        int      bad;
        uint32_t next = gpu_frame_write(ours, our_head, our_tail, &f, bytes, &bad);
        if (bad) {
            fail("an index of the GPU cell's that is not one");
        }
        if (next != our_head) {
            our_head = next;
            return;
        }
        waited_for_room += !waited;
        if (!take_frame()) {
            wait_for_note();
        }
    }
}

static void ask_adapter(void) {
    uint8_t  q[sizeof request_adapter];
    uint32_t id = ++asked;
    uint64_t future = id;
    memcpy(q, request_adapter, sizeof q);
    memcpy(q + REQUEST_FUTURE, &future, sizeof future);
    memcpy(q + REQUEST_ADAPTER, &id, sizeof id);
    send_frame(GPU_WIRE, q, sizeof q);
}

/* Every adapter asked for, answered; or the stream's end: 1, or 0. */
static int all_answered(void) {
    while (answered != asked && gone_reason == 0) { /* Bound: the answers owed */
        if (!take_frame()) {
            wait_for_note();
        }
    }
    return answered == asked;
}

/* A frame that ends the stream, and the GPU_GONE that says why. */
static void end_with(uint16_t kind, uint32_t reason, const char* what) {
    uint8_t garbage[64];
    memset(garbage, 0xff, sizeof garbage);
    send_frame(kind, garbage, sizeof garbage);
    while (gone_reason == 0) { /* Bound: the GPU_GONE */
        if (!take_frame()) {
            wait_for_note();
        }
    }
    if (gone_reason != reason) {
        fail("the stream did not end as it should");
    }
    say(what);
}

static void connect(void) {
    struct gpu_note n = { .kind = GPU_NOTE_QUEUE };
    cell_msg_recv(gpu, 1);
    int64_t r = cell_msg_send(gpu, &n, sizeof n, NULL, 0, 0);
    if (r == SYS_E_CLOSED) {
        fail("the GPU's cell closed this cell's Channel: it refused the client, or has ended");
    }
    if (r < 0) {
        fail("asking for the queues: run beside apps/gpu, with gpu=<its cell>");
    }
    pending = (uint64_t)r;
    while (theirs == NULL) { /* Bound: the GPU cell's answer */
        take_event();
    }
    struct gpu_open open = { .instance_id = 1, .instance_generation = 0, .surface_id = 0 };
    send_frame(GPU_OPEN, &open, sizeof open);
}

static void say_count(uint32_t n, const char* what) {
    say("");
    put_u64(n);
    cell_write(what, length(what));
}

void cell_main(const struct sys_boot_info* boot) {
    gpu = (int64_t)boot->boot_cap;
    if (gpu == 0) {
        fail("no Channel to the GPU's cell: run beside apps/gpu, with gpu=<its cell>");
    }
    connect();
    ask_adapter();
    if (!all_answered()) {
        fail("the stream ended where an adapter was asked for");
    }
    say("an adapter asked of Dawn in vzrun, and given: an answer of ");
    put_u64(answer_bytes);
    SAY(" bytes\n");
    if (stream % 4 == 2) {
        end_with(
            GPU_WIRE,
            GPU_GONE_WIRE,
            "bytes that are no command: vzrun's server ended the stream\n");
        cell_exit(0);
    }
    if (stream % 4 == 0) {
        end_with(77, GPU_GONE_PROTOCOL, "a frame of no kind: the GPU's cell ended the stream\n");
        cell_exit(0);
    }
    /* The others' streams end meanwhile: 100 ms is long after their first
     * answer, which came with ours. */
    uint64_t t0 = cell_ticks();
    while (ns(cell_ticks() - t0) < 100000000ull) {}
    t0 = cell_ticks();
    for (uint32_t i = 0; i < ROUNDS; i++) {
        ask_adapter();
        if (!all_answered()) {
            fail("the stream ended");
        }
    }
    say_count(ROUNDS, " more adapters, one at a time: ");
    put_u64(ns(cell_ticks() - t0) / ROUNDS);
    SAY(" ns for a request and its answer\n");

    /* Not one answer is taken for half a second after the last request:
     * the queue toward this cell fills, and the GPU's cell holds what does
     * not fit. */
    answer_bytes = 0;
    for (uint32_t i = 0; i < PIPELINED; i++) {
        ask_adapter();
    }
    tell(0);
    t0 = cell_ticks();
    while (ns(cell_ticks() - t0) < 500000000ull) {}
    if (!all_answered()) {
        fail("the stream ended");
    }
    say_count(PIPELINED, " asked for before an answer was taken: every answer in order, ");
    put_u64(answer_bytes);
    SAY(" bytes through a queue of ");
    put_u64(GPU_QUEUE);
    SAY("\n");

    /* More requests than this cell's own queue holds, written as fast as
     * they go: it waits for room, and takes answers while it does. */
    waited_for_room = 0;
    t0 = cell_ticks();
    for (uint32_t i = 0; i < FLOODED; i++) {
        ask_adapter();
    }
    if (!all_answered()) {
        fail("the stream ended");
    }
    say_count(FLOODED, " asked for as fast as they could be written, in ");
    put_u64(ns(cell_ticks() - t0) / 1000000);
    SAY(" ms: every answer in order; ");
    put_u64(waited_for_room);
    SAY(" requests waited for room\n");
    say_count((uint32_t)notes, " notes sent\n");
    say("ok\n");
    cell_exit(0);
}
