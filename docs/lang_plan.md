# Implementing the Garden app language

Status: A1 to A7, A8a to A8c, A8g's first change, A11, A12, B1 and B2
are built; A8e, A8f, A8g's second change, A9, A10, A12b and A12c are
not.
[docs/lang.md](lang.md) states the language; this file is the order in
which it gets built and what each step proves. docs/project.md section 7
makes it the app language: new apps are written in it, and the C apps
stay beside their twins until it is stable.

## 1) Decisions the plan rests on

Settled here unless marked as open.

- **The compiler is a Mac tool.** `lang/` is C11 with the host's libc,
  built by the `Makefile` to `_build/lang`, with `-Wall -Wextra -Werror`, no
  third-party code, one arena per compile released at exit, and ASan and
  UBSan on under the tests. It is Tier B (AGENTS.md 2.6): plain code with
  bounded recursion rather than none. A compiler in the language, running
  in a toolchain cell, is a later bet (lang.md 7). The directory is
  `lang/`, the binary `_build/lang`, the source extension `.g`, and the
  language's working name is glang.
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
  are binaries, booted together in one `run.sh` since several binaries run as
  several cells.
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
- **Persistent roots wait for M2** and follow its model: a root is a
  space of declared capacity, named by id from the heap's root record,
  mapped where the runtime chooses (lang.md 3).
- **Superseded shapes go, once the language is stable.** A C app and its
  twin in the language build side by side (`tests/hello.c` and
  `tests.hello`, to `_build/tests/hello.bin` and `_build/tests/hello.g.bin`),
  so that nothing in the OS waits on the language; the C apps go together
  when the language is stable, not one by one as their twins land.
  Each `cell/` C file goes when it is rewritten.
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
lang/main.c       the commands: fmt, check, build, hash, of a source tree or a text; full, list, show, find of a tree; graph
lang/run.c        a run without the command line: the unit's memory, a program's checks and C, the tree's check, a hash
lang/lex.c        tokens into a fixed array
lang/parse.c      recursive descent with a nesting limit; the grammar of lang.md 2
lang/ast.h        node kinds and the arena: the one data structure
lang/fmt.c        the renderer: one definition per unit, 100 columns, two-space wrap; the listing of a namespace
lang/read.c       show and find: what a definition refers to, and what refers to one
lang/names.c      the definitions of every namespace by name, and the scope chain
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
lang/croot.c      the persistent roots as C: their entries read before main, commit, the later steps' refusals
lang/sys.c        the sys surface: op name to signature
lang/tree.c       the files and namespaces of a unit, from memory (lang.md 2)
lang/dir.c        a unit read from a directory or a file: with mirror.c and cmdgraph.c, the parts beside main.c that need a file system
lang/graph.c      the source graph over lib/kvt.c: objects, namespaces, commits, refs, sessions; every operation (docs/source.md 6)
lang/mirror.c     the graph's mirror: a tree exported to a directory, a directory imported into a session
lang/cmdgraph.c   lang graph: the store in a file, locked, read whole and written back; the operations' arguments
lang/resolve.c    what each name refers to by the namespace rule, and the program a root reaches
src/prelude.g     the prelude, the root namespace: what print expands to, and what the third app needs
lang/test.sh      runs lang/test/*.g and the trees lang/test/*/
lang/test/graph_test.c  the graph's model test, _build/graphtest
lang/roundtrip.sh the mirror's round trip of src/ (docs/source.md 12, acceptance 1)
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
  M2["M2 persistent blocks"] --> A8a["A8a fixed-size roots, entries of the table"]
  A5 --> A8a
  A8a --> A8b["A8b roots not fixed-size, objects of their own"] --> A8f["A8f obj T"]
  A8a --> A8c["A8c the schema kept, a type that changed"]
  A8a --> A8g["A8g the spawn side#59; a name and a table per cell"] --> A8e["A8e persist in a namespace the starter gives"] --> A8gp["A8g, its second change#59; spawn of a prog"]
  A7 --> A8g
  L5["L5 spawn of a prog, docs/source_plan.md"] -.-> A8gp
  A2 --> A10["A10 the store's operations"]
  A5 --> A11["A11 the array words#59; buffer, and a count in arr and buffer"] --> A12["A12 slice T and str"]
  A12 --> A12b["A12b slices in persistent roots"]
  A8b --> A12b
  A12 --> A12c["A12c slices across cells"]
  A7 --> A12c
