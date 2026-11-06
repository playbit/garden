Garden is a clean-slate operating system for aarch64 in which every app is a
hardware virtual machine, the kernel is capability-based like the
Playbit runtime, the whole desktop is a queryable graph, and the software is
written by AI tools for people who are both its users and its developers.
Read [idea.md](idea.md) first. It is the design and the plan; this file is how
to work on it. [docs/concurrency.md](docs/concurrency.md) holds the invariants
that keep cells movable between machines; M1 and later must respect them.

> **Delete superseded unreleased shapes.** Nothing is released yet, so there
> are no compatibility obligations. When a shape (an op, a struct, a layout, a
> script) is superseded, remove it and its tests, docs and constants in the
> same change. Do not keep aliases, fallbacks or migration code for abandoned
> shapes. The exception is data a person has stored: once persistent objects
> exist (M2), their on-disk formats get a written compatibility contract before
> anyone keeps data in them.

## 1) Project overview

The system is a host **supervisor** (`sv`) that owns **cells**: one hardware VM
per app, running at EL1 with its own stage-1 page tables, talking to `sv` only
through shared-memory rings and a doorbell. Capabilities, memory objects,
channels, the scene graph and persistence all live in `sv`. The host is Linux
with KVM today; the design keeps that behind a thin layer so it can be replaced.

Everything at the foundation is ours: freestanding C and assembly, no libc, no
third-party code. Interfaces are not code: Linux UAPI headers, the Arm
Architecture Reference Manual and the KVM API document are fine to read and
mirror. The toolchain (clang, lld, llvm-objcopy) is a build dependency, not
part of the system.

Repository layout:

```
cell/sys.h             the ABI between sv and cells, single source of truth
sv/                   host supervisor (Linux/KVM); sv/linux.h is its syscall layer
cell/                 cell runtime linked into every app; cell/sys.h is the
                      interface between sv and cells, single source of truth
apps/<name>/          apps, each a flat binary image
build.sh              builds everything, nothing else does
docs/                 maintained documentation and measurements
```

## 2) Engineering principles (normative)

These are implementation constraints, not suggestions.

### 2.1 KISS

- Prefer straight-line control flow over cleverness. No metaprogramming, no
  macro DSLs, no X-macros unless a table is the only honest representation.
- Prefer explicit `switch` on an enum and typed structs over dynamic behavior.
- Keep error paths obvious and localized.

### 2.2 YAGNI

- Do not add ops, flags, config, command-line arguments or features without a
  concrete caller in the same change.
- No speculative abstractions. The layer that hides KVM exists because idea.md
  names a second host; nothing else gets a layer until it has two users.
- Unsupported paths are explicit: return a negative error or terminate with a
  message. Never a silent no-op.

### 2.3 DRY and the rule of three

- Duplicate small local logic when it preserves clarity.
- Extract shared helpers only after the third repetition of a stable pattern.
- `cell/sys.h` is the one shared thing by design. Both `sv` and the cell
  runtime include it; neither redefines anything in it.

### 2.4 Fail fast, explicit errors

- `sv` treats everything it reads from a cell as untrusted input: bounds-check
  every IPA, validate every op, reject unknown flags, never trust a length.
- A bug in `sv` terminates `sv` with a message. A bug in a cell terminates
  that cell with a printed fault record. Neither continues in a broken state.
- Never silently broaden what a cell can do.

### 2.5 Measurement is part of the work

- Any change on the cell-to-`sv` path (ring, doorbell, exit handling, MMU
  setup) is measured with `apps/hello` before and after, and the numbers go in
  `docs/measurements.md` with machine, kernel, host page size and whether the
  host was nested.
- Never label an unmeasured path as fast. Never relax a budget silently.

### 2.6 Tiger Style

The supervisor and the cell runtime follow TigerBeetle's
[TIGER_STYLE](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md),
which builds on NASA/JPL's "The Power of Ten". The rules, as they apply here:

- **Tiers.** Tier A: `abi/`, `sv/`, `cell/` (a violated invariant means a cell
  escapes, data is corrupted, or authority is bypassed). Tier B: `build.sh`,
  `docs/`, tooling. Tier C and exempt: `apps/` and examples; write those in
  plain idiomatic code without assertions or limits added just to satisfy this
  section.
- **Simple, explicit control flow.** No recursion. Every loop has an obvious
  bound. No function longer than about 70 lines.
- **Fixed limits, static allocation.** Every queue, table and buffer in `sv`
  and `cell` has a compile-time maximum. Allocate at startup; no allocation in
  steady state on the cell-to-`sv` path.
