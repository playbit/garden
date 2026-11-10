// tools/vzrun/dawn_selftest.cc: the client's half
// of tools/vzrun/dawn.cc's self-test: Dawn's own wire client, through its
// C++ wrapper, doing what a cell will do. A file of its own because that
// wrapper and Dawn native's define the same names.
#include "dawn.h"

#include <chrono>
#include <cstdio>
#include <vector>

#include <unistd.h>

#include "dawn/wire/client/webgpu_cpp.h"

namespace {

namespace wc = wgpu::dawn::wire::client;

double ms_since(std::chrono::steady_clock::time_point t0) {
    return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
}

const char* kSquare = R"(
@group(0) @binding(0) var<storage, read_write> data: array<u32>;
@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) id: vec3<u32>) {
    let i = id.x;
    if (i < arrayLength(&data)) {
        data[i] = data[i] * data[i];
    }
}
)";

const uint32_t kCount = 1u << 20; // a million u32, 4 MiB

uint32_t errors; // what the device reported through its uncaptured-error callback

}  // namespace

int garden_dawn_client_test(WGPUInstance instance, int (*pump)(void*), void* ctx, int null_backend) {
    // What the callbacks below write, declared before the instance and so
    // destroyed after it: when the last reference to the instance goes,
    // Dawn's client completes every callback still pending, on any return.
    bool        done = false;
    bool        mapped = false;
    wc::Adapter wAdapter;
    wc::Device  wDevice;
    wc::Instance wInstance = wc::Instance::Acquire(instance);
    bool failed = false;
    auto wait = [&](const bool& answered, const char* what) {
        for (int i = 0; i < 200000 && !answered && !failed; i++) {
            if (!pump(ctx)) {
                failed = true;
            }
            wInstance.ProcessEvents();
            if (!answered) {
                usleep(50);
            }
        }
        if (!answered) {
            fprintf(stderr, "vzrun: dawn: no answer: %s\n", what);
            failed = true;
        }
    };

    // Adapter and device, asked for over the wire.
    auto t0 = std::chrono::steady_clock::now();
    wc::RequestAdapterOptions wOptions;
    wOptions.backendType = null_backend ? wgpu::BackendType::Null : wgpu::BackendType::Metal;
    wInstance.RequestAdapter(
        &wOptions, wgpu::CallbackMode::AllowProcessEvents,
        [&](wgpu::RequestAdapterStatus, wc::Adapter a, wgpu::StringView) {
            wAdapter = std::move(a);
            done = true;
        });
    wait(done, "the adapter");
    if (failed || wAdapter == nullptr) {
        fprintf(stderr, "vzrun: dawn: no adapter over the wire\n");
        return 0;
    }
    done = false;
    // Every error the device reports fails the test: on the Null backend,
    // where no value can be checked, that a command was refused is the
    // only thing there is to see. The count is the file's, not this
    // function's: the device outlives the function by a pump.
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
    wait(done, "the device");
    if (failed || wDevice == nullptr) {
        fprintf(stderr, "vzrun: dawn: no device over the wire\n");
        return 0;
    }
    fprintf(stderr, "vzrun: dawn: adapter and device over the wire in %.1f ms\n", ms_since(t0));

    // A compute job: a million numbers squared by a shader compiled now.
    t0 = std::chrono::steady_clock::now();
    wc::ShaderSourceWGSL wgsl;
    wgsl.code = kSquare;
    wc::ShaderModuleDescriptor moduleDesc;
    moduleDesc.nextInChain = &wgsl;
    wc::ComputePipelineDescriptor pipelineDesc;
    pipelineDesc.compute.module = wDevice.CreateShaderModule(&moduleDesc);
    pipelineDesc.compute.entryPoint = "main";
    wc::ComputePipeline pipeline = wDevice.CreateComputePipeline(&pipelineDesc);
    if (!pump(ctx)) { // the server handles commands as they arrive: the pipeline exists after this
        return 0;
    }
    fprintf(stderr, "vzrun: dawn: shader compiled and compute pipeline made in %.1f ms\n", ms_since(t0));
    auto t1 = std::chrono::steady_clock::now();

    std::vector<uint32_t> numbers(kCount);
    for (uint32_t i = 0; i < kCount; i++) {
        numbers[i] = i;
    }
    const uint64_t bytes = (uint64_t)kCount * sizeof(uint32_t);
    wc::BufferDescriptor storageDesc;
    storageDesc.size = bytes;
    storageDesc.usage = wgpu::BufferUsage::Storage | wgpu::BufferUsage::CopySrc | wgpu::BufferUsage::CopyDst;
    wc::Buffer storage = wDevice.CreateBuffer(&storageDesc);
    wc::BufferDescriptor readDesc;
    readDesc.size = bytes;
    readDesc.usage = wgpu::BufferUsage::MapRead | wgpu::BufferUsage::CopyDst;
    wc::Buffer readback = wDevice.CreateBuffer(&readDesc);
    wc::Queue  queue = wDevice.GetQueue();
    queue.WriteBuffer(storage, 0, numbers.data(), bytes);
    if (!pump(ctx)) {
        return 0;
    }
    fprintf(stderr, "vzrun: dawn: two buffers made and %llu bytes written in %.1f ms\n",
            (unsigned long long)bytes, ms_since(t1));
    t1 = std::chrono::steady_clock::now();

    wc::BindGroupEntry entry;
    entry.binding = 0;
    entry.buffer = storage;
    entry.size = bytes;
    wc::BindGroupDescriptor groupDesc;
    groupDesc.layout = pipeline.GetBindGroupLayout(0);
    groupDesc.entryCount = 1;
    groupDesc.entries = &entry;
    wc::BindGroup group = wDevice.CreateBindGroup(&groupDesc);

    wc::CommandEncoder     encoder = wDevice.CreateCommandEncoder();
    wc::ComputePassEncoder pass = encoder.BeginComputePass();
    pass.SetPipeline(pipeline);
    pass.SetBindGroup(0, group);
    pass.DispatchWorkgroups(kCount / 64);
    pass.End();
    encoder.CopyBufferToBuffer(storage, 0, readback, 0, bytes);
    wc::CommandBuffer commands = encoder.Finish();
    queue.Submit(1, &commands);

    done = false;
    readback.MapAsync(
        wgpu::MapMode::Read, 0, bytes, wgpu::CallbackMode::AllowProcessEvents,
        [&](wgpu::MapAsyncStatus status, wgpu::StringView) {
            mapped = status == wgpu::MapAsyncStatus::Success;
            done = true;
        });
    wait(done, "the mapped buffer");
    if (failed || !mapped) {
        fprintf(stderr, "vzrun: dawn: the readback buffer was not mapped\n");
        return 0;
    }
    const uint32_t* got = static_cast<const uint32_t*>(readback.GetConstMappedRange(0, bytes));
    uint32_t        wrong = 0;
    // The Null backend runs nothing and keeps no contents: with it the test
    // is that every command was taken and every answer came.
    for (uint32_t i = 0; !null_backend && i < kCount; i++) {
        if (got == nullptr || got[i] != i * i) {
            wrong++;
        }
    }
    readback.Unmap();
    fprintf(stderr, "vzrun: dawn: compute pass, copy and %llu bytes mapped and read in %.1f ms\n",
            (unsigned long long)bytes, ms_since(t1));
    fprintf(stderr, "vzrun: dawn: %u numbers through a compute shader and back in %.1f ms, %s\n",
            kCount, ms_since(t0),
            null_backend ? "not checked on the Null backend" : wrong == 0 ? "every one right" : "WRONG");

    if (!pump(ctx)) { // what the unmap and the releases above sent, and any error they raise
        failed = true;
    }
    wInstance.ProcessEvents();
    if (errors != 0) {
        fprintf(stderr, "vzrun: dawn: the device reported %u errors\n", errors);
    }
    return wrong == 0 && !failed && errors == 0 ? 1 : 0;
}