```

Each step is one change (AGENTS.md 3): `make` passes and
`tests/hello` runs at its end. A step names what it builds, what can be
observed when it is done, what is measured, and what it deletes.

### A1 Front end and renderer

Done.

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

Done.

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
  need, the design changes here, before any code is emitted. Done: what
  the rules left open is settled in lang.md 3, "What the compiler
  settles".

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
  builds each program `tests.<name>.main` of the source tree, `src/`,
  through `_build/obj/tests/<name>.g.c` with
  the cell flags and links it as a C app is linked, to
  `_build/tests/<name>.g.bin`.
- **Observable:** `tests.hello` prints the lines `tests/hello.c` prints.
  `tests/panic` in the language ends with a fault record whose ELR is the
  `panic`, after its message. `tests/fault` stays in C: a load from
  address 0 has no form in the language until A9, where it becomes a
  test of the runtime package.
- **Measured:** hello's synchronous and batched numbers, three boots
  each, against `tests/hello.c` on the same machine and kernel, recorded
  in docs/measurements/. Within noise is the acceptance; the generated
  ring code is on the path.
- **Deletes:** nothing: `tests/hello.c` stays beside its twin (section 1).
- **Done.** `lang build file.g` prints the C.

### B1 Data stacks in the cell runtime

Tier A, C and assembly, high blast radius: the MMU setup and the exception
vectors. Its design note settles the table layout, with the Arm ARM
sections cited in the code.

- **Builds:** the level-1 table moves from the binary's constants to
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
- **Observable:** `tests/stack` in C declares two stacks, writes 1 MiB on
  one and a page on the other, trims, and reads back. `tests/guard`
  touches the guard and ends with a fault record; the run ends.
- **Measured:** one page-in fault inside the cell, in ticks; a first touch
  of a RAM page never touched before, which also faults at stage 2, with
  and without `sv` pre-populating the memslot; growing by 1 MiB. The
  numbers set the pages-per-fault constant. hello before and after, since
  the vectors and the MMU setup changed.
- **Done**, with [docs/stacks.md](stacks.md) as the note and these
  changes to the shape above. The level-1 table stays a constant in the
  binary: it is on the walk of every address from the moment the MMU is
  on, before `.bss` exists, so it cannot live there; instead its entries
  4 + 2k point at 64 level-2 tables in `.bss.pgtable`, 256 KiB, one per
  possible stack, and the handler refuses an undeclared stack by the
  count. The declaration symbol is `const uint32_t cell_stack_count`,
  weak and 0 in `cell/stack.c`, so that a C app declares none. Since
  rsms/garden#203 a stack is 2 GiB with a guard of 2 GiB, at 1 TiB + 4k
  GiB: the stacks have a level-1 table of their own, whose entries 4k
  and 4k + 1 point at two level-2 tables a stack, 128 in all, 512 KiB,
  and `tests/guard` writes the stack's last byte before the guard
  (docs/stacks.md 1).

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
- **Observable:** the binary tree of lang.md in `tests/tree`, with an
  in-order walk that checks the order; `tests/memory` and `tests/readonly`
  in the language, `map` returning a `view byte` rooted at the handle.
- **Measured:** growing a `vec byte` to 1 MiB against B1's raw number.
  Generated code should add nothing measurable; the number is recorded
  either way.
- **Deletes:** nothing: the C apps go together once the language is stable
  (section 1), and `tests/memory.c` checks what its twin cannot say.
- **Done**, but for `tests/readonly` in the language, which came with
  A7. `tests.memory` has no form for the hex handle and address, a stale
  handle or handle 0, which `tests/memory.c` checks: a capability is
  opaque and a view has no address. `memcreate` and `map` are `opt`
  since, so the refusals of a size and of a full window region it
  meets as `None`.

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
  `tests/closed`, where `try send` on a closed channel ends the cell with
  the message; the same program prints the same lines on every run.
- **Measured:** one message round trip between two coroutines, in ns,
  and `WAIT` once per quiescence. This is the number the mailbox's in-cell
  path must match later. hello is unchanged unless the ring code moved.
- **Done.** A coroutine root's body is one `switch` on the state, a
  resume a jump to the case label after the suspension point (Duff's
  device, as protothreads use it); every variable of the body is a frame
  field, so nothing is analyzed for liveness. Channels follow Go's
  algorithm without locks: a parked case is a node of the channel's
  receive or send queue, a `select` parks on every case's channel at
  once, and the counterpart that completes a case copies the value
  through the pointer the node holds and wakes the coroutine with the
  case's index.

### A6b Handles, stacks per coroutine, any value over a channel

The design is lang.md 3 "Stacks are a coroutine's" and lang.md 4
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
  `tests.fetch` with two in-cell producers of `arr byte`; `tests.actors`
  with `let jobs, work = channel int`, one cloned pair for a second
  worker and `drop jobs` ending both; `tests.closed` unchanged in
  meaning; a program that uses a moved handle, refused; a program whose
  `go` runs out of stacks, ending with the message; the same lines on
  every run.
- **Measured:** the 17 ns round trip of A6 before and after, since every
  stack address gains an add of the base and every channel operation a
  count; the fill of a 1 MiB `vec byte` inside a coroutine against A5's
  number; hello unchanged.
- **Deletes:** `close`, `chan T`, `E033` and the fixed-size rule for
  in-cell channels, with their tests.
- **Done.** The checker's move analysis is in `lang/roots.c` beside the
  roots; a binding of a loop's outside may not move inside the loop, nor
  one of a block argument's outside inside the block, which its callee
  may call again, since a dataflow fixpoint is not worth its code yet. A
  root's need is computed in `lang/co.c`, and `main`'s stacks are
  static. Both handles
  of a channel are its index in `lang/crt.c`'s table, which counts
  senders and receivers, frees a channel when both reach zero and reuses
  its record and its room in the arena, first fit.

### A6c The second app: the boot channel and the forms over bytes

Done. The second app, written to find what the language lacks for a
real program: `tests.clicker`, the twin of `tests/clicker.c`
(docs/m5.md 6), a compositor client that speaks the protocol of
`cell/scene.h` itself: its messages are `rec`s whose layout is the C
structs', sent as their bytes on the boot channel and received as bytes
decoded per kind, and its ring of node records is a Memory object
written in the language. Nothing under `cell/` or `sv/` changed.

- **Builds:** `endpoint T`, the boot channel typed, its handles marked as
  `sv`'s in the generated runtime, so `send` is one
  `MSG_SEND` and `recv` the scheduler's first producer of `WAIT`: each
  event of the completion queue handed to the coroutine waiting on its
  endpoint, verified by a check the compiler generates per message type
  (`lang/cmsg.c`), copied into the receiver's binding and released; a
  malformed message dropped and counted. `decode T` with the same checks;
  `encode v`, its inverse; `sendraw` with the gift's rights by its kind;
  `store` and `load`, typed and bounds-checked accesses into bytes, a
  store a release (`dmb ish` first); `sha256`; the conversions `int e`,
  `u32 e`, `float e`, checked, which a C ABI's widths made unavoidable;
  `arr E` as a message whose length is the message's size, so a C peer's
  payload is an `arr byte`.
- **Observable:** `./run.sh compositor=0 gpu=2 input=tests/clicker.input
  frames=250 _build/apps/compositor.g.bin _build/tests/clicker.g.bin
  _build/apps/gpu.bin` prints
  the C clicker's transcript on the same script and its frames hash the
  same; `lang/test/build_bytes.g`, `build_bytes_later.g`, `err_bytes.g`
  and `err_bytes_flat.g`; lang.md 2's answering cell builds.
- **Measured:** docs/measurements/lang-a6c-clicker.md: the transcript
  and the frame hashes of the twin against the C clicker, the exit
  counts, the `WAIT`s per frame, the two sources' sizes; hello
  untouched, since `cell/` and the ring path did not change.
- **Findings:** the language's own layout rules let a `rec` mirror a C
  struct exactly; a C protocol's messages share a leading kind word and
  cannot be one `enum`, whose layout is a byte tag, so they are decoded
  per kind after `load` reads the word; `if` as a positional field needs
  parentheses.
- **Deletes:** the `E029` refusals of `endpoint`, `decode` and `sendraw`,
  with `check_conc.g`'s lines for them.

### A6d Zero-default named construction, constants, the keyword message

Done. The two gaps the second app found, closed in the compiler alone,
plus the parser's message for a keyword in the way. Nothing under
`cell/` or `sv/` changed, no hot path moved.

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
- **Observable:** `tests.clicker` rewritten with both forms: the
  protocol's kinds, pointer kinds, colors and node ids as constants under
  cell/scene.h's names, and `rect`, `line` and the background node as
  constructions of the fields that matter; beside the compositor on
  `tests/clicker.input` it prints the transcript it printed before, its
  frames hash the same and its exit count is the same, on two boots.
  `lang/test/build_zero.g` (every kind of zero, a construction assigned
  over the place it reads, one pushed, a variant by name, `Fixed { }`),
  `err_zero.g`, `build_const.g` (the fold, a constant in `fix`, `bound`
  and `channel`, a string constant), `err_const.g`, `err_keyword.g`, the
  `const` lines of `defs.g`, and lang.md 2's definitions example with a
  constant and an omitted field.
- **Measured:** docs/measurements/lang-a6d-construction.md: the app's
  lines and bytes before and after, the transcript, hashes and exits
  unchanged; no timing, since nothing on a hot path changed.
- **Decisions, in brief** (each marked in the code): a constant never
  wraps, so `-X` of an unsigned constant is an overflow.
- **Findings:** a string constant cannot join a literal, since there is
  no concatenation.
- **Deletes:** the "a construction gives every field" decision in
  `lang/call.c` and the construction-and-constant question of lang.md 8.

### A6e print builds one buffer and writes it once

Done. `print` writes its text with one `WRITE`, where a `WRITE` per
argument, and per sign and digits in a printer, would cost a doorbell
each. Nothing under `cell/` or `sv/` changed.

- **Builds:** `print a b c;` evaluates its arguments in order, each into
  a temporary as a call's are, so a suspension or a call inside a later
  one happens before anything is formatted and changes nothing an earlier
  one named; then the prelude's printers format each into `printbuf`, a
  `fix` of one page in static data (the prelude, `src/prelude.g`: `PRINT_PAGE`,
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
  `WRITE`s; two prints of literals alone pushed with one doorbell.
  `tests.clicker` begins its message lines with `CLICKER`; beside the
  compositor on `tests/clicker.input` it prints the transcript it printed
  before and its frames hash the same, on two boots. `tests.hello`,
  `tests.pingpong`, `tests.fetch` and `tests.actors` print every line
  the same.
- **Measured:** docs/measurements/lang-a6e-print.md: the exit counts,
  the clicker's transcript and hashes unchanged on two boots, hello's
  sync and batched numbers before and after with the C hello on the same
  binary, since the ring code is unchanged.
- **Decisions, in brief** (each marked in the code): the buffer is a
  page, `SYS_PAGE_SIZE`, since one `WRITE` carries up to a page from RAM
  and `cell_write` bounces more through a page anyway, and a fixed-size
  global is static data in RAM, so the write takes its address straight;
  a print of literals alone is a static literal, the one form a pushed
  `WRITE` may name, where the buffer, which the next print refills, could
  not be pushed; the prelude's globals are declared unused for C, since a
  program that never prints has no use of print's buffer, and a program's
  own global stays as it was; the prelude test of `lang/stacks.c` and
  `lang/co.c` is one function, `def_is_prelude`.
- **Findings:** a fixed-size global the program never names is an
  unused C static under `-Werror`, a clang error on generated C rather
  than a diagnostic of the language's own; the prelude's are marked, a
  program's own are not. Every cell's start costs four doorbells before
  its first op, `STARTED` the last of them (rsms/garden#181), which an
  empty `main` shows (5 exits), so a program's count is its ops plus
  four.
- **Deletes:** the per-argument writes of `lang/ccall.c` (`print_arg`),
  the prelude's `write`s of a sign, a dot, digits and the bools, and the
  two private copies of the prelude test.

### B2 Mailbox Channels and SPAWN

Tier A, `cell/sys.h` and `sv`, high blast radius: the ABI. It is a
milestone of its own in docs/project.md 6, with a note settled before
code: [docs/mailbox.md](mailbox.md).

Done, as the note says.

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
  `SPAWN` starts a cell of the parent's binary, kept per cell in a Memory
  object since boot, named `<parent>#<entry>`, on the binary's heap and
  store, with the payload and the handles as event 0 before it runs,
  and gives a Cell capability, WRITE, whose drop ends it, inert once the
  slot runs another cell (an incarnation per slot). The event's header
  is 96 bytes with `ncaps` and `caps[8]`, the payload 4,000; the boot
  info gains `entry`. The scene ring's tail moves into the compositor's
  `FRAME` message, since the compositor holds a READ clone of the ring.
