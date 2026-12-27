# Compile the release SDK's runtime and the G cells on the starter disk
# independently of the development compiler. Keep the ELF as the reference
# for objcopy and for the same _start check as a development build.
SDK_REF := $(B)/release-sdk
SDK_RES := lib/clang/$(firstword $(subst ., ,$(LLVM_RELEASE)))
# clang reads CPATH and C_INCLUDE_PATH even for freestanding targets. Keep
# host shell settings out of both builds, including driver configuration.
SDK_ENV := /usr/bin/env -i PATH=/usr/bin:/bin
SDK_CLANG := clang --no-default-config -resource-dir
SDK_TOOL := $(SDK_ENV) $(LLVM_PKG)/bin/llvm
SDK_CC := $(SDK_TOOL) $(SDK_CLANG) $(SDK_REF)/$(SDK_RES) $(CELL_FLAGS)
SDK_OBJS := $(addprefix $(SDK_REF)/,$(CELL_OBJS))
ifeq ($(TARGET),macos)
SDK_PROGRAMS := apps/gateway.g apps/gpu.g apps/fs.g programs/sys/home/drawings.g apps/clipboard.g apps/quicprovider.g apps/gardenap.g apps/vault.g apps/replicator.g tests/counter.g
SDK_PROGRAM_OBJS := $(SDK_PROGRAMS:%=$(SDK_REF)/%.o)
endif
ifeq ($(TARGET),web)
SDK_GUEST_NOTICES := $(LLVM_SOURCE)/source.ok linux/compiler/musl-COPYRIGHT
else
SDK_GUEST_NOTICES := deps/llvm/guest-package $(GUEST_LLVM_PKG)/package.ok
endif

# The Mac release package bakes in its cc1 flags. The web helper is built
# locally using the browser target's flags.
.PHONY: check-release-compiler
check-release-compiler: $(LLVM_PKG)/package.ok
ifeq ($(TARGET),macos)
	@printf '%s\n' '$(CELL_FLAGS)' | cmp -s - $(LLVM_PKG)/cell.flags || { \
	  echo "CELL_FLAGS changed: rebuild and pin the LLVM package (docs/running.md)" >&2; exit 1; }
endif

$(SDK_REF)/clang.ok: deps/llvm/package $(LLVM_PKG)/package.ok host/macos/package.mk $(SDK_GUEST_NOTICES) | check-release-compiler
ifneq ($(TARGET),web)
	@cmp $(LLVM_PKG)/cell.flags $(GUEST_LLVM_PKG)/cell.flags
endif
	@mkdir -p $(SDK_REF)/lib
	@rm -rf $(SDK_REF)/lib/clang $(SDK_REF)/licenses
	@cp -R $(LLVM_PKG)/lib/clang $(SDK_REF)/lib/
ifeq ($(TARGET),web)
	@cp -R $(LLVM_PKG)/licenses $(SDK_REF)/
	@set -e; for lib in libcxx libcxxabi libunwind compiler-rt; do \
	  cp $(LLVM_SOURCE)/$$lib/LICENSE.TXT $(SDK_REF)/licenses/$$lib.txt; done
	@cp linux/compiler/musl-COPYRIGHT $(SDK_REF)/licenses/musl.txt
else
	@cp -R $(GUEST_LLVM_PKG)/licenses $(SDK_REF)/
endif
	@touch $@

$(addprefix $(SDK_REF)/,$(CELL_C_OBJS)): $(SDK_REF)/$(B)/obj/cell/%.o: cell/%.c
$(addprefix $(SDK_REF)/,$(CELL_S_OBJS)): $(SDK_REF)/$(B)/obj/cell/%.o: cell/%.S
$(addprefix $(SDK_REF)/,$(CELL_LIB_OBJS)): $(SDK_REF)/$(B)/obj/cell-lib/%.o: lib/%.c
$(addprefix $(SDK_REF)/,$(CELL_C_OBJS) $(CELL_S_OBJS)): private SDK_REGS := -mgeneral-regs-only
$(SDK_REF)/$(B)/obj/cell/start.o: $(RUNTIME).h
$(SDK_REF)/$(B)/obj/cell/start.o: private SDK_REGS := -mgeneral-regs-only $(CELL_ISA_FLAG) -I$(B)
$(SDK_OBJS) $(SDK_PROGRAM_OBJS): $(LLVM_PKG)/package.ok $(SDK_REF)/clang.ok Makefile host/macos/package.mk
	@mkdir -p $(@D)
	@$(SDK_CC) $(SDK_REGS) -MMD -MP -c $(filter %.c %.S,$^) -o $@
-include $(SDK_OBJS:.o=.d) $(SDK_PROGRAM_OBJS:.o=.d)

# LLD checks the same _start address for the installed raw link and the
# reference ELF. The build independently checks its symbol table with nm.
$(SDK_REF)/cell/cell.ld: cell/cell.ld Makefile host/macos/package.mk
	@mkdir -p $(@D)
	@{ cat $<; echo 'ASSERT(DEFINED(_start) && _start == 0x$(APP_START), "wrong cell entry address")'; } > $@.tmp
	@mv $@.tmp $@

ifeq ($(TARGET),macos)
SDK_HELPER := $(SDK_REF)/garden-llvm
SDK_LINK := ld.lld -m aarch64elf --gc-sections -T $(SDK_REF)/cell/cell.ld

# The pin is also a prerequisite when switching back to a cached package.
$(SDK_HELPER): deps/llvm/package $(LLVM_PKG)/package.ok
	@mkdir -p $(@D)
	@cp $(LLVM_PKG)/bin/garden-llvm $@

$(SDK_PROGRAM_OBJS): $(SDK_REF)/%.o: _build/obj/%.c

$(SDK_PROGRAMS:%=$(SDK_REF)/%.elf): $(SDK_REF)/%.elf: $(SDK_REF)/%.o $(SDK_OBJS) $(SDK_REF)/cell/cell.ld
	@$(SDK_TOOL) $(SDK_LINK) $(SDK_OBJS) $< -o $@
	@start="$$($(SDK_TOOL) nm $@ | awk '$$3 == "_start" { print $$1 }')"; \
	  test "$$start" = "$(APP_START)" || { echo "$@: _start at 0x$$start, expected 0x$(APP_START)" >&2; exit 1; }

$(SDK_PROGRAMS:%=$(SDK_REF)/%.bin): %.bin: %.elf
	@$(SDK_TOOL) objcopy -O binary $< $@

.PHONY: release-sdk
release-sdk: $(SDK_PROGRAMS:%=$(SDK_REF)/%.bin)

.PHONY: test-compiler-parity
test-compiler-parity: build $(SDK_HELPER) $(SDK_OBJS) $(SDK_REF)/cell/cell.ld
	python3 tests/compiler-parity.py $(SDK_HELPER) $(SDK_OBJS)
endif
