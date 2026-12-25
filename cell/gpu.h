/* cell/gpu.h: the way from a cell to the GPU service.
 *
 * The GPU service is Dawn behind its wire, outside Bedrock and every cell
 * (docs/project.md decision 6). On the Mac it is in vzrun; in a browser
 * tab it is the page, on the browser's WebGPU (host/web; docs/web.md).
 * What this file says of the service is the protocol and holds for
 * whoever serves the ring; where it says vzrun, it says what vzrun does
 * on the Mac.
 *
 * First the GPU ring (docs/m7.md 3): the memory through which the cell
 * that holds the GPU and the service pass frames to each other without Bedrock
 * in between, and the frames. Then the records with which Bedrock tells the
 * service where that memory is and when to let go of it. At the end, what that
 * cell and a client of it say to each other (docs/m7.md 4). Included by
 * the cell that holds the ring, by its clients, by bedrock/gpu.c and by
 * host/macos/gpuring.c: plain C, nothing of a host or of a cell.
 *
 * The ring is a Memory object of GPU_PIECES pieces of 2 MiB, each one huge
 * page of the guest, which is why a piece is contiguous on the Mac's side
 * too and why it stays where it is (the kernel's compaction skips a page
 * of that size; docs/m7.md 3). Piece 0 starts with struct gpu_ring; piece
 * 1 is the queue toward the service, piece 2 the queue toward the cell,
 * so that no queue crosses from one piece to the next.
 *
 * A queue is GPU_QUEUE bytes with one writer and one reader and
 * free-running 32-bit indices: head counts the bytes ever put, tail the
 * bytes ever taken, both multiples of 8. Each side holds the other for
 * untrusted: an index that is not one a writer or a reader makes, or a
 * frame whose size is not one, is GPU_BAD, and ends the ring's use: the
 * service writes the reason into the hello's closed, where it stays, and
 * puts a last GPU_GONE with stream 0 if there is room for one. A holder
 * looks at closed whenever it finds its queue empty, and while it waits
 * for room. That is enough: the service stores closed before it puts that
 * last frame, so a reader that goes to sleep found the queue empty with
 * closed clear, and a close after that has room for the frame and knocks
 * for it.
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
#define GPU_VERSION 10u         /* of this file's layout and frames */
/* The Dawn behind the ring, chromium/<this>: the layouts of the wire's
 * commands are that version's, so a client written against another has to
 * refuse (docs/m7.md 2, 5). deps/dawn/build.sh pins the same number, and
 * host/macos/dawn.cc asserts that the package linked is it. */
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
 * a microsecond with both awake (docs/measurements/m7-a1-gpu-ring.md), so
 * that a spin costs at most the sleep it avoids. */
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

/* What the service writes at the ring's start once it has mapped it, the
 * magic last, and then knocks. */
struct gpu_hello {
    uint32_t magic;   /* GPU_MAGIC */
    uint32_t version; /* GPU_VERSION */
    uint32_t closed;  /* 0, or the GPU_GONE_* reason for which the service ended */
                      /* the ring's use: it takes and puts no further frame      */
    uint32_t dawn;    /* GPU_DAWN: the Dawn behind the ring */
    uint32_t idle;    /* 1 while the service sleeps with no work under way: every frame */
                      /* it took is answered, and the answers are in the queue. Set     */
                      /* before it sleeps, cleared before it takes a frame              */
    uint32_t pad[11];
};

struct gpu_ring { /* at the start of piece 0 */
    struct gpu_hello hello;
    struct gpu_queue to_host; /* its bytes are piece 1 */
    struct gpu_queue to_cell; /* its bytes are piece 2 */
};

/* A frame: this header, then size bytes, then zeros up to a multiple of 8. */
struct gpu_frame {
    uint32_t size;   /* of the payload, at most GPU_FRAME_MAX */
    uint16_t kind;   /* GPU_WIRE, GPU_OPEN, GPU_CLOSE, GPU_VSYNC, GPU_GONE, GPU_SURFACE, */
                     /* GPU_SHARE, GPU_PRESENT                                          */
    uint16_t stream; /* the gpu cell's number for a client, 1 to GPU_STREAMS_MAX; */
                     /* 0 for the ring itself                                    */
};
/* Either way: whole dawn_wire commands of the stream, as a serializer
 * flushed them. Toward the service they go to the stream's wire server, which
 * judges them: Dawn's, written for a client it does not trust. For a
 * stream that is not open the answer is GPU_GONE with GPU_GONE_NO_STREAM. */
