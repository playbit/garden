.PHONY: guest-input guest-compiler guest-frozen
guest-input: linker-input

.PHONY: guest-support
guest-support: $(APP_OBJS) $(SOURCE_OBJS) $(APP_LANG)
	@mkdir -p $(GUEST)
	@$(APP_CC) $(SOURCE_INCLUDE) -DNATIVE_GUEST -c tests/compiler/export.c -o $(GUEST)/export.o
	@$(APP_CC) $(SOURCE_INCLUDE) -c tests/compiler/late.c -o $(GUEST)/late.o

# The Mac runner also cross-links the web profile. A second build of
# the compiler checks T invalidation. Chromium uses only the web ISA.
ifneq ($(TARGET),web)
guest-frozen: guest-compiler
# Only this signed test control compiles emitted C in the guest.
.PHONY: guest-llvm
guest-llvm: $(B)/llvm-files $(SOURCE_OBJS) $(APP_OBJS)
	@mkdir -p $(GUEST)
	@$(APP_CC) $(SOURCE_INCLUDE) -DLLVM_CONTROL -c apps/source.c -o $(GUEST)/llvm.o
	@$(APP_LD) $(APP_OBJS) $(GUEST)/llvm.o $(SOURCE_OBJS) -o $(GUEST)/llvm.elf
	@$(OBJCOPY) -O binary $(GUEST)/llvm.elf $(GUEST)/llvm.bin

guest-compiler: guest-support guest-llvm
	@$(APP_LANG) build $(APP_SRC) tests.compiler.guest.main > $(GUEST)/guest.c
	@$(APP_CC) $(SOURCE_INCLUDE) -DNATIVE_CHECKED -c apps/source.c -o $(GUEST)/source.o
	@set -eu; d=$(GUEST); \
	for version in normal small; do \
	  flag=; if test "$$version" = small; then flag=-Os; fi; \
	  $(APP_CC) $$flag -Dcell_starts_itself=native_starts_itself -Dcell_main=native_main -c $$d/guest.c -o $$d/guest.o; \
	  $(OBJCOPY) --remove-section=.garden.program $$d/guest.o; \
	  for sdk in $(GUEST) _build/web/native/guest; do \
	    if test "$$sdk" != $(GUEST) && test "$$version" = small; then continue; fi; \
	    $(APP_LD) $(APP_OBJS) $(SOURCE_OBJS) $$d/guest.o $$d/export.o $$d/late.o $$d/source.o $$sdk/sdk.o -o $$sdk/$$version.elf; \
	    $(OBJCOPY) -O binary $$sdk/$$version.elf $$sdk/$$version.bin; \
	  done; \
	done
endif

# Test the installed Source itself and vary only the component under test.
guest-frozen: $(B)/apps/source.bin
	@cp $< $(GUEST)/frozen.bin

ifneq ($(TARGET),web)
# Simulate a broken upgrade. The old compiler expects a checked
# stream where the new reader supplies a frozen source closure.
	@$(APP_LD) $(APP_OBJS) $(B)/obj/apps/source.o $(SOURCE_OBJS) $(GUEST)/guest.o $(GUEST)/sdk.o -o $(GUEST)/incompatible.elf
	@$(OBJCOPY) -O binary $(GUEST)/incompatible.elf $(GUEST)/incompatible.bin

# Keep the compiler and reader objects fixed. Vary only the link order
# of the support objects handed to the compiler.
REORDERED := $(B)/native/reordered
.PHONY: guest-reordered
guest-reordered: guest-frozen
	@mkdir -p $(REORDERED)
	@python3 tools/native-sdk.py $(REORDERED) reorder
	@$(APP_CC) -c $(REORDERED)/sdk.S -o $(REORDERED)/sdk.o
	@$(APP_LD) $(APP_OBJS) $(B)/obj/apps/source.o $(SOURCE_OBJS) $(GUEST)/driver.o $(REORDERED)/sdk.o -o $(REORDERED)/frozen.elf
	@$(OBJCOPY) -O binary $(REORDERED)/frozen.elf $(REORDERED)/frozen.bin
endif

ifeq ($(TARGET),web)
.PHONY: guest-browser
guest-browser: guest-frozen $(B)/bedrock $(B)/cell-launcher $(B)/apps/init.bin $(B)/apps/gateway.g.bin $(GUEST)/cc-service
	@cp $(B)/apps/init.bin $(GUEST)/init.bin
	@cp $(B)/apps/gateway.g.bin $(GUEST)/gateway.bin
endif

# Record the high water mark of each compiler child in the private image.
_build/native/measure-bedrock: tests/compiler/rss.c tests/compiler/source.mk $(BEDROCK_OBJS)
	@$(CC) $(BEDROCK_FLAGS) -I$(B) -nostdlib -static -fuse-ld=lld -Wl,--no-pie $< $(filter-out $(B)/obj/bedrock/task.o,$(BEDROCK_OBJS)) -o $@
