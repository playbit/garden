// host/macos/dawn.cc: Dawn inside vzrun (docs/m7.md 2 and 6): the native
// instance on Metal, or on Dawn's Null backend, and a wire server over it
// for each stream of the GPU ring, fed by host/macos/gpuring.c, which owns
// the ring and its thread. The client is the app language's wgpu
// (src/std/wgpu.g), in a cell.
//
// The only C++ in the repository: Dawn's wire server is a C++ class.
#include "dawn.h"

#include "cell/gpu.h"
#include "garden_dawn.h"

static_assert(GARDEN_DAWN_VERSION == GPU_DAWN,
              "the Dawn package linked is not the Dawn cell/gpu.h names in the hello");

#include <chrono>
#include <cstdio>
#include <cstring>
#include <memory>

#include <os/lock.h>

#include <CoreFoundation/CoreFoundation.h>

#include "dawn/native/DawnNative.h"
#include "dawn/wire/WireServer.h"

namespace {

double ms_since(std::chrono::steady_clock::time_point t0) {
    return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
}

}  // namespace

// A surface of the native instance's from a CAMetalLayer, which Dawn owns
// from here: it sets the layer's device, format and size when the surface
// is configured, and takes and presents its drawables.
static WGPUSurface surface_of_layer(WGPUInstance instance, void* layer) {
    WGPUSurfaceSourceMetalLayer source = WGPU_SURFACE_SOURCE_METAL_LAYER_INIT;
    source.layer = layer;
    WGPUSurfaceDescriptor desc = WGPU_SURFACE_DESCRIPTOR_INIT;
    desc.nextInChain = &source.chain;
    return dawn::native::GetProcs().instanceCreateSurface(instance, &desc);
}

// ---- The streams of the GPU ring (docs/m7.md 6; cell/gpu.h) ----------------

namespace {

// A stream's way back: what its server writes, flushed as GPU_WIRE frames.
// Dawn cuts a command larger than the buffer into chunks itself.
class Outbound : public dawn::wire::CommandSerializer {
  public:
    Outbound(uint32_t stream, garden_gpu_emit emit, void* ctx)
        : mStream(stream), mEmit(emit), mCtx(ctx) {}

    void* GetCmdSpace(size_t size) override {
        if (size > sizeof(mBuffer)) {
            return nullptr;
        }
        if (sizeof(mBuffer) - mUsed < size && !Flush()) {
            return nullptr;
        }
        void* p = mBuffer + mUsed;
        mUsed += size;
        return p;
    }

    bool Flush() override {
        size_t n = mUsed;
        mUsed = 0;
        if (n == 0 || mEmit == nullptr) {
            return true;
        }
        return mEmit(mCtx, mStream, mBuffer, static_cast<uint32_t>(n)) == 0;
    }

    size_t GetMaximumAllocationSize() const override { return sizeof(mBuffer); }

    // The stream is over: what its server still writes, as it is destroyed,
    // goes nowhere.
    void Discard() {
        mEmit = nullptr;
        mUsed = 0;
    }