#define GPU_WIRE 1
/* To the service: a stream begins, and a wire server is made for it. The
 * payload is a struct gpu_open. To the cell, in answer when it worked,
 * with a struct gpu_surface: what the stream has to draw on. When it did
 * not: GPU_GONE with GPU_GONE_NO_SERVICE when there is no server to be
 * had, or no surface where the window should give one, with
 * GPU_GONE_WIRE for handles the server refused, and with
 * GPU_GONE_PROTOCOL for a stream that is open, which ends it. */
#define GPU_OPEN 2
/* To the service: the stream's client is gone. The server and every object it
 * held go. The service echoes the empty CLOSE after all earlier replies,
 * including when it already ended the stream. The number can then be reused. */
#define GPU_CLOSE 3
/* To the service, no payload: tell this stream at the screen's next tick. To
 * the cell, at that tick, with a struct gpu_vsync: the tick's count,
 * whether a drawable is there for the frame the stream draws next, and
 * how many presents of the stream's the service had served by then. One
 * answer however often it was asked before the tick, so that a screen
 * nobody draws on wakes nobody. Without a screen there is no tick: the
 * stream ends, GPU_GONE with GPU_GONE_NO_SERVICE. */
#define GPU_VSYNC 4
/* To the cell: the service ended the stream, or with stream 0 the ring's use.
 * The payload is a struct gpu_gone. */
#define GPU_GONE 5
/* To the cell, for the stream that has the surface: its size, scale,
 * visibility or current EDR headroom changed. The payload is
 * a struct gpu_surface, the surface as it is now: a width, a height and
 * a scale that are not 0, and the period the answer to GPU_OPEN had. It
 * comes at any time after that answer, also before the client has
 * configured the surface at all. The stream's client configures the
 * surface anew at a size that is another than it has, and asks for a
 * tick and waits for it before it draws, as after any configure; until
 * it has, its frames are scaled to the window. A frame that says the
 * size the client has can report sleep or current EDR headroom. A configure
 * loses the frames that were on their way to the screen, so the frame is
 * sent when the size has stayed as it is for a moment, a tenth of a
 * second in vzrun, and says what the size is then: of sizes that follow
 * one another faster, as in a window that is being dragged, only the
 * last is said, and one may be said that the client already has. */
#define GPU_SURFACE 6
/* To the service, with a struct gpu_share: a texture by which one stream
 * shows what another draws. Each stream has a device of its own, and
 * devices share no texture, so each of the two has a texture of its own
 * device and the service passes the picture between them (GPU_PRESENT).
 * The stream that draws sends a frame that says so, from 0; the stream
 * that shows sends one that names the other's texture. Either gets an
 * ordinary texture of the device the frame names, RGBA16Float and of
 * the frame's size, under the handle its client reserved as it reserves
 * any object's. So the frame stands in its stream's order among the
 * GPU_WIRE frames, where the command that made a texture would, and
 * the stream goes on with no answer. The one drawn may be rendered
 * into, bound, and copied either way; the one shown is the same, and
 * what its stream writes there is gone at the next picture. The two
 * meet in the service once both frames have come, in either order, when
 * they say one size. Any number of textures show one, and each has its
 * pictures: a client that makes the texture it shows with anew has both
 * for a while. A texture is shared for as long as its stream holds the
 * handle: the release that ends any texture ends its side, and the
 * other side's texture stays as it is then.
 *
 * A texture that shows names a stream by its number, which the next
 * stream made in that place has too. So it names the stream that is
 * open under the number when the frame comes, and no stream once that
 * one is over: it keeps the last picture, and what the next stream of
 * the number draws is not its to show.
 *
 * What does not fit is a texture all the same, since the handle is
 * taken: one of a side of 0 or past GPU_SHARE_SIDE_MAX is an error
 * texture, with an error of the device that says so; one drawn past
 * GPU_SHARES_MAX of the stream's is nobody's to show, with an error of
 * the device that says so; one shown past the 2 * GPU_STREAMS_MAX *
 * GPU_SHARES_MAX that the service holds for all streams has no picture,
 * with an error of its device; one shown that names a stream that is
 * not open, no texture that stream draws, or one of another size, has
 * no picture and no error, since what it names is another client's
 * word. For a stream that is not open the answer is GPU_GONE with
 * GPU_GONE_NO_STREAM; for a handle or a device the server does not
 * take, with GPU_GONE_WIRE, which ends the stream. */
