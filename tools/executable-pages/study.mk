# After gmake, invoke with gmake -f Makefile -f tools/executable-pages/study.mk pages
P := $(B)/pages

$(P)/bedrock: tools/executable-pages/probe.c tests/network/hold-link.c $(BEDROCK_OBJS)
	@mkdir -p $(@D)
	$(CC) $(BEDROCK_FLAGS) -nostdlib -static -fuse-ld=lld \
	  -Wl,--no-pie,--wrap=bedrock_halt,--wrap=task_map,--wrap=vm_reap,--wrap=dhcp_request $^ -o $@

.PHONY: pages
pages: $(P)/bedrock
	sed 's|^file /init $(B)/bedrock |file /init $(P)/bedrock |' $(B)/initramfs.list > $(P)/image.list
	$(B)/linux/gen_init_cpio $(P)/image.list > $(P)/image.cpio
	@printf '%s\n' '$(APP_LD)' '$(APP_OBJS)' '$(SOURCE_OBJS)' '$(APP_CC)' '$(OBJCOPY)' > $(P)/commands
