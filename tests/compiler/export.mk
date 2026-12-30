# Only the host test driver exports checked input to the experimental G cell.
_build/native/export: tests/compiler/export.c $(filter-out lang/main.c,$(LANG_SOURCES)) tests/compiler/export.mk Makefile
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_COMMON) -fsanitize=undefined -fsanitize-trap=undefined -march=armv8.2-a+crypto $(LANG_C) -o $@

# Link the C control with the same standalone runtime assertions as the guest.
$(B)/control.ld: tests/compiler/control.ld.S cell/cell.ld cell/sys.h tests/compiler/export.mk Makefile tools/cell-runtime.py $(RUNTIME).bin $(RUNTIME).elf
	@$(CC) $(CELL_TARGET) -I. -E -P $< -o $@.tmp
	@python3 tools/cell-runtime.py $(NM) $(CELL_ISA) $(RUNTIME).elf $(RUNTIME).bin --link >> $@.tmp
	@mv $@.tmp $@
_build/native/%/control.bin: _build/native/%/control.c $(B)/control.ld
	@$(APP_CC) $(CELL_ISA_FLAG) -c $< -o $(@D)/control.o
	@$(CC) $(CELL_TARGET) -nostdlib $(CELL_LINKER) -Wl,--gc-sections -T $(B)/control.ld $(@D)/control.o -o $(@D)/control.elf
	@$(OBJCOPY) -O binary $(@D)/control.elf $@

_build/native/lex: tests/compiler/lex.c lang/lex.c lang/lex.h lang/ast.h tests/compiler/export.mk Makefile
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) tests/compiler/lex.c lang/lex.c -o $@

_build/native/snapshot: tests/compiler/snapshot.c $(filter-out lang/main.c,$(LANG_SOURCES)) tests/compiler/export.mk Makefile
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_COMMON) -fsanitize=undefined -fsanitize-trap=undefined -march=armv8.2-a+crypto $(LANG_C) -o $@

_build/native/syntax: tests/compiler/syntax.c $(filter-out lang/main.c,$(LANG_SOURCES)) tests/compiler/export.mk Makefile
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_COMMON) -fsanitize=undefined -fsanitize-trap=undefined -march=armv8.2-a+crypto $(LANG_C) -o $@
