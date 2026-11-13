// tools/vzrun/dawn.h: what Swift calls of tools/vzrun/dawn.cc, Dawn inside
// vzrun (docs/m7.md 2).
#ifndef VZRUN_DAWN_H
#define VZRUN_DAWN_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// The streams of the GPU ring (docs/m7.md 6; cell/gpu.h), for gpuring.c,
// not for Swift. A stream is a wire server of its own over the one native
// instance, which is made when the first stream opens. All but
// garden_gpu_display are called on the one thread that serves the ring,
// and Dawn calls nothing of the streams' back on another thread but
// done.
//
// What a stream's server writes goes out through emit, whole commands as
// one frame's payload, at most GPU_FRAME_MAX bytes: 0, or not 0 when the
// ring can take no more, after which the stream writes nothing.
typedef int (*garden_gpu_emit)(void* ctx, uint32_t stream, const void* bytes, uint32_t size);
// What wakes the ring's thread when work is done: the one call from
// another thread, a thread of Metal's, which says only that a look at
// Dawn's events is due (garden_gpu_events). Dawn calls it on the ring's
// thread too, inside a call of the shim's, when the work was done
// already or its device is gone.
typedef void (*garden_gpu_done)(void);
// The window's surface, for Swift, once, before the ring is served: a
// CAMetalLayer that Dawn owns from the first stream that asks for a
// surface, its size and the screen's scale as they are then
// (garden_gpu_surface_size), the screen's period, and two things to
// call on the ring's thread: shown, when a stream takes the surface (1)
// and when it is free again (0); and wanted, when the stream that has the
// surface, configured, may have no drawable waiting for its next frame:
// garden_gpu_drawable_state says whether.
// Without this call there is no surface and no tick.
void garden_gpu_display(
    void*    layer,
    uint32_t width,
    uint32_t height,
    uint32_t scale,
    uint32_t period_ns,
    void (*shown)(int),
    void (*wanted)(void));
// A drawable for the surface's next frame, for Swift, from the thread
// that asked the layer for it: a CAMetalDrawable, retained for this call
// to keep or release. The stream that has the surface draws its next
// frame on it. It is kept when none waits, until that frame or until the
// surface is configured anew, and released at once when one waits.
void garden_gpu_drawable(void* drawable);
// For Swift, on any thread: 0 while no stream has the surface configured,
// 1 while one has and no drawable waits for its next frame, 2 while one
// waits.
int garden_gpu_drawable_state(void);
// A tick's answer for a stream, on the ring's thread: 1 when the stream
// has the surface, configured, and a drawable of that configuration is
// there for the texture it next asks the surface for, else 0
// (cell/gpu.h, GPU_VSYNC_DRAWABLE). A drawable of another configuration
// that waited is released here, and with the answer 0 a drawable is said
// to be wanted.
int garden_gpu_drawable_ready(uint32_t stream);
// On the ring's thread: the stream that has the surface, or 0.
uint32_t garden_gpu_surface_stream(void);
// The surface's size, in the screen's pixels, and the screen's pixels to
// a point (cell/gpu.h, struct gpu_surface), for Swift on vzrun's main
// thread when they have changed and settled: what a stream that takes
// the surface is answered from then on, and what the stream that has it
// is told (gpuring_surface_news).
void garden_gpu_surface_size(uint32_t width, uint32_t height, uint32_t scale);
// Whether the display sleeps, for Swift on vzrun's main thread when the
// window stops being shown or is shown again: what a stream that takes
// the surface is answered, and what the stream that has it is told
// (gpuring_surface_news).
void garden_gpu_surface_asleep(int asleep);
// On the ring's thread: the surface as it is now into *surface, as a
// stream is told it (cell/gpu.h), and the stream that has the surface,
// or 0.
struct gpu_surface;
uint32_t garden_gpu_surface_now(struct gpu_surface* surface);
// GPU_OPEN: a server for the stream, with the instance under the handle
// its client reserved, and with the window's surface under surface_id
// when that is not 0, there is a window, and no other stream has it;
// *surface is then the surface as it is now, else zeros. done is called
// when work the stream put on a queue is done. 0, or the
// GPU_GONE_* reason: NO_SERVICE when the stream's number is not one or
// Dawn gave no instance or no surface, PROTOCOL for a stream that is
// open, which ends it, WIRE for a handle the server refused.
int garden_gpu_open(
    uint32_t            stream,
    uint32_t            instance_id,
    uint32_t            instance_generation,
    uint32_t            surface_id,
    uint32_t            surface_generation,
    garden_gpu_emit     emit,
    void*               ctx,
    garden_gpu_done     done,
    struct gpu_surface* surface);
// GPU_VSYNC: may this stream be told of the screen's ticks? 0, or the
// GPU_GONE_* reason: NO_STREAM for a stream that is not open, NO_SERVICE
// when there is no screen, which ends the stream.
int garden_gpu_vsync(uint32_t stream);
// GPU_WIRE: the bytes to the stream's server, at an address aligned to 8.
// 0, or the GPU_GONE_* reason: NO_STREAM for a stream that is not open,
// WIRE when the server refused the bytes, which ends the stream.
int garden_gpu_wire(uint32_t stream, const void* bytes, uint32_t size);
// GPU_CLOSE: the stream's server and every object it held go. Nothing for
// a stream that is not open.
void garden_gpu_close(uint32_t stream);
// wgpu=null, for Swift, before the ring is served: every stream's
// adapter is the Null backend's, whatever its client asks for
// (docs/m7.md 6). The Null backend validates every command and answers
// every request as the others do, and runs nothing and keeps no
// contents: what a client gets back is not what it drew or computed.
void garden_gpu_null(void);
// Dawn's events, once: every device's tick, the callbacks that are due
// written to their streams, and every stream's bytes out. 1 when Dawn
// says more work is under way, whose end no frame will announce, so that
// the caller looks again by itself, at done or after a while; 0 when
// there is none.
int garden_gpu_events(void);

// Makes a Dawn instance on Metal, puts a wire server over it and drives it
// with Dawn's own wire client through two buffers: adapter and device, a
// surface made from layer, a CAMetalLayer, and injected into the server,
// configured by the client, four frames of a moving gradient drawn on it
// and presented, and a row of a fifth read back and checked. Prints what
// it did and how long it took. With trace_path, the bytes sent to the
// server are written there, each flush after its length: the bytes of a
// cell that draws. 0 when all of it worked; a null layer fails.
int garden_dawn_selftest(const char* trace_path, void* layer);

// Between the two files of the self-test, not for Swift: the client's half,
// given the instance and the surface the wire reserved, the surface's size
// in pixels and a function that turns both sides once (0 when a side
// refused the other's bytes). 1 when it worked.
struct WGPUInstanceImpl;
struct WGPUSurfaceImpl;
int garden_dawn_surface_test(
    struct WGPUInstanceImpl* instance,
    struct WGPUSurfaceImpl*  surface,
    uint32_t                 width,
    uint32_t                 height,
    int (*pump)(void*),
    void* ctx);

#ifdef __cplusplus
}
#endif

#endif
