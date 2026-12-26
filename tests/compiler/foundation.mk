# These images run on disposable stores only. Link the same Bedrock with
# a failure before opening the store or granting the first cell anything.
FOUNDATION := $(B)/native/foundation
.PHONY: foundation
foundation: guest-input $(B)/native/snapshot $(APP_LANG) $(APP_OBJS) $(BEDROCK_OBJS)
	@printf '%s\n' $(BEDROCK_OBJS) $(APP_OBJS) > $(FOUNDATION)/objects
	@set -e; d=$(FOUNDATION); for name in owner builder pair; do \
	  $(APP_LANG) build $$d/src $$name.main > $$d/$$name.c; \
	  $(APP_CC) -c $$d/$$name.c -o $$d/$$name.o; \
	  $(APP_LD) $(APP_OBJS) $$d/$$name.o -o $$d/$$name.elf; \
	  $(OBJCOPY) -O binary $$d/$$name.elf $$d/$$name.bin; \
	done
	@set -e; for name in sequence refusal; do \
	  flag=; if test $$name = refusal; then flag=-DFAILED_TRIAL; fi; \
	  $(CC) $(BEDROCK_FLAGS) -I$(B) $$flag -nostdlib -static -fuse-ld=lld -Wl,--no-pie,--wrap=boot_start \
	    tests/compiler/foundation/sequence.c $(filter-out $(B)/obj/bedrock/main.o,$(BEDROCK_OBJS)) -o $(FOUNDATION)/$$name; \
	done
	@$(CC) $(BEDROCK_FLAGS) -I$(B) -Os -static -fuse-ld=lld -Wl,--no-pie \
	  bedrock/main.c $(filter-out $(B)/obj/bedrock/main.o,$(BEDROCK_OBJS)) -o $(FOUNDATION)/candidate
	@$(CC) $(BEDROCK_FLAGS) -I$(B) -static -fuse-ld=lld -Wl,--no-pie \
	  -Wl,--wrap=boot_start,--wrap=ostore_host_sync,--wrap=boot_confirm_foundation \
	  tests/compiler/foundation/cut.c $(BEDROCK_OBJS) -o $(FOUNDATION)/cut
	@for name in sequence refusal candidate cut; do \
	  printf 'GRDNSV01\007\000\000\000\007\000\000\000' >> $(FOUNDATION)/$$name || exit 1; \
	done
