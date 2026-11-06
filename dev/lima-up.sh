#!/bin/sh
# Create or start the "os" Lima VM and verify that KVM works inside it.
set -eu
cd "$(dirname "$0")/.."
if ! command -v limactl >/dev/null 2>&1; then
  echo "limactl not found. Install Lima: brew install lima" >&2
  exit 1
fi
echo "lima: $(limactl --version)"
if limactl list -q 2>/dev/null | grep -qx os; then
  limactl start os
else
  limactl start --tty=false --name=os dev/lima.yaml
fi
echo "--- inside the VM:"
limactl shell os -- sh -c '
  set -e
  echo "kernel:   $(uname -r)"
  echo "pagesize: $(getconf PAGESIZE)"
  ls -l /dev/kvm
  sudo dmesg 2>/dev/null | grep -i kvm | head -5 || true
  clang --version | head -1
  ld.lld --version | head -1
  test -r /usr/include/linux/kvm.h && echo "linux/kvm.h: ok"
'
echo
echo "ok. Run commands inside the VM from this directory with:"
echo "  limactl shell os -- <command>"
