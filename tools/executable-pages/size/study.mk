# Private build of the test cell from a copied tree. Use the same SDK
# and flags as the ordinary compiler cell.
APP_LD += -Wl,-Map=_build/size/control.map
_build/size/compiler.bin: _build/size/src/sys/compiler/arm64.g $(APP_OBJS)
	_build/lang build _build/size/src tests.compiler.main > $@.c
	$(APP_CC) -c $@.c -o $@.o
	$(APP_LD) $(APP_OBJS) $@.o -o $@.elf
	$(OBJCOPY) -O binary $@.elf $@

_build/size/n7-coro.o: _build/size/n7-coro.c
	$(APP_CC) -c $< -o $@
