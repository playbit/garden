#!/bin/sh
set -eu
cd "$(dirname "$0")"
_err() { echo "$0: $@ (did you run build.sh?)" >&2; exit 1; }

if [ $# -eq 0 ]; then
  echo "usage: $0 <image.bin>..." >&2
  exit 1
fi

cmdline="console=hvc0 share=garden --"

for img; do
  [ -f "$img" ] || _err "$img: no such file"
  cmdline="$cmdline /garden/$img"
done

args="_build/vzrun _build/linux/Image _build/initramfs.cpio"
for f in $args _build/store.img; do
    [ -f "$f" ] || _err "$f: no such file"
done

# 2 GiB: sv's block pool is 1 GiB (docs/m2.md 5). The repository is the share
# and _build/store.img the store.
exec $args "$cmdline" 2048 4 "share=$PWD" disk=_build/store.img
