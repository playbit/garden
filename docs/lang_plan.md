# Implementing the Garden app language

Status: plan, 2026-11-06. [docs/lang.md](lang.md) states the language; this
file is the order in which it gets built and what each step proves. docs/project.md
section 7 keeps the app language open until there is a second app. The
first three steps run on the Mac alone and touch nothing in the OS, so they
are the cheap way to find out whether the language holds up before the OS
changes for it.

## 1) Decisions the plan rests on

Settled here unless marked as open.

- **The compiler is a Mac tool.** `lang/` is C11 with the host's libc,
  built by the `Makefile` to `_build/lang`, with `-Wall -Wextra -Werror`, no
  third-party code, one arena per compile released at exit, and ASan and
  UBSan on under the tests. It is Tier B (AGENTS.md 2.6): plain code with
  bounded recursion rather than none. A compiler in the language, running
  in a toolchain cell, is a later bet (lang.md 7). Settled 2026-11-06:
  the directory is `lang/`, the binary `_build/lang`, the source extension
  `.g`, and the language's working name is glang.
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
- **Tests are programs.** `lang/test/<name>.g` holds a program and its
  expectation in comments: `-- expect: <diagnostic line>` for what `check`
  must print, `-- expect: ok` for silence, `-- run: <line>` for what the
  program prints on the Garden image. `lang/test.sh` runs the check tests
  on the Mac, fast enough to run on every build, and the `Makefile` runs it
  after building the compiler, so a compiler that fails them builds no app; the run tests
  are images, booted together in one `run.sh` since several images run as
  several cells. Open: whether expectations in the file beat files beside
  it.
- **Channels inside a cell come before the mailbox ABI.** lang.md 4 says
  one channel kind everywhere, through `sv`, with an in-cell path as an
  optimization to measure. The build order is the reverse: the scheduler
  implements channels between coroutines first, with Go's semantics, so
  the language does not wait on an ABI change; the mailbox then carries
  the same semantics across cells, and the in-cell path stays as the
  measured fast path. One semantics, two steps.
- **`raw` comes last, with a caller.** The `raw` subset (lang.md 2) lands
  when the first file of `cell/` is rewritten in the language, not before
  (AGENTS.md 2.2).
- **Persistent roots wait for M2** and follow its model: a root is a blob
  of declared capacity, named from the root block, mapped where the
  runtime chooses (lang.md 3).
- **Superseded shapes go, once the language is stable.** A C app and its
  twin in the language build side by side (`apps/hello.c` and
  `apps/hello.g`, to `_build/apps/hello.bin` and `_build/apps/hello.g.bin`),
  so that nothing in the OS waits on the language; the C apps go together
  when the language is stable, not one by one as their twins land
  (settled 2026-11-07). Each `cell/` C file goes when it is rewritten.
  The C API in `cell/cell.h` lasts as long as the last C app.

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

One pass per concern, each a file, each reading the arena the previous
pass left. Nodes are indices, so a definition's subtree can be hashed,
rendered and compared without pointers, which is what the store needs
later. Everything is whole-program and deterministic: the same input
gives the same C, byte for byte, with no table iterated in address order.

```
lang/main.c       the commands: fmt, check, build; later show, put, find
lang/lex.c        tokens into a fixed array
lang/parse.c      recursive descent with a nesting limit; the grammar of lang.md 2
lang/ast.h        node kinds and the arena: the one data structure
lang/fmt.c        the renderer: one definition per unit, 100 columns, two-space wrap
lang/names.c      resolution of top-level names and the hash of each definition
lang/types.c      types interned in a table; literals typed by context; monomorphization
lang/check.c      the rules of lang.md 2 and the diagnostics of lang.md 5
lang/const.c      named constants folded with checked arithmetic, and the zero values of types
lang/stacks.c     the memory model of lang.md 3: shapes, flatness, descriptors, the count
lang/roots.c      its walk of one instance: stacks assigned, roots, links, shrinking
lang/co.c         the coroutines of lang.md 4: which functions suspend, the roots and their stack needs
lang/emit.c       C emission: the types, the instances, the scopes and frames
lang/cexpr.c      the expressions and statements as C
lang/ccall.c      the calls, the inlined blocks, the builtins and the sys surface
lang/cstack.c     the variable-size values on their data stacks
lang/cco.c        the coroutine forms as C: the roots as state machines, go, await, the channel ops
lang/cmsg.c       messages and bytes as C: endpoint, decode and its generated checks, encode, sendraw, store, load, sha256
lang/crt.c        the generated runtime: the frames, the channels, the scheduler
lang/crtsv.c      its side toward sv: channels across cells, the events, spawn, a spawned cell's entry
lang/sys.c        the sys surface: op name to signature
lang/lib/prelude.g   what print expands to, and what the third app needs
lang/test.sh      runs lang/test/*.g
```

A shape to start from, not a contract: a file splits when it passes about
a thousand lines, and nothing is added for a step that has not come.

## 3) The steps

Two tracks. Track A is the compiler, on the Mac. Track B is what the OS
gains for the language, on the Garden image, each step with a design note
in `docs/` before code since each changes the ABI or the MMU. The first
version of the language is A1 to A6 with B1: enough to write the second
app as coroutines in one cell. Everything after is driven by the OS's own
milestones.

```mermaid
flowchart LR
  A1["A1 front end, renderer"] --> A2["A2 checker"] --> A3["A3 stacks and roots"] --> A4["A4 C emission, hello"] --> A5["A5 growable values"] --> A6["A6 coroutines, channels in a cell"] --> A6b["A6b handles, stacks per coroutine, any value sent"] --> A6c["A6c the second app#59; the boot channel, bytes"] --> A6d["A6d zero defaults, constants"] --> A6e["A6e print, one WRITE"] --> A7["A7 actors across cells"] --> A9["A9 raw, the runtime in the language"]
  B1["B1 data stacks in cell/"] --> A5
  B2["B2 mailbox Channels, SPAWN"] --> A7
  M2["M2 persistent blocks"] --> A8["A8 persistent roots"]
  A5 --> A8
  A2 --> A10["A10 the store's operations"]
```

Each step is one change (AGENTS.md 3): `make` passes and
`apps/hello` runs at its end. A step names what it builds, what can be
observed when it is done, what is measured, and what it deletes.

### A1 Front end and renderer

- **Builds:** the lexer; the parser for the whole grammar of lang.md 2,
  the forms later steps do not implement included, since the grammar is
  the cheap part and the renderer needs all of it; the renderer; `lang
  fmt file.g`, which prints the canonical form, and `tools/format.sh`
  writing it back as it does for C.
- **Observable:** every example in lang.md and lang_research.md parses,
  and rendering is a fixed point: render(parse(render(x))) is render(x). A
  syntax error is one line in the format of lang.md 5, with the
  definition and the statement index. `lang/test/` has one file per
  syntax rule, with the error lines each wrong form must produce.
- **Measured:** the token count of the canonical rendering of lang.md's
  examples, counted as lang_research.md 1 counts, recorded there. The
  renderer's choices, one definition per line up to 100 columns, are
  judged by that number, and the one-statement-per-line question of
  lang.md 8 is answered by it rather than by taste.

### A2 Checker

- **Builds:** resolution of top-level names in any order; the types of
  lang.md 2 with literals typed by context; generic parameters by
  monomorphization at each distinct use; trailing blocks as compile-time
  function values that cannot escape; the binding rules of "Binding and
  references" (what `let` and `var` copy, when a `var` retargets, `ref`
  and `copy`); narrowing of `opt` under `if`, `assert` and `match`;
  exhaustive `match`; the rule that a `bool` or `opt` result cannot be
  discarded; `return from`; two results; the call graph, where a cycle is
  an error since there is no recursion; the diagnostics of lang.md 5;
  `lang check file.g` and `lang check file.g name`.