#define GPU_SHARE 7
/* To the service, with a struct gpu_present: the texture named, which
 * the stream draws for another, holds a picture. What the stream's
 * commands up to here drew on it is passed to the textures that show
 * it, by copies on the GPU that neither client waits for. A present
 * that comes while the one before is under way is kept, one at most:
 * when that one is over the picture is passed as it is by then, so the
 * last picture arrives and one between may not. The picture of a
 * texture nothing shows yet is kept all the same: the texture that
 * comes to show it has it from that texture's own GPU_SHARE on when the
 * picture is drawn by then, and when it is drawn otherwise. (In a
 * browser tab that texture has what the stream drew since the present
 * too, until its next one: docs/web.md.) For a texture the stream does
 * not draw for another, nothing.
 * To the cell, with no payload: a texture the stream shows has a new
 * picture, which every command the stream sends from here on finds
 * there. It names no texture: one frame may be for several, and its
 * client draws what it shows anew. */
#define GPU_PRESENT 8

/* GPU_SHARE. From a client, from is 0 or the name it gave a stream
 * when it vouched for it (GPU_NOTE_MINT): a client shows what a cell it
 * vouched for draws and nobody else's. The gpu cell writes that
 * stream's number in the name's place, or GPU_SHARE_NOBODY when the
 * name is of no stream that the client vouched for and that is still
 * there, so the service is told a stream and never a name. */
#define GPU_SHARE_NOBODY 0xFFFFFFFFu
struct gpu_share {
    uint32_t texture_id; /* the handle the client reserved for the texture */
    uint32_t texture_generation;
    uint32_t device_id; /* the stream's device that the texture is of */
    uint32_t device_generation;
    uint32_t width, height;   /* pixels: 1..GPU_SHARE_SIDE_MAX each */
    uint32_t from;            /* 0: the stream draws it. Else whose picture it shows */
    uint32_t from_texture_id; /* shown: the handle that stream drew it under; else 0 */
    uint32_t from_texture_generation;
    uint32_t pad;
};
/* The textures a stream draws for others at once: a canvas and the one
 * that takes its place when its size changes, twice over. Each is three
 * textures of its size in the service, the two streams' and what passes
 * the picture between them, 8 bytes a pixel. */
#define GPU_SHARES_MAX 4u
/* A side of a shared texture at most: the largest side of a texture a
 * WebGPU device has by default. */
#define GPU_SHARE_SIDE_MAX 8192u
struct gpu_present {
    uint32_t texture_id; /* a texture the stream draws for another, by its handle's id */
    uint32_t pad;
};

/* The handles the stream's client reserved for the objects both sides
 * have to agree on before any command names them: its instance, under
 * which the service injects its own into the stream's server, and the
 * surface, or id 0 for a stream that asks for none. */
struct gpu_open {
    uint32_t instance_id;
    uint32_t instance_generation;
    uint32_t surface_id;
    uint32_t surface_generation;
};

