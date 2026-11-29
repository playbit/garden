#!/usr/bin/env bash
# host/web/run.sh, in the VM: host/web/vm.sh run.sh <log name> <timeout s>
# <sv words and test names...>. Boots _build/web/garden.cpio (mkcpio.sh) on
# Garden's unkernel kernel under Node, with a 1 GiB store on unkernel's block
# device, /dev/wda, which store= tells sv. A name is a test of the
# initramfs: hello is /garden/_build/tests/hello.bin, hello.g its G twin.
# Each console line is stamped with the host's milliseconds since the start
# and kept in _build/web/run-<log name>.log.
#
#   KERNEL=stock   unkernel's kernel without Garden's changes, the control
#   KEEP=1         the store of the run before, for a second boot on it
#   NOJIT=1        kwemu's interpreter only
#   MEM=<MiB>      the guest's memory, 2048 without it
#
# unkernel's CLI exits 0 whenever the guest powers off, which is how sv
# ends every run: the result is what was printed.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$(cd "$HERE/../.." && pwd)/_build/web"
U="$HOME/unkernel"
name=$1
timeout=$2
shift 2
kernel="${KERNEL:-garden}"
case "$kernel" in
stock) k="$U/vendor/build/kernel/vmlinux32.wasm" ;;
garden) k="$U/vendor/build/kernel-garden/vmlinux32.wasm" ;;
*) echo "$0: KERNEL is stock or garden" >&2; exit 2 ;;
esac
options=""
binaries=""
for arg; do
	case "$arg" in
	*=*) options="$options $arg" ;;
	*) binaries="$binaries /garden/_build/tests/$arg.bin" ;;
	esac
done
store="$HOME/store-$kernel.img"
if [ "${KEEP:-}" != 1 ] || [ ! -f "$store" ]; then
	rm -f "$store"
	truncate -s 1G "$store"
fi
extra=()
[ "${NOJIT:-}" = 1 ] && extra+=(--no-jit)
cd "$U"
set +e
node js/cli.ts --kernel "$k" --initrd "$OUT/garden.cpio" \
	--append "console=hvc0 rdinit=/init store=/dev/wda$options --$binaries" \
	--disk "$store" --mem "${MEM:-2048}" --no-net --no-vsock --timeout "$timeout" "${extra[@]}" \
	< /dev/null 2>&1 | node "$HERE/stamp.mjs" > "$OUT/run-$name.log"
code=${PIPESTATUS[0]}
set -e
tr -d '\r' < "$OUT/run-$name.log"
echo "cli exit $code"
