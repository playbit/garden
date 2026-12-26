# Build the archive for publication with gmake linux-worker-package.
# LLVM remains available for explicit control images.
# TOOLCHAIN is a CMake toolchain file for static AArch64 Linux C and C++.
GUEST_CC_DIR := linux/compiler
WORKER_BUILD := $(B)/linux-worker
MUSL_CROSS_ROOT ?= $(HOME)/playbit/llvm/build-target/aarch64-linux
export MUSL_CROSS_ROOT
TOOLCHAIN ?= linux/compiler/musl.cmake
NATIVE_TOOLS ?= /opt/homebrew/opt/llvm/bin
WORKER_BINARIES := $(WORKER_BUILD)/garden-llvm $(WORKER_BUILD)/garden-cc-service

ifeq ($(TARGET),web)
# The smaller native LLVM build increased cold build time in Chromium.
WORKER_C_FLAGS := -Os -DNDEBUG
WORKER_CXX_FLAGS := -Os -DNDEBUG
WORKER_UNWIND := ON
WORKER_LTO := OFF
WORKER_EPHEMERAL_CC := ON
GUEST_CC_PACKAGE := $(WORKER_BUILD)
GUEST_CC_INPUTS := $(WORKER_BUILD)/worker.ok
.PHONY: force-worker-flags
$(WORKER_BUILD)/cell.flags: force-worker-flags
	@mkdir -p $(@D)
	@printf '%s\n' '$(CELL_FLAGS)' > $@.tmp
	@if cmp -s $@.tmp $@; then rm $@.tmp; else mv $@.tmp $@; fi
$(SDK_OBJS): $(WORKER_BUILD)/cell.flags
else
WORKER_C_FLAGS := -Oz -DNDEBUG
# CMake probes the C++ flags before LLVM_ENABLE_LTO takes effect.
WORKER_CXX_FLAGS := -Oz -DNDEBUG -fvisibility=hidden -flto=full -fwhole-program-vtables -fvirtual-function-elimination
WORKER_UNWIND := OFF
WORKER_LTO := Full
WORKER_EPHEMERAL_CC := OFF
GUEST_CC_PACKAGE := $(GUEST_LLVM_PKG)
GUEST_CC_INPUTS := $(GUEST_LLVM_PKG)/package.ok deps/llvm/guest-package
.PHONY: linux-worker-package
GUEST_LLVM_DIST := _build/deps/garden-llvm-$(LLVM_RELEASE)-aarch64-linux.tar.xz
linux-worker-package: $(GUEST_LLVM_DIST)
$(GUEST_LLVM_DIST): $(WORKER_BUILD)/worker.ok linux/compiler/package.py linux/compiler/musl-COPYRIGHT
	python3 linux/compiler/package.py $(LLVM_SOURCE) $(LLVM_PKG) $(WORKER_BUILD) $@
	shasum -a 256 $@
endif

# One make target owns both binaries. If either was removed, rerun the recipe.
ifneq ($(words $(wildcard $(WORKER_BINARIES))),2)
.PHONY: worker-binary-missing
$(WORKER_BUILD)/worker.ok: worker-binary-missing
endif