  private:
    alignas(16) char mBuffer[GPU_FRAME_MAX];
    size_t           mUsed = 0;
    uint32_t         mStream;
    garden_gpu_emit  mEmit;
    void*            mCtx;
};

// The way back first, so that it is there for as long as the server is.
struct Stream {
    std::unique_ptr<Outbound>               out;
    std::unique_ptr<dawn::wire::WireServer> server;
};

// Neither has a destructor that runs at exit: vzrun ends by exit() on its
// main thread, when the guest stops, while the ring's thread may be inside
// Dawn for a stream. What Dawn holds goes with the process.
dawn::native::Instance* gInstance = nullptr;
Stream*                 gStreams = nullptr; // GPU_STREAMS_MAX of them, from the first open

// The window's surface (garden_gpu_display): the layer and what Swift said
// of it, the surface Dawn made of it at the first stream that asked, and
// the stream that has it, or 0. gSaid is the surface as Swift last said
// it, including screen headroom: vzrun's main thread writes it and the ring's reads it, under
// gSaidLock, so that a size is read with the scale it was said with.
void*              gLayer = nullptr;
os_unfair_lock     gSaidLock = OS_UNFAIR_LOCK_INIT;
struct gpu_surface gSaid;
void               (*gShown)(int) = nullptr;
WGPUSurface        gSurface = nullptr;
uint32_t           gSurfaceOwner = 0;

// The surface's drawables (docs/m7.md 6). Dawn's own way to a surface's
// texture asks the layer for its next drawable and waits when none is
// free, for most of a frame at times, on the one thread every stream is
// served on. So the streams' servers are given Dawn's calls with four of
// the surface's replaced: the texture is made of a drawable that a thread
// of vzrun's own asked the layer for and handed over (main.swift;
// deps/dawn's patch takes it), and when there is none, because the client
// asked for a frame before its drawable had come, there is no texture:
// the server gives the client an error texture, its frame is refused by
// Dawn, and nobody on this thread waited.
//
// gNext is the drawable handed over for the next frame. The thread that
// hands over puts one there only when there is none, and only the ring's
// thread takes one out: so the ring's thread may look at the one that
// waits without taking it, which a tick's answer does
// (garden_gpu_drawable_ready). gCurrent is the one the frame under way is
// drawn on, kept from the texture's making to the present, since Dawn asks
// for a drawable again each time the client asks for the same frame's
// texture. Both are retained while they are here. gConfigured names the
// current configuration, or zero while unconfigured: a drawable is asked
// of the layer only then, and gWanted is called when one may be wanted,
// which is after a configure, when a frame's texture is made, of the one
// that waited or of none, when a tick is told with none, and after a
// present.
//
// Nothing here waits for a drawable. The first comes a moment after a
// stream has configured the surface, and a client knows that it is there
// as it knows of any: by a tick that says so (cell/gpu.h,
// GPU_VSYNC_DRAWABLE).
extern "C" void wgpuSurfaceGetCurrentTextureWithMtlDrawable(WGPUSurface surface,
                                                            WGPUSurfaceTexture* surfaceTexture,
                                                            void* mtlDrawable);
// In main.swift: is the drawable one of the layer as it is configured now?
extern "C" int garden_drawable_fits(void* layer, void* drawable);
// Match Core Animation's interpretation to the pixel format installed by Dawn.
extern "C" int garden_surface_color(void* layer, int after_configure);
// In main.swift: Dawn has presented the drawable, now, for the time it
// takes from here to the glass.
extern "C" void garden_drawable_presented(void* drawable);

void*         gNext = nullptr;
void*         gCurrent = nullptr;
// The ring thread issues a new serial for each successful configuration.
// The lock orders cancellation with handover, never with nextDrawable().
os_unfair_lock gHandoffLock = OS_UNFAIR_LOCK_INIT;
uint64_t       gLastConfiguration;
uint64_t       gConfigured;
void          (*gWanted)(void) = nullptr;
DawnProcTable gProcs; // Dawn native's, with the surface's four calls replaced
// What the stream that has the surface did with it, said when it ends:
// drawables handed over, frames begun on one, and frames asked for with
// none there, which Dawn refused.
uint64_t gHanded, gDrawn, gRefused;
// The presents of that stream that were served, which a tick says
// (cell/gpu.h, struct gpu_vsync): a client that has presented more has a
// frame on its way that the tick's flag is not after. Every present of
// the surface counts, a refused frame's too, as the client counts its
// own. On the ring's thread, and modulo 2^32 as the frame says it.
uint32_t gPresents;

// Two numbers of that stream's frames, said with the rest (docs/m7.md 8,
// acceptance 10). How long after the tick that said its drawable a frame
// was presented by Dawn: the tick's way to the client, whatever the
// client waited for before it drew (the compositor draws when something
// changes, which for a client of its own that draws a frame for each it
// hears of is that client's turn, and for input is when the input came),
// its drawing, the frame's way here and Dawn's work on it. So it says
// whether what a refresh is spent on fits in one, and is a frame's own
// cost only for a frame drawn at its tick. And how many bytes of the
// ring the stream's frames were since the frame before, each GPU_WIRE
// frame with its header: the frame's commands, and with them whatever
// else the stream sent, a texture's bytes or, before the first frame,
// what set the device up. Both are of the stream's whole life: a run of
// several workloads has them in one line. gTickAt is when the last tick
// that said a drawable was told, and 0 once a frame was presented after
// it: a frame presented with no such tick before it, as a client's that
// draws without asking for one, counts its bytes and no time. A frame
// presented more than a refresh after its tick is counted, gLater, and
// not timed: its drawable waited that long for something to draw, as on
// a desktop at rest, or the frame took that long, as the first does
// while Metal compiles its pipeline. All on the ring's thread.
struct Stat {
    uint64_t min, max, sum, n;
};
Stat     gToPresent; // ns
Stat     gFrameBytes;
uint64_t gToPresentUnder[4]; // frames presented under 1, 2 and 4 ms after their tick, and from 4
uint64_t gLater;
uint64_t gTickAt; // ns
uint64_t gBytes;

uint64_t now_ns() {
    return static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(
                                     std::chrono::steady_clock::now().time_since_epoch())
                                     .count());
}