- **Observable:** `tests/channel` rewritten for the mailbox, its eleven
  lines docs/mailbox.md 11's acceptance 1; `tests/ping` and `tests/pong`
  time 1,000 round trips standing and 1,000 counted, with a READ clone
  crossing first; `tests/readonly` through `CAP_CLONE`; `tests/spawn`,
  new: two children of entry 1 from a clone of a SEND end each, their
  lines back, then an entry 2 that only waits, ended by the drop of its
  Cell handle while it sleeps in WAIT, which the parent hears as
  `CLOSED`, and one more ended by the parent's exit with its handle
  held; `tests/kv`,
  `tests/board` and `tests/space` narrow by `CAP_CLONE`; `tests/wait` still
  reports its deadlock; `tests.clicker` prints the C clicker's
  transcript and its frames hash the same; the compositor and its
  clients, the gateway with `garden`, `tests/kvsync` through `garden
  link`, as before.
- **Measured:** docs/measurements/lang-b2-mailbox.md: ping and pong
  before and after, standing and counted (the pull costs no exit: two
  per round trip per cell either way); hello before and after, the one
  scan of the table per doorbell kept; the clicker's transcript, states
  and frame 200; a spawn to its child's first instruction.
- **Decisions, in brief** (each marked in the code, the rest the
  note's 13): a delivery runs one at a time, a delivery asked for while
  one runs, by a take that completes a send of the cell being delivered
  to, is a bit and a loop after it; a `MSG_SEND` with `SYS_MSG_NOW`
  that would pend is undone by popping the queue's tail, so the handles
  never leave; `MSG_RECV`'s result is the credits left once the pull has
  delivered what they let in; a cell's end sets `CELL_DONE` before its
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
  given back, refuses such a loop with `SYS_E_FULL` after 256 GiB of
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
  the store's Space objects where the binary's has none, the owner
  Channel's objects, slot and queue room under a replicator), since the
  makers die where they cannot make and any cell may `SPAWN`; a slot the
  compositor, the gateway or the replicator left is never reused, since
  the role's pointer names it for the run.
- **Findings:** `garden test`'s oversize record gets its refusal only
  with the next record's flush, which is not this step's.
- **Deletes:** `MSG_SEND`'s rights argument and the copy of one
  capability per send; `cap` in `struct sys_event` and `cap_object`,
  `cap_rights` in `struct message`; `cell_holds_recv` and
  `oldest_queued` as the taker rule; the ring sent with WRITE and
  `tail` in `struct scene_ring`; the self-send that narrowed a handle in
  `tests/kv`, `tests/board`, `tests/space`, `tests/readonly`; the mailbox
  and exclusive-WRITE questions of lang.md 8; the "ABI change for M1's
  successor" sentence of lang.md 4.

### A7 Actors across cells

Done, over B2's ABI: nothing under `cell/` or `sv/` changed. The
language's side is the generated runtime (`lang/crtsv.c` with
`lang/crt.c`), the message table (`lang/cmsg.c`) and `spawn` in the
checker and the emitter.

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
  capability, made before `main` runs. `clone m` of a Memory
  capability, a READ clone; the `cell` handle's drop, `CAP_DROP`.
