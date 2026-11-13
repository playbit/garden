// tools/vzrun/dawn_selftest.cc: the client's half of tools/vzrun/dawn.cc's
// self-test: Dawn's own wire client, through its C++ wrapper, drawing frames
// on a surface, which the app language's wgpu (src/wgpu.g) does not do yet:
// the bytes it sends are the reference those calls of the library's will be
// checked against (docs/m7.md decision 21). A file of its own because that
// wrapper and Dawn native's define the same names.
#include "dawn.h"

#include <chrono>
#include <cstdio>

#include <unistd.h>

#include "dawn/wire/client/webgpu_cpp.h"

namespace {

namespace wc = wgpu::dawn::wire::client;

double ms_since(std::chrono::steady_clock::time_point t0) {
    return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
}

// What the device reported through its uncaptured-error callback, each of
// which fails the test: the file's and not the test's, since the device
// outlives the test by a pump.
uint32_t errors;

// The surface's job: one triangle that covers the target, colored by
// where a pixel is and by the frame's number, which is the one thing that
// changes from frame to frame.
const char* kGradient = R"(
@group(0) @binding(0) var<uniform> frame: vec4<u32>;
@vertex
fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4<f32> {
    return vec4<f32>(f32(i32(i & 1u) * 4 - 1), f32(i32(i >> 1u) * 4 - 1), 0.0, 1.0);
}
@fragment
fn fs(@builtin(position) p: vec4<f32>) -> @location(0) vec4<f32> {
    let t = f32(frame.x);
    let r = abs(fract((p.x + 4.0 * t) / 640.0) * 2.0 - 1.0);
    let g = abs(fract((p.y + 2.0 * t) / 400.0) * 2.0 - 1.0);
    let b = abs(fract(t / 240.0) * 2.0 - 1.0);
    return vec4<f32>(r, g, b, 1.0);
}
)";

const uint32_t kFrames = 4; // enough to see what a frame's bytes change in

}  // namespace

