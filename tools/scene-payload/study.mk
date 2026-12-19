# gmake -f Makefile -f tools/scene-payload/study.mk study V=base -j6
D := _build/study/$(V)
PROGRAMS := tests.scene_capacity tests.latin_field sys.home sys.compositor tests.scene_ink tests.scene_payload tests.scene_states tests.ui_selection tests.scene_pick tests.scene_pixels tests.scene_list tests.scene_motion tests.scene_bars tests.ui_library
.PHONY: study
study: $(PROGRAMS:%=$(D)/%.bin)
$(D)/tests.scene_capacity.bin: $(D)/tests/scene_capacity.g
$(D)/tests.scene_dense.bin: $(D)/tests/scene_dense.g
$(D)/tests.scene_sweep.bin: $(D)/tests/scene_sweep.g $(D)/tests/scene_dense.g
$(D)/%.bin: $(D)/std/scene/store.g $(D)/std/scene/selection.g $(D)/sys/desktop.g $(D)/tests/scene_payload.g $(D)/tests/scene_list.g
	$(APP_LANG) build $(D) $*.main > $(D)/$*.c
	@$(APP_CC) -c $(D)/$*.c -o $(D)/$*.o
	@$(APP_LD) $(APP_OBJS) $(D)/$*.o -o $(D)/$*.elf
	@$(APP_OBJCOPY) -O binary $(D)/$*.elf $@

# A separate image for residency only. Leave the checkout's kernel and
# ordinary boot path alone. Build the normal image first.
_build/study/pages.cpio: tools/scene-payload/pages.patch _build/initramfs.cpio
	patch -o _build/study/cell.c bedrock/cell.c < $<
	$(CC) $(BEDROCK_FLAGS) -c _build/study/cell.c -o _build/study/cell.o
	$(CC) $(BEDROCK_TARGET) -nostdlib -static -fuse-ld=lld -Wl,--no-pie $(subst _build/obj/bedrock/cell.o,_build/study/cell.o,$(BEDROCK_OBJS)) -o _build/study/bedrock
	sed 's|file /init _build/bedrock |file /init _build/study/bedrock |' _build/initramfs.list > _build/study/pages.list
	_build/linux/gen_init_cpio _build/study/pages.list > $@

.PHONY: layout
layout: $(D)/tests.scene_ink.bin
	@$(APP_CC) -Xclang -fdump-record-layouts-complete -fsyntax-only $(D)/tests.scene_ink.c > $(D)/layout
	@for p in $(D)/*.elf; do \
	  $(LLVM_BIN)/llvm-size -A $$p | grep -E 'elf|^\.(text|bss) '; \
	  echo "2 MiB blocks $$(od -An -tu8 -j8 -N8 $${p%.elf}.bin)"; \
	  $(APP_NM) -S -t d $$p | grep -E 'gv_(nodes|styles|inks|crops|counts|payloads|lists|packing|snapshots|frames)$$'; \
	done
