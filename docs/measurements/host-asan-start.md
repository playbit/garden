# 2026-11-10, the host tools built by Apple's clang: what a run of the compiler costs

The `Makefile` built `_build/lang` and the store's three tests with
Homebrew LLVM's clang and `HOST_FLAGS`, `-O1` with ASan and UBSan. It
now builds them with the Mac's own clang, `xcrun clang`, and the same
flags. Nothing in `sv`, the cell runtime, the compiler's sources or a
cell changed. The Mac of the usual machine, Apple M5 Max, macOS 27.2,
shared with other sessions; nothing was booted, so there is no kernel of
ours, no guest and no nesting in these numbers: every one is a process
on macOS, whose pages are 16 KiB. Homebrew LLVM 23.1.5; Apple clang
21.0.0 (clang-2100.4.1.1). Timed around the process by a Python loop,
the two builds turn and turn about, sorted. "Before" is main (6f20df3)
as its `Makefile` builds it and "after" the same sources as this one
does.

## The cause

A run of `lang check src apps.hello.main`, seven runs of each build,
the median and the range, the load average 3.1 at the start:

| built with | Homebrew LLVM's clang | Apple's clang |
|---|---|---|
| ASan and UBSan, the build's flags | 57.2 ms (56.2 to 60.5) | 13.1 ms (12.5 to 16.1) |
| ASan alone | 57.4 ms (55.5 to 62.6) | 13.1 ms (12.5 to 14.9) |
| UBSan alone | 5.4 ms (5.1 to 6.3) | 5.8 ms (5.5 to 7.1) |
| neither, `-O1` | 3.7 ms (3.3 to 4.4) | |
| neither, `-O2` | | 3.6 ms (3.3 to 3.9) |
| a program that prints one line, ASan and UBSan | 55.0 ms (53.7 to 60.0) | 11.3 ms (10.9 to 15.0) |

So it is ASan's, and none of it is the compiler's work: a program that
prints a line pays the same. `/usr/bin/time -l` on that program says
0.05 s of system time for Homebrew's and 0.00 for Apple's. With
`ASAN_OPTIONS=verbosity=2` and each line stamped as it arrives on a
pipe, one run each:

| from, to | Homebrew LLVM's runtime | Apple's |
|---|---|---|
| the start of the process to ASan's first line | 9.0 ms | 6.3 ms |
| the shadow's layout printed to the signal handlers installed: the shadow and its gap mapped | 14.7 ms | 0.4 ms |
| from there to the main thread's line: the rest of the set-up, the allocator's space among it | 3.7 ms | 0.1 ms |
| "Init done" to the end of the process | 30.4 ms | 3.2 ms |

Both runtimes make the same four anonymous mappings at their start,
read with `lldb` at `mmap`: 64 GiB and 13.94 TiB of shadow, 2 TiB
between them and 4 TiB for the allocator, 20 TiB. One argument differs:
the file descriptor, which for an anonymous mapping carries VM flags, is
`0x63000000` from Homebrew's runtime and `0x63000004` from Apple's. The
bit is `VM_FLAGS_4GB_CHUNK` (`<mach/vm_statistics.h>`). The kernel cuts
an anonymous mapping into map entries of 128 MiB, and into entries of
4 GiB when the mapping asks for that. A program that makes those four
mappings and exits, with no sanitizer in it, seven runs:

| the four mappings, 20 TiB | without the flag | with `VM_FLAGS_4GB_CHUNK` |
|---|---|---|
| the size of the first entry of the large shadow, by `mach_vm_region` | 128 MiB | 4,096 MiB |
| map entries in the four, counted the same way | 163,842 | 5,122 |
| the four `mmap`s | 26.7 ms | 0.56 ms |
| four `munmap`s, in a run that unmaps them itself | 33.9 ms | 0.57 ms |
| the process, start to end, exiting with them mapped | 46.3 ms (44.9 to 46.8) | 4.0 ms (3.7 to 4.2) |
| `/usr/bin/true` beside them | 2.1 ms | |

