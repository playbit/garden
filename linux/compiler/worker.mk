# Build the archive for publication with gmake linux-worker-package.
# TOOLCHAIN is a CMake toolchain file for static AArch64 Linux C and C++.
GUEST_CC_DIR := linux/compiler
WORKER_BUILD := _build/linux-worker
MUSL_CROSS_ROOT ?= $(HOME)/playbit/llvm/build-target/aarch64-linux
export MUSL_CROSS_ROOT
TOOLCHAIN ?= linux/compiler/musl.cmake
NATIVE_TOOLS ?= /opt/homebrew/opt/llvm/bin

.PHONY: linux-worker linux-worker-package
linux-worker: $(GUEST_LLVM_PKG)/package.ok

GUEST_LLVM_DIST := _build/deps/garden-llvm-$(LLVM_RELEASE)-aarch64-linux.tar.xz
linux-worker-package: $(GUEST_LLVM_DIST)
$(GUEST_LLVM_DIST): $(WORKER_BUILD)/worker.ok linux/compiler/package.py linux/compiler/musl-COPYRIGHT
	python3 linux/compiler/package.py $(LLVM_SOURCE) $(LLVM_PKG) $(WORKER_BUILD) $@
	shasum -a 256 $@

$(WORKER_BUILD)/worker.ok: $(LLVM_SOURCE)/source.ok $(LLVM_PKG)/package.ok $(TOOLCHAIN) $(wildcard linux/compiler/*.c) linux/compiler/CMakeLists.txt linux/compiler/worker.mk deps/llvm/garden-llvm.cpp deps/llvm/cc1.py cell/build.h cell/build_cache.h cell/init.h cell/sys.h lib/kv.h lib/sha256.c lib/sha256.h | check-release-compiler
	@test -f "$(TOOLCHAIN)" || { echo 'Set TOOLCHAIN to an AArch64 Linux CMake toolchain file' >&2; exit 1; }
	@mkdir -p $(WORKER_BUILD)
	@cd $(WORKER_BUILD) && python3 $(abspath deps/llvm/cc1.py) $(abspath $(LLVM_PKG))/bin/llvm $(firstword $(subst ., ,$(LLVM_RELEASE))) $(CELL_FLAGS)
	cmake -G Ninja -S $(LLVM_SOURCE)/llvm -B $(WORKER_BUILD)/build \
	  -DCMAKE_TOOLCHAIN_FILE=$(abspath $(TOOLCHAIN)) -DCMAKE_BUILD_TYPE=MinSizeRel \
	  -DCMAKE_C_FLAGS_MINSIZEREL='-Oz -DNDEBUG' \
	  -DCMAKE_CXX_FLAGS_MINSIZEREL='-Oz -DNDEBUG -fvisibility=hidden -fwhole-program-vtables -fvirtual-function-elimination' \
	  -DLLVM_HOST_TRIPLE=aarch64-unknown-linux-musl -DLLVM_DEFAULT_TARGET_TRIPLE=aarch64-unknown-none-elf \
	  -DLLVM_TARGETS_TO_BUILD=AArch64 -DLLVM_ENABLE_PROJECTS='clang;lld' \
	  -DLLVM_NATIVE_TOOL_DIR=$(NATIVE_TOOLS) -DLLVM_TABLEGEN=$(NATIVE_TOOLS)/llvm-tblgen \
	  -DCLANG_TABLEGEN=$(NATIVE_TOOLS)/clang-tblgen \
	  -DLLVM_EXTERNAL_PROJECTS=garden -DLLVM_EXTERNAL_GARDEN_SOURCE_DIR=$(abspath $(GUEST_CC_DIR)) \
	  -DGARDEN_CC1_DIR=$(abspath $(WORKER_BUILD)) -DGARDEN_ROOT=$(CURDIR) \
	  -DLLVM_ENABLE_UNWIND_TABLES=OFF -DLLVM_ENABLE_LTO=Full \
	  -DLLVM_ENABLE_THREADS=OFF -DLLVM_ENABLE_PIC=OFF -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_ENABLE_LIBXML2=OFF \
	  -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_LIBPFM=OFF \
	  -DLLVM_ENABLE_Z3_SOLVER=OFF -DLLVM_ENABLE_CURL=OFF -DLLVM_ENABLE_PLUGINS=OFF \
	  -DCLANG_PLUGIN_SUPPORT=OFF -DCLANG_ENABLE_STATIC_ANALYZER=OFF -DCLANG_ENABLE_OBJC_REWRITER=OFF \
	  -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_APPEND_VC_REV=OFF -DLLVM_ENABLE_BINDINGS=OFF
	cmake --build $(WORKER_BUILD)/build --parallel 12 --target garden-llvm-linux garden-cc-service
	$(LLVM_BIN)/llvm-strip -o $(WORKER_BUILD)/garden-llvm $(WORKER_BUILD)/build/bin/garden-llvm-linux
	$(LLVM_BIN)/llvm-strip -o $(WORKER_BUILD)/garden-cc-service $(WORKER_BUILD)/build/bin/garden-cc-service
	@$(LLVM_BIN)/llvm-readelf -h -l -d $(WORKER_BUILD)/garden-llvm > $(WORKER_BUILD)/elf.txt
	@awk '/Machine:.*AArch64/ { arm=1 } /INTERP|NEEDED|DYNAMIC/ { dynamic=1 } END { exit !arm || dynamic }' $(WORKER_BUILD)/elf.txt
	@touch $@

$(B)/cc-files: $(GUEST_LLVM_PKG)/package.ok deps/llvm/guest-package linux/compiler/image.py $(SDK_OBJS) $(SDK_REF)/cell/cell.ld $(wildcard lang/*.c) Makefile
	@python3 linux/compiler/image.py $@ $(GUEST_LLVM_PKG) $(SDK_REF) $(CELL_OBJS) -- $(LLVM_PKG)/bin/llvm $(SDK_CLANG) $(SDK_REF)/$(SDK_RES) $(CELL_FLAGS)
-include $(B)/cc-files.d
