# The two upstream source archives are inputs to the temporary transport cell.
# Stamps include the digest so changing the pin always verifies a new tree.
QUIC_DEPS := _build/deps/quic
QUIC_OBJ := $(B)/obj/quic
NGTCP2_VERSION := 1.26.0
NGTCP2 := $(QUIC_DEPS)/ngtcp2-$(NGTCP2_VERSION)
NGTCP2_SHA := bbaa61613f9e79619075f1ce5347f7aa008fd4ee4ffd6964afba4a48ec1dd689
WOLFSSL_VERSION := 5.9.4
WOLFSSL := $(QUIC_DEPS)/wolfssl-$(WOLFSSL_VERSION)
WOLFSSL_SHA := 7256bfc89b183a75183806c7debfa203443873b0b4a562e1b80d68e01b45ac57
NGTCP2_READY := $(NGTCP2)/$(NGTCP2_SHA).ok
WOLFSSL_READY := $(WOLFSSL)/$(WOLFSSL_SHA).ok

$(NGTCP2_READY): URL := https://codeload.github.com/ngtcp2/ngtcp2/tar.gz/refs/tags/v$(NGTCP2_VERSION)
$(WOLFSSL_READY): URL := https://codeload.github.com/wolfSSL/wolfssl/tar.gz/refs/tags/v$(WOLFSSL_VERSION)-stable
$(NGTCP2_READY) $(WOLFSSL_READY):
	@mkdir -p $(@D)
	@set -eu; archive="$(@D).tar.gz"; \
	  if [ ! -f "$$archive" ]; then \
	    echo "fetch $(URL)"; \
	    curl -fsSL --connect-timeout 20 --max-time 300 -o "$$archive.part" "$(URL)"; \
	    mv "$$archive.part" "$$archive"; \
	  fi; \
	  echo "$(basename $(@F))  $$archive" | shasum -a 256 -c - || { rm -f "$$archive"; exit 1; }; \
	  tar -xzf "$$archive" -C "$(@D)" --strip-components=1
	@touch $@

# ngtcp2's public header includes this configured header.
QUIC_VERSION_H := $(QUIC_DEPS)/include/ngtcp2/version.h
$(QUIC_VERSION_H): $(NGTCP2_READY) deps/quic/build.mk
	@mkdir -p $(@D)
	@sed -e 's/@PACKAGE_VERSION@/$(NGTCP2_VERSION)/' -e 's/@PACKAGE_VERSION_NUM@/0x011a00/' \
	  $(NGTCP2)/lib/includes/ngtcp2/version.h.in > $@

NGTCP2_UNITS := acktr addr balloc bbr buf callbacks cc cid conn conn_info conv crypto dcidtr \
  err fmt frame_chain gaptr idtr ksl log map mem objalloc opl path pcg pkt pmtud ppe pq pv \
  qlog range ratelim ringbuf rob rst rtb settings str strm transport_params unreachable vec version wf
NGTCP2_SOURCES := $(addprefix lib/ngtcp2_,$(NGTCP2_UNITS)) crypto/shared crypto/wolfssl/wolfssl
NGTCP2_OBJS := $(addprefix $(QUIC_OBJ)/ngtcp2/,$(addsuffix .o,$(NGTCP2_SOURCES)))

WOLFSSL_UNITS := internal keys quic ssl tls tls13 wolfio
WOLFCRYPT_UNITS := aes asn chacha chacha20_poly1305 coding cpuid curve25519 ecc ed25519 error fe_operations ge_operations hash hmac integer kdf \
  logging md5 memory poly1305 random sha sha256 sha3 sha512 signature sp_int wc_encrypt wc_mlkem wc_mlkem_poly wc_port wolfmath
WOLFCRYPT_UNITS += $(addprefix port/arm/armv8-,$(addsuffix -asm_c,aes chacha mlkem poly1305 sha256 sha3 sha512) curve25519_c)
WOLFSSL_SOURCES := $(addprefix src/,$(WOLFSSL_UNITS)) $(addprefix wolfcrypt/src/,$(WOLFCRYPT_UNITS))
WOLFSSL_OBJS := $(addprefix $(QUIC_OBJ)/wolfssl/,$(addsuffix .o,$(WOLFSSL_SOURCES)))

