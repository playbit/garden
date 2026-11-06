#!/bin/sh
# build.sh: builds everything; nothing else does. See AGENTS.md section 4.
#
#   _build/sv                 host supervisor. Linux only: needs <linux/kvm.h>.
#                            (_build/ because sv/ is the source directory)
#   apps/<name>/<name>.bin   flat cell images. Anywhere with clang, lld and
#                            llvm-objcopy (Homebrew LLVM on macOS).
#
# Intermediates go to _build/. Run it on the Mac for the cell images, and
# inside the Linux VM for everything: limactl shell garden -- ./build.sh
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

# Flags from idea.md section 4 "Build". -fno-pic: the images are linked at a
# fixed address and sv is a static non-PIE executable; no GOT anywhere.
COMMON="-std=c11 -ffreestanding -nostdlib -fno-builtin -fno-stack-protector -fno-pic -O2 -Wall -Wextra -Werror -I."
CELL_TARGET="--target=aarch64-unknown-none-elf"
SV_TARGET="--target=aarch64-linux-gnu"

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

# ---- format code ---------------------------------------------------------
# Run clang-format when available and source is managed by git.
# Note: check .git as any file, not just dir, to support worktrees.
[ -e .git ] && command -v clang-format >/dev/null && {
  printf "%s" "Running tools/format.sh ... "
  bash tools/format.sh
  echo "done."
}

# ---- cell runtime --------------------------------------------------------
# The runtime is built with -mgeneral-regs-only (no FP/SIMD in the runtime,
# AGENTS.md section 5); apps are not, they may use SIMD.
CELL_OBJS=""
for src in cell/*.c cell/*.S; do
  [ -e "$src" ] || continue
  obj="_build/obj/${src%.*}.o"
  compile "$CELL_TARGET $COMMON -mgeneral-regs-only" "$src" "$obj"
  CELL_OBJS="$CELL_OBJS $obj"
done

# ---- apps ----------------------------------------------------------------
for dir in apps/*/; do
  [ -d "$dir" ] || continue
  name="$(basename "$dir")"
  APP_OBJS=""
  for src in "$dir"*.c; do
    [ -e "$src" ] || continue
    obj="_build/obj/${src%.*}.o"
    compile "$CELL_TARGET $COMMON" "$src" "$obj"
    APP_OBJS="$APP_OBJS $obj"
  done
  elf="_build/$name.elf"
  # shellcheck disable=SC2086
  $CC $CELL_TARGET -nostdlib -fuse-ld=lld -T cell/cell.ld $CELL_OBJS $APP_OBJS -o "$elf"
  # _start must be the first byte of the image (idea.md: entry = CELL_RAM_IPA).
  start="$($NM "$elf" | awk '$3 == "_start" { print $1 }')"
  if [ "$start" != "0000000040000000" ]; then
    echo "build.sh: $elf: _start is at 0x$start, not 0x40000000" >&2
    exit 1
  fi
  $OBJCOPY -O binary "$elf" "$dir$name.bin"
  echo "built $dir$name.bin ($(wc -c < "$dir$name.bin" | tr -d ' ') bytes)"
done

# ---- sv ------------------------------------------------------------------
if [ "$(uname -s)" != Linux ] || [ ! -r /usr/include/linux/kvm.h ]; then
  echo "skipped sv: needs Linux with <linux/kvm.h>; run inside the VM: limactl shell garden -- ./build.sh"
  exit 0
fi
SV_OBJS=""
for src in sv/*.c sv/*.S; do
  [ -e "$src" ] || continue
  obj="_build/obj/${src%.*}.o"
  compile "$SV_TARGET $COMMON" "$src" "$obj"
  SV_OBJS="$SV_OBJS $obj"
done
if [ -z "$SV_OBJS" ]; then
  echo "skipped sv: no sources in sv/ yet"
  exit 0
fi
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
echo "built _build/sv ($(wc -c < _build/sv | tr -d ' ') bytes, static, no interpreter)"
