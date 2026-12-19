# Include after the project Makefile. Only build programs from the private trees.
_build/compat/%/sketch.named.bin: entry=sketch.named
_build/compat/%/fingerprint.bin: entry=sys.home.drawings.audit
_build/compat/%.bin:
	$(APP_LANG) build $(@D)/src $(or $(entry),$(@F:.bin=.main)) $(@:.bin=.deps) >$(@:.bin=.c)
	$(APP_CC) -c $(@:.bin=.c) -o $(@:.bin=.o)
	$(APP_LD) $(APP_OBJS) $(@:.bin=.o) -o $(@:.bin=.elf)
	$(APP_OBJCOPY) -O binary $(@:.bin=.elf) $@
