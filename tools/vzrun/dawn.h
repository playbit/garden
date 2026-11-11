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
// and Dawn calls nothing back on another.
//
// What a stream's server writes goes out through emit, whole commands as
// one frame's payload, at most GPU_FRAME_MAX bytes: 0, or not 0 when the
// ring can take no more, after which the stream writes nothing.
typedef int (*garden_gpu_emit)(void* ctx, uint32_t stream, const void* bytes, uint32_t size);
// The window's surface, for Swift, once, before the ring is served: a
// CAMetalLayer that Dawn owns from the first stream that asks for a
// surface, its size in pixels, the screen's period, and what to call, on
// the ring's thread, when a stream takes the surface (1) and when it is
// free again (0). Without this call there is no surface and no tick.
void garden_gpu_display(
    void* layer, uint32_t width, uint32_t height, uint32_t period_ns, void (*shown)(int));
// The drawable for the surface's next frame, for Swift, on the main
// thread, at each call of the surface layer's display link: a
// CAMetalDrawable, retained for this call to keep or release. The stream
// that has the surface draws its next frame on the latest one given; one
// that was not drawn on is released when the next comes.
void garden_gpu_drawable(void* drawable);
// GPU_OPEN: a server for the stream, with the instance under the handle
// its client reserved, and with the window's surface under surface_id
// when that is not 0, there is a window, and no other stream has it;
// surface[0..2] are then its width, height and the screen's period, else
// zeros. 0, or the GPU_GONE_* reason: NO_SERVICE when the stream's number
// is not one or Dawn gave no instance or no surface, PROTOCOL for a stream
// that is open, which ends it, WIRE for a handle the server refused.
int garden_gpu_open(
    uint32_t        stream,
    uint32_t        instance_id,
    uint32_t        instance_generation,
    uint32_t        surface_id,
    uint32_t        surface_generation,
    garden_gpu_emit emit,
    void*           ctx,
    uint32_t        surface[3]);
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
// Dawn's events, once: every device's tick, the callbacks that are due
// written to their streams, and every stream's bytes out.
void garden_gpu_events(void);

// Makes a Dawn instance on Metal, or on the Null backend when null_backend
// is nonzero, puts a wire server over it and drives it with Dawn's own wire
// client through two buffers: adapter and device, a shader compiled from
// WGSL, a compute pass over a million numbers, the result read back. Prints
// what it did and how long it took. With trace_path, the bytes sent to the
// server are written there, each flush after its length. 0 when all of it
// worked. With layer, a CAMetalLayer, the job is another, on Metal: a
// surface made from the layer and injected into the server, configured by
// the client, and four frames of a moving gradient drawn on it and
// presented; the trace then holds the bytes of a cell that draws.
int garden_dawn_selftest(int null_backend, const char* trace_path, void* layer);

// Between the two files of the self-test, not for Swift: the client's half,
// given the instance the wire reserved and a function that turns both
// sides once (0 when a side refused the other's bytes). 1 when it worked.
struct WGPUInstanceImpl;
struct WGPUSurfaceImpl;
int garden_dawn_client_test(
    struct WGPUInstanceImpl* instance, int (*pump)(void*), void* ctx, int null_backend);
// The same for the surface's job: the instance and the surface the wire
// reserved, the surface's size in pixels.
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
