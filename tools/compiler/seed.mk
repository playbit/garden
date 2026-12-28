# The compiler image for builds started on the Mac (docs/native_compiler_plan.md,
# "Boot the compiler from a clean checkout"). Every input is source or a pinned
# archive. No G application, resource catalog, build manifest or packaged image
# is among them, since this image is what builds those. native-build.py boots it.
# sdk.o leaves the target inputs that a build sends with its sources.
SEED := _build/native/seed
.PHONY: native-seed
native-seed: $(SEED)/seed.ok $(GUEST)/sdk.o

ifeq ($(TARGET),web)
# The compiler runs in the Mac's VM for both targets. Its request names the
# target, so the web build uses the same seed.
.PHONY: $(SEED)/seed.ok
$(SEED)/seed.ok:
	@$(MAKE) --no-print-directory TARGET=macos native-seed
$(SEED)/batch.bin: $(SEED)/seed.ok
	@:
else ifneq ($(MACOS),)
# The batch cell and the compiler, from the compiler's own sources alone.
SEED_LIBS := std/base58.g std/cell.g std/mailbox.g
$(SEED)/batch.c: $(APP_LANG) tools/compiler/batch.g src/prelude.g src/std.g $(SEED_LIBS:%=src/%) \
    $(shell find src/sys/compiler -name '*.g' -o -type d) tools/compiler/seed.mk Makefile
	@echo "lang batch.main"
	@rm -rf $(SEED)/src && mkdir -p $(SEED)/src/std $(SEED)/src/sys
	@ln -s $(CURDIR)/src/prelude.g $(CURDIR)/src/std.g $(CURDIR)/tools/compiler/batch.g $(SEED)/src/
	@ln -s $(SEED_LIBS:%=$(CURDIR)/src/%) $(SEED)/src/std/
	@ln -s $(CURDIR)/src/sys/compiler $(SEED)/src/sys/
	@$(APP_LANG) build $(SEED)/src batch.main > $@

$(SEED)/batch.o: $(SEED)/batch.c Makefile
	$(call compile,$(CELL_FLAGS))
-include $(SEED)/batch.d
$(SEED)/batch.elf: $(SEED)/batch.o $(APP_OBJS) cell/cell.ld
	@$(APP_LD) $(APP_OBJS) $< -o $@
$(SEED)/batch.bin: $(SEED)/batch.elf
	@$(OBJCOPY) -O binary $< $@

$(SEED)/freeze: tools/compiler/freeze.c $(filter-out lang/main.c lang/cmdgraph.c,$(LANG_SOURCES)) tools/compiler/seed.mk Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_COMMON) -fsanitize=undefined -fsanitize-trap=undefined -march=armv8.2-a+crypto $(LANG_C) -o $@

$(SEED)/image.cpio: $(B)/bedrock $(B)/cell-launcher $(B)/apps/init.bin $(SEED)/batch.bin _build/linux/gen_init_cpio tools/compiler/seed.mk
	@echo "build $@"
	@printf '%s\n' 'dir /dev 0755 0 0' 'nod /dev/console 0600 0 0 c 5 1' 'dir /proc 0755 0 0' \
	  'file /init $(B)/bedrock 0755 0 0' 'file /cell $(B)/cell-launcher 0755 0 0' \
	  'file /batch $(SEED)/batch.bin 0644 0 0' 'file /first $(B)/apps/init.bin 0644 0 0' > $(SEED)/image.list
	@_build/linux/gen_init_cpio $(SEED)/image.list > $@

# The bundle's signature covers a manifest of the packaged image. Sign a copy
# of the runner alone. Without that manifest it opens no build port.
$(SEED)/vzrun: $(GARDEN_BIN)/GardenVM host/macos/Garden.entitlements tools/compiler/seed.mk
	@echo "sign $@"
	@mkdir -p $(@D)
	@cp $< $@.tmp
	@codesign --force --sign - --entitlements host/macos/Garden.entitlements $@.tmp
	@mv $@.tmp $@

$(SEED)/seed.ok: $(SEED)/image.cpio $(SEED)/vzrun $(SEED)/freeze _build/linux/Image
	@touch $@
endif
