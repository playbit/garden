# Kick-off prompt for the bundled compiler

Make a release Garden.app able to build and run an installed G function by
its source hash on a clean Apple silicon Mac. Own the compiler, SDK and
release packaging for the [Clicker sharing milestone](../../docs/sharing_plan.md).
Open a focused PR following AGENTS.md. The Home agent can work in parallel.

1. **Start with the newest stable upstream LLVM release.** On 2026-11-22
   it is `llvmorg-23.1.6`. Check upstream's latest stable release when you
   start, then pin its exact tag and verifiable source digest or commit for
   LLVM, Clang and LLD together. Subsequent builds must use that pin.
   Study `~/playbit/engine/pb-tools` and `~/src/compis` for single-executable
   packaging techniques. Leave pb-tools' LLVM 17 pin and binaries behind.
   [Latest upstream release](https://github.com/llvm/llvm-project/releases/latest) · [23.1.6](https://github.com/llvm/llvm-project/releases/tag/llvmorg-23.1.6)
2. Trace the pinned build from `garden run HASH client` through the bundled
   G frontend to generated C, runtime objects, linker script and flat cell
   binary. Build a small **macOS arm64 host executable** containing the
   compiler and linker functionality that path uses for the freestanding
   AArch64 target. Ship the matching Clang builtin headers and licenses.
   Resolve everything relative to the installed bundle. Keep the guest boot
   and supervisor unchanged. A clean installation must build offline.
   [Pinned build](../../host/macos/cli/mcp.swift) · [Build script](../build-app.sh) · [Linker script](../../cell/cell.ld)
3. Use the pinned backend and the same flags for release reference builds and
   the packaged SDK. Preserve the entry-address check and flat-binary layout,
   and keep the byte-for-byte Home and persistent-counter comparisons in
   packaging. If using LLD's raw output, compare it to extracting the flat
   binary from the same ELF link. Report the helper size, the before/after
   compressed zip size and cold build time for Clicker. Sign nested code
   before signing the bundle and use the existing notarize/staple path.
   [Build rules](../../Makefile) · [Package](../../host/macos/package.sh) · [Sign and notarize](../../host/macos/notarize.sh)
4. Exercise the normal installed-bundle path with an uncached Clicker build
   on a supported clean Mac without Xcode, CLT, Homebrew, a source checkout
   or an external SDK. For this track you may use the bundled CLI and a
   local pin. Run by source hash as a compositor client and click a square.
   A developer machine with a stripped PATH is a useful earlier check.
   Record which environment you actually tested. Give the Home agent the
   release zip or reproducible artifact location, revision, and results for
   the shared paste-a-hash test. Coordinate SDK packaging changes with the
   sign-in agent's changes to the packaged boot roles.
