// Native Pi host. Only the ring (fd 4) and its doorbell (3) cross from
// Bedrock. The KMS helper retains the DRM primary and passes two dma-bufs
// (5, 6) and a sequenced flip socket (7). All Dawn calls run on this thread.
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <poll.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include <vector>

#include "dawn/dawn_proc.h"
#include "dawn/native/DawnNative.h"
#include "dawn/native/OpenGLBackend.h"
#include "dawn/webgpu_cpp.h"
#include "host/macos/wire.h"
extern "C" {
#include "host/macos/gpuring.h"
}

static_assert(GPU_DAWN == 7895);
namespace {
constexpr uint32_t width = 1280, height = 720, period = 16666667;
constexpr int      flipSocket = 7;
constexpr auto     half = wgpu::TextureFormat::RGBA16Float;
using Usage = wgpu::TextureUsage;

[[noreturn]] void fail(const char* message) {
    fprintf(stderr, "gpu: %s\n", message);
    _Exit(1);
}

uint64_t now() {
    timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts))
        fail("monotonic clock");
    return uint64_t(ts.tv_sec) * 1000000000 + ts.tv_nsec;
}

Stream         streams[GPU_STREAMS_MAX];
DawnProcTable  procs;
wgpu::Instance instance;
EGLDisplay     display;
uint32_t       stride, owner, presents;
uint8_t        nextBuffer;
int            inspector = -1;

struct Surface {
    wgpu::Device         device;
    wgpu::Texture        scene;
    wgpu::TextureView    views[2];
    wgpu::RenderPipeline pipeline;
    wgpu::BindGroup      bind;
} panel;

// Wait only for the host's fence. Running wire callbacks recursively
// inside HandleCommands could invalidate a server's object table.
bool complete(const wgpu::Queue& queue) {
    bool ok = false;
    auto future = queue.OnSubmittedWorkDone(
        wgpu::CallbackMode::WaitAnyOnly, [&ok](wgpu::QueueWorkDoneStatus status, wgpu::StringView) {
            ok = status == wgpu::QueueWorkDoneStatus::Success;
        });
    if (instance.WaitAny(future, 5000000000) != wgpu::WaitStatus::Success)
        fail("queue fence timeout");
    return ok;
}

wgpu::Texture wrap(
    const wgpu::Device&            device,
    EGLImage                       image,
    const wgpu::TextureDescriptor& desc,
    bool                           initialized) {
    dawn::native::opengl::ExternalImageDescriptorEGLImage ext;
    ext.cTextureDescriptor = reinterpret_cast<const WGPUTextureDescriptor*>(&desc);
    ext.image = image;
    ext.isInitialized = initialized;
    return wgpu::Texture::Acquire(dawn::native::opengl::WrapExternalEGLImage(device.Get(), &ext));
}

wgpu::TextureView scanout(int fd) {
    EGLAttrib attrs[] = {
        EGL_WIDTH,
        height,
        EGL_HEIGHT,
        width,
        EGL_LINUX_DRM_FOURCC_EXT,
        0x34324241, // AB24
        EGL_DMA_BUF_PLANE0_FD_EXT,
        fd,
        EGL_DMA_BUF_PLANE0_OFFSET_EXT,
        0,
        EGL_DMA_BUF_PLANE0_PITCH_EXT,
        stride,
        EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT,
        0,
        EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT,
        0,
        EGL_NONE
    };
    auto image = eglCreateImage(display, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, nullptr, attrs);
    if (!image)
        fail("EGL scanout import");
    wgpu::TextureDescriptor desc;
    desc.size = { height, width, 1 };
    desc.format = wgpu::TextureFormat::RGBA8Unorm;
    desc.usage = Usage::RenderAttachment;
    auto texture = wrap(panel.device, image, desc, false);
    if (!eglDestroyImage(display, image) || !texture)
        fail("Dawn scanout import");
    return texture.CreateView();
}

