# Isolated Linux processes. Only the test shell, the decisions and
# Bedrock's entry, memory and console routines. No cell objects or SDK.
TRIAL := $(B)/native/bedrock
TRIAL_FLAGS := $(BEDROCK_FLAGS) -ffunction-sections -fdata-sections -I$(TRIAL)
TRIAL_SRC := bedrock/print.c tests/compiler/abi.S
$(TRIAL)/reserve.o $(TRIAL)/discard.o: bedrock/mailbox.c bedrock/test/install.h bedrock/test/drop.h
$(TRIAL)/discard.o $(TRIAL)/reach.o: bedrock/test/reach.h
$(TRIAL)/discard.o $(TRIAL)/release.o: bedrock/test/teardown.h
$(TRIAL)/discard.o $(TRIAL)/unbind.o: bedrock/test/unbind.h
$(TRIAL)/discard.o: TRIAL_FLAGS += -fno-jump-tables
$(TRIAL)/reach.o $(TRIAL)/release.o $(TRIAL)/unbind.o: bedrock/cap.c
$(TRIAL)/clone.o $(TRIAL)/clone_check.o: $(TRIAL)/clone.inc bedrock/test/clone_trace.h
$(TRIAL)/clone.o $(TRIAL)/clone_check.o $(TRIAL)/reserve.o $(TRIAL)/discard.o: bedrock/cell.c
$(TRIAL)/clone_check.o $(TRIAL)/reserve.o $(TRIAL)/discard.o: bedrock/test/clone_check.h
$(TRIAL)/lookup.o $(TRIAL)/clone_check.o $(TRIAL)/reserve.o $(TRIAL)/discard.o: bedrock/test/lookup.h bedrock/cap.c
$(TRIAL)/%.o: bedrock/test/%.c bedrock/test/trial.h $(BEDROCK_TEST_H) tests/compiler/bedrock.mk Makefile
	$(CC) $(TRIAL_FLAGS) -fstack-usage -c $< -o $@

$(TRIAL)/reach.cpio: $(TRIAL)/reach.o $(TRIAL)/mailbox_reach.o
$(TRIAL)/discard.cpio: $(TRIAL)/discard.o $(TRIAL)/mailbox_reach.o $(TRIAL)/mailbox_handoff.o $(TRIAL)/mailbox_discard.o
$(TRIAL)/discard.cpio: $(TRIAL)/mailbox_close.o $(TRIAL)/cap_stream.o
$(TRIAL)/discard.cpio: $(TRIAL)/mailbox_finish.o $(TRIAL)/mailbox_unbind.o $(TRIAL)/endpoint_teardown.o $(TRIAL)/object_release.o
$(TRIAL)/unbind.cpio: $(TRIAL)/unbind.o $(TRIAL)/mailbox_unbind.o
$(TRIAL)/release.cpio: $(TRIAL)/release.o $(TRIAL)/object_release.o $(TRIAL)/endpoint_teardown.o
$(TRIAL)/clone.cpio: $(TRIAL)/clone.o $(TRIAL)/clone_rights.o
$(TRIAL)/lookup.cpio: $(TRIAL)/lookup.o $(TRIAL)/lookup_index.o $(TRIAL)/lookup_match.o
$(TRIAL)/clone_check.cpio $(TRIAL)/reserve.cpio $(TRIAL)/discard.cpio: $(TRIAL)/lookup_index.o $(TRIAL)/lookup_match.o $(TRIAL)/clone_rights.o
$(TRIAL)/clone_check.cpio: $(TRIAL)/clone_check.o
$(TRIAL)/reserve.cpio: $(TRIAL)/reserve.o
$(TRIAL)/reserve.cpio $(TRIAL)/discard.cpio: $(TRIAL)/clone_reserve.o $(TRIAL)/clone_admit.o $(TRIAL)/clone_install.o $(TRIAL)/cap_drop.o
$(TRIAL)/%.cpio: $(TRIAL_SRC) $(addprefix $(B)/obj/bedrock/,start.o mem.o) \
    _build/linux/gen_init_cpio tests/compiler/bedrock.mk Makefile
	$(CC) $(TRIAL_FLAGS) -static -fuse-ld=lld -Wl,--no-pie,--gc-sections \
	    $(TRIAL_SRC) $(filter %.o,$^) -o $(TRIAL)/$*
	@printf '%s\n' 'dir /dev 0755 0 0' 'nod /dev/console 0600 0 0 c 5 1' \
	    'file /init $(TRIAL)/$* 0755 0 0' > $(TRIAL)/$*.list
	@_build/linux/gen_init_cpio $(TRIAL)/$*.list > $@
