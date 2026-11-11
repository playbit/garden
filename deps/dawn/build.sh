#!/bin/sh
# deps/dawn/build.sh: builds the Dawn package that vzrun links (docs/m7.md 2).
#
# Dawn and Tint are third-party C++ with a build of their own: CMake, Ninja,
# Python, and sources that the build fetches with git. None of that is part
# of the Garden build: `make` only downloads the package this script made,
# by the address and SHA-256 in deps/dawn/package. This script is run by
# hand when the pinned Dawn changes, and it produces
#
#   _build/deps/dawn-src/        Dawn at the pinned branch, cloned, with
#                                deps/dawn/*.patch applied
#   _build/deps/dawn-build/      the CMake build
#   _build/deps/dawn-stage.*/    the package, unpacked: a new one each run
#     lib/libwebgpu_dawn.a         Dawn native as one library: the Metal and
#                                  the Null backend, Tint with the WGSL reader
#                                  and the MSL writer
#     lib/libdawn_wire.a           the wire, server and client, which Dawn's
#                                  install leaves out
#     include/webgpu, include/dawn the C API, dawn/native and dawn/wire
#     include/garden_dawn.h        the pinned version as a number, for the
#                                  check against cell/gpu.h's GPU_DAWN
#     gen/dawn/wire/               WireCmd_autogen.h and .cpp: the layouts of
#                                  the wire's commands, the reference a client
#                                  of our own is written from
#   _build/deps/dawn-<version>-<n>-aarch64-macos.tar.xz   the same, packed
#
# and prints the package's SHA-256 and the command that publishes it. A new
# package is tried before it is published, since a published one stays:
# put url=file://<the archive's path> and its sha256= in deps/dawn/package
# and run make.
#
# The model is ~/playbit/engine/deps/dawn/build.sh, cut to macOS, with the
# same pin. What differs: Apple's clang from the Xcode Command Line Tools, so
# that the objects link with swiftc's linker and the system's libc++; no LTO;
# and the wire.
#
# Needs, beyond the Xcode Command Line Tools: cmake and ninja (Homebrew:
# `brew install cmake ninja`), git and python3 (macOS has them), and the
# network for the clone and for the dependencies Dawn fetches. About two
# minutes and 1.3 GB on an M5 Max.
set -eu
cd "$(dirname "$0")/../.."
REPO="$PWD"

DAWN_VERSION=7895 # the branch chromium/<version>; engine's pin
# The commit that branch was at when the package was made. A branch moves and
# a clone left by an earlier pin does not: the sources are checked against
# this before anything is built from them.
DAWN_COMMIT=08c9ecc2f1c103db30aff9c7438304ac6706dbad
PKG_VERSION=3 # ours, counted up when the package changes at one pin

OUT="$REPO/_build/deps"
SRC="$OUT/dawn-src"
BUILD="$OUT/dawn-build"
ARCHIVE="$OUT/dawn-$DAWN_VERSION-$PKG_VERSION-aarch64-macos.tar.xz"

if [ "$(uname -s)" != Darwin ] || [ "$(uname -m)" != arm64 ]; then
  echo "deps/dawn/build.sh: an Apple silicon Mac only: the package is vzrun's" >&2
  exit 1
fi
need() { # need <command> <how to get it>
  command -v "$1" >/dev/null || { echo "deps/dawn/build.sh: $1 not found: $2" >&2; exit 1; }
}
need cmake "brew install cmake"
need ninja "brew install ninja"
need git "xcode-select --install"
need python3 "xcode-select --install"
need xcrun "xcode-select --install"
CC="$(xcrun -f clang)"
CXX="$(xcrun -f clang++)"

mkdir -p "$OUT"
if [ ! -e "$SRC" ]; then
  echo "deps/dawn/build.sh: cloning chromium/$DAWN_VERSION"
  git clone --quiet --depth 1 -b "chromium/$DAWN_VERSION" https://dawn.googlesource.com/dawn "$SRC"
fi
# The sources there are the pinned ones, or nothing is built: a clone from
# another pin, or cut short, or of a branch that has moved since, would be
# packed under this pin's name and number. Nothing is removed here: the
# clone is 1.3 GB of someone's time.
HAVE=none # not a clone at all: git would answer for the repository around it
if [ -e "$SRC/.git" ]; then
  HAVE="$(git -C "$SRC" rev-parse HEAD 2>/dev/null || echo none)"
fi
if [ "$HAVE" != "$DAWN_COMMIT" ]; then
  echo "deps/dawn/build.sh: $SRC is at $HAVE, not at DAWN_COMMIT $DAWN_COMMIT" >&2
  echo "deps/dawn/build.sh: for another pin, or after a clone that was cut short: remove $SRC and $BUILD and run again" >&2
  echo "deps/dawn/build.sh: if chromium/$DAWN_VERSION has moved: read what changed, then set DAWN_COMMIT" >&2
  exit 1
fi

