# Run the deterministic crypto, handshake, timer and stream vectors in
# independent cells. Each boot fits the supervisor's boot binary limit.
QUIC_CRYPTO_VECTORS := quiccrypto quickeccak quicmlkem quictls quiccert quichandshake
QUIC_WIRE_VECTORS := quicrecovery quicschedule quicstreams quicwire quiccid quichttp3 apread
QUIC_VECTORS := $(QUIC_CRYPTO_VECTORS) $(QUIC_WIRE_VECTORS)
QUIC_VECTOR_APPS := $(addprefix tests/,$(addsuffix .g,$(QUIC_VECTORS)))
QUIC_VECTOR_BINS := $(QUIC_VECTOR_APPS:%=$(B)/%.bin)
# The extended corpus has its own entry point and runs on request.
QUIC_VECTOR_APPS += tests/quicschedulelong.g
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
	@set -eu; run() { \
	  log=$$(mktemp "$(B)/quic-vectors-XXXXXX"); apps=; \
	  for test do apps="$$apps $(B)/tests/$$test.g.bin"; done; \
	  if ! ./run.sh incognito=1 $$apps > "$$log" 2>&1; then cat "$$log"; exit 1; fi; \
	  cat "$$log"; id=0; \
	  for test do \
	    grep -q "^$$test:" "$$log"; grep -q "^sv: cell $$id: exit 0:" "$$log"; \
	    id=$$((id + 1)); \
	  done; \
	}; run $(QUIC_CRYPTO_VECTORS); run $(QUIC_WIRE_VECTORS)

.PHONY: quic-schedules
quic-schedules: $(B)/tests/quicschedulelong.g.bin
	@set -eu; log=$$(mktemp "$(B)/quic-schedules-XXXXXX"); \
	if ! ./run.sh incognito=1 $< > "$$log" 2>&1 || \
	   ! grep -q '^quicschedule: 128 deterministic schedules passed' "$$log" || \
	   ! grep -q '^sv: cell 0: exit 0:' "$$log"; then cat "$$log"; exit 1; fi; \
	grep '^quicschedule:' "$$log"
quic-conformance: quic-schedules
