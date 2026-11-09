#!/bin/sh
# build.sh: builds everything; nothing else does. See AGENTS.md section 4.
#
#   _build/sv                host supervisor, a static aarch64 Linux binary
#                            (_build/ because sv/ is the source directory)
#   _build/apps/<name>.bin   flat cell images
#   _build/initramfs.cpio    sv as /init plus the images: the Garden image's
#                            root file system (macOS only, see below)
#   _build/vzrun             the Virtualization.framework runner (macOS only)
#
# sv and the images build anywhere with clang, lld and llvm-objcopy (Homebrew
# LLVM on macOS): sv includes no host headers. The kernel they boot on comes
# from linux/build.sh, which this script runs when the kernel is missing or
# linux/garden.config changed. Intermediates go to _build/.
set -eu
cd "$(dirname "$0")"

case "$(uname -s)" in
Darwin)
  # Apple's clang has no lld and no bare-metal aarch64 target: use Homebrew LLVM.
  LLVM=/opt/homebrew/opt/llvm/bin
  if [ ! -x "$LLVM/clang" ]; then
    echo "build.sh: $LLVM/clang not found (brew install llvm)" >&2
    exit 1
  fi
  CC="$LLVM/clang"
  OBJCOPY="$LLVM/llvm-objcopy"
  NM="$LLVM/llvm-nm"
  READELF="$LLVM/llvm-readelf"
  ;;
*)
  CC=clang
  OBJCOPY=llvm-objcopy
  NM=llvm-nm
  READELF=llvm-readelf
  ;;
esac

# Flags from docs/project.md section 4 "Build". -fno-pic: the images are linked at a
# fixed address and sv is a static non-PIE executable; no GOT anywhere.
# -nostdlibinc: no host headers; only the compiler's own freestanding
# <stdint.h> and <stddef.h> are reachable.
COMMON="-std=c11 -ffreestanding -nostdlib -nostdlibinc -fno-builtin -fno-stack-protector -fno-pic -O2 -Wall -Wextra -Werror -I."
# The ISA baseline every cell is compiled for (docs/m1.md 2.6): the
# Cortex-A76 feature set, so the same images run on the Pi 5. No fused
# multiply-add the compiler did not write, for the same result everywhere.
CELL_TARGET="--target=aarch64-unknown-none-elf -march=armv8.2-a+fp16+dotprod+rcpc+crypto -ffp-contract=off"
SV_TARGET="--target=aarch64-linux-gnu"