$(WORKER_BUILD)/worker.ok: deps/llvm/package $(LLVM_SOURCE)/source.ok $(LLVM_PKG)/package.ok $(TOOLCHAIN) \
    $(wildcard linux/compiler/*.c) linux/compiler/CMakeLists.txt linux/compiler/worker.mk \
    deps/llvm/garden-llvm.cpp deps/llvm/cc1.py cell/build.h cell/build_cache.h cell/init.h \
    cell/sys.h lib/kv.h lib/sha256.c lib/sha256.h $(if $(filter web,$(TARGET)),$(WORKER_BUILD)/cell.flags) | check-release-compiler
	@rm -f $@
	@test -f "$(TOOLCHAIN)" || { echo 'Set TOOLCHAIN to an AArch64 Linux CMake toolchain file' >&2; exit 1; }
	@mkdir -p $(WORKER_BUILD)
	@cd $(WORKER_BUILD) && python3 $(abspath deps/llvm/cc1.py) $(abspath $(LLVM_PKG))/bin/llvm $(firstword $(subst ., ,$(LLVM_RELEASE))) $(CELL_FLAGS)
	cmake -G Ninja -S $(LLVM_SOURCE)/llvm -B $(WORKER_BUILD)/build \
	  -DCMAKE_TOOLCHAIN_FILE=$(abspath $(TOOLCHAIN)) -DCMAKE_BUILD_TYPE=MinSizeRel \
	  -DCMAKE_C_FLAGS_MINSIZEREL='$(WORKER_C_FLAGS)' -DCMAKE_CXX_FLAGS_MINSIZEREL='$(WORKER_CXX_FLAGS)' \
	  -DLLVM_HOST_TRIPLE=aarch64-unknown-linux-musl -DLLVM_DEFAULT_TARGET_TRIPLE=aarch64-unknown-none-elf \
	  -DLLVM_TARGETS_TO_BUILD=AArch64 -DLLVM_ENABLE_PROJECTS='clang;lld' \
	  -DLLVM_NATIVE_TOOL_DIR=$(NATIVE_TOOLS) -DLLVM_TABLEGEN=$(NATIVE_TOOLS)/llvm-tblgen \
	  -DCLANG_TABLEGEN=$(NATIVE_TOOLS)/clang-tblgen \
	  -DLLVM_EXTERNAL_PROJECTS=garden -DLLVM_EXTERNAL_GARDEN_SOURCE_DIR=$(abspath $(GUEST_CC_DIR)) \
	  -DGARDEN_CC1_DIR=$(abspath $(WORKER_BUILD)) -DGARDEN_ROOT=$(CURDIR) \
	  -DGARDEN_EPHEMERAL_CC=$(WORKER_EPHEMERAL_CC) \
	  -DLLVM_ENABLE_UNWIND_TABLES=$(WORKER_UNWIND) -DLLVM_ENABLE_LTO=$(WORKER_LTO) \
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

# The worker uses the ordinary object order, with link-selectable defaults
# in its entry object. The installed SDK and boot stay on the embedded page.
$(B)/guest-start.o: cell/start.S cell/sys.h $(SDK_REF)/clang.ok linux/compiler/worker.mk Makefile
	@$(SDK_CC) -mgeneral-regs-only $(CELL_ISA_FLAG) -I$(B) -DCELL_RUNTIME_LINK -c $< -o $@
$(B)/guest.ld: linux/compiler/guest.ld.S cell/cell.ld cell/sys.h linux/compiler/worker.mk Makefile tools/cell-runtime.py $(RUNTIME).bin $(RUNTIME).elf
	@$(CC) $(CELL_TARGET) -I. -E -P $< -o $@.tmp
	@python3 tools/cell-runtime.py $(NM) $(CELL_ISA) $(RUNTIME).elf $(RUNTIME).bin --link >> $@.tmp
	@mv $@.tmp $@
$(B)/llvm-files: $(B)/guest-start.o $(B)/guest.ld $(GUEST_CC_INPUTS) linux/compiler/image.py $(SDK_OBJS) $(SDK_REF)/cell/cell.ld $(wildcard lang/*.c) Makefile linux/compiler/worker.mk
	@python3 linux/compiler/image.py $@ $(GUEST_CC_PACKAGE) $(SDK_REF) $(CELL_OBJS) -- $(LLVM_PKG)/bin/llvm $(SDK_CLANG) $(SDK_REF)/$(SDK_RES) $(CELL_FLAGS)
-include $(B)/llvm-files.d

# Keep the existing authenticated startup exchange. Only the LLVM
# control image supplies a C compiler or accepts compilation jobs.
ifeq ($(TARGET),web)
GRANT_SERVICE := $(GUEST)/cc-service
$(B)/cc-files: $(GRANT_SERVICE)
else
GRANT_SERVICE := $(GUEST_LLVM_PKG)/garden-cc-service
$(B)/cc-files: $(GUEST_LLVM_PKG)/package.ok deps/llvm/guest-package
endif
$(B)/cc-files: $(GUEST)/sdk.o linux/compiler/grant.py linux/compiler/musl-COPYRIGHT linux/compiler/worker.mk Makefile
	@python3 linux/compiler/grant.py $@ $(GRANT_SERVICE) $(GUEST)

# Disposable images have no profile device for a persistent key.
$(GUEST)/cc-service $(B)/pi-gpu/garden-cc-service: \
    linux/compiler/service.c linux/compiler/confine.c lib/sha256.c cell/build.h cell/build_cache.h Makefile
	@mkdir -p $(@D)
	@$(CC) --target=aarch64-linux-musl --sysroot=$(MUSL_CROSS_ROOT)/sysroot -march=$(CELL_MARCH) \
	  -static -Os -I. -isystem $(shell $(CC) -print-resource-dir)/include -Wall -Wextra -Werror \
	  -DGARDEN_EPHEMERAL_CC -ffunction-sections -fdata-sections -B$(MUSL_CROSS_ROOT)/../phony \
	  $(CELL_LINKER) --rtlib=compiler-rt -resource-dir=$(MUSL_CROSS_ROOT)/builtins-for-s1-cc \
	  -Wl,--gc-sections $(filter %.c,$^) -o $@
