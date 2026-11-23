# 2026-11-22, M13 bundled compiler, release zip and cold Clicker build

| Size | Bytes |
| --- | ---: |
| Stripped macOS arm64 helper, Developer ID–signed | 41,966,160 |
| Compressed Garden.app at `be32d532` | 9,246,335 |
| Compressed Garden.app with the bundled compiler | 27,918,692 |
| Increase before stapling | 18,672,357 |
| Final stapled release zip | 27,920,086 |

The baseline and compiler builds used the same sign-in-capable starter root,
Developer ID identity and `ditto -c -k --keepParent --norsrc --noextattr`.
The comparison uses Apple's submission zip before stapling. The earlier
four-tool LLVM executable at `09ef534a` was 63,002,960 bytes. The ELF-only
helper saves 21,036,800 bytes (33.4%). It links libSystem and libc++.
In the Mac link map, Clang semantic analysis and AST account for 7.6 MiB,
and the AArch64 code generator and machine descriptions for 5.7 MiB.

| First build of the Clicker pin in a fresh profile | Elapsed |
| --- | ---: |
| Installed CLI and windowed Garden on physical M4 Pro | 705 ms |
| Installed CLI in a tool-free macOS guest on M5 Max, with its Garden instance on the host | 865 ms |
| Installed SDK alone in the same guest, all networking denied | 640 ms |

Each Mac ran macOS 27.2 (26B123) on arm64 with 16 KiB host pages. Garden
ran Linux 7.3.3 with four CPUs, 2 GiB and 4 KiB pages. Each timing is one
observation. The CLI reports source export plus compilation. The SDK-only
measurement used `/usr/bin/time -p` and the verified Clicker closure. The
program binary was absent at the start. Filesystem caches were not flushed.

The physical Mac has Xcode, Command Line Tools and Homebrew installed. A
process sandbox denied the hash command and its children access to those
paths and outbound IP networking. The disposable macOS guest had no
developer tools, Homebrew, source checkout or external SDK. It reported
`kern.hv_support=0`, so its CLI reached Garden on the physical host over
a forwarded private socket. Both CLI runs clicked square 10 and observed
its new colour and label. All three builds produced the same 75,016 bytes,
SHA-256 `2a472c4da3b9bd007abf57c1654286051a267c253a005f3ed54cd35b490234e2`.

## Where the helper bytes go

| Live code and data in the signed helper | MiB |
| --- | ---: |
| Target-independent LLVM, including IR, optimizers and generic code generation | 16.14 |
| Clang, including 4.67 MiB of semantic analysis, 2.88 MiB of AST and 2.52 MiB of IR generation | 14.69 |
| AArch64, including instruction selection, machine descriptions and assembly parser | 7.05 |
| LLD ELF and common linker code | 0.76 |
| Garden entry point, linker-generated data, alignment, Mach-O metadata and signature | 1.38 |
| **Total** | **40.02** |

The macOS linker map assigns live symbols in file-backed sections to their
input archives. Zero-fill sections and duplicate symbol addresses are
excluded. The last row before the total includes the remaining file bytes.

## Generated-C-only experiments

| Clang build, same ad hoc signature for each | Helper bytes | MiB saved |
| --- | ---: | ---: |
| Production configuration | 41,948,000 | — |
| C++ language modes fixed off | 41,502,048 | 0.43 |
| Objective-C language mode fixed off | 41,881,952 | 0.06 |
| Both fixed off | 41,435,984 | 0.49 |
| Both fixed off, with 23 language-specific translation units pruned | 39,816,160 | 2.03 |

The installed helper already selects C11. For the first three experiments,
reads of Clang’s C++ mode bits (including the standard versions) and/or its
Objective-C bit returned constant zero. Each build used the production
target, optimization, dead stripping and strip step. All sizes in this table
use the same timestamp-free ad hoc signing identity.

The last experiment replaced out-of-line definitions in selected Clang
template, concept, C++ declaration and expression, coroutine and Objective-C
parser, semantic analysis and IR generation files with diagnostic stubs.
Of 1,209 candidate definitions, generated C reached 50, including
`Sema::ActOnFinishFullExpr` and `SemaObjC::CheckTollFreeBridgeCast`.
Those kept their bodies. With the other 1,159 stubbed, all 144 generated C
inputs produced byte-identical objects and flat binaries, including the
75,016-byte Clicker above. The compressed helper saved 1.17 MiB with
DEFLATE level 6. This measures one prototype on this corpus. Clang’s AST
dispatch and code shared with C survive. A supported frontend fork would
need to preserve those paths for future generated C as well. Garden ships
the production configuration.

## Fetching the compiler for a release build

The arm64 Mac `.tar.xz` is 28,057,052 bytes. On the M5 Max above, a clean
release build fetched it over HTTPS, verified SHA-256 and unpacked it in
3.6 s. A second release build used the cached package with curl, CMake and
Ninja blocked. The builder’s reference executable stays under `_build/deps`.
The helper, SDK and notices reproduced the tested Home release.
