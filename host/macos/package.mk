# Garden.app carries the notices of the pinned LLVM package. Nothing in the
# app is compiled by it.
$(B)/llvm-notices.ok: deps/llvm/package $(LLVM_PKG)/package.ok host/macos/package.mk
	@rm -rf $(B)/llvm-notices
	@cp -R $(LLVM_PKG)/licenses $(B)/llvm-notices
	@touch $@

ifeq ($(TARGET),macos)
.PHONY: test-compiler-parity
test-compiler-parity: build
	tools/build-app.sh tests.hello.main
	python3 tests/compiler-parity.py
endif
