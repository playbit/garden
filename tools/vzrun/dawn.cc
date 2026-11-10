// tools/vzrun/dawn.cc: Dawn inside vzrun (docs/m7.md 2): the native
// instance on Metal, or on Dawn's Null backend, a wire server over it, and a
// self-test that drives the server the way a cell will: through bytes.
// Dawn's own wire client stands in for the client that is not written yet,
// in this process, with a buffer each way in place of the GPU ring. The
// bytes that cross are counted and, when asked, written to a file: they are
// what a client of our own has to produce for the same job, and the
// reference it is checked against (docs/m7.md decision 21).
//
// The ring is not served from here yet: tools/vzrun/gpuring.c answers a
// stream that opens with GPU_GONE_NO_SERVICE until the step that gives each
// stream a wire server.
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

int garden_dawn_selftest(int null_backend, const char* trace_path) {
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

    // The one object both sides agree on before any command.
    auto reserved = client->ReserveInstance();
    int  ok = 0;
    if (!server->InjectInstance(instance->Get(), reserved.handle)) {
        fprintf(stderr, "vzrun: dawn: cannot inject the instance\n");
    } else {
        ok = garden_dawn_client_test(reserved.instance, pump, &wires, null_backend);
        if (!pump(&wires)) {
            ok = 0;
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
    if (trace != nullptr && (fclose(trace) != 0 || toServer->traceFailed)) {
        fprintf(stderr, "vzrun: dawn: the trace %s was not written whole\n", trace_path);
        ok = 0;
    }
    fprintf(stderr, "vzrun: dawn: self-test %s in %.1f ms\n", ok ? "ok" : "FAILED",
            ms_since(t_all));
    return ok ? 0 : 1;
}
