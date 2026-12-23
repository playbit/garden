// Shared by the native Dawn hosts. One serializer and server per stream.
#pragma once
#include "dawn.h"
#include "cell/gpu.h"
#include "dawn/wire/WireServer.h"
#include <memory>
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

    size_t GetMaximumAllocationSize() const override {
        return sizeof(mBuffer);
    }

    // The stream is over: what its server still writes, as it is destroyed,
    // goes nowhere.
    void Discard() {
        mEmit = nullptr;
        mUsed = 0;
    }

  private:
    alignas(16) char mBuffer[GPU_FRAME_MAX];
    size_t          mUsed = 0;
    uint32_t        mStream;
    garden_gpu_emit mEmit;
    void*           mCtx;
};

// The way back first, so that it is there for as long as the server is.
struct Stream {
    std::unique_ptr<Outbound>               out;
    std::unique_ptr<dawn::wire::WireServer> server;
};

} // namespace
