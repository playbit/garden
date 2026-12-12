#!/bin/sh
# host/web/vm.sh: the Linux machine that builds unkernel for the web host.
# unkernel (https://github.com/pithings/unkernel) is Linux compiled to
# WebAssembly, with a CPU emulator that runs aarch64 user space: Bedrock, the
# launcher and cells run on it in a browser tab. Its build is Linux only, so
# it runs in a Lima VM (brew install lima) that sees three directories of
# the repository and nothing else of the Mac: host/web and linux, read-only,
# and _build/web, where the outputs go.
#
#   host/web/vm.sh create             make and start the VM (Fedora 44)
#   host/web/vm.sh <script> [args]    run host/web/<script> in it
#
# The order of a first build, then a run:
#   host/web/vm.sh create
#   host/web/vm.sh setup.sh           build tools, unkernel at its pinned commit
#   host/web/vm.sh build.sh           kwemu, the kernel with Garden's hook, the SDK
#   gmake                             once, for the kernel build's cpio writer
#   gmake TARGET=web                  Bedrock, the launcher and the cells for the
#                                     web host, and _build/web/garden.cpio
#   host/web/vm.sh run.sh hello 600 hello      under Node, in the VM
#   node host/web/serve.mjs 8099 host/web _build/web/site _build/web
#
# Then, in a browser with WebGPU (index.html has the query's words):
#   http://localhost:8099/?run=hello
#   http://localhost:8099/?run=apps/gpu.g,gpu_gradient.g&words=gpu=0&display=640x400
#   http://localhost:8099/?run=apps/home.g,apps/gateway.g,apps/source,apps/gpu.g,apps/clipboard.g&words=home=0 gateway=1 source=2 gpu=3 clipboard=4&display=1280x800
set -eu
cd "$(dirname "$0")/../.."
REPO="$PWD"
VM=garden-unkernel

case "${1-}" in
'')
  echo "usage: $0 create | <script> [args]" >&2
  exit 2
  ;;
create)
  mkdir -p _build/web
  if limactl list -q | grep -qx "$VM"; then
    limactl start "$VM"
  else
    limactl start --name="$VM" --tty=false --cpus=6 --memory=12 --disk=30 \
      --vm-type=vz --mount-type=virtiofs --containerd=none \
      --mount-only "$REPO/host/web" --mount-only "$REPO/linux" \
      --mount-only "$REPO/_build/web:w" template://fedora-44
  fi
  ;;
*)
  script=$1
  shift
  [ -f "host/web/$script" ] || { echo "$0: host/web/$script: no such script" >&2; exit 1; }
  exec limactl shell "$VM" -- bash "$REPO/host/web/$script" "$@"
  ;;
esac
