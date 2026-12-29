.PHONY: guest-input guest-compiler guest-frozen
guest-input: linker-input

.PHONY: guest-support
guest-support: $(APP_OBJS) $(SOURCE_OBJS) $(APP_LANG)
	@mkdir -p $(GUEST)
	@$(APP_CC) $(SOURCE_INCLUDE) -DNATIVE_GUEST -c tests/compiler/export.c -o $(GUEST)/export.o

# The Mac runner also cross-links the web profile. A second build of
# the compiler checks T invalidation. Chromium uses only the web ISA.
ifneq ($(TARGET),web)
guest-frozen: guest-compiler
guest-compiler: guest-support $(addprefix $(B)/tests/compiler/,guest.g.bin stuck.g.bin late_fault.g.bin)
	@$(APP_CC) $(SOURCE_INCLUDE) -DNATIVE_CHECKED -c apps/source.c -o $(GUEST)/source.o
	@set -eu; d=$(GUEST); for sdk in $$d _build/web/native/guest; do \
	  $(APP_LD) $(APP_OBJS) $(SOURCE_OBJS) $$d/export.o $$d/source.o $$sdk/sdk.o -o $$sdk/checked.elf; \
	  $(OBJCOPY) -O binary $$sdk/checked.elf $$sdk/checked.bin; \
	done
	@$(APP_CC) -Os -c $(B)/obj/tests/compiler/guest.g.c -o $(GUEST)/small.o
	@$(APP_LD) $(APP_OBJS) $(GUEST)/small.o -o $(GUEST)/small.elf
	@$(OBJCOPY) -O binary $(GUEST)/small.elf $(GUEST)/small.bin
endif

# Test the installed Source itself and vary only the component under test.
guest-frozen: $(B)/apps/source.bin $(GUEST)/compiler.bin
	@cp $< $(GUEST)/frozen.bin

ifneq ($(TARGET),web)
# Keep the compiler and reader objects fixed. Vary only the link order
# of the support objects handed to the compiler.
REORDERED := $(B)/native/reordered
.PHONY: guest-reordered
guest-reordered: guest-frozen
	@mkdir -p $(REORDERED)
	@python3 tools/native-sdk.py $(REORDERED) reorder
	@$(APP_CC) -c $(REORDERED)/sdk.S -o $(REORDERED)/sdk.o
	@$(APP_LD) $(APP_OBJS) $(B)/obj/apps/source.o $(SOURCE_OBJS) $(REORDERED)/sdk.o -o $(REORDERED)/frozen.elf
	@$(OBJCOPY) -O binary $(REORDERED)/frozen.elf $(REORDERED)/frozen.bin
endif

# The probe of replacement.py from the host's Clang.
.PHONY: guest-control
guest-control: $(APP_OBJS) $(APP_LANG)
	@$(APP_LANG) build $(CONTROL)/src probe.main > $(CONTROL)/probe.c
	@$(APP_CC) -c $(CONTROL)/probe.c -o $(CONTROL)/probe.o
	@$(APP_LD) $(APP_OBJS) $(CONTROL)/probe.o -o $(CONTROL)/probe.elf
	@$(OBJCOPY) -O binary $(CONTROL)/probe.elf $(CONTROL)/probe.bin

ifeq ($(TARGET),web)
.PHONY: guest-browser
guest-browser: guest-frozen $(B)/bedrock $(B)/cell-launcher $(B)/apps/init.bin $(B)/apps/gateway.g.bin $(GUEST)/cc-service
	@cp $(B)/apps/init.bin $(GUEST)/init.bin
	@cp $(B)/apps/gateway.g.bin $(GUEST)/gateway.bin
endif

# Record the high water mark of each compiler child in the private image.
_build/native/measure-bedrock: tests/compiler/rss.c tests/compiler/source.mk $(BEDROCK_OBJS)
	@$(CC) $(BEDROCK_FLAGS) -I$(B) -nostdlib -static -fuse-ld=lld -Wl,--no-pie $< $(filter-out $(B)/obj/bedrock/task.o,$(BEDROCK_OBJS)) -o $@
