# LLVM source builds for the maintainers of the Mac and Linux packages.
LLVM_RELEASE := 23.1.6
LLVM_SHA256 := d3b86ab29cfb4445a6652e5c2642ccc75e04e38084dde3701d323320f35a31da
LLVM_ARCHIVE := llvm-project-$(LLVM_RELEASE).src.tar.xz
LLVM_SOURCE_URL := https://github.com/llvm/llvm-project/releases/download/llvmorg-$(LLVM_RELEASE)/$(LLVM_ARCHIVE)
LLVM_SOURCE := _build/deps/llvm-$(LLVM_SHA256)/src

$(LLVM_SOURCE)/source.ok: deps/llvm/aarch64-elf.patch
	@mkdir -p $(@D)
	@set -eu; archive=_build/deps/$(LLVM_ARCHIVE); \
	  verify() { echo "$(LLVM_SHA256)  $$1" | shasum -a 256 -c -; }; \
	  if [ ! -f "$$archive" ] || ! verify "$$archive"; then \
	    part=$$(mktemp "$$archive.XXXXXX"); trap 'rm -f "$$part"' EXIT; \
	    curl -fL --retry 3 -o "$$part" '$(LLVM_SOURCE_URL)'; verify "$$part"; mv -f "$$part" "$$archive"; \
	  fi; \
	  tar -mxJf "$$archive" -C $(@D) --strip-components=1; \
	  patch -s -F 0 -d $(@D) -p1 < $<
	@touch $@

ifeq ($(TARGET),macos)
LLVM_BUILD := _build/deps/llvm-$(LLVM_SHA256)/build
LLVM_HELPER := $(LLVM_BUILD)/bin/garden-llvm

# Reconfigure only when the flags baked into cc1 actually change, including
# an override on the make command line.
.PHONY: force-llvm-flags
$(LLVM_BUILD)/cell.flags: force-llvm-flags
	@mkdir -p $(@D)
	@printf '%s\n' '$(CELL_FLAGS)' > $@.tmp
	@if cmp -s $@.tmp $@; then rm $@.tmp; else mv -f $@.tmp $@; fi

$(LLVM_BUILD)/compiler.ok: $(LLVM_SOURCE)/source.ok $(LLVM_BUILD)/cell.flags deps/llvm/package.mk deps/llvm/CMakeLists.txt deps/llvm/garden-llvm.cpp deps/llvm/cc1.py Makefile
	@cmake -S $(LLVM_SOURCE)/llvm -B $(LLVM_BUILD) -G Ninja \
	  -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_C_COMPILER=/usr/bin/clang -DCMAKE_CXX_COMPILER=/usr/bin/clang++ \
	  -DCMAKE_C_FLAGS_MINSIZEREL='-Oz -DNDEBUG' -DCMAKE_CXX_FLAGS_MINSIZEREL='-Oz -DNDEBUG' \
	  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=$(MACOS_MIN) \
	  -DLLVM_APPEND_VC_REV=OFF -DLLVM_ENABLE_PROJECTS='clang;lld' -DLLVM_TARGETS_TO_BUILD=AArch64 \
	  -DLLVM_TOOL_LLVM_DRIVER_BUILD=ON -DLLVM_DISTRIBUTION_COMPONENTS='clang;lld;llvm-nm;llvm-objcopy' \
	  -DCLANG_ENABLE_STATIC_ANALYZER=OFF -DCLANG_ENABLE_OBJC_REWRITER=OFF -DCLANG_PLUGIN_SUPPORT=OFF \
	  -DLLVM_ENABLE_PLUGINS=OFF -DLLVM_ENABLE_LIBEDIT=OFF -DLLVM_ENABLE_LIBXML2=OFF \
	  -DLLVM_EXTERNAL_PROJECTS=garden -DLLVM_EXTERNAL_GARDEN_SOURCE_DIR=$(abspath deps/llvm) \
	  -DGARDEN_CELL_FLAGS='$(CELL_FLAGS)' -DLLVM_ENABLE_LIBPFM=OFF -DLLVM_ENABLE_Z3_SOLVER=OFF \
	  -DLLVM_ENABLE_UNWIND_TABLES=OFF -DLLVM_ENABLE_CURL=OFF -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_ZLIB=OFF \
	  -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF
	@cmake --build $(LLVM_BUILD) --target garden-llvm clang-resource-headers
	@touch $@

LLVM_DIST := _build/deps/garden-llvm-$(LLVM_RELEASE)-aarch64-macos.tar.xz

.PHONY: llvm-package
llvm-package: $(LLVM_DIST)

# Audit before strip, when implementation symbols are still available.
# LLVM_TARGETS_TO_BUILD alone does not remove other object-format writers.
$(LLVM_DIST): $(LLVM_BUILD)/compiler.ok deps/llvm/package.sh
	@nm -Uj $(LLVM_HELPER) > $(LLVM_BUILD)/helper.symbols
	@awk '/^_LLVMInitializeAArch64TargetInfo$$/ { aarch64=1 } /createAArch64ELFObjectWriter/ { elf=1 } \
	  /^_LLVMInitialize.*TargetInfo$$/ && $$0 != "_LLVMInitializeAArch64TargetInfo" { print; bad=1 } \
	  /create(Darwin|Wasm|WinCOFF|COFF|XCOFF|GOFF|SPIRV|DXContainer)(AsmParser|ObjectWriter)|MachObjectWriterC[12]|DXContainerObjectWriterC[12]|3lld[0-9]+(macho|coff|wasm|mingw)4link/ { print; bad=1 } \
	  END { exit bad || !aarch64 || !elf }' $(LLVM_BUILD)/helper.symbols
	@otool -L $(LLVM_HELPER) > $(LLVM_BUILD)/helper.dylibs
	@awk 'NR > 1 && $$1 != "/usr/lib/libSystem.B.dylib" && $$1 != "/usr/lib/libc++.1.dylib" { print; bad=1 } \
	  END { exit bad }' $(LLVM_BUILD)/helper.dylibs
	@deps/llvm/package.sh "$(LLVM_SOURCE)" "$(LLVM_BUILD)" "$@"
endif
