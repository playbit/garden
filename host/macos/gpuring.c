// host/macos/gpuring.c: the Mac's side of the GPU ring (docs/m7.md 3;
// cell/gpu.h). In C, not Swift, so that the ring's indices are read and
// written with the same atomic operations as in the cell.
//
// What is here is the transport: the hello, the two queues, the knocks,
// the refusal of a frame or an index that is not one, and the frames'
// kinds: GPU_OPEN, GPU_WIRE and GPU_CLOSE go to the streams' wire servers
// in dawn.cc, and what those write comes back through emit as GPU_WIRE.
// The cell is the untrusted side. Its bytes are judged by cell/gpu.h's
// gpu_get, and nothing here follows a length or an index of the cell's
// without it; what a GPU_WIRE frame holds is Dawn's to judge.
//
// One thread serves the ring, and everything Dawn does for the streams
// happens on it (dawn.cc); Metal's completion thread only wakes it
// (work_done).
#include "gpuring.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "../../cell/gpu.h"
#include "dawn.h"

#ifdef __linux__
extern void panel_poll(uint64_t now, int wants_tick);
extern int  panel_wait(struct pollfd*, int, int);
#endif

_Static_assert(GPURING_PIECES == GPU_PIECES, "the bridging header's count is cell/gpu.h's");
_Static_assert(GPURING_PIECE_BYTES == GPU_PIECE, "the bridging header's size is cell/gpu.h's");
_Static_assert(
    GPURING_SETUP == GPU_RING_SETUP && GPURING_RELEASE == GPU_RING_RELEASE,
    "the bridging header's kinds are cell/gpu.h's");

static uint64_t now_ns(void) {
#ifdef __APPLE__
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
#else
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t) < 0)
        __builtin_trap();
    return (uint64_t)t.tv_sec * 1000000000u + t.tv_nsec;
#endif
}

// n bytes from fd: 0, or -1 when the pipe closed or failed.
static int read_all(int fd, void* p, size_t n) {
    uint8_t* b = p;
    while (n > 0) {
        ssize_t r = read(fd, b, n);
        if (r < 0 && errno == EINTR) {
            continue;
        }
        if (r <= 0) {
            return -1;
        }
        b += r;
        n -= (size_t)r;
    }
    return 0;
}

int gpuring_read_control(int fd, uint64_t address[GPURING_PIECES]) {
    struct gpu_control c;
    if (read_all(fd, &c, sizeof c) < 0 || c.magic != GPU_MAGIC
        || (c.kind != GPU_RING_SETUP && c.kind != GPU_RING_RELEASE))
    {
        return -1;
    }
    for (uint32_t i = 0; i < GPU_PIECES; i++) {
        address[i] = c.address[i];
    }
    return (int)c.kind;
}

#define PIPE_FAILED (-2) // beside GPU_BAD: the port's pipe, not the cell

// One byte to the cell's side of the port: 0, or PIPE_FAILED.
static int knock(int out_fd) {
    uint8_t one = 1;
    for (;;) {
        ssize_t w = write(out_fd, &one, 1);
        if (w == 1) {
            return 0;
        }
        if (w < 0 && errno == EINTR) {
            continue;
        }
        return PIPE_FAILED;
    }
}

// The run's end (gpuring_finish). ending is set once the guest has
// stopped: the ring's thread serves what the cell left in the queue, then
// ends every stream and serves no more, and a frame toward the cell that
// finds no room is dropped. serving says where that thread is: SERVE_NOT_YET until
// it serves, which it never does when Bedrock names no cell for the ring,
// SERVE_OVER when it has ended every stream.
#define SERVE_NOT_YET 0
#define SERVE_NOW     1
#define SERVE_OVER    2
#define FINISH_NS     1000000000ull
static uint32_t ending;
static uint32_t serving;
// Bedrock's restart (gpuring_release): set by the thread that reads the ring
// port, and the ring's thread ends every stream at its next look, frames
// left in the queue or not, since the cell may still run; a frame toward
// the cell that finds no room is dropped, as at the run's end. Cleared by
// gpuring_released, while no thread serves.
static uint32_t releasing;

