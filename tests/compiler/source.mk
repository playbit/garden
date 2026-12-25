GUEST := $(B)/native/guest
.PHONY: guest-input guest-compiler
guest-input: linker-input $(B)/native/target.bin
	@mkdir -p $(GUEST)
	@python3 tests/compiler/source.py sdk $(GUEST)
	@$(APP_CC) -c $(GUEST)/sdk.S -o $(GUEST)/sdk.o

.PHONY: guest-support
guest-support: $(APP_OBJS) $(SOURCE_OBJS) $(APP_LANG)
	@mkdir -p $(GUEST)
	@$(APP_CC) $(SOURCE_INCLUDE) -DNATIVE_GUEST -c tests/compiler/export.c -o $(GUEST)/export.o
	@$(APP_CC) $(SOURCE_INCLUDE) -c tests/compiler/late.c -o $(GUEST)/late.o

# The Mac runner also cross-links the web profile. A second build of
# the compiler checks T invalidation. Chromium uses only the web ISA.
ifneq ($(TARGET),web)
guest-frozen: guest-compiler
guest-compiler: guest-support
	@$(APP_LANG) build $(APP_SRC) tests.compiler.guest.main > $(GUEST)/guest.c
	@$(APP_CC) $(SOURCE_INCLUDE) -DNATIVE_GUEST -c apps/source.c -o $(GUEST)/source.o
	@set -eu; d=$(GUEST); \
	for version in normal small; do \
	  flag=; if test "$$version" = small; then flag=-Os; fi; \
	  $(APP_CC) $$flag -Dcell_starts_itself=native_starts_itself -Dcell_main=native_main -c $$d/guest.c -o $$d/guest.o; \
	  $(OBJCOPY) --remove-section=.garden.program $$d/guest.o; \
	  for sdk in $(GUEST) _build/web/native/guest; do \
	    if test "$$sdk" != $(GUEST) && test "$$version" = small; then continue; fi; \
	    $(APP_LD) -Wl,--wrap=cell_main $(APP_OBJS) $(SOURCE_OBJS) $$d/guest.o $$d/export.o $$d/late.o $$d/source.o $$sdk/sdk.o -o $$sdk/$$version.elf; \
	    $(OBJCOPY) -O binary $$sdk/$$version.elf $$sdk/$$version.bin; \
	  done; \
	done
endif

# Compare an application compiled from the stored closure with the
# checked-stream build, using the same service, support objects and store.
.PHONY: guest-frozen guest-reader-code
guest-reader-code: guest-support
	@$(APP_LANG) build $(APP_SRC) tests.compiler.guest.frozen > $(GUEST)/frozen.c
	@$(APP_CC) -Dcell_starts_itself=native_starts_itself -Dcell_main=native_main -c $(GUEST)/frozen.c -o $(GUEST)/frozen.o
	@$(OBJCOPY) --remove-section=.garden.program $(GUEST)/frozen.o

guest-frozen: guest-reader-code
	@$(APP_CC) $(SOURCE_INCLUDE) -DNATIVE_GUEST -DNATIVE_FROZEN -c apps/source.c -o $(GUEST)/reader.o
	@$(APP_LD) -Wl,--wrap=cell_main $(APP_OBJS) $(SOURCE_OBJS) $(addprefix $(GUEST)/,frozen.o export.o late.o reader.o sdk.o) -o $(GUEST)/frozen.elf
	@$(OBJCOPY) -O binary $(GUEST)/frozen.elf $(GUEST)/frozen.bin

ifneq ($(TARGET),web)
# Simulate a broken upgrade. The old compiler expects a checked
# stream where the new reader supplies a frozen source closure.
	@$(APP_LD) -Wl,--wrap=cell_main $(APP_OBJS) $(SOURCE_OBJS) $(addprefix $(GUEST)/,guest.o export.o late.o reader.o sdk.o) -o $(GUEST)/incompatible.elf
	@$(OBJCOPY) -O binary $(GUEST)/incompatible.elf $(GUEST)/incompatible.bin

# Keep the compiler and reader objects fixed. Vary only the link order
# of the support objects handed to the compiler.
REORDERED := $(B)/native/reordered
.PHONY: guest-reordered
guest-reordered: guest-frozen
	@mkdir -p $(REORDERED)
	@python3 tests/compiler/source.py reorder $(REORDERED)
	@$(APP_CC) -c $(REORDERED)/sdk.S -o $(REORDERED)/sdk.o
	@$(APP_LD) -Wl,--wrap=cell_main $(APP_OBJS) $(SOURCE_OBJS) $(addprefix $(GUEST)/,frozen.o export.o late.o reader.o) $(REORDERED)/sdk.o -o $(REORDERED)/frozen.elf
	@$(OBJCOPY) -O binary $(REORDERED)/frozen.elf $(REORDERED)/frozen.bin
endif

# Build the same grant service as the web image with its existing musl
# sysroot. No compiler or linker from Linux is needed for this test.
ifeq ($(TARGET),web)
.PHONY: guest-browser
guest-browser: guest-frozen $(B)/bedrock $(B)/cell-launcher $(B)/obj/apps/init.o
	@$(APP_LANG) build $(APP_SRC) sys.gateway.main > $(GUEST)/gateway.c
	@$(APP_CC) -c $(GUEST)/gateway.c -o $(GUEST)/gateway.o
	@$(APP_LD) $(APP_OBJS) $(GUEST)/gateway.o -o $(GUEST)/gateway.elf
	@$(OBJCOPY) -O binary $(GUEST)/gateway.elf $(GUEST)/gateway.bin
	@$(APP_LD) $(APP_OBJS) $(B)/obj/apps/init.o -o $(GUEST)/init.elf
	@$(OBJCOPY) -O binary $(GUEST)/init.elf $(GUEST)/init.bin
	@$(CC) --target=aarch64-linux-musl --sysroot=$(MUSL_CROSS_ROOT)/sysroot -march=$(CELL_MARCH) \
	  -static -Os -I. -isystem $(shell $(CC) -print-resource-dir)/include -Wall -Wextra -Werror -DGARDEN_EPHEMERAL_CC -ffunction-sections -fdata-sections \
	  -B$(MUSL_CROSS_ROOT)/../phony $(CELL_LINKER) --rtlib=compiler-rt -resource-dir=$(MUSL_CROSS_ROOT)/builtins-for-s1-cc \
	  -Wl,--gc-sections linux/compiler/service.c linux/compiler/confine.c lib/sha256.c -o $(GUEST)/cc-service
endif

# Record the high water mark of each compiler child in the private image.
_build/native/measure-bedrock: tests/compiler/rss.c tests/compiler/source.mk $(BEDROCK_OBJS)
	@$(CC) $(BEDROCK_FLAGS) -I$(B) -nostdlib -static -fuse-ld=lld -Wl,--no-pie $< $(filter-out $(B)/obj/bedrock/task.o,$(BEDROCK_OBJS)) -o $@