void stat_add(Stat* s, uint64_t v) {
    if (s->n == 0 || v < s->min) {
        s->min = v;
    }
    if (v > s->max) {
        s->max = v;
    }
    s->sum += v;
    s->n++;
}

// Dawn presented a frame of the stream that has the surface.
void frame_presented() {
    if (gTickAt != 0) {
        uint64_t took = now_ns() - gTickAt;
        if (took <= gSaid.period_ns) { // the period is written once, before the ring is served
            stat_add(&gToPresent, took);
            gToPresentUnder[took < 1000000 ? 0 : took < 2000000 ? 1 : took < 4000000 ? 2 : 3]++;
        } else {
            gLater++;
        }
        gTickAt = 0;
    }
    stat_add(&gFrameBytes, gBytes);
    gBytes = 0;
}

// Says that a drawable may be wanted, whenever that may have become so:
// the thread that asks the layer looks at garden_gpu_drawable_request.
void want_drawable() {
    if (gWanted != nullptr && __atomic_load_n(&gConfigured, __ATOMIC_SEQ_CST) != 0) {
        gWanted();
    }
}

void release(void** drawable) {
    void* d = __atomic_exchange_n(drawable, nullptr, __ATOMIC_SEQ_CST);
    if (d != nullptr) {
        CFRelease(d);
    }
}

// On the ring's thread: does a drawable wait for the next frame that is
// one of the layer as it is configured now? One made before the client
// configured the surface anew is of another size, format or use than Dawn
// now takes it for: it is released. Whoever asks says that one is wanted
// when the answer is no.
bool next_fits() {
    void* d = __atomic_load_n(&gNext, __ATOMIC_SEQ_CST);
    if (d == nullptr) {
        return false;
    }
    if (garden_drawable_fits(gLayer, d)) {
        return true;
    }
    release(&gNext);
    return false;
}

void surface_texture(WGPUSurface surface, WGPUSurfaceTexture* out) {
    if (surface != gSurface) { // no stream has another: the wire makes none
        dawn::native::GetProcs().surfaceGetCurrentTexture(surface, out);
        return;
    }
    if (gCurrent == nullptr) {
        if (next_fits()) {
            gCurrent = __atomic_exchange_n(&gNext, nullptr, __ATOMIC_SEQ_CST);
        }
        gDrawn += gCurrent != nullptr;
        gRefused += gCurrent == nullptr;
        want_drawable(); // the next frame's, asked for while this one is drawn
    }
    if (gCurrent == nullptr) {
        *out = WGPU_SURFACE_TEXTURE_INIT;
        out->status = WGPUSurfaceGetCurrentTextureStatus_Timeout;
        return;
    }
    wgpuSurfaceGetCurrentTextureWithMtlDrawable(surface, out, gCurrent);
}

WGPUStatus surface_present(WGPUSurface surface) {
    WGPUStatus status = dawn::native::GetProcs().surfacePresent(surface);
    if (surface == gSurface) {
        gPresents++;
        if (gCurrent != nullptr) {
            frame_presented();
            if (gWanted != nullptr) {
                garden_drawable_presented(gCurrent);
            }
        }
        release(&gCurrent);
        // Asked for at the texture's making already, unless the layer had
        // none to give then: a present is when it may have one again.
        want_drawable();
    }
    return status;
}

