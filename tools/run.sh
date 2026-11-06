#!/bin/sh
# tools/run.sh <image.bin>...: the dev loop (docs/m1.md 1.3). Builds
# everything, boots the Garden image with this repository shared over
# virtio-fs as "garden", and has sv run the images from the share:
#
#   tools/run.sh apps/hello/hello.bin
#
# Paths are relative to the repository. They go after "--" on the kernel
# command line: the kernel passes everything after it to init as arguments
# verbatim, where a word before it is dropped if it contains a dot (the
# module.parameter syntax). The result of a run is what was printed: vzrun
# exits 0 whenever the guest powered off.
set -eu
cd "$(dirname "$0")/.."
if [ $# -eq 0 ]; then
  echo "usage: tools/run.sh <image.bin>..." >&2
  exit 1
fi
./build.sh
cmdline="console=hvc0 share=garden --"
for img; do
  if [ ! -f "$img" ]; then
    echo "tools/run.sh: $img: no such file" >&2
    exit 1
  fi
  cmdline="$cmdline /garden/$img"
done
exec _build/vzrun _build/linux/Image _build/initramfs.cpio "$cmdline" 1024 4 "$PWD"
