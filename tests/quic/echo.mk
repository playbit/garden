# quic-go is only a host test peer. Each VM gets a caller with the host
# socket and the public half of a fresh trust anchor compiled into it.
QUIC_CASE ?= all
QUIC_PROVIDER ?= $(B)/apps/quicprovider.g.bin
QUIC_MAC ?=
QUIC_HOST ?= $(shell ipconfig getifaddr en0)
.PHONY: quic-echo quic-echo-client
quic-echo: $(QUIC_PROVIDER) $(B)/offline-network.cpio
	go -C tests/quic/peer build -mod=readonly -o ../../../$(B)/quic-peer .
	$(B)/quic-peer -host "$(QUIC_HOST)" -provider "$(QUIC_PROVIDER)" -case "$(QUIC_CASE)" -mac "$(QUIC_MAC)"

quic-echo-client quic-h3-client: $(APP_OBJS) cell/cell.ld $(G_TOOLS) | $(G_VM)
	@set -e; build="$(BUILD_G) --build $(QUIC_TEST_DIR) --inputs $(B)/native --tree $(QUIC_TEST_DIR)/src fixture.main=caller.bin"; \
	if test "$@" = quic-h3-client; then \
	  $$build; \
	elif test -f "$(QUIC_TEST_DIR)/fixture.g"; then \
	  mkdir -p "$(QUIC_TEST_DIR)/src/tests" "$(QUIC_TEST_DIR)/src/std" && \
	  cp "$(QUIC_TEST_DIR)/fixture.g" src/prelude.g src/std.g "$(QUIC_TEST_DIR)/src/" && \
	  cp src/std/quic.g "$(QUIC_TEST_DIR)/src/std/" && \
	  cp src/tests/quic_echo.g "$(QUIC_TEST_DIR)/src/tests/" && \
	  $$build; \
	else \
	  $(APP_CC) -I"$(QUIC_TEST_DIR)" -c tests/quic/caller.c -o "$(QUIC_TEST_DIR)/caller.o"; \
	  $(APP_LD) $(APP_OBJS) "$(QUIC_TEST_DIR)/caller.o" -o "$(QUIC_TEST_DIR)/caller.elf"; \
	  $(OBJCOPY) -O binary "$(QUIC_TEST_DIR)/caller.elf" "$(QUIC_TEST_DIR)/caller.bin"; \
	fi

# Optional independent HTTP/3 reference. Install only in the build's venv.
QUIC_PYTHON ?= python3
$(B)/quic-h3-venv/.ready: tests/quic/echo.mk
	$(QUIC_PYTHON) -m venv $(B)/quic-h3-venv
	$(B)/quic-h3-venv/bin/python -m pip install 'aioquic==1.9.2'
	@touch $@

.PHONY: quic-conformance quic-h3-client
quic-conformance: $(B)/apps/quicprovider.g.bin $(B)/quic-h3-venv/.ready
	$(B)/quic-h3-venv/bin/python tests/quic/h3-peer.py --host "$(QUIC_HOST)" $(if $(QUIC_MAC),--mac "$(QUIC_MAC)")