int garden_dawn_surface_test(WGPUInstance instance,
                             WGPUSurface surface,
                             uint32_t width,
                             uint32_t height,
                             int (*pump)(void*),
                             void* ctx) {
    // What the callbacks below write, declared before the instance and so
    // destroyed after it: when the last reference to the instance goes,
    // Dawn's client completes every callback still pending, on any return.
    bool         done = false;
    wc::Adapter  wAdapter;
    wc::Device   wDevice;
    wc::Instance wInstance = wc::Instance::Acquire(instance);
    wc::Surface  wSurface = wc::Surface::Acquire(surface);
    bool         failed = false;
    auto wait = [&](const bool& answered) {
        for (int i = 0; i < 200000 && !answered && !failed; i++) {
            failed = !pump(ctx);
            wInstance.ProcessEvents();
            if (!answered) {
                usleep(50);
            }
        }
        failed = failed || !answered;
    };

    // Each step ends in a pump, so that the trace has it as one flush: the
    // adapter, the device, everything made once, and then a flush a frame.
    wc::RequestAdapterOptions wOptions;
    wOptions.backendType = wgpu::BackendType::Metal;
    wInstance.RequestAdapter(
        &wOptions, wgpu::CallbackMode::AllowProcessEvents,
        [&](wgpu::RequestAdapterStatus, wc::Adapter a, wgpu::StringView) {
            wAdapter = std::move(a);
            done = true;
        });
    wait(done);
    if (failed || wAdapter == nullptr) {
        fprintf(stderr, "vzrun: dawn: no adapter over the wire\n");
        return 0;
    }
    done = false;
    errors = 0;
    wc::DeviceDescriptor deviceDesc;
    deviceDesc.SetUncapturedErrorCallback(
        [](const wc::Device&, wgpu::ErrorType, wgpu::StringView message) {
            fprintf(stderr, "vzrun: dawn: device error: %.*s\n", (int)message.length, message.data);
            errors++;
        });
    wAdapter.RequestDevice(
        &deviceDesc, wgpu::CallbackMode::AllowProcessEvents,
        [&](wgpu::RequestDeviceStatus, wc::Device d, wgpu::StringView) {
            wDevice = std::move(d);
            done = true;
        });
    wait(done);
    if (failed || wDevice == nullptr) {
        fprintf(stderr, "vzrun: dawn: no device over the wire\n");
        return 0;
    }

    auto t0 = std::chrono::steady_clock::now();
    wc::ShaderSourceWGSL wgsl;
    wgsl.code = kGradient;
    wc::ShaderModuleDescriptor moduleDesc;
    moduleDesc.nextInChain = &wgsl;
    wc::ShaderModule module = wDevice.CreateShaderModule(&moduleDesc);
    wc::ColorTargetState target;
    target.format = wgpu::TextureFormat::BGRA8Unorm;
    wc::FragmentState fragment;
    fragment.module = module;
    fragment.entryPoint = "fs";
    fragment.targetCount = 1;
    fragment.targets = &target;
    wc::RenderPipelineDescriptor pipelineDesc;
    pipelineDesc.vertex.module = module;
    pipelineDesc.vertex.entryPoint = "vs";
    pipelineDesc.fragment = &fragment;
    wc::RenderPipeline pipeline = wDevice.CreateRenderPipeline(&pipelineDesc);
    wc::BufferDescriptor uniformDesc;
    uniformDesc.size = 16;
    uniformDesc.usage = wgpu::BufferUsage::Uniform | wgpu::BufferUsage::CopyDst;
    wc::Buffer uniform = wDevice.CreateBuffer(&uniformDesc);
    wc::BindGroupEntry entry;
    entry.binding = 0;
    entry.buffer = uniform;
    entry.size = 16;
    wc::BindGroupDescriptor groupDesc;
    groupDesc.layout = pipeline.GetBindGroupLayout(0);
    groupDesc.entryCount = 1;
    groupDesc.entries = &entry;
    wc::BindGroup group = wDevice.CreateBindGroup(&groupDesc);
    wc::Queue     queue = wDevice.GetQueue();
    wc::SurfaceConfiguration config;
    config.device = wDevice;
    config.format = wgpu::TextureFormat::BGRA8Unorm;
    config.width = width;
    config.height = height;
    config.presentMode = wgpu::PresentMode::Fifo;
    config.alphaMode = wgpu::CompositeAlphaMode::Opaque;
    wSurface.Configure(&config);
    if (!pump(ctx)) {
        return 0;
    }
    fprintf(stderr, "vzrun: dawn: shader, render pipeline and a configured surface in %.1f ms\n",
            ms_since(t0));

    t0 = std::chrono::steady_clock::now();
    for (uint32_t k = 0; k < kFrames && !failed; k++) {
        uint32_t number[4] = {k, 0, 0, 0};
        queue.WriteBuffer(uniform, 0, number, sizeof number);
        wc::SurfaceTexture current;
        wSurface.GetCurrentTexture(&current);
        {
            wc::RenderPassColorAttachment attachment;
            attachment.view = current.texture.CreateView();
            attachment.loadOp = wgpu::LoadOp::Clear;
            attachment.storeOp = wgpu::StoreOp::Store;
            wc::RenderPassDescriptor passDesc;
            passDesc.colorAttachmentCount = 1;
            passDesc.colorAttachments = &attachment;
            wc::CommandEncoder    encoder = wDevice.CreateCommandEncoder();
            wc::RenderPassEncoder pass = encoder.BeginRenderPass(&passDesc);
            pass.SetPipeline(pipeline);
            pass.SetBindGroup(0, group);
            pass.Draw(3);
            pass.End();
            wc::CommandBuffer commands = encoder.Finish();
            queue.Submit(1, &commands);
        }
        wSurface.Present();
        current.texture = nullptr; // released after the present, and before the flush
        failed = !pump(ctx);
    }
    wInstance.ProcessEvents();
    fprintf(stderr, "vzrun: dawn: %u frames drawn on the surface and presented in %.1f ms\n",
            kFrames, ms_since(t0));

    // One frame more, after the ones a cell's bytes are taken from, whose
    // top row is copied out before the present and compared with what the
    // shader says a pixel is: that the picture is the gradient, which no
    // one sees on a layer that is in no window. The surface is configured
    // again for it, as a source of copies too, which the frames before it
    // were not: a layer that is only drawn on is the one a cell wants.
    const uint32_t k = kFrames;
    uint32_t       wrong = 0;
    if (!failed) {
        config.usage = wgpu::TextureUsage::RenderAttachment | wgpu::TextureUsage::CopySrc;
        wSurface.Configure(&config);
        failed = !pump(ctx); // configured before the frame: its drawable is the new configuration's
        uint32_t number[4] = {k, 0, 0, 0};
        queue.WriteBuffer(uniform, 0, number, sizeof number);
        wc::BufferDescriptor rowDesc;
        rowDesc.size = (uint64_t)width * 4;
        rowDesc.usage = wgpu::BufferUsage::MapRead | wgpu::BufferUsage::CopyDst;
        wc::Buffer         row = wDevice.CreateBuffer(&rowDesc);
        wc::SurfaceTexture current;
        wSurface.GetCurrentTexture(&current);
        {
            wc::RenderPassColorAttachment attachment;
            attachment.view = current.texture.CreateView();
            attachment.loadOp = wgpu::LoadOp::Clear;
            attachment.storeOp = wgpu::StoreOp::Store;
            wc::RenderPassDescriptor passDesc;
            passDesc.colorAttachmentCount = 1;
            passDesc.colorAttachments = &attachment;
            wc::CommandEncoder    encoder = wDevice.CreateCommandEncoder();
            wc::RenderPassEncoder pass = encoder.BeginRenderPass(&passDesc);
            pass.SetPipeline(pipeline);
            pass.SetBindGroup(0, group);
            pass.Draw(3);
            pass.End();
            wc::TexelCopyTextureInfo from;
            from.texture = current.texture;
            wc::TexelCopyBufferInfo to;
            to.buffer = row;
            to.layout.bytesPerRow = width * 4;
            wc::Extent3D one = {width, 1, 1};
            encoder.CopyTextureToBuffer(&from, &to, &one);
            wc::CommandBuffer commands = encoder.Finish();
            queue.Submit(1, &commands);
        }
        bool mapped = false;
        done = false;
        row.MapAsync(wgpu::MapMode::Read, 0, rowDesc.size, wgpu::CallbackMode::AllowProcessEvents,
                     [&](wgpu::MapAsyncStatus status, wgpu::StringView) {
                         mapped = status == wgpu::MapAsyncStatus::Success;
                         done = true;
                     });
        wait(done);
        const uint8_t* bgra = mapped && !failed
                                  ? static_cast<const uint8_t*>(row.GetConstMappedRange(0, rowDesc.size))
                                  : nullptr;
        for (uint32_t x = 0; x < width; x++) {
            // The shader's arithmetic at the pixel's centre, to within two
            // steps of 255: the GPU's float is not this one's.
            auto wave = [](float v) {
                float f = v - static_cast<float>(static_cast<int>(v));
                float w = f * 2.0f - 1.0f;
                return static_cast<int>((w < 0 ? -w : w) * 255.0f + 0.5f);
            };
            int want[3] = {wave(static_cast<float>(k) / 240.0f),
                           wave((0.5f + 2.0f * static_cast<float>(k)) / 400.0f),
                           wave((static_cast<float>(x) + 0.5f + 4.0f * static_cast<float>(k)) / 640.0f)};
            for (int c = 0; c < 3; c++) {
                int d = bgra == nullptr ? 255 : bgra[x * 4 + c] - want[c];
                wrong += d < -2 || d > 2;
            }
        }
        row.Unmap();
        wSurface.Present();
        current.texture = nullptr;
        failed = failed || !pump(ctx);
        fprintf(stderr, "vzrun: dawn: a row of the next frame read back before its present: %s\n",
                wrong == 0 ? "every pixel the gradient's" : "WRONG");
    }
    wSurface.Unconfigure();
    if (!pump(ctx)) {
        failed = true;
    }
    wInstance.ProcessEvents();
    if (errors != 0) {
        fprintf(stderr, "vzrun: dawn: the device reported %u errors\n", errors);
    }
    return !failed && errors == 0 && wrong == 0 ? 1 : 0;
}