void pipeline() {
    panel.views[0] = scanout(5);
    panel.views[1] = scanout(6);
    FILE* file = fopen("/gpu/sdr.wgsl", "r");
    if (!file)
        fail("open SDR shader");
    char   code[16384];
    size_t n = fread(code, 1, sizeof code, file);
    if (ferror(file) || !n || n == sizeof code || fclose(file))
        fail("read SDR shader");
    wgpu::ShaderSourceWGSL source;
    source.code = { code, n };
    wgpu::ShaderModuleDescriptor shader;
    shader.nextInChain = &source;
    auto                   module = panel.device.CreateShaderModule(&shader);
    wgpu::ColorTargetState target;
    target.format = wgpu::TextureFormat::RGBA8Unorm;
    wgpu::ConstantEntry rotate;
    rotate.key = "clockwise";
    rotate.value = 1;
    wgpu::FragmentState fragment;
    fragment.module = module;
    fragment.constantCount = 1;
    fragment.constants = &rotate;
    fragment.targetCount = 1;
    fragment.targets = &target;
    wgpu::RenderPipelineDescriptor desc;
    desc.vertex.module = module;
    desc.fragment = &fragment;
    panel.pipeline = panel.device.CreateRenderPipeline(&desc);
}

void configure(WGPUSurface, const WGPUSurfaceConfiguration* config) {
    wgpu::Device device(config->device);
    if (config->format != WGPUTextureFormat_RGBA16Float || !config->width || !config->height
        || config->width > GPU_SHARE_SIDE_MAX || config->height > GPU_SHARE_SIDE_MAX)
    {
        panel = {};
        device.InjectError(wgpu::ErrorType::Validation, "unsupported Pi panel configuration");
        return;
    }
    if (panel.device.Get() != config->device) {
        panel = {};
        panel.device = device;
        pipeline();
    }
    wgpu::TextureDescriptor desc;
    desc.size = { config->width, config->height, 1 };
    desc.format = half;
    desc.usage = Usage(config->usage) | Usage::TextureBinding;
    if (inspector >= 0)
        desc.usage |= Usage::CopySrc;
    desc.viewFormatCount = config->viewFormatCount;
    desc.viewFormats = reinterpret_cast<const wgpu::TextureFormat*>(config->viewFormats);
    panel.scene = device.CreateTexture(&desc);
    wgpu::BindGroupEntry entry;
    entry.textureView = panel.scene.CreateView();
    wgpu::BindGroupDescriptor bind;
    bind.layout = panel.pipeline.GetBindGroupLayout(0);
    bind.entryCount = 1;
    bind.entries = &entry;
    panel.bind = device.CreateBindGroup(&bind);
}

struct Timing {
    uint64_t ready, first, second, last, flips, copies;
    double   intervals[256];
    size_t   count;
    void     flipped() {
        uint64_t t = now();
        if (++flips == 1)
            first = t;
        if (flips == 2)
            second = t;
        if (last && t - last < 500000000)
            intervals[count++ % 256] = (t - last) / 1e6;
        last = t;
    }
} timing;

WGPUStatus present(WGPUSurface) {
    ++presents;
    if (!panel.scene)
        return WGPUStatus_Error;
    auto                            encoder = panel.device.CreateCommandEncoder();
    wgpu::RenderPassColorAttachment color;
    color.view = panel.views[nextBuffer];
    color.loadOp = wgpu::LoadOp::Clear;
    color.storeOp = wgpu::StoreOp::Store;
    wgpu::RenderPassDescriptor desc;
    desc.colorAttachmentCount = 1;
    desc.colorAttachments = &color;
    auto pass = encoder.BeginRenderPass(&desc);
    pass.SetPipeline(panel.pipeline);
    pass.SetBindGroup(0, panel.bind);
    pass.Draw(3);
    pass.End();
    auto commands = encoder.Finish();
    auto queue = panel.device.GetQueue();
    queue.Submit(1, &commands);
    if (!complete(queue))
        return WGPUStatus_Error;
    uint8_t ack;
    if (write(flipSocket, &nextBuffer, 1) != 1 || recv(flipSocket, &ack, 1, MSG_TRUNC) != 1
        || ack != nextBuffer)
        fail("panel flip failed");
    nextBuffer ^= 1;
    timing.flipped();
    return WGPUStatus_Success;
}

