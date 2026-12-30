# What a program is linked with: the ordered cell objects, support code,
# bootstrap page and ISA. They are part of the signed Source binary.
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

# The compiler that installed Garden builds with, an ordinary G program. The
# minimal VM builds it from the compiler's own sources, which cannot reach
# sys.platform or an application. Its bytes depend on those, the compiler in the
# VM and the target's inputs. The rest of the VM only has to be there.
$(GUEST)/compiler.bin: src/prelude.g src/std.g src/std/base58.g src/std/cell.g src/std/mailbox.g \
    $(shell find src/sys/compiler -name '*.g' -o -type d) tools/native-build.py $(GUEST)/sdk.o \
    _build/native/seed/batch.bin lang/native/native.mk | _build/native/seed/seed.ok
	@echo "build $@"
	@python3 -B tools/native-build.py --jobs 1 --tree _build/native/seed/src --inputs $(B)/native \
	  --out $(GUEST) sys.compiler.guest.compile_job
	@mv $(GUEST)/sys.compiler.guest.compile_job.bin $@