- **Observable:** `tests.actors`, the actors example of lang.md 4 with
  `spawn worker`: two workers and a cell that only waits, three results
  summed, the workers ended by `drop jobs`, the waiting cell by the drop
  of its `cell` handle, which `sv` reports as `stopped`, the results
  channel closing with its last sender. `tests.ping`, ping and pong
  across two cells, a READ clone of a 64 KiB Memory object as an
  argument of `spawn`. `tests.ask` with `tests.answer`, two binaries on
  the boot Channel, a `wchan int` in each request. `tests.readonly`,
  the twin of `tests/readonly.c` through `clone`. `lang/test/build_cells.g`
  on the binary: a channel that crosses with values buffered and a sender
  parked, a Memory capability and a `cell` handle in messages, a select
  over a channel of the cell and one across cells, two receivers of one
  channel, a canceled receiver and the value its credit took, a send to
  a cell that is gone, a seventeenth send into a full queue, an empty
  string, a select with default polling another cell, sixteen requests
  of five handles each buffered before their cell ran, twenty unbuffered
  channels whose `rchan`s left. `tests.clicker` beside the compositor
  prints the C clicker's lines and its frames hash the same.
- **Measured:** docs/measurements/lang-a7-actors.md: ping and pong in
  the language against the C twins, two exits a round trip per cell in
  both, and the round trip between two coroutines in one cell, before
  and after.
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
- **Findings:** an optional handle in a record cannot be used in place
  (lang.md 8), so `tests.ping` is one binary that spawns pong, where a
  twin on the boot Channel would need a message that sometimes carries
  the Memory capability.
- **Left for the program that needs it:** a variable-size message across
  cells other than an `arr` (`E029`); `move` on a send; a `ROOM` event
  and counted-from-arrival in `sv`.
- **Deletes:** `G_SV_HANDLE`, `g_sv_take`, the event waiters and
  `G_WAIT_EVENT` of A6c's endpoint path; the `E029` refusals of `spawn`,
  `cell` and a capability in a message; `sendraw`'s `wchan`, `rchan` and
  `cap Channel` gifts; the tag arguments of `g_send` and `g_recv`; the
  in-cell `tests.actors`, whose shape `lang/test/build_chan.g` and
  `tests.pingpong` still run. The C `tests/ping`, `tests/pong`,
  `tests/channel` and `tests/readonly` go with the rest once the language
  is stable (section 1).

### A8 Persistent roots

The design is docs/lang.md 3, "Persistent roots", with docs/project.md
item 10 and docs/concurrency.md 5.1; M2's spaces and the key-value
store's tree (docs/kvt.md) are the runtime below it. Six steps, each a
change of its own but A8g, which is two, with no A8d, since a root's
name does not change (lang.md 3); the refusals of a step not yet built
name it (lang.md 5). Of the three that the spawn needs, the order is
A8g's first change, built, A8e, A8g's second: a namespace is bound at a
`spawn`, so the spawn names cells before it binds.

#### A8a Fixed-size roots, entries of the instance's table

Done.

- **Builds:** `persist name T;` with no capacity, for any `T` that may
  persist: no `ref`, `view` or handle at any depth (`E024`), a zero
  value (`E033`) and, for a fixed-size `T`, a value an entry holds
  (`E033`); a `link` too, since the read checks each lands on a value of
  its type, as `decode` does.
  Each fixed-size root an entry of the instance's table, root 0 of the
  cell's default store as a tree, so that the replicator carries it to
  another Garden and merges it by entry: key the root's name relative to
  the program's namespace, or its full name outside it, two roots of one
  key refused naming both (`E033`); value docs/store.md, "A persistent
  root's entry", with the root's schema hash, the code hash of its type.
  Every root read before the globals' initializers and `main` in the
  program's own cell, a root with no entry its zero value, an entry of
  another type, size or version, or whose bytes are not a value of the
  type, the end of the cell with a line that names the root; the root
  static data, read and written as a global is. `commit a b;`, a builtin
  statement of one or more roots by name: one transaction of the table,
  then `COMMIT` of the store's space with `SYNC`. Refused at build,
  naming the step: a root whose type is not fixed-size (A8b, since
  built); a spawn whose function reaches a root, and in a program that
  spawns a global whose initializer does (A8g, since built).