// Puts a frame toward the cell and knocks when the cell sleeps: 0, or
// GPU_BAD when the cell's index is not one or when there is no room and
// wait is 0, or PIPE_FAILED; at the run's end a frame that finds no room
// is dropped, with 0. With wait, no room means the cell has frames to take
// first, and this looks again after a pause that doubles from PAUSE_MIN_US
// to PAUSE_MAX_US: a cell that takes its time costs a wake-up now and
// then, and one that never takes costs a hundred a second, not a core.
#define PAUSE_MIN_US 50
#define PAUSE_MAX_US 10000
static int put_frame(
    struct gpu_ring*        ring,
    uint8_t*                q,
    int                     out_fd,
    const struct gpu_frame* f,
    const void*             payload,
    int                     wait) {
    useconds_t pause = PAUSE_MIN_US;
    for (;;) {
        int r = gpu_put(q, &ring->to_cell, f, payload);
        if (r == GPU_BAD || (r == 0 && !wait)) {
            return GPU_BAD;
        }
        if (r == 1) {
            break;
        }
        if (__atomic_load_n(&ending, __ATOMIC_SEQ_CST) != 0
            || __atomic_load_n(&releasing, __ATOMIC_SEQ_CST) != 0)
        {
            return 0; // the run or the ring is over: the cell's room may never come
        }
        usleep(pause);
        pause = pause * 2 > PAUSE_MAX_US ? PAUSE_MAX_US : pause * 2;
    }
    if (gpu_knock(&ring->to_cell)) {
        return knock(out_fd);
    }
    return 0;
}

// The screen's ticks (docs/m7.md 6). gpuring_tick is told their count, on
// vzrun's main thread, and the count of the one last said for the stream
// that has the surface, which waits for its drawable and may be behind;
// the ring's thread answers the streams that asked for the next one, each
// by its own of the two, so that nothing the surface's stream does moves
// another stream's ticks. When it sleeps with such a stream, it sets tick_wake
// first and looks at the count once more, and the tick that finds the flag
// set takes it and writes a byte into a pipe of this file's own, which the
// thread sleeps on beside the port's: one byte a sleep, however many ticks
// pass. The store and the exchange are sequentially consistent on both
// sides, as the ring's are. The pipe is not the port's, which the guest
// fills, and its write end does not block: nothing the cell does can hold
// vzrun's main thread here.
static uint64_t ticks;
static uint64_t ticks_surface;
static uint32_t tick_wake;
static int      wake_pipe[2] = { -1, -1 };

// On vzrun's main thread, which waits here for the ring's thread
// (gpuring.h).
int gpuring_finish(void) {
    uint8_t  one = 1;
    uint64_t start = now_ns();
    __atomic_store_n(&ending, 1, __ATOMIC_SEQ_CST);
    if (__atomic_load_n(&serving, __ATOMIC_SEQ_CST) == SERVE_NOT_YET) {
        return 1; // no stream was ever open: nothing is owed
    }
    // The thread may sleep on its pipes: a byte, as a tick's.
    (void)write(__atomic_load_n(&wake_pipe[1], __ATOMIC_SEQ_CST), &one, 1);
    while (__atomic_load_n(&serving, __ATOMIC_SEQ_CST) != SERVE_OVER) {
        if (now_ns() - start > FINISH_NS) {
            return 0;
        }
        usleep(200);
    }
    return 1;
}

// The surface's size, scale, visibility and headroom (docs/m7.md 6).
// dawn.cc has them, as vzrun's main thread stored them. On a change,
// surface_news is set, and a byte into the pipe wakes the ring's thread,
// which tells the stream that has the surface what the surface is by
// then. The flag before the pipe is looked at: when there is no pipe yet,
// the ring's thread has not looked at the flag yet either.
static uint32_t surface_news;

void gpuring_surface_news(void) {
    uint8_t one = 1;
    __atomic_store_n(&surface_news, 1, __ATOMIC_SEQ_CST);
    int fd = __atomic_load_n(&wake_pipe[1], __ATOMIC_SEQ_CST);
    if (fd >= 0) {
        (void)write(fd, &one, 1);
    }
}

