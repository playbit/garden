# An isolated Linux process. Only the test shell, the two decisions and
# Bedrock's entry, memory and console routines. No cell objects or SDK.
TRIAL := $(B)/native/bedrock
TRIAL_SRC := bedrock/test/clone.c bedrock/print.c bedrock/stdout.c tests/compiler/abi.S
$(TRIAL)/clone.cpio: $(TRIAL)/leaf.o $(TRIAL)/clone.inc $(TRIAL_SRC) bedrock/cell.c \
    $(BEDROCK_TEST_H) $(addprefix $(B)/obj/bedrock/,start.o mem.o) \
    _build/linux/gen_init_cpio tests/compiler/bedrock.mk Makefile
	$(CC) $(BEDROCK_FLAGS) -ffunction-sections -fdata-sections -I$(TRIAL) -static -fuse-ld=lld \
	    -Wl,--no-pie,--gc-sections $(TRIAL_SRC) $(filter %.o,$^) -o $(TRIAL)/clone
	@printf '%s\n' 'dir /dev 0755 0 0' 'nod /dev/console 0600 0 0 c 5 1' \
	    'file /init $(TRIAL)/clone 0755 0 0' > $(TRIAL)/clone.list
	@_build/linux/gen_init_cpio $(TRIAL)/clone.list > $@
