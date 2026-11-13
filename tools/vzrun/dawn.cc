// tools/vzrun/dawn.cc: Dawn inside vzrun (docs/m7.md 2): the native
// instance on Metal, or on Dawn's Null backend, a wire server over it, and a
// self-test that drives the server through bytes with Dawn's own wire
// client, in this process, with a buffer each way in place of the GPU ring:
// frames drawn on a surface, which the client of our own, the app
// language's wgpu (src/wgpu.g), does not do yet. The bytes that cross are
// counted and, when asked, written to a file: they are what it has to
// produce for the same job, and the reference it will be checked against
// (docs/m7.md decision 21).
//
// And the streams of the GPU ring (docs/m7.md 6), at the end: a wire server
// each over one native instance, fed by tools/vzrun/gpuring.c, which owns
// the ring and its thread.
//
// With dawn_selftest.cc the only C++ in the repository: Dawn's wire server
// is a C++ class.
#include "dawn.h"

#include "cell/gpu.h"
#include "garden_dawn.h"

static_assert(GARDEN_DAWN_VERSION == GPU_DAWN,
              "the Dawn package linked is not the Dawn cell/gpu.h names in the hello");

#include <chrono>
#include <cstdio>
#include <cstring>
#include <memory>
#include <vector>

#include <os/lock.h>

#include <CoreFoundation/CoreFoundation.h>

#include "dawn/native/DawnNative.h"
#include "dawn/wire/WireClient.h"
#include "dawn/wire/WireServer.h"

namespace {

double ms_since(std::chrono::steady_clock::time_point t0) {
    return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
}

// One direction of the wire: commands are written into a buffer and handed
// to the other side at a flush. What the ring will be.
class Pipe : public dawn::wire::CommandSerializer {
  public:
    void SetHandler(dawn::wire::CommandHandler* handler) { mHandler = handler; }
    void SetTrace(FILE* trace) { mTrace = trace; }

    void* GetCmdSpace(size_t size) override {
        if (size > sizeof(mBuffer)) {
            return nullptr;
        }
        if (sizeof(mBuffer) - mUsed < size && !Flush()) {
            return nullptr;
        }
        void* p = mBuffer + mUsed;
        mUsed += size;
        if (size > largest) {
            largest = size;
        }
        commands++;
        return p;
    }

    bool Flush() override {
        if (mUsed == 0) {
            return true;
        }
        size_t n = mUsed;
        mUsed = 0;
        bytes += n;
        flushes++;
        if (mTrace != nullptr) {
            uint64_t size = n;
            if (fwrite(&size, sizeof size, 1, mTrace) != 1 || fwrite(mBuffer, 1, n, mTrace) != n) {
                traceFailed = true;
            }
        }
        return mHandler->HandleCommands(mBuffer, n) != nullptr;
    }

    size_t GetMaximumAllocationSize() const override { return sizeof(mBuffer); }

    // What Dawn asked room for: a wire command each, or one chunk of a
    // command larger than the buffer, which Dawn cuts (ChunkedCommand).
    uint64_t bytes = 0, flushes = 0, commands = 0;
    size_t   largest = 0;
    bool     traceFailed = false;

