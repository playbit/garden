# Observe a locally compiled C control in a separate host process.
_build/native/%/effects: _build/native/%/effects.c tests/compiler/effects.mk Makefile
	@$(HOST_CC) $(HOST_COMMON) -fsanitize=undefined -fsanitize-trap=undefined $< -o $@
