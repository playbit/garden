# The Source cell forks this compiler on a miss. Its ordered cell objects,
# support code, bootstrap page and ISA are part of the signed binary.
GUEST := $(B)/native/guest
LINK_DIR := $(B)/native/linker
G_SUPPORT := $(addprefix $(B)/native/,support.o stack.o codec.o persist.o coro.o context.o)
G_OBJECTS := $(subst $(B)/obj/cell/start.o,$(LINK_DIR)/start.o,$(APP_OBJS))

$(filter-out $(B)/native/context.o,$(G_SUPPORT)): $(B)/native/%.o: lang/native/%.c lang/native/native.mk Makefile
	$(call compile,$(CELL_FLAGS))
$(B)/native/context.o: lang/native/context.S lang/native/native.mk Makefile
	$(call compile,$(CELL_FLAGS))
-include $(G_SUPPORT:.o=.d)

$(LINK_DIR)/start.o: cell/start.S cell/sys.h lang/native/native.mk Makefile
	@mkdir -p $(@D)
	@$(APP_CC) -mgeneral-regs-only $(CELL_ISA_FLAG) -DCELL_RUNTIME_LINK -c $< -o $@

$(B)/native/target.bin: lang/native/target.c cell/sys.h lang/native/native.mk Makefile
	@mkdir -p $(@D)
	@$(APP_CC) $(CELL_ISA_FLAG) -c $< -o $(@:.bin=.o)
	@$(OBJCOPY) -O binary --only-section=.target $(@:.bin=.o) $@

$(GUEST)/sdk.o: $(G_OBJECTS) $(G_SUPPORT) $(RUNTIME).bin $(RUNTIME).elf $(B)/native/target.bin \
    tools/native-sdk.py tools/native-stack.py tools/cell-runtime.py src/sys/compiler/program.g lang/co.h \
    lang/native/native.mk Makefile
	@mkdir -p $(@D)
	@printf '%s\n' $(G_OBJECTS) > $(LINK_DIR)/objects
	@printf '%s\n' $(G_SUPPORT) > $(LINK_DIR)/support
	@python3 tools/cell-runtime.py $(NM) $(CELL_ISA) $(RUNTIME).elf $(RUNTIME).bin $(LINK_DIR)/runtime.bin > /dev/null
	@python3 tools/native-stack.py $(OBJDUMP) $(G_OBJECTS) $(G_SUPPORT) $(RUNTIME).o > /dev/null
	@python3 tools/native-sdk.py $(GUEST)
	@$(APP_CC) -c $(GUEST)/sdk.S -o $@

# Bootstrap against just the compiler's inputs. The complete source tree
# includes sys.platform, whose generated identity depends on this binary.
$(GUEST)/driver.o: $(APP_LANG) src/prelude.g src/std.g src/std/mailbox.g src/std/base58.g \
    $(shell find src/sys/compiler -name '*.g' -o -type d) lang/native/native.mk Makefile
	@mkdir -p $(GUEST)/src/sys $(GUEST)/src/std
	@ln -sfn $(CURDIR)/src/sys/compiler $(GUEST)/src/sys/
	@ln -sfn $(CURDIR)/src/std/mailbox.g $(CURDIR)/src/std/base58.g $(GUEST)/src/std/
	@ln -sfn $(CURDIR)/src/prelude.g $(CURDIR)/src/std.g $(GUEST)/src/
	@$(APP_LANG) build $(GUEST)/src sys.compiler.guest.compile_job > $(GUEST)/driver.c
	@$(APP_CC) -Dcell_starts_itself=native_starts_itself -Dcell_main=native_main -c $(GUEST)/driver.c -o $@
	@$(OBJCOPY) --remove-section=.garden.program $@