- **Observable:** `check` is silent on every example and prints one line
  per error on the corpus of wrong programs in `lang/test/`: a
  non-exhaustive match, a discarded `send`, a `let` reference assigned, a
  recursive function, a block that escapes, a `return from` with no such
  caller.
- **Not yet:** roots and bounds (A3), suspension (A6).

### A3 Stacks and roots

- **Builds:** the static half of lang.md 3. Which values are fixed-size,
  sized and growable; the assignment of every variable-size value to a
  data stack of its own while it is live, so that the growable one on a
  stack is on top, with each instance's stacks numbered from a base above
  its callers' and the count computed over the call graph; the 64-stack
  limit; every reference's root and the rule that a reference may not
  outlive its root, be stored where it would, or be kept across a trim
  of it; a `link` target in the same array or pool, and a copy of a value
  with links pinned; flatness of message types and of persistent roots;
  the descriptor of each message type, its capabilities' offsets.
- **Observable:** `check` prints, when the program is clean, the stack
  report of lang.md 5 on stdout: the program's count, each root and
  global's stack, each instance's stacks and what is on them. The corpus
  has the binary tree of lang.md with its report, a reference returned
  past its root, a reference stored into a value that outlives it, a
  growable value shrunk under a live reference, two growable locals live
  at once (two stacks), a message with a `view` in it, a link across
  arrays, a volatile reference linked from a persistent root, a program
  over the stack limit.
- **Why it is its own step:** this is where the memory model meets real
  programs. If the one-resizable-on-top rule rejects programs the examples
  need, the design changes here, before any code is emitted. Done
  2026-11-06: the rules held on every example; what they left open is
  settled in lang.md 3, "What the compiler settles".

### A4 C emission and hello

- **Builds:** C for everything fixed-size: the integer and float types,
  `bool`, `rec`, `enum` as a tagged union, `fix`, `match`, `if`, the
  loops, functions, globals, two results, `assert`, and `panic`, which
  writes its message with `WRITE` and then takes the `brk #0` path
  `cell_assert` takes today, so the record's ELR names the panic site; the
  `sys` surface over
  `cell/sys.h` with pushed calls flushed by one doorbell as `hcall_push`
  and `hcall_flush` do; `ticks` and `hz` as the runtime's counter reads;
  `print` by expansion into the prelude's functions; string literals as
  static `arr byte`. The `Makefile` builds `_build/lang`, runs the tests,
  which compile the C of every clean program with the cell flags, then
  builds each `apps/<name>.g` through `_build/obj/apps/<name>.g.c` with
  the cell flags and links it as a C app is linked, to
  `_build/apps/<name>.g.bin`.
- **Observable:** `apps/hello.g` prints the lines `apps/hello.c` prints.
  `apps/panic` in the language ends with a fault record whose ELR is the
  `panic`, after its message. `apps/fault` stays in C: a load from
  address 0 has no form in the language until A9, where it becomes a
  test of the runtime package.
- **Measured:** hello's synchronous and batched numbers, three boots
  each, against `apps/hello.c` on the same machine and kernel, recorded
  in measurements.md. Within noise is the acceptance; the generated ring
  code is on the path.
- **Deletes:** nothing: `apps/hello.c` stays beside its twin (section 1).
- **Done 2026-11-07:** everything above, with `lang build file.g`
  printing the C and the refusals `E027` to `E032` of lang.md 5 for what
  is a later step's. Each instance of a function is a C function, except
  one with block parameters, which is inlined at its one call site with
  its blocks inlined where it calls them, so a block reads the caller's
  locals as C variables. Views of a `fix`, slices and `for` over them
  came with it, since `write` takes a view and the prelude's printers
  write a slice of a digit buffer; `nop` returns the slot's result, so
  that a program can read it and make the call synchronous; `trunc` is
  the one numeric conversion, for the float printer. What A5 needs from
  here: the item table of `struct stacks` is unread, the stack count is
  not yet a symbol, and the C of a growable local is where B1's stacks
  meet `declare_local` in `lang/cexpr.c`.

### B1 Data stacks in the cell runtime

Tier A, C and assembly, high blast radius: the MMU setup and the exception
vectors. Its design note settles the table layout, with the Arm ARM
sections cited in the code.

- **Builds:** the level-1 table moves from the image's constants to
  `.bss.pgtable` beside the window's tables and `cell_init` fills it: the
  three entries of today plus, for each of the stacks the program declares
  through one symbol, a level-2 table page from the pool at entry
  4 + 2k, entry 5 + 2k left invalid as the guard. The data-abort path in
  `cell/vectors.S`: a Data Abort from the current EL with a translation
  fault at level 2 or 3 and `FAR_EL1` inside a stack's usable GiB maps one
  page from the pool, `dsb`, `eret`; anything else takes today's path to
  the fault record. `cell/stack.c`: the pool, a fixed array of page
  numbers from the end of `.bss` to 1 MiB below `SYS_STACK_TOP`, which
  makes the native stack a constant 1 MiB; `cell_stack_trim`, valid to
  invalid with `tlbi` by VA. The constants and their reasons in
  `cell/sys.h`; `cell/cell.ld`'s stack assertion becomes the pool's.
- **Observable:** `apps/stack` in C declares two stacks, writes 1 MiB on
  one and a page on the other, trims, and reads back. `apps/guard`
  touches the guard GiB and ends with a fault record; the run ends.
- **Measured:** one page-in fault inside the cell, in ticks; a first touch
  of a RAM page never touched before, which also faults at stage 2, with
  and without `sv` pre-populating the memslot; growing by 1 MiB. The
  numbers set the pages-per-fault constant. hello before and after, since
  the vectors and the MMU setup changed.
- **Done 2026-11-07**, with [docs/stacks.md](stacks.md) as the note and
  three changes to the shape above. The level-1 table stays a constant in
  the image: it is on the walk of every address from the moment the MMU
  is on, before `.bss` exists, so it cannot live there; instead its
  entries 4 + 2k point at 64 level-2 tables in `.bss.pgtable`, 256 KiB,
  one per possible stack, and the handler refuses an undeclared stack by
  the count. The declaration symbol is `const uint32_t cell_stack_count`,
  weak and 0 in `cell/stack.c`, so that no C app changed. A stack page
  has RAM's attributes with execute never. The numbers (measurements.md,
  "lang B1"): a page-in is 106 ns, growing by 1 MiB 23 µs, on RAM the
  cell has touched; on fresh RAM the host's own first touch costs about
  2 µs for every second page and 750 µs per 2 MiB block, which
  pre-population by `sv` would only move to startup, so `sv` is
  unchanged and `SYS_DATA_STACK_PAGES_PER_FAULT` is 1. hello is within
  noise. What A5 emits: the symbol, bases from the two constants, and
  `cell_stack_trim(k, top)` for the explicit `trim` only, since a scope's
  exit stores nothing.

### A5 Growable values

- **Builds:** `arr`, `vec`, `bound`, `view`, `packed`, slices and ranges,
  `push` returning `ref T`, `len`, `trim`, `for x in xs`, `copy`, `link`
  as an offset, construction into a `vec`, bounds checks on every index
  and their removal where a linear fact proves them, the stack-count
  symbol B1 reads, `cell_stack_count`, defined from `st->count`, with
  stack k at `SYS_DATA_STACK_VA + k * SYS_DATA_STACK_STRIDE` and
  `cell_stack_trim` for the explicit `trim`; a scope's exit stores
  nothing, since each stack holds one value at its base and its length
  is the top. Generated code writes past the length and adds one, with
  no check: B1's handler makes that safe.
