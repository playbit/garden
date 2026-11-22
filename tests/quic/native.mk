# Run the deterministic crypto, handshake, timer and stream vectors in
# independent cells on one disposable Garden instance.
QUIC_VECTORS := quiccrypto quictls quiccert quichandshake quicrecovery quicstreams
QUIC_VECTOR_APPS := $(addprefix tests/,$(addsuffix .g,$(QUIC_VECTORS)))
QUIC_VECTOR_BINS := $(QUIC_VECTOR_APPS:%=_build/%.bin)
QUIC_VECTOR_TREE := _build/quic-vector-src/std-tree

# The compiler follows these links. The test namespaces stay outside the
# everyday source graph and always see the current QUIC implementation.
$(QUIC_VECTOR_TREE)/.ready: tests/quic/native.mk
	@mkdir -p $(@D)/std
	@cd $(@D) && ln -sfn ../../../src/prelude.g prelude.g && ln -sfn ../../../../src/std/quic.g std/quic.g && \
	  ln -sfn ../../../../src/std/quic std/quic && ln -sfn ../../../tests/quic/vectors tests
	@touch $@

$(QUIC_VECTOR_APPS:%=_build/obj/%.c.stamp): private APP_SRC := $(QUIC_VECTOR_TREE)
$(QUIC_VECTOR_APPS:%=_build/obj/%.c.stamp): $(QUIC_VECTOR_TREE)/.ready src/prelude.g src/std/quic.g \
    $(shell find src/std/quic tests/quic/vectors \( -name '*.g' -o -type d \) -not -path '*[ %]*')

# The list above determines which vector executables enter the developer image.
_build/initramfs.cpio: tests/quic/native.mk

.PHONY: quic-vectors
quic-vectors: $(QUIC_VECTOR_BINS)
	@set -eu; log=_build/quic-vectors.log; \
	if ! ./run.sh incognito=1 $(QUIC_VECTOR_BINS) > "$$log" 2>&1; then cat "$$log"; exit 1; fi; \
	cat "$$log"; \
	id=0; for test in $(QUIC_VECTORS); do \
	  grep -q "^$$test:" "$$log"; \
	  grep -q "^sv: cell $$id: exit 0:" "$$log"; \
	  id=$$((id + 1)); \
	done
