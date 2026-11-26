# A release build fetches the two pinned Mac executables once, like Dawn.
include deps/llvm/package.mk

LLVM_URL := $(shell sed -n 's/^url=//p' deps/llvm/package)
LLVM_SUM := $(shell sed -n 's/^sha256=//p' deps/llvm/package)
LLVM_PKG := _build/deps/llvm-$(LLVM_SUM)

$(LLVM_PKG)/package.ok:
	@test -n "$(LLVM_URL)" && test -n "$(LLVM_SUM)"
	@echo "fetch $(LLVM_URL)"
	@mkdir -p _build/deps
	@set -eu; tmp=$$(mktemp -d _build/deps/llvm-fetch.XXXXXX); trap 'rm -rf "$$tmp"' EXIT; \
	  curl -fsSL --retry 2 --connect-timeout 20 --max-time 300 -o "$$tmp/package.tar.xz" "$(LLVM_URL)"; \
	  echo "$(LLVM_SUM)  $$tmp/package.tar.xz" | shasum -a 256 -c -; \
	  dir="$$tmp/$(notdir $(LLVM_PKG))"; mkdir "$$dir"; tar -xJf "$$tmp/package.tar.xz" -C "$$dir"; \
	  touch "$$dir/package.ok"; mv -n "$$dir" _build/deps/; test -f "$@"

# Compile the release SDK's runtime and the G cells on the starter disk
# independently of the development compiler. Keep the ELF as the reference
# for objcopy and for the same _start check as a development build.
SDK_REF := _build/release-sdk
SDK_HELPER := $(SDK_REF)/garden-llvm
SDK_RES := lib/clang/$(firstword $(subst ., ,$(LLVM_RELEASE)))
# clang reads CPATH and C_INCLUDE_PATH even for freestanding targets. Keep
# host shell settings out of both builds, including driver configuration.
SDK_ENV := /usr/bin/env -i PATH=/usr/bin:/bin
SDK_CLANG := clang --no-default-config -resource-dir
SDK_TOOL := $(SDK_ENV) $(LLVM_PKG)/bin/llvm
SDK_CC := $(SDK_TOOL) $(SDK_CLANG) $(SDK_REF)/$(SDK_RES) $(CELL_FLAGS)
SDK_LINK := ld.lld -m aarch64elf --gc-sections -T $(SDK_REF)/cell/cell.ld
SDK_OBJS := $(addprefix $(SDK_REF)/,$(CELL_OBJS))
SDK_PROGRAMS := apps/home.g apps/compositor.g apps/clipboard.g apps/quicprovider.g apps/gardenap.g tests/counter.g
SDK_PROGRAM_OBJS := $(SDK_PROGRAMS:%=$(SDK_REF)/%.o)

# The pin is also a prerequisite when switching back to a cached package.
$(SDK_HELPER): deps/llvm/package $(LLVM_PKG)/package.ok
	@mkdir -p $(@D)
	@cp $(LLVM_PKG)/bin/garden-llvm $@

# Command-line flag overrides must also agree with the flags baked into cc1.
.PHONY: check-release-compiler
check-release-compiler: $(LLVM_PKG)/package.ok
	@printf '%s\n' '$(CELL_FLAGS)' | cmp -s - $(LLVM_PKG)/cell.flags || { \
	  echo "CELL_FLAGS changed: rebuild and pin the LLVM package (docs/running.md)" >&2; exit 1; }

$(SDK_REF)/clang.ok: deps/llvm/package $(LLVM_PKG)/package.ok | check-release-compiler
	@mkdir -p $(SDK_REF)/lib
	@rm -rf $(SDK_REF)/lib/clang $(SDK_REF)/licenses
	@cp -R $(LLVM_PKG)/lib/clang $(SDK_REF)/lib/
	@cp -R $(LLVM_PKG)/licenses $(SDK_REF)/
	@touch $@

