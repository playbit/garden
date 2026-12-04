#!/bin/sh
# host/web/mkcpio.sh, on the Mac: _build/web/garden.cpio, the initramfs the
# web host boots, from what `gmake TARGET=web` built in _build/web (the
# Makefile runs this). sv as /init, the launcher, and every cell at the path
# a run from the share gives it under vzrun, /garden/_build/..., so a cell's
# name and with it its heap and store are the same on both hosts.
set -eu
cd "$(dirname "$0")/../.."
b=${GARDEN_BUILD:-_build/web}
gen=_build/linux/gen_init_cpio
for f in "$b/sv" "$b/cell-launcher"; do
  [ -x "$f" ] || { echo "$0: no $f (gmake TARGET=web)" >&2; exit 1; }
done
[ -x "$gen" ] || { echo "$0: no $gen, the kernel build's (gmake once, for the macos target)" >&2; exit 1; }
# An incremental build can hold the old discovery fixture. Its namespace is
# available for new programs, including one just built with build-app.sh.
if [ -f "$b/tests/apdiscovery.g.bin" ]; then
  mains=$(_build/lang mains src)
fi
# C cells follow the source tree so an incremental build cannot ship a
# retired app. Include G fixtures and programs built by hand as well.
bins=$({
  for src in apps/*.c tests/*.c; do
    bin=${src%.c}.bin
    if [ -f "$b/$bin" ]; then echo "$bin"; fi
  done
  if printf '%s\n' "${mains-}" | grep -Fxq tests.apdiscovery.main; then
    echo tests/apdiscovery.g.bin
  fi
  cd "$b"
  for dir in apps tests; do
    if [ -d "$dir" ]; then
      find "$dir" -type f -name '*.g.bin' ! -path 'tests/apdiscovery.g.bin'
    fi
  done
  if [ -d programs ]; then find programs -name '*.bin' -type f; fi
} | LC_ALL=C sort)
dirs=$(for bin in $bins; do
  d=${bin%/*}
  while :; do
    echo "$d"
    case $d in (*/*) d=${d%/*} ;; (*) break ;; esac
  done
done | LC_ALL=C sort -u)
{
  echo "dir /dev 0755 0 0"
  echo "nod /dev/console 0600 0 0 c 5 1"
  echo "dir /garden 0755 0 0"
  echo "dir /garden/_build 0755 0 0"
  echo "dir /proc 0755 0 0"
  echo "file /cell $b/cell-launcher 0755 0 0"
  echo "file /system-assets $b/system-assets 0444 0 0"
  echo "file /init $b/sv 0755 0 0"
  for d in $dirs; do echo "dir /garden/_build/$d 0755 0 0"; done
  for bin in $bins; do echo "file /garden/_build/$bin $b/$bin 0644 0 0"; done
} > "$b/garden.list"
# Use the same executable-manifest reader as run.sh, including for programs
# built by hand. The page consults these guest paths before choosing init.
: > "$b/resource-programs.tmp"
for bin in $bins; do
  needs=$(_build/garden --binary-needs-resources "$b/$bin")
  if [ "$needs" = 1 ]; then echo "/garden/_build/$bin" >> "$b/resource-programs.tmp"; fi
done
"$gen" "$b/garden.list" > "$b/garden.cpio"
mv "$b/resource-programs.tmp" "$b/resource-programs"
ls -l "$b/garden.cpio"
