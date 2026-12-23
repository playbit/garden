#!/bin/sh
# Cross-compile the native Pi GPU service with Dawn 7895.
# A Debian arm64 sysroot with EGL, libdrm and libstdc++ lives in _build/kms.
set -eu
root=$PWD
mkdir -p _build/kms
cd _build/kms
rev=08c9ecc2f1c103db30aff9c7438304ac6706dbad
if [ ! -f sysroot/usr/include/EGL/egl.h ]; then
    echo 'Missing _build/kms/sysroot. See docs/running.md, Raspberry Pi 5.' >&2
    exit 1
fi
# Clang writes lib/../include for the GCC headers in dependency files.
# Ninja normalizes that before following Debian's lib -> usr/lib.
if [ ! -e sysroot/include ]; then
    ln -s usr/include sysroot/include
fi
if [ ! -d dawn/.git ]; then
    git init -q dawn
    git -C dawn fetch --depth=1 https://dawn.googlesource.com/dawn "$rev"
    git -C dawn checkout -q --detach FETCH_HEAD
fi
test "$(git -C dawn rev-parse HEAD)" = "$rev"
if [ ! -f dawn/third_party/abseil-cpp/absl/base/config.h ]; then
    (cd dawn && python3 tools/fetch_dawn_dependencies.py)
fi
patch=$root/host/pi5/kms/egl.patch
if ! git -C dawn apply --reverse --check "$patch" 2>/dev/null; then
    git -C dawn apply "$patch"
fi
export PATH="/opt/homebrew/opt/llvm/bin:$PATH"
# BCM2712. Clang's A76 target includes NEON, FP16, dot product, RDM,
# RCpc, LSE, CRC and crypto. Apply it to every target, including Tint.
cpu=-mcpu=cortex-a76
cmake -S dawn -B out -G Ninja -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
    -DCMAKE_SYSROOT="$PWD/sysroot" -DCMAKE_C_COMPILER="$(which clang)" -DCMAKE_CXX_COMPILER="$(which clang++)" \
    -DCMAKE_C_COMPILER_TARGET=aarch64-linux-gnu -DCMAKE_CXX_COMPILER_TARGET=aarch64-linux-gnu \
    -DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=lld -DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=lld \
    -DCMAKE_C_FLAGS="$cpu" -DCMAKE_CXX_FLAGS="$cpu" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS_RELEASE="-O3 -DNDEBUG" -DCMAKE_CXX_FLAGS_RELEASE="-O3 -DNDEBUG" \
    -DCMAKE_PROJECT_Dawn_INCLUDE="$root/host/pi5/kms/service.cmake" \
    -DDAWN_BUILD_NODE_BINDINGS=OFF -DDAWN_ENABLE_PIC=ON -DDAWN_ENABLE_OPENGLES=ON \
    -DDAWN_ENABLE_VULKAN=OFF -DDAWN_ENABLE_DESKTOP_GL=OFF -DDAWN_ENABLE_NULL=OFF \
    -DDAWN_USE_WAYLAND=OFF -DDAWN_USE_X11=OFF -DDAWN_USE_GLFW=OFF -DDAWN_BUILD_SAMPLES=OFF \
    -DDAWN_BUILD_TESTS=OFF -DDAWN_BUILD_PROTOBUF=OFF -DTINT_BUILD_CMD_TOOLS=OFF \
    -DTINT_BUILD_TESTS=OFF -DTINT_BUILD_NULL_WRITER=ON -DTINT_BUILD_GLSL_WRITER=ON \
    -DTINT_BUILD_GLSL_VALIDATOR=OFF -DTINT_BUILD_SPV_READER=OFF -DTINT_BUILD_SPV_WRITER=OFF \
    -DTINT_BUILD_MSL_WRITER=OFF -DTINT_BUILD_HLSL_WRITER=OFF