// A new configuration, or none: what was handed over for the old one is
// not drawn on.
bool cancel_drawables(void) {
    os_unfair_lock_lock(&gHandoffLock);
    bool previous = __atomic_exchange_n(&gConfigured, 0, __ATOMIC_SEQ_CST) != 0;
    void* next = __atomic_exchange_n(&gNext, nullptr, __ATOMIC_SEQ_CST);
    os_unfair_lock_unlock(&gHandoffLock);
    if (next != nullptr) {
        CFRelease(next);
    }
    release(&gCurrent);
    return previous;
}

void surface_configure(WGPUSurface surface, const WGPUSurfaceConfiguration* config) {
    const auto& procs = dawn::native::GetProcs();
    if (surface != gSurface) {
        procs.surfaceConfigure(surface, config);
        return;
    }
    bool previous = cancel_drawables();
    bool supported = config->format == WGPUTextureFormat_BGRA8Unorm
        || config->format == WGPUTextureFormat_RGBA16Float;
    if (supported) {
        procs.surfaceConfigure(surface, config);
    } else {
        procs.deviceInjectError(config->device, WGPUErrorType_Validation,
            {"format has no advertised Garden presentation mode", WGPU_STRLEN});
    }
    if (garden_surface_color(gLayer, supported)) {
        __atomic_store_n(&gConfigured, ++gLastConfiguration, __ATOMIC_SEQ_CST);
        want_drawable();
    } else if (previous) {
        // A validation error leaves Dawn's previous swapchain attached.
        procs.surfaceUnconfigure(surface);
    }
}

void surface_unconfigure(WGPUSurface surface) {
    if (surface == gSurface) {
        cancel_drawables();
    }
    dawn::native::GetProcs().surfaceUnconfigure(surface);
    if (surface == gSurface) {
        garden_surface_color(gLayer, 0);
    }
}

Stream* stream_at(uint32_t stream) {
    if (stream < 1 || stream > GPU_STREAMS_MAX || gStreams == nullptr) {
        return nullptr;
    }
    return &gStreams[stream - 1];
}

void drop(Stream* s) {
    s->out->Discard();
    s->server.reset();
    s->out.reset();
    if (gSurfaceOwner == static_cast<uint32_t>(s - gStreams) + 1) {
        // Its device went with its server: the surface is nobody's, and the
        // next stream that asks configures it anew.
        if (__atomic_load_n(&gConfigured, __ATOMIC_SEQ_CST) != 0) {
            surface_unconfigure(gSurface);
        }
        dawn::native::GetProcs().surfaceRelease(gSurface);
        gSurface = nullptr;
        fprintf(stderr,
                "vzrun: gpu: the surface: %llu frames drawn, each on a drawable of the %llu "
                "handed over; %llu asked for with none there\n",
                (unsigned long long)gDrawn,
                (unsigned long long)__atomic_load_n(&gHanded, __ATOMIC_SEQ_CST),
                (unsigned long long)gRefused);
        if (gFrameBytes.n != 0) {
            uint64_t ticked = gToPresent.n != 0 ? gToPresent.n : 1;
            fprintf(stderr,
                    "vzrun: gpu: the surface: a tick to its frame's present: min %llu, mean %llu, "
                    "max %llu us over the %llu frames presented within a refresh of it (under 1, "
                    "2, 4 ms and from 4: %llu, %llu, %llu, %llu), %llu later; a frame's bytes on "
                    "the ring: min %llu, mean %llu, max %llu over %llu\n",
                    (unsigned long long)(gToPresent.min / 1000),
                    (unsigned long long)(gToPresent.sum / ticked / 1000),
                    (unsigned long long)(gToPresent.max / 1000),
                    (unsigned long long)gToPresent.n,
                    (unsigned long long)gToPresentUnder[0],
                    (unsigned long long)gToPresentUnder[1],
                    (unsigned long long)gToPresentUnder[2],
                    (unsigned long long)gToPresentUnder[3],
                    (unsigned long long)gLater,
                    (unsigned long long)gFrameBytes.min,
                    (unsigned long long)(gFrameBytes.sum / gFrameBytes.n),
                    (unsigned long long)gFrameBytes.max,
                    (unsigned long long)gFrameBytes.n);
        }
        gSurfaceOwner = 0;
        gShown(0);
    }
}