/* The surface a stream was given under the handle it named: the window's,
 * which one stream has at a time, the first that asks. Its size, the
 * screen's scale, the screen's period, the time from tick to tick, its
 * sleep flag, supported presentation modes and current EDR headroom. All zero
 * when the stream asked for none, when there is no window, or when
 * another stream has it: the handle then names nothing.
 *
 * width and height are in the screen's own pixels: the pixels of the
 * glass that the window's picture covers, which change with the window
 * (GPU_SURFACE). A surface configured at that size is shown as it is, a
 * pixel of the client's on a pixel of the screen. A client may configure
 * the surface at any other size, and its frames are then scaled to the
 * window by the host, how is the host's business: a client that wants a
 * pixel of its picture to be a whole number of the screen's, the same
 * for every pixel, configures at the size it is told and draws its
 * picture at that number itself.
 *
 * scale is how many of those pixels the host's own unit of length takes,
 * along each axis: a whole number, 1 or more. On a Mac the unit is the
 * point, in which macOS sizes its windows and their text: 2 pixels on a
 * MacBook's display, 1 on a screen of a hundred pixels an inch. A client
 * that draws scale pixels to a unit of its own has its picture the size
 * the host's programs have theirs. The surface's size in points is not
 * said: it is width and height divided by scale, which they need not be
 * multiples of, and a surface configured at that has a quarter of the
 * pixels to fill on a screen of scale 2, each scaled by the host.
 *
 * The display sleeps while nothing of the surface is shown. On the Mac
 * that is what vzrun's window says of itself: it is minimized, ordered
 * out or wholly covered, or, by macOS's word for that state, on another
 * desktop or under a screen that is off or locked (docs/m7.md 6 has
 * which of these were tried). What is drawn then is seen by nobody, and
 * the service says no tick for the stream until a GPU_SURFACE says that the
 * display is awake. A client stops drawing when it is told and draws its
 * picture anew when the display wakes; one that draws on is not refused.
 *
 * A client asks for a tick again when it is told that the display is
 * awake. A tick it asked for before the sleep and that has not come
 * stays asked for and comes at the first tick after the wake, so that
 * asking again is then the same ask. But a tick may still arrive after
 * the frame that says the sleep, when the service had said it before:
 * that one has answered the ask, the client draws nothing for it, and
 * without a new ask no further tick comes. A frame that says the sleep
 * and a new size says the size for the wake: the client configures the
 * surface when the display is awake, since the tick it waits for after a
 * configure does not come before. The host capture bit is fixed for the life of the
 * surface. The other bits of flags are 0, and a
 * client ignores them. */
#define GPU_SURFACE_ASLEEP       1u /* the display sleeps */
#define GPU_SURFACE_HOST_CAPTURE 2u /* the host supplies inspector pictures on request */
/* SurfaceConfigure selects the advertised mode in its format field. The
 * host installs the corresponding color space before giving out drawables. */
#define GPU_MODE_SDR_SRGB      1u /* BGRA8Unorm, display-encoded sRGB, SDR */
#define GPU_MODE_EDR_LINEAR_P3 2u /* RGBA16Float, extended linear Display P3, EDR */
#define GPU_MODE_EDR_P3        4u /* RGBA16Float, encoded extended Display P3, EDR */
/* Garden's SurfaceConfigure-only tag. The host substitutes RGBA16Float
 * before calling Dawn. Textures, views and pipelines use the real format. */
#define GPU_SURFACE_FORMAT_EDR_P3 0x47440001u
struct gpu_surface {
    uint32_t width; /* in the screen's pixels, as height is */
    uint32_t height;
    uint32_t period_ns;
    uint32_t flags; /* GPU_SURFACE_* */
    uint32_t scale; /* the screen's pixels to the host's unit of length, a point on a Mac */
    uint32_t modes; /* bit set of GPU_MODE_*; zero without a surface */
    float headroom; /* current screen maximum relative to SDR white (1.0), zero without a surface */
};

/* A tick of the screen. tick is the screen's refreshes since the service
 * started counting, so that a client sees how many went by between two
 * ticks it asked for: the number never goes back and grows by one or
 * more from a tick to the next.
 *
 * flags has GPU_VSYNC_DRAWABLE when a drawable is there for the frame
 * the stream draws next: the stream has the surface, has configured it,
 * and the texture it next asks the surface for is one. Without the flag
 * there is none: a frame drawn now is given an error texture and Dawn
 * refuses it, with an error each for the texture's view, the pass's
 * command buffer and the present. So a client that draws on the surface
 * draws when a tick has the flag, and at a tick without it draws nothing
 * and asks for a tick again. For the stream that has the surface,
 * configured, the service says a tick when the drawable is there. It says one
 * without in two cases: when no drawable has come by the second refresh
 * after, so that a host that hands out none leaves no client waiting (a
 * window that is being resized is such a host for a moment); and at
 * once, when the drawable that came is of a configuration the surface
 * no longer has, as one asked for before a configure and handed over
 * after it, which the service lets go as it says the tick. A stream that has
 * no surface, or has not configured it, is told the screen's refreshes
 * and never the flag.
 *
 * The flag says what is so as the service says the tick, having served every
 * frame of the client's that had reached it. It holds for the client's
 * next frame, unless the client configures the surface before it, which
 * takes the drawable away with the configuration it was of. So after a
 * configure a client asks for a tick: one it had asked for before may
 * have been said before the configure was served, and says nothing of
 * the surface as it is configured now. The other bits of flags are 0,
 * and a client ignores them.
 *
 * presents is how many presents of the surface the service had served for the
 * stream as it said the tick, counted from the stream's open, modulo
 * 2^32, and 0 for a stream that has no surface. Every present command
 * the stream sent counts, whatever became of its frame: one drawn on no
 * drawable, which Dawn refuses, as one that reached the screen. A client
 * may draw a
 * frame after it asked for a tick and before the tick has come, as one
 * that draws when input comes does. The tick may then have been said
 * before the service had that frame, or between its texture and its present,
 * and the flag is of the drawable that frame is drawn on: nothing says
 * that another is there for the frame after it. So a client counts the
 * presents it sends, every one, and a tick whose presents is not that
 * count says
 * nothing of a drawable: the client draws nothing at it and asks for a
 * tick again, which is said after the frame. A tick asked for after a
 * present is said after the service served that present, so it says the
 * client's count: a client told another then does not count what the
 * service counts, and has no tick to wait for. */
