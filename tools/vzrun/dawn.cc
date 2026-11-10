// tools/vzrun/dawn.cc: Dawn inside vzrun (docs/m7.md 2): the native
// instance on Metal, or on Dawn's Null backend, a wire server over it, and a
// self-test that drives the server the way a cell will: through bytes.
// Dawn's own wire client stands in for the client that is not written yet,
// in this process, with a buffer each way in place of the GPU ring. The
// bytes that cross are counted and, when asked, written to a file: they are
// what a client of our own has to produce for the same job, and the
// reference it is checked against (docs/m7.md decision 21).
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

#include <unistd.h>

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

int garden_dawn_selftest(int null_backend, const char* trace_path, void* layer) {
    auto t_all = std::chrono::steady_clock::now();
    const DawnProcTable& native = dawn::native::GetProcs();

    // The native instance, and what it runs on.
    auto t0 = std::chrono::steady_clock::now();
    auto instance = std::make_unique<dawn::native::Instance>();
    WGPURequestAdapterOptions options = WGPU_REQUEST_ADAPTER_OPTIONS_INIT;
    options.backendType = null_backend ? WGPUBackendType_Null : WGPUBackendType_Metal;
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
    dawn::wire::WireServerDescriptor serverDesc = {};
    serverDesc.procs = &native;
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
    // One turn of both sides: the client's bytes to the server, the
    // server's events, its bytes to the client. 0 when a side refused.
    auto pump = [](void* ctx) -> int {
        Pump* w = static_cast<Pump*>(ctx);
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

    // The one object both sides agree on before any command; with a layer,
    // the surface is a second: the client reserves a handle for it, saying
    // what it can be configured with, and the server is given the real one.
    auto        reserved = client->ReserveInstance();
    int         ok = 0;
    WGPUSurface surface = nullptr;
    if (!server->InjectInstance(instance->Get(), reserved.handle)) {
        fprintf(stderr, "vzrun: dawn: cannot inject the instance\n");
    } else if (layer == nullptr) {
        ok = garden_dawn_client_test(reserved.instance, pump, &wires, null_backend);
        if (!pump(&wires)) {
            ok = 0;
        }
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
        surface = surface_of_layer(instance->Get(), layer);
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
// the stream that has it, or 0.
void*       gLayer = nullptr;
uint32_t    gWidth, gHeight, gPeriod;
void        (*gShown)(int) = nullptr;
WGPUSurface gSurface = nullptr;
uint32_t    gSurfaceOwner = 0;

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
        dawn::native::GetProcs().surfaceUnconfigure(gSurface);
        gSurfaceOwner = 0;
        gShown(0);
    }
}

}  // namespace

void garden_gpu_display(void* layer,
                        uint32_t width,
                        uint32_t height,
                        uint32_t period_ns,
                        void (*shown)(int)) {
    gLayer = layer;
    gWidth = width;
    gHeight = height;
    gPeriod = period_ns;
    gShown = shown;
}

int garden_gpu_open(uint32_t stream,
                    uint32_t instance_id,
                    uint32_t instance_generation,
                    uint32_t surface_id,
                    uint32_t surface_generation,
                    garden_gpu_emit emit,
                    void* ctx,
                    uint32_t surface[3]) {
    surface[0] = surface[1] = surface[2] = 0;
    if (gInstance == nullptr) {
        auto t0 = std::chrono::steady_clock::now();
        auto instance = std::make_unique<dawn::native::Instance>();
        if (instance->Get() == nullptr) {
            fprintf(stderr, "vzrun: gpu: Dawn gave no instance\n");
            return GPU_GONE_NO_SERVICE;
        }
        gInstance = instance.release();
        gStreams = new Stream[GPU_STREAMS_MAX];
        fprintf(stderr, "vzrun: gpu: Dawn's instance in %.1f ms\n", ms_since(t0));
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
    // thread is flushing.
    dawn::wire::WireServerDescriptor desc = {};
    desc.procs = &dawn::native::GetProcs();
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
        surface[0] = gWidth;
        surface[1] = gHeight;
        surface[2] = gPeriod;
        gShown(1);
    }
    return 0;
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

void garden_gpu_events(void) {
    if (gInstance == nullptr) {
        return;
    }
    // Its result, whether more is under way, has no reader yet: gpuring.c
    // says when it gets one.
    (void)dawn::native::InstanceProcessEvents(gInstance->Get());
    for (uint32_t k = 0; k < GPU_STREAMS_MAX; k++) {
        if (gStreams[k].server != nullptr) {
            (void)gStreams[k].out->Flush(); // a ring that failed is gpuring.c's to see, in emit
        }
    }
}