// Work done, said to the ring's thread (docs/m7.md 6, "Progress"). A
// stream's server has Dawn call it back only on the ring's thread, inside
// garden_gpu_events, so the answer to a work-done or a map leaves at the
// thread's first look at Dawn's events after Metal said the work was
// done: with nothing else to wake the thread, up to LOOK_MS late
// (gpuring.c). So each submit and each work-done a server asks for is
// followed by a work-done of the shim's own on the same queue, in Dawn's
// spontaneous mode: Metal's completion thread calls it, or Dawn calls it
// at once on the ring's thread when the work was done already or the
// device is gone, and it calls gDone, which only wakes the ring's thread
// to look. Dawn moves a queue's completed serial before it calls
// anything back for that serial, so what a server waits for on the queue
// up to that serial is ready by the look: its own work-done, asked after
// the same submit, and a map of a buffer the submit used. Work these do
// not cover, a map after a write with no submit between or a pipeline
// made asynchronously, waits for the look as before.
garden_gpu_done gDone = nullptr;

// wgpu=null (garden_gpu_null): every adapter a server asks for is the Null
// backend's. The client's options are kept but for the backend.
bool gNull = false;

WGPUFuture request_adapter(WGPUInstance instance,
                           WGPURequestAdapterOptions const* options,
                           WGPURequestAdapterCallbackInfo info) {
    WGPURequestAdapterOptions null = WGPU_REQUEST_ADAPTER_OPTIONS_INIT;
    if (options != nullptr) {
        null = *options;
    }
    null.backendType = WGPUBackendType_Null;
    return dawn::native::GetProcs().instanceRequestAdapter(instance, &null, info);
}

void work_done(WGPUQueueWorkDoneStatus, WGPUStringView, void*, void*) {
    garden_gpu_done done = __atomic_load_n(&gDone, __ATOMIC_SEQ_CST);
    if (done != nullptr) { // set at every open, before the stream's server
        done();
    }
}

void wake_when_done(WGPUQueue queue) {
    WGPUQueueWorkDoneCallbackInfo info = WGPU_QUEUE_WORK_DONE_CALLBACK_INFO_INIT;
    info.mode = WGPUCallbackMode_AllowSpontaneous;
    info.callback = work_done;
    (void)dawn::native::GetProcs().queueOnSubmittedWorkDone(queue, info);
}

void queue_submit(WGPUQueue queue, size_t count, WGPUCommandBuffer const* commands) {
    dawn::native::GetProcs().queueSubmit(queue, count, commands);
    wake_when_done(queue);
}

WGPUFuture queue_work_done(WGPUQueue queue, WGPUQueueWorkDoneCallbackInfo info) {
    WGPUFuture future = dawn::native::GetProcs().queueOnSubmittedWorkDone(queue, info);
    wake_when_done(queue);
    return future;
}

// Dawn native's calls for the streams' servers: the surface's four, the
// two after which work is done, and with wgpu=null the adapter's request
// (above).
void use_server_calls() {
    gProcs = dawn::native::GetProcs();
    if (gNull) {
        gProcs.instanceRequestAdapter = request_adapter;
    }
    gProcs.surfaceGetCurrentTexture = surface_texture;
    gProcs.surfacePresent = surface_present;
    gProcs.surfaceConfigure = surface_configure;
    gProcs.surfaceUnconfigure = surface_unconfigure;
    gProcs.queueSubmit = queue_submit;
    gProcs.queueOnSubmittedWorkDone = queue_work_done;
}

}  // namespace

uint64_t garden_gpu_drawable_request(void) {
    return __atomic_load_n(&gNext, __ATOMIC_SEQ_CST) == nullptr
        ? __atomic_load_n(&gConfigured, __ATOMIC_SEQ_CST) : 0;
}