#define GPU_VSYNC_DRAWABLE 1u /* a drawable is there for the stream's next frame */
struct gpu_vsync {
    uint64_t tick;
    uint32_t flags;    /* GPU_VSYNC_* */
    uint32_t presents; /* the stream's presents of the surface served so far */
};

struct gpu_gone {
    uint32_t reason;
    uint32_t pad;
};
#define GPU_GONE_NO_SERVICE 1 /* no wire server for the stream                        */
#define GPU_GONE_PROTOCOL   2 /* a frame or an index that is not one. With stream 0    */
                              /* the ring is dead; else only that stream is over       */
#define GPU_GONE_WIRE 3       /* the stream's wire server refused its bytes: the       */
                              /* stream is over, and the others go on                  */
#define GPU_GONE_NO_STREAM 4  /* a GPU_WIRE for a stream that is not open              */

/* The streams the service serves at once, and the clients a gpu cell has over a
 * desktop: a client has a place in the gpu cell's table, whatever its cell's
 * index is, its stream is the place plus one, and a close echo frees the place
 * (src/sys/gpu.g). 8: a stream is a wire server of Dawn's in the service and two
 * queues of GPU_QUEUE that the gpu cell makes, so eight are 32 MiB, a
 * seventh of its slot's share of memory on a machine of 2 GiB (cell/sys.h,
 * SYS_MEMORY_SIZE_MAX). */
#define GPU_STREAMS_MAX 8u

/* GPU boot flags: wait for a replacement desktop client between streams.
 * Init marks its final GONE when the compositor ends normally. */
#define GPU_BOOT_DESKTOP 1u
#define GPU_GONE_FINAL   1u

/* The part that is the host's: its service is outside the kernel that the
 * ring's memory is in, vzrun outside the virtual machine and the page
 * outside the kernel in its tab, so Bedrock has to tell it where that memory
 * is, each in the way it can take it.
 *
 * What Bedrock and vzrun say to each other about the ring, on the ring port,
 * which Bedrock holds and no cell does (docs/m7.md 3): the GPU port's bytes
 * are the cell's to write too, so vzrun parses none of them. Bedrock's
 * GPU_RING_SETUP, once it has made the ring: where the ring's pieces are
 * in the guest's physical memory. Bedrock's GPU_RING_RELEASE, before it
 * executes itself, and vzrun's GPU_RING_RELEASED in answer, once it has
 * ended the ring's streams and touches its pages no more: the next life's
 * pool is on the same memory, and makes a ring of its own. */
#define GPU_RING_SETUP    1u
#define GPU_RING_RELEASE  2u
#define GPU_RING_RELEASED 3u
/* Bedrock's in place of GPU_RING_SETUP on a host that takes the ring as an
 * export of a file's pages (unkernel's kwshm; host/web): the
 * ring is the export address[0] names, its pieces one after another. */
