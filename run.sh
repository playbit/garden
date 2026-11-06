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
for f in $args; do
    [ -f "$f" ] || _err "$f: no such file"
done

exec $args "$cmdline" 1024 4 "$PWD"
