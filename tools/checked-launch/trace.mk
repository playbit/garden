_build/obj/apps/source.o: _build/prep/source.c
	$(call compile,$(CELL_FLAGS))
_build/obj/cell-lang/share.o: _build/prep/share.c
	$(call compile,$(CELL_FLAGS) $(SOURCE_INCLUDE))
_build/obj/cell-lang/run.o: _build/prep/run.c
	$(call compile,$(CELL_FLAGS) $(SOURCE_INCLUDE))
_build/obj/apps/init.o: _build/prep/init.c
	$(call compile,$(CELL_FLAGS))