WGPUFuture adapter(
    WGPUInstance                     inst,
    const WGPURequestAdapterOptions* requested,
    WGPURequestAdapterCallbackInfo   callback) {
    WGPURequestAdapterOptions options = WGPU_REQUEST_ADAPTER_OPTIONS_INIT;
    if (requested)
        options = *requested;
    options.compatibleSurface = nullptr;
    options.backendType = WGPUBackendType_OpenGLES;
    options.featureLevel = WGPUFeatureLevel_Compatibility;
    dawn::native::opengl::RequestAdapterOptionsGetGLProc gl;
    gl.getProc = eglGetProcAddress;
    gl.display = display;
    gl.nextInChain = reinterpret_cast<const wgpu::ChainedStruct*>(options.nextInChain);
    options.nextInChain = reinterpret_cast<WGPUChainedStruct*>(&gl);
    return dawn::native::GetProcs().instanceRequestAdapter(inst, &options, callback);
}

WGPUFuture device(
    WGPUAdapter a, const WGPUDeviceDescriptor* desc, WGPURequestDeviceCallbackInfo cb) {
    const auto&     native = dawn::native::GetProcs();
    WGPUAdapterInfo info = WGPU_ADAPTER_INFO_INIT;
    if (native.adapterGetInfo(a, &info) != WGPUStatus_Success)
        fail("could not read adapter");
    fprintf(stderr, "gpu: backend %u adapter %.*s (%.*s)\n", unsigned(info.backendType),
            int(info.device.length), info.device.data, int(info.description.length), info.description.data);
    if (info.backendType != WGPUBackendType_OpenGLES || info.device.length < 4
        || (memcmp(info.device.data, "v3d-", 4) && memcmp(info.device.data, "V3D ", 4)))
        fail("expected V3D GLES adapter");
    native.adapterInfoFreeMembers(info);
    return native.adapterRequestDevice(a, desc, cb);
}

// Shared pictures stay on the GPU. Each writer owns one private EGL
// image. Only copies from/to ordinary wire textures are visible to cells.
struct Share {
    uint32_t      stream;
    gpu_share     name;
    wgpu::Device  device;
    wgpu::Texture texture, bridge;
    EGLImage      image;
    bool          painted;
};
constexpr size_t shares = GPU_STREAMS_MAX * GPU_SHARES_MAX;
Share            writers[shares], readers[2 * shares];
uint32_t         updated;

EGLImage allocate_image(uint32_t w, uint32_t h) {
    static EGLContext context;
    if (!context) {
        const EGLint attrs[] = {
            EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT, EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_NONE
        };
        EGLConfig config;
        int       count;
        if (!eglChooseConfig(display, attrs, &config, 1, &count) || !count)
            return nullptr;
        const EGLint version[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
        context = eglCreateContext(display, config, EGL_NO_CONTEXT, version);
        if (!context)
            return nullptr;
    }
    if (!eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, context))
        return nullptr;
    GLuint tex = 0;
    glGenTextures(1, &tex);
    glBindTexture(GL_TEXTURE_2D, tex);
    glTexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA16F, w, h);
    EGLImage image = nullptr;
    if (glGetError() == GL_NO_ERROR)
        image = eglCreateImage(
            display,
            context,
            EGL_GL_TEXTURE_2D,
            reinterpret_cast<EGLClientBuffer>(uintptr_t(tex)),
            nullptr);
    glDeleteTextures(1, &tex);
    if (!eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT))
        fail("release EGL context");
    return image;
}

void retire(Share& s) {
    if (!s.name.from) {
        for (auto& r : readers) {
            if (r.stream && r.name.from == s.stream && r.name.from_texture_id == s.name.texture_id
                && r.name.from_texture_generation == s.name.texture_generation)
            {
                r.bridge = nullptr;
                r.name.from = GPU_SHARE_NOBODY;
            }
        }
        if (s.image && !eglDestroyImage(display, s.image))
            fail("release shared image");
    }
    s = {};
}

void release_texture(WGPUTexture texture) {
    if (texture) {
        for (auto& w : writers)
            if (w.texture.Get() == texture)
                retire(w);
        for (auto& r : readers)
            if (r.texture.Get() == texture)
                retire(r);
    }
    dawn::native::GetProcs().textureRelease(texture);
}