// Work done (docs/m7.md 6, "Progress"): dawn.cc calls work_done when
// work a stream put on a queue is done, on a thread of Metal's, or on
// the ring's thread itself, inside Dawn, when the work was done already
// or its device is gone; and the ring's thread looks at Dawn's events,
// which it does otherwise only after a frame or a tick, or LOOK_MS after
// its last look while Dawn has work under way. The flag says that a look
// is due; the byte into the pipe, written by whichever call set it,
// wakes the thread if it sleeps. The thread takes the flag before it
// looks, so that work done after that sets it again: none is missed, and
// a byte left over from a flag taken while the thread was awake costs
// one wake-up with nothing to do (take_frame). The pipe is there before
// any stream opens.
static uint32_t work_was_done;

static void work_done(void) {
    if (__atomic_exchange_n(&work_was_done, 1, __ATOMIC_SEQ_CST) == 0) {
        uint8_t one = 1;
        (void)write(__atomic_load_n(&wake_pipe[1], __ATOMIC_SEQ_CST), &one, 1);
    }
}

void gpuring_tick(uint64_t count, uint64_t surface) {
    // Only this thread writes the two: neither goes back.
    int news = 0;
    if (count > __atomic_load_n(&ticks, __ATOMIC_SEQ_CST)) {
        __atomic_store_n(&ticks, count, __ATOMIC_SEQ_CST);
        news = 1;
    }
    if (surface > __atomic_load_n(&ticks_surface, __ATOMIC_SEQ_CST)) {
        __atomic_store_n(&ticks_surface, surface, __ATOMIC_SEQ_CST);
        news = 1;
    }
    if (news && __atomic_exchange_n(&tick_wake, 0, __ATOMIC_SEQ_CST) != 0) {
        uint8_t one = 1;
        (void)write(__atomic_load_n(&wake_pipe[1], __ATOMIC_SEQ_CST), &one, 1);
    }
}

// What the streams' servers write back with, and the streams that wait for
// a tick: the ring, why it failed once it has, GPU_BAD or PIPE_FAILED,
// after which nothing more is put, and for each stream that asked for the
// next tick the count it asked at.
struct serve {
    struct gpu_ring* ring;
    uint8_t*         to_cell;
    int              out_fd;
    int              failed;
    uint8_t          vsync[GPU_STREAMS_MAX];
    uint64_t         vsync_after[GPU_STREAMS_MAX];
    uint32_t         vsyncs; // how many of them
    int              more;   // Dawn said work is under way: looked at again without a frame
};

// The last tick said for a stream: the surface's own for the stream that
// has it, which is the same stream from its opening to its end, and the
// screen's for every other.
static uint64_t ticks_of(uint32_t stream) {
    return __atomic_load_n(
        stream == garden_gpu_surface_stream() ? &ticks_surface : &ticks, __ATOMIC_SEQ_CST);
}

// Has a tick come that a stream waits for?
static int tick_due(const struct serve* s) {
    for (uint32_t k = 0; k < GPU_STREAMS_MAX; k++) {
        if (s->vsync[k] && ticks_of(k + 1) > s->vsync_after[k]) {
            return 1;
        }
    }
    return 0;
}

