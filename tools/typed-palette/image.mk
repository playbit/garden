# gmake -f Makefile -f tools/typed-palette/image.mk palette-image
D := $(B)/palette
.PHONY: palette-image
palette-image:
	sed '/^        vm_terminate(vm);$$/i\
#include "tools/typed-palette/rss.inc"' bedrock/task.c > $(D)/task.c
	$(CC) $(BEDROCK_FLAGS) -I$(B) -c $(D)/task.c -o $(D)/task.o
	$(CC) $(BEDROCK_TARGET) -nostdlib -static -fuse-ld=lld -Wl,--no-pie \
	    $(filter-out $(B)/obj/bedrock/task.o,$(BEDROCK_OBJS)) $(D)/task.o -o $(D)/bedrock
	printf 'GRDNSV01\007\000\000\000\007\000\000\000' >> $(D)/bedrock
	$(B)/linux/gen_init_cpio tools/typed-palette/image.list > $(D)/image.cpio
