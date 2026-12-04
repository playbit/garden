# Threads in a cell

Status: design spec, draft for review. Nothing here is built.
**Guess** marks an inference that no run or measurement has checked.
**Q** marks a question for a person. Section 12 collects both.

**Decided, 2026-12-04:**

- The shape: a pool of worker threads inside a cell, with a scheduler in
  the generated runtime in the manner of Go's (section 2). One thread
  per coroutine and a pool of worker cells were both turned down.
- The start: a form of its own, `thread_spawn f args`, and not `go`
  alone (4.4).

**Open:**

- Whether to build the workers at all, or to stop at fast channels
  between cells. Section 2.2 puts two measurements before step T5. **Q0.**
- Whether `go` becomes `coro_spawn` (4.4, **Q2**).
- Whether a worker gets its own copy of the globals and no shared
  scheduler, as in Goose (2.3, **Q7**). That would replace E039 and
  most of section 5.

[Concurrency invariants](concurrency.md) · [Coroutines and channels](lang.md#4-concurrency-coroutines-in-a-cell-actors-across-cells) ·
[Cells and supervisor threads](m3.md) · [Data stacks](stacks.md) · [Shared ABI](../cell/sys.h) · [Task pipes](../cell/task.h)

## Summary

- G has Go's surface today: `go`, `await`, channels and `select`, as
  stackless coroutines on the one thread of a cell. The goal is to run
  coroutines of one program on several cores.
- **Worker threads inside a cell**, not a pool of worker cells. A local
  channel round trip costs 17 ns and a round trip between two cells
  costs 50 µs. A pool of cells cannot make `go`-style code parallel at a
  useful grain, and it would rebuild threads out of processes.
- **Measure before changing what a cell is.** No existing program gets
  faster from this, and a ring in shared Memory between worker cells may
  give most of the gain for none of the changes below G (2.2).
- **One home worker, up to three helpers.** The home worker is the cell
  as `sv` knows it today: it alone uses the ring and reads the completion
  queue, and it runs `main` and every `go` coroutine. Helpers run only
  coroutines that the checker proved share no global state.
- **Parallel start is a form of its own**, `thread_spawn f args`. `go`
  keeps its meaning and its cost. A program without `thread_spawn`
  compiles to the C it compiles to today and its cell is
  single-threaded, so every current invariant holds for it as written.
- **Globals stay unshared.** A parallel root may not reach a writable global
  or a persistent root. Shared mutable state between workers is a
  `cap Memory` view with atomic operations, the same mechanism worker
  cells use.
- **Strict seccomp stays.** The launcher creates and seals every helper
  before the program is mapped. Workers park with `read` and wake with
  `write` on pipes, which strict mode allows.
- **`sv` keeps stopping the cell to serve it.** Helpers reach `sv` only
  through the fault slot. `sv` gains one pipe and one write.
- **Work stealing uses FIFO rings, as Go's scheduler does**, not a
  Chase-Lev deque. The owner's end of a Chase-Lev deque is LIFO, which
  starves a coroutine behind one that yields.

## 1) Where things stand

| Fact | Where |
|---|---|
| A coroutine is a frame and a `switch` on its resume point. It runs on the native stack of whoever dispatches it and keeps nothing there between turns. | lang/cco.c |
| The scheduler is one FIFO run queue of frame indices. Frames (128), channels (64), the channel arena (64 KiB) and the queue heads are plain `.bss`, used without locks. | lang/crt.c |
| The checker assumes a coroutine has every global to itself between two suspension points. A borrow into a shrinkable global cannot be held across one. | lang.md "Binding and references", E022 |
| `go` takes no borrow of a local, parameter, temporary or shrinkable global. Handles move into it. | lang.md "Coroutines", E021, lang/test/err_go_borrows.g |
| The launcher enters strict seccomp before any program byte is mapped. After that the task can `read`, `write`, `exit` and return from a signal. | linux/cell/launcher.c:94 |
| The kernel hook maps into a task only if that task's seccomp mode is strict. It looks at the task the pidfd names and no other. | linux/task-map.inc |
| `sv` stops the task with `SIGSTOP` and waits for the stop before it reads the ring or the fault slot. It reads message payloads in place. A cell in `WAIT` stays stopped. | sv/task.c, sv/cell.c `serve_slots`, `op_wait` |
| One command pipe, one response pipe, one ring, one completion queue, one fault slot, one 1 MiB native stack and one 64 KiB signal stack per cell. | cell/task.h, cell/sys.h, launcher.c |
| The kernel is built for four CPUs. The web host has one. | linux/garden.config, web.md |

Measured costs that decide the design, all on the M5 Max VM:

| Operation | Cost | Entry |
|---|---|---|
| Round trip between two coroutines over two unbuffered channels | 17 ns | [lang-a7-actors](measurements/lang-a7-actors.md) |
| One synchronous op through the ring | 22 to 25 µs | [measurements](measurements/README.md) |
| Request and reply between two cells, one doorbell a side | 50 µs | [el0-cells](measurements/el0-cells.md) |
| The same in G over two cross-cell channels | 104 µs | [lang-a7-actors](measurements/lang-a7-actors.md) |

## 2) The choice

Decided: **A**. B and C are recorded with the reasons they lost.

**A. A pool of worker threads in a cell.** A cell becomes a Linux thread
group of up to four sealed threads in one address space with one
capability table. The generated runtime schedules coroutines on them.

**B. Single-threaded cells and a pool of worker cells.** Cells stay as
they are. A program spawns worker cells, shares a `cap Memory` with them
and distributes work over cross-cell channels.

**C. One Linux thread per coroutine.** Every `go` gets a thread of its
own and Linux schedules them. No scheduler in the runtime. Section 2.1.

| | A: workers in a cell | B: pool of worker cells |
|---|---|---|
| A channel operation between two parallel tasks | Tens of nanoseconds plus a lock | 50 µs and up, through `sv` |
| What a parallel task can be handed | Any value, by copy or move, as `go` takes today | A flat message of at most a page, 16 slots deep |
| Globals, data stacks, capability table | One of each. Tasks move between workers freely because frames are stackless. | One per cell. A handle is valid in one cell, so a task holding one cannot move. |
| Smallest useful task | **Guess:** a few microseconds | **Guess:** a millisecond |
| Memory per extra core | Share of one 2 MiB block | A cell: 4 MiB of RAM, a slot, a service thread |
| Fault domain | The cell | The worker cell |
| Launcher, kernel hook, `sv` | Changed, section 7 and 8 | Unchanged |
| concurrency.md 1, 5.2, 8 | Amended, section 10 | Unchanged |

B is what [concurrency.md](concurrency.md) section 1 describes, and it
already works. What it lacks is atomics, which the atomics change adds.
B stays the right tool when the point is isolation, or when workers are
different programs.

B cannot reach the goal. Three reasons, in order of weight:

1. **Grain.** Every hand-off in B costs three thousand times what a local
   channel costs. Code written with `go` and channels cannot be made
   parallel by moving it to cells unless each task runs for milliseconds.
2. **A transparent pool is threads rebuilt from processes.** To let a
   coroutine run on whichever worker cell is free, the cells would have
   to share the frame table, the channels and every data stack at the
   same addresses, and a coroutine holding a capability still could not
   move. A crash in one worker would leave that shared state torn, so
   the fault domain would be the group anyway.
3. **Replay is not what B keeps.** Worker cells that share Memory are
   already outside deterministic replay. Section 5.2 of concurrency.md
   names concurrently modified shared memory as unreplayed.

A's costs are real: a kernel check, a launcher that creates threads, a
changed invariant, and locks in the generated runtime. The design below
confines each. A program that does not ask for parallelism is untouched
in its source, its emitted C, its launcher path and its invariants.

What would reopen this: a decision that no cell may ever hold more than
one thread, for example to keep live migration to one register set.
Then B with atomics is all there is, and G gets no parallel coroutines.

### 2.1 Why not one thread per coroutine

C has two real merits. The runtime needs no run queues, no stealing and
no worker parking. And Linux preempts, so a coroutine that computes for
a second cannot starve another, which A never gives.

It lost on four points.

1. **A coroutine switch becomes a thread switch.** Two coroutines trade
   a message in 17 ns today because a switch is a function return. With
   a thread each it is a futex wake and a context switch. **Guess:** a
   few microseconds in the guest, a hundred times slower, for every
   `go` in every program and not only for parallel ones.
2. **Seccomp would have to widen.** A sealed cell cannot `clone`. C
   needs a filter that admits `clone`, `futex` and `sigaltstack`, and a
   kernel hook that accepts that mode, or else every thread made before
   sealing, which is a fixed pool with a queue in front of it. A cell
   that needs only `read`, `write`, `exit` and signal return also stays
   easy to carry to another kernel, seL4 for one.
3. **`sv` stops the whole task before every read of cell memory.** A
   group stop has to stop each thread. **Guess:** the cost of a ring op
   would grow with the number of live coroutines, up to 128.
4. **Stacks give C nothing.** G has no recursion and keeps variable-size
   values on data stacks, so a stackless frame is already smaller than a
   small or growable stack. Split stacks are not needed under A or C.

The hard part is the same under A and C: the checker assumes a coroutine
has every global to itself between suspension points (section 4).

### 2.2 Whether to build this at all

Section 2 settles which shape threads take. Whether G needs them is a
separate question, and it is open (**Q0**).

**What `spawn` is today.** `spawn f args` starts a fresh cell from the
parent's binary. It is not a copy-on-write fork: `sv` clears the child's
RAM and copies the binary in, and the child runs every global
initializer again ([mailbox.md](mailbox.md) 6). Nothing of the parent's
state carries over but the arguments.

| | `spawn`, a worker cell | `thread_spawn`, this design |
|---|---|---|
| Start | Median 5.0 ms into a fresh slot, 2.8 ms into a used one ([cell-started](measurements/cell-started.md)) | **Guess:** under a microsecond. A frame, a queue push and at most one pipe write. |
| A message between two running units | 50 µs, 104 µs in G | **Guess:** tens of nanoseconds |
| What a message holds | Flat bytes, 4000 at most | Any value, handles and tasks included |
| Memory per unit | 4 MiB of RAM, a slot, a service thread | A frame and its data stacks |
| Writable globals | Its own, initialized again | None (E039) |
| Shared mutable state | A Memory object and atomics | A Memory object and atomics |
| Fault domain | The worker cell | The whole cell |

**Go's property does not carry over.** In Go any goroutine may run on
any core, so a program written with goroutines and channels spreads over
the cores with no further thought. That rests on Go's memory rule:
goroutines share the heap, and a race is the program's bug. G refuses
that rule (4.4, first row) and keeps an app's state in globals. So here
a `go` coroutine stays on the home worker, and only a coroutine the
checker proves to share nothing runs elsewhere. No existing G program
gets faster. A program becomes parallel where its author writes
`thread_spawn` over a root that shares nothing.

That makes a parallel coroutine the same kind of thing as a worker cell:
an isolated unit that talks over channels, in Erlang's manner more than
Go's. The two differ in cost, about a thousandfold in start and in
hand-off, and in what can be handed over.

**So the question is who needs the grain in between.** A task that runs
for milliseconds is served by worker cells today. Only threads serve a
task of microseconds: the tiles of a frame, the parts of a digest, the
rows of a decode, a map over a slice. **Guess:** few programs in `src/`
have such a task now. By a grep, all 46 uses of `spawn` in `src/` are
under `src/tests`, so no app or system program has yet reached for the
coarse form either.

**Many cores.** This design stops at four workers because the kernel is
built for four CPUs. The limit can rise with the kernel's. What grows
with it is the stop `sv` makes before each ring op, which must stop
every worker (guess 1 of section 12).

**The cheaper thing: fast channels between cells.** With atomics, a
channel between two cells can be a ring in shared Memory, written in G
as a library. A send to a running peer is then a few atomic operations
and no trip through `sv`. **Guess:** tens of nanoseconds where the
cross-cell channel costs 50 µs. `sv` is entered only to wake a peer that
sleeps. Nothing changes in the launcher, the kernel hook, seccomp, `sv`
or the invariants. This is B of section 2 with its first objection, the
grain, mostly answered. What it leaves:

- A start still costs milliseconds. A pool started once hides that.
- A message is flat bytes. A handle, a task or a channel does not cross.
- Each worker is a cell: 4 MiB, a slot, its own globals.
- A clone of a Memory handle is read-only (lang.md, `clone`). **Guess:**
  a ring therefore takes one object a direction, the sender owning the
  data and the tail and the receiver owning the head.
- A peer that waits either spins, which holds a core, or sleeps in `sv`
  and costs 50 µs to wake. A parked helper costs one pipe write.

**Proposed gate.** T1 to T4 change the compiler and the generated
runtime alone. T5 changes what a cell is. Before T5, measure:

1. **The ring.** A shared-memory ring between two worker cells on T1's
   atomics: the round trip with both sides running, and with the peer
   asleep. Baselines: 17 ns in a cell, 50 µs between cells.
2. **The agents.** The primer-bench task of 4.4, also written with
   worker cells and that ring: do agents get it right as often as with
   `thread_spawn`, and at what cost in tokens.

If the ring comes within about ten times of the in-cell channel and
agents manage it, what is left of the case for T5 is the cheap start and
the rich messages, and it should be argued again with those numbers in
hand. Otherwise T5 goes ahead. The factor of ten is a proposal.

### 2.3 A third shape: a worker with its own globals

Raised on 2026-12-04, after the decision above. Not decided (**Q7**).

[Goose](https://aardappel.github.io/goose/) starts a worker with
`thread_spawn` on an OS thread. Its home page says a worker "is compiled
as its own program with its own data stacks and its own copies of the
globals", and that flat values cross between workers through typed
queues by one `memcpy`. The language has no shared mutable memory, no
locks and no atomics. A worker stays on its thread: nothing is stolen.

| | Sections 3 to 5 of this spec | Goose's model |
|---|---|---|
| A writable global in a parallel unit | Refused (E039) | The unit has its own copy |
| Where a unit runs | On any helper, and it may be stolen | On one thread for its life |
| Scheduler | Shared: rings, an injection queue, stealing, locked channels | None shared. Each worker runs today's single-thread runtime. |
| What crosses between units | Any value, over channels | Flat values, over queues |

The copy answers the weakest point of 4.2. An app keeps its state in
globals, so E039 refuses most functions an app would want to run in
parallel. With a copy, a worker reads that state as it was at the start
and writes only its own.

It also removes most of section 5. With no shared run queue there is
nothing to steal, and a channel inside a worker needs no lock.

Garden can carry this model two ways.

1. **A cell per worker.** `thread_spawn f args` is a spawn whose RAM
   starts as a copy of the parent's and not of the pristine binary, with
   the child entering at `f`. The cell is stopped at the `SPAWN` op, so
   `sv` can take the copy. No registers are restored. A cell stays
   single-threaded, and the launcher, seccomp, the kernel hook and the
   invariants stand. It needs a fast start (2.2) and the ring between
   cells.
2. **A thread in the cell** with a copy of the globals for each worker,
   as Goose does it. A start costs microseconds and no task is made. It
   needs step T5 as written, and a way for one address space to hold
   several sets of globals: either every global access goes through a
   base that differs by worker, or each function a worker reaches is
   compiled a second time.

What either carrier has to settle:

- **What is copied.** Runtime state (frames, channels, the completion
  queue) starts fresh in the child. The checker knows which globals `f`
  reaches (lang/roots.c), so the copy can be those alone.
- **Handles.** A handle in a copied global names nothing in the child.
  It reads as moved, or the checker refuses an `f` that reaches it.
- **Variable-size globals.** They live on data stacks, outside `.bss`.
  **Guess:** the copy maps a copy of each such stack's live pages.
- **Unverified:** whether a Goose worker's globals start from the
  spawner's current values or from their initial ones. The spec page
  did not load past its section 5 from where this was written.

The measurements of 2.2 choose the carrier: what a ring hand-off costs,
and where the milliseconds of a spawn go.

## 3) The model

```mermaid
flowchart TB
  subgraph cell["one cell: one address space, one capability table, one ring"]
    H["home worker<br/>main and every go coroutine<br/>globals and persistent roots<br/>the ring and the completion queue"]
    Q["injection queue"]
    W1["helper 1<br/>parallel coroutines"]
    W2["helper 2<br/>parallel coroutines"]
    H -- "thread_spawn f args" --> Q
    Q --> W1
    Q --> W2
    W1 -. "steal" .- W2
    W1 -- "wakes a go coroutine: home inbox and one byte" --> H
  end
  H -- "doorbell and WAIT, pipes 100 and 101" --> SV["sv: the slot's service thread"]
  W1 -. "faults only, through the fault slot" .-> SV
  SV -- "an event on the completion queue, then one byte" --> H
```

- **The home worker is the cell.** It is the launcher's first thread. It
  runs `main`, every coroutine `go` starts, every global initializer and
  everything that touches a global, a persistent root, the ring or the
  completion queue. Its run queue is today's FIFO, in today's order.
- **A helper runs parallel coroutines and nothing else.** It has a native
  stack, a signal stack and a run queue. It never writes the ring and
  never reads the completion queue. It reaches `sv` only when it faults.
- **A parked helper holds no state.** Between turns its native stack
  holds the scheduler loop alone. So a snapshot taken while every helper
  is parked needs the home worker's registers and nothing of the helpers'.
- **With one worker, `thread_spawn` is `go`.** On the web host, under
  `workers=1`, or when a recorder asks for it, a parallel coroutine goes
  on the home worker's FIFO queue and the cell is single-threaded.
- **With helpers, the home worker does not run parallel coroutines.**
  Coroutines are not preempted. A parallel coroutine that computes for a
  second would stop input handling if the home worker picked it up.

Why a word and not plain `go`: section 4.4.

## 4) Language and checker

### 4.1 `thread_spawn`

`thread_spawn f args` starts a coroutine that may run on any worker and
returns its `task`, as `go` does. This document calls it a **parallel
coroutine** and `f` its **parallel root**. `await`, drop and
cancellation are unchanged. Arguments follow `go`'s rules: values are
copied, handles move, E021 refuses a borrow of a local, parameter,
temporary or shrinkable global.

```
fn digest part arr byte -> arr 32 byte = sha256 part

fn main = {
  let a = thread_spawn digest (copy data[0..HALF])
  let b = thread_spawn digest (copy data[HALF..])
  print (try await a) (try await b) "\n"
}
```

**The name is decided.** Three things about it to carry along:

- It is a form like `go f args`, not a call, because G has no function
  values. Function values are separate work and this spec does not
  assume them.
- Nothing creates a thread at that point. The workers exist from launch,
  and what starts is a coroutine that any worker may run.
- "Thread" brings an agent's priors about shared memory and locks, which
  the checker refuses. E039 is what corrects that prior, so its message
  has to say what to do instead. The benchmark of 4.4 shows whether it
  does.

### 4.2 What a parallel root may reach

The checker already summarizes, per function instance, what it shrinks
of each global and propagates that over the call graph (lang/roots.c,
`global_shrinks`). The new summary has the same shape: one bit per
instance, **home**, set when the instance or anything it calls, inlines
or passes a block to does one of these.

| Sets `home` | Why |
|---|---|
| Reads or writes a global that is not frozen | The checker's exclusive-access reasoning (E022) holds only if every such coroutine is on one worker. |
| Reads, writes or commits a persistent root | Same, and the store has one writer. |
| Calls a builtin that puts an op on the ring or reads the completion queue: `print`, `write`, `exit`, `map`, `memcreate`, `memread`, `memwrite`, `walltime`, `randombytes`, `spawn`, `endpoint`, `sendraw`, the display, input, clipboard, mailbox and record calls | The ring has one producer and the queue one consumer. |
| Is a `scrub fn` or calls one | `cell_scrub_call` erases the home worker's fixed native stack interval. |

A global is **frozen** when no reachable code outside its own
initializer writes it, takes a `ref` or `view` of it, or shrinks it.
The program is compiled whole, so this is a walk the checker can do.
Initializers finish before any helper runs.

A `thread_spawn` whose root has `home` set is an error, **E039 Shared**,
naming the first reason on the path: `E039 main:2 Shared digest reaches
global count through hash.note`. Nothing else is refused.

What stays allowed in a parallel root: its own frame and data stacks, frozen
globals, constants, resources, pure builtins (`sha256`, `encode`,
`decode`, `load`, `store`, `push`, `trim`, `monotime`, `cpuTicks`),
channels, tasks, `thread_spawn` and `go`, and views of Memory it owns.

- **`go` inside a parallel coroutine** queues the new coroutine on the home
  worker. Starting it touches only the runtime.
- **A `ref`, `view` or `slice` parameter** of a parallel root must be rooted
  in static data or a frozen global at every `thread_spawn` that starts it.
- **`lang check`** prints `thread_spawn fn digest need 1` in the stack
  report beside the `go` lines.

### 4.3 What needs the home worker at run time

Three things cannot be decided statically, because a handle does not
say where its object lives.

- **A channel that crossed to another cell.** Its sends and receives are
  ring ops (lang/crtsv.c). A parallel coroutine that operates on one moves
  to the home worker: the operation queues the coroutine on the home
  inbox and reports "try again", and the emitted code retries there.
  `select` already retries after a wake that completed nothing.
  **Guess:** `send`, `recv` and `for` over a channel need the same retry
  in lang/cco.c, and that is a small change. The alternative is that the
  home worker performs the op for the parked coroutine.
- **Dropping a capability, a cell or the last end of a crossed channel.**
  These are ring ops with no result the coroutine needs. A helper queues
  the drop on the home inbox.
- **A failed check.** An index or arithmetic failure prints and traps.
  On a helper the message goes through the fault slot, which already
  carries `WRITE` and `PANIC` (sv/cell.c `cell_fault_call`).

### 4.4 Alternatives for globals, and the start form

| Rule | Verdict |
|---|---|
| Go's: any coroutine touches any global, and a race is the program's bug | No. A racing `trim` under an index, or a torn `buffer` header, breaks memory safety, and E022 would prove nothing. |
| Globals are read-only after initialization in a program that asks for workers | No. `src/` has 502 globals. G has no heap and no closures, so an app's state lives in globals. Almost no real program could opt in. |
| Lock types or `atomic T` globals | Not now. Locks need scopes the borrow rules do not have, and they bring deadlock. Memory views with atomics cover the need (4.5). |
| Plain `go` runs in parallel wherever the checker proves it safe | No, see below. |
| `thread_spawn` must be proved safe | **Decided.** |

The last two rows were **Q1**: `go` alone, with the compiler choosing
which coroutines helpers may take, or a start form of its own. It was
decided for the form on 2026-12-04, to be checked by measurement. Both
share every mechanism in this document. They differ in one policy bit:
which roots a helper may take. So the measurement can still overturn it.

For `go` alone: no new surface, nothing to add to the primer, and a
program cannot misuse a word that does not exist. Three things speak
against it.

1. **Existing programs change behavior without a source change.** Today
   a coroutine cannot have run before its starter suspends. `src/` has
   115 uses of `go`. Some would start racing their starter through
   channels and `select` with `default`.
2. **Chatty coroutines get slower.** Most `go` today is for waiting, not
   for computing. A coroutine that exchanges small messages with `main`
   costs 17 ns a round trip on one worker and a pipe wake on two. Go
   hides this with preemption, spinning threads and a guarded `runnext`
   slot. G has no preemption, so the home worker cannot safely pick up a
   free coroutine either.
3. **Silent cliffs.** A `print` added for debugging would silently make
   a coroutine serial. With `thread_spawn` it is an error that names
   the reason.

**G is written and read by agents, and that weighs toward the form.**

- An agent learns from the compiler, not from a profiler. A start form
  makes "this runs on another core" a claim the checker refuses with a
  reason. Under inference the same mistake compiles and runs on one
  core, and an agent does not notice slow.
- An agent edits far from the start site. The error at the
  `thread_spawn` names the path to the edit that broke it.
- An agent reads one definition at a time (`lang show`). Under
  inference nobody can tell from `go f` whether it runs in parallel
  without the whole program.

**Measure it** (agreed). [tools/primer-bench](../tools/primer-bench/README.md)
grades agents writing whole programs from the primer, a coroutine
pipeline and a worker-cell task among them. All 130 runs of its 13 tasks
pass today ([g-primer](measurements/g-primer.md)). Add one task that
needs parallel work and run it under each surface:

| Variant | Starts a coroutine | Starts a parallel coroutine |
|---|---|---|
| a | `go f` | `thread_spawn f` |
| b | `coro_spawn f` | `thread_spawn f` |
| c, the control | `go f` | `go f`, the compiler choosing |
| d, for 2.2 | `go f` | none: worker cells and a shared ring |

Graded: the pass rate, the tokens an agent spends, the primer's size,
and under b whether the 13 existing tasks still all pass. Step T3 is
enough to run a to c, since it checks `thread_spawn` and emits it as
`go`. The benchmark then shows whether agents write roots the checker
accepts, not how fast they run.

**Renaming `go` to `coro_spawn` (Q2).**

- For: `coro_spawn`, `thread_spawn` and `spawn` would each say what they
  start. And `go` brings Go's promise that the coroutine may run on
  another core, which is false in G.
- Against: `go` with `await` and channels is a surface agents already
  write correctly. `src/` has 115 uses, and the primer, lang.md and the
  fixtures change with them. No form or builtin of G has an underscore
  today (`memcreate`, `sendraw`, `atomicload`), so both names would be
  the first.
- Proposed: take the rename if variant b does no worse than a, as a
  change of its own that renames every use at once with no alias.

### 4.5 Sharing bytes, and atomics

Two coroutines on two workers share mutable state the way two cells do:
a Memory object and atomic operations on it. A Memory handle, or a
record with a view `in` it, moves into a parallel coroutine as it moves
into `go` today (lang/test/err_go_borrows.g, cases `k` and `m1`).
**Guess:** the mapped-record form needs no checker change.

The atomics are the ones the atomics change adds: load, store, add,
swap, compare-and-swap and fence on a `view byte` at an aligned offset,
sequentially consistent only. LSE is on every target, so each is one
instruction. This spec asks nothing more of that change.

No `atomic T` type and no atomic globals in this step. Nothing here
shares a global between workers, so nothing would call them (AGENTS.md
2.2).

**Limit to know about.** A clone of a Memory handle is read-only, so two
coroutines cannot both write one object, in a cell or across cells. A
parallel fill of one buffer by disjoint parts is not expressible. That
is the single-writer rule of m2.md 1 and it predates this work. **Q5.**

## 5) The generated runtime (lang/crt.c)

A program with no `thread_spawn` gets today's runtime, byte for byte.
The build already requires identical C for identical input
(lang_plan.md 2), so a test can hold this. What follows is emitted only
for a program with `thread_spawn`.

### 5.1 Queues

- **Home run queue.** Today's FIFO, private to the home worker.
- **Home inbox.** A locked FIFO of small records: a coroutine now ready
  for the home worker, or a deferred drop (4.3). Any worker appends. The
  home worker drains it between turns.
- **Injection queue.** A locked FIFO of parallel coroutines made ready by
  the home worker. Helpers take from it.
- **Helper ring.** One per helper: a fixed ring of 128 frame indices,
  the frame limit, so it cannot overflow. The owner pushes at the tail.
  The owner and thieves take from the head with one compare-and-swap.
  This is Go's `runq`, without `runnext`.

A helper looks in its ring, then the injection queue, then the other
helpers' rings, then parks.

**Why not Chase-Lev.** Its owner pops the newest entry. `yield` promises
the end of the queue (lang.md 4), and a coroutine that yields in a loop
would be popped again at once, ahead of everything older. Chase-Lev fits
recursive fork and join, which G cannot write, since calls do not recurse.

**Decision proposed, staged.** With three helpers at most, the injection
queue alone may measure the same as rings with stealing. Step T4 ships
the injection queue, measures, then adds the rings with the measurement
that shows what they buy (AGENTS.md 2.5).

### 5.2 Locks

All are spin locks on one word, taken for tens of instructions.

| Lock | Guards |
|---|---|
| One per channel record | Its buffer, counts and wait queues. `select` takes its channels' locks in ascending channel index. |
| One per frame | The task's status, awaiter, `dropped` and `canceled`. |
| Table lock | Frame slots and generations, the data-stack bitmap, channel slots and the arena. Taken at `go`, `thread_spawn`, `channel` and release, not per message. |
| Home inbox, injection queue | Themselves. |

The scheduler state of the home worker and the cross-cell state in
lang/crtsv.c (credits, pulls, the stash) stay unlocked and home-only.

### 5.3 Parking and waking a coroutine

Today `g_fire` unlinks the woken coroutine's other cases from their
channels, and the scheduler reads a frame's status after its function
returns. Neither survives a second worker. Four rules replace them.

1. **Publish last.** A parking coroutine writes its resume point and its
   wait records before the unlock that makes it visible, and touches
   nothing of its frame after. The root function returns whether it
   parked or ended. The scheduler does not look at the frame to find out.
2. **Claim first.** A waker claims a parked coroutine with one
   compare-and-swap on its `fired` word before it copies a value or
   queues it. A queue node whose coroutine is already claimed is dropped.
3. **The woken coroutine unlinks itself.** Its remaining nodes leave
   their queues in the resume helper, under each channel's lock, where
   `g_unlink` is called today.
4. **Ready goes where it belongs.** A `go` coroutine goes to the home
   inbox, or straight on the home queue when the home worker woke it. A
   parallel coroutine goes on the waker's ring, or the injection queue when
   the home worker woke it.

### 5.4 Parking and waking a worker

Two pipes carry wakes, one byte each (section 7).

- **A helper** with nothing to take adds itself to the parked count,
  looks once more, then reads the helper pipe. Whoever queues a `thread_spawn`
  coroutine writes one byte if the parked count is not zero. The pipe is
  a counting semaphore: any parked helper may take the byte.
- **The home worker** with nothing to run does one of two things. If
  every helper is parked and every queue is empty, the cell is idle: it
  issues `WAIT` as today, or reports the deadlock as today. Otherwise
  helpers are still working: it sets an idle flag, looks once more at
  its inbox and the completion queue, and reads the home pipe.
- **Who wakes the home worker:** a worker that appends to the inbox, `sv`
  after it puts an event on the queue of a running cell (section 8), and
  the helper whose parking makes the last one, so that the home worker
  sees the cell idle and issues the `WAIT`.

So `WAIT` still means the whole cell is idle. `sv`'s deadlock rule, the
hand-off of m3.md 2 and the states the inspector shows read as they do now.

This protocol is where a lost wake would hide. **Proposed:** compile the
generated runtime for the Mac with a pthread shim and run it under
ThreadSanitizer with a seeded stress test, before any helper exists in a
cell. **Guess:** the freestanding shim in `lang/cell/` makes that cheap.

### 5.5 Limits

Unchanged: 128 frames, 64 channels, 64 KiB of channel buffers, 64 data
stacks, per cell. A parallel coroutine takes its data stacks from the same
64. A stack belongs to one coroutine and a coroutine runs on one worker
at a time, so growth and `trim` need nothing beyond the lock in 6.

## 6) The cell runtime (cell/)

- **Which worker am I.** `TPIDR_EL0` holds the worker index. The worker
  entry in cell/start.S writes it, which EL0 may do. A program that
  overwrites it harms itself only.
- **The ring stays the home worker's.** On a helper, `hcall` always takes
  the fault-slot path, as it does today inside a fault
  (`cell_handling_fault`). The ops `sv` serves there are `STACK_MAP`,
  `STACK_UNMAP`, `SPACE_MAP`, `SPACE_GROW`, `WRITE` and `PANIC`
  (sv/cell.c `cell_fault_call`), which is what growing, trimming and
  failing need. An explicit `trim` on a helper therefore uses the fault
  slot where the home worker uses the ring (cell/stack.c `trim_pages`).
- **One exchange on the pipes at a time.** A spin lock, the pipe lock,
  is held from the write of an event to the read of its answer in
  cell/task.S. `sv` then sees one event and answers one byte, as now,
  and needs no worker number in the event. A waiter spins while the
  holder is in `sv`. The whole cell is stopped for most of that time.
- **Faults.** A fault runs on the faulting worker's signal stack and
  enters `cell_handle_fault` as now. `cell_handling_fault` becomes one
  flag per worker. The single fault slot is written and read under the
  pipe lock. The saved fault record becomes per worker.
- **The page pool and the stack directory** in cell/stack.c take one
  lock, the stack lock, at every entry point. Order: stack lock, then
  pipe lock. **Guess:** nothing in cell/stack.c touches a data-stack
  address while it holds its state, so a fault inside it is only a RAM
  commit, which needs the pipe lock alone.
- **A fault on any worker ends the cell**, with the fault record. There
  is no fault domain smaller than the address space.
- **Atomics in C.** The runtime uses `__atomic_*` builtins. **Guess:**
  with LSE in the target and `-mno-outline-atomics`, clang emits them
  inline and no compiler-rt symbol is needed (AGENTS.md 5).

## 7) The launcher, seccomp and the kernel hook

Strict mode is per thread and forbids `clone`. So every helper exists
and is sealed before the launcher's first thread seals itself, which is
before `sv` maps one byte of the program.

```mermaid
sequenceDiagram
  participant SV as sv
  participant L as launcher, first thread
  participant K as helper k
  SV->>L: exec /cell with the worker count, pipes 100 to 105
  L->>L: signal handlers, unmap the upper half
  L->>K: clone, on a launcher stack
  K->>K: sigaltstack of its own, seccomp strict
  K->>L: one byte on the home pipe
  K->>K: read the helper pipe
  L->>L: after a byte from every helper: close_range, seccomp strict
  L->>SV: TASK_SEALED
  SV->>SV: stop the group, map the binary, RAM, the boot block, the worker block
  SV->>L: TASK_RESUME
  L->>L: enter the program at its entry
  Note over K: later, the runtime writes a byte to the helper pipe
  K->>K: enter the program at SYS_BINARY_WORKER with its index and stack
```

- **launcher.c:94 does not change mode.** The same `seccomp` call runs
  once per thread. No filter, no `futex`.
- **Why pipes and not a filter that allows `futex`.** A filter widens
  what a cell's bytes can reach in the kernel, needs a BPF program to
  audit, and the kernel hook would have to accept a second mode. `read`
  and `write` are already allowed, and a pipe is a semaphore.
- **Two more pipes**, made by `sv` beside the two it makes now, only for
  a cell that gets helpers. The home pipe: the home worker reads, helpers
  and `sv` write. The helper pipe: helpers read, any worker writes. Both
  ends of each stay in the cell. `sv` keeps a nonblocking write end of
  the home pipe.
- **Signal stacks.** One 64 KiB stack per worker in the launcher's
  `.bss`, as the one today. `sigaltstack` is per thread. The handlers
  are shared.
- **A helper waits in launcher code** until the first wake. A program
  that never wakes one never runs one.
- **Before sealing, a failure ends the group** with `exit_group`, which
  is still allowed then.
- **The worker count** reaches the launcher as its argument. **Guess:**
  `argv[1]` is simpler than a byte on the command pipe.

**The kernel hook must check every thread.** linux/task-map.inc tests
the seccomp mode of the task the pidfd names. With helpers it walks the
thread group and refuses unless every thread is strict. Without that
the guarantee rests on the launcher alone. This is a change to the
kernel mapping interface and to the launcher. Both need human review
with line links (AGENTS.md 3.9).

## 8) The supervisor (sv/)

**Unchanged:** one service thread per slot, `sv_lock`, the drain, the
stop before every read of cell memory, `WAIT` and its parking, the
hand-off, pause, stack eviction, the deadlock rule, the event format.
`SIGSTOP` stops a thread group as it stops a task.

**Changed:**

| Where | Change |
|---|---|
| sv/main.c, start | Read `SYS_BINARY_WORKERS` with the other header words. Workers = 1 without it. With it, the least of `SYS_WORKERS_MAX`, the host's CPUs and the `workers=` option. Write the count in the boot info. |
| sv/task.c `spawn`, `exec_cell` | For more than one worker: two more pipes at descriptors 102 to 105, the count as the launcher's argument, and `vm->wake`, the home pipe's write end. |
| sv/task.c `vm_make` | Map the worker block (section 9) with the boot block. |
| sv/cell.c, where an event is published | After `cq_head` moves for a cell that is not waiting and has helpers: one nonblocking one-byte write to `vm->wake`. A full pipe is ignored. **Guess:** this is one site. |
| sv/cell.c, RAM | The start's commit and the share's charge step over the worker block as they step over the boot block. |
| sv/vm.h, sv/task.c comments | "single-threaded" becomes "one home thread". |

**Why keep the stop.** The alternative is that `sv`
copy every slot and buffer once and stop nothing. That removes the cost
below, and it may speed every cell. It is also a rewrite of the rule
`sv` is built on, across dozens of reads of cell memory. Helpers do not
need it: they reach `sv` only to grow a stack or commit RAM. Keep it as
a separate change with its own measurement.

**What the stop costs with helpers. Guess:** a group stop wakes every
parked helper to stop it and again to continue it, so each doorbell of a
cell with three helpers costs a few microseconds more than 22. Measure
`tests/hello` in a cell with parked helpers before anything else (T5).
If the number is bad, the copy-once drain is the remedy.

**A worker that dies alone.** Under strict seccomp a forbidden syscall
kills the calling thread, not the group, and `exit` ends one thread.
Compiled G never does either. Native code that does it on a helper
leaves the cell one worker short. On the home worker it leaves a cell
that `sv` sees as running forever, as it sees an endless loop today.
**Guess:** a zombie leader still reports group stops, so `sv` would not
notice. **Q4.**

**The web host** has one CPU, so every cell there gets one worker and
the launcher never calls `clone`.

## 9) ABI: cell/sys.h and cell/task.h

| Name | Value | Reason for the value |
|---|---|---|
| `SYS_BINARY_WORKERS` | a 32-bit word in the binary header after the ISA word | The most workers the program can use: 1, or `SYS_WORKERS_MAX` when it has a `thread_spawn`. `sv` reads the header words at every start already. Not a bit of the flags word: that word can be a 4-aligned address, so only bits 0 and 1 are free in it (lang/croot.c). |
| `SYS_BINARY_WORKER` | a branch in the binary header after that word | Where the launcher enters a helper, as `SYS_BINARY_FAULT` is where it enters a fault. |
| `SYS_WORKERS_MAX` | 4 | `CONFIG_NR_CPUS`, the Pi 5's cores and the CPUs vzrun gives. |
| `SYS_WORKER_BLOCK_IPA` | the block below `SYS_BOOT_BLOCK_IPA` | Three native stacks of 512 KiB, each above 128 KiB that `sv` never maps. Committed at the start, only for a binary with the flag. **Guess:** 512 KiB is enough. The home stack is 1 MiB. |
| `sys_boot_info.workers` | a new field | The count `sv` granted. Changes the struct's size and `SYS_BOOT_MAGIC`. |
| `TASK_PARK_FD`, `TASK_WAKE_FD` | 102, 103 | The home pipe: read end, write end. |
| `TASK_HELPER_PARK_FD`, `TASK_HELPER_WAKE_FD` | 104, 105 | The helper pipe. |
| `task_park`, `task_wake` | two stubs in cell/task.S | `read` and `write` of one byte, with the `EINTR` retry the existing stubs have. |

`struct task_event`, the ring, the completion queue and the fault slot
do not change.

An alternative to the worker block needs no memory-map change: a helper's
native stack in a reserved data-stack slot, mapped by the existing
`STACK_MAP` path. It costs more of the share, since each alias page is
charged 16 KiB (stacks.md 6). Decide at T5 with numbers.

## 10) Amendments to the docs

AGENTS.md asks that the vision change in a change of its own. The vision
section of project.md says nothing of threads, so it does not change.
What changes is an invariant of concurrency.md, which binds every
milestone. That amendment goes first, alone, as a docs-only change, and
no code lands before a person has accepted it.

### concurrency.md 1, "Many cores", first paragraph

> A cell is an EL0 process with one **home thread**. Linux schedules it
> on a core, so parallelism between programs is many cells, the way it
> is many processes in Erlang or many renderers in Chrome. Concurrency
> inside a cell is asynchronous: its home thread reads messages from its
> ring and never blocks on another cell.
>
> A program can ask for **helper threads** in its cell (docs/lang.md 4,
> `thread_spawn`). The launcher creates and seals them before the
> program is mapped. A helper runs only coroutines that the compiler proved reach
> no global, no persistent root and no supervisor operation. It shares
> the cell's address space and capability table, never touches the ring,
> and reaches the supervisor only through the fault slot. A cell without
> helpers is single-threaded, and everything this document says of a
> single-threaded cell holds for it.

The second paragraph, on worker cells sharing Memory, stays. Add one
sentence: "Helpers share bytes the same way, through a Memory view and
atomic operations."

### concurrency.md 2, the table

> | Execution context | Per thread: user registers, FP/SIMD state, and any interrupted signal frame, including the Linux alternate stack. A helper that is parked holds none: a snapshot taken while every helper is parked needs the home thread's alone, and the destination's launcher makes new helpers. |

### concurrency.md 5.2, first paragraph and the invariant

> A cell without helpers whose only inputs are ring messages is a
> deterministic state machine. Record the input ring and the cell can be
> replayed anywhere [the rest as now].
>
> A cell with helpers is not: which helper runs a coroutine, and the
> order in which their channel operations meet, are not on the ring. A
> recorder therefore starts the cell with one worker, where
> `thread_spawn` is `go`. The run it records is one the cell with
> helpers could have taken, because a coroutine started with
> `thread_spawn` shares only channels, tasks and Memory views with the
> rest of the program.
>
> **Invariant: all nondeterminism enters a cell through the ring, or is
> the schedule of its helpers, which a recorder does not give it.**

The stack-eviction paragraph stays. A stop stops every thread.

### concurrency.md 8, the M3 row

> | M3 | One home thread per cell, the only one that writes the ring and reads the completion queue. Helper threads exist only for a binary that asks (`SYS_BINARY_WORKERS`), are sealed before the program is mapped, and reach `sv` only through the fault slot. The completion queue is written while a cell can be running, with release/acquire ordering. Supervisor scheduling state belongs to the backend. |

### Other lines that become untrue

| File | Line today | Becomes |
|---|---|---|
| AGENTS.md 1 | "an isolated, single-threaded EL0 process" | "an isolated EL0 process" |
| project.md 1 | "Each cell runs as a single Linux task at EL0" | "Each cell runs as Linux tasks at EL0 that share one address space, one unless the program asks for helpers" |
| project.md 2, Supervisor | "starts and controls single-threaded children" | "starts and controls sealed children" |
| project.md 3, decision 4 | "keeps just its two pipe ends" | adds the helpers and the two wake pipes |
| m3.md, opening | "Each cell executes in a single-threaded Linux EL0 process" | "Each cell executes in one Linux EL0 process" |
| lang.md 4 | title, "Coroutines", "Scheduler" | a `thread_spawn` subsection, the E039 row, the scheduler paragraph of section 5 |
| lang-primer.md | no `thread_spawn` | one line, if its token budget allows. It is measured. |

## 11) Steps

Milestone name: **T**. Each step builds, boots and runs `tests/hello`.

| Step | Builds | Acceptance |
|---|---|---|
| T0 | The concurrency.md amendment of section 10, alone. | A person accepts it. |
| T1 | Atomics on views. Under way as its own change. | Its own. |
| T2 | Scheduler state of lang/crt.c in a per-worker struct, one worker. Under way as its own change. | Emitted programs behave as before. The 17 ns round trip holds. |
| T3 | `thread_spawn` in the parser and checker: the `home` summary, frozen globals, E039, the stack-report line. `thread_spawn` emits as `go`. | `build_` and `err_` fixtures. Every program in `src/` emits identical C. |
| T4 | The runtime of section 5 for programs with `thread_spawn`, still on one thread in a cell. The host stress test under ThreadSanitizer with real threads. | The stress test runs clean. `src/tests/pingpong.g` with one parallel coroutine: the lock cost per round trip, recorded. A program without `thread_spawn`: identical C. |
| T5 | Workers below G: the launcher, the kernel check, the pipes, the worker block, `sv`'s write, the cell runtime's locks. A C test, `tests/workers.c`, runs a function on each helper and faults a stack on each. | The test passes on the Mac, and on the Pi when there is one. `tests/hello` in a cell with three parked helpers, before and after, as a measurement entry. The handoff, race and stack tests pass. |
| T6 | The compiler writes `SYS_BINARY_WORKERS`. G programs get helpers. | A parallel digest over 1, 2 and 4 workers. A latency test: input-to-frame time on the home worker while three helpers compute. |
| Later | Per-entry worker counts for spawned cells. The copy-once drain. Split views for parallel writes. | By measurement. |

T3 and T4 need no ABI change and can land before T0 is argued out,
since `thread_spawn` is `go` until T6. T5 is the step that changes what
a cell is, and the gate of section 2.2 stands before it: the ring
between cells needs T1, and the agent benchmark needs T3.

The per-worker struct of T2 should hold the home worker's run queue and
`g_current`. Under this design a helper's state is its ring and a
current frame, so the struct stays small.

## 12) Guesses and questions

### Measurements to take (AGENTS.md 2.5)

| What | Baseline | Step |
|---|---|---|
| `tests/hello` synchronous NOP with three parked helpers | 22 to 25 µs | T5 |
| `src/tests/pingpong.g` round trip with locks, one worker | 17 ns | T4 |
| The same between the home worker and a parallel coroutine on a helper | none | T6 |
| Injection queue alone against rings with stealing, three helpers | none | T4 |
| Parallel SHA-256 of 64 MiB on 1, 2 and 4 workers | none | T6 |
| A shared-memory ring between two worker cells, peer running and peer asleep (2.2) | 50 µs over `sv` | after T1, before T5 |
| primer-bench, one parallel task under variants a to d (4.4) | 130 of 130 runs pass | after T3, before T5 |
| Frame time on the home worker while helpers compute | 0.948 ms per compositor turn | T6 |

### Guesses to check before building on them

1. `wait4` with `WUNTRACED` reports one stop for a thread group once
   every thread has stopped, parked readers included. (8)
2. A one-byte write to a pipe wakes one blocked reader, not all. Linux
   has used exclusive waits there since 5.5. (5.4)
3. Strict mode kills only the offending thread, and a zombie leader
   still reports group stops. (8)
4. `sv` publishes `cq_head` for a running cell in one place. (8)
5. clang inlines LSE atomics under the cell flags. (6)
6. 512 KiB of native stack is enough for a helper. (9)
7. A record with a view `in` a Memory handle moves into a parallel
   coroutine with no checker change. (4.5)
8. The retry that lets a coroutine move to the home worker is a small
   change in lang/cco.c. (4.3)
9. Nothing in cell/stack.c touches a data stack while it holds its
   state. (6)
10. A few microseconds is the smallest task worth a `thread_spawn`. (2)
11. A parallel coroutine starts in under a microsecond and hands off in
    tens of nanoseconds. (2.2)
12. A ring in shared Memory between two cells hands off in tens of
    nanoseconds, and works as one object a direction. (2.2)
13. Few programs in `src/` have a task of microseconds to split. (2.2)

### Questions

- **Q0.** Build the workers at all (2.2)? Proposed: measure the ring
  between cells and the agent benchmark before T5, and decide then.
  Which of the two comes first is also open.
- **Q7.** Take Goose's model, a worker with its own copy of the
  globals and no shared scheduler (2.3)? If so, as a cell or as a
  thread in the cell? Proposed: decide with the numbers of 2.2.
- **Q1.** Decided: a start form of its own, `thread_spawn` (4.4).
- **Q2.** Rename `go` to `coro_spawn` (4.4)? Proposed: if the benchmark
  shows no loss.
- **Q3.** Worker count. Proposed: a binary with `thread_spawn` gets every host
  core up to four, in every cell of that binary, and `workers=` caps it
  for tests and recording. A program that spawns many cells from such a
  binary gets many threads. Is a per-entry flag wanted from the start?
- **Q4.** A worker that dies alone (section 8). Accept it as a hung cell
  for now, or watch each thread with a `PIDFD_THREAD` descriptor, which
  the 7.3 kernel has?
- **Q5.** Parallel writes to one Memory object (4.5). Out of scope here?
- **Q6.** `print` in a parallel coroutine is E039. The workaround while
  debugging is to write `go`. Good enough, or should a helper's `print`
  be queued to the home worker?