$(addprefix $(SDK_REF)/,$(CELL_C_OBJS)): $(SDK_REF)/_build/obj/cell/%.o: cell/%.c
$(addprefix $(SDK_REF)/,$(CELL_S_OBJS)): $(SDK_REF)/_build/obj/cell/%.o: cell/%.S
$(addprefix $(SDK_REF)/,$(CELL_LIB_OBJS)): $(SDK_REF)/_build/obj/cell-lib/%.o: lib/%.c
$(addprefix $(SDK_REF)/,$(CELL_C_OBJS) $(CELL_S_OBJS)): private SDK_REGS := -mgeneral-regs-only
$(SDK_PROGRAM_OBJS): $(SDK_REF)/%.o: _build/obj/%.c
$(SDK_OBJS) $(SDK_PROGRAM_OBJS): $(SDK_HELPER) $(SDK_REF)/clang.ok Makefile deps/llvm/build.mk
	@mkdir -p $(@D)
	@$(SDK_CC) $(SDK_REGS) -MMD -MP -c $(filter %.c %.S,$^) -o $@
-include $(SDK_OBJS:.o=.d) $(SDK_PROGRAM_OBJS:.o=.d)

# LLD checks the same _start address for the installed raw link and the
# reference ELF. The build independently checks its symbol table with nm.
$(SDK_REF)/cell/cell.ld: cell/cell.ld Makefile deps/llvm/build.mk
	@mkdir -p $(@D)
	@{ cat $<; echo 'ASSERT(DEFINED(_start) && _start == 0x$(APP_START), "wrong cell entry address")'; } > $@.tmp
	@mv $@.tmp $@

$(SDK_PROGRAMS:%=$(SDK_REF)/%.elf): $(SDK_REF)/%.elf: $(SDK_REF)/%.o $(SDK_OBJS) $(SDK_REF)/cell/cell.ld
	@$(SDK_TOOL) $(SDK_LINK) $(SDK_OBJS) $< -o $@
	@start="$$($(SDK_TOOL) nm $@ | awk '$$3 == "_start" { print $$1 }')"; \
	  test "$$start" = "$(APP_START)" || { echo "$@: _start at 0x$$start, expected 0x$(APP_START)" >&2; exit 1; }

$(SDK_PROGRAMS:%=$(SDK_REF)/%.bin): %.bin: %.elf
	@$(SDK_TOOL) objcopy -O binary $< $@.elf-flat
	@cd $(SDK_REF) && ./garden-llvm link $(CELL_OBJS) $(patsubst $(SDK_REF)/%.elf,%.o,$<) -o $(patsubst $(SDK_REF)/%,%,$@).raw
	@cmp $@.elf-flat $@.raw
	@mv $@.elf-flat $@
	@rm $@.raw

# build-app.sh changes directory to the installed SDK before reading this.
SDK_INSTALLED := $(SDK_ENV) ../../MacOS/garden-llvm
SDK_APP_LANG := ../../MacOS/lang
SDK_APP_CC := $(SDK_INSTALLED) cc
SDK_APP_FLAT_LD := $(SDK_INSTALLED) link
SDK_APP_OBJS := $(CELL_OBJS)
SDK_RECORD := APP_LANG APP_CC APP_FLAT_LD APP_OBJS

.PHONY: release-sdk
release-sdk: $(SDK_PROGRAMS:%=$(SDK_REF)/%.bin)
	@set -eu; tmp=$$(mktemp -d $(SDK_REF)/record.XXXXXX); trap 'rm -rf "$$tmp"' EXIT; \
	  $(SDK_CC) -M $$(find _build/obj -name '*.g.c') _build/lang-test/*.c > "$$tmp/deps"; \
	  tr ' \\' '\n\n' < "$$tmp/deps" | grep '\.h$$' | sort -u > "$$tmp/headers"; \
	  mv "$$tmp/headers" $(SDK_REF)/headers; \
	  { $(foreach v,$(SDK_RECORD),echo "$(v)='$(SDK_$(v))'";) } > "$$tmp/app.env"; \
	  mv "$$tmp/app.env" $(SDK_REF)/app.env