#define GPU_RING_EXPORT 4u
struct gpu_control {
    uint32_t magic;               /* GPU_MAGIC */
    uint32_t kind;                /* GPU_RING_SETUP, _EXPORT, _RELEASE, _RELEASED */
    uint64_t address[GPU_PIECES]; /* GPU_RING_SETUP's: each piece's, guest-physical; */
                                  /* GPU_RING_EXPORT's: [0] the export's id; else 0  */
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

/* Writes a frame at head into a queue whose reader has taken up to tail:
 * the head after it, or head itself when there is no room for it now, or
 * when the frame is too large or tail is not an index a reader makes
 * (*bad then 1, else 0). No index is read or written in shared memory. */
static inline uint32_t gpu_frame_write(
    uint8_t*                q,
    uint32_t                head,
    uint32_t                tail,
    const struct gpu_frame* f,
    const void*             payload,
    int*                    bad) {
    uint32_t used = head - tail;
    *bad = f->size > GPU_FRAME_MAX || used > GPU_QUEUE || used % 8 != 0;
    if (*bad) {
        return head;
    }
    uint32_t n = gpu_frame_bytes(f->size);
    if (GPU_QUEUE - used < n) {
        return head;
    }
    uint64_t zero = 0;
    gpu_copy_in(q, head, f, sizeof *f);
    gpu_copy_in(q, head + (uint32_t)sizeof *f, payload, f->size);
    gpu_copy_in(q, head + (uint32_t)sizeof *f + f->size, &zero, n - (uint32_t)sizeof *f - f->size);
    return head + n;
}

/* Reads the frame at tail of a queue written up to head, its payload into
 * at most max bytes: the tail after it, or tail itself when the queue is
 * empty, or when head or the frame is not one a writer makes (*bad then
 * 1, else 0). The header is copied out once and judged from the copy,
 * since the writer may change the queue's bytes at any time. */
static inline uint32_t gpu_frame_read(
    const uint8_t*    q,
    uint32_t          tail,
    uint32_t          head,
    struct gpu_frame* f,
    void*             payload,
    uint32_t          max,
    int*              bad) {
    uint32_t used = head - tail;
    *bad = used > GPU_QUEUE || used % 8 != 0;
    if (*bad || used == 0) {
        return tail;
    }
    gpu_copy_out(q, tail, f, sizeof *f); /* used is a multiple of 8, so a header is there */
    *bad = f->size > GPU_FRAME_MAX || f->size > max || gpu_frame_bytes(f->size) > used;
    if (*bad) {
        return tail;
    }
    gpu_copy_out(q, tail + (uint32_t)sizeof *f, payload, f->size);
    return tail + gpu_frame_bytes(f->size);
}

/* Puts a frame into a queue of the ring: 1, or 0 when the queue has no
 * room for it now, or GPU_BAD when the reader's index is not one or the
 * frame is too large. The writer's side only. */
static inline int gpu_put(
    uint8_t* q, struct gpu_queue* i, const struct gpu_frame* f, const void* payload) {
    int      bad;
    uint32_t head = i->head; /* ours */
    uint32_t next = gpu_frame_write(q, head, gpu_load(&i->tail), f, payload, &bad);
    if (bad) {
        return GPU_BAD;
    }
    if (next == head) {
        return 0;
    }
    __atomic_store_n(&i->head, next, __ATOMIC_SEQ_CST);
    return 1;
}

/* After a put: whether the reader sleeps and is to be knocked. */
static inline int gpu_knock(struct gpu_queue* i) {
    return __atomic_exchange_n(&i->asleep, 0, __ATOMIC_SEQ_CST) != 0;
}

/* Takes a frame from a queue of the ring, its payload into at most max
 * bytes: 1, or 0 when the queue is empty, or GPU_BAD when the writer's
 * index or the frame is not one. The reader's side only. */
static inline int gpu_get(
    const uint8_t* q, struct gpu_queue* i, struct gpu_frame* f, void* payload, uint32_t max) {
    int      bad;
    uint32_t tail = i->tail; /* ours */
    uint32_t next = gpu_frame_read(q, tail, gpu_load(&i->head), f, payload, max, &bad);
    if (bad) {
        return GPU_BAD;
    }
    if (next == tail) {
        return 0;
    }
    __atomic_store_n(&i->tail, next, __ATOMIC_SEQ_CST);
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

/* ---- A client and the gpu cell (docs/m7.md 4) ------------------------------
 *
 * The gpu cell holds the ring and relays. A client of it holds a Channel
 * to it, of depth 0, and never sees the ring. Each of the two has a queue
 * of its own, a Memory object of GPU_QUEUE bytes that it alone writes,
 * since an object has one writer (docs/mailbox.md 5), and reads the
 * other's. The gpu cell makes both, so that their size is its own and not
 * a client's word: the client asks with a GPU_NOTE_QUEUE, and the answer
 * is one with two capabilities, the client's stream number and the Dawn
 * behind the ring, or a GPU_NOTE_REFUSED. Frames are the ones above. A
 * client sends GPU_OPEN once and then GPU_WIRE, GPU_VSYNC, GPU_SHARE
 * and GPU_PRESENT; the stream field of what it sends is ignored, and
 * the gpu cell writes the client's number in its place, as it writes a
 * stream's number for the name in a GPU_SHARE's from. It is sent the
 * GPU_OPEN that answers its own, GPU_WIRE, GPU_VSYNC, GPU_SURFACE when
 * it has the surface, GPU_PRESENT when it shows a texture, and, at most
 * once, GPU_GONE, after which nothing more of its is taken.
 *
 * No index lives in that memory. A side says how far it has written its
 * own queue, and how far it has read the other's, in a GPU_NOTE_MOVED on
 * the Channel: head and tail are free-running byte counts, as the ring's,
 * and a writer never writes past the last tail it was told plus
 * GPU_QUEUE. The message is the synchronization: what was written before
 * a send is there for whoever takes the message. So a client needs no
 * atomic operation.
 *
 * A note says where things stand, not what changed. A side sends one when
 * its head has moved, with its tail as it is then; and for its tail alone
 * once it has read GPU_NOTE_TAIL bytes it has not told, which is before a
 * writer can be waiting for room: a writer that has no room for a frame
 * has more than GPU_NOTE_TAIL bytes in the queue that it believes unread.
 * A side has at most one note under way: a send that returns a seq is
 * pending, the receiver's completion queue being full, and the next note
 * waits for its SYS_EVENT_TAKEN and then says where things stand by then.
 * So notes never fill the Channel, and nothing is lost by the ones not
 * sent.
 *
 * A side that waits for room in its own queue goes on taking what the
 * other sends it. The gpu cell does; a client that does not keeps the
 * frames behind the one it has no room for waiting in the ring, the
 * other clients' among them.
 *
 * A note has a slot for each capability one can carry, as a client in
 * the app language reads a message: its type has the handles at fixed
 * offsets, each an opt, a tag byte and the handle's word, and the
 * message's capabilities fill the slots whose tag is 1, in order
 * (docs/lang.md 3). So a note says in its slots what came with it: both
 * tags 1 on the answer to GPU_NOTE_QUEUE, which has the two
 * capabilities, the first alone on a GPU_NOTE_MINT, which has one, and 0
 * on every other note, either way, which has none.
 * The sender writes 0 into a slot's other bytes; the receiver takes the
 * capabilities from the message, never the handle's word, and a note
 * whose tags do not say what came with it is no note.
 *
 * A client that init named may vouch for another cell, which init did
 * not name to the gpu cell: the compositor does for a client of its own
 * that asks (std.scene.MsgGpu). It sends a GPU_NOTE_MINT with
 * the SEND end of a Channel on which the other cell waits. The gpu cell
 * makes a Channel for requests and another for replies, assigns a stream,
 * and sends the client's SEND and RECV handles in a struct gpu_grant on
 * the Channel the note brought. The voucher never holds the stream.
 * With no room for the stream or Channels the grant says so and
 * carries nothing. The asker hears no answer. From then on the other
 * cell is a client as any: it asks for its queues and opens its stream.
 * Its stream ends when it closes its end, and its place is free once the
 * host has echoed the close. It cannot vouch for another: a GPU_NOTE_MINT
 * of its own is no note. The last free place is never given at a
 * client's word: it is kept for a client init names, as a desktop's next
 * compositor is while the last one's place still closes. So the streams
 * one cell can have made are the places that are free but one,
 * GPU_STREAMS_MAX less the clients there are and less that one, and it
 * is the voucher's to say who gets one and how many.
 *
 * The note's stream field is the voucher's name for the new stream, a
 * number of its choosing that is not 0. By it the voucher shows what
 * the other cell draws (GPU_SHARE), and it is the one authority there
 * is over a shared texture: no client shows a texture of a stream it
 * did not vouch for, a stream made with the name 0 is shown by nobody,
 * and once the voucher is gone so are its names. Of two streams a
 * voucher gave one name, the name is the one in the lower place. */
#define GPU_NOTE_QUEUE 1   /* from a client: its queues, please. From the gpu cell,   */
                           /* with two capabilities: the client's queue, READ and    */
                           /* WRITE, and the gpu cell's, READ; stream is its number,  */
                           /* head is GPU_DAWN, which a client of another refuses     */
#define GPU_NOTE_MOVED 2   /* head: my queue is written up to here; tail: yours is     */
                           /* read up to here                                          */
#define GPU_NOTE_REFUSED 3 /* from the gpu cell, in place of the queues, or to a    */
                           /* client that sent what is no note before it had them: */
                           /* no stream; head is the GPU_GONE_* reason             */
#define GPU_NOTE_MINT 4    /* from a client init named, with one capability, the   */
                           /* SEND end of a Channel: a stream for the cell that     */
                           /* waits on it, answered there with a struct gpu_grant;  */
                           /* stream is the client's name for it, which a GPU_SHARE */
                           /* of the client's says in from, or 0 for none           */
struct gpu_slot {          /* a capability's place in a note: an opt of a handle */
    uint8_t  tag;          /* 1: the message has the capability for this slot   */
    uint8_t  pad[7];
    uint64_t handle; /* 0 from a sender; a receiver in the language finds its handle here */
};
struct gpu_note {
    uint32_t        kind;
    uint32_t        head;
    uint32_t        tail;
    uint32_t        stream;
    struct gpu_slot mine;   /* the answer to GPU_NOTE_QUEUE: the client's queue */
    struct gpu_slot theirs; /* and the gpu cell's */
};
#define GPU_NOTE_TAIL (GPU_QUEUE / 4)

/* The answer to a GPU_NOTE_MINT, on the Channel the note brought: SEND
 * for requests and RECV for replies, both tags 1, or the GPU_GONE_* reason there is no
 * stream, and nothing. */
struct gpu_grant {
    uint32_t        reason;
    uint32_t        pad;
    struct gpu_slot send;
    struct gpu_slot recv;
};

/* The capabilities a note's slots say it carries, 0, 1 in the first slot
 * or 2, or -1 for slots that say anything else: a receiver takes a note
 * for one only when this is the number of capabilities that came with it
 * and the number its kind has. */
static inline int gpu_note_slots(const struct gpu_note* n) {
    if (n->mine.tag > 1 || n->theirs.tag > n->mine.tag) {
        return -1;
    }
    return n->mine.tag + n->theirs.tag;
}

_Static_assert(sizeof(struct gpu_queue) == 192, "three cache lines");
_Static_assert(sizeof(struct gpu_open) == 16, "two handles");
_Static_assert(sizeof(struct gpu_surface) == 28, "the surface, its modes and current headroom");
_Static_assert(sizeof(struct gpu_vsync) == 16, "a count, flags and the presents");
_Static_assert(sizeof(struct gpu_share) == 40, "two handles, a size, and whose picture");
_Static_assert(sizeof(struct gpu_present) == 8, "a texture's id");
_Static_assert(sizeof(struct gpu_slot) == 16, "a tag, its padding and a handle's word");
_Static_assert(sizeof(struct gpu_note) == 48, "four words and two slots");
_Static_assert(
    sizeof(struct gpu_grant) == 40 && __builtin_offsetof(struct gpu_grant, send) == 8
        && __builtin_offsetof(struct gpu_grant, recv) == 24,
    "a grant's slots where the language's layout of two opt handles after two words has them");
_Static_assert(
    __builtin_offsetof(struct gpu_note, mine) == 16
        && __builtin_offsetof(struct gpu_note, theirs) == 32,
    "the slots where the language's layout of two opt handles after four words has them");
_Static_assert(
    GPU_NOTE_TAIL <= GPU_QUEUE - 8 - GPU_FRAME_MAX,
    "a writer without room for the largest frame has GPU_NOTE_TAIL bytes untold");
_Static_assert(sizeof(struct gpu_ring) == 448, "the hello and two queues' indices");
_Static_assert(sizeof(struct gpu_gone) == 8, "a reason and its padding");
_Static_assert(sizeof(struct gpu_control) == 32, "a magic, a kind and three addresses");
_Static_assert(sizeof(struct gpu_hello) == 64, "one cache line");
_Static_assert(sizeof(struct gpu_frame) == 8, "a frame's header is 8 bytes");
_Static_assert((GPU_QUEUE & (GPU_QUEUE - 1)) == 0, "a queue's size is a power of two");
_Static_assert(8 + GPU_FRAME_MAX <= GPU_QUEUE, "the largest frame fits a queue");

#endif /* CELL_GPU_H */
