# Run the deterministic crypto, handshake, timer and stream vectors in
# independent cells. Each boot fits Bedrock's boot binary limit.
QUIC_CRYPTO_VECTORS := quic_crypto quic_keccak quic_mlkem quic_tls quic_cert quic_handshake
QUIC_WIRE_VECTORS := quic_recovery quic_schedule quic_streams quic_wire quic_cid quic_http3 ap_read
QUIC_VECTORS := $(QUIC_CRYPTO_VECTORS) $(QUIC_WIRE_VECTORS)
QUIC_VECTOR_APPS := $(addprefix tests/,$(addsuffix .g,$(QUIC_VECTORS)))
QUIC_VECTOR_BINS := $(QUIC_VECTOR_APPS:%=$(B)/%.bin)
# The extended corpus has its own entry point and runs on request.
QUIC_VECTOR_APPS += tests/quic_schedule_long.g tests/quic_bench.g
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
	    grep -q "^$$test:" "$$log"; grep -q "^bedrock: cell $$id: exit 0:" "$$log"; \
	    id=$$((id + 1)); \
	  done; \
	}; run $(QUIC_CRYPTO_VECTORS); run $(QUIC_WIRE_VECTORS)

.PHONY: quic-schedules
quic-schedules: $(B)/tests/quic_schedule_long.g.bin
	@set -eu; log=$$(mktemp "$(B)/quic-schedules-XXXXXX"); \
	if ! ./run.sh incognito=1 $< > "$$log" 2>&1 || \
	   ! grep -q '^quic_schedule: 128 deterministic schedules passed' "$$log" || \
	   ! grep -q '^bedrock: cell 0: exit 0:' "$$log"; then cat "$$log"; exit 1; fi; \
	grep '^quic_schedule:' "$$log"
quic-conformance: quic-schedules

.PHONY: quic-bench
quic-bench: $(B)/tests/quic_bench.g.bin
	@set -eu; log=$$(mktemp "$(B)/quic-bench-XXXXXX"); \
	if ! ./run.sh incognito=1 $< > "$$log" 2>&1 || \
	   ! grep -q '^quic_bench: .*batch 8,' "$$log" || \
	   ! grep -q '^bedrock: cell 0: exit 0:' "$$log"; then cat "$$log"; exit 1; fi; \
	grep '^quic_bench:' "$$log"