- **Observable:** `tests.counter`, the twin of `tests/counter.c`, prints
  1, then 2 on the next boot; `tests.uncommitted` is one ahead on the next
  boot, not two; `tests.settings` keeps `tests.settings.brush.size` as
  `brush.size`, two roots committed in one statement; an entry written
  as another type ends the cell (`persist count: its entry holds
  another type`); two instances joined by `garden link` with a
  replicator carry a committed root from one to the other's next start.
  `lang/test.sh` has the refusals: a type that may not persist, one with
  no zero value, a value larger than an entry, two roots of one key
  (`lang/test/tree_persist/`), a commit of what is not a root, a
  spawn and an initializer that reach a root (until A8g), and the
  capacity form,
  which no longer parses; a growable root's build was one until A8b.
- **Deletes:** the capacity form, `persist doc Doc 4;`. Keeps the C
  `tests/counter` and `tests/uncommitted`, which test `sv`'s heap, which
  no root uses.
- **Measured:** nothing on the cell-to-`sv` path: a program with no root
  emits the C it did, byte for byte, so `tests.hello`'s start is as it
  was. A program with roots maps its default store and reads its
  entries before `main`; `tests.counter`'s whole run, the read, a commit
  with `SYNC` and the line, is 14 ms of wall time on the Mac.

#### A8b Roots that are not fixed-size, objects of their own

Done.