  private:
    alignas(16) char           mBuffer[1 << 20];
    size_t                     mUsed = 0;
    dawn::wire::CommandHandler* mHandler = nullptr;
    FILE*                      mTrace = nullptr;
};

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

namespace {
// The surface's job goes the way a stream's does (below, "The surface's
// drawables"): Dawn's calls with the surface's replaced, and a drawable
// handed over before each turn, asked here of the layer itself. Its end
// says whether every frame was drawn on one.
const DawnProcTable* selftest_surface(void* layer, WGPUSurface surface);
void                 selftest_hand_drawable();
bool                 selftest_surface_done();
}  // namespace

int garden_dawn_selftest(const char* trace_path, void* layer) {
    if (layer == nullptr) {
        fprintf(stderr, "vzrun: dawn: the self-test has no layer to draw on\n");
        return 1;
    }
    auto t_all = std::chrono::steady_clock::now();
    const DawnProcTable& native = dawn::native::GetProcs();

    // The native instance, and what it runs on.
    auto t0 = std::chrono::steady_clock::now();
    auto instance = std::make_unique<dawn::native::Instance>();
    WGPURequestAdapterOptions options = WGPU_REQUEST_ADAPTER_OPTIONS_INIT;
    options.backendType = WGPUBackendType_Metal;
    std::vector<dawn::native::Adapter> adapters = instance->EnumerateAdapters(&options);
    if (adapters.empty()) {
        fprintf(stderr, "vzrun: dawn: no adapter\n");
        return 1;
    }
    WGPUAdapterInfo info = WGPU_ADAPTER_INFO_INIT;
    native.adapterGetInfo(adapters[0].Get(), &info);
    fprintf(stderr, "vzrun: dawn: adapter \"%.*s\", backend %d, instance and adapter in %.1f ms\n",
            (int)info.device.length, info.device.data, (int)info.backendType, ms_since(t0));
    native.adapterInfoFreeMembers(info);

    // The wire: a client and a server with a buffer each way. Everything
    // here runs on this one thread. The server is told to make no
    // spontaneous callbacks, so that Dawn completes its events inside
    // instanceProcessEvents, in the pump below, and not on Metal's
    // completion thread, from where an answer would be written into the
    // buffer toward the client while this thread flushes it. The client is
    // made first and so outlives the server: the server's last answers, as
    // it is destroyed, still find the client they are flushed into.
    auto toServer = std::make_unique<Pipe>();
    auto toClient = std::make_unique<Pipe>();
    FILE* trace = nullptr;
    if (trace_path != nullptr) {
        trace = fopen(trace_path, "wb");
        if (trace == nullptr) {
            fprintf(stderr, "vzrun: dawn: cannot write the trace %s\n", trace_path);
            return 1;
        }
    }
    toServer->SetTrace(trace);
    dawn::wire::WireClientDescriptor clientDesc = {};
    clientDesc.serializer = toServer.get();
    auto client = std::make_unique<dawn::wire::WireClient>(clientDesc);
    WGPUSurface surface = surface_of_layer(instance->Get(), layer);
    dawn::wire::WireServerDescriptor serverDesc = {};
    serverDesc.procs = selftest_surface(layer, surface);
    serverDesc.serializer = toClient.get();
    serverDesc.useSpontaneousCallbacks = false;
    auto server = std::make_unique<dawn::wire::WireServer>(serverDesc);
    toServer->SetHandler(server.get());
    toClient->SetHandler(client.get());

    struct Pump {
        Pipe*                   toServer;
        Pipe*                   toClient;
        dawn::native::Instance* instance;
    } wires = {toServer.get(), toClient.get(), instance.get()};
    // One turn of both sides: a drawable handed over, the client's bytes to
    // the server, the server's events, its bytes to the client. 0 when a
    // side refused.
    auto pump = [](void* ctx) -> int {
        Pump* w = static_cast<Pump*>(ctx);
        selftest_hand_drawable();
        if (!w->toServer->Flush()) {
            fprintf(stderr, "vzrun: dawn: the server refused the client's commands\n");
            return 0;
        }
        dawn::native::GetProcs().instanceProcessEvents(w->instance->Get());
        if (!w->toClient->Flush()) {
            fprintf(stderr, "vzrun: dawn: the client refused the server's commands\n");
            return 0;
        }
        return 1;
    };

    // The one object both sides agree on before any command, and the
    // surface a second: the client reserves a handle for it, saying what it
    // can be configured with, and the server is given the real one.
    auto reserved = client->ReserveInstance();
    int  ok = 0;
    if (!server->InjectInstance(instance->Get(), reserved.handle)) {
        fprintf(stderr, "vzrun: dawn: cannot inject the instance\n");
    } else {
        WGPUTextureFormat      format = WGPUTextureFormat_BGRA8Unorm;
        WGPUPresentMode        mode = WGPUPresentMode_Fifo;
        WGPUCompositeAlphaMode alpha = WGPUCompositeAlphaMode_Opaque;
        WGPUSurfaceCapabilities caps = WGPU_SURFACE_CAPABILITIES_INIT;
        caps.usages = WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc;
        caps.formatCount = 1;
        caps.formats = &format;
        caps.presentModeCount = 1;
        caps.presentModes = &mode;
        caps.alphaModeCount = 1;
        caps.alphaModes = &alpha;
        auto wired = client->ReserveSurface(reserved.instance, &caps);
        if (surface == nullptr || !server->InjectSurface(surface, wired.handle, wired.instanceHandle))
        {
            fprintf(stderr, "vzrun: dawn: cannot make or inject the surface\n");
        } else {
            fprintf(stderr, "vzrun: dawn: the surface is {%u, %u} of the instance {%u, %u}\n",
                    wired.handle.id, wired.handle.generation, wired.instanceHandle.id,
                    wired.instanceHandle.generation);
            ok = garden_dawn_surface_test(reserved.instance, wired.surface, 1280, 800, pump, &wires);
            if (!pump(&wires)) {
                ok = 0;
            }
        }
    }
    fprintf(stderr,
            "vzrun: dawn: to the server %llu bytes in %llu commands or chunks of one and %llu "
            "flushes, the largest %zu bytes; to the client %llu bytes in %llu\n",
            (unsigned long long)toServer->bytes, (unsigned long long)toServer->commands,
            (unsigned long long)toServer->flushes, toServer->largest,
            (unsigned long long)toClient->bytes, (unsigned long long)toClient->commands);
    // The server first, while the client its last answers go to is there;
    // then the client, which sends nothing more once disconnected.
    server.reset();
    client->Disconnect();
    client.reset();
    if (!selftest_surface_done()) {
        ok = 0;
    }
    if (surface != nullptr) {
        native.surfaceRelease(surface);
    }
    if (trace != nullptr && (fclose(trace) != 0 || toServer->traceFailed)) {
        fprintf(stderr, "vzrun: dawn: the trace %s was not written whole\n", trace_path);
        ok = 0;
    }
    fprintf(stderr, "vzrun: dawn: self-test %s in %.1f ms\n", ok ? "ok" : "FAILED",
            ms_since(t_all));
    return ok ? 0 : 1;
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
// it, its size, the screen's scale and period and whether the display
// sleeps: vzrun's main thread writes it and the ring's reads it, under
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
// texture. Both are retained while they are here. gConfigured says that
// the stream that has the surface has configured it: a drawable is asked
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
// In main.swift: Dawn has presented the drawable, now, for the time it
// takes from here to the glass.
extern "C" void garden_drawable_presented(void* drawable);

void*         gNext = nullptr;
void*         gCurrent = nullptr;
uint32_t      gConfigured;
void          (*gWanted)(void) = nullptr;
DawnProcTable gProcs; // Dawn native's, with the surface's four calls replaced
// What the stream that has the surface did with it, said when it ends:
// drawables handed over, frames begun on one, and frames asked for with
// none there, which Dawn refused.
uint64_t gHanded, gDrawn, gRefused;

// Says that a drawable may be wanted, whenever that may have become so:
// the thread that asks the layer looks at garden_gpu_drawable_state.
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
        if (gCurrent != nullptr && gWanted != nullptr) {
            garden_drawable_presented(gCurrent);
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
void forget_drawables(void) {
    release(&gCurrent);
    release(&gNext);
}

void surface_configure(WGPUSurface surface, const WGPUSurfaceConfiguration* config) {
    if (surface == gSurface) {
        __atomic_store_n(&gConfigured, 0, __ATOMIC_SEQ_CST);
        forget_drawables();
    }
    dawn::native::GetProcs().surfaceConfigure(surface, config);
    if (surface == gSurface) {
        __atomic_store_n(&gConfigured, 1, __ATOMIC_SEQ_CST);
        want_drawable();
    }
}

void surface_unconfigure(WGPUSurface surface) {
    if (surface == gSurface) {
        __atomic_store_n(&gConfigured, 0, __ATOMIC_SEQ_CST);
        forget_drawables();
    }
    dawn::native::GetProcs().surfaceUnconfigure(surface);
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
        surface_unconfigure(gSurface);
        fprintf(stderr,
                "vzrun: gpu: the surface: %llu frames drawn, each on a drawable of the %llu "
                "handed over; %llu asked for with none there\n",
                (unsigned long long)gDrawn,
                (unsigned long long)__atomic_load_n(&gHanded, __ATOMIC_SEQ_CST),
                (unsigned long long)gRefused);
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
    if (done != nullptr) { // null in the self-test, which has no ring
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

}  // namespace

namespace {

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

// In main.swift: the layer's next drawable, retained, or null.
extern "C" void* garden_layer_next_drawable(void* layer);

const DawnProcTable* selftest_surface(void* layer, WGPUSurface surface) {
    use_server_calls();
    gLayer = layer;
    gSurface = surface;
    return &gProcs;
}

void selftest_hand_drawable() {
    if (gCurrent == nullptr && __atomic_load_n(&gNext, __ATOMIC_SEQ_CST) == nullptr) {
        void* d = garden_layer_next_drawable(gLayer);
        if (d != nullptr) {
            garden_gpu_drawable(d);
        }
    }
}

bool selftest_surface_done() {
    bool ok = gDrawn != 0 && gRefused == 0;
    fprintf(stderr, "vzrun: dawn: %llu frames drawn on drawables handed over, %llu asked for with none\n",
            (unsigned long long)gDrawn, (unsigned long long)gRefused);
    __atomic_store_n(&gConfigured, 0, __ATOMIC_SEQ_CST);
    forget_drawables();
    gSurface = nullptr;
    gLayer = nullptr;
    gDrawn = gRefused = 0;
    __atomic_store_n(&gHanded, 0, __ATOMIC_SEQ_CST);
    return ok;
}

}  // namespace

int garden_gpu_drawable_state(void) {
    if (__atomic_load_n(&gConfigured, __ATOMIC_SEQ_CST) == 0) {
        return 0;
    }
    return __atomic_load_n(&gNext, __ATOMIC_SEQ_CST) == nullptr ? 1 : 2;
}

void garden_gpu_drawable(void* drawable) {
    (void)__atomic_add_fetch(&gHanded, 1, __ATOMIC_SEQ_CST);
    // Put where there is none, and never in the place of one that waits,
    // which the ring's thread may be looking at (next_fits).
    void* none = nullptr;
    if (!__atomic_compare_exchange_n(&gNext, &none, drawable, false, __ATOMIC_SEQ_CST,
                                     __ATOMIC_SEQ_CST)) {
        CFRelease(drawable);
    }
}

int garden_gpu_drawable_ready(uint32_t stream) {
    if (stream == 0 || stream != gSurfaceOwner
        || __atomic_load_n(&gConfigured, __ATOMIC_SEQ_CST) == 0) {
        return 0;
    }
    // The frame under way has its drawable, and its texture asked for
    // again is the same one; else the next frame's is the one that waits.
    if (gCurrent != nullptr || next_fits()) {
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

void garden_gpu_display(void* layer,
                        uint32_t width,
                        uint32_t height,
                        uint32_t scale,
                        uint32_t period_ns,
                        void (*shown)(int),
                        void (*wanted)(void)) {
    gLayer = layer;
    gSaid.period_ns = period_ns; // before the ring is served: nobody reads yet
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
