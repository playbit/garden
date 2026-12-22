#!/bin/sh
# Build a private copy of Dawn 7895 with a host-only EGLImage import.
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
if [ ! -d dawn/.git ]; then
    git init -q dawn
    git -C dawn fetch --depth=1 https://dawn.googlesource.com/dawn "$rev"
    git -C dawn checkout -q --detach FETCH_HEAD
fi
test "$(git -C dawn rev-parse HEAD)" = "$rev"
if [ ! -f dawn/third_party/abseil-cpp/absl/base/config.h ]; then
    (cd dawn && python3 tools/fetch_dawn_dependencies.py)
fi
# The standalone CMake dependency fetcher omits the Node binding inputs.
for pkg in nodejs/node-api-headers nodejs/node-addon-api gpuweb/gpuweb; do
    name=${pkg#*/}
    target=dawn/third_party/$name
    if [ ! -e "$target/package.json" ] && [ ! -e "$target/webgpu.idl" ]; then
        pin=$(grep "github.com/$pkg@" dawn/DEPS | cut -d@ -f2 | cut -c1-40)
        test "${#pin}" = 40
        git init -q "$target"
        git -C "$target" fetch --depth=1 "https://github.com/$pkg.git" "$pin"
        git -C "$target" checkout -q --detach "$pin"
    fi
done
patch=$root/host/pi5/kms/dawn.patch
if ! git -C dawn apply --reverse --check "$patch" 2>/dev/null; then
    git -C dawn apply "$patch"
fi
export PATH="/opt/homebrew/opt/llvm/bin:$PATH"
cmake -S dawn -B out -G Ninja -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
    -DCMAKE_SYSROOT="$PWD/sysroot" -DCMAKE_C_COMPILER="$(which clang)" -DCMAKE_CXX_COMPILER="$(which clang++)" \
    -DCMAKE_C_COMPILER_TARGET=aarch64-linux-gnu -DCMAKE_CXX_COMPILER_TARGET=aarch64-linux-gnu \
    -DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=lld -DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=lld \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_FLAGS_RELEASE="-O2 -DNDEBUG" \
    -DDAWN_BUILD_NODE_BINDINGS=ON -DDAWN_ENABLE_PIC=ON -DDAWN_ENABLE_OPENGLES=ON \
    -DDAWN_ENABLE_VULKAN=OFF -DDAWN_ENABLE_DESKTOP_GL=OFF -DDAWN_ENABLE_NULL=OFF \
    -DDAWN_USE_WAYLAND=OFF -DDAWN_USE_X11=OFF -DDAWN_USE_GLFW=OFF -DDAWN_BUILD_SAMPLES=OFF \
    -DDAWN_BUILD_TESTS=OFF -DDAWN_BUILD_PROTOBUF=OFF -DTINT_BUILD_CMD_TOOLS=OFF \
    -DTINT_BUILD_TESTS=OFF -DTINT_BUILD_NULL_WRITER=ON -DTINT_BUILD_GLSL_WRITER=ON \
    -DTINT_BUILD_GLSL_VALIDATOR=OFF -DTINT_BUILD_SPV_READER=OFF -DTINT_BUILD_SPV_WRITER=OFF \
    -DTINT_BUILD_MSL_WRITER=OFF -DTINT_BUILD_HLSL_WRITER=OFF
ninja -C out -j8 dawn_node