- **Builds:** a root whose type is not fixed-size, one that grows (`vec`,
  anything holding one) or is sized at construction (`arr`, `packed`), as
  a memory object of its own: a space whose id the root's entry in the
  table holds, an entry of a second kind (docs/store.md, "A persistent
  root's entry"), with a 64-byte header holding the schema hash and the
  id of the store whose table names it (docs/store.md, "A persistent
  root's object"), mapped at a run of the space slots in the high half
  at an address the runtime chooses, an equal share of what the default
  store leaves to each such root, at most 32 a program (`E033`). Opened
  before `main`, its header and its value's extent checked and nothing
  more (docs/lang.md 3, "What an object is trusted with"); made, empty,
  at the start that finds none, with its entry in one `COMMIT` without
  `SYNC`. Decision: the plan said the first commit. A root's address may
  not move while the cell runs, so until that commit its growth would
  have to live in RAM's pool or Memory objects, 64 MiB at most then, and be
  copied and remapped at the commit; and a space made earlier and not
  named by the table at once stays in the store when the boot ends
  without a commit, since no op deletes one. Growth with no capacity
  check: a block of the run is mapped at its first touch, after a grow
  of the space when it is past the end, by the runtime's fault handler
  for a translation fault in the space slots (`cell/vectors.S`,
  `cell/mmu_space.c`, `cell_space_run`); past the run, the space, the
  windows or the block pool the cell ends with a line naming the root.
  `commit` of roots of both kinds in one transaction, each object's
  space in the same `COMMIT` as the store's, with `SYNC`. `trim` of a
  root empties it and keeps its blocks. `reserve` is not built: no
  program needs it yet.
- **Observable:** `tests.chain` grows a list by 100,000 entries a boot,
  each linked to the one before, commits it and walks it back by its
  links at the next start; `tests.growlost` grows by 3.2 MB past its
  commit and finds the committed length at the next start;
  `tests.sized` keeps an `arr`, a `packed` enum and an enum holding an
  `arr` beside a fixed-size root, all committed in one statement;
  `tests.rootlimit` grows one of 32 roots to the end of its run, `persist
  r0: grew past its run of 55 blocks of 2 MiB`; a root whose type
  changed ends the cell, `persist chain: its entry holds another type`,
  and a cell on a fork of its store, `persist chain: its object is
  another table's, a fork's or another Garden's`. `lang/test.sh` has the
  clean program (`build_persist_obj`) and the refusal of a 33rd root
  that is not fixed-size; the build of such a root no longer refuses.
- **Measured:** `tests.rootgrow`, `tests.grow`'s megabyte of `push` on a
  persistent `vec byte` (docs/measurements/lang-a8b-growable-roots.md):
  into blocks the space did not have, 3.3 to 3.6 ms, where `tests.grow`
  on fresh RAM is 1.4; over blocks mapped and clean since a commit, 1.6
  ms; over blocks written since, 1.1 to 1.2 ms, a volatile `vec`'s on
  mapped pages; a commit of it with `SYNC`, 13.5 to 18 ms. A start that
  makes one object commits it in 0.2 ms of `sv`'s; one that opens it
  loads its block 0 at the first touch, about 1.2 ms. `tests/hello`'s
  round trip is as it was: the page-in path has one more instruction.

#### A8c The schema kept and a type that changed

The rules are docs/lang.md 3, "A type that changed": a stored type gains
fields and variants at an end and changes in no other way, and a program
reads what an earlier form wrote and what a later one wrote. There is no
`migrate`. Done, in three changes: entries, objects, the development
start.

- **Built (entries):** the schema's bytes (docs/store.md, "A persistent
  root's schema"), written by `lang/shape.c`, its hash SHA-256 of them
  and in the root's code hash; the entry's version 2 with the schema,
  version 1 not read; the walk of `lib/schema.c` at a start, its host
  test `_build/schematest` under ASan and UBSan, and the layout it
  computes held to C's by the emitter's static assertions; the fields a
  program does not know kept in a Memory object while it runs and
  written back by `commit`; `deprecated` and `E037`. What the note
  settled is docs/lang.md 3, "Built (A8c, entries)". `tests.userold`,
  `tests.user` and `tests.userbad`, run under one binary path, show both
  directions and the refusal; through `garden link` with a replicator
  each of two instances reads the other's form. Measured:
  docs/measurements/lang-a8c-schema.md.
- **Built (objects):** the object's header of version 2 with the schema
  after it and the value at an offset after that (docs/store.md, "A
  persistent root's object"); a start whose entry's schema hash is not
  the program's rewrites the object before any root is mapped, or ends the
  cell for a later form or a change the rules refuse; the walk over the
  variable-size kinds in `lib/schema.c`, a growing record's fields
  appended before its growing one, every length of the old value checked
  against its blocks, an `opt link` that lands on no value written as
  `None` and a bare one the end of the cell.
  `tests.chainwide`, `tests.chain`'s later form, run under one binary
  path, shows the rewrite, the links walked back after it, and the
  earlier form's refusal. Measured: docs/measurements/lang-a8c-objects.md.
- **Built (the development start):** `SYS_CELL_DISCARD` in `CELL_START`
  and in the boot info's new `flags` word (cell/sys.h), set by `sv` for
  `discard=<cell>` on its line and for a start that asks, which init
  passes on from the gateway's `garden load ... discard` and `garden
  start ... discard`; under it the start's read of an entry or an object
  of another form it cannot read gives the root its zero value or a new
  object, with the line of docs/lang.md 3, "A development start".
  `tests.userbad` and `tests.chain` show it; nothing on the cell-to-`sv`
  path changed.

- **Builds:** the root's schema in every entry, the entry's next
  version (docs/store.md, "A persistent root's entry"): the names and
  the types of fields and variants at every depth and the counts, a
  type's own name left out, with a kind for a `slice` and for the
  counted `arr` and `buffer` from its first form, since A12b changes
  what an entry holds too and whichever of the two is built second
  reads the other's. The schema hash as the hash of those bytes, so
  that an entry of the program's own shape is known by one comparison
  and read as A8a reads it. The start's read of any other entry as one
  walk over the entry's schema and the program's: a field the entry
  lacks its zero value; a field the program lacks kept beside the root
  and written back by `commit`; any other difference, and an enum's
  value of a variant the program does not know, the end of the cell
  with a line that names the root and what differs, the entry left as
  it was. `deprecated` after a field's type: the source's alone, a read
  allowed and a write refused at build. The development start: an
  option of the start under which a root whose entry cannot be read is
  its zero value, with the warning in the log. For a root that is an
  object: its schema kept with it, an object of an earlier shape
  rewritten at the start into a new one that the entry names in one
  commit, with a line that says what was converted and how long it
  took, and an object of a later shape the end of the cell.
- **The step's note settles:** the schema's bytes; where the fields a
  program does not know are kept while it runs; how a record with a
  deprecated field is constructed whole; the form of the development
  start, which is a word of the start and a bit in what a cell is told
  at its start; where an object's schema lies; and whether an entry of
  version 1 is still read, nothing being released.
- **Observable:** `type User = rec name str, age int;` committed, then
  `rec name str, age int deprecated, born int, email str` reads it with
  `born` 0 and `email` `""`; the first program, started again on what
  the second committed, reads `name` and `age` and commits, and the
  second then finds `born` and `email` as it left them; two instances
  joined by `garden link` with a replicator, one on each form, each
  read the other's entry; `rec name str, born int` on the first's entry
  ends the cell with its line and leaves the entry, and a development
  start of it prints the warning and reads an empty user; a `buffer` of
  records whose element gained a field is rewritten at the start, says
  so, and reads back every element. Until A12 the same with a counted
  byte array for the string.
- **Measured:** the start of a root whose entry is of the program's
  shape against A8a's; a start that walks; the rewrite of
  `tests.chain`'s object after its element gained a field.

#### A8e Roots in a namespace the starter gives

After A8g's first change, since the binding is made at a `spawn`. A
namespace has one writer, and a reader sees it as it was committed at
its start (lang.md 3).

- **Builds:** `persist name T in namespace;`; the binary's list of the
  namespaces it needs, each as read or as written, by whether the
  program commits a root in it; the binding at a `spawn`, a clone of
  the spawner's own table, which reads; the read of such a root at the
  start, from the table as it was committed; and the refusals of a
  spawn, one that leaves a namespace unbound, `chess needs shared`, and
  one that binds a clone where the program writes, `chess writes
  shared`. The first namespaces are the cells' own tables, and a cell's
  own handle with WRITE does not leave it: so until a namespace that is
  no cell's table exists, which waits for a program that needs one,
  every spawn of a program that commits a root in a given namespace is
  refused.
- **The step's note settles:** how a `spawn` writes a binding; the key
  of a root in a given namespace; how the cell reads the table, where a
  mapping of a space at its committed revision is built (docs/kvr.md
  2); what that costs a start; and how the list takes the place of the
  binary's flag that is its first entry already, that the program writes
  its own table, which `sv` holds a start to (cell/sys.h,
  `SYS_BINARY_ONE_WRITER`; docs/kv.md 5).
- **Observable:** a spawned cell reads what its spawner committed, and
  a cell spawned later what the spawner committed since; a spawn
  without the binding is refused with its line, and so is a spawn of a
  program that commits a root in the namespace.

#### A8f `obj T`

- **Builds:** a field that holds another object's id and owns it, moved
  and never copied, deleted with the commit that overwrites it; the
  words that make and open one; references into it rooted in the open
  handle.
- **Observable:** a document of objects, each opened by its field.

#### A8g The spawn side

Two changes: the first before A8e, the second after it.

The first, done:

- **Builds:** `spawn` naming the new cell when its function reaches a
  root, through what it calls, or spawns a cell that is named, and in a
  program where a global's initializer reaches one: the spawner's name,
  `.` and the last word of the function's namespace or a name given,
  `spawn counter "fred" out`, a string literal after the function, 1 to
  63 letters, digits, `-` and `_` (`E010`). `SPAWN`'s `f`, 0 until then,
  the word's IPA (`SYS_SPAWN_WORD_MAX`); `sv` names the cell
  `<spawner>.<word>` and gives it its table, a store whose id is chained
  from its spawner's key and the word, which no start's name reaches, on
  its binary's heap, never forked, its spawner's development start
  passed on; the cell's start reads every root of the program from it.
  `SYS_E_BUSY` for a table a live named cell holds, which `spawn` gives as
  `None`: every spawn is an `opt cell`, since whether one names its
  cell is known only from the whole call graph, after the checker typed
  it, and `try spawn` is the old form. `sv` refuses a word from a cell
  spawned without one. Lifts A8a's refusal of a spawn and an
  initializer that reach a root; `E030` is now a name where there is
  none to give, a name given to a spawn whose cell keeps no root and a
  named spawn of a function of the root namespace with none given.
- **Observable:** `tests.spawncount`: its cell's count and fred's, each
  its own across boots; a second spawn under fred while fred lives
  `None`, and one after it ended finding fred's count; a cell named by
  its namespace's word keeping a root that is an object; four unnamed
  workers as before. Two Gardens joined by `garden link` with a
  replicator carry a spawned cell's table between them, its id the
  same on both. `lang/test.sh` has `E030`'s two refusals and the
  program whose initializer names every spawn.
- **Measured** (docs/measurements/lang-a8g-spawn-names.md): a named
  spawn to its cell's start against an unnamed one, `tests.spawnbench`;
  `tests/spawn`, `tests.actors` and `tests/cells` against main.

The second, not built:

- **Builds:** `spawn` of a `prog`, which step L5 of
  docs/source_plan.md built the Mac's side of, with the namespaces its
  binary lists bound as A8e binds a function's.
- **Observable:** a program that spawns another by its hash, and the
  refusal `E036` gone for it.

### A9 The raw subset and the runtime in the language

- **Builds:** `raw fn`, `asm` with named operands as the C compiler's
  inline assembly, `at`, `align`, `section`; the refusal of `raw` outside
  the runtime package; C symbol names for the functions `start.S` and
  `vectors.S` call and for `memcpy` and `memset`, which the C compiler
  emits calls to. Then, one file per change, each measured:
  `cell/mmu_window.c` first, since it uses four of the seven raw things
  in 64 lines; `cell/hcall.c`, the ring and the doorbell; B1's
  `cell/stack.c`; `cell/mem.c`; `cell_init`. `start.S`, `vectors.S` and
  `mmu.S` stay as they are. A test app that needs `raw`, as `tests/idregs`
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

### A11 The array words

The design is docs/lang.md 2, "Types".

- **Builds:** `vec T` under the word `buffer T`; `fix n T` as `arr n T`
  and `bound n T` as `buffer n T`, the count before the element type,
  where `fix` and `bound` have it. Nothing else changes: a counted `arr`
  has no length in front, as a `fix` has none; a counted `buffer` is
  full at its count, and the `push` past it ends the cell as a `bound`'s
  did, the line now `buffer full`; both `buffer`s have the operations `vec` and
  `bound` share, `push`, `trim` and the assignment of a whole value.
  `push` keeps its name and its form. A count may be a constant, as
  today, and so may a channel's depth, so `channel arr Item DEPTH` is
  told from an `arr` of `Item` elements where names are resolved, not
  where the text is parsed. A type word is not reserved as the name of a
  local, a field or a namespace, so `wgpu`'s field and namespace
  `buffer` stand.
- **Observable:** `src/`, the compiler's tests and the examples of
  docs/lang.md in the new words, and the C of every program byte for
  byte what it was.
- **Deletes:** the words `vec`, `fix` and `bound`, which no longer
  parse, and the first table's rows for them.
- **Done** (rsms/garden#208). In a type the parser takes a name after
  `arr` or `buffer` as the count when a type follows it, since nothing
  that follows a whole type begins one (`lang/parse.c`, `at_count`), and
  the checker holds it to a constant; where a type is written as an
  expression the resolver and the checker take the name as the count
  when it resolves to a constant and as the element type when it does
  not (`lang/resolve.c`, `type_run`; `lang/call.c`, `type_from_exprs`;
  `lang/const.c`, `const_is_count`). `lang/test/build_counts.g`,
  `err_counts.g` and `tree_typewords/` hold each place and the names a
  type word leaves free. The C of every program is what it was but for
  a type's name where the C prints one, the runtime's comment over
  `g_write`, and `buffer full`; a program's code hash changed where it
  writes one of the words as an expression, which the prelude's
  printers do (`arr 20 byte`). The stored form did not change: A8c's
  schema had the kinds of the new words from its first form, and a
  store written before the step reads back after it.

### A12 `slice T` and `str`

The design is docs/lang.md 3, "Slices". Three steps.

- **Builds:** the type `slice T`, 16 bytes, of a fixed-size `T` that
  holds no slice, and `str`, which is `slice byte`: the bits of the 16
  bytes, with elements that fit 15 bytes in them, sixteen zero bytes the
  empty slice and the zero value, and one case kept free for an array
  named by its hash; a local or a parameter of the type as a read-only
  borrow with a root, as a `view` has one; an `arr`, a `buffer` or a
  `view` borrowed as a slice where one is expected, a range of a slice,
  `len`, an index, `for`, and `copy s` as an `arr`; a string literal
  typed `str` in static data and never copied at its binding, a
  constant of one a `str`, and the prelude's printers taking one; a
  slice as a field of a record on a data stack, its elements behind a
  value of a fixed size and in a second part of the region of one that
  grows; the assignment that copies elements in and leaves the old ones
  dead; and every copy of a holding value, a `let`, a `push`, an
  assignment and a result, as the record and its live elements.
- **Observable:** a program that keeps records with names of both
  lengths in a `buffer`, replaces some, copies the buffer and prints
  both; a write through a slice and a slice of slices refused when the
  program is compiled; a literal bound with no data stack, by the stack
  report's count.
- **Measured:** a `str` argument against an `arr byte` copied onto the
  parameter's stack, and a copy of a `buffer` of records with slices
  against the same records with counted `buffer`s.
- **Deletes:** the literal as an `arr byte` copied at its binding, and
  `const NAME arr byte = "..."`, which becomes `const NAME str`.
- **Done** (rsms/garden#220). The 16 bytes' last is the head: below 16 the short form,
  `0x40` the form a holder keeps, an offset from the slice, `0x80` a
  borrow's, an address, and `0xC0` free (lang/emit.c, `slice_decl`). A
  value that holds a slice, a rec or an `arr n T`, is a shape of its own
  in the stacks pass, `SH_HELD`: a fixed layout, so a field or an
  element, and a value on a data stack, 8 bytes past its base, where
  the top of its elements is; a buffer of them keeps their slices'
  elements in its stack's second GiB (lang/stacks.c `holder_shape`,
  lang/emit.c `holder_fns`, lang/cstack.c). A slice stored goes behind
  the top and a field read is borrowed; every copy is the record and its
  live elements. A whole new value of a record that holds slices goes
  behind the old one, so it shrinks nothing; a buffer's still does. An
  `opt`, an enum, an `arr T` and a counted buffer that hold one, and a
  record with one and a variable-size field, are refused (`E026`), and
  so is a `ref` of a slice (`E025`): `push` of a slice returns the new
  element borrowed. The prelude's printers, `write`, `sendraw`,
  `sha256`, `decode`, `load` and `panic` take a `str`; the programs of
  `src/` and the compiler's tests that gave a literal where an `arr
  byte` is wanted copy it, `copy "..."`, and their functions that only
  read bytes take a `str`. `tests.names` is the program; the refusals
  are `lang/test/err_slices.g`, `err_slice_elems.g` and
  `err_holders.g`, and `stacks_literal.g` binds a literal with no stack,
  where the step before took one a binding. Measured
  (docs/measurements/lang-a12-slices.md): a `str` argument costs 0.6 to
  0.7 ns at every length, an `arr byte` one 42 ns at 4 KiB; a copy of a
  buffer of records with two `str` fields costs what one with counted
  buffers does, 1.4 against 1.3 ns a record, when the names fit 16
  bytes, and 5.2 to 5.6 when they do not.

#### A12b Slices in persistent roots

- **Builds:** a slice counted as its 16 bytes where the compiler decides
  whether a root is an entry or an object, so a record with slices is an
  entry; the entry's value as the record and its live elements, each
  slice's length and offset checked by the read at a start and by
  `commit` before it writes (docs/store.md, "A persistent root's entry",
  gains the form); `commit` of a value past an entry's 1,048,495 bytes
  ending the cell before it writes, with a line that names the root and
  the size; in a root that is an object, the two parts that grow in one
  run of slots, the buffer's elements and the slices', and the count of
  dead elements in the object's header (docs/store.md, "A persistent
  root's object").
- **Observable:** `persist user User;` with `name str, age int, email
  str` keeps a name longer than 15 bytes from boot to boot, takes a
  longer one, and reaches another instance through `garden link` with a
  replicator; a `str` field added at the record's end reads `""` once
  A8c reads a record that gained fields; a commit past the limit ends
  the cell with its line and leaves the entry as it was; an object
  whose slices were replaced says how many bytes of it are dead.
- **Measured:** the start and the commit of a root with slices against
  the same bytes in counted `buffer`s, as docs/measurements/lang-link-check.md
  did for links.

#### A12c Slices across cells

- **Builds:** a fixed-size record with slices as a message type: the
  payload the entry's form, within `SYS_MSG_MAX`; `decode`'s check of
  every length and offset; the received value's slices as borrows of
  the message's bytes; `E029` no longer refusing the shape.
- **Observable:** two cells that exchange such records, a string of
  each length in them; a message whose slice points past its end
  dropped as malformed.

Not steps yet, each built when a program needs it: a slice of slices
(`slice str`); an `==` of two slices, which A12 refuses (`E008`); the compaction of an object at a start, when its dead
elements outweigh its live ones; an array past a threshold kept by its
hash, which waits for a blob (docs/blobs.md); `slice n T`; and a
`buffer` inside an element, which this plan leaves out.

## 4) What the OS changes, by step

| step | change | where | review |
|---|---|---|---|
| B1 | stack entries and guards in the constant level-1 table, 64 level-2 tables in `.bss`, the data-abort path, the page pool, a constant native stack | `cell/mmu.S`, `cell/vectors.S`, `cell/stack.c`, `cell/cell.ld`, `cell/sys.h` | MMU and vectors: flagged, human review |
| B2 | mailbox Channels, pull receive, the taken event, holder counts, `SPAWN`, the Cell kind, exclusive WRITE | `cell/sys.h`, `sv/cap.c`, `sv/cell.c`, `cell/hcall.c` | ABI: its own note, flagged, human review |
| A8a | nothing in `sv` or `cell/`; generated code over the default store's tree | `cell/kv.c`, `lib/kvt.c` used, not changed | none |
| A8b | runs of the space slots that grow: a block mapped at its first touch, after a grow when past the space's end, by the fault handler's second classification, a translation fault in the space slots; no change to `sv`, `cell/sys.h` or the tables | `cell/vectors.S`, `cell/mmu_space.c`, `cell/cell.h` | exception vectors: flagged, human review |
| A8c, A8e to A8g | each step's own note; A8c's development start is a bit in what a cell is told at its start; A8g's first change gives a spawned cell a name and a table of its own: a word in `SPAWN`'s `f`, a table whose id is chained from the spawner's and the word, the refusal of a table a live named cell holds | `cell/sys.h` and `sv/` for A8c's bit and for A8g | ABI: flagged, human review |
| A11, A12 to A12c | nothing in `sv` or `cell/sys.h`; A12b gives an object's run a second part that grows and its header a count | `cell/mmu_space.c`, `cell/cell.h` for A12b, if the run's split is the runtime's | A12b: what a cell may map, flagged if `cell/` changes |
| A9 | `cell/` rewritten a file at a time | `cell/*.c` | everything a cell may touch: flagged, per file |

Track A's other steps change nothing below `apps/`.

## 5) Not in this plan

A compiler in the language and a toolchain cell; `sv` in the language
(docs/project.md decision 9 holds); the Pi; process mode; a database;
read-only references; `move` on a send (`transfer`); `sleep` and timers
(`sleep` is refused as `E035` until `sv` has a timer op: the scheduler
would count a sleeper as waiting on an event and `WAIT` for it); modules
beyond one program. Each comes with the app or the measurement that needs
it.