// Waits for a frame toward the host: spins GPU_SPIN_NS, then sleeps on the
// port until the cell knocks, or a tick comes that a stream waits for. 1
// with the frame, GPU_BAD when the cell's index or frame is not one,
// PIPE_FAILED, or TICK. vzrun holds both ends of the pipe, so no end of
// file comes: the thread that waits here ends when vzrun does, or with
// ENDED at the run's end, once the queue is empty, and at Bedrock's release
// at once. SIZE when the
// surface's size or the screen's scale changed, or the display went to
// sleep or woke. LOOK when Metal said work is done, or when nothing came
// for LOOK_MS while Dawn had work under way: work no wake-up announces.
#define TICK    2
#define ENDED   3
#define SIZE    4
#define LOOK    5
#define LOOK_MS 1
static int take_frame(
    const struct serve* s,
    const uint8_t*      q,
    int                 in_fd,
    struct gpu_frame*   f,
    void*               payload,
    uint32_t            max) {
    struct gpu_ring* ring = s->ring;
    uint64_t         start = now_ns();
#ifdef __linux__
    // A continuously nonempty ring never reaches the sleep path.
    panel_poll(start, s->vsyncs != 0);
    if (s->vsyncs && tick_due(s))
        return TICK;
#endif
    for (;;) {
        if (__atomic_load_n(&releasing, __ATOMIC_SEQ_CST) != 0) {
            return ENDED;
        }
        int r = gpu_get(q, &ring->to_host, f, payload, max);
        if (r != 0) {
            return r;
        }
        if (__atomic_load_n(&ending, __ATOMIC_SEQ_CST) != 0) {
            return ENDED;
        }
        if (__atomic_load_n(&surface_news, __ATOMIC_SEQ_CST) != 0) {
            return SIZE;
        }
        if (__atomic_exchange_n(&work_was_done, 0, __ATOMIC_SEQ_CST) != 0) {
            return LOOK;
        }
        if (s->vsyncs != 0 && tick_due(s)) {
            return TICK;
        }
        if (now_ns() - start < GPU_SPIN_NS) {
            continue;
        }
        if (!gpu_sleep(&ring->to_host)) {
            continue; // a frame arrived as we set the flag
        }
        if (s->vsyncs != 0) {
            __atomic_store_n(&tick_wake, 1, __ATOMIC_SEQ_CST);
            if (tick_due(s)) { // it came as we set the flag
                (void)__atomic_exchange_n(&tick_wake, 0, __ATOMIC_SEQ_CST);
                gpu_wake(&ring->to_host);
                return TICK;
            }
        }
        // A simulated run holds its clock until this says 1 (bedrock/gpu.c,
        // gpu_ring_idle): every answer so far is in the queue by now.
        __atomic_store_n(&ring->hello.idle, !s->more, __ATOMIC_SEQ_CST);
        // Asleep until the cell knocks on the port, or a tick or work done
        // writes its byte: whichever pipe has bytes is emptied of what is
        // there, since a byte says only "look".
        struct pollfd on[2] = {
            { .fd = in_fd, .events = POLLIN }, { .fd = wake_pipe[0], .events = POLLIN }
        };
#ifdef __linux__
        // The Pi services the panel and inspector on the ring thread.
        int ready = panel_wait(on, s->vsyncs != 0, s->more);
#else
        int ready = poll(on, 2, s->more ? LOOK_MS : -1);
#endif
        __atomic_store_n(&ring->hello.idle, 0, __ATOMIC_SEQ_CST);
        (void)__atomic_exchange_n(&tick_wake, 0, __ATOMIC_SEQ_CST);
        gpu_wake(&ring->to_host); // a knock may be an old one, with the flag still ours
        if (ready < 0 && errno == EINTR) {
            continue;
        }
        if (ready == 0) {
            return LOOK;
        }
        uint8_t bytes[64];
        bool    knocked = false;
        for (int i = 0; i < 2; i++) {
            if (ready > 0 && (on[i].revents & POLLIN) != 0
                && read(on[i].fd, bytes, sizeof bytes) > 0)
            {
                knocked = knocked || i == 0;
                continue;
            }
            if (ready < 0 || on[i].revents != 0) { // an error, a hang-up, or a read that failed
                return PIPE_FAILED;
            }
        }
        // A knock is the cell, awake, and earns a spin of its own. A byte
        // of this file's pipe follows what it says, which the loop looks
        // at first; when nothing is due, the byte was one left over, and
        // the thread sleeps again without a spin.
        if (knocked) {
            start = now_ns();
        }
    }
}

