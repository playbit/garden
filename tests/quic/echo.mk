# quic-go is only a host test peer. Each VM gets a caller with the host
# socket and the public half of a fresh trust anchor compiled into it.
QUIC_CASE ?= all
QUIC_PROVIDER ?= $(B)/apps/quic.bin
QUIC_MAC ?=
QUIC_HOST ?= $(shell ipconfig getifaddr en0)

test-host: $(B)/quic-clock.ok
$(B)/quic-clock.ok: tests/quic/clock.c apps/quic-clock.h cell/cell.h cell/sys.h tests/quic/echo.mk Makefile
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) $< -o $(B)/quic-clock
	@$(B)/quic-clock
	@touch $@

.PHONY: quic-echo quic-echo-client
quic-echo:
	go -C tests/quic/peer build -mod=readonly -o ../../../$(B)/quic-peer .
	$(B)/quic-peer -host "$(QUIC_HOST)" -provider "$(QUIC_PROVIDER)" -case "$(QUIC_CASE)" -mac "$(QUIC_MAC)"

quic-echo-client: $(APP_OBJS) cell/cell.ld $(APP_LANG)
	@if test -f "$(QUIC_TEST_DIR)/fixture.g"; then \
	  mkdir -p "$(QUIC_TEST_DIR)/src/tests" "$(QUIC_TEST_DIR)/src/std" && \
	  cp "$(QUIC_TEST_DIR)/fixture.g" src/prelude.g "$(QUIC_TEST_DIR)/src/" && \
	  cp src/std/quic.g "$(QUIC_TEST_DIR)/src/std/" && \
	  cp src/tests/quicecho.g "$(QUIC_TEST_DIR)/src/tests/" && \
	  $(APP_LANG) build "$(QUIC_TEST_DIR)/src" fixture.main > "$(QUIC_TEST_DIR)/caller.c"; \
	else cp tests/quic/caller.c "$(QUIC_TEST_DIR)/caller.c"; fi
	@$(APP_CC) -I"$(QUIC_TEST_DIR)" -c "$(QUIC_TEST_DIR)/caller.c" -o "$(QUIC_TEST_DIR)/caller.o"
	@$(APP_LD) $(APP_OBJS) "$(QUIC_TEST_DIR)/caller.o" -o "$(QUIC_TEST_DIR)/caller.elf"
	@$(OBJCOPY) -O binary "$(QUIC_TEST_DIR)/caller.elf" "$(QUIC_TEST_DIR)/caller.bin"
