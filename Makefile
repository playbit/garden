# Makefile: builds everything; nothing else does. See AGENTS.md section 4.
#
#   make                         Garden: the formatter over the sources, then
#                                `make build`
#   make build                   whatever below is out of date, but no G test
#   make full                    make, every G test and the host tests
#   make test                    host tests and, on macOS, guest tests
#
# For Garden itself. One app's binary, from its source, is tools/build-app.sh's
# (AGENTS.md section 4), which runs none of this and builds with what make
# wrote for it in _build/app.env.
#
#   _build/bedrock           Garden's kernel, a static aarch64 Linux binary
#                            (_build/ because bedrock/ is the source directory)
#   _build/apps/<name>.bin   flat cell binaries: the cells the system runs
#   _build/tests/<name>.bin  and the tests, benchmarks and demos: those in C,
#                            and with `make full` those in G, <name>.g.bin
#   _build/initramfs.cpio    Bedrock as /init, the launcher and the compiler: the
#                            Garden image's root file system (macOS only, see below)
#   _build/loader.cpio       that and the source preparation programs for a
#                            Garden.app that runs by itself
#   _build/Garden.app        the Mac's programs in one app bundle (macOS
#                            only): vzrun, the Virtualization.framework
#                            runner, which is the application, as GardenVM,
#                            and the garden CLI;
#                            _build/vzrun and _build/garden link to two
#
# Bedrock and the binaries build anywhere with clang, lld and llvm-objcopy (Homebrew
# LLVM on macOS): Bedrock includes no host headers. The Linux kernel they boot on is
# fetched from the pin in linux/package. Intermediates go to _build/.
#
# Every object lists the headers it read (-MMD) and this file, so that a
# changed header or flag rebuilds what used it. `make -j` is safe.
#
# GNU make 4 or later (AGENTS.md section 5). macOS ships 3.81, which compares
# file times in whole seconds: a source edited in the second its binary was
# built is not rebuilt, and nothing says so. Refused, then.
ifneq ($(filter 3.%,$(MAKE_VERSION)),)
$(error Makefile: this is GNU make $(MAKE_VERSION), which misses an edit made in the second of a build: use GNU make 4 or later (brew install make, then gmake, or put /opt/homebrew/opt/make/libexec/gnubin first in PATH))
endif
# An app's binary is not a goal. The rules that make one first make every C
# app, and several makes of one at once write to the same files.
# tools/build-app.sh is the one way to build one app. Refused, then.
ifneq ($(filter _build/apps/% _build/tests/% _build/programs/% _build/web/apps/% _build/web/tests/% _build/web/programs/%,$(MAKECMDGOALS)),)
$(error Makefile: an app's binary is not a goal: tools/build-app.sh builds one app, from apps/<name>.c, tests/<name>.c, <namespace>.main, and make full builds them all (AGENTS.md section 4))
endif

.DEFAULT_GOAL := all
.DELETE_ON_ERROR:
.SUFFIXES:
MAKEFLAGS += -r

Q = $(if $(filter 1,$(V)),,@)

# ---- the target ------------------------------------------------------------
# TARGET names the host Garden is built for: what its cells' machine code
# may use, and what is built beside Bedrock and the cells.
#
#   macos  the Garden image under vzrun on an Apple silicon Mac: the kernel,
#          the initramfs and Garden.app. Cells for ARMv8.2 with half-precision
#          floats, the dot product, RCpc and crypto, which the Mac has and
#          the Pi 5's Cortex-A76 too. Built in _build.
#   web    a browser tab, on unkernel (host/web): Bedrock, the launcher, the
#          cells and the initramfs the page boots. Cells for ARMv8.0 with
#          crypto, CRC32 and LSE, which is what unkernel's CPU runs. Built
#          in _build/web.
#
# A target builds in a directory of its own, B, so that one checkout holds
# both and a build of one leaves the other's objects as they were. The
# default target's is _build itself, the path run.sh, the tools and the
# documents name. The scripts make runs take the directory from
# GARDEN_BUILD. Bedrock is one source for every host: it finds what a host
# offers when it runs (bedrock/port.c, bedrock/gpu.c).
#
# CELL_ISA says CELL_MARCH again as the bits of AT_HWCAP (Linux arm64 UAPI,
# asm/hwcap.h) a host must have for it, the word every binary carries and
# Bedrock holds a start to (cell/sys.h, SYS_BINARY_ISA): the two change together.
#   0x1fb     FP 0, ASIMD 1, AES 3, PMULL 4, SHA1 5, SHA2 6, CRC32 7,
#             ATOMICS 8 (LSE)
#   0x1097fb  and FPHP 9, ASIMDHP 10 (fp16), ASIMDRDM 12 (ARMv8.1's, which
#             armv8.2-a turns on), LRCPC 15 (rcpc), ASIMDDP 20 (dotprod)
TARGET ?= macos
ifeq ($(TARGET),macos)
B := _build
CELL_MARCH := armv8.2-a+fp16+dotprod+rcpc+crypto
CELL_ISA := 0x1097fb
else ifeq ($(TARGET),web)
ifneq ($(filter test-compiler-parity,$(MAKECMDGOALS)),)
$(error Makefile: test-compiler-parity requires TARGET=macos)
endif
B := _build/web
CELL_MARCH := armv8-a+crypto+crc+lse
CELL_ISA := 0x1fb
else
$(error Makefile: TARGET=$(TARGET): not a target (macos, web))
endif
export GARDEN_BUILD := $(B)
# The app language's compiler is a Mac tool and one for every target, in
# _build: it finds the tree's prelude beside itself (lang/main.c, beside).

ifeq ($(shell uname -s),Darwin)
# Apple's clang has no lld and no bare-metal aarch64 target: use Homebrew LLVM.
LLVM_BIN := /opt/homebrew/opt/llvm/bin
ifeq ($(wildcard $(LLVM_BIN)/clang),)
$(error Makefile: $(LLVM_BIN)/clang not found (brew install llvm))
endif
CC := $(LLVM_BIN)/clang
# Use Apple's clang for the Mac tools and native tests. Its ASan runtime
# starts faster on Apple silicon (docs/measurements/host-asan-start.md).
HOST_CC := xcrun clang
HOST_CC_CHECK := xcrun -f clang >/dev/null || { echo "Makefile: xcrun finds no clang (xcode-select --install)" >&2; exit 1; }
OBJCOPY := $(LLVM_BIN)/llvm-objcopy
NM := $(LLVM_BIN)/llvm-nm
OBJDUMP := $(LLVM_BIN)/llvm-objdump
READELF := $(LLVM_BIN)/llvm-readelf
CELL_LINKER := --ld-path=/opt/homebrew/opt/lld/bin/ld.lld
MACOS := 1
# The oldest macOS the programs run on, which the compilers are told
# and host/macos/Info.plist says: 27.0, where the custom virtio device the
# GPU ring is mapped through first is (docs/vzrun.md, Scope). Without it
# they are built for the Mac that builds them and no older one, by the
# point release. The Dawn package's objects are built for the Mac that
# made the package (deps/dawn/build.sh), which the linker says of each
# and the rule below says once. The programs list this file, so that a
# changed flag builds them again, as an object does.
MACOS_MIN := 27.0
else
CC := clang
HOST_CC := $(CC)
HOST_CC_CHECK := true
OBJCOPY := llvm-objcopy
NM := llvm-nm
OBJDUMP := llvm-objdump
READELF := llvm-readelf
CELL_LINKER := -fuse-ld=lld
MACOS :=
endif

# Flags from docs/project.md section 4 "Build". -fno-pic: the binaries are linked at a
# fixed address and Bedrock is a static non-PIE executable; no GOT anywhere.
# -nostdlibinc: no host headers; only the compiler's own freestanding
# <stdint.h> and <stddef.h> are reachable.
COMMON := -std=c11 -ffreestanding -nostdlib -nostdlibinc -fno-builtin -fno-stack-protector -fno-pic -O2 -Wall -Wextra -Werror -I.
# The ISA every cell is compiled for is the target's (docs/m1.md 2.6),
# CELL_MARCH above. No fused multiply-add the compiler did not write, for
# the same result everywhere.
CELL_TARGET := --target=aarch64-unknown-none-elf -march=$(CELL_MARCH) -ffp-contract=off
BEDROCK_TARGET := --target=aarch64-linux-gnu
# A function or a variable of a cell's object in a section of its own, so
# that the link (APP_LD, --gc-sections) drops each one nothing reached from
# _start refers to: a binary holds the part of the runtime it uses, not
# every object whole (docs/measurements/gc-sections.md).
CELL_FLAGS := $(CELL_TARGET) $(COMMON) -ffunction-sections -fdata-sections
BEDROCK_FLAGS := $(BEDROCK_TARGET) $(COMMON)
# Keep ASan and UBSan for the native C tests. The frequently launched G
# compiler uses trapping UBSan so each launch needs only the system runtime.
HOST_COMMON := -std=c11 -O1 -g -Wall -Wextra -Werror -I.
HOST_FLAGS := $(HOST_COMMON) -fsanitize=address,undefined -fno-sanitize-recover=all

# compile: the recipe of every object, $(1) its flags.
define compile
@echo "cc $<"
@mkdir -p $(@D)
@$(CC) $(1) -MMD -MP -c $< -o $@
endef

# ---- the whole build -----------------------------------------------------
# The formatter rewrites sources, so the C one is not a node of the graph: it
# runs to its end before the make that reads the sources' times starts. The
# .g one needs the compiler of the app language, so it is a node of that
# make, format-g: after _build/lang, before the rules that read a .g
# file, and beside everything else, which waits for neither. Those rules
# have read the times of their .g sources by then: a source that format-g
# rewrote after its C was made, by a build that formats nothing, has lang
# run again by the next build, which finds the same C. Run when clang-format
# is there and the source is managed by git (.git as any file, not just a
# directory, to support worktrees). CI always checks formatting without
# writing sources. `make build` formats nothing: FORMAT_G is empty in it.
ifeq ($(CI),true)
FORMAT := true
FORMAT_FLAGS := --dry-run
else
FORMAT := [ -e .git ] && command -v clang-format >/dev/null
endif

.PHONY: all full build test test-host test-programs format-g clean
all full:
	@if $(FORMAT); then echo "format .c .h"; NO_GLANG_FMT=1 bash tools/format.sh $(FORMAT_FLAGS); fi
	@$(MAKE) --no-print-directory build $(if $(filter full,$@),test-programs test-host) FORMAT_G=format-g

format-g: _build/lang
	@if $(FORMAT); then echo "format .g"; NO_CLANG_FMT=1 bash tools/format.sh $(FORMAT_FLAGS); fi

clean:
ifneq ($(MACOS),)
	@set -eu; for dir in _build/linux/src _build/linux-build/src _build/linux-virt/src _build/linux-firecracker/src _build/linux-pi5/src; do \
	  [ -d "$$dir" ] || continue; \
	  device=$$(/usr/bin/stat -f %d "$$dir"); \
	  parent_device=$$(/usr/bin/stat -f %d "$${dir%/*}"); \
	  if [ "$$device" != "$$parent_device" ]; then \
	    /usr/sbin/diskutil eject "$$dir"; \
	  fi; \
	done
endif
	rm -rf _build || trash _build

# ---- the app language ----------------------------------------------------
# lang/ is a Mac tool on the host's libc (docs/lang_plan.md 1). Its
# tests are among test-host's. They compile the C of every clean program with the cell
# flags, which they take from CELL_CC, against the runtime's headers.
# lib/sha256.c, the two hashes' (lang/hash.c), is on the SHA-256
# instructions, as in the store's tests below; lib/kv.c and lib/kvt.c are
# the source graph's store (lang/graph.c); lib/schema.c is a persistent
# root's schema, whose layout the emitter holds to C's (lang/croot.c);
# lib/civil.c is a day as a date, for the source graph's log.
LANG_LIB := lib/sha256.c lib/kv.c lib/kv_memory.c lib/kvt.c lib/schema.c lib/civil.c
LANG_LIB_H := lib/sha256.h lib/kv.h lib/kvt.h lib/schema.h lib/civil.h
# lang/crtbedrock/ is the generated runtime's C toward Bedrock, plain source that
# lang/crtbedrock.c reads with #embed and writes into a program's C: read when
# the compiler is built and compiled with each program, never here. So it
# is a prerequisite of whatever compiles lang/crtbedrock.c and no source of it
# (LANG_C). The cell's objects of lang (SOURCE_OBJS) learn of it from the
# compiler's dependency file.
LANG_EMBEDS := $(sort $(wildcard lang/crtbedrock/*.c))
LANG_SOURCES := $(sort $(wildcard lang/*.c)) $(LANG_LIB) $(wildcard lang/*.h) $(LANG_LIB_H) $(LANG_EMBEDS)
LANG_C = $(filter-out $(LANG_EMBEDS),$(filter %.c,$^))
_build/lang: $(LANG_SOURCES) Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_COMMON) -fsanitize=undefined -fsanitize-trap=undefined -march=armv8.2-a+crypto $(LANG_C) -o $@

# Host-only census for docs/measurements/background-compilation.md.
_build/measure-preparation: tools/measure-preparation.c $(filter-out lang/main.c,$(LANG_SOURCES)) Makefile
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_COMMON) -fsanitize=undefined -fsanitize-trap=undefined -march=armv8.2-a+crypto $(LANG_C) -o $@

# Host-only replay of the refactoring trial against the pinned planner.
_build/refactor: tools/refactor.c lang/test/edit_test.c $(filter-out lang/main.c,$(LANG_SOURCES)) Makefile
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) -march=armv8.2-a+crypto $(filter-out lang/test/edit_test.c,$(LANG_C)) -o $@

# Standalone compiler tests load the prelude, the device bindings and
# std.atomic.
G_BINDINGS := src/prelude.g src/std/atomic.g src/std/mailbox.g src/std/display.g src/std/input.g src/std/instance.g src/std/clipboard/device.g
$(B)/lang.ok: _build/lang lang/test.sh tests/sourceof.py $(shell find lang/test \( -type f -o -type d \) -not -path '*[ %]*') $(G_BINDINGS) \
    $(wildcard cell/*.h lib/*.h) Makefile | $(FORMAT_G)
	@echo "test _build/lang"
	@HOST_CC="$(HOST_CC)" CELL_CC="$(APP_CC)" lang/test.sh
	@python3 tests/sourceof.py
	@touch $@

# The source graph's model test (lang/test/graph_test.c, docs/source_plan.md
# L3c): the graph without lang's command line, under ASan and UBSan like
# the store's tests below, on two stores in memory.
GRAPH_TEST := $(filter-out lang/main.c lang/cmdgraph.c,$(sort $(wildcard lang/*.c))) lang/test/graph_test.c lang/test/edit_test.c $(LANG_LIB)
$(B)/graphtest: $(GRAPH_TEST) $(wildcard lang/*.h) $(LANG_LIB_H) $(LANG_EMBEDS) Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) -march=armv8.2-a+crypto $(LANG_C) -o $@

$(B)/graphtest.ok: $(B)/graphtest lang/test/source-pack-v2.hex lang/test/build_persist_shapes.g lang/test/comments.g \
    $(G_BINDINGS)
	@echo "test $<"
	@$<
	@touch $@

# The decimal numbers' test (lang/test/num_test.c): lang/num.c, which reads
# a decimal literal and writes a float constant's C by its own code,
# against the host's strtod, "%.17g" and fmod, under ASan and UBSan.
$(B)/numtest: lang/num.c lang/test/num_test.c lang/num.h Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) $(filter %.c,$^) -o $@

$(B)/numtest.ok: $(B)/numtest
	@echo "test $<"
	@$<
	@touch $@

# ---- the key-value store's tests -----------------------------------------
# lib/ is freestanding and compiles for the host too: the model tests of the
# store (docs/kv.md 6), the tree over it (docs/kvt.md 6), the sync
# between two trees (docs/kvts.md 6) and the walk over a persistent root's
# schema (docs/store.md) run under ASan and UBSan. The tests are under lib/test/,
# out of what is built into the cell runtime. The tree's hash is built for
# the host's own SHA-2 instructions.
LIB_TESTS := $(B)/kvtest $(B)/kvttest $(B)/kvtstest $(B)/schematest
LIB_TESTS_OK := $(LIB_TESTS:%=%.ok)

$(B)/kvtest: lib/kv.c lib/kv_memory.c lib/test/kv_test.c
$(B)/kvttest: lib/kv.c lib/kv_memory.c lib/kvt.c lib/sha256.c lib/test/kvt_test.c
$(B)/kvtstest: lib/kv.c lib/kv_memory.c lib/kvt.c lib/kvts.c lib/sha256.c lib/test/kvts_test.c
$(B)/schematest: lib/schema.c lib/test/schema_test.c
$(B)/kvttest $(B)/kvtstest: HOST_FLAGS += -march=armv8.2-a+crypto
$(LIB_TESTS): $(wildcard lib/*.h) Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) $(filter %.c,$^) -o $@

$(LIB_TESTS_OK): %.ok: %
	@echo "test $<"
	@$<
	@touch $@

# ---- the object store's test ---------------------------------------------
# lib/ostore.c is the store of format version 7 (lib/ostore.h), which Bedrock
# keeps its store with (bedrock/store.c embeds it). Its model test runs under
# ASan and UBSan with the host tests.
$(B)/storeverify: tools/verify-store.c lib/ostore.c lib/sha256.c lib/ostore.h lib/ostore_private.h lib/sha256.h Makefile
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) -march=armv8.2-a+crypto $(filter %.c,$^) -o $@

$(B)/ostoretest: lib/ostore.c lib/sha256.c lib/test/ostore_test.c lib/ostore.h lib/ostore_private.h lib/sha256.h Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) -march=armv8.2-a+crypto $(filter %.c,$^) -o $@

# The storage world of the simulator (docs/sim.md): the same core and
# Bedrock's own device loops over a drive with pending and durable writes.
$(B)/simstore: tests/sim/storage.c bedrock/store_device.c lib/ostore.c lib/sha256.c tests/sim/linux.h $(wildcard bedrock/*.h) cell/sys.h lib/ostore.h lib/ostore_private.h lib/sha256.h Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) -march=armv8.2-a+crypto -include tests/sim/linux.h $(filter %.c,$^) -o $@

$(B)/simstore.ok: $(B)/simstore tools/sim.py tests/sim.py $(wildcard tests/sim/storage*.sim)
	@echo "test $<"
	@python3 tests/sim.py storage
	@touch $@

# Replicas of one project (docs/sim.md). The filesystem and its test program
# are compiled for this Mac from the C that the compiler gives for a cell.
# Channels that could leave the cell are the cell's own here and still carry
# memory, Mach-O has no section for the binary's flags, and the C is built
# again only if it changed.
#
# replicas-small has room for little, so that a scenario of some operations comes
# to every limit of a project. It is compiled from a copy with other constants.
#
# The two checks take half an hour of CPU, in processes that make does not count.
# Worktrees often have the same explorers, so what passed in another tree is not
# run again (tools/check-once.py). It is built without -g, whose paths would
# make each tree's different.
REPLICAS := $(B)/replicas $(B)/replicas-small
REPLICA_STAMPS := $(REPLICAS:$(B)/%=$(B)/obj/%.c.stamp)
$(B)/obj/replicas-small.c.stamp: REPLICA_LIMITS := GENERATIONS=48 FILES=9 WITNESSES=28
REPLICA_CC = $(HOST_CC) -std=gnu11 -I. -march=armv8.2-a+crypto
$(REPLICA_STAMPS): $(B)/obj/%.c.stamp: tests/sim/replica.g _build/lang Makefile | $(FORMAT_G)
	@mkdir -p $(@D) $(B)/replica-src/$*/tests
	@for path in prelude.g std std.g sys.g $(if $(REPLICA_LIMITS),,sys); do \
		ln -sfn "$(CURDIR)/src/$$path" $(B)/replica-src/$*/ || exit 1; done
	@ln -sfn "$(CURDIR)/$<" $(B)/replica-src/$*/tests/replica.g
	@$(if $(REPLICA_LIMITS),cp -RL src/sys $(B)/replica-src/$*/)
	@for limit in $(REPLICA_LIMITS); do \
		line="^const $${limit%=*} int = "; file=$$(grep -rl "$$line" src/sys/fs.g src/sys/fs) || { echo "sys.fs has no $${limit%=*}"; exit 1; }; \
		sed "s/$$line.*/const $${limit%=*} int = $${limit#*=}/" $$file > $(B)/replica-src/$*/$${file#src/} || exit 1; done
	@_build/lang build $(B)/replica-src/$* tests.replica.main > $(@D)/$*.cell.c
	@sed -e 's/^\(G_RT int64_t g_chan_new(.*int bedrock) {\)$$/\1 bedrock = 0;/' \
		-e '/d->kind != G_K_W && d->kind != G_K_R)$$/{n;s/goto refuse;/continue;/;}' $(@D)/$*.cell.c > $(@D)/$*.tmp
	@grep -q 'int bedrock) { bedrock = 0;$$' $(@D)/$*.tmp
	@grep -A1 'd->kind != G_K_W && d->kind != G_K_R)$$' $(@D)/$*.tmp | grep -q 'continue;'
	@if cmp -s $(@D)/$*.tmp $(@D)/$*.c; then rm $(@D)/$*.tmp; else mv $(@D)/$*.tmp $(@D)/$*.c; fi
	@touch $@
$(REPLICA_STAMPS:.stamp=): %: %.stamp ;

$(REPLICAS:$(B)/%=$(B)/obj/%.o): %.o: %.c $(wildcard cell/*.h lib/*.h) Makefile
	@echo "cc $<"
	@$(REPLICA_CC) -O0 -w '-Dsection(x)=' -c $< -o $@

$(REPLICAS): $(B)/%: $(B)/obj/%.o tests/sim/replicas.c tests/sim/replica_cell.c tests/sim/replicas.h lib/sha256.c lib/aes.c $(wildcard cell/*.h lib/*.h) Makefile
	@echo "build $@"
	@$(REPLICA_CC) -O2 -D_FORTIFY_SOURCE=0 -Wall -Wextra -Werror -Wl,-dead_strip $(filter %.c %.o,$^) -o $@

$(B)/replicas.ok: $(wildcard tests/sim/replicas/*.txt)
$(B)/replicas-small.ok: $(wildcard tests/sim/replicas/small/*.txt)
$(REPLICAS:=.ok): %.ok: % tools/check-once.py tools/program_cache.py
	@echo "test $<"
	@python3 -B tools/check-once.py $< check $(filter %.txt,$^) > $<.log || { cat $<.log; exit 1; }
	@python3 -B tools/check-once.py $< explore 1 1250 > $<.log || { cat $<.log; exit 1; }
	@touch $@

$(B)/ostoretest.ok: $(B)/ostoretest
	@echo "test $<"
	@$<
	@touch $@

# ---- cell runtime --------------------------------------------------------
# The runtime is built with -mgeneral-regs-only (no FP/SIMD in the runtime,
# AGENTS.md section 5); apps are not, they may use SIMD. lib/ is code built
# into more than one program (docs/m4.md 3): the runtime takes the content
# address and the key-value store, built for the apps' side with the apps'
# flags, since the hash uses the vector registers, which the exception path
# never calls; cell/kv.c is the store's embedder (docs/kv.md 5).
CELL_C_OBJS := $(patsubst cell/%.c,$(B)/obj/cell/%.o,$(sort $(wildcard cell/*.c)))
CELL_S_OBJS := $(patsubst cell/%.S,$(B)/obj/cell/%.o,$(sort $(wildcard cell/*.S)))
CELL_LIB_OBJS := $(patsubst %,$(B)/obj/cell-lib/%.o,sha256 aes kv kvt kvts schema civil)
CELL_OBJS := $(CELL_C_OBJS) $(CELL_S_OBJS) $(CELL_LIB_OBJS)

$(CELL_C_OBJS): $(B)/obj/cell/%.o: cell/%.c Makefile
	$(call compile,$(CELL_FLAGS) -mgeneral-regs-only)
$(CELL_S_OBJS): $(B)/obj/cell/%.o: cell/%.S Makefile
	$(call compile,$(CELL_FLAGS) -mgeneral-regs-only)
# The binary's ISA word (cell/start.S), for start.o alone.
CELL_ISA_FLAG := -DCELL_ISA=$(CELL_ISA)

# The same target image supplies the addresses in every start.o and the
# executable bytes in Bedrock. Keep its ELF for symbolizing faults.
RUNTIME := $(B)/cell-runtime
$(RUNTIME).o: cell/runtime/mem.c Makefile
	$(call compile,$(CELL_FLAGS) -mgeneral-regs-only)
-include $(RUNTIME).d
$(RUNTIME).ld: cell/runtime/runtime.ld.S cell/sys.h Makefile
	@mkdir -p $(@D)
	@$(CC) $(CELL_TARGET) -I. -E -P $< -o $@
$(RUNTIME).elf: $(RUNTIME).o $(RUNTIME).ld
	@$(CC) $(CELL_TARGET) -nostdlib $(CELL_LINKER) -T $(RUNTIME).ld $< -o $@
$(RUNTIME).bin: $(RUNTIME).elf
	@$(OBJCOPY) -O binary $< $@
# The one-app build compares this header's time to Bedrock and
# image. A relink with identical code and exports keeps them current.
$(RUNTIME).h: $(RUNTIME).bin $(RUNTIME).elf tools/cell-runtime.py Makefile
	@python3 tools/cell-runtime.py $(NM) $(CELL_ISA) $(RUNTIME).elf $< > $@.tmp
	@if cmp -s $@.tmp $@; then rm $@.tmp; else mv $@.tmp $@; fi
$(B)/obj/cell/start.o: $(RUNTIME).h
$(B)/obj/cell/start.o: private CELL_FLAGS += $(CELL_ISA_FLAG) -I$(B)
$(B)/obj/bedrock/task.o: $(RUNTIME).h
$(B)/obj/bedrock/task.o: private BEDROCK_FLAGS += -I$(B)

$(CELL_LIB_OBJS): $(B)/obj/cell-lib/%.o: lib/%.c Makefile
	$(call compile,$(CELL_FLAGS))

# The runtime's 128-bit division (cell/div.c) on the host, under ASan and
# UBSan: an app's loop count seldom has operands wider than 64 bits, and
# this test is what runs the wider path. cell/cell.h, which div.c includes,
# includes headers of cell/ and lib/.
$(B)/divtest: cell/div.c cell/test/div_test.c $(wildcard cell/*.h lib/*.h) Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) $(filter %.c,$^) -o $@

# The table that the native scheduler keeps its tasks and channels in
# (lang/native/table.h) on the host, under ASan and UBSan, against a model.
$(B)/tabletest: lang/native/test/table_test.c lang/native/table.h $(wildcard cell/*.h lib/*.h) Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) $(filter %.c,$^) -o $@

# The native scheduler on the host, where random programs meet a model of
# Bedrock. Its tasks run on stacks of their own, which ASan does not follow.
$(B)/corotest: lang/native/test/coro_test.c lang/native/coro.c lang/native/table.h $(wildcard cell/*.h lang/*.h lib/*.h) Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) -mllvm -asan-stack=0 $< -o $@

# The readers of a blob catalog and a blob table (cell/assets.h,
# cell/system_assets.h, cell/assets.c) on the host, under ASan and UBSan:
# every G program with a blob reads one at its start.
$(B)/assetstest: lib/sha256.c cell/assets.c cell/test/assets_test.c $(wildcard cell/*.h lib/*.h) Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) -march=armv8.2-a+crypto $(filter %.c,$^) -o $@

$(B)/divtest.ok $(B)/tabletest.ok $(B)/corotest.ok $(B)/assetstest.ok: %.ok: %
	@echo "test $<"
	@$<
	@touch $@

# ---- apps ----------------------------------------------------------------
# C cells and tests keep their source path under _build. Every G namespace
# that defines main builds its own .g.bin alongside the rest of the image.
C_APPS := $(patsubst %.c,%,$(sort $(wildcard apps/*.c tests/*.c)))
# The visible C leaves follow this build's target, including when switching
# back to already-built binaries. Keep the stamp stable on an unchanged build.
.PHONY: check-c-entries
$(B)/c-entries.ok: $(C_APPS:%=$(B)/%.bin) tools/c-entries.py check-c-entries
	@python3 tools/c-entries.py $@ $(filter %.bin,$^)

# Only the native inputs to sys.garden.main follow the build target.
# Recheck even when switching back to an older, already built target.
src/sys/platform.g: $(B)/bedrock $(B)/apps/source.bin tools/platform-inputs.py check-c-entries
	@python3 tools/platform-inputs.py $@ $(wordlist 1,2,$^)

# The compiler discovers main functions in unformatted source too. GNU make
# remakes this include before it selects the binaries for an image or program.
SRC_TREE := $(shell find -L src -path 'src/c' -prune -o -name '.*' -prune -o \( -type f -o -type d \) -not -path '*[ %]*' -print)
SRC_TREE := $(sort $(SRC_TREE) src/sys/platform.g)
# The replica explorer's rule comes before this list. The filesystem doesn't
# reach platform.g, which would build an image first.
$(REPLICA_STAMPS): $(filter-out src/sys/platform.g,$(filter src/prelude.g src/std% src/sys%,$(SRC_TREE)))
# Publish the graph before parallel host tests snapshot src/. Keep the
# standalone app.env repair independent of all application binaries.
ifneq ($(filter build pi5-display pi5-kms test test-host test-programs $(B)/src.ok $(B)/roundtrip.ok $(B)/build-grants test-compiler-parity quic-vectors quic-conformance quic-echo web-compiler guest-compiler guest-frozen guest-reordered $(B)/initramfs.cpio $(B)/offline-network.cpio $(B)/garden.cpio $(B)/garden-compiler.cpio $(B)/resource-programs $(B)/resource-programs-compiler $(B)/src.programs $(B)/tests.programs %.g.bin,$(MAKECMDGOALS)),)
include $(B)/programs.mk
endif
$(B)/programs.mk: _build/lang tools/build-app.sh $(SRC_TREE) | $(B)/c-entries.ok
	@tools/build-app.sh --list _build/lang src > $@.list
	@awk '{ print ($$2 ~ /^tests\// ? "TEST" : "SRC") "_PROGRAMS += " $$1 "=" $$2 }' $@.list > $@.tmp
	@mv $@.tmp $@

include tests/quic/native.mk
include tests/compiler/export.mk
# Native storage fixtures run against the production modules in their own source tree.
STORE_FIXTURES := $(wildcard tests/fixtures/ap-store/*.g tests/fixtures/fs-store/*.g)
STORE_FIXTURE_HELPERS := $(addprefix src/tests/,blobs.g fs_client.g fs_wrap.g mldsa.g vault.g) tests/fixtures/fs-store/fs_closed_groups
STORE_FIXTURE_INPUTS := $(STORE_FIXTURE_HELPERS) tests/fixtures/fs-store/fs_closed_groups/receipt.g
STORE_FIXTURE_APPS := $(addprefix tests/,$(notdir $(STORE_FIXTURES))) tests/fs_closed_groups/receipt.g
STORE_FIXTURE_TREE := $(B)/store-fixture-src
$(STORE_FIXTURE_TREE)/.ready: Makefile tests/fixtures/ap-store tests/fixtures/fs-store $(STORE_FIXTURES) $(STORE_FIXTURE_INPUTS)
	@rm -rf $(@D)/tests && mkdir -p $(@D)/tests
	@for path in prelude.g sketch sketch.g std std.g sys sys.g; do ln -sfn "$(CURDIR)/src/$$path" $(@D)/; done
	@for path in $(STORE_FIXTURES) $(STORE_FIXTURE_HELPERS); do ln -sfn "$(CURDIR)/$$path" $(@D)/tests/; done
	@touch $@
STORE_PROGRAMS := $(foreach a,$(filter-out tests/blob_worker,$(STORE_FIXTURE_APPS:.g=)),$(subst /,.,$a).main=$a.g.bin)
CLOCK_PROGRAMS := tests.blob_worker.main=tests/blob_worker.g.bin

ifeq ($(TARGET),web)
GRADIENT_FIXTURE := tests/fixtures/source-resource
GRADIENT_PROGRAMS := gradient.main=tests/gpu_gradient.g.bin
endif
# Each program is <root>=<its binary under $(B)>.
G_BINS = $(foreach p,$1,$(B)/$(lastword $(subst =, ,$p)))
SRC_BINS := $(call G_BINS,$(SRC_PROGRAMS))
TEST_BINS := $(call G_BINS,$(TEST_PROGRAMS))
QUIC_BINS := $(call G_BINS,$(QUIC_PROGRAMS))
STORE_BINS := $(call G_BINS,$(STORE_PROGRAMS))
CLOCK_BINS := $(call G_BINS,$(CLOCK_PROGRAMS))
GRADIENT_BINS := $(call G_BINS,$(GRADIENT_PROGRAMS))
APP_BINS := $(C_APPS:%=$(B)/%.bin) $(SRC_BINS) $(TEST_BINS) $(QUIC_BINS) $(STORE_BINS) $(CLOCK_BINS) $(GRADIENT_BINS)
APPS := $(patsubst $(B)/%.bin,%,$(APP_BINS))

# What a C cell is made with, each a variable that the rules below use and
# that tools/build-app.sh reads from the record further down, so that the
# two build one binary: the compiler of the app language and the root of the
# source tree it is given; the C compiler with an app's flags, which is
# `compile` with CELL_FLAGS; the link up to the objects, the runtime's
# first and the app's last, which keeps what _start reaches and drops the
# rest; the two tools after the link; and where _start must be, the first
# byte of the binary (docs/project.md: entry = CELL_RAM_IPA).
APP_LANG := _build/lang
APP_SRC := src
APP_CC := $(CC) $(CELL_FLAGS)
APP_LD := $(CC) $(CELL_TARGET) -nostdlib $(CELL_LINKER) -Wl,--gc-sections -T cell/cell.ld
APP_OBJS := $(CELL_OBJS)
# A development pair for garden push. Keep the boot SDK, installed app
# paths and build manifest unchanged. Use the ordinary cell targets
# and flags, substituting only the entry object at the final app link.
RUNTIME_SRC ?= cell/runtime/mem.c
# What builds every G program. The compiler runs in a VM of its own. Its
# binary dates the programs. The rest of the VM is made again whenever the
# app bundle is signed and only has to be there.
BUILD_G := python3 -B tools/programs.py
G_VM := _build/native/seed/seed.ok
G_TOOLS := tools/programs.py tools/program_cache.py tools/native-build.py $(APP_LANG) _build/native/seed/batch.bin $(B)/native/guest/sdk.o
.PHONY: runtime-app
runtime-app: $(RUNTIME).ld $(filter-out $(B)/obj/cell/start.o,$(APP_OBJS)) $(G_TOOLS) | $(G_VM)
	@set -eu; test -n "$(APP)" || { echo "set APP to a G main or C source" >&2; exit 1; }; \
	d=$$(mktemp -d $(B)/runtime-app.XXXXXX); \
	$(CC) $(CELL_FLAGS) -mgeneral-regs-only -c "$(RUNTIME_SRC)" -o $$d/runtime.o; \
	$(CC) $(CELL_TARGET) -nostdlib $(CELL_LINKER) -T $(RUNTIME).ld $$d/runtime.o -o $$d/runtime.elf; \
	$(OBJCOPY) -O binary $$d/runtime.elf $$d/code; \
	python3 tools/cell-runtime.py $(NM) $(CELL_ISA) $$d/runtime.elf $$d/code $$d/runtime.bin > $$d/cell-runtime.h; \
	$(CC) $(CELL_FLAGS) -mgeneral-regs-only $(CELL_ISA_FLAG) -I$$d -c cell/start.S -o $$d/start.o; \
	case "$(APP)" in \
	  *.main) mkdir -p $$d/native/guest $$d/native/linker; \
	    cp $(B)/native/target.bin $$d/native/; cp $(GUEST)/sdk $$d/native/guest/; \
	    cp $$d/runtime.bin $$d/native/linker/; \
	    $(BUILD_G) --build $$d --inputs $$d/native --tree $(APP_SRC) "$(APP)=app.bin" >&2;; \
	  *.c) $(APP_CC) -c "$(APP)" -o $$d/app.o; \
	    $(APP_LD) $(subst $(B)/obj/cell/start.o,$$d/start.o,$(APP_OBJS)) $$d/app.o -o $$d/app.elf; \
	    $(OBJCOPY) -O binary $$d/app.elf $$d/app.bin;; \
	  *) echo "APP must name a G main or C source" >&2; exit 1;; \
	esac; \
	echo $$d

APP_NM := $(NM)
APP_OBJCOPY := $(OBJCOPY)
APP_START := 0000000040000000
# What the script refuses to run after a change of: this file, the sources
# of the runtime and the compiler, and the G files that declare the
# runtime's. It also refuses after a change of one of
# SYSTEM_ASSETS, until make has built the image with its catalog again.
APP_WATCH := Makefile tools/app-backend.c tools/cell-runtime.py cell lib lang $(G_BINDINGS)
APP_BACKEND := $(B)/app-backend
APP_RECORD := APP_BACKEND APP_LANG APP_SRC APP_CC APP_LD APP_OBJS APP_NM APP_OBJCOPY APP_START APP_WATCH SYSTEM_ASSETS
# When this make began, for the record to say: a source saved while the
# build runs, after its object was made, is older than the record and
# newer than this.
ifneq ($(MAKECMDGOALS),repack-web)
APP_BEGAN := $(shell mkdir -p $(B) && touch $(B)/app.began)
endif

$(C_APPS:%=$(B)/obj/%.o): $(B)/obj/%.o: %.c Makefile
	$(call compile,$(CELL_FLAGS))

# A program is its root and what the root reaches, and what a name reaches
# depends on every namespace from its own out to the root: a file added
# anywhere on the way can change it. So the programs of a tree wait for the
# whole tree, every file and every directory. tools/programs.py asks lang
# what each program now is and compiles the ones that changed in one VM. A
# binary that did not change keeps its time, so only what it is in is made
# again. What make cannot take as a prerequisite is left out: a path with a
# space, which it reads as two, or a "%", which a pattern replaces, and a
# link to nothing, an editor's lock file. No namespace's file is any of
# them (the compiler refuses the first two by name), and the directory,
# which is listed, changes with each.
# A file missing from a pair runs the step again. The stamp takes the time
# the step began: a source saved while the VM compiles is newer than it.
MISSING = $(if $(filter-out $(wildcard $1 $(1:.bin=.deps)),$1 $(1:.bin=.deps)),missing-programs)
.PHONY: missing-programs
$(B)/%.programs: | $(G_VM) $(FORMAT_G)
	@rm -f $@ && touch $@.began
	@$(BUILD_G) --build $(B) --tree $(G_TREE) $(G_FLAGS) $(G_PROGRAMS)
	@mv $@.began $@

# The tests are a group of their own: the default build makes none of them.
$(B)/src.programs $(B)/tests.programs: private G_TREE := src
$(B)/src.programs: private G_PROGRAMS := $(SRC_PROGRAMS)
$(B)/tests.programs: private G_PROGRAMS := $(TEST_PROGRAMS)
$(B)/src.programs: $(SRC_TREE) $(G_TOOLS) $(call MISSING,$(SRC_BINS))
$(B)/tests.programs: $(SRC_TREE) $(G_TOOLS) $(call MISSING,$(TEST_BINS))
$(SRC_BINS): $(B)/src.programs ;
$(TEST_BINS): $(B)/tests.programs ;

$(B)/quic.programs: private G_TREE := $(QUIC_VECTOR_TREE)
$(B)/quic.programs: private G_PROGRAMS := $(QUIC_PROGRAMS)
$(B)/quic.programs: $(QUIC_VECTOR_TREE)/.ready $(wildcard tests/quic/vectors/*.g) $(SRC_TREE) $(G_TOOLS) $(call MISSING,$(QUIC_BINS))
$(QUIC_BINS): $(B)/quic.programs ;

$(B)/store.programs: private G_TREE := $(STORE_FIXTURE_TREE)
$(B)/store.programs: private G_PROGRAMS := $(STORE_PROGRAMS)
$(B)/store.programs: $(STORE_FIXTURE_TREE)/.ready $(SRC_TREE) $(G_TOOLS) $(call MISSING,$(STORE_BINS))
$(STORE_BINS): $(B)/store.programs ;

# The same runtime with a clock that stands still in front of its hcall.
CLOCK := $(B)/native/clock
$(CLOCK)/guest/sdk: tests/blob/clock.c $(B)/native/guest/sdk.o tools/native-sdk.py Makefile | $(B)/app.env
	@mkdir -p $(CLOCK)
	@$(APP_CC) -c $< -o $(CLOCK)/clock.o
	@python3 -B tools/native-sdk.py --wrap hcall $(B)/native $(CLOCK) $(CLOCK)/clock.o
$(B)/clock.programs: private G_TREE := $(STORE_FIXTURE_TREE)
$(B)/clock.programs: private G_FLAGS := --inputs $(CLOCK)
$(B)/clock.programs: private G_PROGRAMS := $(CLOCK_PROGRAMS)
$(B)/clock.programs: $(STORE_FIXTURE_TREE)/.ready $(CLOCK)/guest/sdk $(SRC_TREE) $(G_TOOLS) $(call MISSING,$(CLOCK_BINS))
$(CLOCK_BINS): $(B)/clock.programs ;

ifeq ($(TARGET),web)
# Compile the same entry as the SDK fixture, whose blob is this shader. The
# browser boots without a source service, so its image also supplies it.
GRADIENT_TREE := $(B)/gradient-src
GRADIENT_SHADER := $(GRADIENT_FIXTURE)/shaders/day.wgsl
$(GRADIENT_TREE)/gradient.g: $(GRADIENT_FIXTURE)/gradient.g $(GRADIENT_SHADER) $(GRADIENT_FIXTURE)/slots.txt Makefile _build/lang
	@mkdir -p $(@D)
	@for path in prelude.g sketch sketch.g std std.g sys sys.g tests; do ln -sfn "$(CURDIR)/src/$$path" $(@D)/; done
	@cp $< $@
	@printf '0 %s\n' "$$(_build/lang blob $(GRADIENT_SHADER))" | cmp - $(GRADIENT_FIXTURE)/slots.txt
	@_build/lang assets $(@D) gradient.main | cmp - $(GRADIENT_FIXTURE)/slots.txt
$(B)/gradient.programs: private G_TREE := $(GRADIENT_TREE)
$(B)/gradient.programs: private G_PROGRAMS := $(GRADIENT_PROGRAMS)
$(B)/gradient.programs: $(GRADIENT_TREE)/gradient.g $(SRC_TREE) $(G_TOOLS) $(call MISSING,$(GRADIENT_BINS))
$(GRADIENT_BINS): $(B)/gradient.programs ;
endif

# Qualify the whole source tree for release, including definitions no
# program reaches. Build the binaries first for program-specific diagnostics.
$(B)/src.ok: $(B)/c-entries.ok $(SRC_TREE) $(APP_LANG) | $(FORMAT_G)
	@echo "lang check $(APP_SRC)"
	@$(APP_LANG) check $(APP_SRC)
	@touch $@

# Acceptance 1 of docs/source.md 12, the mirror's round trip (lang/roundtrip.sh):
# src/ imported into an empty graph, exported byte for byte, and the export
# imported into a second empty graph for the same root.
$(B)/roundtrip.ok: $(B)/c-entries.ok $(SRC_TREE) $(APP_LANG) lang/roundtrip.sh | $(FORMAT_G)
	@echo "test the graph's round trip of $(APP_SRC)"
	@lang/roundtrip.sh $(APP_SRC)
	@touch $@

$(C_APPS:%=$(B)/elf_app/%.elf): $(B)/elf_app/%.elf: $(B)/obj/%.o $(APP_OBJS) cell/cell.ld
	@echo "link $@"
	@mkdir -p $(@D)
	@$(APP_LD) $(APP_OBJS) $< $(APP_MORE) -o $@
	@start="$$($(APP_NM) $@ | awk '$$3 == "_start" { print $$1 }')"; \
	if [ "$$start" != "$(APP_START)" ]; then \
	  echo "Makefile: $@: _start is at 0x$$start, not 0x$(APP_START)" >&2; \
	  exit 1; \
	fi

include tests/quic/echo.mk

# ---- the source cell ------------------------------------------------------
# apps/source (docs/source.md 6) links more than the
# runtime: lang's library, the compiler and the source graph, built for a
# cell with an app's flags, and lang/cell/libc.c, the few functions of a C
# library they call, whose headers stand in for a system's. lang/main.c,
# lang/cmdgraph.c, lang/dir.c and lang/mirror.c are the Mac's command line
# and file system, and are not among them. tools/build-app.sh does not
# build it: make does, as it builds init.
SOURCE_LANG := $(filter-out lang/main.c lang/cmdgraph.c lang/dir.c lang/mirror.c,$(sort $(wildcard lang/*.c)))
SOURCE_OBJS := $(SOURCE_LANG:lang/%.c=$(B)/obj/cell-lang/%.o) $(B)/obj/cell-lang/libc.o
SOURCE_INCLUDE := -Ilang/cell/libc

$(SOURCE_LANG:lang/%.c=$(B)/obj/cell-lang/%.o): $(B)/obj/cell-lang/%.o: lang/%.c Makefile
	$(call compile,$(CELL_FLAGS) $(SOURCE_INCLUDE))
$(B)/obj/cell-lang/libc.o: lang/cell/libc.c Makefile
	$(call compile,$(CELL_FLAGS) $(SOURCE_INCLUDE))
$(B)/obj/apps/source.o: CELL_FLAGS += $(SOURCE_INCLUDE)
include lang/native/native.mk
$(B)/elf_app/apps/source.elf: $(SOURCE_OBJS) $(GUEST)/sdk.o
$(B)/elf_app/apps/source.elf: APP_MORE := $(SOURCE_OBJS) $(GUEST)/sdk.o

$(C_APPS:%=$(B)/%.bin): $(B)/%.bin: $(B)/elf_app/%.elf
	@echo "objcopy $@"
	@mkdir -p $(@D)
	@$(APP_OBJCOPY) -O binary $< $@

# Every program the compiler's tests compiled (lang/test.sh), linked with the
# runtime as an app is: C that needs what the runtime lacks, such as the
# memmove clang calls on its own for a copy it cannot prove apart, fails
# here and not in the first app to meet it. Then the runtime whole, with
# the first of them and without --gc-sections: lld names nothing missing
# that only a section it dropped needs, so a part of the runtime no app
# uses yet fails here and not in the first app to use it. A target of its
# own, so that a change of the runtime relinks these, a second or two,
# without running the tests again. Here, after the variables its
# prerequisites name.
$(B)/lang-link.ok: $(B)/lang.ok $(APP_OBJS) cell/cell.ld
	@echo "link the programs of lang/test.sh"
	@while read -r o; do \
	  $(APP_LD) $(APP_OBJS) "$$o" -o "$${o%.o}.elf" || { \
	    echo "Makefile: $$o and the runtime do not link: lld names what is missing and who needs it" >&2; \
	    exit 1; \
	  }; \
	done < $(B)/lang-test/objects
	@o="$$(head -n 1 $(B)/lang-test/objects)"; \
	$(APP_LD) -Wl,--no-gc-sections $(APP_OBJS) "$$o" -o $(B)/lang-test/runtime-whole.elf || { \
	  echo "Makefile: the runtime, linked whole, does not link: lld names what is missing and who needs it" >&2; \
	  exit 1; \
	}
	@touch $@

# Documentation examples are checked separately from the build and app tests.
.PHONY: test-lang-docs
test-lang-docs: $(APP_LANG) $(APP_OBJS) cell/cell.ld
	@CELL_CC="$(APP_CC)" lang/test.sh --docs
	@while read -r o; do \
	    $(APP_LD) $(APP_OBJS) "$$o" -o "$${o%.o}.elf" || exit 1; \
	done < $(B)/lang-docs-test/objects

# The record tools/build-app.sh builds one app with: the variables above as
# a shell's assignments, so that no flag is written in the script. Every
# build writes it, after the compiler and the runtime's objects: it is newer
# than all of them exactly when a build got that far, and beside it _build/app.since has the time that
# build began, which every source it built from is older than. The script
# refuses to run when either does not hold: a flag changed here or a
# source of the runtime edited, also while the build ran, and no make
# since. Phony,
# because what it says can change with no prerequisite's time, when a file
# leaves cell/, and so that a make always cures the script's refusal. No
# value holds a quote.
$(B)/app-backend: tools/app-backend.c Makefile
	@mkdir -p $(@D)
	@$(HOST_CC) -std=c11 -O2 -Wall -Wextra -Werror $(if $(MACOS),-mmacosx-version-min=$(MACOS_MIN)) -I. $< -o $@

.PHONY: $(B)/app.env
$(B)/app.env: $(B)/app-backend $(G_TOOLS) $(G_VM) $(APP_OBJS)
	@{ \
	  echo "# $@: what tools/build-app.sh builds an app with. Written by make: the Makefile is the source."; \
	  $(foreach v,$(APP_RECORD),echo "$(v)='$($(v))'";) \
	} > $@.tmp
	@cp -p $(B)/app.began $(B)/app.since
	@mv $@.tmp $@

# ---- Bedrock ------------------------------------------------------------------
# Bedrock takes from lib/ what it uses: the content address and the object
# store's core. The key-value store, lib/kv.c, is the cells' and the Mac
# test's; Bedrock never reads a store a cell keeps (docs/kv.md 5).
BEDROCK_C_OBJS := $(patsubst %.c,$(B)/obj/%.o,$(sort $(wildcard bedrock/*.c) linux/dhcp.c))
BEDROCK_S_OBJS := $(patsubst %.S,$(B)/obj/%.o,$(sort $(wildcard bedrock/*.S)))
BEDROCK_OBJS := $(BEDROCK_C_OBJS) $(BEDROCK_S_OBJS) $(B)/obj/lib/sha256.o $(B)/obj/lib/ostore.o

# The core (docs/bedrock_plan.md, Track A): the files that decide, which make no
# Linux call and are compiled a second time for the Mac's tests. The seam
# is bedrock/host.h and the headers of the shell's modules the core calls, each
# named here though bedrock/bedrock.h reads some of them itself.
# Resolve calls within the core first. For each remaining symbol, ask the
# guest compiler whether its address is declared with only the seam in
# scope. And no core file reads bedrock/linux.h, whose calls are inline and
# leave no symbol to ask about.
BEDROCK_CORE := bedrock/cap.c bedrock/cell.c bedrock/program.c bedrock/mailbox.c bedrock/keymap.c bedrock/space.c bedrock/store.c lib/ostore.c lib/sha256.c
BEDROCK_SEAM := bedrock/host.h bedrock/bedrock.h bedrock/vm.h bedrock/boot.h bedrock/store.h bedrock/display.h bedrock/input.h \
    bedrock/inspect.h bedrock/port.h bedrock/udp.h bedrock/clipboard.h bedrock/time.h bedrock/print.h bedrock/mem.h bedrock/room.h
BEDROCK_CORE_OBJS := $(patsubst %.c,$(B)/obj/%.o,$(BEDROCK_CORE))

$(B)/bedrock-core.ok: $(BEDROCK_CORE_OBJS) $(BEDROCK_SEAM) Makefile
	@if grep -l 'bedrock/linux\.h' $(BEDROCK_CORE_OBJS:.o=.d); then \
	  echo "Makefile: a file of Bedrock's core reads bedrock/linux.h: its host calls go through bedrock/host.h" >&2; \
	  exit 1; \
	fi
	@$(CC) $(BEDROCK_TARGET) -nostdlib -static -fuse-ld=lld -Wl,-r $(BEDROCK_CORE_OBJS) -o $(B)/bedrock-core.o
	@$(NM) --undefined-only --just-symbol-name $(B)/bedrock-core.o > $(B)/bedrock-core.names
	@sed 's/.*/_Static_assert(sizeof(\&(&)) > 0, "host symbol");/' $(B)/bedrock-core.names > $(B)/bedrock-core.c
	@$(CC) $(BEDROCK_FLAGS) $(BEDROCK_SEAM:%=-include %) -fsyntax-only $(B)/bedrock-core.c
	@touch $@

$(B)/bedrock: $(B)/bedrock-core.ok

# The core, linked to the sequential test host under ASan and UBSan: the
# capability table alone, and the ring's ops over a model of the shell.
BEDROCK_TEST_H := $(wildcard bedrock/*.h) bedrock/test/host.h bedrock/test/stdout.h cell/sys.h cell/assets.h cell/namespace.h lib/ostore.h lib/ostore_private.h lib/sha256.h
$(B)/captest: bedrock/cap.c bedrock/test/host.c bedrock/test/cap_test.c $(BEDROCK_TEST_H) Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) $(filter %.c,$^) -o $@

$(B)/ringtest: $(BEDROCK_CORE) bedrock/stdout.c bedrock/test/host.c bedrock/test/ring_test.c $(BEDROCK_TEST_H) Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) -DBEDROCK_RING_TEST -DBEDROCK_STDOUT_TEST -pthread $(filter %.c,$^) -o $@

$(B)/printtest: bedrock/print.c bedrock/stdout.c bedrock/test/print_test.c $(BEDROCK_TEST_H) bedrock/test/print.h Makefile
	@echo "build $@"
	@$(HOST_CC_CHECK)
	@mkdir -p $(@D)
	@$(HOST_CC) $(HOST_FLAGS) -DBEDROCK_PRINT_TEST -DBEDROCK_STDOUT_TEST -pthread $(filter %.c,$^) -o $@

$(B)/captest.ok $(B)/ringtest.ok $(B)/printtest.ok: $(B)/%.ok: $(B)/%
	@echo "test $<"
	@$<
	@touch $@

# On occasion (docs/bedrock_plan.md, A5): the ring test's harness under
# libFuzzer, which Homebrew LLVM has and Apple's clang has not, for
# FUZZ_SECONDS. The corpus starts as the build's own streams, of which the
# fuzzer reads the first 4 KiB, some 300 steps, and stays in
# $(B)/fuzz/ring from run to run. A failing input is written as
# $(B)/fuzz/crash-<hash>: replay it with $(B)/ringtest <file>.
FUZZ_SECONDS ?= 300
$(B)/ringfuzz: $(BEDROCK_CORE) bedrock/stdout.c bedrock/test/host.c bedrock/test/ring_test.c $(BEDROCK_TEST_H) Makefile
	@echo "build $@"
	@mkdir -p $(@D)
	@$(CC) -std=c11 -O1 -g -Wall -Wextra -Werror -fsanitize=fuzzer,address,undefined \
	    -fno-sanitize-recover=all -DRING_FUZZ -DBEDROCK_RING_TEST -DBEDROCK_STDOUT_TEST -I. $(filter %.c,$^) -o $@ || { \
	  echo "Makefile: $(CC) built no fuzzer: libFuzzer comes with LLVM (brew install llvm)" >&2; \
	  exit 1; \
	}

.PHONY: fuzz
fuzz: $(B)/ringfuzz $(B)/ringtest
	@mkdir -p $(B)/fuzz/ring
	@$(B)/ringtest seeds $(B)/fuzz/ring
	$(B)/ringfuzz -max_len=4096 -max_total_time=$(FUZZ_SECONDS) -artifact_prefix=$(B)/fuzz/ $(B)/fuzz/ring

# A5: the first Lean rule covers the rights check inside CAP_CLONE.
# Only the proof and conformance targets need Lean.
LEAN ?= lean
.PHONY: prove conform check-lean
check-lean:
	@cd bedrock/spec && version=$$(sed 's/^leanprover\/lean4:v//' lean-toolchain) && \
	  $(LEAN) --version 2>/dev/null | grep -F "Lean (version $$version," >/dev/null || { \
	  echo "Makefile: prove and conform need Lean $$version (see bedrock/spec/lean-toolchain)" >&2; exit 1; }

prove: check-lean
	@cd bedrock/spec && $(LEAN) -DwarningAsError=true Clone.lean
	@echo "prove: CAP_CLONE attenuation and transitivity checked"

conform: check-lean $(B)/ringtest
	@$(B)/ringtest --clones $(if $(INPUT),"$(INPUT)") > $(B)/clone.trace
	@cd bedrock/spec && $(LEAN) -DwarningAsError=true --run Clone.lean < ../../$(B)/clone.trace

$(BEDROCK_C_OBJS) $(B)/obj/lib/sha256.o $(B)/obj/lib/ostore.o: $(B)/obj/%.o: %.c Makefile
	$(call compile,$(BEDROCK_FLAGS))
$(BEDROCK_S_OBJS): $(B)/obj/%.o: %.S Makefile
	$(call compile,$(BEDROCK_FLAGS))

# The offline sign-in test releases the normal DHCP client after Home opens.
$(B)/offline-network.cpio: tests/network/hold-link.c $(BEDROCK_OBJS) $(B)/initramfs.cpio
	@$(CC) $(BEDROCK_FLAGS) -nostdlib -static -fuse-ld=lld -Wl,--no-pie,--wrap=dhcp_request \
	  $< $(BEDROCK_OBJS) -o $(B)/bedrock-offline-network
	@sed 's|^file /init $(B)/bedrock |file /init $(B)/bedrock-offline-network |' $(B)/initramfs.list > $(B)/offline-network.list
	@$(B)/linux/gen_init_cpio $(B)/offline-network.list > $@

# Static, non-PIE, no interpreter. --no-pie is lld's default, spelled out
# because clang's own -no-pie trips -Wunused-command-line-argument.
# Acceptance 4: static, no undefined symbols, no interpreter.
$(B)/bedrock: $(BEDROCK_OBJS)
	@echo "link $@"
	@$(CC) $(BEDROCK_TARGET) -nostdlib -static -fuse-ld=lld -Wl,--no-pie $(BEDROCK_OBJS) -o $@
	@printf 'GRDNSV01\007\000\000\000\007\000\000\000' >> $@
	@if $(READELF) -l $@ | grep -q -E 'INTERP|DYNAMIC'; then \
	  echo "Makefile: Bedrock has an interpreter or dynamic section" >&2; \
	  exit 1; \
	fi
	@undef="$$($(NM) -u $@)"; \
	if [ -n "$$undef" ]; then \
	  echo "Makefile: Bedrock has undefined symbols:" >&2; \
	  echo "$$undef" >&2; \
	  exit 1; \
	fi

-include $(patsubst %.o,%.d,$(CELL_OBJS) $(BEDROCK_OBJS) $(APPS:%=$(B)/obj/%.o) $(SOURCE_OBJS))

# Count source lines reachable in Bedrock (docs/bedrock_plan.md, A0).
.PHONY: bedrock-reachable
bedrock-reachable: $(RUNTIME).h
	@python3 tools/bedrock-reachable.py $(patsubst $(B)/obj/%.o,%.c,$(filter-out $(BEDROCK_S_OBJS),$(BEDROCK_OBJS))) \
	    $(patsubst $(B)/obj/%.o,%.S,$(BEDROCK_S_OBJS)) -- $(CC) $(BEDROCK_FLAGS) -I$(B)

# Immutable, public blobs distributed with the system. The source cell serves
# the others from the file system's public blobs. The llm cell's shader is
# one, and so are tests.llm_tok's corpus, tests.llm_engine's prompts and q4's
# answers to them, and tests.wgpu_limits's shader, so that the tests boot
# beside the model's store, or by run.sh, without a source cell.
SYSTEM_ASSETS := src/std/text/inter.ttf src/sys/ap/amazon-root-ca-4.der \
    src/balloons.wgsl src/std/paint.wgsl src/std/paint/sdr.wgsl src/std/paint/emoji-compute.wgsl \
    src/std/paint/emoji-resolve.wgsl src/std/outline/gpu.wgsl \
    src/std/fx/shimmer.wgsl src/std/paint/backdrop.wgsl src/std/paint/blend.wgsl src/sys/ui_gallery.wgsl src/sys/ui_gallery/italic.ttf \
    src/sys/llm/qwen4.wgsl src/tests/llm_engine.ids src/tests/llm_tok/corpus.txt \
    src/tests/wgpu_limits.wgsl src/std/ui/icons.bin src/std/text/unicode/ranges.bin \
    src/std/text/unicode/cjk_scripts.bin src/std/text/unicode/decompositions.bin \
    src/std/text/unicode/spellings.bin src/std/text/unicode/compositions.bin
# Persistent source graphs from before the Garden mark name this atlas
# by content. Keep the original bytes available for launch and publication.
SYSTEM_ASSETS += tools/ui-assets/icons-71.bin
ifeq ($(TARGET),web)
SYSTEM_ASSETS += $(GRADIENT_FIXTURE)/shaders/day.wgsl
endif
# A program names each blob by its id, and init starts it only with the
# bytes of that id. So a blob constant in src/ holds the id of each file of
# the catalog in src/, or init refuses each program that names an older id
# for the file. The definition, its type written str or slice byte, is
# matched from the start of its line, as the formatter writes it, so that no
# comment counts; another spacing, or an alias for the type, is refused. Only
# in the files the compiler reads, whose names and directories' names do not
# begin with a dot: grep takes the last of its rules that matches a name, so
# the excludes stay after the include. Checked before
# the catalog is written, after each change in src/ and by test-host, which
# CI runs. After the formatter, which rewrites a file in place. The web
# target's shader has its own check, above.
$(B)/system-assets.ok: $(SRC_TREE) tools/ui-assets/icons-71.bin tools/blobid.py Makefile | $(FORMAT_G)
	@mkdir -p $(@D)
	@test "$$(python3 tools/blobid.py tools/ui-assets/icons-71.bin)" = EcchDfvWnXutKPnTMhDMQxRzXcAbBaX9gEHfBS1ZfVep
	@set -- $(filter src/%,$(SYSTEM_ASSETS)); ids=$$(python3 tools/blobid.py "$$@") || exit 1; \
	for id in $$ids; do \
	  grep -rqE --include='*.g' --exclude='.*' --exclude-dir='.*' \
	    -e "^const[[:space:]]+[A-Za-z0-9_]+[[:space:]]+(str|slice[[:space:]]+byte)[[:space:]]*=[[:space:]]*blob[[:space:]]*\"$$id\"" src || { \
	    echo "Makefile: $$1: no constant in src/ is blob \"$$id\", the id of its bytes, and init would refuse each program that names another id for it than the image's catalog" >&2; \
	    exit 1; \
	  }; \
	  shift; \
	done
	@touch $@
$(B)/system-assets: $(SYSTEM_ASSETS) tools/system-ranges.txt tools/system-assets.py tools/blobid.py Makefile | $(B)/system-assets.ok
	@mkdir -p $(@D)
	@python3 tools/system-assets.py $@.tmp tools/system-ranges.txt $(SYSTEM_ASSETS)
	@mv $@.tmp $@

test: test-host
$(B)/fetch-blob.ok: tests/fetch-blob.py tools/fetch-blob.py
	@mkdir -p $(@D)
	@python3 tests/fetch-blob.py
	@touch $@
$(B)/check-once.ok: tests/check-once.py tools/check-once.py tools/program_cache.py
	@mkdir -p $(@D)
	@python3 -B $<
	@touch $@
$(B)/garden-git.ok: tests/garden-git.py tools/garden-git.py
	@mkdir -p $(@D)
	@python3 tests/garden-git.py
	@touch $@

# Test programs outside src/, which src.ok does not reach.
FIXTURE_APPS := $(QUIC_VECTOR_APPS) $(STORE_FIXTURE_APPS)
$(FIXTURE_APPS:%=$(B)/check/%.ok): $(B)/check/%.g.ok: $(APP_LANG) $(SRC_TREE) | $(FORMAT_G)
	@mkdir -p $(@D)
	@$(APP_LANG) check $(FIXTURE_TREE) $(subst /,.,$*).main > /dev/null
	@touch $@
$(QUIC_VECTOR_APPS:%=$(B)/check/%.ok): private FIXTURE_TREE := $(QUIC_VECTOR_TREE)
$(QUIC_VECTOR_APPS:%=$(B)/check/%.ok): $(QUIC_VECTOR_TREE)/.ready $(wildcard tests/quic/vectors/*.g)
$(STORE_FIXTURE_APPS:%=$(B)/check/%.ok): private FIXTURE_TREE := $(STORE_FIXTURE_TREE)
$(STORE_FIXTURE_APPS:%=$(B)/check/%.ok): $(STORE_FIXTURE_TREE)/.ready

test-host: $(B)/fetch-blob.ok $(B)/check-once.ok $(B)/garden-git.ok $(B)/lang.ok $(B)/lang-link.ok $(LIB_TESTS_OK) $(B)/src.ok $(B)/system-assets.ok \
    $(B)/graphtest.ok $(B)/numtest.ok $(B)/roundtrip.ok $(B)/ostoretest.ok $(B)/simstore.ok \
    $(B)/captest.ok $(B)/ringtest.ok $(B)/printtest.ok $(B)/divtest.ok $(B)/tabletest.ok $(B)/corotest.ok $(B)/assetstest.ok \
    $(FIXTURE_APPS:%=$(B)/check/%.ok)
build: $(B)/app.env $(filter-out $(B)/tests/%,$(APP_BINS)) $(B)/bedrock
test-programs: $(filter $(B)/tests/%,$(APP_BINS))

# The trusted Linux launcher executes the flat Garden binary after confinement.
$(B)/cell-launcher: linux/cell/entry.S linux/cell/launcher.c cell/task.h cell/sys.h bedrock/linux.h Makefile
	@mkdir -p $(B)
	@base=$$(echo SYS_LAUNCHER_IPA | $(CC) -E -P -x assembler-with-cpp -include cell/sys.h -) && \
	  $(CC) $(BEDROCK_FLAGS) -static -fuse-ld=lld -Wl,--no-pie,--image-base=$$base \
	    linux/cell/entry.S linux/cell/launcher.c -o $@

# ---- the Garden image: initramfs and the VZ runner (macOS only) ------------
# struct sys_manifest (cell/sys.h). Exact bootstrap bytes, then G program
# identities, the G first cell's bytes and the compiler's, then the flag that
# says the image carries that compiler. Init authenticates each program's
# checked build for the active toolchain before granting authority.
$(B)/build-grants: $(B)/bedrock $(B)/apps/init.bin $(B)/apps/source.bin $(B)/apps/bootstrap.g.bin $(GUEST)/compiler.bin $(B)/src.ok
	@shasum -a 256 $(wordlist 1,3,$^) | cut -d' ' -f1 | xxd -r -p > $@.tmp
	@$(APP_LANG) hash $(APP_SRC) sys.gateway.main | cut -d' ' -f2 | xxd -r -p >> $@.tmp
	@$(APP_LANG) hash $(APP_SRC) sys.vault.main | cut -d' ' -f2 | xxd -r -p >> $@.tmp
	@$(APP_LANG) hash $(APP_SRC) sys.clipboard.main | cut -d' ' -f2 | xxd -r -p >> $@.tmp
	@shasum -a 256 $(wordlist 4,5,$^) | cut -d' ' -f1 | xxd -r -p >> $@.tmp
	@printf '\001\000\000\000' >> $@.tmp
	@test $$(wc -c < $@.tmp) -eq 260
	@mv $@.tmp $@

ifeq ($(TARGET),web)
# The initramfs the page boots (host/web/mkcpio.sh): Bedrock, the launcher and
# the cells. The development image adds the compiler.
build: $(B)/garden.cpio $(B)/resource-programs
.PHONY: repack-web
repack-web:
	@set -e; programs=$$(tools/build-app.sh --list _build/lang src); \
	  host/web/mkcpio.sh $(APPS:%=%.bin) $$(printf '%s\n' "$$programs" | cut -d ' ' -f2)
$(B)/resource-programs: $(B)/garden.cpio
	@test -f $@ || host/web/mkcpio.sh $(APPS:%=%.bin) > /dev/null
$(B)/garden.cpio: $(B)/c-entries.ok $(B)/system-assets $(B)/bedrock $(B)/cell-launcher $(APP_BINS) host/web/mkcpio.sh
	@echo "build $@"
	@host/web/mkcpio.sh $(APPS:%=%.bin) > /dev/null
.PHONY: web-compiler
web-compiler: $(B)/garden-compiler.cpio $(B)/resource-programs-compiler
$(B)/resource-programs-compiler: $(B)/garden-compiler.cpio
	@test -f $@ || host/web/mkcpio.sh --compiler $(APPS:%=%.bin) > /dev/null
$(B)/garden-compiler.cpio: $(B)/garden.cpio $(B)/build-grants
	@echo "build $@"
	@host/web/mkcpio.sh --compiler $(APPS:%=%.bin) > /dev/null
else ifeq ($(MACOS),)
build:
	@echo "Makefile: not macOS: skipping $(B)/initramfs.cpio and $(B)/Garden.app"
else
build: $(B)/initramfs.cpio $(B)/loader.cpio $(B)/Garden.app.ok $(B)/vzrun $(B)/garden $(B)/store.img
# Tests compile their own G programs with tools/programs.py.
build: native-seed
test-host: $(B)/paste-shortcut.ok $(B)/composition.ok $(REPLICAS:=.ok)

# Boot from RAM on a Pi 5 with the same arm64 binaries.
.PHONY: pi5-hello
pi5-hello: $(B)/bedrock $(B)/cell-launcher $(B)/tests/hello.bin _build/linux/gen_init_cpio
	@sh linux/build.sh pi5

.PHONY: pi5-display
pi5-display: $(B)/bedrock $(B)/cell-launcher $(B)/apps/init.bin $(B)/tests/panel.g.bin _build/linux/gen_init_cpio
	@sh linux/build.sh pi5 display

# Cross-build V3D from the same sysroot as Dawn. No board access required.
$(B)/mesa/libs.cpio: host/pi5/runtime.sh _build/linux/gen_init_cpio
	@sh host/pi5/runtime.sh

PI5_INSTALLED := $(filter installed,$(PI5_STORE))

$(B)/pi-gpu/initial.store: host/pi5/seed.py $(B)/src.ok $(B)/Garden.app.ok | $(B)/garden
	@mkdir -p $(@D)
	@python3 host/pi5/seed.py

# Experimental Pi 5 selector. The installer adds the card-specific descriptor.
.PHONY: pi5-loader
pi5-loader: $(B)/linux-pi5/loader.bin
$(B)/linux-pi5/loader.bin: host/pi5/loader/start.S host/pi5/loader/loader.c \
  host/pi5/loader/layout.ld lib/sha256.c lib/sha256.h Makefile
	@mkdir -p $(@D)
	@$(CC) --target=aarch64-none-elf -mcpu=cortex-a76 -O2 -Wall -Wextra -Werror \
	  -ffreestanding -nostdlib -fno-builtin -fno-stack-protector -fpie -mstrict-align \
	  -I. $(CELL_LINKER) -Wl,-T,host/pi5/loader/layout.ld \
	  $(filter %.S %.c,$^) -o $(@D)/loader.elf
	@$(OBJCOPY) -O binary $(@D)/loader.elf $@

# A separate kernel for the cold-boot selector. No pairing data or store in it.
.PHONY: pi5-selector
pi5-selector: _build/linux/gen_init_cpio host/pi5/selector.c lib/sha256.c lib/sha256.h
	@mkdir -p $(B)/linux-pi5/selector
	@$(CC) --target=aarch64-linux-gnu --sysroot=$(abspath $(B)/kms/sysroot) \
	  -Wall -Wextra -Werror -I. -mcpu=cortex-a76 -O2 -static -fuse-ld=lld -Wl,-s \
	  host/pi5/selector.c lib/sha256.c -o $(B)/linux-pi5/selector/init
	@sh linux/build.sh pi5 selector

.PHONY: pi5-kms
pi5-kms: $(B)/bedrock $(B)/cell-launcher $(B)/system-assets $(B)/kms/service \
    $(B)/apps/init.bin $(B)/apps/home.g.bin $(B)/apps/gpu.g.bin $(B)/apps/clipboard.g.bin $(B)/apps/fs.g.bin \
    $(B)/apps/gateway.g.bin $(B)/apps/source.bin $(B)/build-grants \
    $(if $(PI5_INSTALLED),$(B)/Garden.app.ok $(B)/garden,$(B)/pi-gpu/initial.store)
	@sh linux/build.sh pi5 kms

export PI5_STORE
pi5-kms: $(B)/kms/panel $(B)/kms/runtime.zst
ifeq ($(PI5_STORE),installed)
pi5-kms: $(B)/kms/type
ifneq ($(PI5_DEBUG),1)
pi5-kms: $(B)/kms/local
endif
endif
ifneq ($(PI5_DEBUG),)
pi5-kms: $(B)/kms/debug
export PI5_DEBUG
endif
PI5_REVIEW := host/pi5/review.c lib/sha256.c
PI5_REVIEW_DEPS := $(PI5_REVIEW) host/pi5/review.h cell/agent.h cell/source.h cell/init.h cell/sys.h lib/sha256.h
$(B)/kms/local: host/pi5/local.c $(PI5_REVIEW_DEPS)
	@$(CC) --target=aarch64-linux-gnu --sysroot=$(abspath $(B)/kms/sysroot) \
	  -Wall -Wextra -Werror -I. -mcpu=cortex-a76 -O2 -fuse-ld=lld $< $(PI5_REVIEW) -o $@

$(B)/kms/debug: host/pi5/debug.c $(PI5_REVIEW_DEPS)
	@$(CC) --target=aarch64-linux-gnu --sysroot=$(abspath $(B)/kms/sysroot) \
	  -Wall -Wextra -Werror -I. -mcpu=cortex-a76 -O2 -fuse-ld=lld $< $(PI5_REVIEW) -Wl,-Bstatic -lssl -lcrypto -lz -lzstd \
	  -lbrotlienc -lbrotlidec -lbrotlicommon -Wl,-Bdynamic -ldl -pthread -o $@

$(B)/kms/out/build.ninja: host/pi5/kms/dawn.sh host/pi5/kms/egl.patch host/pi5/kms/service.cmake
	@sh host/pi5/kms/dawn.sh

$(B)/kms/service: $(B)/kms/out/build.ninja host/pi5/service.cc host/macos/gpuring.c \
                  host/macos/gpuring.h host/macos/dawn.h host/macos/wire.h cell/gpu.h
	@ninja -C $(B)/kms/out -j8 garden_gpu
	@$(LLVM_BIN)/llvm-strip --strip-unneeded -o $@ $(@D)/out/garden_gpu

$(B)/kms/type: host/pi5/kms/type.swift
	@xcrun swift $< $@

$(B)/kms/panel: host/pi5/kms/panel.c host/pi5/review.h
	@$(CC) --target=aarch64-linux-gnu --sysroot=$(abspath $(B)/kms/sysroot) \
	  -I$(B)/kms/sysroot/usr/include/libdrm -Wall -Wextra -Werror -O2 -fuse-ld=lld $< -ldrm -o $@

$(B)/kms/runtime.zst: $(B)/mesa/libs.cpio
	@zstd -q -T4 -15 -c $< > $@.tmp && mv $@.tmp $@

# An installed disk for arm64 virt. Only preparation uses the Mac runner.
.PHONY: virt-efi virt-disk test-disk-boot
virt-efi: all
	@sh linux/build.sh virt

virt-disk test-disk-boot: virt-efi
	@python3 -u tests/disk-boot.py $(if $(filter test-disk-boot,$@),--test)

# Boot media for a Firecracker microVM or Nitro Sandbox on a Linux arm64 host.
.PHONY: firecracker
firecracker: native-seed $(B)/apps/init.bin
	@sh linux/build.sh firecracker
	@sh host/firecracker/package.sh

quic-vectors: $(B)/initramfs.cpio $(B)/vzrun $(B)/store.img
test: quic-vectors $(B)/tests/hello.bin $(B)/app.env native-seed
	@python3 tests/float-integer.py
	@set -eu; log=$(B)/hello.log; for sealed in "" sealed=1; do \
	if ! ./run.sh incognito=1 $$sealed $(B)/tests/hello.bin > "$$log" 2>&1; then cat "$$log"; exit 1; fi; \
	cat "$$log"; \
	if ! grep -q '^hello from cell[[:space:]]*$$' "$$log" || ! grep -q '^sync: ' "$$log" || \
	   ! grep -q '^batched: ' "$$log" || ! grep -q '^bedrock: cell 0: exit 0:' "$$log"; then \
	  echo "make test: hello did not report its greeting, timings and successful exit" >&2; exit 1; \
	fi; done

# Isolated AppKit pasteboard acceptance. The helper supplies and reads data
# in separate processes while the production adapter serves port frames.
.PHONY: test-clipboard-macos
test-clipboard-macos: $(B)/test-clipboard-port $(B)/test-clipboard-native
	@$(B)/test-clipboard-port $(B)/test-clipboard-native

$(B)/test-clipboard-native: tests/macos/clipboard.swift
	@mkdir -p $(B)
	@swiftc -parse-as-library -warnings-as-errors $< -o $@

$(B)/test-clipboard-port: host/macos/clipboard.swift tests/macos/clipboard-port.swift cell/clipboard.h
	@mkdir -p $(B)
	@swiftc -parse-as-library -warnings-as-errors -import-objc-header cell/clipboard.h $(filter %.swift,$^) -o $@

.PHONY: test-mirror-root-macos
test-mirror-root-macos: $(B)/test-mirror-root
	@$(B)/test-mirror-root test-mirror-root

CLI_ASSET_HEADERS := cell/assets.h cell/sys.h
CLI_ASSET_FLAGS := -import-objc-header cell/assets.h -Xcc -I.

$(B)/test-mirror-root: $(wildcard host/macos/cli/*.swift) host/macos/profileboot.swift tests/macos/mirror-root.swift $(CLI_ASSET_HEADERS)
	@mkdir -p $(B)
	@swiftc -D GARDEN_MIRROR_TEST -warnings-as-errors $(CLI_ASSET_FLAGS) $(filter %.swift,$^) -o $@

$(B)/paste-shortcut.ok: host/macos/keyboard.swift tests/macos/paste-shortcut.swift
	@mkdir -p $(B)
	@swiftc -warnings-as-errors $^ -o $(B)/paste-shortcut
	@$(B)/paste-shortcut
	@touch $@

$(B)/composition.ok: host/macos/composition.swift tests/macos/marked-input.swift
	@mkdir -p $(B)
	@swiftc -warnings-as-errors $^ -o $(B)/test-composition
	@$(B)/test-composition
	@touch $@

# linux/build.sh makes the two prebuilts. Cache the verified archive by
# digest and extract either file on demand at the path the runner uses.
LINUX_URL := $(shell sed -n 's/^url=//p' linux/package)
LINUX_SUM := $(shell sed -n 's/^sha256=//p' linux/package)
LINUX_ARCHIVE := _build/deps/linux-$(LINUX_SUM).tar.xz

$(LINUX_ARCHIVE):
	@python3 tools/fetch-blob.py "$(LINUX_URL)" "$(LINUX_SUM)" "$@"

_build/linux/Image _build/linux/gen_init_cpio: _build/linux/%: linux/package $(LINUX_ARCHIVE)
	@mkdir -p $(@D)
	@set -eu; tmp=$$(mktemp "$@.XXXXXX"); trap 'rm -f "$$tmp"' EXIT; \
	  tar -xOJf "$(LINUX_ARCHIVE)" "$*" > "$$tmp"; \
	  test -s "$$tmp"; chmod 755 "$$tmp"; mv "$$tmp" "$@"

# /init is Bedrock and /garden is where it mounts the virtio-fs share, which
# holds every program an ordinary boot names. The image carries none of them, so
# it needs no test built. run.sh sealed=1 adds the programs of one boot under the
# same names. /dev/console is static because init's console is opened
# before anything is mounted, by the kernel or, when it had none yet, by Bedrock
# (bedrock/main.c, console_open); every other node comes from the devtmpfs
# Bedrock mounts on /dev, since the kernel mounts none for an initramfs
# (docs/m1.md 1.2, docs/m2.md 8).
$(B)/initramfs.cpio: $(B)/system-assets $(B)/build-grants $(B)/bedrock $(B)/cell-launcher _build/linux/gen_init_cpio Makefile
	@echo "build $@"
	@{ \
	  echo "dir /dev 0755 0 0"; \
	  echo "nod /dev/console 0600 0 0 c 5 1"; \
	  echo "dir /garden 0755 0 0"; \
	  echo "dir /proc 0755 0 0"; \
	  echo "file /cell $(B)/cell-launcher 0755 0 0"; \
	  echo "file /system-assets $(B)/system-assets 0444 0 0"; \
	  echo "file /build-grants $(B)/build-grants 0400 0 0"; \
	  echo "file /compiler $(GUEST)/compiler.bin 0444 0 0"; \
	  echo "file /init $(B)/bedrock 0755 0 0"; \
	} > $(B)/initramfs.list
	@_build/linux/gen_init_cpio $(B)/initramfs.list > $@

# The packaged loader can prepare a source root on the profile disk even
# after all three slots have been replaced. Use the normal init path so
# preparation and the selected root open the same executable cache.
LOADER_APPS := $(addprefix $(B)/apps/,init.bin bootstrap.g.bin gateway.g.bin source.bin quicprovider.g.bin gardenap.g.bin vault.g.bin fs.g.bin)
$(B)/loader.cpio: $(B)/initramfs.cpio $(LOADER_APPS)
	@echo "build $@"
	@{ \
	  cat $(B)/initramfs.list; \
	  for d in /garden/_build /garden/_build/apps; do echo "dir $$d 0755 0 0"; done; \
	  for bin in $(LOADER_APPS); do echo "file /garden/$$bin $$bin 0644 0 0"; done; \
	} > $(B)/loader.list
	@_build/linux/gen_init_cpio $(B)/loader.list > $@

SWIFTC := command -v swiftc >/dev/null || { echo "Makefile: swiftc not found (xcode-select --install)" >&2; exit 1; }

# vzrun links Dawn (docs/m7.md 2): a package of static libraries and headers
# that deps/dawn/build.sh makes when the pinned Dawn changes. It is fetched
# here, once, from the address in deps/dawn/package and checked against the
# SHA-256 beside it, into a directory named by that sum, so that another
# package is another directory and nothing is ever unpacked over a different
# one. Nothing of Dawn's own build runs in this one. host/macos/dawn.cc is
# the repository's only C++, since Dawn's wire server is a C++ class;
# host/macos/bridge.h is what Swift imports of it and of gpuring.c.
DAWN_URL := $(shell sed -n 's/^url=//p' deps/dawn/package)
DAWN_SUM := $(shell sed -n 's/^sha256=//p' deps/dawn/package)
DAWN := $(B)/deps/dawn-$(DAWN_SUM)
DAWN_FRAMEWORKS := -framework Metal -framework QuartzCore -framework IOSurface -framework IOKit -framework Foundation -framework Cocoa
# No prerequisite: the directory is named by the sum, so the target is new
# exactly when the package is, and an edit of deps/dawn/package that leaves
# the sum alone fetches nothing. package.ok is made last, so a fetch or an
# unpack that was cut short is done again. curl gives up on a server that
# does not answer in 20 s or a download that takes more than 5 minutes.
$(DAWN)/package.ok:
	@python3 tools/fetch-blob.py "$(DAWN_URL)" "$(DAWN_SUM)" "$(B)/deps/dawn.part"
	@mkdir -p $(DAWN)
	@tar -xJf $(B)/deps/dawn.part -C $(DAWN)
	@rm -f $(B)/deps/dawn.part
	@touch $@

# Garden.app (docs/vzrun.md 2): the Mac's programs in one app bundle,
# whose sources are host/macos/. vzrun is the application, the bundle's
# executable, so that garden boot can launch it through LaunchServices, the
# one way a window may take the front since macOS 14. Its file there is
# GardenVM, the name a list of processes shows. garden, which speaks
# the agent port and MCP (docs/m6.md 7), is beside it in Contents/MacOS,
# and so is lang, for a Garden.app by itself (below).
# _build/vzrun and _build/garden are links to the two, for run.sh, a boot
# by hand and every command line that names one. Each program is rebuilt
# only when its own source changed: swiftc takes seconds.
GARDEN_APP := $(B)/Garden.app
GARDEN_BIN := $(GARDEN_APP)/Contents/MacOS

# deps/dawn/package is vzrun's prerequisite, not the fetch's: when it names
# another package, one fetched before or not, vzrun is linked again against
# that one, three seconds and no download; package.ok's time alone would
# leave a vzrun of the other package standing.
$(GARDEN_BIN)/GardenVM: $(wildcard host/macos/*.swift) $(wildcard host/macos/*.cc) $(wildcard host/macos/*.h) host/macos/gpuring.c cell/gpu.h cell/clipboard.h deps/dawn/package $(DAWN)/package.ok Makefile
	@echo "build $@"
	@$(SWIFTC)
	@mkdir -p $(GARDEN_BIN) $(B)/obj/vzrun
	@xcrun clang -std=c11 -O2 -Wall -Wextra -Werror -mmacosx-version-min=$(MACOS_MIN) \
	  -c host/macos/gpuring.c -o $(B)/obj/vzrun/gpuring.o
	@xcrun clang++ -std=c++20 -O2 -fno-exceptions -fno-rtti -Wall -Wextra -Werror -mmacosx-version-min=$(MACOS_MIN) \
	  -I$(DAWN)/include -I. -c host/macos/dawn.cc -o $(B)/obj/vzrun/dawn.o
	@swiftc -O -target arm64-apple-macos$(MACOS_MIN) host/macos/*.swift -import-objc-header host/macos/bridge.h \
	  $(B)/obj/vzrun/gpuring.o $(B)/obj/vzrun/dawn.o \
	  $(DAWN)/lib/libdawn_wire.a $(DAWN)/lib/libwebgpu_dawn.a -lc++ $(DAWN_FRAMEWORKS) \
	  -o $@ 2> $(B)/obj/vzrun/link.err; status=$$?; \
	  grep -v "was built for newer 'macOS' version" $(B)/obj/vzrun/link.err >&2; \
	  newer=$$(grep -c "was built for newer 'macOS' version" $(B)/obj/vzrun/link.err); \
	  [ "$$newer" = 0 ] || echo "Makefile: $$newer objects of the Dawn package are built for a newer macOS than $(MACOS_MIN), which the programs are built for (deps/dawn/build.sh)" >&2; \
	  exit $$status

# The clipboard VM fixture has the same window and device adapter. Only this
# private bundle can receive test key events or see a named test pasteboard.
$(B)/ClipboardTest.app.ok: $(B)/Garden.app.ok tests/macos/clipboard-window.swift
	@ditto $(GARDEN_APP) $(B)/ClipboardTest.app
	@swiftc -O -warnings-as-errors -target arm64-apple-macos$(MACOS_MIN) -D GARDEN_CLIPBOARD_TEST \
	  host/macos/*.swift tests/macos/clipboard-window.swift -import-objc-header host/macos/bridge.h \
	  $(B)/obj/vzrun/gpuring.o $(B)/obj/vzrun/dawn.o \
	  $(DAWN)/lib/libdawn_wire.a $(DAWN)/lib/libwebgpu_dawn.a -lc++ $(DAWN_FRAMEWORKS) \
	  -o $(B)/ClipboardTest.app/Contents/MacOS/GardenVM 2>$(B)/obj/vzrun/clipboard-test-link.err || \
	  { cat $(B)/obj/vzrun/clipboard-test-link.err >&2; exit 1; }
	@codesign --force --sign - --entitlements host/macos/Garden.entitlements $(B)/ClipboardTest.app
	@touch $@

# garden (docs/m6.md 7), host/macos/cli/: it needs no entitlement.
$(GARDEN_BIN)/garden: $(wildcard host/macos/cli/*.swift) host/macos/profileboot.swift $(CLI_ASSET_HEADERS) Makefile
	@echo "build $@"
	@$(SWIFTC)
	@mkdir -p $(GARDEN_BIN)
	@swiftc -O -target arm64-apple-macos$(MACOS_MIN) $(CLI_ASSET_FLAGS) $(filter %.swift,$^) -o $@

# The app's icon: host/macos/Garden.icon, an Icon Composer document, which
# actool compiles into Assets.car, the icon macOS 26 and later draw, and
# Garden.icns, the one an older macOS would; the property list names both.
# actool is Xcode's and not the Command Line Tools': without it the bundle
# is built without the icon, which the signing says, and runs the same. An
# actool from before Xcode 26 does not read the document, and fails here.
# Its paths are whole: actool hands the work to a daemon, ibtoold, that
# lives two minutes past its last use and reads a relative path from the
# directory it was first started in, which is another checkout's when
# that one built last. It then wrote that checkout's icon into that
# checkout's bundle, after its signature, and nothing here.
GARDEN_ICON := $(if $(shell xcrun -f actool 2>/dev/null),$(GARDEN_APP)/Contents/Resources/Assets.car)
$(GARDEN_APP)/Contents/Resources/Assets.car: host/macos/Garden.icon/icon.json $(wildcard host/macos/Garden.icon/Assets/*) Makefile
	@echo "build $@"
	@mkdir -p $(@D) $(B)/obj
	@xcrun actool $(abspath host/macos/Garden.icon) --compile $(abspath $(@D)) --platform macosx \
	  --minimum-deployment-target $(MACOS_MIN) --app-icon Garden \
	  --output-partial-info-plist $(abspath $(B)/obj/icon.plist) >/dev/null \
	  || { echo "Makefile: actool could not compile host/macos/Garden.icon, an Icon Composer document, which Xcode 26 and later read" >&2; exit 1; }
	@[ -f $@ ] || { echo "Makefile: actool wrote no $@ from host/macos/Garden.icon: Xcode 26 or later" >&2; exit 1; }

# The skill for agents outside the app (docs/vzrun.md 9): host/macos/skill,
# a directory of plain files, copied into the bundle's resources, and beside
# them a link to the bundle's garden, which SKILL.md names. The app by
# itself's agent service links ~/.agents/skills/garden to the directory
# (host/macos/cli/skill.swift), so the text is the same wherever the app is.
GARDEN_SKILL := $(GARDEN_APP)/Contents/Resources/skill
$(GARDEN_SKILL)/SKILL.md: $(wildcard host/macos/skill/*) Makefile
	@echo "copy $(GARDEN_SKILL)"
	@rm -rf $(GARDEN_SKILL)
	@mkdir -p $(GARDEN_SKILL)
	@cp host/macos/skill/* $(GARDEN_SKILL)/
	@ln -s ../../MacOS/garden $(GARDEN_SKILL)/garden

# The bundle is signed whenever a program, its property list, the icon or
# the skill changed, since its signature seals them all: garden and lang first, as
# code nested in the bundle, then the bundle, which signs vzrun with the
# virtualization entitlement, without which the framework refuses. Ad hoc,
# which is enough on the Mac that built it; host/macos/notarize.sh signs a
# copy for other Macs. Signing rewrites the programs, so the rule's target
# is a file of its own, made last.
#
# The bundle's directory is then given this moment as its modification
# date. It would otherwise keep the date of its making for good, since a
# build changes files below it and never its own entries, and ditto and
# a zip carry that date on. macOS keeps the icon it draws for a running
# application, in the Dock and the application switcher, by the bundle's
# path and that date: a bundle put where an earlier build was, with the
# same date, is drawn with that build's icon, or with the placeholder
# when that build had none (docs/vzrun.md 9). The date is no part of
# what the signature seals.
# Only the runner's manifest can authorize an installation's key on a boot.
BUILD_IMAGES := $(GARDEN_APP)/Contents/Resources/build-images
$(BUILD_IMAGES): _build/linux/Image $(B)/initramfs.cpio
	@mkdir -p $(@D)
	@shasum -a 256 $^ | cut -d' ' -f1 | xxd -r -p > $@.tmp
	@test $$(wc -c < $@.tmp) -eq 64
	@mv $@.tmp $@

$(B)/Garden.app.ok: $(BUILD_IMAGES) $(GARDEN_BIN)/GardenVM $(GARDEN_BIN)/garden host/macos/Info.plist host/macos/Garden.entitlements $(GARDEN_ICON) $(GARDEN_SKILL)/SKILL.md
	@echo "sign $(GARDEN_APP)$(if $(GARDEN_ICON),, (no actool, which is Xcode's: without its icon))"
	@cp host/macos/Info.plist $(GARDEN_APP)/Contents/Info.plist
	@codesign --force --sign - $(GARDEN_BIN)/garden
	@rm -f $(GARDEN_BIN)/app-backend $(GARDEN_BIN)/garden-llvm $(GARDEN_BIN)/lang
	@codesign --force --sign - --entitlements host/macos/Garden.entitlements $(GARDEN_APP)
	@touch $(GARDEN_APP)
	@ln -sfn Garden.app/Contents/MacOS/GardenVM $(B)/vzrun
	@ln -sfn Garden.app/Contents/MacOS/garden $(B)/garden
	@touch $@
# A link that is gone is made again, and only then: the signing above
# points both at the bundle it signed, and a link's own time is its
# program's, which the signing has just rewritten.
$(B)/vzrun: | $(B)/Garden.app.ok
	@ln -sfn Garden.app/Contents/MacOS/GardenVM $@
$(B)/garden: | $(B)/Garden.app.ok
	@ln -sfn Garden.app/Contents/MacOS/garden $@

# The store: a sparse disk image that vzrun attaches as a virtio-blk device
# and Bedrock keeps its own layout on (docs/store.md): 1 TiB, the largest volume
# the store grows to, of which the Mac's disk holds what Bedrock has written.
# Created empty once; Bedrock formats a first volume of 8 GiB on the first boot
# and doubles it as it fills; deleting the image wipes the store.
$(B)/store.img:
	@echo "create $@ (sparse, 1 TiB)"
	@dd if=/dev/zero of=$@ bs=2097152 count=0 seek=524288 2>/dev/null
endif

ifeq ($(TARGET),macos)
.PHONY: test-compiler-parity
test-compiler-parity: build
	tools/build-app.sh tests.hello.main
	python3 tests/compiler-parity.py
endif
include tools/compiler/seed.mk

# ---- clangd --------------------------------------------------------------
# Update .clangd if installed and changed.
ifneq ($(wildcard .clangd),)
.PHONY: clangd
build: clangd
clangd:
	@mkdir -p $(B)
	@sed -e 's@$${REPO}@$(CURDIR)@g' -e 's@$${CC}@$(CC)@g' tools/clangd.yaml > $(B)/clangd.yaml
	@cmp --silent .clangd $(B)/clangd.yaml || { mv $(B)/clangd.yaml .clangd; echo "Updated .clangd"; }
endif

# Optional full-face acceptance. One cell draws the installed font at both sizes.
NOTO := $(B)/noto
.PHONY: noto
noto: $(NOTO)/reference $(NOTO)/app.bin $(NOTO)/origin

$(NOTO)/origin: $(NOTO)/Noto-COLRv1.ttf tests/installed-blobs/build.py tests/installed-blobs/origin.g tests/installed-blobs/objects.c tools/native-sdk.py $(SRC_TREE) $(G_TOOLS) $(B)/native/guest/sdk.o $(B)/app.env $(B)/system-assets | $(G_VM)
	@python3 tests/installed-blobs/build.py $@ $<

$(NOTO)/app.bin: tests/noto/cell.g tests/noto/panels.wgsl $(SRC_TREE) $(G_TOOLS) | $(G_VM)
	@mkdir -p $(@D)/src/tests/noto
	@for f in prelude.g sketch sketch.g std std.g sys sys.g; do ln -sfn "$(abspath src)/$$f" $(@D)/src/$$f; done
	@ln -sfn $(abspath $<) $(@D)/src/tests/noto.g
	@python3 -c 'import json,sys; print("const PANELS str =",json.dumps(sys.stdin.read()))' < tests/noto/panels.wgsl > $(@D)/src/tests/noto/panels.g
	@$(BUILD_G) --build $(@D) --inputs $(B)/native --tree $(@D)/src tests.noto.main=app.bin

$(NOTO)/reference: tests/noto/reference.cc
	@mkdir -p $(@D)
	@$(CXX) -std=c++17 -O2 -Wall -Wextra -Werror $< $$(pkg-config --cflags --libs harfbuzz cairo) -o $@
