# gmake -f Makefile -f tools/channel-study/study.mk study
D := _build/investigation
study: $(D)/study.cpio
$(D)/study.cpio: tools/channel-study/probe.h tools/channel-study/build.py $(B)/initramfs.cpio
	python3 tools/channel-study/build.py probe
	$(CC) $(BEDROCK_FLAGS) -nostdlib -static -fuse-ld=lld -Wl,--no-pie $(D)/cell.c $(filter-out $(B)/obj/bedrock/cell.o,$(BEDROCK_OBJS)) -o $(D)/bedrock
	sed 's|^file /init $(B)/bedrock |file /init $(D)/bedrock |' $(B)/initramfs.list > $(D)/study.list
	$(B)/linux/gen_init_cpio $(D)/study.list > $@
