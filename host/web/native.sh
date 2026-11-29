#!/bin/sh
# host/web/native.sh <log name> <sv words and test names...>, on the Mac: the
# web host's initramfs on Garden's own kernel under vzrun, the control for a
# run under unkernel: the same sv and the same binaries. VZRUN names the
# runner, _build/vzrun without it, and VZRUN_OPTS its own words, as gpu=1
# for a line with gpu=<cell>. The store is _build/web/store-native.img,
# on a clone the run throws away unless KEEP=1. Each console line is stamped
# as run.sh stamps unkernel's, and kept in _build/web/native-<log name>.log.
set -eu
cd "$(dirname "$0")/../.."
name=$1
shift
options=""
binaries=""
for arg; do
  case "$arg" in
  *=*) options="$options $arg" ;;
  *) binaries="$binaries /garden/_build/tests/$arg.bin" ;;
  esac
done
incognito="incognito=1"
[ "${KEEP:-}" = 1 ] && incognito=""
store=_build/web/store-native.img
[ -f "$store" ] || dd if=/dev/zero of="$store" bs=2097152 count=0 seek=8192 2>/dev/null
"${VZRUN:-_build/vzrun}" _build/linux/Image _build/web/garden.cpio \
  "console=hvc0 driver_async_probe=virtio-pci$options --$binaries" \
  "${MEM:-2048}" 4 disk="$store" $incognito ${VZRUN_OPTS:-} \
  < /dev/null 2>&1 | node host/web/stamp.mjs > "_build/web/native-$name.log"
tr -d '\r' < "_build/web/native-$name.log" | grep -v '^ *[0-9]* \['