QUIC_INCLUDE := -Ideps/quic/include -I$(QUIC_DEPS)/include -I$(NGTCP2)/lib/includes \
  -I$(NGTCP2)/crypto/includes -I$(WOLFSSL) -DWOLFSSL_USER_SETTINGS \
  -DNGTCP2_USE_GENERIC_SOCKADDR -DNGTCP2_AF_INET=2 -DNGTCP2_AF_INET6=10
QUIC_FLAGS := $(CELL_FLAGS) -Os $(QUIC_INCLUDE)

# The source paths inside the archives first exist after extraction. The .d
# files track the sources and the headers once their objects have been built.
$(NGTCP2_OBJS): $(QUIC_OBJ)/ngtcp2/%.o: $(NGTCP2_READY) $(WOLFSSL_READY) $(QUIC_VERSION_H) deps/quic/build.mk Makefile
	@echo "cc ngtcp2/$*.c"
	@mkdir -p $(@D)
	@$(CC) $(QUIC_FLAGS) -I$(NGTCP2)/lib -I$(NGTCP2)/crypto -DHAVE_ARPA_INET_H $(NGTCP2_WARN) \
	  -MMD -MP -c $(NGTCP2)/$*.c -o $@
# The no-POSIX branch of this upstream diagnostic ignores file, line and function.
$(QUIC_OBJ)/ngtcp2/lib/ngtcp2_unreachable.o: NGTCP2_WARN := -Wno-unused-parameter
$(WOLFSSL_OBJS): $(QUIC_OBJ)/wolfssl/%.o: $(WOLFSSL_READY) deps/quic/build.mk Makefile
	@echo "cc wolfssl/$*.c"
	@mkdir -p $(@D)
	@$(CC) $(QUIC_FLAGS) -MMD -MP -c $(WOLFSSL)/$*.c -o $@
$(QUIC_OBJ)/port.o: deps/quic/port.c $(WOLFSSL_READY) deps/quic/build.mk Makefile
	$(call compile,$(QUIC_FLAGS))

# lang's freestanding string and formatting functions already serve the
# source cell. Section GC links only those the transport uses.
QUIC_OBJS := $(NGTCP2_OBJS) $(WOLFSSL_OBJS) $(QUIC_OBJ)/port.o $(B)/obj/cell-lang/libc.o
$(B)/obj/apps/quic.o: private CELL_FLAGS += $(QUIC_INCLUDE) -I$(NGTCP2)/lib
$(B)/obj/apps/quic.o: $(NGTCP2_READY) $(WOLFSSL_READY) $(QUIC_VERSION_H) deps/quic/build.mk
$(B)/elf_app/apps/quic.elf: $(QUIC_OBJS)
$(B)/elf_app/apps/quic.elf: private APP_MORE := $(QUIC_OBJS)
-include $(QUIC_OBJS:.o=.d)

# Exercise the temporary provider and the pinned library with a controlled clock.
$(B)/obj/tests/quic/handshake-clock.o: private CELL_FLAGS += $(QUIC_INCLUDE) -I$(NGTCP2)/lib
$(B)/obj/tests/quic/handshake-clock.o: tests/quic/handshake-clock.c $(NGTCP2_READY) $(WOLFSSL_READY) $(QUIC_VERSION_H) deps/quic/build.mk
	$(call compile,$(CELL_FLAGS))
-include $(B)/obj/tests/quic/handshake-clock.d

$(B)/quic-handshake-clock.bin: $(B)/obj/tests/quic/handshake-clock.o $(APP_OBJS) $(QUIC_OBJS) cell/cell.ld
	@$(APP_LD) $(APP_OBJS) $< $(QUIC_OBJS) -o $(@:.bin=.elf)
	@$(OBJCOPY) -O binary $(@:.bin=.elf) $@
