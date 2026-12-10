// host/macos/dawn.h: what Swift calls of host/macos/dawn.cc, Dawn inside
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
// (garden_gpu_surface_size), the screen's period and headroom, and two things to
// call on the ring's thread: shown, when a stream takes the surface (1)
// and when it is free again (0); and wanted, when the stream that has the
// surface, configured, may have no drawable waiting for its next frame:
// garden_gpu_drawable_request says whether.
// Without this call there is no surface and no tick.
void garden_gpu_display(
    void*    layer,
    uint32_t width,
    uint32_t height,
    uint32_t scale,
    uint32_t period_ns,
    float    headroom,
    void (*shown)(int),
    void (*wanted)(void));
// For Swift, on any thread: the configuration that wants a drawable, or
// zero when unconfigured or a drawable is already waiting.
uint64_t garden_gpu_drawable_request(void);
// Hand over the retained CAMetalDrawable from that request. Returns 1
// when kept for the next frame. A late or redundant drawable is released.
int garden_gpu_drawable(uint64_t request, void* drawable);
// A tick's answer for a stream, on the ring's thread: 1 when the stream
// has the surface, configured, and a drawable of that configuration is
// there for the texture it next asks the surface for, else 0
// (cell/gpu.h, GPU_VSYNC_DRAWABLE). A drawable of another configuration
// that waited is released here, and with the answer 0 a drawable is said
// to be wanted. Asked as the tick is told and at no other time: with the
// answer 1 the time is kept, for how long the stream's frame then takes
// to its present, which is said when the stream ends.
int garden_gpu_drawable_ready(uint32_t stream);
// A tick's count of presents for a stream, on the ring's thread: how many
// presents of the surface were served for it, whatever became of each
// frame, modulo 2^32, and 0 for a stream that does not have the surface
// (cell/gpu.h, struct gpu_vsync).
uint32_t garden_gpu_presents(uint32_t stream);
// On the ring's thread: the stream that has the surface, or 0.
uint32_t garden_gpu_surface_stream(void);
// The surface's size, in the screen's pixels, and the screen's pixels to
// a point (cell/gpu.h, struct gpu_surface), for Swift on vzrun's main
// thread when they have changed and settled: what a stream that takes
// the surface is answered from then on, and what the stream that has it
// is told (gpuring_surface_news).
void garden_gpu_surface_size(uint32_t width, uint32_t height, uint32_t scale);
// Current EDR headroom of the window's screen. Returns 1 when it changed.
int garden_gpu_surface_headroom(float headroom);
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
// GPU_SHARE (cell/gpu.h): an ordinary texture of the stream's device
// under the handle its client reserved, which the stream draws for
// another stream to show (from 0) or which shows what another draws.
// 0, or the GPU_GONE_* reason: NO_STREAM for a stream that is not open,
// WIRE for a device that is not the stream's or a handle its server
// does not take, which ends the stream.
struct gpu_share;
int garden_gpu_share(uint32_t stream, const struct gpu_share* share);
// GPU_PRESENT: the picture in the texture the stream draws for another,
// under the id, is passed to the textures that show it and kept for one
// that comes to. Nothing when the stream draws no such texture. 0, or
// NO_STREAM.
int garden_gpu_present(uint32_t stream, uint32_t texture_id);
// After garden_gpu_events: a stream that shows a texture which has a new
// picture since the stream was last named here, or 0 when there is none
// left. The copy into its texture is submitted by then.
uint32_t garden_gpu_presented(void);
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

#ifdef __cplusplus
}
#endif

#endif