int garden_gpu_drawable(uint64_t request, void* drawable) {
    os_unfair_lock_lock(&gHandoffLock);
    bool keep = request != 0 && request == __atomic_load_n(&gConfigured, __ATOMIC_SEQ_CST)
        && __atomic_load_n(&gNext, __ATOMIC_SEQ_CST) == nullptr;
    if (keep) {
        __atomic_store_n(&gNext, drawable, __ATOMIC_SEQ_CST);
        (void)__atomic_add_fetch(&gHanded, 1, __ATOMIC_SEQ_CST);
    }
    os_unfair_lock_unlock(&gHandoffLock);
    if (!keep) {
        CFRelease(drawable);
    }
    return keep;
}

int garden_gpu_drawable_ready(uint32_t stream) {
    if (stream == 0 || stream != gSurfaceOwner
        || __atomic_load_n(&gConfigured, __ATOMIC_SEQ_CST) == 0) {
        return 0;
    }
    // The frame under way has its drawable, and its texture asked for
    // again is the same one; else the next frame's is the one that waits.
    if (gCurrent != nullptr || next_fits()) {
        gTickAt = now_ns(); // the tick is told now (gpuring.c, serve_tick)
        return 1;
    }
    // None: the layer is asked again. It may have answered the last ask
    // with none, and a client that draws only at a tick that says a
    // drawable gives no other cause to ask: no frame's texture, no
    // present. At most once for each tick told, and the thread that asks
    // takes one ask at a time.
    want_drawable();
    return 0;
}

uint32_t garden_gpu_presents(uint32_t stream) {
    return stream != 0 && stream == gSurfaceOwner ? gPresents : 0;
}

void garden_gpu_display(void* layer,
                        uint32_t width,
                        uint32_t height,
                        uint32_t scale,
                        uint32_t period_ns,
                        float headroom,
                        void (*shown)(int),
                        void (*wanted)(void)) {
    gLayer = layer;
    gSaid.period_ns = period_ns; // before the ring is served: nobody reads yet
    // The pinned Metal backend supports both drawable formats on every screen.
    gSaid.modes = GPU_MODE_SDR_SRGB | GPU_MODE_EDR_LINEAR_P3;
    gSaid.headroom = headroom;
    garden_gpu_surface_size(width, height, scale);
    gShown = shown;
    gWanted = wanted;
}

int garden_gpu_open(uint32_t stream,
                    uint32_t instance_id,
                    uint32_t instance_generation,
                    uint32_t surface_id,
                    uint32_t surface_generation,
                    garden_gpu_emit emit,
                    void* ctx,
                    garden_gpu_done done,
                    struct gpu_surface* surface) {
    *surface = {};
    __atomic_store_n(&gDone, done, __ATOMIC_SEQ_CST);
    if (gInstance == nullptr) {
        auto t0 = std::chrono::steady_clock::now();
        auto instance = std::make_unique<dawn::native::Instance>();
        if (instance->Get() == nullptr) {
            fprintf(stderr, "vzrun: gpu: Dawn gave no instance\n");
            return GPU_GONE_NO_SERVICE;
        }
        gInstance = instance.release();
        gStreams = new Stream[GPU_STREAMS_MAX];
        use_server_calls();
        fprintf(stderr, "vzrun: gpu: Dawn's instance in %.1f ms%s\n", ms_since(t0),
                gNull ? ", every adapter of it the Null backend's (wgpu=null)" : "");
    }
    Stream* s = stream_at(stream);
    if (s == nullptr) {
        return GPU_GONE_NO_SERVICE;
    }
    if (s->server != nullptr) {
        drop(s);
        return GPU_GONE_PROTOCOL;
    }
    s->out = std::make_unique<Outbound>(stream, emit, ctx);
    // No spontaneous callbacks: Dawn completes its events inside
    // garden_gpu_events, on the ring's thread, and not on Metal's completion
    // thread, from where an answer would be written into a buffer this
    // thread is flushing. Metal's thread only wakes this one (gDone).
    dawn::wire::WireServerDescriptor desc = {};
    desc.procs = &gProcs;
    desc.serializer = s->out.get();
    desc.useSpontaneousCallbacks = false;
    s->server = std::make_unique<dawn::wire::WireServer>(desc);
    if (!s->server->InjectInstance(gInstance->Get(), {instance_id, instance_generation})) {
        drop(s);
        return GPU_GONE_WIRE;
    }
    if (surface_id != 0 && gLayer != nullptr && gSurfaceOwner == 0) {
        if (gSurface == nullptr) {
            gSurface = surface_of_layer(gInstance->Get(), gLayer);
        }
        if (gSurface == nullptr) {
            fprintf(stderr, "vzrun: gpu: Dawn made no surface of the window's layer\n");
            drop(s);
            return GPU_GONE_NO_SERVICE;
        }
        if (!s->server->InjectSurface(gSurface, {surface_id, surface_generation},
                                      {instance_id, instance_generation})) {
            drop(s);
            return GPU_GONE_WIRE;
        }
        gSurfaceOwner = stream;
        gDrawn = gRefused = 0;
        gPresents = 0;
        gToPresent = gFrameBytes = {};
        memset(gToPresentUnder, 0, sizeof gToPresentUnder);
        gTickAt = gBytes = gLater = 0;
        __atomic_store_n(&gHanded, 0, __ATOMIC_SEQ_CST); // the stream's own, from here
        (void)garden_gpu_surface_now(surface);
        gShown(1);
    }
    return 0;
}

