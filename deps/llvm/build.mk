# Verified binary packages for the Mac build tools and the Linux guest.
include deps/llvm/package.mk

LLVM_URL := $(shell sed -n 's/^url=//p' deps/llvm/package)
LLVM_SUM := $(shell sed -n 's/^sha256=//p' deps/llvm/package)
LLVM_PKG := _build/deps/llvm-$(LLVM_SUM)

GUEST_LLVM_URL := $(shell sed -n 's/^url=//p' deps/llvm/guest-package)
GUEST_LLVM_SUM := $(shell sed -n 's/^sha256=//p' deps/llvm/guest-package)
GUEST_LLVM_PKG := _build/deps/guest-llvm-$(GUEST_LLVM_SUM)

$(LLVM_PKG)/package.ok: private blob_url := $(LLVM_URL)
$(LLVM_PKG)/package.ok: private blob_sum := $(LLVM_SUM)
$(GUEST_LLVM_PKG)/package.ok: private blob_url := $(GUEST_LLVM_URL)
$(GUEST_LLVM_PKG)/package.ok: private blob_sum := $(GUEST_LLVM_SUM)
$(LLVM_PKG)/package.ok $(GUEST_LLVM_PKG)/package.ok:
	@mkdir -p _build/deps
	@set -eu; tmp=$$(mktemp -d _build/deps/llvm-fetch.XXXXXX); trap 'rm -rf "$$tmp"' EXIT; \
	  python3 tools/fetch-blob.py "$(blob_url)" "$(blob_sum)" "$$tmp/package.tar.xz"; \
	  dir="$$tmp/$(notdir $(@D))"; mkdir "$$dir"; tar -xJf "$$tmp/package.tar.xz" -C "$$dir"; \
	  touch "$$dir/package.ok"; mv -n "$$dir" _build/deps/; test -f "$@"