That is the difference between the two builds, 42 ms of 44. LLVM's
runtime has the flag and turns it on for x86_64 only
(`compiler-rt/lib/sanitizer_common/sanitizer_mac.cpp`,
`InitializePlatformEarly`: "Only use xnu_fast_mmap when on x86_64 and
the kernel supports it", on LLVM's main branch this day), and Apple's
turns it on here. Nothing a program is run with changes it. Seven runs
each of the one-line program built by Homebrew LLVM, the medians,
beside 55.3 to 57.2 ms with no option:

| `ASAN_OPTIONS` | |
|---|---|
| `protect_shadow_gap=0` | 52.7 ms |
| `symbolize=0` | 53.1 ms |
| `detect_leaks=0` | 54.4 ms |
| `quarantine_size_mb=0` | 57.4 ms |
| `check_initialization_order=0,detect_stack_use_after_return=0,detect_odr_violation=0` | 57.6 ms |
| `handle_segv=0,handle_sigbus=0,handle_sigfpe=0` | 58.3 ms |
| `detect_leaks=1` | 165.8 ms |

Nor does what it is linked against: built by Homebrew's clang against
Xcode's SDK or for macOS 27.2, 54.5 and 54.1 ms; built by Apple's clang
against the Command Line Tools' SDK or for macOS 26.4, 10.4 and 10.2 ms.
The two runtimes cannot be exchanged under one program: each compiler's
objects ask for a symbol only its own runtime has.

## Before and after

One sitting, the load average 3.0 to 6.4. A run of the compiler, seven
runs each:

| a run of `lang` | before | after |
|---|---|---|
| `check src apps.hello.main` | 60.5 / 61.4 / 63.4 / 64.4 / 64.4 / 65.1 / 67.2 ms | 11.8 / 12.0 / 12.2 / 12.4 / 12.6 / 13.1 / 13.1 ms |
| `build src apps.hello.main` | 62.7 / 62.8 / 62.8 / 63.8 / 64.0 / 68.2 / 68.5 ms | 12.6 / 12.7 / 12.8 / 12.9 / 12.9 / 13.1 / 13.4 ms |
| `build src apps.clicker.main` | 65.9 / 66.7 / 68.0 / 68.0 / 68.4 / 69.0 / 69.4 ms | 15.2 / 15.2 / 15.3 / 15.5 / 15.5 / 15.6 / 15.6 ms |
| `hash src apps.hello.main` | 63.4 / 63.7 / 64.2 / 64.5 / 64.7 / 65.0 / 66.0 ms | 12.2 / 12.3 / 12.3 / 12.3 / 12.4 / 12.5 / 13.4 ms |
| `fmt src` | 62.9 / 63.4 / 63.8 / 64.1 / 64.4 / 65.1 / 65.7 ms | 12.4 / 12.6 / 12.7 / 12.8 / 12.8 / 13.0 / 13.1 ms |
| `hash` of all sixteen programs, a process each | 1221 / 1239 / 1245 / 1264 / 1276 / 1276 / 1286 ms | 214 / 215 / 223 / 225 / 225 / 226 / 254 ms |
| one of those 112 runs | 75.6 to 83.8 ms, median 78.4 | 12.7 to 21.6 ms, median 13.9 |

What `make` does with it. `lang/test.sh` runs the compiler 433 times,
counted by a script in its place, for its 359 checks; the build runs it 16
times more, once an app. `_build/lang` was replaced between runs by a
copy with the time of the build's own, so that `make` rebuilt nothing
for the exchange, and run once before the timed run.

| | before | after |
|---|---|---|
| `lang/test.sh`, three runs | 33.44 / 35.33 / 35.41 s | 9.94 / 10.07 / 10.17 s |
| `gmake _build/apps/hello.g.bin` after `src/apps/hello.g` was touched, the C the same: `lang` alone, six runs | 103 / 103 / 103 / 104 / 104 / 105 ms | 43 / 43 / 43 / 44 / 44 / 44 ms |
| the same after a definition was edited, a string in `main`: `lang`, the C compiler, the link, `objcopy` | 226 / 226 / 227 / 227 / 229 / 231 ms | 166 / 166 / 167 / 167 / 167 / 167 ms |
| the same, nothing changed | 16 / 16 / 16 / 16 / 16 / 17 ms | 17 / 17 / 17 / 18 / 18 / 18 ms |
| the compiler of `_build/lang` itself, 26 files in one command, three runs | 3.56 / 3.88 / 3.89 s | 3.37 / 3.41 / 3.46 s |
| `gmake _build/apps/hello.g.bin` after `lang/main.c` was touched: the compiler built, its tests, `lang` | not timed as one; the two rows it is made of give 39 s | 13.4 and 13.5 s |
| `gmake -j8` after the `Makefile` changed, which rebuilds everything but the kernel, `vzrun` and `garden`, two runs | 32.1 and 34.1 s | 14.3 and 14.5 s |

The store's tests are built the same way and gain nothing that shows,
since each is one process of seconds; they follow so that `HOST_FLAGS`
has one compiler. Three runs each, and each test prints the same lines
from either build:

| | before | after |
|---|---|---|
| `_build/kvtest` | 3.74 / 3.79 / 3.91 s | 3.68 / 3.69 / 3.70 s |
| `_build/kvttest` | 0.78 / 0.79 / 0.80 s | 0.74 / 0.74 / 0.74 s |
| `_build/kvtstest` | 2.87 / 2.89 / 2.93 s | 2.84 / 2.97 / 3.17 s |

What the compiler emits did not change: the C of all sixteen programs
is the same byte for byte from either build (`lang build src
apps.<name>.main`), so are `check`, `hash` and `fmt` of each with their
exit statuses, and all 73 images of `_build/apps/` from a whole build
before and one after have the same SHA-256.

What the sanitizers check. With the build's flags both compilers turn
`-fsanitize=address` into the same instrumentation flags,
use-after-scope among them, but for the ODR indicator of a global, which
Apple's clang turns off and which is about a global defined in two
images, where these programs are one; and `-fsanitize=undefined` into
the same eighteen checks. LLVM 23 has a nineteenth, `function`, a call
through a pointer to a function of another type, which Apple's clang
accepts on the command line and does not check on this Mac. No program here loses a check by that today:
`nm -u` lists the same UBSan handlers for the two builds of
`_build/lang` and of each of the three tests, and the handler of
`function` is among none of them, since none makes such a call outside
libc. A call through a function pointer added to `lang/` or `lib/` later
is not checked for its type by the tests. LeakSanitizer exists in
LLVM's runtime only and is off unless asked for, which the build never
did. Apple's runtime ends a program that asks: with
`ASAN_OPTIONS=detect_leaks=1` in the environment every run of the
compiler and of the tests now exits 134 with "detect_leaks is not
supported on this platform", where LLVM's ran the check, at 166 ms a
run.

Not measured: a Mac with an Intel processor, where LLVM's runtime sets
the flag itself; Linux, where `HOST_CC` is the `clang` that builds
everything else and nothing changed; a later Homebrew LLVM.
