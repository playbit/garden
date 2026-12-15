# Implementing G

The remaining language milestone is A9, porting the cell runtime one file
at a time. The [G specification](lang.md) defines shipped behavior and the
[G primer](lang-primer.md) covers building and running an app.
The [syntax comparisons](historical/lang_research.md) record the original token counts.

## 1) Decisions the plan rests on

Settled here unless marked as open.

- **The compiler is shared.** The Mac tool uses the host's libc.
  The Makefile builds `_build/lang` with `-Wall -Wextra -Werror`, no
  third-party code, one arena per compile released at exit, and trapping UBSan.
  The internal native unit tests also run with ASan. It is Tier B (AGENTS.md 2.6): plain code with
  bounded recursion. The source cell links the G compiler front end and
  graph library with the freestanding shim in `lang/cell/`. The Mac
  tool emits C. The repository build and the SDK use `lang mains src`
  to discover each namespace’s `main` function. [Source plan, G1 and G2](source_plan.md#where-they-meet)
- **It emits one C11 file per program** against `cell/`, compiled with the
  cell flags and linked with `cell/*.o` and `cell/cell.ld` as a C app is
  today. The C compiler is trusted. The emitted C has no undefined
  behavior by construction: `__builtin_*_overflow` for checked arithmetic,
  explicit wrapping functions, no pointer arithmetic the checker has not
  bounded, no uninitialized value.
- **Every number stays in `cell/sys.h`.** The emitted C includes it. The
  compiler holds the `sys` surface (op name to signature) and parses no
  header.
- **One build mode.** Every check is on. A release mode with checks off
  comes with a measurement that says it is worth having.
- **Tests are programs.** Each `lang/test/<name>.g` fixture records its
  expectations in comments. `-- expect: ok` means the checker succeeds
  without diagnostics. A `-- expect: <diagnostic line>` records an expected
  error. On the Mac, `gmake _build/lang.ok` runs `lang/test.sh` to check
  diagnostics and formatting and compile the emitted C with the cell flags.
  `gmake _build/lang-link.ok` links the resulting objects with the cell
  runtime. A `-- run: <line>` records expected guest output. Checking that
  output requires a separate Garden boot. [Build and run guide](running.md#tests-by-subsystem)

## 2) The compiler

```mermaid
flowchart LR
  T["text, .g files"] --> L["lex"] --> P["parse#59; nodes in one arena, indices not pointers"]
  P --> F["fmt#59; the canonical rendering"]
  P --> N["names#59; order-independent, content hashes"]
  N --> C["check#59; types, binding, narrowing, exhaustiveness, discard, no recursion"]
  C --> S["stacks and roots#59; stack assignment, root inference, flatness"]
  S --> CO["coroutines#59; suspension inference, state machines"]
  CO --> E["emit#59; C11, the sys surface, the scheduler"]
  E --> CL["clang and lld, the cell flags"] --> B["name.bin"]
```

The compiler indexes nodes in a shared arena. Each pass consumes the
previous pass's result. A whole-program build must emit identical C for
identical input. The [host driver](../lang/main.c) and the
[source cell](../apps/source.c) share the front end.

| Step cited in code | Implementation and contract |
|---|---|
| A1–A4 | Lexer, parser, canonical renderer, type checker, stack assignment and C emitter. [Syntax](lang.md#2-syntax) · [Compiler checks](lang.md#5-what-the-compiler-proves-and-says) |
| B1, A5 | Per-cell data stacks and growable values. [Runtime layout and grants](stacks.md) |
| A6, A6b | Coroutine frames, task handles, local channels and per-coroutine stacks. [Coroutines](lang.md#coroutines) |
| A6c–A6e | Boot endpoints, flat messages, checked decoding, named construction and buffered printing. [Definitions](lang.md#definitions) · [Messages](lang.md#messages-are-flat) |
| B2, A7 | Mailbox channels, capability transfer and same-binary workers. [Bedrock protocol](mailbox.md) · [Cells](lang.md#cells) |
| A8a–A8c | Fixed and growable persistent roots, stored schemas and conversion. [Persistent roots](lang.md#persistent-roots) · [Schema changes](lang.md#a-type-that-changed) |
| A8e–A8g | Starter-bound reads, owned object fields, named workers and program spawn. [Bound roots](lang.md#persistent-roots) · [Owned fields](lang.md#owned-object-fields) · [Spawn](mailbox.md#6-cell_fork-and-the-cell-object) |
| A10 | Source operations live in the [source graph](source.md#6-the-operations). |
| A11, A12–A12c | Array types and slices in memory, in roots and across cells. [Types](lang.md#types) · [Slices](lang.md#slices) |

## 3) Remaining work

### Program entry parameters

**Experiment.** Prefer a direct [owned argument](system.md#what-a-program-needs)
if it simplifies the whole launch path. Today [`prog T`](lang.md#definitions)
describes a message. The checker [walks reachable definitions](../lang/call.c)
to recover the boot type from `endpoint T`. An initial prototype replaced
that search with signature inspection. It ran one worker in three ways,
each with its own reader.

```g
fn worker input rchan Request = { ... }

spawn coro worker input
spawn cell worker input
spawn prog worker input
```

The prototype still recognized particular external port and service
record layouts in the emitter. Compare two ways to remove that special
case and implicit acquisition. Keep G4 moving independently.

| Entry | B · explicit endpoint | C · direct value, preferred |
|---|---|---|
| No argument | Supply nothing | Supply nothing |
| Producer taking `wchan int` | Move the writer | Move the writer |
| Sketch taking several grants | Queue one `Resources` and move its reader | Move `Resources` directly |

In both, make a program value describe its actual argument type,
including the direction of nested endpoints. Distinguish a callable
parameterless program from an opaque binary and a byte protocol. Check
decoded program values at resolution. Preserve ordinary streams, early
delivery and genuine duplex C peers.

For C, try the existing [Channel value rules](lang.md#channels-across-cells)
and bounded attachment transfer. Deliver the argument into the entry
frame once. A record needs no queue, initial receive or waiting sender.
Measure the storage needed during admission and after entry. Avoid
reserving a maximum message in every cell. Keep the ABI open until
the experiment establishes the smallest representation. Check whether
this removes the pending endpoint slots, `SYS_CELL_GRANTS`, the service
envelope and the library's global grant cache. Count any new adapters
against those savings.

Keep [resource selection](system.md#bind-a-shared-program) with the
caller. For each experiment, expose enough of the checked entry to
explain how a launcher built earlier could supply a new program's
argument. Distinguish declared types from their erased wire layouts.
In B, a reader alone cannot tell the launcher whether to queue one
record or leave the stream open for future requests. Include the cost
of any convention needed to make that choice. The [Source trial](source_plan.md#launching-an-unfamiliar-program)
can use small fixtures independently of the delivery ABI.

```mermaid
flowchart LR
  L["Launcher builds window and drawing grants"] --> B["B · queue one record"]
  L --> C["C · transfer one record"]
  B -->|Move reader| R["Receive once"]
  R --> A["Sketch owns the resources"]
  C -->|Enter directly| A
```

Compare against current main on the same machine.

- Measure empty, reader, writer, mixed optional grants and maximum
  transfer starts. Include repeated replacement, latency, bytes copied,
  peak and retained memory, Channel slots, binary size and code removed
  across the compiler, runtime, Bedrock and callers.
- Preserve [one-time ownership](cells_plan.md#24-take-the-boot-endpoint-once).
  Register endpoints before globals can poll. Drop the last reader
  while the worker is still alive. Check absent and excessive grants,
  wrong direction, type mismatch, nontransferable values, cancellation
  and failure after partial preparation. Dispose of each move exactly
  once. Ordinary spawn may consume a refused argument. Independent
  start must leave the caller's grants available for retry.
- Exercise the [two launch paths](system.md#two-ways-to-start-a-program),
  desktop service grants, catalog resolution and staged offline boot.
  Verify old pinned systems still boot and incompatible combinations
  fail before transfer. List remaining adapters and ABI costs. Choose
  one convention before updating the language specification.

### A9 The raw subset and the runtime in the language

- **Builds:** `raw fn`, `asm` with named operands as the C compiler's
  inline assembly, `at`, `align`, `section`; the refusal of `raw` outside
  the runtime package; C symbol names for entry points and for `memcpy`
  and `memset`, which the compiler emits calls to. Port the runtime one
  file per measured change, beginning with `cell/window.c`. Keep the
  assembly entry and the syscall stubs in `cell/start.S` and `cell/task.S`.
- **Observable:** every Garden app still runs with the new runtime.
- **Measured:** hello after each file, within noise of before, since the
  ring code is the path.
- **Deletes:** each C file as it is replaced; `cell/cell.h` with the last
  C app.

The parser accepts the raw forms. Emission currently reports
`E031`. [Raw code](lang.md#raw-code)

## 5) Not in this plan

A self-hosted compiler, a rewrite of Bedrock in G and the Pi are separate
project decisions. The existing source cell embeds the C front end, and
Garden already runs cells as isolated EL0 processes. [Project milestones](project.md#6-milestones-after-m0)

Other deferred language work includes read-only references and explicit
`move` on send.
