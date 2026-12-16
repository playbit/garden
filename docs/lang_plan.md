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

### Retired builtin declarations

**Next for [Source recovery](source.md#when-the-language-changes).**
When reading a graph, keep a namespaced function declaration in the
name table even if this compiler lacks its implementation. Report `E032`
when checking the declaration, the whole tree or a program reaching it.
Never grant builtin behavior by spelling alone. Keep prelude rules,
ordinary file diagnostics, duplicate checks and binding verification.

Exercise `show`, `list`, `diff`, export, edit and [merge](source_plan.md#keeping-personal-work-across-updates)
with `open`, `read`, `write` and `duplicate` absent from the Mailbox
builtin table. Refuse a contradictory stored binding. Verify that
adding a nearer name cannot silently redirect an existing reference.
Use the ordinary checker and merge engine. Keep retired operations deleted.

### Scope of checking

**Experiment.** Break one program beside two independent programs.
Trace which operations need a valid whole tree, especially the app
index, named hashes, publication, sync and builds from a pinned closure.
Compare today's checked commits with checking affected programs and
with checking only a selected program at build time. Include a change
to a shared dependency. Record what work disappears and what new
dependency tracking or index semantics each choice would require.
Keep the checked-commit contract during the experiment.

### Stored syntax

**Experiment.** Try a real grammar change. Can both surface spellings
produce the same [stored form](source.md#3-identity-text-code-and-source-hashes)
with identical bindings and hashes? If the new reader cannot verify the
old text, use a compatible reader to prepare a revision both understand.
If neither can do that, preserve the original objects and convert the
affected definitions explicitly. Replaying short names in a different
namespace can change their meaning. Check for that before adopting a
conversion. Defer format changes until a concrete case requires one.

### Channel boundaries

For [B2](cells_plan.md#independent-readers) and G4, pass typed ends
in ordinary G arguments. Keep [native adapters](../src/std/mailbox.g)
where a device or a foreign peer dictates the wire format. As each
caller moves, delete obsolete builtins, lowering, tests and docs together.

- Try decoding the gateway's short and full boot records at the protocol
  boundary. Preserve length and attachment checks. Retire `padded` if
  the [gateway](../src/sys/gateway.g) no longer needs runtime support.
- For each remaining operation record its caller and what ordinary
  Channels cannot express. A pending submission can outlive the call.
  A nonblocking `select` that declines leaves no pending value. Preserve
  ownership, error reporting, batching and backpressure when comparing.

### Completion dispatch

Finding a Channel by the handle in a CQ event is separate from finding
aliases. Measure [dispatch](../lang/crtbedrock/events.c) with the target
early and late in the table. Compare the bounded scan with a small local
index that checks the full handle. Only if the cost warrants it, try an
opaque request context echoed on the completion. Check stale events
after slot reuse, batching, cancellation, close and moves. Count lookup
work, bytes per cell and doorbells. Keep the scan if it wins overall.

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
