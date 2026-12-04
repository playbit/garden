# Run the deterministic crypto, handshake, timer and stream vectors in
# independent cells on one disposable Garden instance.
QUIC_VECTORS := quiccrypto quickeccak quicmlkem quictls quiccert quichandshake quicrecovery quicstreams quichttp3 apdiscovery
QUIC_VECTOR_APPS := $(addprefix tests/,$(addsuffix .g,$(QUIC_VECTORS)))
QUIC_VECTOR_BINS := $(QUIC_VECTOR_APPS:%=$(B)/%.bin)
QUIC_VECTOR_TREE := _build/quic-vector-src/tree

# The compiler follows these links. The test namespaces stay outside the
# everyday source graph and always see the current QUIC implementation.
$(QUIC_VECTOR_TREE)/.ready: tests/quic/native.mk
	@mkdir -p $(@D)
	@for path in src/prelude.g src/std src/std.g src/sys src/sys.g; do ln -sfn "$(CURDIR)/$$path" $(@D)/; done
	@ln -sfn "$(CURDIR)/tests/quic/vectors" $(@D)/tests
	@touch $@

$(QUIC_VECTOR_APPS:%=$(B)/obj/%.c.stamp): private APP_SRC := $(QUIC_VECTOR_TREE)
$(QUIC_VECTOR_APPS:%=$(B)/obj/%.c.stamp): $(QUIC_VECTOR_TREE)/.ready $(SRC_TREE) $(wildcard tests/quic/vectors/*.g)

# The list above determines which vector executables enter the developer image.
$(B)/initramfs.cpio: tests/quic/native.mk

.PHONY: quic-vectors
quic-vectors: $(QUIC_VECTOR_BINS)
	@set -eu; log=$(B)/quic-vectors.log; \
	if ! ./run.sh incognito=1 $(QUIC_VECTOR_BINS) > "$$log" 2>&1; then cat "$$log"; exit 1; fi; \
	cat "$$log"; \
	id=0; for test in $(QUIC_VECTORS); do \
	  grep -q "^$$test:" "$$log"; \
	  grep -q "^sv: cell $$id: exit 0:" "$$log"; \
	  id=$$((id + 1)); \
	done