bool transfer(Share& s, bool writing) {
    wgpu::TexelCopyTextureInfo source, dest;
    source.texture = writing ? s.texture : s.bridge;
    dest.texture = writing ? s.bridge : s.texture;
    wgpu::Extent3D size{ s.name.width, s.name.height, 1 };
    auto           encoder = s.device.CreateCommandEncoder();
    encoder.CopyTextureToTexture(&source, &dest, &size);
    auto commands = encoder.Finish();
    auto queue = s.device.GetQueue();
    queue.Submit(1, &commands);
    return complete(queue);
}

void show(Share& w, Share& r) {
    if (!w.painted || !r.stream || r.name.from != w.stream
        || r.name.from_texture_id != w.name.texture_id
        || r.name.from_texture_generation != w.name.texture_generation
        || w.name.width != r.name.width || w.name.height != r.name.height)
        return;
    if (!r.bridge) {
        wgpu::TextureDescriptor desc;
        desc.size = { r.name.width, r.name.height, 1 };
        desc.format = half;
        desc.usage = Usage::CopySrc;
        r.bridge = wrap(r.device, w.image, desc, true);
    }
    if (r.bridge && transfer(r, false))
        updated |= 1u << (r.stream - 1);
}

void drop(uint32_t id) {
    auto& s = streams[id - 1];
    for (auto& w : writers)
        if (w.stream == id)
            retire(w);
    for (auto& r : readers) {
        if (r.stream == id)
            retire(r);
        else if (r.name.from == id)
            r.name.from = GPU_SHARE_NOBODY;
    }
    updated &= ~(1u << (id - 1));
    s.out->Discard();
    s.server.reset();
    s.out.reset();
    if (owner == id) {
        owner = presents = 0;
        panel = {};
    }
}

bool opened(uint32_t id) {
    return id && id <= GPU_STREAMS_MAX && streams[id - 1].server;
}

} // namespace

int garden_gpu_share(uint32_t id, const gpu_share* name) {
    if (!opened(id))
        return GPU_GONE_NO_STREAM;
    auto&                   server = streams[id - 1].server;
    wgpu::Device            d(server->GetDevice(name->device_id, name->device_generation));
    bool                    sized = name->width && name->height && name->width <= GPU_SHARE_SIDE_MAX
                                 && name->height <= GPU_SHARE_SIDE_MAX;
    wgpu::TextureDescriptor desc;
    desc.size = { name->width, name->height, 1 };
    desc.format = half;
    desc.usage = Usage::CopySrc | Usage::CopyDst | Usage::RenderAttachment | Usage::TextureBinding;
    wgpu::Texture t;
    if (d)
        t = sized ? d.CreateTexture(&desc) : d.CreateErrorTexture(&desc);
    if (!t
        || !server->InjectTexture(
            t.Get(),
            { name->texture_id, name->texture_generation },
            { name->device_id, name->device_generation }))
    {
        drop(id);
        return GPU_GONE_WIRE;
    }
    if (!sized) {
        d.InjectError(wgpu::ErrorType::Validation, "invalid shared texture size");
        return 0;
    }
    if (name->from && (name->from == id || !opened(name->from)))
        return 0;
    Share*   slot = nullptr;
    unsigned count = 0;
    Share*   table = name->from ? readers : writers;
    for (size_t i = 0; i < (name->from ? 2 * shares : shares); ++i) {
        if (!table[i].stream)
            slot = &table[i];
        if (table[i].stream == id)
            ++count;
    }
    if (!slot || (!name->from && count >= GPU_SHARES_MAX)) {
        d.InjectError(wgpu::ErrorType::Validation, "too many shared textures");
        return 0;
    }
    *slot = { id, *name, d, t, {}, nullptr, false };
    if (name->from) {
        for (auto& w : writers)
            show(w, *slot);
    }
    return 0;
}

