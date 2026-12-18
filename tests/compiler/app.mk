# Link the same ELF object with two different cell entries. app.py checks
# all branch distances before copying either linked program to a flat file.
NATIVE_APP ?= $(B)/native/app.o
APP_DIR ?= $(B)/native
.PHONY: native-app
native-app: $(APP_OBJS) $(NATIVE_APP)
	@set -eu; d=$(APP_DIR); mkdir -p $$d; \
	for f in app.c abi.S calls.S; do \
	  $(APP_CC) -c tests/compiler/$$f -o $$d/test-$${f%.*}.o; \
	done; \
	for mode in main checked far; do \
	  case $$mode in \
	    main) flag= ;; \
	    checked) flag=-Wl,--wrap=cell_main ;; \
	    far) flag=-Wl,--defsym=app_overflow=0x60000000 ;; \
	  esac; \
	  $(APP_LD) $(APP_OBJS) $(NATIVE_APP) $$d/test-app.o $$d/test-abi.o $$d/test-calls.o \
	    $$flag -Wl,-Map=$$d/$$mode.map -o $$d/$$mode.elf; \
	done
