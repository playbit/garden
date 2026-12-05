# Many cores with cells

A G program uses more than one core by starting more cells. This plan
makes that cheap enough to be the only answer: one spelling for the three
things a program can start, fast messages between running cells, and large
data that crosses without a copy. Threads inside a cell were designed and
set aside on 2026-12-04, because a thread could do no I/O and its fault
would end the whole cell.

Lines marked **Guess** are not checked against code or a measurement.
Questions for Rasmus are numbered Q1 to Q7 and collected in section 6.

[G specification, section 4](lang.md#4-concurrency-coroutines-in-a-cell-actors-across-cells) ·
[Mailbox protocol](mailbox.md) · [Concurrency in a cell](concurrency.md)

## 1) Where G stands

| Hand-off | Measured | Source |
|---|---|---|
| Two coroutines in one cell, one round trip | 19 to 21 ns | `tests.pingpong` |
| Two cells through the supervisor, one round trip | 91 to 104 µs | `tests.ping` |
| Two running cells through a shared-memory ring, one round trip | 271 to 434 ns | prototype, not in the tree |
| The same ring when the peer sleeps | 85 to 158 µs | prototype |
| `spawn f` to the child's `STARTED`, median of 28 | 753 µs | timers in `sv`, not in the tree |

All five were taken on 2026-12-04 on a Mac17,7 under heavy load from other
work (guest with 4 vCPUs, kernel 7.3.3). They are good for orders of
magnitude only. A run on a quiet machine comes before any of them becomes
a [measurement entry](measurements/).

What the numbers say:

- A hand-off between cells costs about 5,000 times one inside a cell, so
  today work is worth sending to another cell only in pieces of a
  millisecond or more.
- A ring removes the supervisor from the path while both cells run, which
  is the case that matters for a busy pool of workers.
- Starting a cell costs most of a millisecond. Programs that want many
  cores keep their workers alive and feed them, they do not start one per
  job.

A program that wants many cores needs three more things from G and
Garden, which are sections 3 to 5:

| A program that does this | Is held back today by | Step |
|---|---|---|
| Hands many small jobs to a pool: a build, a search, a server's requests | 100 µs for each hand-off | C1 |
| Works in place on shared numbers: pixels, samples, an index | `load` and `store` by byte offset, one value at a time | C2 |
| Passes a large buffer to a worker and gets it back: a tile, a frame, a file | a copy, or a move with no promise of return | C3 |

## 2) One word to start things: `spawn coro`, `spawn cell`, `spawn prog`

G has three ways to start something and spells them two ways: `go f args`,
`spawn f args` and `spawn p end`. The two `spawn` forms differ only in the
type of the word that follows. This step (**C0**) gives each its own kind
word after `spawn` and removes `go`.

```mermaid
flowchart LR
    subgraph program["one program, one trust"]
        subgraph cellA["cell"]
            main["coroutine"] -- "spawn coro" --> co["coroutine"]
        end
        subgraph cellB["cell"]
            worker["coroutine"]
        end
        main -- "spawn cell" --> worker
    end
    subgraph other["another program"]
        subgraph cellC["cell"]
            pmain["main"]
        end
    end
    main -- "spawn prog" --> pmain
```

| | `spawn coro f args` | `spawn cell f args` | `spawn prog f "name" end in shared` |
|---|---|---|---|
| Today | `go f args` | `spawn f args` | `spawn (prog f) "name" end in shared` |
| Starts | a coroutine in this cell | a cell of this program at `f` | a cell of another program at its main |
| Gives | `task T` | `opt cell` | `opt cell` |
| Runs | when this coroutine waits, on this cell's core | on its own, on any core | on its own, on any core |
| Globals | the same ones | its own, from their initializers | its own |
| Memory | shared | none shared, but a Memory object both hold | none shared, but a Memory object both hold |
| Arguments | values and moved handles | fixed-size message values and moved handles | one channel end, typed by the target's `endpoint T` |
| Its failure | ends this cell | ends that cell | ends that cell |
| Kept apart by | nothing | the language | the supervisor and the kernel |
| Suspends the caller | no | until the child has started | until the child has started |

Everything else stays as [the specification](lang.md#actors) has it: the
optional name word, `in shared` bindings, the naming rules, what `None`
means, and that dropping a `cell` stops it.

### 2.1 Grammar

- `spawn` is always followed by `coro`, `cell` or `prog`. The three are
  read as kind words only in that position, so `cell` stays a type name
  and `prog f` stays an expression that makes a `prog T` value.
- After `spawn prog` comes either the name of a program's main function
  or a value of type `prog T`. Name lookup tells them apart. Today's
  parentheses around a literal go away: `spawn prog reader.main rx`.
- `spawn f args` without a kind word is an error that names the three
  forms. `go` stays reserved, and `go f args` is an error that says
  `spawn coro`. No old form keeps working (decided 2026-12-04).
- **Q1.** Your note gives `spawn prog f name in shared`. I read it as
  today's argument order with the kind word added, so the channel end
  stays between the name and the bindings: `spawn prog f "name" end in
  shared`. The end cannot go, because it is the child's `endpoint T`.

### 2.2 What `spawn cell` promises

The promise below is what a program may rely on. It is written so that
the supervisor can later run a `spawn cell` child inside its spawner's
address space, on a thread of its own, without any program changing.

1. **Its own globals.** They start from their initializers, never from
   the spawner's current values.
2. **Its own handles.** It holds what it was passed and what it makes.
   Nothing in G lets it name a handle of its spawner.
3. **Its own coroutines, channels and data stacks,** each with the
   [per-cell limits](lang.md#channels) (128 frames, 64 channels, 64 stacks).
4. **Its own schedule.** It runs without waiting for its spawner and may
   run at the same time on another core. A program must be correct if it
   never does.
5. **All of a cell's I/O.** Cross-cell channels, Memory objects, persistent
   roots when it is named, `print`.
6. **Its own end.** A failed check, an exhausted limit or a fault ends that
   cell only. Dropping its `cell` handle stops it without its cooperation.
7. **No shared memory** other than a Memory object both sides map.
8. **Same trust as its spawner.** What keeps a `spawn cell` child out of
   its spawner's memory and handles is that G is memory-safe. A hardware
   boundary may also stand between them, as it does today, but a program
   must not count on it. Code that must be kept out by the machine, such
   as a parser for hostile input held to fewer rights, is started with
   `spawn prog`.

Point 8 is the only one that is weaker than today's behaviour, and it is
the one that leaves room for threads. Today all 46 function spawns are
under `src/tests`, so nothing relies on the stronger reading yet.

**Q2.** Do you accept point 8? The alternative is to promise the hardware
boundary for `spawn cell` as well, which rules out a shared address space
for good. Accepting it changes no code and no other document now.
AGENTS.md and [the project design](project.md) define a cell as an
isolated single-threaded process, and that stays true until someone
builds 2.3, in a change of its own.

Two rules follow, both already true and now stated:

- A program cannot observe an address, a process identity or which core
  it runs on. (`at address` is refused with E031.)
- `spawn cell` arguments stay under the cross-cell message rules. A borrow
  never crosses, even where an implementation could allow it.

### 2.3 What a thread behind `spawn cell` would take

Not planned. Recorded so that the promise above can be checked against it.

- **Supervisor.** A cell that shares its spawner's address space but has
  its own Cell object, capability table, ring and slot, so that points 2,
  5 and 6 hold unchanged. Its RAM, stacks and window sit at other addresses
  in the same space.
- **Compiler.** Globals and runtime state reached through a per-instance
  base in place of fixed addresses. Checked: clang emits local-exec TLS for
  the cell target, one `mrs TPIDR_EL0` per function.
- **Linux.** A task that shares the address space and can be stopped and
  ended alone. **Guess:** `clone` with `CLONE_VM` and without
  `CLONE_THREAD` gives that under strict seccomp and the mapping hook.
- **Elsewhere.** **Guess, from the seL4 manual as I remember it:** a seL4
  thread takes its capability space and its address space separately, so
  "own handles, shared address space" exists there as it stands.

What it would save is small as far as I can tell. `sv` copies the binary
into each cell's RAM (`cell_prepare` in sv/cell.c), and the 150 G test
programs in a current build are 42 KB to 779 KB each. Globals, runtime
state and stacks are per instance either way. **Guess:** the saving is the
binary copy plus page tables, well under 1 MiB a cell, and mapping one
read-only copy of the binary into every cell of a program would get most
of it with no change to the promise. Memory per idle worker cell is not
measured. That measurement comes before any of this work.

### 2.4 Step C0: the rename

One change, whole tree at once.

1. Parser, checker and formatter: the three forms, the two errors. The
   suspension analysis treats `spawn coro` as `go` is treated now.
2. Rewrite the sources: 115 `go` and 46 function spawns under `src`, the
   program spawns, `lang/test`, [lang.md](lang.md), the
   [primer](lang-primer.md) and `tools/primer-bench`.
3. Acceptance: `lang/test.sh` and the tree build pass, and
   `tools/primer-bench` solves no fewer than its 130 of 130 today. Agents
   know `go` from Go, so a loss there is the risk to watch.

**Q3.** C0 touches every G file, and the ring (C1) adds tests that spawn.
I would land C0 first so that C1's tests are written once. Say if you
would rather have the ring first.

## 3) Step C1: a ring under cross-cell channels

In progress in its own design note (project thread "Speed up cross-cell
channels with a ring"), which waits on three choices of yours. In short:

- A cross-cell channel of fixed-size, handle-free values up to 240 bytes
  moves them through two one-page Memory objects, one written by each
  side, and uses its supervisor Channel only to wake a peer that sleeps.
- Version 1 serves one sending cell and one receiving cell. Cloning an end
  to a third cell retires the ring, and the channel continues through the
  supervisor in order.
- Depth, close and failure results match today's, so a program sees no
  difference but time.
- No change to `sv`, the kernel hook, the launcher or seccomp. The work is
  in lang/crtsv.c and the idle path of lang/crt.c.

Acceptance: a round trip between two running cells under 1 µs on a quiet
machine, `tests/hello` unchanged, and no loss when the peer sleeps.

Left for after version 1, by need: one ring read by a pool of workers,
values over 240 bytes, and how long an idle cell polls before it sleeps
(the prototype ran from 355 ns to 4.1 µs a round trip on that choice).

The same ring serves `spawn cell` and `spawn prog` children alike. It
treats the peer as untrusted in both cases.

## 4) Step C2: typed views of a Memory object

Today `map m` gives a `view byte`, and a program reads numbers out of it
with `load T bytes off` and writes them with `store`. A worker that sums
a row of pixels pays a bounds check and an offset computation for each
value, and the code does not say what the memory holds.

Proposed: `map T m` gives `opt view T`, a view of the whole object as
elements of `T`, with ordinary indexing, slicing and `for`.

- `T` is a **plain** type: a number, or a record or fixed array of plain
  types. Every bit pattern of a plain type is a valid value, so nothing
  another cell writes can make an invalid one. `bool`, variants, options,
  links and handles are not plain.
- A mapping of a read-only clone is a `slice T`. **Guess:** today it is a
  `view byte` whose writes fault, which this would tidy.
- Two cells that write the same element race. G gives the value one of
  them wrote, never a torn check. Ordering is the program's business,
  through `std.atomic` or by giving each worker its own range.

One design point decides the cost. A view of memory that another cell can
write must compile every G read to exactly one machine load. Otherwise the
C compiler may read twice, and a value that passed a check can differ when
used. **Guess:** the generated C reads mapped views with plain loads today,
which allows that. Single loads block vectorising, which is most of the
gain for pixel and sample loops. So:

- **C2a.** Typed views whose every read is one load. Sound under sharing.
  Measure a tile loop against `load`/`store` and against a private buffer.
- **C2b.** If C2a shows the loss, a typed view of memory this cell holds
  alone compiles as a private buffer does. A cell holds memory alone when
  it was lent to it (C3), because the supervisor revokes the lender's
  mappings for the length of the loan.

**Q4.** Is `map T m` the spelling you want, with `map m` kept as the byte
form?

## 5) Step C3: lend memory for the length of a call

A message carries at most 4,000 bytes, so anything larger already crosses
as a `cap Memory`. G can move one in a message today, and the worker can
move it back. What a move lacks is the promise of return: a worker that
fails or forgets keeps the memory.

The supervisor already has loans
([mailbox.md, section 5](mailbox.md#5-handle-rights-moves-and-loans)).
An attachment can be sent as LEND. The lender's mappings are revoked and
its handle is reserved. The borrower can use the object but can neither
clone nor pass it on. When the borrower drops the handle or ends, the
lender gets its handle back with a `RETURNED` event. A cell can have 32
loans out. G does not expose any of this (no use of `SYS_CAP_LEND` under
`lang/` or `src/`).

```mermaid
sequenceDiagram
    participant A as lender coroutine
    participant S as supervisor
    participant B as worker cell
    A->>S: send Job with pixels lent
    S->>B: Job, pixels mapped for B alone
    Note over A: other coroutines of the cell keep running
    B->>B: work in place
    B->>S: drop pixels, or end
    S->>A: RETURNED
    Note over A: maps pixels again and continues
```

What G needs:

1. A way to mark a handle in a sent value as lent. Sketch: `send tx Job {
   pixels: lend m, lo, hi }`. The binding `m` is then reserved: it can be
   dropped, which gives up the claim, or waited for.
2. A suspension point that waits for the return and makes the binding
   usable again. Sketch: `await m`. It suspends one coroutine, as every
   other wait in G does, so the cell keeps serving its other work.
3. On the worker's side nothing new: the handle arrives in the message
   with the lent rights, and its scope end returns it.

A call with a result is then a lend, a `recv` of the reply and an `await`
of the loan, which a library function can wrap.

Cost. **Guess:** a loan and its return are two trips through the
supervisor plus a map on each side, about 250 µs today (map and unmap
measured near 30 µs, a trip near 100 µs). Copying runs near 10 GiB a
second, so a loan pays above roughly 2 MiB. The ring cannot carry it,
because handles cross only through the supervisor. If loans of small
buffers matter, the answer is a long-lived shared object and typed views
(C2), not a faster loan.

**Q5.** Are `lend m` in a sent value and `await m` for its return the shape
you had in mind from seL4, or do you want one call form that sends, waits
and returns the reply together?

## 6) Order, and what I need from you

```mermaid
flowchart LR
    C0["C0 spawn kinds"] --> C1["C1 ring"]
    C1 --> C2a["C2a typed views"]
    C2a --> C3["C3 lending"]
    C3 --> C2b["C2b fast views of lent memory"]
    C1 -.-> M["measure on a quiet machine"]
```

Each step is its own change with its own review, and each keeps the tree
building and `tests/hello` running.

| | Question | My answer unless you say otherwise |
|---|---|---|
| Q1 | Does the channel end stay in `spawn prog f "name" end in shared`? | Yes |
| Q2 | Is `spawn cell` kept apart by the language only (2.2, point 8)? | Yes |
| Q3 | C0 before C1? | Yes |
| Q4 | `map T m` for typed views? | Yes |
| Q5 | `lend m` and `await m`, or one call form? | The two pieces |
| Q6 | PR 53 (scheduler state per worker) prepared for threads in a cell. Close it? | Close. It adds an indirection nothing uses now, and 2.3 would need a different one |
| Q7 | The specification says "actors" for cells in section 4. Rename the heading to "Cells" with C0? | Yes |

## 7) Out of scope

- Threads that share globals or a scheduler inside one cell.
- Starting a cell as a copy of a running one. Every cell page is a shared
  mapping of one supervisor file, so Linux has no copy-on-write to offer.
- Making `spawn` itself faster. Of its 753 µs, task creation is about 70
  and about 480 pass after the supervisor's part, not yet broken down.
  Long-lived workers make it a start-up cost.
- Function values. Wanted, separate work.
