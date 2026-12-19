# App bodies come from the generated object. Keep the observer out of the
# ordinary link. Both test links wrap the exact same task doorbell.
$(B)/native/suite/%.control.o: $(B)/native/suite/%.control.c tests/compiler/hello.mk Makefile
	@$(APP_CC) -c $< -o $@

$(B)/native/support.o: tests/compiler/hello.c tests/compiler/hello.mk Makefile cell/cell.h cell/sys.h
	@mkdir -p $(@D)
	@$(APP_CC) -c $< -o $@

$(B)/native/observe.o: tests/compiler/observe.c tests/compiler/hello.mk Makefile cell/cell.h cell/sys.h cell/task.h
	@mkdir -p $(@D)
	@$(APP_CC) -c $< -o $@

$(B)/native/codec.o: tests/compiler/codec.c tests/compiler/hello.mk Makefile cell/cell.h cell/sys.h lib/schema.h
	@mkdir -p $(@D)
	@$(APP_CC) -c $< -o $@

$(B)/native/stack.o: tests/compiler/stack.c tests/compiler/hello.mk Makefile cell/cell.h cell/sys.h
	@mkdir -p $(@D)
	@$(APP_CC) -c $< -o $@

$(B)/native/persist.o: tests/compiler/persist.c tests/compiler/hello.mk Makefile cell/obj.h cell/cell.h cell/sys.h lib/schema.h lib/kvt.h lib/sha256.h
	@mkdir -p $(@D)
	@$(APP_CC) -c $< -o $@

$(B)/native/coro.o: tests/compiler/coro.c tests/compiler/hello.mk Makefile cell/cell.h cell/sys.h cell/kvr.h lang/co.h
	@mkdir -p $(@D)
	@$(APP_CC) -c $< -o $@

$(B)/native/context.o: tests/compiler/context.S tests/compiler/hello.mk Makefile
	@mkdir -p $(@D)
	@$(APP_CC) -c $< -o $@

$(B)/native/offer.bin: tests/compiler/offer.c $(APP_OBJS) tests/compiler/hello.mk Makefile cell/cell.h cell/sys.h
	@mkdir -p $(@D)
	@$(APP_CC) -c $< -o $(@:.bin=.o)
	@$(APP_LD) $(APP_OBJS) $(@:.bin=.o) -o $(@:.bin=.elf)
	@$(OBJCOPY) -O binary $(@:.bin=.elf) $@

# The C control already has the strong definition of cell_stack_count.
NATIVE_SUPPORT := $(if $(NATIVE_CONTROL),,$(B)/native/support.o $(B)/native/stack.o $(B)/native/codec.o $(B)/native/persist.o $(B)/native/coro.o $(B)/native/context.o)
.PHONY: native-link
native-link: $(APP_OBJS) $(NATIVE_SUPPORT) $(NATIVE_OBJ)
	@$(APP_LD) $(APP_OBJS) $(NATIVE_OBJ) $(NATIVE_SUPPORT) -Wl,-Map=$(NATIVE_OBJ:.o=.map) -o $(NATIVE_OBJ:.o=.elf)

.PHONY: native-count
native-count: $(APP_OBJS) $(NATIVE_SUPPORT) $(B)/native/observe.o $(NATIVE_OBJ)
	@$(APP_LD) $(APP_OBJS) $(NATIVE_OBJ) $(NATIVE_SUPPORT) $(B)/native/observe.o \
	  -Wl,--wrap=task_doorbell,-Map=$(COUNT_DIR)/$(COUNT_NAME).map -o $(COUNT_DIR)/$(COUNT_NAME).elf

$(B)/native/select_frame.elf: tests/compiler/select_frame.c $(APP_OBJS) $(NATIVE_SUPPORT) tests/compiler/hello.mk
	@$(APP_CC) -c $< -o $(@:.elf=.o)
	@$(APP_LD) $(APP_OBJS) $(NATIVE_SUPPORT) $(@:.elf=.o) \
	  -Wl,--wrap=cell_event_next,--wrap=cell_event_done,--wrap=cell_wait -o $@
