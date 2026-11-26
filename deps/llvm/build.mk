# A release build fetches the two pinned Mac executables once, like Dawn.
include deps/llvm/package.mk

LLVM_URL := $(shell sed -n 's/^url=//p' deps/llvm/package)
LLVM_SUM := $(shell sed -n 's/^sha256=//p' deps/llvm/package)
LLVM_PKG := _build/deps/llvm-$(LLVM_SUM)

$(LLVM_PKG)/package.ok:
	@test -n "$(LLVM_URL)" && test -n "$(LLVM_SUM)"
	@echo "fetch $(LLVM_URL)"
	@mkdir -p _build/deps
	@set -eu; tmp=$$(mktemp -d _build/deps/llvm-fetch.XXXXXX); trap 'rm -rf "$$tmp"' EXIT; \
	  curl -fsSL --retry 2 --connect-timeout 20 --max-time 300 -o "$$tmp/package.tar.xz" "$(LLVM_URL)"; \
	  echo "$(LLVM_SUM)  $$tmp/package.tar.xz" | shasum -a 256 -c -; \
	  dir="$$tmp/$(notdir $(LLVM_PKG))"; mkdir "$$dir"; tar -xJf "$$tmp/package.tar.xz" -C "$$dir"; \
	  touch "$$dir/package.ok"; mv -n "$$dir" _build/deps/; test -f "$@"