int garden_gpu_present(uint32_t id, uint32_t texture) {
    if (!opened(id))
        return GPU_GONE_NO_STREAM;
    for (auto& w : writers) {
        if (w.stream != id || w.name.texture_id != texture)
            continue;
        if (!w.bridge) {
            if (!w.image)
                w.image = allocate_image(w.name.width, w.name.height);
            wgpu::TextureDescriptor desc;
            desc.size = { w.name.width, w.name.height, 1 };
            desc.format = half;
            desc.usage = Usage::CopyDst;
            if (w.image)
                w.bridge = wrap(w.device, w.image, desc, false);
        }
        if (!w.bridge || !transfer(w, true)) {
            w.device.InjectError(wgpu::ErrorType::Internal, "shared picture copy failed");
            return 0;
        }
        w.painted = true;
        for (auto& r : readers)
            show(w, r);
    }
    return 0;
}

uint32_t garden_gpu_presented() {
    if (!updated)
        return 0;
    uint32_t id = __builtin_ctz(updated) + 1;
    updated &= updated - 1;
    return id;
}

uint32_t garden_gpu_surface_stream() {
    return owner;
}
uint32_t garden_gpu_surface_now(gpu_surface* s) {
    *s = { width,  height,
           period, inspector < 0 ? 0u : GPU_SURFACE_HOST_CAPTURE,
           1,      GPU_MODE_EDR_LINEAR_P3,
           1 };
    return owner;
}

int garden_gpu_open(
    uint32_t        id,
    uint32_t        iid,
    uint32_t        igen,
    uint32_t        sid,
    uint32_t        sgen,
    garden_gpu_emit emit,
    void*           ctx,
    garden_gpu_done,
    gpu_surface* surface) {
    *surface = {};
    if (!id || id > GPU_STREAMS_MAX)
        return GPU_GONE_NO_SERVICE;
    if (opened(id)) {
        drop(id);
        return GPU_GONE_PROTOCOL;
    }
    auto& s = streams[id - 1];
    s.out = std::make_unique<Outbound>(id, emit, ctx);
    dawn::wire::WireServerDescriptor desc{};
    desc.procs = &procs;
    desc.serializer = s.out.get();
    desc.useSpontaneousCallbacks = false;
    s.server = std::make_unique<dawn::wire::WireServer>(desc);
    if (!s.server->InjectInstance(instance.Get(), { iid, igen })) {
        drop(id);
        return GPU_GONE_WIRE;
    }
    if (sid && stride && !owner) {
        if (!s.server->InjectSurface(
                reinterpret_cast<WGPUSurface>(&panel), { sid, sgen }, { iid, igen }))
        {
            drop(id);
            return GPU_GONE_WIRE;
        }
        owner = id;
        garden_gpu_surface_now(surface);
    }
    return 0;
}

int garden_gpu_wire(uint32_t id, const void* data, uint32_t size) {
    if (!opened(id))
        return GPU_GONE_NO_STREAM;
    if (!streams[id - 1].server->HandleCommands(static_cast<const volatile char*>(data), size)) {
        drop(id);
        return GPU_GONE_WIRE;
    }
    return 0;
}

int garden_gpu_vsync(uint32_t id) {
    if (!opened(id))
        return GPU_GONE_NO_STREAM;
    if (stride)
        return 0;
    drop(id);
    return GPU_GONE_NO_SERVICE;
}

uint32_t garden_gpu_presents(uint32_t id) {
    return id == owner ? presents : 0;
}
int garden_gpu_drawable_ready(uint32_t id) {
    return id == owner && panel.scene;
}
void garden_gpu_close(uint32_t id) {
    if (opened(id))
        drop(id);
}

int garden_gpu_events() {
    bool more = dawn::native::InstanceProcessEvents(instance.Get());
    for (auto& s : streams)
        if (s.server)
            s.out->Flush();
    return more;
}

