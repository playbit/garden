/* cell/gpu.h: the GPU ring (docs/m7.md 3): the memory through which the
 * cell that holds the GPU and vzrun, on the Mac, pass frames to each other
 * without sv in between, and the record with which sv tells vzrun where
 * that memory is. Included by the cell that holds the ring, by sv/gpu.c and
 * by tools/vzrun/gpuring.c: plain C, nothing of a host or of a cell.
 *
 * The ring is a Memory object of GPU_PIECES pieces of 2 MiB, each one huge
 * page of the guest, which is why a piece is contiguous on the Mac's side
 * too and why it stays where it is (the kernel's compaction skips a page
 * of that size; docs/m7.md 3). Piece 0 starts with struct gpu_ring; piece
 * 1 is the queue toward vzrun, piece 2 the queue toward the cell, so that
 * no queue crosses from one piece to the next.
 *
 * A queue is GPU_QUEUE bytes with one writer and one reader and
 * free-running 32-bit indices: head counts the bytes ever put, tail the
 * bytes ever taken, both multiples of 8. Each side holds the other for
 * untrusted: an index that is not one a writer or a reader makes, or a
 * frame whose size is not one, is GPU_BAD, and ends the ring's use: vzrun
 * writes the reason into the hello's closed, where it stays, and puts a
 * last GPU_GONE with stream 0 if there is room for one. A holder looks at
 * closed whenever it finds its queue empty, and while it waits for room.
 * That is enough: vzrun stores closed before it puts that last frame, so
 * a reader that goes to sleep found the queue empty with closed clear,
 * and a close after that has room for the frame and knocks for it.
 *
 * A reader that finds its queue empty spins for a while, then sets asleep
 * and looks once more before it sleeps; a writer that has put a frame
 * takes asleep back and, when it was set, knocks: one byte on the GPU
 * port, which for the cell is a message on its GPU Channel and for vzrun
 * a byte on the port's pipe. The store of head and the exchange of asleep
 * are sequentially consistent on both sides, so that one of the two sees
 * the other (Dekker's). A knock nobody waits for is harmless: a reader
 * that wakes takes asleep back (gpu_wake) and looks at its queue.
 *
 * A writer that finds no room waits for the reader, and how is its own
 * business: no flag says that a writer waits, so it looks again after a
 * pause. */
#ifndef CELL_GPU_H
#define CELL_GPU_H

#include <stdint.h>

#define GPU_MAGIC   0x55504747u /* "GGPU" */
#define GPU_VERSION 2u          /* of this file's layout and frames */
/* The Dawn that vzrun links, chromium/<this>: the layouts of the wire's
 * commands are that version's, so a client written against another has to
 * refuse (docs/m7.md 2, 5). deps/dawn/build.sh pins the same number, and
 * tools/vzrun/dawn.cc asserts that the package linked is it. */
#define GPU_DAWN      7895u
#define GPU_PIECE     0x200000u /* 2 MiB: SYS_BLOCK_SIZE, a huge page of the guest */
#define GPU_PIECES    3u
#define GPU_RING_SIZE (GPU_PIECES * GPU_PIECE)
#define GPU_QUEUE     GPU_PIECE /* a power of two */
/* A frame's payload: half a queue, so that a writer waiting for room is
 * waiting for the reader and never for itself. */
#define GPU_FRAME_MAX 0x100000u
/* How long a reader spins on an empty queue before it sleeps: about what
 * a round trip costs once a side sleeps, 38 us or more against a third of
 * a microsecond with both awake (docs/measurements.md, "M7 A1: the GPU
 * ring"), so that a spin costs at most the sleep it avoids. */
#define GPU_SPIN_NS 50000u

/* One direction's indices, each on a cache line of its own. */
struct gpu_queue {
    uint32_t head; /* the writer's */
    uint32_t pad0[15];
    uint32_t tail; /* the reader's */
    uint32_t pad1[15];
    uint32_t asleep; /* the reader's: 1 while it sleeps or is about to */
    uint32_t pad2[15];
};

