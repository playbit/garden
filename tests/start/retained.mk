# Run with -f Makefile -f tests/start/retained.mk after the normal build.
.PHONY: retained-io
retained-io:
	$(CC) $(BEDROCK_FLAGS) -nostdlib -static -fuse-ld=lld -Wl,--no-pie \
	    -Wl,--wrap=ostore_host_read,--wrap=ostore_host_write,--wrap=store_report \
	    tests/start/retained-io.c $(BEDROCK_OBJS) -o $(OUT)/bedrock
	printf 'GRDNSV01\007\000\000\000\007\000\000\000' >> $(OUT)/bedrock
	sed 's|^file /init $(B)/bedrock |file /init $(OUT)/bedrock |' $(B)/initramfs.list > $(OUT)/initramfs.list
	$(B)/linux/gen_init_cpio $(OUT)/initramfs.list > $(OUT)/initramfs.cpio
