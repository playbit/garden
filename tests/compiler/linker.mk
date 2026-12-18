# Compile the selectable entry and name the exact objects the linker
# will see. The second entry calls the N5 ABI harness instead of G main.
LINK_DIR := $(B)/native/linker
.PHONY: linker-input linker-control
linker-input: $(filter-out $(B)/obj/cell/start.o,$(APP_OBJS)) $(NATIVE_SUPPORT) $(RUNTIME).bin
	@set -eu; d=$(LINK_DIR); mkdir -p $$d; \
	for mode in start checked; do \
	  flag=; if test "$$mode" = checked; then flag=-Dcell_main=__wrap_cell_main; fi; \
	  $(APP_CC) -mgeneral-regs-only $(CELL_ISA_FLAG) -DCELL_RUNTIME_LINK $$flag -c cell/start.S -o $$d/$$mode.o; \
	done; \
	printf '%s\n' $(subst $(B)/obj/cell/start.o,$(LINK_DIR)/start.o,$(APP_OBJS)) > $$d/objects; \
	printf '%s\n' $(NATIVE_SUPPORT) > $$d/support; \
	python3 tools/cell-runtime.py $(NM) $(CELL_ISA) $(RUNTIME).elf $(RUNTIME).bin $$d/runtime.bin > /dev/null

# For comparison only. The host control disables optional relaxation
# and uses the same unmerged constants as the G linker.
linker-control:
	@$(APP_LD) -Wl,--no-relax,@$(LINK_DIR)/control.args -o $(LINK_DIR)/control.elf
	@$(OBJCOPY) -O binary $(LINK_DIR)/control.elf $(LINK_DIR)/control.bin
	@$(NM) -S --defined-only $(LINK_DIR)/control.elf > $(LINK_DIR)/control.nm
