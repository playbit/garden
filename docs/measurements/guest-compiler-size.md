# 2026-12-11, guest compiler and SDK size

The M12 source build uses one static AArch64 Linux executable for Clang
and LLD. The release app ships it in `Contents/Resources/initramfs.cpio`.
Sizes below count bytes in that uncompressed archive. The compiler payload
is the sum of regular files in `_build/cc-files`, including the worker,
service, runtime objects, headers, linker script, object list and SDK digest.
The builds use the same G sources, headers and runtime objects.
Each row adds the changes named.

| Build | Stripped compiler | Compiler payload | Release initramfs |
| --- | ---: | ---: | ---: |
| Merged #197 (`03b825a2`) | 63,863,208 | 64,653,146 | 68,921,344 |
| `-Oz`, ThinLTO, safe identical code folding, LLVM unwind tables off | 39,387,248 | 40,150,122 | 44,418,048 |
| Switch to full LTO with hidden C++ visibility and whole-program virtual function elimination | 35,157,136 | — | — |
| Full LTO with Clang builtin checking and emission restricted to AArch64 | 34,843,832 | 35,606,090 | 39,874,048 |

The final payload saves 29,047,056 bytes (44.9%). The worker's `.text`
shrinks from 43,013,444 to 22,533,504 bytes. Its unwind sections
(`.eh_frame` and `.eh_frame_hdr`) shrink from 8,656,908 to 86,404
bytes. Turning off LLVM's unwind tables limits backtraces through the
compiler. The size optimizations and stripping bring the bundled service
from 74,512 to 46,832 bytes. Both tools retain an unstripped copy in the
build directory.

Only the two executables and the SDK digest changed contents in the
release initramfs. Compressing the same baseline and final archives with
raw DEFLATE level 6 gives 27,478,347 and 20,261,961 bytes, a saving of
7,216,386 bytes for the loader alone.

The baseline links `lldELF` and `lldCommon`. The unstripped worker has
no `lld::coff` definitions. LLVM also has shared object-format utilities,
so a reference to COFF in the executable can exist without a COFF linker.
The AArch64 Clang frontend still linked other architectures' builtin
handlers through its target switches. Restricting both switches saves
313,304 bytes. For example, the final link drops `EmitX86BuiltinExpr`
and `EmitRISCVBuiltinExpr` and keeps `EmitAArch64BuiltinExpr`.

The image builder asks Clang for the transitive includes of the G emitter's
headers. It ships 11 Garden headers (284,493 bytes) and 10 Clang builtin
headers (38,535 bytes across `stdint.h`, `stdbool.h`, `stddef.h` and its
private includes). The musl and libc++ headers used to build the worker stay
in the cross-toolchain. The 23 runtime objects add 389,272 bytes.

Measured with the pinned LLVM 23.1.6 sources, cross-compiled by Homebrew
Clang 23.1.5 on the [M5 Max host](README.md#the-usual-machine).
Ninja timed the ThinLTO link at 52 seconds and the final full-LTO link at
214 seconds (one observation each on a shared Mac). These are host build
times. Programs built inside Garden still use the same pinned flags.
To measure a new worker, build and pin its local package as described in
[the build guide](../running.md#build-dependencies), then run `gmake _build/loader.cpio`.
Use `wc -c` on the stripped worker and loader, and `llvm-size -A` on
the worker for section sizes. `gmake test-compiler-parity` compares the
guest's output for Hello and Home with the pinned Mac reference.