# Our patches to Dawn, deps/dawn/*.patch. The files git tracks in the
# clone are first put back as the pin has them, so that what is built is
# the pin and the patches that are here now, whatever an earlier run
# applied: a patch since removed or changed leaves nothing behind. Only
# tracked files: what Dawn's build fetched beside them stays.
git -C "$SRC" checkout -q -- . || {
  echo "deps/dawn/build.sh: cannot put $SRC back as chromium/$DAWN_VERSION has it" >&2
  exit 1
}
for PATCH in "$REPO"/deps/dawn/*.patch; do
  echo "deps/dawn/build.sh: applying $(basename "$PATCH")"
  git -C "$SRC" apply "$PATCH" || {
    echo "deps/dawn/build.sh: $(basename "$PATCH") does not apply to chromium/$DAWN_VERSION at $DAWN_COMMIT" >&2
    exit 1
  }
done

echo "deps/dawn/build.sh: configuring"
cmake -S "$SRC" -B "$BUILD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER="$CC" \
  -DCMAKE_CXX_COMPILER="$CXX" \
  -DDAWN_FETCH_DEPENDENCIES=ON \
  -DDAWN_BUILD_MONOLITHIC_LIBRARY=STATIC \
  -DDAWN_ENABLE_INSTALL=ON \
  -DDAWN_ENABLE_METAL=ON \
  -DDAWN_ENABLE_NULL=ON \
  -DDAWN_ENABLE_VULKAN=OFF \
  -DDAWN_ENABLE_DESKTOP_GL=OFF \
  -DDAWN_ENABLE_OPENGLES=OFF \
  -DDAWN_USE_GLFW=OFF \
  -DDAWN_BUILD_TESTS=OFF \
  -DDAWN_BUILD_SAMPLES=OFF \
  -DDAWN_BUILD_PROTOBUF=OFF \
  -DTINT_BUILD_CMD_TOOLS=OFF \
  -DTINT_BUILD_TESTS=OFF \
  -DTINT_BUILD_SPV_READER=OFF \
  -DTINT_BUILD_GLSL_WRITER=OFF \
  -DTINT_BUILD_GLSL_VALIDATOR=OFF \
  > "$OUT/dawn-configure.log" 2>&1 || {
    tail -30 "$OUT/dawn-configure.log" >&2
    echo "deps/dawn/build.sh: configure failed: $OUT/dawn-configure.log" >&2
    exit 1
  }

echo "deps/dawn/build.sh: building"
cmake --build "$BUILD" > "$OUT/dawn-build.log" 2>&1 || {
  tail -40 "$OUT/dawn-build.log" >&2
  echo "deps/dawn/build.sh: build failed: $OUT/dawn-build.log" >&2
  exit 1
}

# A directory of its own for every run, so that nothing of an earlier
# package is in this one and nothing has to be removed to make sure.
STAGE="$(mktemp -d "$OUT/dawn-stage.XXXXXX")"
echo "deps/dawn/build.sh: staging $STAGE"
cmake --install "$BUILD" --prefix "$STAGE" > "$OUT/dawn-install.log" 2>&1 || {
  tail -20 "$OUT/dawn-install.log" >&2
  echo "deps/dawn/build.sh: install failed: $OUT/dawn-install.log" >&2
  exit 1
}
# What the install leaves out: the wire's library and headers, and the
# generated layouts of its commands.
cp "$BUILD/src/dawn/wire/libdawn_wire.a" "$STAGE/lib/"
mkdir -p "$STAGE/include/dawn/wire" "$STAGE/gen/dawn/wire"
cp "$SRC"/include/dawn/wire/*.h "$STAGE/include/dawn/wire/"
cp "$BUILD"/gen/src/dawn/wire/WireCmd_autogen.h "$BUILD"/gen/src/dawn/wire/WireCmd_autogen.cpp \
  "$STAGE/gen/dawn/wire/"
cp "$SRC/src/dawn/dawn.json" "$SRC/src/dawn/dawn_wire.json" "$STAGE/gen/"
echo "chromium/$DAWN_VERSION package $PKG_VERSION, $(git -C "$SRC" rev-parse HEAD), with $(cd "$REPO/deps/dawn" && ls *.patch | tr '\n' ' ')" > "$STAGE/VERSION"
cat > "$STAGE/include/garden_dawn.h" <<EOF
/* Written by deps/dawn/build.sh: the Dawn this package is, chromium/$DAWN_VERSION. */
#define GARDEN_DAWN_VERSION $DAWN_VERSION
EOF

echo "deps/dawn/build.sh: packing $ARCHIVE"
# One process, so that a failure to pack is this script's failure.
COPYFILE_DISABLE=1 tar -C "$STAGE" --no-xattrs -cJf "$ARCHIVE" .
ls -lh "$STAGE"/lib/*.a "$ARCHIVE" | awk '{print "deps/dawn/build.sh:   " $5 "  " $9}'
echo "deps/dawn/build.sh: sha256=$(shasum -a 256 "$ARCHIVE" | cut -d' ' -f1)"
echo "deps/dawn/build.sh: try it: url=file://$ARCHIVE and that sha256= in deps/dawn/package, then make"
echo "deps/dawn/build.sh: set the published archive address as url= in deps/dawn/package"