LOG_LABEL=
_begin() {
  SECONDS=0
  LOG_LABEL="$*"
  [ -t 1 ] && printf "… %s " "$LOG_LABEL" || echo ">> $LOG_LABEL"
}
_end() {
  [ -t 1 ] || return 0;
  [ $# -eq 0 ] || LOG_LABEL="$*";
  local x=; [ $SECONDS -eq 0 ] || x=" ($SECONDS s)";
  printf "\r\033[K✓ %s$x\n" "$LOG_LABEL";
}

_filesize() {
  # printf "%s B" $(wc -c < "$1" | tr -d ' ');
  ls -lh "$1" | awk '{print $5}'
}

# compile <flags> <source> <object>
compile() {
  mkdir -p "$(dirname "$3")"
  # shellcheck disable=SC2086
  $CC $1 -c "$2" -o "$3"
}

# ---- clangd --------------------------------------------------------------
# Update .clangd if installed and changed
if [ -f .clangd ]; then
  mkdir -p _build
  sed -e "s@\${REPO}@$PWD@g" \
      -e "s@\${CC}@$CC@g" \
      tools/clangd.yaml > _build/clangd.yaml
  cmp --silent .clangd _build/clangd.yaml || {
    mv _build/clangd.yaml .clangd
    echo "Updated .clangd"
  }
fi

# ---- the app language ----------------------------------------------------
# lang/ is a Mac tool on the host's libc (docs/lang_plan.md 1): the host
# clang, ASan and UBSan on, and its tests on every build, so that a compiler
# that fails them builds nothing. Built before the formatter, which uses it
# on .g files. The tests compile the C of every clean program with the
# cell flags, which they take from CELL_CC.
mkdir -p _build
# shellcheck disable=SC2046
_begin "build _build/lang"
$CC -std=c11 -O1 -g -Wall -Wextra -Werror \
  -fsanitize=address,undefined -fno-sanitize-recover=all \
  -I. $(ls lang/*.c) -o _build/lang
_end "built _build/lang ($(_filesize _build/lang))"

_begin "test _build/lang"
CELL_CC="$CC $CELL_TARGET $COMMON" lang/test.sh
_end

# ---- the key-value store's test -------------------------------------------
# lib/kv.c is freestanding and compiles for the host too: its model test
# (docs/kv.md 6) runs on every build under ASan and UBSan, so that a library
# that fails it builds no app. The test is under lib/test/, out of the glob
# that builds lib/ into the cell runtime.
_begin "build _build/kvtest"
$CC -std=c11 -O1 -g -Wall -Wextra -Werror \
  -fsanitize=address,undefined -fno-sanitize-recover=all \
  -I. lib/kv.c lib/test/kv_test.c -o _build/kvtest
_end "built _build/kvtest ($(_filesize _build/kvtest))"

_begin "test _build/kvtest"
_build/kvtest
_end

# The tree over the store (docs/kvt.md 6): the same way, with the hash
# built for the host's own SHA-2 instructions.
_begin "build _build/kvttest"
$CC -std=c11 -O1 -g -Wall -Wextra -Werror -march=armv8.2-a+crypto \
  -fsanitize=address,undefined -fno-sanitize-recover=all \
  -I. lib/kv.c lib/kvt.c lib/sha256.c lib/test/kvt_test.c -o _build/kvttest
_end "built _build/kvttest ($(_filesize _build/kvttest))"

_begin "test _build/kvttest"
_build/kvttest
_end

# Sync between two trees (docs/kvts.md 6): the puller and the server in one
# process over a pipe that fragments and corrupts.
_begin "build _build/kvtstest"
$CC -std=c11 -O1 -g -Wall -Wextra -Werror -march=armv8.2-a+crypto \
  -fsanitize=address,undefined -fno-sanitize-recover=all \
  -I. lib/kv.c lib/kvt.c lib/kvts.c lib/sha256.c lib/test/kvts_test.c -o _build/kvtstest
_end "built _build/kvtstest ($(_filesize _build/kvtstest))"

_begin "test _build/kvtstest"
_build/kvtstest
_end

# ---- format code ---------------------------------------------------------
# Run clang-format when available and source is managed by git.
# Note: check .git as any file, not just dir, to support worktrees.
[ -e .git ] && command -v clang-format >/dev/null && {
  _begin "tools/format.sh"
  bash tools/format.sh
  _end
}

# ---- cell runtime --------------------------------------------------------
# The runtime is built with -mgeneral-regs-only (no FP/SIMD in the runtime,
# AGENTS.md section 5); apps are not, they may use SIMD.
CELL_OBJS=""
_begin "compile cell runtime objects"
for src in cell/*.c cell/*.S; do
  [ -e "$src" ] || continue
  obj="_build/obj/${src%.*}.o"
  compile "$CELL_TARGET $COMMON -mgeneral-regs-only" "$src" "$obj"
  CELL_OBJS="$CELL_OBJS $obj"
done
# lib/ is code built into more than one program (docs/m4.md 3): the
# runtime takes the content address and the key-value store, built for
# the apps' side with the apps' flags, since the hash uses the vector
# registers, which the exception path never calls; cell/kv.c is the
# store's embedder (docs/kv.md 5).
for src in lib/sha256.c lib/kv.c lib/kvt.c lib/kvts.c; do
  [ -e "$src" ] || continue
  obj="_build/obj/cell-lib/$(basename "${src%.*}").o"
  compile "$CELL_TARGET $COMMON" "$src" "$obj"
  CELL_OBJS="$CELL_OBJS $obj"
done
_end

# ---- apps ----------------------------------------------------------------
# One source file per app, apps/<name>.c, linked with the runtime.
# link_app <name> <object>: the image _build/apps/<name>.bin from the object
# and the runtime.
link_app() {
  local elf="_build/$1.elf"
  local exe="$3"
  # shellcheck disable=SC2086
  $CC $CELL_TARGET -nostdlib -fuse-ld=lld -T cell/cell.ld $CELL_OBJS "$2" -o "$elf"
  # _start must be the first byte of the image (docs/project.md: entry = CELL_RAM_IPA).
  start="$($NM "$elf" | awk '$3 == "_start" { print $1 }')"
  if [ "$start" != "0000000040000000" ]; then
    echo "build.sh: $elf: _start is at 0x$start, not 0x40000000" >&2
    exit 1
  fi
  mkdir -p _build/apps
  $OBJCOPY -O binary "$elf" "$exe"
}

for src in apps/*.c; do
  [ -e "$src" ] || continue
  name="$(basename "$src" .c)"
  exe="_build/apps/$name.bin"
  _begin "build $exe"
  obj="_build/obj/apps/$name.o"
  compile "$CELL_TARGET $COMMON" "$src" "$obj"
  link_app "$name" "$obj" "$exe"
  _end "built $exe ($(_filesize "$exe"))"
done

# An app in the app language, apps/<name>.g, through its C in
# _build/obj/apps/<name>.g.c to _build/apps/<name>.g.bin (docs/lang_plan.md
# A4): the image keeps the .g, so that a C app and its twin in the
# language build side by side until the language is stable.
for src in apps/*.g; do
  [ -e "$src" ] || continue
  name="$(basename "$src" .g).g"
  exe="_build/apps/$name.bin"
  _begin "build $exe"
  mkdir -p _build/obj/apps
  _build/lang build "$src" > "_build/obj/apps/$name.c"
  obj="_build/obj/apps/$name.o"
  compile "$CELL_TARGET $COMMON" "_build/obj/apps/$name.c" "$obj"
  link_app "$name" "$obj" "$exe"
  _end "built $exe ($(_filesize "$exe"))"
done

# ---- sv ------------------------------------------------------------------
# sv takes from lib/ what it uses: the content address. The store's
# lib/kv.c is the cells' and the Mac test's; sv never reads a store
# (docs/kv.md 5).
_begin "build _build/sv"
SV_OBJS=""
for src in sv/*.c sv/*.S lib/sha256.c; do
  [ -e "$src" ] || continue
  obj="_build/obj/${src%.*}.o"
  compile "$SV_TARGET $COMMON" "$src" "$obj"
  SV_OBJS="$SV_OBJS $obj"
done
# Static, non-PIE, no interpreter. --no-pie is lld's default, spelled out
# because clang's own -no-pie trips -Wunused-command-line-argument.
# shellcheck disable=SC2086
$CC $SV_TARGET -nostdlib -static -fuse-ld=lld -Wl,--no-pie $SV_OBJS -o _build/sv
# Acceptance 4: static, no undefined symbols, no interpreter.
if $READELF -l _build/sv | grep -q -E 'INTERP|DYNAMIC'; then
  echo "build.sh: sv has an interpreter or dynamic section" >&2
  exit 1
fi
undef="$($NM -u _build/sv)"
if [ -n "$undef" ]; then
  echo "build.sh: sv has undefined symbols:" >&2
  echo "$undef" >&2
  exit 1
fi
_end "built _build/sv ($(_filesize _build/sv))"

# ---- the Garden image: initramfs and the VZ runner (macOS only) ------------

if [ "$(uname -s)" != Darwin ]; then
  echo "$0: not macOS: skipping _build/initramfs.cpio and _build/vzrun"
  exit 0
fi

# The kernel, and the initramfs writer with it, are linux/build.sh's: the one
# script that knows about the kernel (docs/m1.md 1.1).
if [ ! -x _build/linux/gen_init_cpio ] || [ ! -f _build/linux/Image ] \
  || [ linux/garden.config -nt _build/linux/Image ]; then
  echo "build.sh: no kernel, or linux/garden.config changed: running linux/build.sh"
  linux/build.sh
fi

# /init is sv; the images are under /apps; /garden is where sv mounts the
# virtio-fs share. /dev/console is static because the kernel opens it for
# init before anything is mounted; every other node comes from the devtmpfs
# sv mounts on /dev, since the kernel mounts none for an initramfs
# (docs/m1.md 1.2, docs/m2.md 8).
_begin "build _build/initramfs.cpio"
{
  echo "dir /dev 0755 0 0"
  echo "nod /dev/console 0600 0 0 c 5 1"
  echo "dir /garden 0755 0 0"
  echo "dir /apps 0755 0 0"
  echo "file /init _build/sv 0755 0 0"
  for bin in _build/apps/*.bin; do
    echo "file /apps/$(basename "$bin") $bin 0644 0 0"
  done
} > _build/initramfs.list
_build/linux/gen_init_cpio _build/initramfs.list > _build/initramfs.cpio
_end "built _build/initramfs.cpio ($(_filesize _build/initramfs.cpio))"

# Rebuilt only when its source changed: swiftc takes seconds. Ad-hoc signed
# with the virtualization entitlement, without which the framework refuses.
vzrun_stale=0
for f in tools/vzrun/*.swift tools/vzrun.entitlements; do
  [ -x _build/vzrun ] && [ ! "$f" -nt _build/vzrun ] || vzrun_stale=1
done
if [ "$vzrun_stale" = 1 ]; then
  if ! command -v swiftc >/dev/null; then
    echo "build.sh: swiftc not found (xcode-select --install)" >&2
    exit 1
  fi
  _begin "build _build/vzrun"
  swiftc -O tools/vzrun/*.swift -o _build/vzrun
  codesign --force --sign - --entitlements tools/vzrun.entitlements _build/vzrun
  _end "built _build/vzrun ($(_filesize _build/vzrun))"
fi

# garden (docs/m6.md 7): the Mac program that speaks the agent port and
# MCP, built as vzrun is; it needs no entitlement.
garden_stale=0
for f in tools/garden/*.swift; do
  [ -x _build/garden ] && [ ! "$f" -nt _build/garden ] || garden_stale=1
done
if [ "$garden_stale" = 1 ]; then
  if ! command -v swiftc >/dev/null; then
    echo "build.sh: swiftc not found (xcode-select --install)" >&2
    exit 1
  fi
  _begin "build _build/garden"
  swiftc -O tools/garden/*.swift -o _build/garden
  _end "built _build/garden ($(_filesize _build/garden))"
fi

# The store: a sparse disk image that vzrun attaches as a virtio-blk device
# and sv keeps its own layout on (docs/m2.md 2): 8193 extents of 2 MiB, the
# first for metadata. Created empty once; sv formats it on the first boot;
# deleting it wipes the store.
if [ ! -f _build/store.img ]; then
  _begin "create _build/store.img"
  dd if=/dev/zero of=_build/store.img bs=2097152 count=0 seek=8193 2>/dev/null
  _end "created _build/store.img (sparse, 8193 extents of 2 MiB)"
fi
