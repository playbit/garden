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
#include <vector>

#include <os/lock.h>

#include <CoreFoundation/CoreFoundation.h>
#include <CoreVideo/CVPixelBuffer.h>
#include <IOSurface/IOSurface.h>

#include "dawn/native/DawnNative.h"
#include "dawn/webgpu_cpp.h"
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
extern "C" int garden_surface_color(void* layer, int after_configure, int encoded);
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
    // Both P3 modes use the same Metal format. Only the wire tag and
    // the layer color space differ. Dawn validates the actual descriptor.
    WGPUSurfaceConfiguration native = *config;
    bool encoded = config->format == GPU_SURFACE_FORMAT_EDR_P3;
    if (encoded) {
        native.format = WGPUTextureFormat_RGBA16Float;
    }
    bool supported = native.format == WGPUTextureFormat_BGRA8Unorm
        || native.format == WGPUTextureFormat_RGBA16Float;
    if (supported) {
        procs.surfaceConfigure(surface, &native);
    } else {
        procs.deviceInjectError(config->device, WGPUErrorType_Validation,
            {"format has no advertised Garden presentation mode", WGPU_STRLEN});
    }
    if (garden_surface_color(gLayer, supported, encoded)) {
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
        garden_surface_color(gLayer, 0, 0);
    }
}

Stream* stream_at(uint32_t stream) {
    if (stream < 1 || stream > GPU_STREAMS_MAX || gStreams == nullptr) {
        return nullptr;
    }
    return &gStreams[stream - 1];
}

// ---- Shared textures (cell/gpu.h, GPU_SHARE; docs/m7.md 6) -----------------
//
// One stream shows what another draws. Each has a device of its own, so
// each has an ordinary texture of its own device, under the handle its
// client reserved, and the picture goes from the one to the other through
// an IOSurface that both devices import as shared texture memory: a copy
// into it on the device that draws, at its GPU_PRESENT, and a copy out of
// it on the device that shows. A client names neither the surface nor the
// memory, which Dawn's wire has no objects for: they are the shim's.
//
// Dawn takes a texture of shared memory between a BeginAccess and an
// EndAccess, and an access ends with a fence, an MTLSharedEvent and the
// value it has when the access's work is done, which the next access on
// the other device is begun with. So the two copies never meet in the
// surface, whichever the GPU runs first.
//
// A copy that waits for a fence holds up every command its queue is given
// after it. The copy out is therefore submitted when the copy in is done,
// which Metal says (pass, passed): the stream that shows waits for none of
// the other's work, however long the other's frame takes on the GPU. The
// copy in waits at most for the copy out before it. One picture is under
// way at a time, and a present that comes meanwhile is passed after it, as
// the texture is by then.
//
// The copy in is made at the present whether or not a texture shows the
// surface yet. One that comes to show it when the surface's picture is
// whole has the copy out at its own GPU_SHARE, before every command its
// stream sends after: a client that gives its canvas another texture has
// that texture's picture in the first frame drawn with it, unless its draw
// is still under way on the GPU then, in which case that frame has none.
//
// Any number of textures show one, each with a copy out of its own: a
// compositor that makes a canvas's texture anew has the one before for a
// frame more (src/std/scene/store.g, sync), and both name the client's.
// Each copy out of a picture begins after the one before it, by that
// one's fence, whatever device made it: the copy in that follows waits
// for the last and so for them all.
//
// A texture names a stream by its number, which the next client in that
// place has too. So it names a stream that is open, and no stream once
// that one is over (shares_over): it keeps the last picture, and what
// the next stream of the number draws is not its to show.
//
// Both tables are the ring thread's alone.

// A fence as it crosses devices.
struct Fence {
    void*    event = nullptr; // an MTLSharedEvent, retained
    uint64_t value = 0;

    void set(void* e, uint64_t v) {
        if (e != nullptr) {
            CFRetain(e);
        }
        if (event != nullptr) {
            CFRelease(event);
        }
        event = e;
        value = v;
    }
};