namespace {
void write_reply(int fd, const void* data, size_t size) {
    auto* p = static_cast<const char*>(data);
    while (size) {
        ssize_t n = send(fd, p, size, MSG_NOSIGNAL);
        if (n <= 0)
            return;
        size -= n;
        p += n;
    }
}

void stats(int fd) {
    Timing t = timing;
    size_t n = std::min<size_t>(t.count, 256);
    std::sort(t.intervals, t.intervals + n);
    char buf[512];
    int  len = snprintf(
        buf,
        sizeof buf,
        "{\"readyMs\":%llu,\"firstMs\":%llu,\"secondMs\":%llu,"
        "\"flips\":%llu,\"copies\":%llu,"
        "\"intervals\":%zu,\"medianMs\":%.4f,\"p90Ms\":%.4f,"
        "\"p99Ms\":%.4f,\"maxMs\":%.4f}",
        (unsigned long long)(t.ready / 1000000),
        (unsigned long long)(t.first / 1000000),
        (unsigned long long)(t.second / 1000000),
        (unsigned long long)t.flips,
        (unsigned long long)t.copies,
        n,
        t.intervals[n / 2],
        t.intervals[n * 90 / 100],
        t.intervals[n * 99 / 100],
        t.intervals[n ? n - 1 : 0]);
    if (len > 0 && size_t(len) < sizeof buf)
        write_reply(fd, buf, len);
}

// Read back only on an explicit paired screenshot request.
void capture(int fd) {
    if (!timing.flips || !panel.scene)
        return;
    auto&    d = panel.device;
    uint32_t w = panel.scene.GetWidth(), h = panel.scene.GetHeight(), pitch = (w + 31) & ~31u;
    if (!w || !h || w > GPU_SHARE_SIDE_MAX || h > GPU_SHARE_SIDE_MAX)
        return;
    wgpu::BufferDescriptor desc;
    desc.size = uint64_t(pitch) * h * 8;
    desc.usage = wgpu::BufferUsage::CopyDst | wgpu::BufferUsage::MapRead;
    auto                       dst = d.CreateBuffer(&desc);
    wgpu::TexelCopyTextureInfo source;
    source.texture = panel.scene;
    wgpu::TexelCopyBufferInfo dest;
    dest.buffer = dst;
    dest.layout.bytesPerRow = pitch * 8;
    wgpu::Extent3D extent{ w, h, 1 };
    auto           encoder = d.CreateCommandEncoder();
    encoder.CopyTextureToBuffer(&source, &dest, &extent);
    auto command = encoder.Finish();
    d.GetQueue().Submit(1, &command);
    ++timing.copies;
    bool mapped = false;
    auto f = dst.MapAsync(
        wgpu::MapMode::Read,
        0,
        desc.size,
        wgpu::CallbackMode::WaitAnyOnly,
        [&mapped](wgpu::MapAsyncStatus s, wgpu::StringView) {
            mapped = s == wgpu::MapAsyncStatus::Success;
        });
    if (instance.WaitAny(f, 5000000000) != wgpu::WaitStatus::Success)
        fail("capture timeout");
    if (!mapped)
        return;
    auto* pixels = static_cast<const uint64_t*>(dst.GetConstMappedRange());
    if (pixels && w == width && h == height)
        write_reply(fd, pixels, desc.size);
    else if (pixels) {
        std::vector<uint64_t> out(width * height);
        for (unsigned y = 0; y < height; y++)
            for (unsigned x = 0; x < width; x++)
                out[y * width + x] = pixels
                    [((2 * y + 1) * h / (2 * height)) * pitch + (2 * x + 1) * w / (2 * width)];
        write_reply(fd, out.data(), out.size() * 8);
    }
    dst.Unmap();
}

void inspect() {
    int fd = accept(inspector, nullptr, nullptr);
    if (fd < 0)
        return;
    timeval timeout{ 2, 0 };
    uint8_t op;
    if (!setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout)
        && !setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof timeout)
        && read(fd, &op, 1) == 1)
    {
        if (!op)
            stats(fd);
        if (op == 1)
            capture(fd);
    }
    if (close(fd))
        fail("close inspector");
}