/* What vzrun writes at the ring's start once it has mapped it, the magic
 * last, and then knocks. */
struct gpu_hello {
    uint32_t magic;   /* GPU_MAGIC */
    uint32_t version; /* GPU_VERSION */
    uint32_t closed;  /* 0, or the GPU_GONE_* reason for which vzrun ended the */
                      /* ring's use: it takes and puts no further frame        */
    uint32_t dawn;    /* GPU_DAWN: the Dawn behind the ring */
    uint32_t pad[12];
};

struct gpu_ring { /* at the start of piece 0 */
    struct gpu_hello hello;
    struct gpu_queue to_host; /* its bytes are piece 1 */
    struct gpu_queue to_cell; /* its bytes are piece 2 */
};

/* A frame: this header, then size bytes, then zeros up to a multiple of 8. */
struct gpu_frame {
    uint32_t size;   /* of the payload, at most GPU_FRAME_MAX */
    uint16_t kind;   /* GPU_OPEN, GPU_GONE */
    uint16_t stream; /* the cell's number for a client; 0 for the ring itself */
};
/* To vzrun: a stream begins. No payload. */
#define GPU_OPEN 2
/* To the cell: vzrun ended the stream, or with stream 0 the ring's use.
 * The payload is a struct gpu_gone. */
#define GPU_GONE 5

struct gpu_gone {
    uint32_t reason;
    uint32_t pad;
};
#define GPU_GONE_NO_SERVICE 1 /* this vzrun serves no GPU */
#define GPU_GONE_PROTOCOL   2 /* a frame or an index that is not one: the ring is dead */

/* What sv writes on the GPU port before any other byte: where the ring's
 * pieces are in the guest's physical memory. */
struct gpu_setup {
    uint32_t magic;  /* GPU_MAGIC */
    uint32_t pieces; /* GPU_PIECES */
    uint64_t address[GPU_PIECES];
};

#define GPU_BAD (-1)

static inline uint32_t gpu_load(const uint32_t* p) {
    return __atomic_load_n(p, __ATOMIC_SEQ_CST);
}

/* The bytes a frame takes in a queue. */
static inline uint32_t gpu_frame_bytes(uint32_t size) {
    return (uint32_t)sizeof(struct gpu_frame) + ((size + 7u) & ~7u);
}

static inline void gpu_copy_in(uint8_t* q, uint32_t at, const void* src, uint32_t n) {
    if (n == 0) {
        return; /* a frame without a payload has no source */
    }
    uint32_t o = at & (GPU_QUEUE - 1);
    uint32_t first = GPU_QUEUE - o < n ? GPU_QUEUE - o : n;
    __builtin_memcpy(q + o, src, first);
    __builtin_memcpy(q, (const uint8_t*)src + first, n - first);
}

static inline void gpu_copy_out(const uint8_t* q, uint32_t at, void* dst, uint32_t n) {
    if (n == 0) {
        return;
    }
    uint32_t o = at & (GPU_QUEUE - 1);
    uint32_t first = GPU_QUEUE - o < n ? GPU_QUEUE - o : n;
    __builtin_memcpy(dst, q + o, first);
    __builtin_memcpy((uint8_t*)dst + first, q, n - first);
}

/* Puts a frame: 1, or 0 when the queue has no room for it now, or GPU_BAD
 * when the reader's index is not one or the frame is too large. The
 * writer's side only. */
