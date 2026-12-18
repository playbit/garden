# Build a private copy of the pinned host exporter. No changes to the guest.
study := _build/groups
$(study)/export.c: tests/compiler/export.c $(study_tools)/instances.inc
	@mkdir -p $(@D)
	@sed '/^    out_bytes(file, body, 16 \* ops);$$/r $(study_tools)/instances.inc' $< > $@
	@grep -q 'w.hs->nodes' $@

$(study)/export: $(study)/export.c tests/compiler/late.c $(filter-out lang/main.c,$(LANG_SOURCES)) Makefile
	@$(HOST_CC) $(HOST_COMMON) -fsanitize=undefined -fsanitize-trap=undefined -march=armv8.2-a+crypto $(LANG_C) -o $@
