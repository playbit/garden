#!/usr/bin/env bash
# host/web/build.sh, in the VM (host/web/vm.sh build.sh): unkernel's CPU
# emulator and its kernel twice, as unkernel has it (the control) and with
# what Garden needs of a host kernel, then unkernel's browser SDK as one
# module. Outputs, on the Mac under _build/web/site:
#
#   vmlinux32.wasm   the kernel: Linux 7.3.4, unkernel's arch/wasm, and
#                      linux/task-map.inc  the shmem hook sv grants a cell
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
zig build -Dkwemu-jit=true
kernel/build.sh kernel # the patched wasm-ld, the kernel tree, the control kernel
kernel/build.sh base   # unkernel's own initramfs, for its smoke test

# Garden's kernel: a worktree of unkernel's branch with the two changes,
# built beside the control. The hook goes in as linux/build.sh puts it in
# Garden's own kernel.
if [ ! -e "$G/.git" ]; then
	git -C "$K" worktree add -q -b garden "$G" kw-arm64-user
fi
cd "$G"
git checkout -q -- .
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

mkdir -p "$OUT/site/sdk"
cp "$U/vendor/build/kernel-garden/vmlinux32.wasm" "$OUT/site/"
npx --yes esbuild@0.25.0 js/web.ts --bundle --format=esm --splitting --target=es2022 \
	--outdir="$OUT/site/sdk" --log-level=error
ls -l "$OUT/site" "$OUT/site/sdk"