- **Assert.** Assert preconditions and postconditions. Pair assertions across
  a boundary (what the writer guaranteed, what the reader checks). An
  assertion failure terminates; it is never caught.
- **Handle every error.** Every syscall and ioctl result is checked. There is
  no `unwrap` in C; do not reinvent one with a macro that ignores results.
- **No undefined behavior as a feature.** `-Wall -Wextra -Werror`. Build with
  UBSan and ASan whenever process mode exists.
- **Names and sizes.** Sizes in bytes unless the name says otherwise. Fixed
  width integers everywhere. No implicit narrowing.

## 3) Agent workflow (required)

1. **Read before write.** Read `idea.md`, `cell/sys.h` and the code you are
   changing before editing. Read the relevant Arm ARM or KVM API section
   before touching MMU, exception or KVM code; cite the section in a comment.
2. **Scope.** One concern per change. Name the milestone (M0, M1, ...) and the
   acceptance criterion the change serves. No mixed feature + refactor + infra
   patches.
3. **Minimal patch.** Apply KISS, YAGNI and the rule of three explicitly.
4. **Test.** The test is running it: build, run `apps/hello` in the Linux VM
   (and on the Pi when available), check the acceptance criteria in idea.md.
   Add a test only when the confidence gained justifies its ongoing cost; a
   deliberate-fault app is a test, a unit-test framework is not (yet). Remove
   obsolete tests when removing behavior. Do not add tests whose only purpose
   is to keep deleted code absent.
5. **Incremental.** The program works at every step. A change that leaves
   `./build.sh` or `apps/hello` broken is not done.
6. **Version control.**
   - Commit messages state what changed and why in plain language.
   - Put the URI of the agent chat used for the change in every PR
     description as inline code.
   - Before committing, `./build.sh` passes with `-Werror` and `apps/hello`
     runs. Before pushing or opening a PR, every failure is fixed.
   - Serialize git index writes: never run `git add`, `git commit`, `git rm`,
     `git mv` or similar in parallel.
7. **Diagrams.** Include Mermaid diagrams in design documents and PR
   descriptions whenever there is a mechanism to explain: memory maps,
   protocols, exit handling, state transitions. Keep them consistent with the
   prose and update them when the design changes. Use `#59;` instead of `;`
   in edge labels.
8. **Keep task records local.** Do not commit run logs, benchmark dumps,
   screenshots or other execution artifacts unless asked. Summarize results
   in `docs/measurements.md` (numbers) or the PR description (everything
   else). Check the staged diff for artifacts before committing.
9. **High blast radius.** `cell/sys.h`, the guest memory map, the exception
   vectors, the MMU setup and anything that decides what a cell may touch are
   high blast radius. Flag changes to them clearly in the PR description with
   links to the exact lines, and ask for human review.
10. **Screenshots.** Once there is a compositor, include before/after
    screenshots for any change to what is drawn.

## 4) Building and running

Everything builds on macOS with Homebrew LLVM: the cell images for
`aarch64-unknown-none-elf`, and `sv` as a static `aarch64-linux-gnu` binary
that includes no host headers (`sv/kvm_abi.h` and `sv/linux.h` mirror what it
needs from the Linux UAPI). Only running `sv` needs Linux with `/dev/kvm`: the
Linux VM on the Mac for now, a Raspberry Pi 5 natively later. Apps are
written and compiled on the Mac; nothing compiles on the OS itself for now.

The Ubuntu VM below is M0 scaffolding. M1 replaces it with a kernel we build
plus an initramfs with `sv` as init (docs/m1.md section 1); as of M1 step 2
that image boots and `sv` runs as init, and step 3 moves the cells onto it
and retires the Lima VM. Do not grow dependencies on the distribution: no
packages beyond the toolchain, no scripts that assume Ubuntu paths or
services.

- **The Garden image (M1).** `linux/build.sh` builds the kernel
  (`_build/linux/Image`) from the pristine stable tarball with
  `linux/garden.config` on top of `tinyconfig`, on a case-sensitive volume
  it creates under `_build/`; `./build.sh` runs it when the kernel is
  missing or the configuration changed, and writes `_build/initramfs.cpio`
  (`sv` as `/init`, the images under `/apps`) and `_build/vzrun`. Boot:
  `_build/vzrun _build/linux/Image _build/initramfs.cpio "console=hvc0" 1024 4`
  (kernel, initramfs, command line, MiB, CPUs, optional directory to share
  as virtio-fs tag `garden`). `vzrun` exits 0 when the guest powers off and
  does not parse the console. Until step 3, `sv` as init prints one line and
  powers off; the cells still run in the Lima VM below.