void garden_gpu_null(void) {
    gNull = true;
}

uint32_t garden_gpu_surface_stream(void) {
    return gSurfaceOwner;
}

void garden_gpu_surface_size(uint32_t width, uint32_t height, uint32_t scale) {
    os_unfair_lock_lock(&gSaidLock);
    gSaid.width = width;
    gSaid.height = height;
    gSaid.scale = scale;
    os_unfair_lock_unlock(&gSaidLock);
}

void garden_gpu_surface_asleep(int asleep) {
    os_unfair_lock_lock(&gSaidLock);
    gSaid.flags = asleep != 0 ? GPU_SURFACE_ASLEEP : 0;
    os_unfair_lock_unlock(&gSaidLock);
}

int garden_gpu_surface_headroom(float headroom) {
    os_unfair_lock_lock(&gSaidLock);
    bool changed = headroom != gSaid.headroom;
    gSaid.headroom = headroom;
    os_unfair_lock_unlock(&gSaidLock);
    return changed;
}

uint32_t garden_gpu_surface_now(struct gpu_surface* surface) {
    os_unfair_lock_lock(&gSaidLock);
    *surface = gSaid;
    os_unfair_lock_unlock(&gSaidLock);
    return gSurfaceOwner;
}

int garden_gpu_vsync(uint32_t stream) {
    Stream* s = stream_at(stream);
    if (s == nullptr || s->server == nullptr) {
        return GPU_GONE_NO_STREAM;
    }
    if (gLayer == nullptr) {
        drop(s);
        return GPU_GONE_NO_SERVICE;
    }
    return 0;
}

int garden_gpu_wire(uint32_t stream, const void* bytes, uint32_t size) {
    Stream* s = stream_at(stream);
    if (s == nullptr || s->server == nullptr) {
        return GPU_GONE_NO_STREAM;
    }
    if (stream == gSurfaceOwner) {
        gBytes += gpu_frame_bytes(size); // before its commands: a present among them ends a frame
    }
    if (s->server->HandleCommands(static_cast<const volatile char*>(bytes), size) == nullptr) {
        drop(s);
        return GPU_GONE_WIRE;
    }
    return 0;
}

void garden_gpu_close(uint32_t stream) {
    Stream* s = stream_at(stream);
    if (s != nullptr && s->server != nullptr) {
        drop(s);
    }
}

int garden_gpu_events(void) {
    if (gInstance == nullptr) {
        return 0;
    }
    // Its result is whether more is under way: work whose end no frame
    // announces, which gpuring.c then looks at again by itself.
    bool more = dawn::native::InstanceProcessEvents(gInstance->Get());
    for (uint32_t k = 0; k < GPU_STREAMS_MAX; k++) {
        if (gStreams[k].server != nullptr) {
            (void)gStreams[k].out->Flush(); // a ring that failed is gpuring.c's to see, in emit
        }
    }
    return more ? 1 : 0;
}
