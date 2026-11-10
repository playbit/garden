// tools/vzrun/gpuring.c: the Mac's side of the GPU ring (docs/m7.md 3;
// cell/gpu.h). In C, not Swift, so that the ring's indices are read and
// written with the same atomic operations as in the cell.
//
// This vzrun serves no GPU yet: a stream that opens is told so, GPU_GONE
// with GPU_GONE_NO_SERVICE. What is here is the transport: the hello, the
// two queues, the knocks, and the refusal of a frame or an index that is
// not one. The cell is the untrusted side. Its bytes are judged by
// cell/gpu.h's gpu_get, and nothing here follows a length or an index of
// the cell's without it.
#include "gpuring.h"

#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "../../cell/gpu.h"

_Static_assert(GPURING_PIECES == GPU_PIECES, "the bridging header's count is cell/gpu.h's");
_Static_assert(GPURING_PIECE_BYTES == GPU_PIECE, "the bridging header's size is cell/gpu.h's");

static uint64_t now_ns(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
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

int gpuring_read_setup(int in_fd, uint64_t address[GPURING_PIECES]) {
    struct gpu_setup s;
    if (read_all(in_fd, &s, sizeof s) < 0 || s.magic != GPU_MAGIC || s.pieces != GPU_PIECES) {
        return -1;
    }
    for (uint32_t i = 0; i < GPU_PIECES; i++) {
        address[i] = s.address[i];
    }
    return 0;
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

// Puts a frame toward the cell and knocks when the cell sleeps: 0, or
// GPU_BAD when the cell's index is not one or when there is no room and
// wait is 0, or PIPE_FAILED. With wait, no room means the cell has frames to take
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
        usleep(pause);
        pause = pause * 2 > PAUSE_MAX_US ? PAUSE_MAX_US : pause * 2;
    }
    if (gpu_knock(&ring->to_cell)) {
        return knock(out_fd);
    }
    return 0;
}

// Waits for a frame toward the host: spins GPU_SPIN_NS, then sleeps on the
// port until the cell knocks. 1 with the frame, GPU_BAD when the cell's
// index or frame is not one, 0 when the port's pipe failed. vzrun holds
// both ends of the pipe, so no end of file comes: the thread that waits
// here ends when vzrun does.
static int take_frame(
    struct gpu_ring*  ring,
    const uint8_t*    q,
    int               in_fd,
    struct gpu_frame* f,
    void*             payload,
    uint32_t          max) {
    uint64_t start = now_ns();
    for (;;) {
        int r = gpu_get(q, &ring->to_host, f, payload, max);
        if (r != 0) {
            return r;
        }
        if (now_ns() - start < GPU_SPIN_NS) {
            continue;
        }
        if (!gpu_sleep(&ring->to_host)) {
            continue; // a frame arrived as we set the flag
        }
        uint8_t knocks[64];
        ssize_t n = read(in_fd, knocks, sizeof knocks); // any bytes: a knock says only "look"
        if (n < 0 && errno == EINTR) {
            continue;
        }
        if (n <= 0) {
            return 0;
        }
        gpu_wake(&ring->to_host); // the knock may be an old one, with the flag still ours
        start = now_ns();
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

void gpuring_serve(uint8_t* piece[GPURING_PIECES], int in_fd, int out_fd) {
    struct gpu_ring* ring = (struct gpu_ring*)piece[0];
    const uint8_t*   to_host = piece[1];
    uint8_t*         to_cell = piece[2];
    static uint8_t   payload[GPU_FRAME_MAX];
    uint64_t         frames = 0;

    // The hello, its magic last, then the knock that says it is there.
    ring->hello.version = GPU_VERSION;
    ring->hello.dawn = GPU_DAWN;
    ring->hello.closed = 0;
    __atomic_store_n(&ring->hello.magic, GPU_MAGIC, __ATOMIC_SEQ_CST);
    if (knock(out_fd) < 0) {
        return;
    }
    for (;;) {
        struct gpu_frame f;
        int              r = take_frame(ring, to_host, in_fd, &f, payload, sizeof payload);
        if (r == 0) {
            return; // the port's pipe failed
        }
        if (r == GPU_BAD || f.kind != GPU_OPEN || f.size != 0 || f.stream == 0) {
            close_ring(ring, to_cell, out_fd, frames);
            return;
        }
        frames++;
        struct gpu_frame answer = {
            .size = sizeof(struct gpu_gone), .kind = GPU_GONE, .stream = f.stream
        };
        struct gpu_gone gone = { .reason = GPU_GONE_NO_SERVICE, .pad = 0 };
        int             p = put_frame(ring, to_cell, out_fd, &answer, &gone, 1);
        if (p == PIPE_FAILED) {
            fprintf(stderr, "vzrun: gpu: the GPU port's pipe failed: the ring is served no more\n");
            return;
        }
        if (p == GPU_BAD) {
            close_ring(ring, to_cell, out_fd, frames); // the cell's own index is not one
            return;
        }
    }
}