// One device's hold on the surface: the memory, its texture, and the other
// device's event as a fence of this one, imported once.
struct Hold {
    wgpu::SharedTextureMemory memory;
    wgpu::Texture             texture;
    void*                     event = nullptr;
    wgpu::SharedFence         fence;
};

// A texture a stream draws for another (GPU_SHARE with from 0).
struct Writer {
    uint32_t      stream = 0; // 0: the entry is free
    uint32_t      id = 0, generation = 0, width = 0, height = 0;
    uint32_t      use = 0; // counts the entry's uses: a callback of an earlier one is nobody's
    wgpu::Device  device;
    wgpu::Queue   queue;
    wgpu::Texture own; // what the stream draws on
    IOSurfaceRef  surface = nullptr;
    Hold          hold;
    Fence         after;               // how the last copy in ended
    Fence         read;                // and the last copy out, by any texture that showed it
    bool          shown = false;       // which was of the picture the surface has
    bool          initialized = false; // the surface has a picture
    bool          busy = false;        // a copy in is under way
    bool          done = false;        // and Metal said it is done
    bool          again = false;       // a present waits for it
    uint64_t      since = 0;           // when the first present not yet under way came, ns
    uint64_t      asked = 0;           // and the one under way
    uint64_t      presents = 0, passes = 0;
    Stat          to_shown; // ns from a present to its copy out
};

// A texture that shows another stream's.
struct Reader {
    uint32_t      stream = 0;
    uint32_t      from = 0, from_id = 0, from_generation = 0, width = 0, height = 0;
    wgpu::Device  device;
    wgpu::Queue   queue;
    wgpu::Texture own;
    Hold          hold;
    int           writer = -1; // what it shows, in gWriters
};

// A stream shows as many as it likes of what the streams it vouched for
// draw, and one that gives a canvas another texture has both for a frame
// (src/std/scene/store.g, sync): twice what all streams draw.
constexpr uint32_t kShares = GPU_STREAMS_MAX * GPU_SHARES_MAX;
Writer             gWriters[kShares];
Reader             gReaders[2 * kShares];
uint32_t           gPresented; // a bit a stream: it shows a texture with a new picture

void wake_when_done(WGPUQueue queue);

// What a shared texture is on either device. The stream that draws
// renders into it, the one that shows binds it, and both are copied. One
// of a size out of range is Dawn's error texture, with no error of its
// own: the caller says it.
wgpu::Texture ordinary(const wgpu::Device& device, uint32_t width, uint32_t height, bool sized) {
    wgpu::TextureDescriptor desc;
    desc.size = {width, height, 1};
    desc.format = wgpu::TextureFormat::RGBA16Float;
    desc.usage = wgpu::TextureUsage::RenderAttachment | wgpu::TextureUsage::CopySrc
        | wgpu::TextureUsage::CopyDst | wgpu::TextureUsage::TextureBinding;
    return sized ? device.CreateTexture(&desc) : device.CreateErrorTexture(&desc);
}

