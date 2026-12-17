GUEST := $(B)/native/guest
.PHONY: guest-input guest-compiler
guest-input: linker-input $(B)/native/target.bin
	@mkdir -p $(GUEST)
	@python3 tests/compiler/source.py sdk $(GUEST)
	@$(APP_CC) -c $(GUEST)/sdk.S -o $(GUEST)/sdk.o

# The compiler itself runs on the Mac profile. Cross-link the web profile
# with the second SDK. A different compiler build checks T invalidation.
guest-compiler: $(APP_OBJS) $(SOURCE_OBJS) $(APP_LANG)
	@mkdir -p $(GUEST)
	@$(APP_LANG) build $(APP_SRC) tests.compiler.guest.main > $(GUEST)/guest.c
	@$(APP_CC) $(SOURCE_INCLUDE) -DNATIVE_GUEST -c apps/source.c -o $(GUEST)/source.o
	@$(APP_CC) $(SOURCE_INCLUDE) -DNATIVE_GUEST -c tests/compiler/export.c -o $(GUEST)/export.o
	@$(APP_CC) $(SOURCE_INCLUDE) -c tests/compiler/late.c -o $(GUEST)/late.o
	@set -eu; d=$(GUEST); \
	for version in normal small; do \
	  flag=; if test "$$version" = small; then flag=-Os; fi; \
	  $(APP_CC) $$flag -Dcell_starts_itself=native_starts_itself -Dcell_main=native_main -c $$d/guest.c -o $$d/guest.o; \
	  $(OBJCOPY) --remove-section=.garden.program $$d/guest.o; \
	  for sdk in $(GUEST) _build/web/native/guest; do \
	    if test "$$sdk" != $(GUEST) && test "$$version" = small; then continue; fi; \
	    $(APP_LD) -Wl,--wrap=cell_main $(APP_OBJS) $(SOURCE_OBJS) $$d/guest.o $$d/export.o $$d/late.o $$d/source.o $$sdk/sdk.o -o $$sdk/$$version.elf; \
	    $(OBJCOPY) -O binary $$sdk/$$version.elf $$sdk/$$version.bin; \
	  done; \
	done
