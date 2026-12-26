# Use the completed Garden build. Substitute only /init in a private image.
$(B)/checked-scalars/bedrock: tools/checked-scalars/resident.c tools/checked-scalars/resident.mk $(BEDROCK_OBJS)
	@mkdir -p $(@D)
	@$(CC) $(BEDROCK_FLAGS) -nostdlib -static -fuse-ld=lld -Wl,--no-pie,--wrap=cell_caps_end \
	  $< $(BEDROCK_OBJS) -o $@

$(B)/checked-scalars/resident.cpio: $(B)/checked-scalars/bedrock $(B)/initramfs.list
	@sed 's|^file /init $(B)/bedrock |file /init $< |' $(B)/initramfs.list > $(@D)/resident.list
	@grep -q '^file /init $< ' $(@D)/resident.list
	@$(B)/linux/gen_init_cpio $(@D)/resident.list > $@