// An IOSurface that Dawn's Metal backend takes for RGBA16Float.
IOSurfaceRef surface_of(uint32_t width, uint32_t height) {
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(
        nullptr, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    auto set = [&](CFStringRef key, int32_t v) {
        CFNumberRef n = CFNumberCreate(nullptr, kCFNumberSInt32Type, &v);
        CFDictionarySetValue(d, key, n);
        CFRelease(n);
    };
    set(kIOSurfaceWidth, static_cast<int32_t>(width));
    set(kIOSurfaceHeight, static_cast<int32_t>(height));
    set(kIOSurfacePixelFormat, static_cast<int32_t>(kCVPixelFormatType_64RGBAHalf));
    set(kIOSurfaceBytesPerElement, 8);
    IOSurfaceRef surface = IOSurfaceCreate(d);
    CFRelease(d);
    return surface;
}

// The surface as a texture of device: one it copies into, or, for reads,
// one it only copies from, which Dawn then takes as read.
bool hold_of(Hold* h, const wgpu::Device& device, IOSurfaceRef surface, uint32_t width,
             uint32_t height, bool reads) {
    wgpu::SharedTextureMemoryIOSurfaceDescriptor io;
    io.ioSurface = surface;
    wgpu::SharedTextureMemoryDescriptor desc;
    desc.nextInChain = &io;
    h->memory = device.ImportSharedTextureMemory(&desc);
    wgpu::TextureDescriptor texture;
    texture.size = {width, height, 1};
    texture.format = wgpu::TextureFormat::RGBA16Float;
    texture.usage = reads ? wgpu::TextureUsage::CopySrc
                          : wgpu::TextureUsage::CopySrc | wgpu::TextureUsage::CopyDst;
    h->texture = h->memory.CreateTexture(&texture);
    // A surface Dawn did not take is a memory of no format.
    wgpu::SharedTextureMemoryProperties properties;
    h->memory.GetProperties(&properties);
    return properties.format == wgpu::TextureFormat::RGBA16Float;
}

// An access begins after the other device's last, whose fence wait is.
// Dawn's descriptor has no defaults for its counts.
bool begin(Hold* h, const wgpu::Device& device, const Fence& wait, bool initialized) {
    wgpu::SharedTextureMemoryBeginAccessDescriptor desc;
    desc.initialized = initialized;
    desc.concurrentRead = false;
    desc.fenceCount = 0;
    desc.fences = nullptr;
    desc.signaledValueCount = 0;
    desc.signaledValues = nullptr;
    uint64_t value = wait.value;
    if (wait.event != nullptr) {
        if (h->event != wait.event) {
            wgpu::SharedFenceMTLSharedEventDescriptor metal;
            metal.sharedEvent = wait.event;
            wgpu::SharedFenceDescriptor fence;
            fence.nextInChain = &metal;
            h->fence = device.ImportSharedFence(&fence);
            h->event = wait.event;
        }
        desc.fenceCount = 1;
        desc.fences = &h->fence;
        desc.signaledValueCount = 1;
        desc.signaledValues = &value;
    }
    return static_cast<bool>(h->memory.BeginAccess(h->texture, &desc));
}

// The access ends: its fence into after, and whether it ended. The
// device's own event is the last of those Dawn gives: one it was begun
// with and did not wait on comes back before it.
bool end(Hold* h, Fence* after) {
    wgpu::SharedTextureMemoryEndAccessState state;
    if (!h->memory.EndAccess(h->texture, &state)) {
        return false;
    }
    for (size_t i = 0; i < state.fenceCount; i++) {
        wgpu::SharedFenceMTLSharedEventExportInfo metal;
        wgpu::SharedFenceExportInfo info;
        info.nextInChain = &metal;
        state.fences[i].ExportInfo(&info);
        after->set(metal.sharedEvent, state.signaledValues[i]);
    }
    return true;
}

void copy(const wgpu::Device& device, const wgpu::Queue& queue, const wgpu::Texture& from,
          const wgpu::Texture& to, uint32_t width, uint32_t height) {
    wgpu::CommandEncoder       encoder = device.CreateCommandEncoder();
    wgpu::TexelCopyTextureInfo source;
    source.texture = from;
    wgpu::TexelCopyTextureInfo destination;
    destination.texture = to;
    wgpu::Extent3D size = {width, height, 1};
    encoder.CopyTextureToTexture(&source, &destination, &size);
    wgpu::CommandBuffer commands = encoder.Finish();
    queue.Submit(1, &commands);
}

// Metal says a copy in is done, inside garden_gpu_events on the ring's
// thread: key names the entry and the use of it the copy was for.
void passed(WGPUQueueWorkDoneStatus, WGPUStringView, void* key, void*) {
    uintptr_t k = reinterpret_cast<uintptr_t>(key);
    Writer*   w = &gWriters[(k >> 32) % kShares];
    if (w->stream != 0 && w->use == static_cast<uint32_t>(k) && w->busy) {
        w->done = true;
    }
}

// The picture in w's texture, as its stream's commands so far left it,
// into the surface. w has no copy under way.
void pass(Writer* w) {
    w->again = false;
    w->asked = w->since;
    if (!begin(&w->hold, w->device, w->read, w->initialized)) {
        return;
    }
    copy(w->device, w->queue, w->own, w->hold.texture, w->width, w->height);
    (void)end(&w->hold, &w->after);
    w->shown = false;
    w->initialized = true;
    w->busy = true;
    WGPUQueueWorkDoneCallbackInfo info = WGPU_QUEUE_WORK_DONE_CALLBACK_INFO_INIT;
    info.mode = WGPUCallbackMode_AllowProcessEvents;
    info.callback = passed;
    info.userdata1 = reinterpret_cast<void*>(
        (static_cast<uintptr_t>(w - gWriters) << 32) | static_cast<uintptr_t>(w->use));
    (void)dawn::native::GetProcs().queueOnSubmittedWorkDone(w->queue.Get(), info);
    wake_when_done(w->queue.Get());
}

// The surface's picture, which is whole, into r, which shows w, on the
// queue of r's stream, which is then told (garden_gpu_presented). It
// begins after the copy in, or after the copy out of that picture before
// this one. A picture counts as passed once, however many textures have
// it.
bool pass_to(Writer* w, Reader* r) {
    if (!begin(&r->hold, r->device, w->shown ? w->read : w->after, true)) {
        return false;
    }
    copy(r->device, r->queue, r->hold.texture, r->own, r->width, r->height);
    if (end(&r->hold, &w->read) && !w->shown) {
        w->shown = true;
        w->passes++;
    }
    gPresented |= 1u << (r->stream - 1);
    return true;
}

// The same into every texture that shows w: whether one had it.
bool pass_out(Writer* w) {
    bool passed = false;
    for (Reader& r : gReaders) {
        if (r.stream != 0 && r.writer == w - gWriters && pass_to(w, &r)) {
            passed = true;
        }
    }
    return passed;
}

// After Dawn's events: each copy in that is done is followed by the copy
// out, when a texture shows the surface; and a present that waited is
// passed.
void pass_on() {
    for (Writer& w : gWriters) {
        if (w.stream == 0 || !w.done) {
            continue;
        }
        w.done = false;
        w.busy = false;
        if (pass_out(&w)) {
            stat_add(&w.to_shown, now_ns() - w.asked);
        }
        if (w.again) {
            pass(&w);
        }
    }
}

// The two have one size and r shows nothing yet: r shows w from here,
// beside whatever else does, and has the surface's picture now when that
// is whole. One whose copy in is under way has it when that is done
// (pass_on).
void attach(Writer* w, Reader* r) {
    if (r->writer >= 0 || w->width != r->width || w->height != r->height) {
        return;
    }
    if (!hold_of(&r->hold, r->device, w->surface, r->width, r->height, true)) {
        r->hold = {};
        return;
    }
    r->writer = static_cast<int>(w - gWriters);
    if (w->initialized && !w->busy) {
        (void)pass_to(w, r);
    }
}

void end_reader(Reader* r) {
    *r = {};
}

void end_writer(Writer* w) {
    for (Reader& r : gReaders) { // their textures stay, with the last picture
        if (r.stream != 0 && r.writer == w - gWriters) {
            r.hold = {};
            r.writer = -1;
        }
    }
    fprintf(stderr,
            "vzrun: gpu: stream %u's shared texture %u, %u x %u: %llu presents, %llu pictures "
            "passed, a present to its copy for the stream that shows it: min %llu, mean %llu, "
            "max %llu us\n",
            w->stream, w->id, w->width, w->height, (unsigned long long)w->presents,
            (unsigned long long)w->passes, (unsigned long long)(w->to_shown.min / 1000),
            (unsigned long long)(w->to_shown.sum / (w->to_shown.n != 0 ? w->to_shown.n : 1) / 1000),
            (unsigned long long)(w->to_shown.max / 1000));
    w->after.set(nullptr, 0);
    w->read.set(nullptr, 0);
    CFRelease(w->surface);
    uint32_t use = w->use;
    *w = {};
    w->use = use;
}

// A stream's server let go of a texture: when it is a shared one, by its
// client's release or at the stream's end, that side is over.
void texture_release(WGPUTexture texture) {
    for (Writer& w : gWriters) {
        if (w.stream != 0 && w.own.Get() == texture) {
            end_writer(&w);
        }
    }
    for (Reader& r : gReaders) {
        if (r.stream != 0 && r.own.Get() == texture) {
            end_reader(&r);
        }
    }
    dawn::native::GetProcs().textureRelease(texture);
}

// A stream is over: what it drew for others and what it showed. What
// showed a texture of its own names no stream from here on: the number is
// the next client's in the stream's place, whose textures are not that
// one's to show.
void shares_over(uint32_t stream) {
    for (Writer& w : gWriters) {
        if (w.stream == stream) {
            end_writer(&w);
        }
    }
    for (Reader& r : gReaders) {
        if (r.stream == stream) {
            end_reader(&r);
        } else if (r.stream != 0 && r.from == stream) {
            r.from = GPU_SHARE_NOBODY;
        }
    }
    gPresented &= ~(1u << (stream - 1));
}

// GPU_SHARE with from 0: own is drawn by stream for another to show.
void draws(uint32_t stream, const struct gpu_share* share, const wgpu::Device& device,
           const wgpu::Texture& own) {
    uint32_t count = 0;
    Writer*  w = nullptr;
    for (Writer& each : gWriters) {
        count += each.stream == stream ? 1 : 0;
        if (each.stream == 0 && w == nullptr) {
            w = &each;
        }
    }
    IOSurfaceRef surface = count < GPU_SHARES_MAX ? surface_of(share->width, share->height)
                                                  : nullptr;
    Hold hold;
    if (w == nullptr || surface == nullptr
        || !hold_of(&hold, device, surface, share->width, share->height, false))
    {
        device.InjectError(wgpu::ErrorType::Validation,
                           count < GPU_SHARES_MAX
                               ? "no shared memory for a texture drawn for another stream"
                               : "more textures drawn for another stream than GPU_SHARES_MAX");
        if (surface != nullptr) {
            CFRelease(surface);
        }
        return;
    }
    // A stream has GPU_SHARES_MAX of the entries at most, so one was free.
    w->stream = stream;
    w->use++;
    w->id = share->texture_id;
    w->generation = share->texture_generation;
    w->width = share->width;
    w->height = share->height;
    w->device = device;
    w->queue = device.GetQueue();
    w->own = own;
    w->surface = surface;
    w->hold = hold;
    for (Reader& r : gReaders) { // those that came first
        if (r.stream != 0 && r.from == stream && r.from_id == w->id
            && r.from_generation == w->generation)
        {
            attach(w, &r);
        }
    }
}

// GPU_SHARE that names another stream's texture: own shows it.
void shows(uint32_t stream, const struct gpu_share* share, const wgpu::Device& device,
           const wgpu::Texture& own) {
    Reader* r = nullptr;
    for (Reader& each : gReaders) {
        if (each.stream == 0 && r == nullptr) {
            r = &each;
        }
    }
    if (r == nullptr) {
        device.InjectError(wgpu::ErrorType::Validation,
                           "more textures that show another stream's than the service holds");
        return;
    }
    r->stream = stream;
    r->from = share->from;
    r->from_id = share->from_texture_id;
    r->from_generation = share->from_texture_generation;
    r->width = share->width;
    r->height = share->height;
    r->device = device;
    r->queue = device.GetQueue();
    r->own = own;
    for (Writer& w : gWriters) {
        if (w.stream == r->from && w.id == r->from_id && w.generation == r->from_generation) {
            attach(&w, r);
        }
    }
}

void drop(Stream* s) {
    shares_over(static_cast<uint32_t>(s - gStreams) + 1); // before its devices go with its server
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

// Every device of a stream's has the two features a shared texture takes
// when its adapter has both, as Metal's has and the Null backend's has
// not. Dawn's wire lets no client ask for them and lets a server add
// them (src/dawn/wire/SupportedFeatures.cpp): what they give is the
// server's side's to call, and no client's.
WGPUFuture request_device(WGPUAdapter adapter,
                          WGPUDeviceDescriptor const* descriptor,
                          WGPURequestDeviceCallbackInfo info) {
    const auto&          procs = dawn::native::GetProcs();
    WGPUDeviceDescriptor with = WGPU_DEVICE_DESCRIPTOR_INIT;
    if (descriptor != nullptr) {
        with = *descriptor;
    }
    std::vector<WGPUFeatureName> features(with.requiredFeatures,
                                          with.requiredFeatures + with.requiredFeatureCount);
    if (procs.adapterHasFeature(adapter, WGPUFeatureName_SharedTextureMemoryIOSurface)
        && procs.adapterHasFeature(adapter, WGPUFeatureName_SharedFenceMTLSharedEvent))
    {
        features.push_back(WGPUFeatureName_SharedTextureMemoryIOSurface);
        features.push_back(WGPUFeatureName_SharedFenceMTLSharedEvent);
    }
    with.requiredFeatures = features.data();
    with.requiredFeatureCount = features.size();
    return procs.adapterRequestDevice(adapter, &with, info);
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
// two after which work is done, a device's request and a texture's
// release, for the shared textures, and with wgpu=null the adapter's
// request (above).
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
    gProcs.adapterRequestDevice = request_device;
    gProcs.textureRelease = texture_release;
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
    gSaid.modes = GPU_MODE_SDR_SRGB | GPU_MODE_EDR_LINEAR_P3 | GPU_MODE_EDR_P3;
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

int garden_gpu_share(uint32_t stream, const struct gpu_share* share) {
    Stream* s = stream_at(stream);
    if (s == nullptr || s->server == nullptr) {
        return GPU_GONE_NO_STREAM;
    }
    WGPUDevice of = s->server->GetDevice(share->device_id, share->device_generation);
    if (of == nullptr) {
        drop(s);
        return GPU_GONE_WIRE;
    }
    wgpu::Device device(of);
    bool         sized = share->width >= 1 && share->width <= GPU_SHARE_SIDE_MAX
        && share->height >= 1 && share->height <= GPU_SHARE_SIDE_MAX;
    // A size out of range is an error texture, which is one to inject as
    // any: the handle is the client's either way. The error is said here
    // and not left to the device, which takes the size when it was asked
    // for larger limits.
    wgpu::Texture own = ordinary(device, share->width, share->height, sized);
    if (!s->server->InjectTexture(own.Get(), {share->texture_id, share->texture_generation},
                                  {share->device_id, share->device_generation}))
    {
        drop(s);
        return GPU_GONE_WIRE;
    }
    if (!sized) {
        device.InjectError(wgpu::ErrorType::Validation,
                           "a shared texture's side is 1 to GPU_SHARE_SIDE_MAX pixels");
        return 0;
    }
    if (!device.HasFeature(wgpu::FeatureName::SharedTextureMemoryIOSurface)) {
        return 0; // wgpu=null, which keeps no contents
    }
    Stream* from = stream_at(share->from);
    if (share->from == 0) {
        draws(stream, share, device, own);
    } else if (share->from != stream && from != nullptr && from->server != nullptr) {
        shows(stream, share, device, own); // a stream that is open: stream_at knows no other
    }
    return 0;
}

int garden_gpu_present(uint32_t stream, uint32_t texture_id) {
    Stream* s = stream_at(stream);
    if (s == nullptr || s->server == nullptr) {
        return GPU_GONE_NO_STREAM;
    }
    for (Writer& w : gWriters) {
        if (w.stream == stream && w.id == texture_id) {
            w.presents++;
            if (!w.again) {
                w.since = now_ns();
            }
            if (w.busy) {
                w.again = true;
            } else {
                pass(&w);
            }
        }
    }
    return 0;
}

uint32_t garden_gpu_presented(void) {
    for (uint32_t k = 0; k < GPU_STREAMS_MAX; k++) {
        if ((gPresented & (1u << k)) != 0) {
            gPresented &= ~(1u << k);
            return k + 1;
        }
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
    pass_on();
    for (uint32_t k = 0; k < GPU_STREAMS_MAX; k++) {
        if (gStreams[k].server != nullptr) {
            (void)gStreams[k].out->Flush(); // a ring that failed is gpuring.c's to see, in emit
        }
    }
    return more ? 1 : 0;
}
