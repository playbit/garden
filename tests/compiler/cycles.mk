_build/native/stock/bench%: _build/native/stock/bench%.s tests/compiler/cycles.c tests/compiler/cycles.mk
	@$(HOST_CC) -std=c11 -O2 -Wall -Wextra -Werror tests/compiler/cycles.c $< -o $@
