#!/bin/sh
# Run from the repo root. Keep the target's Mesa and matching ELF dependencies
# together. Only the local development image contains these binaries.
set -eu
out=$PWD/_build/pi-gpu
mkdir -p "$out"
cd "$out"
# Collect the libraries under their loader names, following symlinks on
# the Pi. No general-purpose Pi OS filesystem or user data in the image.
ssh -o BatchMode=yes "${PI5_HOST:-rpi5.local}" 'sh -se' > libs.tar <<'PI'
cd /lib/aarch64-linux-gnu
set -- libEGL.so.1 libGLESv2.so.2 libEGL_mesa.so.0 dri/v3d_dri.so libstdc++.so.6 libpthread.so.0 libdl.so.2
libs=$(ldd "$@")
if echo "$libs" | grep -q 'not found'; then echo "$libs" >&2; exit 1; fi
echo "$libs" | awk '$2 == "=>" && $3 ~ "^/lib/aarch64-linux-gnu/" {print $1}' |
  { cat; printf "%s\n" "$@" ld-linux-aarch64.so.1; } |
  sort -u | tar -chf - -T -
PI
dir=$(mktemp -d "$out/libs.XXXXXXXX")
tar -C "$dir" -xf libs.tar
cat > libs.list <<LIST
dir /lib 0755 0 0
dir /lib/dri 0755 0 0
dir /gpu 0755 0 0
slink /lib/libEGL.so libEGL.so.1 0777 0 0
slink /lib/libGLESv2.so libGLESv2.so.2 0777 0 0
LIST
for f in "$dir"/lib* "$dir"/ld-* "$dir"/dri/v3d_dri.so; do
  test -f "$f"
  echo "file /lib/${f#"$dir"/} $f 0755 0 0" >> libs.list
done
../linux/gen_init_cpio libs.list > libs.cpio.tmp
mv libs.cpio.tmp libs.cpio