- **Mac (M3 or later, macOS 15 or later): the `garden` Lima VM.** Config is
  `tools/lima.yaml`: Ubuntu 24.04 arm64, `vmType: vz`,
  `nestedVirtualization: true`, `~/playbit/garden` mounted writable at the same
  path as on the Mac, `clang`/`lld`/`llvm`/`linux-libc-dev` installed by the
  provision script, `/dev/kvm` world-accessible.
  - Create or start it and verify KVM: `tools/lima-up.sh`
  - Run a command inside it, from the repo directory:
    `limactl shell garden -- <command>` (the shell starts in the same directory
    because the mount path is identical on both sides)
  - Build on the Mac with `./build.sh`, then run in the VM:
    `limactl shell garden -- ./_build/sv apps/hello/hello.bin`
    (`limactl shell garden -- ./build.sh` builds there too, with its clang)
  - Stop: `limactl stop garden`
  - The kernel inside the VM uses 4 KiB pages; the Pi uses 16 KiB. Record
    which one a measurement came from.
  - If `/dev/kvm` is missing inside the VM, nested virtualization is off or
    unsupported (needs M3+, macOS 15+, Lima 1.0+). Fix that before touching
    code; it is not a code problem.
  - Cell images build on the Mac with a clang that has `lld` and the
    `aarch64-unknown-none-elf` target (Homebrew LLVM does; Apple's Xcode
    clang has no `lld`). They also build inside the VM, which is fine.
- **Raspberry Pi 5.** Raspberry Pi OS 64-bit; the default kernel uses 16 KiB
  pages and has KVM. Same build commands.
- **Build:** `./build.sh`, anywhere clang and lld are installed. It produces
  `_build/sv` (`sv/` is the source directory, so the binary cannot be `./sv`)
  and `apps/*/<name>.bin`. No make, cmake or cargo.
- **Run:** `./_build/sv apps/hello/hello.bin`, on Linux with `/dev/kvm`.
- **Measure:** `apps/hello` prints the synchronous and batched round-trip
  numbers. Record them per section 2.5.

Keep the codebase small, direct and easy to audit. Prefer a hundred lines you
can read in one sitting to a dependency.

## 5) Code constraints

- Strict C11 (`-std=c11`, freestanding) and aarch64 assembly.
  `-ffreestanding -nostdlib -fno-builtin -fno-stack-protector`. No libc, no
  compiler-rt, no third-party code. If a builtin like `memcpy` is needed, write
  it in `cell/` or `sv/`.
- Build dependencies beyond clang, lld and llvm-objcopy, accepted for now
  and to be replaced by tools we build ourselves. All on the Mac, all
  checked up front by the script that needs them, which names the package
  when one is missing:
  - For the kernel (`linux/build.sh`): GNU make and GNU sed from Homebrew
    (`make`, `gnu-sed`; macOS ships make 3.81 where the kernel needs 4, and
    the kernel's `arch/arm64/tools/gen-kernel-hwcaps.sh` uses GNU sed's `\+`,
    which BSD sed turns into a silently wrong header); flex and bison as
    shipped with the Xcode Command Line Tools; `curl`, `shasum` and
    `hdiutil` from macOS. Homebrew LLVM 22 ships lld as its own formula
    (`lld`). The kernel's host programs also include three libc headers
    macOS lacks, which `linux/host/` provides: `byteswap.h`, `endian.h`,
    and an `elf.h` that is the kernel's own UAPI `<linux/elf.h>` plus the
    few names it lacks (the tree's `include/uapi` is on `HOSTCFLAGS` for
    it), plus four host-only defines explained in the script. No patch to
    the kernel.
  - For the VZ runner (`build.sh`): `swiftc` and `codesign` from the Xcode
    Command Line Tools.
  - Nothing else.
- The cell runtime is compiled with `-mgeneral-regs-only`; apps may use SIMD.
- Code that runs before the MMU is on is written in assembly or compiled with
  `-mstrict-align` in its own file.
- All constants of the guest memory map and the ring live in `cell/sys.h` with
  a comment saying why the value is what it is.
- Pointers crossing the cell boundary are IPAs, carried as `uint64_t`, never
  as C pointers, and are bounds-checked by `sv` before use.
- The project is named Garden, and so are the repository directory
  (`~/playbit/garden`) and the Lima VM.