static inline int gpu_put(
    uint8_t* q, struct gpu_queue* i, const struct gpu_frame* f, const void* payload) {
    if (f->size > GPU_FRAME_MAX) {
        return GPU_BAD;
    }
    uint32_t head = i->head; /* ours */
    uint32_t used = head - gpu_load(&i->tail);
    if (used > GPU_QUEUE || used % 8 != 0) {
        return GPU_BAD;
    }
    uint32_t n = gpu_frame_bytes(f->size);
    if (GPU_QUEUE - used < n) {
        return 0;
    }
    uint64_t zero = 0;
    gpu_copy_in(q, head, f, sizeof *f);
    gpu_copy_in(q, head + (uint32_t)sizeof *f, payload, f->size);
    gpu_copy_in(q, head + (uint32_t)sizeof *f + f->size, &zero, n - (uint32_t)sizeof *f - f->size);
    __atomic_store_n(&i->head, head + n, __ATOMIC_SEQ_CST);
    return 1;
}

/* After a put: whether the reader sleeps and is to be knocked. */
static inline int gpu_knock(struct gpu_queue* i) {
    return __atomic_exchange_n(&i->asleep, 0, __ATOMIC_SEQ_CST) != 0;
}

/* Takes a frame, its payload into at most max bytes: 1, or 0 when the
 * queue is empty, or GPU_BAD when the writer's index or the frame is not
 * one. The header is copied out once and judged from the copy, since the
 * writer may change the queue's bytes at any time. The reader's side only. */
static inline int gpu_get(
    const uint8_t* q, struct gpu_queue* i, struct gpu_frame* f, void* payload, uint32_t max) {
    uint32_t tail = i->tail; /* ours */
    uint32_t used = gpu_load(&i->head) - tail;
    if (used > GPU_QUEUE || used % 8 != 0) {
        return GPU_BAD;
    }
    if (used == 0) {
        return 0;
    }
    if (used < sizeof *f) {
        return GPU_BAD;
    }
    gpu_copy_out(q, tail, f, sizeof *f);
    if (f->size > GPU_FRAME_MAX || f->size > max || gpu_frame_bytes(f->size) > used) {
        return GPU_BAD;
    }
    gpu_copy_out(q, tail + (uint32_t)sizeof *f, payload, f->size);
    __atomic_store_n(&i->tail, tail + gpu_frame_bytes(f->size), __ATOMIC_SEQ_CST);
    return 1;
}

/* Before a reader sleeps: sets asleep and says whether the queue is still
 * empty. 1: sleep, a knock will come. 0: something arrived, asleep is
 * taken back, read on. The reader's side only. */
static inline int gpu_sleep(struct gpu_queue* i) {
    __atomic_store_n(&i->asleep, 1, __ATOMIC_SEQ_CST);
    if (gpu_load(&i->head) == i->tail) {
        return 1;
    }
    (void)__atomic_exchange_n(&i->asleep, 0, __ATOMIC_SEQ_CST);
    return 0;
}

/* After a sleep, whatever ended it: takes asleep back. A knock may be an
 * old one, sent as an earlier sleep was being called off, and then nobody
 * has taken the flag; left set, it would have the writer knock a reader
 * that is awake. The reader's side only. */
static inline void gpu_wake(struct gpu_queue* i) {
    (void)__atomic_exchange_n(&i->asleep, 0, __ATOMIC_SEQ_CST);
}

_Static_assert(sizeof(struct gpu_queue) == 192, "three cache lines");
_Static_assert(sizeof(struct gpu_ring) == 448, "the hello and two queues' indices");
_Static_assert(sizeof(struct gpu_gone) == 8, "a reason and its padding");
_Static_assert(sizeof(struct gpu_setup) == 32, "a magic, a count and three addresses");
_Static_assert(sizeof(struct gpu_hello) == 64, "one cache line");
_Static_assert(sizeof(struct gpu_frame) == 8, "a frame's header is 8 bytes");
_Static_assert((GPU_QUEUE & (GPU_QUEUE - 1)) == 0, "a queue's size is a power of two");
_Static_assert(8 + GPU_FRAME_MAX <= GPU_QUEUE, "the largest frame fits a queue");

#endif /* CELL_GPU_H */
