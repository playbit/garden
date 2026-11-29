#!/usr/bin/env bash
# host/web/setup.sh, in the VM (host/web/vm.sh setup.sh): the build tools
# unkernel's setup.sh asks for, from Fedora's packages, and unkernel at the
# commit the web host is written against. Fedora 44 has clang 22.1.8, the
# version unkernel tests with, and Zig 0.16.
set -euo pipefail
UNKERNEL_COMMIT=df6d726178d9f37b141a8f3af5f355cc36590f67 # v0.2.0-261128-df6d726

sudo dnf install -y -q clang lld llvm zig nodejs24 cmake ninja-build gcc gcc-c++ make flex bison bc m4 \
	python3 git curl tar gzip bzip2 xz zstd coreutils e2fsprogs patch perl diffutils findutils \
	cpio rsync which file elfutils-libelf-devel openssl-devel
command -v node >/dev/null || sudo ln -sf "$(command -v node-24)" /usr/local/bin/node
cd "$HOME"
if [ ! -d unkernel/.git ]; then
	git clone -q https://github.com/pithings/unkernel
fi
cd unkernel
git fetch -q origin "$UNKERNEL_COMMIT" || true
git checkout -q "$UNKERNEL_COMMIT"
git log --oneline -1
./setup.sh --check