void start_inspector() {
    if (access("/metrics", F_OK) < 0)
        return;
    sockaddr_un addr{};
    addr.sun_family = AF_UNIX;
    strcpy(addr.sun_path, "/metrics/panel");
    inspector = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK, 0);
    if (inspector < 0 || bind(inspector, reinterpret_cast<sockaddr*>(&addr), sizeof addr)
        || chmod(addr.sun_path, 0666) || listen(inspector, 1))
        fail("bind inspector");
    timing.ready = now();
}
// A page flip supplies one tick. Return the wait in ms until the
// next tick, or zero when this call supplied one.
int tick(uint64_t t) {
    static uint64_t lastTick, count;
    if (timing.last <= lastTick && t < lastTick + period)
        return int((lastTick + period - t + 999999) / 1000000);
    lastTick = t;
    count = std::max(count + 1, t / period);
    gpuring_tick(count, count);
    return 0;
}
} // namespace

extern "C" void panel_poll(uint64_t t, int wantsTick) {
    static uint64_t nextInspection;
    if (inspector >= 0 && t >= nextInspection) {
        nextInspection = t + 1000000;
        inspect(); // Nonblocking accept, at most once per ms on a busy ring.
    }
    if (wantsTick)
        tick(t);
}

extern "C" int panel_wait(pollfd* fds, int wantsTick, int more) {
    pollfd          all[3] = { fds[0], fds[1], { inspector, POLLIN, 0 } };
    int             timeout = more ? 1 : -1;
    if (wantsTick) {
        int delay = tick(now());
        if (!delay)
            return 0;
        if (!more)
            timeout = delay;
    }
    int n = poll(all, 3, timeout);
    if (n < 0)
        return n;
    if (all[2].revents & POLLIN)
        inspect();
    fds[0].revents = all[0].revents;
    fds[1].revents = all[1].revents;
    return (fds[0].revents != 0) + (fds[1].revents != 0);
}

int main(int argc, char** argv) {
    if (argc == 2 && !strcmp(argv[1], "kms")) {
        if (recv(flipSocket, &stride, sizeof stride, MSG_TRUNC) != sizeof stride
            || stride < height * 4 || stride > 4096 || stride % 4)
            fail("invalid scanout stride");
        start_inspector();
    }
    auto* base = static_cast<uint8_t*>(
        mmap(nullptr, GPU_RING_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, 4, 0));
    if (base == MAP_FAILED || close(4))
        fail("map GPU ring");
    display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (!display || !eglInitialize(display, nullptr, nullptr))
        fail("initialize Mesa EGL");
    procs = dawn::native::GetProcs();
    dawnProcSetProcs(&dawn::native::GetProcs());
    wgpu::InstanceDescriptor desc;
    auto                     feature = wgpu::InstanceFeatureName::TimedWaitAny;
    desc.requiredFeatureCount = 1;
    desc.requiredFeatures = &feature;
    instance = wgpu::CreateInstance(&desc);
    if (!instance)
        fail("no Dawn instance");

    // Only WireServer sees these overrides. The surface is a host token,
    // never passed into Dawn native, including compatibleSurface above.
    procs.instanceRequestAdapter = adapter;
    procs.adapterRequestDevice = device;
    procs.textureRelease = release_texture;
    procs.surfaceAddRef = [](WGPUSurface) {};
    procs.surfaceRelease = [](WGPUSurface) {};
    procs.surfaceSetLabel = [](WGPUSurface, WGPUStringView) {};
    procs.surfaceGetCapabilities = [](WGPUSurface, WGPUAdapter, WGPUSurfaceCapabilities*) {
        return WGPUStatus_Error;
    };
    procs.surfaceConfigure = configure;
    procs.surfaceUnconfigure = [](WGPUSurface) { panel = {}; };
    procs.surfaceGetCurrentTexture = [](WGPUSurface, WGPUSurfaceTexture* out) {
        *out = WGPU_SURFACE_TEXTURE_INIT;
        out->texture = panel.scene.Get();
        if (out->texture) {
            dawn::native::GetProcs().textureAddRef(out->texture);
            out->status = WGPUSurfaceGetCurrentTextureStatus_SuccessOptimal;
        } else
            out->status = WGPUSurfaceGetCurrentTextureStatus_Error;
    };
    procs.surfacePresent = present;
    uint8_t* pieces[] = { base, base + GPU_PIECE, base + 2 * GPU_PIECE };
    gpuring_serve(pieces, 3, 3);
    _Exit(0);
}