- **Observable:** the binary tree of lang.md in `apps/tree`, with an
  in-order walk that checks the order; `apps/memory` and `apps/readonly`
  in the language, `map` returning a `view byte` rooted at the handle.
- **Measured:** growing a `vec byte` to 1 MiB against B1's raw number.
  Generated code should add nothing measurable; the number is recorded
  either way.
- **Deletes:** nothing: the C apps go together once the language is stable
  (section 1), and `apps/memory.c` checks what its twin cannot say.
- **Done 2026-11-07:** everything above except `apps/readonly` in the
  language, which needs a capability sent to itself masked to READ:
  `sendraw` is A7's and carries no rights for its gift, so the twin moves
  to A7 and `apps/readonly.c` stays. `apps/memory.g` creates, maps, fills
  and reads back the same object and maps the handle again; the hex
  handle and address and the four refusals the C app checks have no form
  in the language (a capability is opaque, a view has no address,
  `memcreate` and `map` end the cell on failure), so `apps/memory.c`
  stays beside it. The shapes: a variable-size value is at the base of
  its stack and reached through a pointer to its fixed prefix, an `arr`
  or `vec` its length then its elements, a `packed` value the enum's
  layout cut at the live variant; the tops are kept nowhere, since one
  value per stack makes a stack's top the end of its value; every element
  is fixed-size and a variable-size field is last (lang.md 3, "What the
  emitter settled"). Bytes on a data stack handed to `WRITE` go through a
  page of RAM, since a stack is an address `sv` does not know. Measured
  (docs/measurements.md, "lang A5"): 1 MiB of `push` on a `vec byte`
  costs 1.2 ms with the pages mapped, 1.15 ns a push; the 256 page-ins
  are inside the noise of that loop (-50 to +16 µs between a fill after
  a trim and one on mapped pages), where B1 measured them alone at 22 to
  23 µs; the index check costs a tenth of a nanosecond per element, so
  every check stays and the removal waits for a program where that is
  measurable. `apps/grow.g` takes the
  numbers; `apps/hello` is untouched in `cell/` and on the ring path.

### A6 Coroutines and channels in a cell

- **Builds:** suspension inference over the call graph; the transform of
  a suspending function into a state machine whose frame holds its
  parameters and the locals live across suspension points, and the error
  for a growable local across one; `go`, `await` of one and of several,
  `task T`, cancellation when a task drops; the generated scheduler: the
  run queue, the frames as one generated `packed` enum in a `vec`, `WAIT`
  when every coroutine is suspended, each completion-queue event handed
  to the coroutine waiting on it; `channel T`, `channel T n`, `chan T`,
  `send`, `recv`, `close`, `for v in ch`, `select` with the source-order
  rule, between coroutines in one cell, with the value copied into the
  buffer or handed over at the rendezvous. If the frames' `vec packed`
  needs elements of variable size, which A5 refused (every element is
  fixed-size, so that every element is at a constant offset), the `vec`
  gains a byte count beside its length and an iteration that walks the
  elements' sizes; a value sent from a data stack is copied into RAM
  first, as `WRITE` copies it (lang.md 2).
- **Observable:** the coroutine example of lang.md 4 with two in-cell
  producers; the actors example with `go worker` in place of `spawn`;
  `apps/closed`, where `try send` on a closed channel ends the cell with
  the message; the same program prints the same lines on every run.
- **Measured:** one message round trip between two coroutines, in ns,
  and `WAIT` once per quiescence. This is the number the mailbox's in-cell
  path must match later. hello is unchanged unless the ring code moved.
- **Done 2026-11-07:** everything above, in `lang/co.c` (the analysis),
  `lang/cco.c` (the forms) and `lang/crt.c` (the generated runtime), with
  these shapes. A coroutine root, an instance `go` starts and `main` when
  the program uses concurrency, is a C function over its frame whose body
  is one `switch` on the state, a resume being a jump to the case label
  after the suspension point (Duff's device, as protothreads use it);
  every variable of the body is a frame field, so the jump passes no
  declaration it reads after, and nothing is analyzed for liveness. A
  coroutine called directly is inlined at the call, as a block-taking
  instance is, so its suspension points are the caller's. The frames form
  one union in a table of 128 fixed-size slots, each the largest frame,
  so A5's rule holds and the `vec` is unchanged; a task handle is the
  slot's index and generation. Channels are a table of 64 and a 64 KiB
  arena, never freed; Go's algorithm without locks: a parked case is a
  node of the channel's receive or send queue, a `select` parks on every
  case's channel at once, and the counterpart that completes a case
  copies the value through the pointer the node holds and wakes the
  coroutine with the case's index. `await t` is `opt T` (`bool` for no
  result), so that cancellation can be a value: a canceled coroutine's
  `recv`, `send` and `await` complete at once when they can and otherwise
  give `None` or `false`, and a `select` is not interrupted. The deadlock
  rule: when the run queue is empty and no coroutine waits on an event,
  the cell prints every sleeper and what it waits on and exits 2; nothing
  waits on an event yet, so the `WAIT` branch has no producer until A7.
  Two things moved: `sleep` is refused (`E035`) until `sv` has a timer
  op, and a channel in a cell carries fixed-size values (`E026`), since
  its buffer and the frames are laid out at compile time; variable-size
  messages go through `sv` in A7, and lang.md 4's example fetches an
  `int`. The rule of lang.md 3 and 4 is `E033 Suspension`, for sized
  values too, for parameters copied in and temporaries, and for the
  parameters and result of a function `go` starts, which the frame would
  have to hold. Measured (docs/measurements.md, "lang A6"): 17 ns a
  round trip over two unbuffered channels, 0 `WAIT`s in every app (the
  exit counts are the writes and the exit), hello and hello.g unchanged.

### A6b Handles, stacks per coroutine, any value over a channel

Settled 2026-11-07 with Rasmus, after A6 showed that lang.md 4's own
example, fetching an `arr byte` over a channel, was illegal under A6's
rules. The design is lang.md 3 "Stacks are a coroutine's" and lang.md 4
"Handles are single-owner" and "Channels are Go's". No ABI change;
nothing under `cell/` or `sv/` moves.

- **Builds:** `channel T` and `channel T n` return a `wchan T` and an
  `rchan T`; handles (`wchan`, `rchan`, `task`, `cell`, a writable `cap Memory`)
  move on binding, passing, `go`, `spawn`, storing and sending, with
  `E027 Moved` for a use after the move; `clone h`; a handle drops at its
  binding's scope exit, newest first, or by `drop h`; a channel closes
  when a side's count reaches zero and is freed when both do, so a
  channel has a drop in a cell; `close` goes. Stacks per coroutine root:
  the numbering relative to the root's base kept in the frame, the free
  list of stacks, `go` taking a root's need and a coroutine's end
  trimming and returning them, the message when none are left; `E033`
  goes, so variable-size values live across suspension points and are
  the parameters and results of roots, copied at `go` and at `await`.
  Any flat value over a channel: the rendezvous copy into the receiver's
  binding on its own stacks; a buffered channel of a variable-size `T`
  with a byte queue and lengths, the FIFO case of a `vec` of
  variable-size elements, with "no room" when the bytes do not fit. The
  suspension report gains each root's need. `move` is not built: its
  spelling is settled (`send tx (move xs)`) and it comes with the app
  that needs it.
- **Observable:** lang.md 4's example, as written there, as
  `apps/fetch.g` with two in-cell producers of `arr byte`; `apps/actors.g`
  with `let jobs, work = channel int`, one cloned pair for a second
  worker and `drop jobs` ending both; `apps/closed.g` unchanged in
  meaning; a program that uses a moved handle, refused; a program whose
  `go` runs out of stacks, ending with the message; the same lines on
  every run.
- **Measured:** the 17 ns round trip of A6 before and after, since every
  stack address gains an add of the base and every channel operation a
  count; the fill of a 1 MiB `vec byte` inside a coroutine against A5's
  number; hello unchanged.
- **Deletes:** `close`, `chan T`, `E033` and the fixed-size rule for
  in-cell channels, with their tests.
- **Done 2026-11-07:** everything above, with these shapes and the
  decisions that differ from the text. The checker's move analysis is in
  `lang/roots.c` beside the roots: a position that takes a value (a
  binding's initializer, a value argument, a construction's field, a
  send, a push, a return, a function's or block's result) consumes the
  binding it names, through `try`; a handle inside a value moves with
  the whole value, so a field or element, a global, `copy` and `for`
  over elements holding one are refused; a `match` arm or `if let` that
  binds a handle consumes its scrutinee; the branches of an `if`,
  `match` or `select` each start from the moves before them and what
  any moved is moved after; a binding of a loop's outside may not move
  inside the loop, since a dataflow fixpoint is not worth its code yet
  (reassigning a `var` after the move is the pattern that would lift
  it); discarding a value holding a handle is `E013`. The emitter keeps
  a moved flag per owning binding and drops what is still held at
  every scope exit, newest first, through the runtime's `g_tx_drop`,
  `g_rx_drop`, `g_task_drop` and `g_cap_drop` (CAP_DROP in `sv`, so a
  Memory capability now drops at its binding's exit too) and, for a
  value holding handles, a `g_drop_<type>` function generated per type,
  which is how a handle stored in a record drops when its container
  goes, a received one with the receiver's binding, a buffered one in
  place when the channel's last `rchan` drops, and a finished task's result
  when the task is dropped unawaited. `clone` takes a `wchan` or an `rchan`:
  a task is not cloned, since the first `await` frees its frame and two
  awaiters have no meaning, nor a Memory capability, whose write right
  is exclusive. Both handles of a channel are its index in
  `lang/crt.c`'s table, which counts senders and receivers, frees a
  channel when both reach zero and reuses its record and its room in
  the arena, first fit. The stacks: a root's need is computed in
  `lang/co.c` over the root and what is inlined into it (suspending
  callees, callees with blocks, and the blocks they call), each above
  its caller's need; a plain callee runs on static stacks above
  everything the starter holds, which `lang/stacks.c` bases through the
  `go` edge while leaving a go-only root's own need out of the count;
  `go` takes the need from a free list above the static count and a
  coroutine's release trims and returns them; `main`'s stacks stay
  static, so a program without concurrency emits the same C as A6. A
  program with coroutines declares every stack (`cell_stack_count` is
  64), since `cell/vectors.S` refuses a touch of a stack at or above the
  count and `cell/` does not change. The suspension report ends a root's
  line with its need and gives a root that never suspends a line of its
  own, `go fn square need 0`. Channels: every buffered channel is a byte
  queue of whole values, each its size then its bytes, so a value of
  any size is one entry, a fixed-size `T n` holds exactly `n`, a
  variable-size `T n` has 1 KiB of room per value of `n`, and a value no
  one will take is contiguous for its drop; a rendezvous copies into the
  receiver's binding, a variable-size `try recv`, `recv`, `try await`
  and `await` building straight into it; a sent value is built on the
  sender's stacks and copied from there. `endpoint T` gives two handles
  as `channel T` does. The handle types are `wchan T` and `rchan T`, the
  write end and the read end, renamed from the design's `tx T` and `rx T`
  (docs/lang_research.md 9 has the token counts). `move` is not a word:
  `send tx (move xs)` is an
  unresolved name (`E007`). Measured (docs/measurements.md, "lang A6b"):
  the round trip against A6's image interleaved on the same boots, the
  1 MiB fill inside a coroutine (`apps/cogrow.g`) against `apps/grow.g`.
  `apps/stacksout.g` runs out of stacks on the 64th `go`.

### A6c The second app: the boot channel and the forms over bytes

Done 2026-11-08. The step the plan said the first version was built for:
the second app, written to find what the language lacks for a real
program. The app is `apps/clicker.g`, the twin of `apps/clicker.c`
(docs/m5.md 6), a compositor client that speaks the protocol of
`cell/scene.h` itself: its messages are `rec`s whose layout is the C
structs', sent as their bytes on the boot channel and received as bytes
decoded per kind, and its ring of node records is a Memory object written
in the language. Nothing under `cell/` or `sv/` changed; what moved out
of A7 is below, and what A7 still owes.

- **Builds:** `endpoint T`, the boot channel typed, its handles marked as
  `sv`'s in the generated runtime (`G_SV_HANDLE`, the bit A7's note asked
  for), so `send` is one `MSG_SEND` and `recv` the scheduler's first
  producer of `WAIT`: each event of the completion queue handed to the
  coroutine waiting on its endpoint, verified by a check the compiler
  generates per message type (`lang/cmsg.c`), copied into the receiver's
  binding and released; a malformed message dropped and counted. `decode
  T` with the same checks; `encode v`, its inverse; `sendraw` with the
  gift's rights by its kind; `store` and `load`, typed and bounds-checked
  accesses into bytes, a store a release (`dmb ish` first); `sha256`;
  the conversions `int e`, `u32 e`, `float e`, checked, which a C ABI's
  widths made unavoidable; `arr E` as a message whose length is the
  message's size, so a C peer's payload is an `arr byte`.
- **Observable:** `./run.sh compositor=0 input=apps/clicker.input
  frames=250 _build/apps/compositor.bin _build/apps/clicker.g.bin` prints
  the C clicker's transcript on the same script and its frames hash the
  same; `lang/test/build_bytes.g`, `build_bytes_later.g`, `err_bytes.g`
  and `err_bytes_flat.g`; lang.md 2's answering cell builds.
- **Measured:** docs/measurements.md, "lang A6c": the transcript and the
  frame hashes of the twin against the C clicker, the exit counts, the
  `WAIT`s per frame, the two sources' sizes; hello untouched, since
  `cell/` and the ring path did not change.
- **Findings, in brief** (the PR has them in full): the language's own
  layout rules let a `rec` mirror a C struct exactly, and `encode`,
  `decode`, `store` and `load` were the missing bridge between values and
  bytes; a `rec` of twenty fields is constructed in full, so a helper
  names the few that matter; there are no integer conversions, which a
  C ABI's `u32` and `i32` fields need everywhere; a C protocol's messages
  share a leading kind word and cannot be one `enum`, whose layout is a
  byte tag, so they are decoded per kind after `load` reads the word; the
  capability of a message is beside its bytes on this ABI, so `sendraw`
  carries it and the typed descriptor path waits for B2; `if` as a
  positional field needs parentheses; the runtime's font is behind
  `cell_scene_open`, so the twin carries the glyph table (lang.md 8);
  `consume` did not see through `Some`, so `let o = Some tx` dropped `tx`
  twice (fixed here).
- **Deletes:** the `E029` refusals of `endpoint`, `decode` and `sendraw`,
  with `check_conc.g`'s lines for them.

### A6d Zero-default named construction, constants, the keyword message

Done 2026-11-08. The two gaps the second app left in lang.md 8, closed in
the compiler alone, plus the parser's message for a keyword in the way.
Nothing under `cell/` or `sv/` changed, no hot path moved.

- **Builds:** a named construction may leave out a field whose type has
  a zero value, which the field gets: 0, 0.0, `false`, `None` for an
  `opt` of anything, the empty `arr`, `vec` and `bound`, a `fix`, `rec`,
  `enum` or `packed` whose parts have zeros, that is, the type's all-zero
  bytes when they are a value of it (the table in lang.md 3); a field of
  a `ref`, `view`, bare `link` or handle type, or holding one, must be
  named (`E009 ... has no zero value`), and `Item { }` names none. In the
  C each omitted field is zeroed by itself, after the named values are
  read into temporaries and before they are stored, so the
  write-before-read guarantee of A5 holds and a named field built in
  place is never cleared under its own read (`lang/cexpr.c`,
  `cons_zero`). `const NAME T = e;`: `T` a scalar or `arr byte`, `e`
  literals, constants and operators, folded in `lang/const.c` with
  checked arithmetic in `T` (an overflow, a division by zero and a value
  that is not constant are `E010`, a cycle through constants and globals
  `E017 A -> B -> A`); a constant is a value and never a place, has no
  storage, and the emitter writes its folded value as a C literal, a
  string constant as its literal; a constant stands wherever a literal
  was required: the counts of `fix`, `bound` and `channel`, through one
  helper, `const_count`, whose `E010` says "a literal or a constant".
  Upper words may hold underscores, so a protocol's names are spelled as
  its header spells them (`KIND_POINTER`); the renderer prints `const
  KIND_PRESENT u32 = 3;`. A keyword where a name could stand is reported
  as `got the keyword "at"`.
- **Observable:** `apps/clicker.g` rewritten with both forms: the
  protocol's kinds, pointer kinds, colors and node ids as constants under
  cell/scene.h's names, and `rect`, `line` and the background node as
  constructions of the fields that matter; beside the compositor on
  `apps/clicker.input` it prints the transcript it printed before, its
  frames hash the same and its exit count is the same, on two boots.
  `lang/test/build_zero.g` (every kind of zero, a construction assigned
  over the place it reads, one pushed, a variant by name, `Fixed { }`),
  `err_zero.g`, `build_const.g` (the fold, a constant in `fix`, `bound`
  and `channel`, a string constant), `err_const.g`, `err_keyword.g`, the
  `const` lines of `defs.g`, and lang.md 2's definitions example with a
  constant and an omitted field.
- **Measured:** docs/measurements.md, "lang A6d": the app's lines and
  bytes before and after, the transcript, hashes and exits unchanged;
  no timing, since nothing on a hot path changed.
- **Decisions, in brief** (each marked in the code): an enum whose first
  variant has fields zeroes to that variant with its fields zero, since
  the rule is the all-zero bytes; a bare `link` has no zero; `Item { }`
  is the named form naming none; a string constant is in, as an alias of
  its literal (its uses push in `write` as a literal's do); a constant
  never wraps, so `-X` of an unsigned constant is an overflow; a
  keyword is named as one in every `E001`, not only where a name was
  expected, since the one rule is shorter than the list of places.
- **Findings:** the forms read as the C does against the header, and the
  constructions did not shrink in bytes, since a field's name stands where
  a zero stood; the gain is that every number says what it is. A string
  constant cannot join a literal, since there is no concatenation, and
  `print` writes each argument with a `WRITE` of its own, so a constant
  prefix in a `print` costs a doorbell where one literal cost none: the
  clicker keeps its message literals whole and uses the constant where the
  prefix was an argument already. The C emitted for the unchanged clicker
  was byte for byte the same under the new compiler.
- **Deletes:** the "a construction gives every field" decision in
  `lang/call.c` and the construction-and-constant question of lang.md 8.

### A6e print builds one buffer and writes it once

Done 2026-11-09. The finding of A6d, closed: `print` wrote each argument
with a `WRITE` of its own, and a printer wrote a sign and then its
digits, so a line of a dozen arguments cost a dozen doorbells and a
string constant in front of a message cost one more than the literal it
replaced. Nothing under `cell/` or `sv/` changed.

- **Builds:** `print a b c;` evaluates its arguments in order, each into
  a temporary as a call's are, so a suspension or a call inside a later
  one happens before anything is formatted and changes nothing an earlier
  one named; then the prelude's printers format each into `printbuf`, a
  `fix` of one page in static data (`lang/lib/prelude.g`: `PRINT_PAGE`,
  `printbyte`, `printbytes`, `printflush`), a string or view appended as
  it is, and `printflush` writes the filled part with one `write`: one
  `WRITE` and one doorbell for the whole `print`, straight from RAM, with
  no suspension point between the last argument and the write, so the
  output is one piece and never has another coroutine's inside it. A text
  longer than a page is written a page at a time as the buffer fills, a
  loop bounded by its length; nothing is lost or cut. A `print` of
  literals alone, string literals and string constants, is one `write` of
  their one literal, joined by the emitter (`lang/cexpr.c` `xstr_cat`), so
  it is pushed in a run as a literal's `write` is (`lang/ccall.c`
  `sys_stmt`), and a string constant in front of a message costs nothing.
  A `print` takes at most 32 arguments, as a call does (`E009`), since
  the emitter holds them in a table (`PRINT_ARGS_MAX`).
- **Observable:** `lang/test/build_print.g`: every printer's type, an int
  through a `ref`, a literal, a constant, a view and an `arr`; a `print`
  whose argument suspends, so the other coroutine's line is out whole
  before anything of it is written; a line of 4,207 bytes in two
  `WRITE`s; two prints of literals alone pushed with one doorbell; 12
  exits on the image, where the same program cost 80 under A6d.
  `apps/clicker.g` begins its message lines with `CLICKER`; beside the
  compositor on `apps/clicker.input` it prints the transcript it printed
  before and its frames hash the same, on two boots, with 530 exits for
  674. `apps/hello.g` 1,001,011 exits for 1,001,035, `apps/pingpong.g` 5
  for 16, `apps/fetch.g` 6 for 14, `apps/actors.g` 9 for 12, every line
  the same.
- **Measured:** docs/measurements.md, "lang A6e": the exit counts, the
  clicker's transcript and hashes unchanged on two boots, hello's sync
  and batched numbers before and after with the C hello on the same
  image, since the ring code is unchanged.
- **Decisions, in brief** (each marked in the code): the buffer is a
  page, `SYS_PAGE_SIZE`, since one `WRITE` carries up to a page from RAM
  and `cell_write` bounces more through a page anyway, and a fixed-size
  global is static data in RAM, so the write takes its address straight;
  a print of literals alone is a static literal, the one form a pushed
  `WRITE` may name, where the buffer, which the next print refills, could
  not be pushed; the prelude's globals are declared unused for C, since a
  program that never prints has no use of print's buffer, and a program's
  own global stays as it was; the prelude test of `lang/stacks.c` and
  `lang/co.c`, needed a third time, is one function, `def_is_prelude`.
- **Findings:** the language said the buffer as it stands: a `const` for
  the page, a `fix` global for the bytes, an `int` global for the fill,
  three short functions; nothing was emitted in C for it. A fixed-size
  global the program never names is an unused C static under `-Werror`,
  which a program's own global is too (a clang error on generated C
  rather than a diagnostic of the language's own); the prelude's are
  marked, the program's left for a later step. Every cell's start costs
  two doorbells before its first op, which an empty `main` shows (3
  exits), so a program's count is its ops plus two.
- **Deletes:** the per-argument writes of `lang/ccall.c` (`print_arg`),
  the prelude's `write`s of a sign, a dot, digits and the bools, and the
  two private copies of the prelude test.

### B2 Mailbox Channels and SPAWN

Tier A, `cell/sys.h` and `sv`, high blast radius: the ABI. It is a
milestone of its own in docs/project.md 6, placed by Rasmus, with a note like
`docs/m1.md` settled before code. Note: [docs/mailbox.md](mailbox.md),
2026-11-09.

Done 2026-11-09, as the note says, in `cell/sys.h`, `sv/cap.c`, `sv/cell.c`,
`sv/main.c`, `cell/hcall.c`, `cell/scene.c` and the apps; the language's
runtime changed only where the event's layout and `MSG_SEND`'s arguments
did. Every app of AGENTS.md 4 ran on the image after it.

- **Builds:** `sv`'s Channel is a mailbox: an endpoint's queue goes to
  the cells holding RECV on it, standing by default or counted from
  their first `MSG_RECV`, round robin among the takers with room; `sv`
  counts the capabilities with SEND and with RECV per endpoint, in
  transit included, and a side's last one closes its direction: drain
  then `CLOSED` for receivers, a discarded queue and `CLOSED` to pending
  senders for senders, the cascade a worklist. `CHANNEL_CREATE` takes a
  depth, 0 to 16, and each endpoint's rights; a send completes at once
  into the buffer or by a take during the op, else it is pending with
  its seq and `TAKEN` says when its message entered the buffer;
  `SYS_MSG_NOW` refuses a send that would pend, before any handle
  moves; `SYS_SENDS_PENDING_MAX` 128 bounds a cell's pending sends and
  the notes they owe. `MSG_SEND` moves up to `SYS_MSG_CAPS` 8 handles,
  validated whole before one leaves; `CAP_CLONE` copies a handle with a
  subset of its rights, never WRITE, so an object has one writer;
  `SPAWN` starts a cell of the parent's image, kept per cell in a Memory
  object since boot, named `<parent>#<entry>`, on the image's heap and
  store, with the payload and the handles as event 0 before it runs,
  and gives a Cell capability, WRITE, whose drop ends it, inert once the
  slot runs another cell (an incarnation per slot). The event's header
  is 96 bytes with `ncaps` and `caps[8]`, the payload 4,000; the boot
  info gains `entry`. The scene ring's tail moves into the compositor's
  `FRAME` message, since the compositor holds a READ clone of the ring.
- **Observable:** `apps/channel` rewritten for the mailbox, its eleven
  lines docs/mailbox.md 11's acceptance 1; `apps/ping` and `apps/pong`
  time 1,000 round trips standing and 1,000 counted, with a READ clone
  crossing first; `apps/readonly` through `CAP_CLONE`; `apps/spawn`,
  new: two children of entry 1 from a clone of a SEND end each, their
  lines back, then an entry 2 that only waits, ended by the drop of its
  Cell handle while it sleeps in WAIT, which the parent hears as
  `CLOSED`, and one more ended by the parent's exit with its handle
  held; `apps/kv`,
  `apps/board` and `apps/space` narrow by `CAP_CLONE`; `apps/wait` still
  reports its deadlock; `apps/clicker.g` prints the C clicker's
  transcript and its frames hash the same; the compositor and its
  clients, the gateway with `garden`, `apps/kvsync` through `garden
  link`, as before.
- **Measured:** docs/measurements.md, "lang B2": ping and pong before
  and after, standing and counted (the pull costs no exit: two per
  round trip per cell either way); hello before and after, the one scan
  of the table per doorbell kept; the clicker's transcript, states and
  frame 200; a spawn to its child's first instruction.
- **Decisions, in brief** (each marked in the code, the rest the
  note's 13): a delivery runs one at a time, a delivery asked for while
  one runs, by a take that completes a send of the cell being delivered
  to, is a bit and a loop after it; a `MSG_SEND` with `SYS_MSG_NOW`
  that would pend is undone by popping the queue's tail, so the handles
  never leave; `MSG_RECV`'s result is the credits left once the pull has
  delivered what they let in, which the note's "after the add" said
  less exactly and now says; a cell's end sets `CELL_DONE` before its
  capabilities are released, so that it takes nothing and is owed
  nothing from then; `CAP_CLONE` with no rights is `SYS_E_INVALID`, as a
  zero argument is, and with WRITE `SYS_E_RIGHTS`; the compositor says
  "its Channel is closed" for a `SYS_E_CLOSED` from a gone client's
  endpoint, beside "did not fit its queue"; a cell stopped while it
  sleeps in WAIT is made runnable by the stop, so that the deadlock rule
  counts a cell about to end as one that can still act; a dropped or
  moved handle that a cell's events on its endpoint named is replaced by
  another slot of the cell on that endpoint, so that no event names a
  handle the cell no longer holds; a pull on a closed, drained direction
  gets its CLOSED as an event beside `SYS_E_CLOSED`, since the runtime's
  pull is pushed and its result unread, and the runtime turns a pushed
  pull's other refusals into a fault; a message may not carry a
  capability to the endpoint it lands at; a receiver with no room for a
  message's capabilities ends as a cell, not as the run; the exclusion
  rule of docs/kvr.md 2 counts a Space capability in transit as held; a
  mapping's memslot id is given back at its unmap, two thousand and
  forty-seven of them a cell, so that a clone, map, drop loop never runs
  `sv` out of ids, while the window's IPA space, whose spans are not
  given back, refuses such a loop with `SYS_E_FULL` after 512 MiB of
  spans and of the IPAs skipped in front of mappings of 2 MiB or more
  (docs/mailbox.md 5); a port's bytes go to the endpoint's takers,
  wherever the endpoint went, a paused port resumes whichever cell took,
  and the
  port lives as long as a capability with RECV on its endpoint does, in
  a table or in transit, unbinding with the last one's release, whichever
  cell went; a WAIT after a pushed pull refused in the
  same doorbell is answered `SYS_E_INVALID` instead of parking, which the
  runtime's assertion turns into a fault; a start counts the store's
  table entries it would create; a
  spawn is refused up front with
  `SYS_E_FULL` for everything it makes (the Cell object, the heap's and
  the store's Space objects where the image's has none, the owner
  Channel's objects, slot and queue room under a replicator), since the
  makers die where they cannot make and any cell may `SPAWN`; a slot the
  compositor, the gateway or the replicator left is never reused, since
  the role's pointer names it for the run.
- **Findings:** the CLOSED for a credited receiver first cost a second
  scan of the table at every doorbell, and hello showed it; folded into
  the one scan that finds the oldest message, the numbers are the
  before's. The clicker's exit count varies between boots by about a
  hundred and fifty, as many WAITs as frames whose `FRAME` was there
  already, under this ABI as under A6e, in C as in the language. The
  independent review of the PR (tools/agent-code-review.md 3) found what
  the tests had not: a Cell capability released while its child slept in
  WAIT left the child counted as waiting until its thread ran, so a
  parent's exit with the handle held, or a drop pushed with a WAIT, ended
  the run as a false deadlock, and `apps/spawn` had passed only because
  its drop landed while the child still booted and its waiter never
  released its first event; both fixed, and the test now drops into a
  sleeping child and exits holding another's handle. Under a replicator a
  SPAWN with one or two objects left reached `give_owner`'s `sv_die`
  instead of `SYS_E_FULL`, since any cell may SPAWN where only the
  gateway could `CELL_START`; counted up front now, and round two found
  two more such holes, a parent under `fork=` whose child's heap and
  store need objects and a replicator's boot queue full of `OWNER`
  messages, and a slot a dead role cell left being reused with the
  role's pointer still naming it; all three closed. Rasmus's review-bot
  on the same head found, beyond those, the memslot ids, the Space
  capability in transit, the pushed pull's unread `SYS_E_CLOSED`, a RECV
  end parked in its own queue, a receiver's full table ending the run
  and the port bound to one cell, and the channel test not draining
  after its close; all closed, with tests for the drain, the pending
  bound's 129 CLOSED events, the peer refusal and a Cell handle in a
  discarded message. Round four, with five more fault apps, could not
  end `sv` through any op; it found the pushed pull's fault never firing
  when the WAIT parks (answered by `sv` now), a port orphaned when its
  boot holder moved the endpoint and exited (the port's life is its
  endpoint's receivers count now, after round five found the first fix,
  a follow to a live holder, still missing two cases), the store's table
  entries uncounted by a start (counted
  now), and a cycle of two Channels whose last RECV handles sit in each
  other's queues, which no rule refuses and nothing ever closes: stated
  in docs/mailbox.md 3 as a limit, since collecting it needs a
  reachability check over the queues; Rasmus decided on 2026-11-09 that
  it stays as stated, as do round six's two stated behaviours below. Round six found the
  port's end still taking sends after the unbind, into a queue nothing
  reads (`SYS_E_CLOSED` now: `sv` holds SEND and never RECV on the ends
  it keeps, which round seven asked for every one of them), a
  cell that takes its own message checked for room before its handles
  leave (stated as the rule), the port keeping such a cycle's run from the
  deadlock report (stated with the limit) and the MCP caps tool without
  the Cell kind's index (added). Round three found the fixes sound and asked for the
  gateway's start to be refused as a spawn is, the replicator's queued
  capabilities to count, a dead role's slot to be skipped by the event
  paths too, the note's decisions to be marked in the code, and the
  heap-and-store lookup to be one function; done. Beside the two below,
  `apps/kv` fails on a fourth boot of one store: its next-boot check
  counts one entry more per boot, but every boot since the second puts
  the same key, so the fourth finds 1,004 where it counts on 1,005; the
  test's own arithmetic, since K1. `apps/deadline` fails
  at its second event, which has been the Input boot message since M5
  step 2, and `garden test`'s oversize record gets its refusal only with
  the next record's flush; neither is this step's and both stay for a
  step of their own.
- **Deletes:** `MSG_SEND`'s rights argument and the copy of one
  capability per send; `cap` in `struct sys_event` and `cap_object`,
  `cap_rights` in `struct message`; `cell_holds_recv` and
  `oldest_queued` as the taker rule; the ring sent with WRITE and
  `tail` in `struct scene_ring`; the self-send that narrowed a handle in
  `apps/kv`, `apps/board`, `apps/space`, `apps/readonly`; the mailbox
  and exclusive-WRITE questions of lang.md 8; the "ABI change for M1's
  successor" sentence of lang.md 4.

### A7 Actors across cells

Done 2026-11-09, over B2's ABI as it stands: nothing under `cell/` or
`sv/` changed. The language's side is the generated runtime
(`lang/crtsv.c`, new, with `lang/crt.c`), the message table
(`lang/cmsg.c`) and `spawn` in the checker and the emitter.

- **Builds:** `spawn f args` returning a `cell` handle: `SPAWN` with the
  root's tag as the entry, the arguments' record as the first message and
  their handles as its capabilities; `cell_main` of a spawned cell runs
  `g_enter`, which verifies the message as the entry's arguments and runs
  the root as the first coroutine. A channel is the cell's own record
  until a handle of it leaves the cell, in a message or as an argument of
  `spawn`; then it is promoted to a Channel of `sv` (`CHANNEL_CREATE` with
  its depth, its buffered and parked values sent in), and its sends,
  receives, closes and counts go through `sv` from then on, every other
  channel staying on A6's in-cell path. The message descriptors as a
  table in the emitted C, each handle's offset by the C compiler
  (`__builtin_offsetof`), its kind and its channel's message type, by
  which `send` prepares a message's capabilities and a receive makes them
  the value's handles; `recv` verifying every message before it is a
  value, counting its capabilities against the descriptor, dropping and
  counting a malformed one. A send parks on the seq of a pending send
  until `TAKEN` or `CLOSED`; a receive pulls one credit per parked
  coroutine, pushed with the `WAIT`; `for v in rx` ends on `CLOSED`; a
  `select`'s send case is `SYS_MSG_NOW`, and its recv case with `default`
  a poll. `endpoint T` is a record of the same kind over the boot
  capability, made before `main` runs, so the A6c path (`G_SV_HANDLE`, the
  event waiters, the queue read in order) is gone. `clone m` of a Memory
  capability, a READ clone; the `cell` handle's drop, `CAP_DROP`.
- **Observable:** `apps/actors.g`, the actors example of lang.md 4 with
  `spawn worker`: two workers and a cell that only waits, three results
  summed, the workers ended by `drop jobs`, the waiting cell by the drop
  of its `cell` handle, which `sv` reports as `stopped`, the results
  channel closing with its last sender. `apps/ping.g`, ping and pong
  across two cells, a READ clone of a 64 KiB Memory object as an
  argument of `spawn`. `apps/ask.g` with `apps/answer.g`, two images on
  the boot Channel, a `wchan int` in each request. `apps/readonly.g`,
  the twin of `apps/readonly.c` through `clone`. `lang/test/build_cells.g`
  on the image: a channel that crosses with values buffered and a sender
  parked, a Memory capability and a `cell` handle in messages, a select
  over a channel of the cell and one across cells, two receivers of one
  channel, a canceled receiver and the value its credit took, a send to
  a cell that is gone, a seventeenth send into a full queue, an empty
  string, a select with default polling another cell, sixteen requests
  of five handles each buffered before their cell ran, twenty unbuffered
  channels whose `rchan`s left. `apps/clicker.g` beside the compositor
  prints the C clicker's lines and its frames hash the same.
- **Measured:** docs/measurements.md, "lang A7": ping and pong in the
  language at 103,810 to 106,624 ns a round trip against the C twins'
  102,731 to 103,363 counted, two exits a round trip per cell in both,
  and 99,614 to 101,548 on the final head against the first cut's
  100,137 to 102,210 on the same boots; the round trip between two
  coroutines in one cell, 16.7 to 18.0 ns against 17.1 to 17.6 before on
  the same boots, so the in-cell path stays, six thousand times faster
  than the mailbox.
- **Decisions, in brief** (each marked in the code): the cell is one
  holder to `sv` of each side of a channel, its handles counted in the
  record, so `clone` and `drop` cost no op and a handle that leaves is a
  `CAP_CLONE`, or the capability itself when it is the side's last; the
  entry index is the root's tag; `spawn`'s arguments are one record of
  fixed-size message types, and its function has no result and no block
  parameter; a `spawn` that `sv` refuses ends the cell; the offsets of
  the descriptor are the C compiler's; the cross-cell runtime is out of
  line (`G_COLD`), since inlined into `g_send` it cost the in-cell round
  trip a nanosecond in ten; a record made for an arrived capability is
  counted at once and settling until the queue was read out, so that
  what came unasked consumes no credit; a message with no receiver goes
  to the record's stash, 16 values in at most a page, taken from the
  arena at its first value, or waits at the head of the queue, as it
  does when the channel table has no room for the records of its
  handles; what a cell stashed and never received is dropped and
  counted; nothing the other side of a channel can bring about ends a
  cell in a `send`: a full queue is false, and so is a value whose
  handles `sv` will not carry there, a failed `try` saying which; a
  `select` does not wait on a send to another cell, and with `default`
  its recv case polls; a canceled sender sends with `SYS_MSG_NOW`; a
  wrong capability reads as a closed channel and goes on whole where it
  is passed on; the boot channel has one message type in a program, so
  that its record is made before `main` runs; `sendraw`'s gift is a
  Memory capability alone, a channel's handle going in a typed message;
  a binding that holds a Memory capability and moves takes the
  references rooted in it along (`E022`), since one that crosses is
  unmapped under its view, a function's result excepted; the generated
  runtime is compiled without FP and SIMD registers.
- **Findings:** the mailbox carries the language's channels as B2 meant,
  and three things it does not say shaped the runtime (lang.md 8). A
  cell stands on an endpoint from the moment a capability with RECV is
  in its table, so a spawned worker has its parent's first sends on its
  queue before its first instruction: hence the stash, the settling, and
  values lost when a cell ends or passes an `rchan` on without reading
  them; a capability that arrived counted would lose none. No event
  says when a full queue has room, so the seventeenth message on a
  channel ends its sender, and none says when a `SYS_MSG_NOW` send would
  complete, so a `select` cannot wait on a send across cells. No op
  says what a capability is, so a received field's kind is the sender's
  word. Nothing tells a parent that a cell ended but what the cell held:
  `apps/actors.g` waits for the results channel to close, and a worker's
  `sv` line is `exit 0` or `stopped` by whether it was done when main's
  return dropped its handle. An optional handle in a record cannot be
  used in place (lang.md 8), so `apps/ping.g` is one image that spawns
  pong, where a twin on the boot Channel would have needed a message
  that sometimes carries the Memory capability. A Memory capability
  moved under a live view was accepted since A6b; across cells the view
  faults, and the rule above refuses it. The first FP or SIMD
  instruction after a VM entry traps for the lazy restore of that state,
  5 µs under nested virtualization: clang put a vector load into the
  prologue of the dispatch when its body changed in the review's fixes,
  and every return from `WAIT` paid it, a tenth of the round trip, found
  by timing the path from `WAIT`'s return to the next send in the cell
  (5 ticks before, 140 with it); the runtime is compiled without those
  registers now, and a program's own code can still meet the trap
  (lang.md 8). The independent review (tools/agent-code-review.md 3),
  stopped early at 13 findings of which 12 were reproduced, found what
  the tests had not: three ways a peer could end a cell through a
  `send` (a reply channel it had filled, a capability of the wrong kind
  passed on, an empty `arr`, whose payload went with an address `sv`
  refuses), all three now a false `send` or a delivery; messages on the
  boot channel dropped when the cell received elsewhere before its
  first `endpoint`; the move rule refusing moves of handles nothing is
  rooted in; a select with `default` never receiving across cells; a
  burst of handle-laden messages before a worker's first instruction
  overrunning its channel table; an unbuffered channel keeping a stash
  for good; a promotion giving away the capability its own buffered
  values still needed. Stated instead of fixed, since each waits on
  `sv`: the 512 objects a run, the head of the queue blocked by what
  came unasked, two records for one Channel (lang.md 4, 8). The second
  round, on the fixes, found one of them wrong: a `select` whose send to
  another cell was not ready registered no case for it, so the cases
  after it were numbered one low and the wrong body ran when one
  completed, the received value lost; the send keeps its place now. It
  also found an empty `arr` to a port's end closing the boot channel
  for good, a sender parked at a promotion told its channel had closed
  where its queue was full, the table check counting capabilities that
  take no record, and the move rule still refusing a function's result
  inside a construction; all fixed, and the sleeping select names its
  case. The `Makefile` runs the formatter
  before it rebuilds `_build/lang`, so a stale compiler fails the build
  at a `.g` file it cannot parse; deleting `_build/lang` gets past it,
  and the order is for a change of its own.
- **Left for the program that needs it:** a variable-size message across
  cells other than an `arr` (`E029`); `move` on a send; a `ROOM` event
  and counted-from-arrival in `sv`.
- **Deletes:** `G_SV_HANDLE`, `g_sv_take`, the event waiters and
  `G_WAIT_EVENT` of A6c's endpoint path; the `E029` refusals of `spawn`,
  `cell` and a capability in a message; `sendraw`'s `wchan`, `rchan` and
  `cap Channel` gifts; the tag arguments of `g_send` and `g_recv`; the
  in-cell `apps/actors.g`, whose shape `lang/test/build_chan.g` and
  `apps/pingpong.g` still run. The C `apps/ping`, `apps/pong`,
  `apps/channel` and `apps/readonly` go with the rest once the language
  is stable (section 1).

### A8 Persistent roots

After M2 has landed; its blob library is the runtime below this step.

- **Builds:** `persist doc Doc n;`: a blob of `n` blocks named from the
  root block, created on the first boot and opened after, mapped as the
  root's stack; `commit doc;` as one `COMMIT` of the blob's blocks and the
  root block; the schema hash in the blob's header and `migrate` demanded
  by name when it changes; the flatness rule for persistent places from
  A3; `link` as the only reference inside persistent data.
- **Observable:** M2's `apps/counter` in the language: the count survives
  a reboot; its `apps/uncommitted` twin loses what was not committed. A
  field added to `Doc` without `migrate` is a compile error; with it, the
  next boot converts the data and says so.
- **Deletes:** the C `apps/counter` and `apps/uncommitted`.

### A9 The raw subset and the runtime in the language

- **Builds:** `raw fn`, `asm` with named operands as the C compiler's
  inline assembly, `at`, `align`, `section`; the refusal of `raw` outside
  the runtime package; C symbol names for the functions `start.S` and
  `vectors.S` call and for `memcpy` and `memset`, which the C compiler
  emits calls to. Then, one file per change, each measured:
  `cell/mmu_window.c` first, since it uses four of the seven raw things
  in 64 lines; `cell/hcall.c`, the ring and the doorbell; B1's
  `cell/stack.c`; `cell/mem.c`; `cell_init`. `start.S`, `vectors.S` and
  `mmu.S` stay as they are. A test app that needs `raw`, as `apps/idregs`
  does, belongs to the runtime package.
- **Observable:** `cell/` is three `.S` files, `sys.h`, `pgtable.h` and
  the language's runtime. Every app still runs.
- **Measured:** hello after each file, within noise of before, since the
  ring code is the path.
- **Deletes:** each C file as it is replaced; `cell/cell.h` with the last
  C app.

### A10 The store's operations

Superseded by steps L1 to L4 of [docs/source_plan.md](source_plan.md),
which build what [docs/source.md](source.md) specifies.

- **Builds:** the hash of each definition, its canonical rendering with
  every name replaced by the hash it resolves to; `show name`; `check
  name` as A2 has it; `put`, which replaces one definition in the file
  that holds it, since a file is a list of definitions one per unit, and
  changes nothing when the result fails `check`; `find` by name, by type
  and by what refers to what. On the Mac the graph is derived from the
  text in git, which stays the source; on the OS it is a blob read by the
  inspector (docs/project.md, M5), and `put` into that blob replaces `put` into a
  file. No database anywhere.
- **Observable:** `lang find "chan int"` lists every definition that uses
  the type; `lang show insert` prints the canonical definition; a `put`
  that fails `check` leaves the file as it was.

## 4) What the OS changes, by step

| step | change | where | review |
|---|---|---|---|
| B1 | stack entries and guards in the constant level-1 table, 64 level-2 tables in `.bss`, the data-abort path, the page pool, a constant native stack | `cell/mmu.S`, `cell/vectors.S`, `cell/stack.c`, `cell/cell.ld`, `cell/sys.h` | MMU and vectors: flagged, human review |
| B2 | mailbox Channels, pull receive, the taken event, holder counts, `SPAWN`, the Cell kind, exclusive WRITE | `cell/sys.h`, `sv/cap.c`, `sv/cell.c`, `cell/hcall.c` | ABI: its own note, flagged, human review |
| A8 | nothing in `sv`; generated code over M2's blob library | `cell/blob.c` used, not changed | none |
| A9 | `cell/` rewritten a file at a time | `cell/*.c` | everything a cell may touch: flagged, per file |

Track A's other steps change nothing below `apps/`.

## 5) Not in this plan

A compiler in the language and a toolchain cell; `sv` in the language
(docs/project.md decision 9 holds); the Pi; process mode; a database; read-only
references; `move` on a send (`transfer`); `sleep` and timers (`sleep` is refused as `E035`
until `sv` has a timer op: the scheduler would count a sleeper as waiting
on an event and `WAIT` for it); modules beyond one program; blob growth,
which is M2's successor's. Each comes with the app or the measurement
that needs it.
