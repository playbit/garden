#!/bin/sh
# After gmake, boot a disposable initramfs that exercises both storage hooks.
set -eu
cd "$(dirname "$0")/../.."
d=$(mktemp -d _build/ramfs-test.XXXXXXXX)
trap 'rm -rf "$d"' EXIT
cc=${LLVM:-/opt/homebrew/opt/llvm}/bin/clang
"$cc" --target=aarch64-linux-gnu -std=c11 -ffreestanding -nostdlib -nostdlibinc -fno-builtin \
  -fno-stack-protector -fno-pic -O2 -Wall -Wextra -Werror -I. -static -fuse-ld=lld \
  -Wl,--wrap=room_present -o "$d/init" sv/start.S sv/mem.c sv/print.c \
  tools/el0/ramfs.c tools/el0/ramfs-test.c
cat > "$d/list" <<LIST
dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
file /init $d/init 0755 0 0
LIST
_build/linux/gen_init_cpio "$d/list" > "$d/init.cpio"
_build/vzrun _build/linux/Image "$d/init.cpio" 'console=hvc0' 512 2 > "$d/console" 2>&1
cat "$d/console"
grep -q '^ramfs test passed' "$d/console"
