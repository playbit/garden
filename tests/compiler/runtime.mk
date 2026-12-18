# Like runtime-app, with the selected page already compiled by G. In a
# private build directory bind its three addresses and digest into start.o.
.PHONY: native-callers
native-callers: $(filter-out $(B)/obj/cell/start.o,$(APP_OBJS))
	@set -eu; d="$(NATIVE_DIR)"; test -f "$$d/cell-runtime.h"; \
	$(CC) $(CELL_FLAGS) -mgeneral-regs-only $(CELL_ISA_FLAG) -I"$$d" -c cell/start.S -o $$d/start.o; \
	$(APP_CC) -c tests/compiler/abi.S -o $$d/abi.o; \
	for src in tests/compiler/corpus.c tests/compiler/watch.c tests/runtime.c; do \
	  p=$$d/$${src##*/}; p=$${p%.c}; \
	  $(APP_CC) -c "$$src" -o "$$p.o"; \
	  $(APP_LD) $(subst $(B)/obj/cell/start.o,$$d/start.o,$(APP_OBJS)) "$$p.o" $$d/abi.o -o "$$p.elf"; \
	  $(OBJCOPY) -O binary "$$p.elf" "$$p.bin"; \
	done