// The ring's use is over: the reason into the hello, where it stays for a
// holder that looks, and a last GPU_GONE if there is room for it now.
// Nothing is read or put after this.
static void close_ring(struct gpu_ring* ring, uint8_t* to_cell, int out_fd, uint64_t frames) {
    struct gpu_frame answer = { .size = sizeof(struct gpu_gone), .kind = GPU_GONE, .stream = 0 };
    struct gpu_gone  gone = { .reason = GPU_GONE_PROTOCOL, .pad = 0 };
    fprintf(
        stderr,
        "vzrun: gpu: a frame or an index of the cell's that is not one, after %llu frames: the "
        "ring is closed\n",
        (unsigned long long)frames);
    __atomic_store_n(&ring->hello.closed, GPU_GONE_PROTOCOL, __ATOMIC_SEQ_CST);
    (void)put_frame(ring, to_cell, out_fd, &answer, &gone, 0);
}

// A frame toward the cell, waiting for room: 0, or not 0 once the ring
// has failed.
static int emit_frame(struct serve* s, const struct gpu_frame* f, const void* payload) {
    if (s->failed == 0) {
        s->failed = put_frame(s->ring, s->to_cell, s->out_fd, f, payload, 1);
    }
    return s->failed;
}

// dawn.cc's way back: a stream's commands as one GPU_WIRE frame.
static int emit(void* ctx, uint32_t stream, const void* bytes, uint32_t size) {
    struct gpu_frame f = { .size = size, .kind = GPU_WIRE, .stream = (uint16_t)stream };
    return emit_frame(ctx, &f, bytes);
}

// A stream waits for no tick any more: it was told, or it is over.
static void vsync_clear(struct serve* s, uint32_t stream) {
    if (stream >= 1 && stream <= GPU_STREAMS_MAX && s->vsync[stream - 1]) {
        s->vsync[stream - 1] = 0;
        s->vsyncs--;
    }
}

// One frame of the cell's to the streams: 0, or the GPU_GONE_* reason to
// answer the stream with, or GPU_BAD for a frame that is not one, which
// ends the ring's use.
static int serve_frame(struct serve* s, const struct gpu_frame* f, const uint8_t* payload) {
    if (f->stream == 0) {
        return GPU_BAD;
    }
    switch (f->kind) {
        case GPU_OPEN: {
            struct gpu_open    open;
            struct gpu_surface surface;
            if (f->size != sizeof open) {
                return GPU_BAD;
            }
            memcpy(&open, payload, sizeof open);
            int r = garden_gpu_open(
                f->stream,
                open.instance_id,
                open.instance_generation,
                open.surface_id,
                open.surface_generation,
                emit,
                s,
                work_done,
                &surface);
            if (r == 0) { // the answer: what the stream has to draw on
                struct gpu_frame answer = {
                    .size = sizeof surface, .kind = GPU_OPEN, .stream = f->stream
                };
                (void)emit_frame(s, &answer, &surface);
            }
            return r;
        }
        case GPU_WIRE: return garden_gpu_wire(f->stream, payload, f->size);
        case GPU_CLOSE:
            if (f->size != 0 || f->stream > GPU_STREAMS_MAX) {
                return GPU_BAD;
            }
            vsync_clear(s, f->stream);
            garden_gpu_close(f->stream);
            return emit_frame(s, f, NULL);
        case GPU_VSYNC: {
            if (f->size != 0) {
                return GPU_BAD;
            }
            int r = garden_gpu_vsync(f->stream);
            if (r == 0 && !s->vsync[f->stream - 1]) { // an open stream's number is in range
                s->vsync[f->stream - 1] = 1;
                s->vsync_after[f->stream - 1] = ticks_of(f->stream);
                s->vsyncs++;
            }
            return r;
        }
        case GPU_SHARE: {
            struct gpu_share share;
            if (f->size != sizeof share) {
                return GPU_BAD;
            }
            memcpy(&share, payload, sizeof share);
            // The gpu cell wrote from: a stream's number or nobody's.
            if (share.from > GPU_STREAMS_MAX && share.from != GPU_SHARE_NOBODY) {
                return GPU_BAD;
            }
            return garden_gpu_share(f->stream, &share);
        }
        case GPU_PRESENT: {
            struct gpu_present present;
            if (f->size != sizeof present) {
                return GPU_BAD;
            }
            memcpy(&present, payload, sizeof present);
            return garden_gpu_present(f->stream, present.texture_id);
        }
        default: return GPU_BAD;
    }
}

