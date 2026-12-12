#!/usr/bin/env bash
# host/web/build.sh, in the VM (host/web/vm.sh build.sh): unkernel's CPU
# emulator and its kernel twice, as unkernel has it (the control) and with
# what Garden needs of a host kernel, then unkernel's browser SDK as one
# module. Outputs, on the Mac under _build/web/site:
#
#   vmlinux32.wasm   the kernel: Linux 7.3.4, unkernel's arch/wasm, and
#                      linux/task-map.inc  the shmem hook Bedrock grants a cell
#                                          its pages through, as it is
#                      host/web/esr.patch  an ESR record in a signal's frame,
#                                          which the launcher reads to tell
#                                          a store from a load (cell/hcall.c)
#   sdk/web.js       unkernel's js/web.ts, bundled by esbuild
#
# Both kernels stay in the VM under ~/unkernel/vendor/build (kernel, the
# control, and kernel-garden); run.sh boots either. Idempotent: a second
# run builds what changed.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
OUT="$REPO/_build/web"
U="$HOME/unkernel"
K="$U/vendor/src/linux-wasm-kernel"
G="$U/vendor/src/linux-garden"
export JOBS="${JOBS:-6}" KW_SMP=0

cd "$U"
# unkernel applies its kernel patches once, to the branch kw-arm64-user of
# the kernel tree, and never again while the branch is there
# (kernel/build.sh, prepare_kernel_tree). So a pin whose patches are not
# the ones the branch was made from (setup.sh, UNKERNEL_COMMIT) has that
# branch set aside here, under its commit's name so that none is ever
# written over, and unkernel's build applies the series anew. The tree
# remembers whose patches it has. A branch set aside stays until someone
# deletes it, one for each move of the pin and for each build that failed
# before the tree was noted. A tree whose tracked files differ from its
# commit is refused before anything moves: unkernel's checkout would
# refuse it after, with the branch gone. Files it does not track and
# changes only in its index are not looked at, and fail there. Only the
# kernel's patches are followed: unkernel keeps the linker and the
# Binaryen it once built whatever a later pin asks for.
SERIES="$(git rev-parse HEAD:kernel/patches/linux)"
if [ -e "$K/.git" ] && git -C "$K" rev-parse -q --verify refs/heads/kw-arm64-user >/dev/null &&
	[ "$(git -C "$K" config --get garden.series || true)" != "$SERIES" ]; then
	if ! git -C "$K" diff --quiet HEAD; then
		echo "$0: $K has changes that are not committed, and the pin's kernel patches are to be applied anew: commit or discard them, then build again" >&2
		exit 1
	fi
	git -C "$K" branch -M kw-arm64-user "kw-arm64-user-$(git -C "$K" rev-parse --short refs/heads/kw-arm64-user)"
fi
zig build -Dkwemu-jit=true
kernel/build.sh kernel # the patched wasm-ld, the kernel tree, the control kernel
git -C "$K" config garden.series "$SERIES"
kernel/build.sh base   # unkernel's own initramfs, for its smoke test

# Garden's Linux kernel: a worktree of unkernel's branch with the two changes,
# built beside the control. Its branch is put on unkernel's at every
# build, which takes the two changes out again and follows a moved pin.
# The hook goes in as linux/build.sh puts it in Garden's own kernel.
if [ ! -e "$G/.git" ]; then
	git -C "$K" worktree add -q -b garden "$G" kw-arm64-user
fi
cd "$G"
git checkout -q -f -B garden kw-arm64-user
awk '
  $0 == "static const struct file_operations shmem_file_operations = {" {
    print "#include \"task-map.inc\""
    print
    print "\t.unlocked_ioctl = garden_task_ioctl,"
    found++
    next
  }
  { print }
  END { if (found != 1) exit 1 }
' mm/shmem.c > mm/shmem.c.new
mv mm/shmem.c.new mm/shmem.c
cp "$REPO/linux/task-map.inc" "$REPO/linux/task-map.h" mm/
git apply "$HERE/esr.patch"
git --no-pager diff --stat
cd "$U"
KSRC="$G" KOUT="$U/vendor/build/kernel-garden" KW_BASE_OUT="$U/vendor/build/garden-base" kernel/build.sh kernel

rm -rf "$OUT/site/sdk" # esbuild names its chunks by their content: an earlier pin's would stay
mkdir -p "$OUT/site/sdk"
cp "$U/vendor/build/kernel-garden/vmlinux32.wasm" "$OUT/site/"
npx --yes esbuild@0.25.0 js/web.ts --bundle --format=esm --splitting --target=es2022 \
	--outdir="$OUT/site/sdk" --log-level=error
ls -l "$OUT/site" "$OUT/site/sdk"
