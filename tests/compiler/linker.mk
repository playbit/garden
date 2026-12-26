# Only the ABI fixture wraps the entry point.
.PHONY: linker-input linker-control
linker-input: $(GUEST)/sdk.o
	@$(APP_CC) -mgeneral-regs-only $(CELL_ISA_FLAG) -DCELL_RUNTIME_LINK -Dcell_main=__wrap_cell_main -c cell/start.S -o $(LINK_DIR)/checked.o

# For comparison only. The host control disables optional relaxation
# and uses the same unmerged constants as the G linker.
linker-control:
	@$(APP_LD) -Wl,--no-relax,@$(LINK_DIR)/control.args -o $(LINK_DIR)/control.elf
	@$(OBJCOPY) -O binary $(LINK_DIR)/control.elf $(LINK_DIR)/control.bin
	@$(NM) -S --defined-only $(LINK_DIR)/control.elf > $(LINK_DIR)/control.nm