// The streams that show a texture with a new picture are told, each
// once, after the copy that put it there was submitted on the stream's
// own queue: what the stream's client sends when it hears is served
// after this, and so finds the picture.
static void serve_presents(struct serve* s) {
    for (uint32_t stream = garden_gpu_presented(); stream != 0; stream = garden_gpu_presented()) {
        struct gpu_frame f = { .size = 0, .kind = GPU_PRESENT, .stream = (uint16_t)stream };
        (void)emit_frame(s, &f, NULL);
    }
}

// A tick came: every stream that asked before it is told its count, and
// whether a drawable is there for its next frame. That is looked at here
// and not where the tick was counted, on vzrun's main thread: this thread
// has served every frame of the cell's that has reached it, a configure
// among them, and what it finds holds until the stream's next frame or
// configure, which it serves as well. That frame may be one the client
// drew before it heard this tick, and was on its way: the count of the
// stream's presents is said with the flag, by which the client sees it
// (cell/gpu.h, struct gpu_vsync).
static void serve_tick(struct serve* s) {
    for (uint32_t k = 0; k < GPU_STREAMS_MAX; k++) {
        struct gpu_vsync v = { .tick = ticks_of(k + 1) };
        if (s->vsync[k] && v.tick > s->vsync_after[k]) {
            struct gpu_frame f = {
                .size = sizeof v, .kind = GPU_VSYNC, .stream = (uint16_t)(k + 1)
            };
            v.flags = garden_gpu_drawable_ready(k + 1) ? GPU_VSYNC_DRAWABLE : 0;
            v.presents = garden_gpu_presents(k + 1);
            vsync_clear(s, k + 1);
            (void)emit_frame(s, &f, &v);
        }
    }
}

// Size, scale, visibility or EDR headroom changed. The stream that has
// the surface is told what the surface is now. The flag
// is taken first, so that a change that comes after the look at it is
// said by a frame of its own.
static void serve_size(struct serve* s) {
    struct gpu_surface surface;
    (void)__atomic_exchange_n(&surface_news, 0, __ATOMIC_SEQ_CST);
    uint32_t stream = garden_gpu_surface_now(&surface);
    if (stream != 0) {
        struct gpu_frame f = {
            .size = sizeof surface, .kind = GPU_SURFACE, .stream = (uint16_t)stream
        };
        (void)emit_frame(s, &f, &surface);
    }
}

// Frames of the cell's to the streams, until the port's pipe fails, the
// ring's use ends or the run does.
static void serve_frames(struct serve* s, const uint8_t* to_host, int in_fd) {
    struct gpu_ring* ring = s->ring;
    // Aligned as Dawn's wire reads its commands: in place, as structs.
    static _Alignas(16) uint8_t payload[GPU_FRAME_MAX];
    uint64_t                    frames = 0;

    for (;;) {
        struct gpu_frame f;
        int              r = take_frame(s, to_host, in_fd, &f, payload, sizeof payload);
        if (r == ENDED) {
            return;
        }
        if (r == TICK) {
            serve_tick(s);
            r = 0;
        } else if (r == SIZE) {
            serve_size(s);
            r = 0;
        } else if (r == LOOK) {
            r = 0;
        } else if (r == 1) {
            frames++;
            r = serve_frame(s, &f, payload);
            if (r > 0) { // the stream's answer: it is over, or never was
                struct gpu_frame answer = {
                    .size = sizeof(struct gpu_gone), .kind = GPU_GONE, .stream = f.stream
                };
                struct gpu_gone gone = { .reason = (uint32_t)r, .pad = 0 };
                if (r != GPU_GONE_NO_STREAM) { // a stream ended or was refused: once a stream
                    fprintf(
                        stderr,
                        "vzrun: gpu: stream %u is over: %s\n",
                        f.stream,
                        r == GPU_GONE_WIRE       ? "its wire server refused the client's bytes"
                        : r == GPU_GONE_PROTOCOL ? "opened while open"
                        : f.kind == GPU_VSYNC
                            ? "it asked for a tick, and there is no screen"
                            : "no wire server or no surface to be had");
                }
                vsync_clear(s, f.stream);
                (void)emit_frame(s, &answer, &gone);
                r = 0;
            }
        }
        if (r == 0) {
            // Dawn's events after every frame and every tick a stream
            // waited for: the callbacks that are due are written, and
            // every stream's bytes go out. Work whose end no frame
            // announces (a map, a submit's completion) is looked at again
            // when Metal says work is done, and every LOOK_MS for as long
            // as Dawn says more is under way (docs/m7.md 6), so that a
            // client that waits for it with no tick to wait for gets its
            // answer.
            s->more = garden_gpu_events();
            serve_presents(s);
            r = s->failed;
        }
        if (r == PIPE_FAILED) {
            fprintf(stderr, "vzrun: gpu: the GPU port's pipe failed: the ring is served no more\n");
            return;
        }
        if (r == GPU_BAD) { // the cell's frame, or its index as a frame was put
            close_ring(ring, s->to_cell, s->out_fd, frames);
            return;
        }
    }
}

