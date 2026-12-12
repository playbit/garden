#!/bin/sh
# After gmake, boot a disposable initramfs that exercises both storage hooks.
set -eu
cd "$(dirname "$0")/.."
d=$(mktemp -d _build/child-pages.XXXXXXXX)
trap 'rm -rf "$d"' EXIT
cc=${LLVM:-/opt/homebrew/opt/llvm}/bin/clang
"$cc" --target=aarch64-linux-gnu -std=c11 -ffreestanding -nostdlib -nostdlibinc -fno-builtin \
  -fno-stack-protector -fno-pic -ffunction-sections -fdata-sections -O2 -Wall -Wextra -Werror -I. -static -fuse-ld=lld \
  -Wl,--gc-sections -o "$d/init" bedrock/start.S bedrock/mem.c bedrock/print.c bedrock/stdout.c \
  bedrock/room.c bedrock/task_mem.c tools/child-pages.c
cat > "$d/list" <<LIST
dir /proc 0755 0 0
dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
file /init $d/init 0755 0 0
LIST
_build/linux/gen_init_cpio "$d/list" > "$d/init.cpio"
_build/vzrun _build/linux/Image "$d/init.cpio" 'console=hvc0' 512 2 > "$d/console" 2>&1
cat "$d/console"
grep -q '^child pages test passed' "$d/console"
