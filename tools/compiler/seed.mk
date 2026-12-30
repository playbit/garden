# The compiler image for builds started on the Mac (docs/native_compiler_plan.md,
# "Boot the compiler from a clean checkout"). Every input is source or pinned:
# Linux, Dawn and the earlier compiler image below. No other G program, resource
# catalog, build manifest or packaged image is among them, since this image is
# what builds those. native-build.py boots it.
# sdk.o leaves the target inputs that a build sends with its sources.
SEED := _build/native/seed
.PHONY: native-seed
native-seed: $(SEED)/seed.ok $(GUEST)/sdk.o

# The retained compiler (docs/source-build.md, "The retained seed") is such an
# image from an earlier checkout, with the Bedrock, launcher, init and runtime
# page its compiler was built for. SEED_PIN names it by its digest.
SEED_PIN := tools/compiler/package
SEED_URL := $(shell sed -n 's/^url=//p' $(SEED_PIN))
SEED_SUM := $(shell sed -n 's/^sha256=//p' $(SEED_PIN))
RETAINED := _build/deps/compiler-$(SEED_SUM).cpio

ifeq ($(TARGET),web)
# The compiler runs in the Mac's VM for both targets. Its request names the
# target, so the web build uses the same seed.
.PHONY: $(SEED)/seed.ok
$(SEED)/seed.ok:
	@$(MAKE) --no-print-directory TARGET=macos native-seed
$(SEED)/batch.bin: $(SEED)/seed.ok ;
else ifneq ($(MACOS),)
$(RETAINED):
	@python3 tools/fetch-blob.py "$(SEED_URL)" "$(SEED_SUM)" "$@" || \
	  { echo "Makefile: cannot get the compiler seed $(SEED_SUM) that $(SEED_PIN) names" >&2; exit 1; }

# The batch cell and this checkout's compiler, from the compiler's own sources
# alone, built by the retained one. batch.bin keeps its time when its bytes
# stay, so what it built stays too. The VM only has to be there.
SEED_LIBS := std/base58.g std/cell.g std/mailbox.g
.PHONY: missing-batch
$(SEED)/batch.ok: $(RETAINED) $(SEED_PIN) tools/compiler/batch.g src/prelude.g src/std.g $(SEED_LIBS:%=src/%) \
    $(shell find src/sys/compiler -name '*.g' -o -type d) $(SEED)/freeze $(GUEST)/sdk.o tools/native-build.py \
    tools/compiler/seed.mk $(if $(wildcard $(SEED)/batch.bin),,missing-batch) | $(SEED)/vzrun _build/linux/Image
	@echo "native batch.main"
	@rm -rf $(SEED)/src && mkdir -p $(SEED)/src/std $(SEED)/src/sys
	@ln -s $(CURDIR)/src/prelude.g $(CURDIR)/src/std.g $(CURDIR)/tools/compiler/batch.g $(SEED)/src/
	@ln -s $(SEED_LIBS:%=$(CURDIR)/src/%) $(SEED)/src/std/
	@ln -s $(CURDIR)/src/sys/compiler $(SEED)/src/sys/
	@echo "$(SEED_SUM)  $(RETAINED)" | shasum -a 256 -c --status || \
	  { echo "Makefile: $(RETAINED) is not the seed $(SEED_PIN) names. Delete it to fetch it again" >&2; exit 1; }
	@python3 tools/native-build.py --jobs 1 --image $(RETAINED) --tree $(SEED)/src --out $(SEED)/stage batch.main
	@cmp -s $(SEED)/stage/batch.main.bin $(SEED)/batch.bin || mv -f $(SEED)/stage/batch.main.bin $(SEED)/batch.bin
	@touch $@
$(SEED)/batch.bin: $(SEED)/batch.ok ;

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
	@_build/linux/gen_init_cpio -t 0 $(SEED)/image.list > $@

# The bundle's signature covers a manifest of the packaged image. Sign a copy
# of the runner alone. Without that manifest it boots no verified installation.
$(SEED)/vzrun: $(GARDEN_BIN)/GardenVM host/macos/Garden.entitlements tools/compiler/seed.mk
	@echo "sign $@"
	@mkdir -p $(@D)
	@cp $< $@.tmp
	@codesign --force --sign - --entitlements host/macos/Garden.entitlements $@.tmp
	@mv $@.tmp $@

$(SEED)/seed.ok: $(SEED)/image.cpio $(SEED)/vzrun $(SEED)/freeze _build/linux/Image
	@touch $@
endif