void gpuring_serve(uint8_t* piece[GPURING_PIECES], int in_fd, int out_fd) {
    struct gpu_ring*    ring = (struct gpu_ring*)piece[0];
    static struct serve s;
    memset(
        &s, 0, sizeof s); // no stream waits for a tick: a ring of Bedrock's life before had its own
    s.ring = ring;
    s.to_cell = piece[2];
    s.out_fd = out_fd;
    __atomic_store_n(&tick_wake, 0, __ATOMIC_SEQ_CST);
    if (wake_pipe[0] < 0) { // the first ring's: the pipe serves every ring after it
        int made[2];
        if (pipe(made) != 0 || fcntl(made[1], F_SETFL, O_NONBLOCK) != 0) {
            fprintf(stderr, "vzrun: gpu: no pipe for the ticks: the ring is not served\n");
            return;
        }
        wake_pipe[0] = made[0];
        __atomic_store_n(&wake_pipe[1], made[1], __ATOMIC_SEQ_CST);
    }

    // The hello, its magic last, then the knock that says it is there.
    ring->hello.version = GPU_VERSION;
    ring->hello.dawn = GPU_DAWN;
    ring->hello.closed = 0;
    __atomic_store_n(&ring->hello.magic, GPU_MAGIC, __ATOMIC_SEQ_CST);
    if (knock(out_fd) < 0) {
        return;
    }
    __atomic_store_n(&serving, SERVE_NOW, __ATOMIC_SEQ_CST);
    serve_frames(&s, piece[1], in_fd);
    // The ring is served no more: every stream goes, with its server's way
    // back, which points at s.
    for (uint32_t k = 1; k <= GPU_STREAMS_MAX; k++) {
        garden_gpu_close(k);
    }
    __atomic_store_n(&serving, SERVE_OVER, __ATOMIC_SEQ_CST);
}

void gpuring_release(void) {
    uint8_t one = 1;
    __atomic_store_n(&releasing, 1, __ATOMIC_SEQ_CST);
    int fd = __atomic_load_n(&wake_pipe[1], __ATOMIC_SEQ_CST);
    if (fd >= 0) { // the thread may sleep on its pipes: a byte, as a tick's
        (void)write(fd, &one, 1);
    }
}

int gpuring_released(int out_fd) {
    struct gpu_control c;
    memset(&c, 0, sizeof c);
    c.magic = GPU_MAGIC;
    c.kind = GPU_RING_RELEASED;
    __atomic_store_n(
        &releasing, 0, __ATOMIC_SEQ_CST); // for the next ring, which comes after the answer
    const uint8_t* b = (const uint8_t*)&c;
    size_t         n = sizeof c;
    while (n > 0) {
        ssize_t w = write(out_fd, b, n);
        if (w < 0 && errno == EINTR) {
            continue;
        }
        if (w <= 0) {
            return -1;
        }
        b += w;
        n -= (size_t)w;
    }
    return 0;
}
