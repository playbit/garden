# Working on Garden

Garden is an aarch64 operating system on which people build their own desktop,
game or app. Home and the compositor are programs on that substrate. Keep a
change that serves only one of them in that program.

- **Using the physical Pi 5?** Start with the [shared board guide](docs/pi5.md)
  for handoff, pairing across worktrees, UART, KVM and recovery.
- **Writing an app?** Write new apps in G. Start with the [G primer](docs/lang-primer.md).
  Use snake_case for multiword namespace components and their file or
  directory names, as in `std.wgpu.command_encoder`.
  Use `_build/lang` to read by name with `list src <namespace>`,
  `show src <definition>` and `find src <name>`.
- **Changing Garden itself?** Start with the relevant milestone and acceptance
  criteria in [the project design](docs/project.md#6-milestones-after-m0).
  The [vision](docs/project.md#the-vision) governs what Garden is for. Change
  it there, in a change of its own. M1 and later must preserve the
  [concurrency and movement invariants](docs/concurrency.md).

> **Delete superseded unreleased shapes** with their tests, docs and
> constants in the same change, without aliases, fallbacks or migration
> code. A person's stored data has a [written compatibility contract](docs/store.md).

## 1) Project overview

A **program** is a G function and what it reaches, or an app's C source. A
**binary** is a compiled program. A **cell** runs an app binary in an isolated,
single-threaded EL0 process. The Garden **image** is the Linux kernel and initramfs.
An **instance** is one running Garden with Bedrock, its store and cells.
[Architecture and vocabulary](docs/project.md#2-architecture)

| Working on | Where to look |
|---|---|
| G apps, Home, UI kit | `src/sys/` for system programs, `src/std/` for libraries, `src/tests/` for tests. Personal apps conventionally use a username, e.g. `rsms.pong`. [Home and the kit](docs/home.md) · [The scene](docs/scene.md) |
| G compiler and source graph | `lang/`, `src/prelude.g`, `apps/source.c`. [Language spec](docs/lang.md) · [Source graph](docs/source.md) |
| Bedrock, launcher, cell runtime | `bedrock/`, `cell/`, `linux/`. [Shared ABI](cell/sys.h) · [Syscalls](docs/syscalls.md) |
| C apps, shared libraries and tests | `apps/`, `lib/`, `tests/`. [Run recipes](docs/running.md#tests-by-subsystem) |
| Web host: Garden in a browser tab | `host/web/`, built with `gmake TARGET=web`. [Web host](docs/web.md) |
| Garden access point | [Wire protocol and interoperability vectors](ap/protocol.md) · [Guest client](ap/guest.md) |
| Mac runner, CLI, MCP, packaging | `host/macos/`, `host/macos/cli/`, `host/macos/skill/`. [Runner](docs/vzrun.md) · [Agent port and CLI](docs/m6.md#7-garden-on-the-mac) |

The foundation is ours. Mirror interfaces such as Linux UAPI and the Arm ARM.
Dawn stays on the host behind the GPU wire. The UI kit's Inter, Noto Color
Emoji and Noto Sans CJK JP faces carry their licences in [tools/ui-assets/](tools/ui-assets/).

## 2) Engineering principles (normative)

### 2.1 KISS

Use straight-line control flow, typed structs, explicit enum switches and local
error paths. Avoid metaprogramming and macro DSLs. Use an X-macro only where a
table is the honest representation.

### 2.2 YAGNI

Every new op, flag or option needs a caller in the same change. Add a layer
only when two callers need it. Refuse unsupported paths explicitly.

### 2.3 DRY and the rule of three

Extract a shared helper only after a stable pattern appears three times.
Duplicate small local logic when clearer. Both sides of the ABI include `cell/sys.h`.

### 2.4 Fail fast, explicit errors

Treat every byte from a cell as untrusted. Check IPA ranges, lengths, ops and
flags before use. Never silently broaden authority. An invariant failure in
Bedrock ends the process with a message. An unhandled cell fault ends that cell with a fault record.

### 2.5 Measurement is part of the work

Measure every change to the ring, doorbell, scheduling, fault handling or
mapping with `tests/hello` before and after. Add one new entry with machine,
kernel, host page size and nesting. Update or create a summary for each
affected benchmark in [current/](docs/measurements/current/) and link it
to the new entry. Routine measurements leave the README unchanged.
Read only the cited entries. Claims of speed need measurements and budget
changes must be explicit. [Measurement procedure](docs/measurements/README.md)

### 2.6 Tiger Style

Tier A (`abi/`, `bedrock/`, `cell/`) uses bounded loops, no recursion, functions of
about 70 lines or less, fixed limits and startup allocation. Keep allocation
off the steady-state cell-to-Bedrock path. Assert preconditions and postconditions
on both sides of a boundary. Check every syscall and ioctl result. Use fixed
widths, byte sizes unless named otherwise, and explicit narrowing. Build with
`-Wall -Wextra -Werror` and exercise UBSan and ASan where process mode allows.
The Makefile, docs and tools are Tier B. Apps, tests and examples are Tier C,
written in plain idiomatic code. [Tiger Style](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md)

### 2.7 A few simple composable parts

Garden should have as few "moving parts" as possible, where each part combines with other parts to form more complex behavior (in contrast to many specialized parts.) Each part is as simple as possible. We think hard about each part and how they combine and interact as an elegant system.

## 3) Agent workflow (required)

1. Read what you will change. For platform changes, read the project design
   and `cell/sys.h` first. For exception or mapping changes,
   read the applicable Arm ARM or Linux UAPI section and cite it in the code.
2. Name the milestone and acceptance criterion. Keep one concern per change.
   Fix nearby problems in separate commits and name each in the PR.
3. Keep the patch minimal under section 2.
4. Build, run `tests/hello` on the Garden image and exercise the acceptance
   criteria that changed. Use `background=1` for tests that open a Garden
   window on macOS so the current app keeps keyboard focus.
   Run on the Pi when available. Add a test only when
   the confidence justifies its upkeep. Remove obsolete tests with the
   behavior. Update docs only for what became new or untrue.
5. Keep every step buildable and runnable.
6. Before committing, the build passes with `-Werror` and hello runs. Fix
   failures before pushing or opening a PR. Serialize git index writes.
   Commit messages say what changed and why. Include the chat title in double
   quotes and the chat URI in inline code on one line in the PR description.

   ```text
   Chat "<chat title>" `codex://threads/<thread-id>`
   ```
7. Diagram mechanisms in design docs and PRs with Mermaid. Keep diagrams
   current and use `#59;` for a semicolon in an edge label.
   When a sketch would help explain how the parts work together, share a
   whiteboard-style illustration in the conversation as you start the work.
   Walk one concrete example through the parts and label what passes between them.
   Update the drawing as the design changes and include it in the PR description.
8. Keep run logs, dumps and screenshots out of commits unless requested.
   Check the staged diff. Put measured results in their own measurement
   entry and other run results in the PR.
9. Flag changes to the ABI, memory map, signal handler, launcher, kernel
   mapping interface or cell authority in the PR with exact line links and
   request human review.
10. Include before/after screenshots in the PR for changes to what is drawn.
    Use local-user's `gh` to attach screenshots to GitHub pull requests.
11. For a branch or PR review follow [the review procedure](tools/agent-code-review.md).
    On another author's PR, post the Find and Refute verdicts. On your own
    code PR, run the independent review loop and address findings. Reply to
    and resolve each addressed thread in the same round. Use at most one of
    `IN REVIEW`, `ISSUES` and `READY` according to that procedure. A
    docs-only PR gets `READY` when opened.
12. Remove task notes and completed milestone plans after moving still-current
    facts into permanent docs. Keep measurement entries.
13. When a person is following, say what you're doing before starting and
    give brief updates. Skip updates to another agent. Close with a short,
    self-contained recap.

## 4) Building and running

Build and boot from the repository root on an Apple silicon Mac with macOS 27 or later.

```sh
gmake
./run.sh _build/tests/hello.bin
```

Read the guest console for the greeting, sync and batch timings, and cell exit.
The Mac runner returns zero on guest power-off once console output drains.
A console shutdown or drain failure returns 1. During app development,
`tools/build-app.sh tests.hello.main` builds just the G test,
`tools/build-app.sh tests/hello.c` its C twin. Run `gmake` first in a fresh
checkout or after the script reports stale prerequisites. `gmake` builds no G
test and runs no host test. `gmake full` does both. CI runs the host tests.

For a particular test, VM option, store, or source graph operation, use the
[build and run guide](docs/running.md). Keep new recipes with their tests.

## 5) Code constraints

- The foundation is freestanding C11 and aarch64 assembly.
  `-ffreestanding -nostdlib -fno-builtin -fno-stack-protector`. No libc,
  compiler-rt or third-party code in Bedrock, the runtime or a cell. Implement
  required builtins in `cell/` or `bedrock/`.
- The cell runtime uses `-mgeneral-regs-only`. Apps may use SIMD.
- Keep guest memory map and ring constants in `cell/sys.h`, each with the
  reason for its value. Pointers crossing the boundary are `uint64_t` IPAs.
- The Makefile is the sole build for Garden. Use GNU make 4 or later.
  The repository and virtio-fs share are named `garden`.
  [Accepted build dependencies](docs/running.md#build-dependencies)
