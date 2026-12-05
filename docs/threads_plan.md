# Threads in a cell

Status: **parked on 2026-12-04.** Nothing here is built.

Threads were set aside in favour of faster cells. A thread as designed
here cannot use the ring, so it does no I/O, and a fault in it ends the
cell. Against that stood sections 5 to 9: a new runtime, a launcher
that makes threads, a kernel check and a changed invariant. The ring
measured in 2.5 gives two running cells a hand-off of 135 ns with none
of those changes, and every use weighed (a simulation step, media, a
network service, a build or an index, text shaping, background work) is
served by long-lived worker cells. So the next work is the ring under
the cross-cell channels of lang/crtsv.c. After it, by need: typed views
of a Memory object, and lending memory for the length of a call.

This document stays as the record of what was decided and why, for when
threads are taken up again. What they alone would give: a start in
microseconds, less memory than a cell, and a cheaper wake of a sleeping
peer.

**Guess** marks an inference that no run or measurement has checked.
**Q** marks a question for a person. Section 12 collects both.

**Decided on 2026-12-04, before the design was parked:**

- A thread lives inside a cell. A pool of worker cells and one Linux
  thread per coroutine were turned down (section 2).
- A thread is its own instance of the program, with its own copy of the
  globals, as in [Goose](https://aardappel.github.io/goose/). It shares
  no mutable memory with the thread that started it. This replaced an
  earlier choice of a scheduler shared by all coroutines (2.2).
- It is started by `spawn thread f args`. Today's `spawn f args`
  becomes `spawn cell f args` (4.1).
- Its globals start as a copy of the starter's current values (4.2).
- Strict seccomp stays. A cell asks Linux for nothing new.

**Open:**

- Whether a thread stays on one Linux thread for its life or may resume
  on another (5.3, **Q1**).
- Whether `go` becomes `spawn coro f` to match (4.6, **Q2**).

[Concurrency invariants](concurrency.md) · [Coroutines and channels](lang.md#4-concurrency-coroutines-in-a-cell-actors-across-cells) ·
[Cells and supervisor threads](m3.md) · [Data stacks](stacks.md) · [Shared ABI](../cell/sys.h) · [Task pipes](../cell/task.h)

## Summary

- **A thread is the program again, on another core.** `spawn thread f
  args` starts `f` with a copy of the globals `f` reaches, its own
  coroutines and channels, and its own data stacks. Inside it everything
  in G works as it does in `main`, at the same cost.
- **Threads share nothing but channels.** A channel whose end is given
  to a thread carries flat values between the two, as a channel between
  cells does. Bytes are shared the way cells share them: a Memory object
  and the atomics.
- **No shared scheduler.** Each thread runs today's single-thread
  runtime on its own state. There is no stealing of coroutines and no
  lock on a local channel.
- **Globals become thread-local** in a program that has `spawn thread`.
  One register read a function finds them. A program without
  `spawn thread` compiles to the C it compiles to today, and its cell is
  single-threaded.
- **`main`'s thread keeps the supervisor.** It alone uses the ring and
  reads the completion queue. Another thread computes and talks over
  channels, and reaches `sv` only to grow a stack, print or fail.
- **Strict seccomp stays.** The launcher creates and seals every Linux
  thread of the cell before the program is mapped. They park with `read`
  and wake with `write` on pipes.
- **`sv` keeps stopping the cell to serve it.** It gains one pipe and
  one write.

## 1) Where things stand

| Fact | Where |
|---|---|
| A coroutine is a frame and a `switch` on its resume point. It runs on the native stack of whoever dispatches it and keeps nothing there between turns. | lang/cco.c |
| The scheduler is one FIFO run queue of frame indices. Frames (128), channels (64), the channel arena (64 KiB) and the queue heads are plain `.bss`, used without locks. | lang/crt.c |
| The checker assumes a coroutine has every global to itself between two suspension points. A borrow into a shrinkable global cannot be held across one. | lang.md "Binding and references", E022 |
| `go` takes no borrow of a local, parameter, temporary or shrinkable global. Handles move into it. | lang.md "Coroutines", E021, lang/test/err_go_borrows.g |
| `spawn f args` starts a fresh cell from the parent's binary. `sv` clears its RAM and copies the binary in, and the child runs every global initializer again. | mailbox.md 6, sv/cell.c `cell_prepare` |
| A channel becomes a cross-cell channel when one of its ends crosses in a message or a `spawn`. Its messages are then flat. | lang.md "Channels across cells", lang/crtsv.c |
| The launcher enters strict seccomp before any program byte is mapped. After that the task can `read`, `write`, `exit` and return from a signal. | linux/cell/launcher.c:94 |
| Every page of a cell is a shared mapping of one file that `sv` owns. The kernel hook maps into a task only if that task's seccomp mode is strict. It looks at the task the pidfd names and no other. | linux/task-map.inc |
| `sv` stops the task with `SIGSTOP` and waits for the stop before it reads the ring or the fault slot. It reads message payloads in place. A cell in `WAIT` stays stopped. | sv/task.c, sv/cell.c `serve_slots`, `op_wait` |
| One command pipe, one response pipe, one ring, one completion queue, one fault slot, one 1 MiB native stack and one 64 KiB signal stack per cell. | cell/task.h, cell/sys.h, launcher.c |
| The atomics are in the language: `std.atomic.load`, `store`, `add`, `swap`, `cas` and `fence`, sequentially consistent, on bytes such as a mapped Memory object. | lang.md "Atomics" |
| The kernel is built for four CPUs. The web host has one. | linux/garden.config, web.md |

Measured costs that shape the design, all on the M5 Max VM:

| Operation | Cost | Entry |
|---|---|---|
| Round trip between two coroutines over two unbuffered channels | 17 ns | [lang-a7-actors](measurements/lang-a7-actors.md) |
| One synchronous op through the ring | 22 to 25 µs | [measurements](measurements/README.md) |
| Request and reply between two cells, one doorbell a side | 50 µs | [el0-cells](measurements/el0-cells.md) |
| The same in G over two cross-cell channels | 104 µs | [lang-a7-actors](measurements/lang-a7-actors.md) |
| A `SPAWN` to the child's first instruction | 2 to 3.6 ms | [cells-start-refused](measurements/cells-start-refused.md), [cell-ram-small-pages](measurements/cell-ram-small-pages.md) |
| A `SPAWN` to the child's `STARTED`, and a ring between two cells | 0.75 ms, and 0.27 µs a round trip | Section 2.5, not yet an entry |

## 2) The choice

Four shapes were weighed. **D is decided.**

| | Shape | Verdict |
|---|---|---|
| A | A pool of Linux threads in a cell and one scheduler that runs any coroutine on any of them, in the manner of Go | Turned down, 2.2 |
| B | Single-threaded cells and a pool of worker cells | Stays as it is, 2.3 |
| C | One Linux thread per coroutine | Turned down, 2.1 |
| D | A thread is a second instance of the program in the cell, with its own globals | **Decided** |

### 2.1 Why not one thread per coroutine

- **A coroutine switch becomes a thread switch.** Two coroutines trade a
  message in 17 ns because a switch is a function return. With a thread
  each it is a wake and a context switch. **Guess:** a few microseconds,
  a hundred times slower, for every `go` in every program.
- **Seccomp would have to widen** to admit `clone` and `futex`, or every
  thread be made before sealing, which is a fixed pool again. A cell
  that needs only `read`, `write`, `exit` and signal return also stays
  easy to carry to another kernel, seL4 for one.
- **Stacks give it nothing.** G has no recursion and keeps variable-size
  values on data stacks, so a stackless frame is already small.

### 2.2 Why not a shared scheduler

A was chosen first and then replaced. Its trouble is the globals.

- **The checker's rule.** A coroutine has every global to itself between
  suspension points (E022). Two coroutines on two cores break that. Go
  accepts the race as the program's bug. In G a racing `trim` under an
  index breaks memory safety.
- **So A had to refuse them.** A coroutine could run on another core
  only if the checker proved it reached no writable global. `src/` has
  502 globals, and an app keeps its state in them, since G has no heap
  and no closures. Most functions an app would want to run in parallel
  would be refused.
- **And it needed locks everywhere.** One on every channel, one on every
  frame, one on the tables, and a protocol for a coroutine that parks on
  one core and wakes on another.

D gives a thread a copy of the globals instead. Nothing is refused for
touching one, and the runtime inside a thread is today's, without locks.

### 2.3 What worker cells keep

B is what [concurrency.md](concurrency.md) section 1 describes, and it
works today. It stays the tool when the point is isolation, when the
workers are different programs, or when a fault must not take the
program down. D does not replace it.

A thread and a worker cell are the same kind of thing: an isolated unit
that talks over channels. They differ in cost.

| | `spawn`, a worker cell | `spawn thread`, a thread |
|---|---|---|
| Start | 0.6 to 1.0 ms to its `STARTED`, measured (2.5) | **Guess:** microseconds. A block of memory, a copy, a queue push, at most one pipe write. |
| A message between two that are running | 91 to 104 µs a round trip in G through `sv`. 0.27 to 0.43 µs over a ring in shared Memory (2.5). | **Guess:** what the ring costs, 0.3 µs a round trip, since both cross between two cores |
| A message | Flat, 4,000 bytes at most | Flat (4.4) |
| Globals at the start | Initialized again | A copy of the starter's |
| Memory | 4 MiB of RAM, a slot, a service thread | Its copy of the globals, its runtime's tables, a native stack |
| Fault domain | The worker cell | The whole cell |

**A ring between cells.** With the atomics, a channel between two cells
can be a ring in shared Memory, with `sv` entered only to wake a peer
that sleeps. It was measured (2.5): about 340 times faster than a
cross-cell channel while both cells run, and no faster when the peer
sleeps. The same ring carries messages between threads (5.4). Putting
it under the cross-cell channels of lang/crtsv.c is separate work.

### 2.4 Who this is for

- **No existing program gets faster.** A program becomes parallel where
  its author writes `spawn thread`. In Go any goroutine may run on any
  core. That rests on Go's memory rule, which G refuses (2.2).
- **It serves the grain worker cells cannot.** A task that runs for
  milliseconds is served by a cell. A task of microseconds needs a
  thread: the tiles of a frame, the parts of a digest, the rows of a
  decode, a map over a slice.
- **Guess:** few programs in `src/` have such a task today. By a grep,
  all 46 uses of `spawn` in `src/` are under `src/tests`.

### 2.5 Measured on 2026-12-04

One Mac17,7 (18 CPUs), the guest with 4 CPUs and 2,048 MiB, kernel
7.3.3, tree 806a185 plus the test. The Mac was busy with other builds
and VMs: its load average was 38 to 135 in the first part and 10 to 12
in the second, so these are upper bounds, and they are not yet a
measurement entry. `tests/hello` ran a synchronous op in 28 to 36 µs,
against 22 to 25 µs on a quiet machine.

**A ring between two cells.** `tests.ringping`: each cell owns one
Memory object and reads the other's through a clone. A put is a store
and an atomic store of the tail. A get polls the other's tail, and
after `spin` polls sleeps on a cross-cell channel, which the putter
sends to when it sees the sleeper's flag. The test is not in the tree
yet and lands with the ring's change. Five runs, a round trip each:

| | Round trip |
|---|---|
| Both cells spin and never sleep | 271 to 434 ns |
| Both sleep at once (`spin` 0) | 85 to 158 µs |
| Spin 2,000 polls, then sleep | 355 ns to 4.1 µs, worse with load |
| `tests.ping`, the same exchange through `sv`, same runs | 91 to 104 µs |
| `tests.pingpong`, two coroutines in one cell, same runs | 19 to 21 ns |

- A hand-off between two running cells costs about 135 ns. That is 340
  times less than through `sv` and 14 times more than inside a cell.
- A sleeping peer costs what a cross-cell send costs. The wake is the
  price, so how long to spin before sleeping decides the result under
  load.
- The earlier guess of tens of nanoseconds was wrong by about five.

**The parts of a spawn.** Timers in `sv`, 28 spawns over `tests/spawn`,
`tests.ringping` and `tests.actors`, medians in microseconds:

| Part | Median | Range |
|---|---|---|
| Checks and the slot's service thread | 10 | 1 to 32 |
| RAM for the slot, the binary copied and admitted | 13 | 5 to 25 |
| Pipes, `clone` and `exec` of the launcher | 37 | 26 to 80 |
| The launcher sealed and stopped | 27 | 15 to 44 |
| RAM mapped into the task | 4 | 2 to 36 |
| Spaces, the first message and the Cell object | 175 | 127 to 373 |
| All of the above, under `sv`'s lock | 272 | 199 to 451 |
| From `SPAWN` to the child's `STARTED` | 753 | 557 to 978 |

- Making the Linux task, from pipes to mapped RAM, is about 70 µs, a
  tenth of the start. A pool of tasks made ahead of time would save
  that and no more.
- The largest part inside `sv` is what follows the task: the child's
  spaces, its first message and its Cell object.
- About 480 µs pass between `sv` finishing and the child's `STARTED`.
  Nothing here times that part. **Guess:** the first touches of RAM in
  `cell_init`.
- `tests/spawn` itself printed 1.1 to 1.7 ms from `SPAWN` to its entry
  running. The entries cited in section 1 measured 2 to 3.6 ms for
  that, on earlier trees.

## 3) The model

```mermaid
flowchart TB
  subgraph cell["one cell: one address space, one capability table, one ring"]
    subgraph M["main thread"]
      MG["its globals<br/>its coroutines and channels<br/>persistent roots<br/>the ring and the completion queue"]
    end
    subgraph T1["thread 1"]
      G1["a copy of the globals<br/>its coroutines and channels"]
    end
    subgraph T2["thread 2"]
      G2["a copy of the globals<br/>its coroutines and channels"]
    end
    M -- "spawn thread f args" --> T1
    M -- "spawn thread f args" --> T2
    M <-- "channel, flat values" --> T1
    T1 <-- "channel, flat values" --> T2
  end
  M -- "doorbell and WAIT, pipes 100 and 101" --> SV["sv: the slot's service thread"]
  T1 -. "faults, print and panic, through the fault slot" .-> SV
  SV -- "an event on the completion queue, then one byte" --> M
```

Two words, kept apart in this document:

- A **thread** is what `spawn thread` starts: an instance of the
  program. The **main thread** is the instance that runs `main`.
- A **worker** is a Linux thread of the cell. The **home worker** is the
  launcher's first thread, the one `sv` knows today. A **helper** is any
  other.

What holds:

- **The main thread is the cell as it is today.** It runs on the home
  worker and nowhere else. It owns the ring, the completion queue and
  the persistent roots.
- **A thread owns what it can reach.** Its globals, frames, channels and
  data stacks are its own. No other thread has a pointer into them.
- **A thread that waits holds no native stack.** Its coroutines are
  frames, so when all of them are parked the thread is a block of
  memory. A snapshot taken while every thread waits needs the home
  worker's registers alone.
- **The capability table is the cell's.** A handle is valid on every
  thread, so a handle can move between threads. It still has one owner.
- **Read-only data is shared.** Constants, string literals and resources
  are one copy for all threads.

## 4) Language and checker

### 4.1 `spawn thread`

`spawn thread f args` starts a thread at `f` and returns `opt thread T`,
where `T` is `f`'s result. It is `None` when the cell has no room for
another thread (5.6). `f` takes no block parameter.

```
fn digest part arr byte -> arr 32 byte = sha256 part

fn main = {
  let a = try spawn thread digest (copy data[0..HALF])
  let b = try spawn thread digest (copy data[HALF..])
  print (try await a) (try await b) "\n"
}
```

A pool is `tests.actors` with the kind of its spawns changed:

```
fn main = {
  let jobs, work = channel int
  let done, results = channel int 16
  let a = try spawn thread worker (clone work) (clone done)
  let b = try spawn thread worker work done
  for i in 1..4 { try send jobs i }
  var sum = 0
  for _ in 0..3 { sum = sum + try recv results }
}

fn worker work rchan int, done wchan int = { for v in work { try send done (v * 10) } }
```

**The spelling is decided:** `spawn thread f`, and `spawn cell f` for
what `spawn f` is today. Three were weighed on 2026-12-04:

| Cell | Thread | Note |
|---|---|---|
| `spawn cell f` | `spawn thread f` | **Decided.** One keyword and a kind word. |
| `spawn_cell f` | `spawn_thread f` | Two keywords. No keyword or builtin of G has an underscore today. |
| `spawn f` | `thread_spawn f` | Nothing existing is renamed. |

Renaming `spawn f` to `spawn cell f` is a change of its own: the
parser, lang.md, the primer, the fixtures and the 46 uses in `src/`,
all at once with no alias (AGENTS.md). `thread` and `cell` after `spawn`
are kind words. `cell` is already a type name.

**Related, not part of this spec (Q12).** G starts a cell two ways
today: `spawn f args`, from this binary at `f`, and a program spawn,
`spawn p end`, from another binary that `sv` finds by its code hash.
Raised on 2026-12-04: let `spawn cell name.of.function` always start
another binary, so that a thread is this ELF with the current globals
and a cell is another ELF with initial ones, and `sv` has one way to
start a cell. Rasmus named that the final state on 2026-12-04:
`spawn cell fn end` with `fn` a program's function, and
`spawn thread fn args` with `fn` in this binary. Proposed order: fold
both forms under `spawn cell` in T3a with no change of behaviour, and
drop the same-binary start in a change of its own once worker pools
have moved to threads. `tests.actors`, `tests.ping` and the primer
benchmark's `workers` task use it today.

What bounded the choice:

- **One feature, kinds of isolation.** A coroutine shares everything
  with its starter. A thread starts from a copy of the current globals.
  A cell starts from initial values in its own address space. The kind
  word says which.
- **Not one `spawn` with the compiler choosing.** Besides the globals, a
  cell has its own ring and so can do I/O, a fault in it does not end
  its parent, and a message to it costs about a thousand times more. A
  choice by the compiler would turn a thread into a cell when a function
  gained a `walltime` call, with no error.
- **The binary does not tell them apart.** `spawn f args` starts a cell
  "from this binary at `f`" (lang.md 4), so `f` is compiled in for a
  cell as for a thread. Only a program spawn starts another binary.
- It is a form like `go f args`, not a call, because G has no function
  values. Function values are separate work and this spec does not
  assume them.
- No Linux thread is created at that point. The workers exist from
  launch (section 7).

### 4.2 What a thread gets

- **A copy of each global `f` reaches**, as the starter has it at the
  `spawn thread`. Initializers do not run again. The thread's writes
  stay in the thread, and the starter's later writes do not reach it.
  The copy is made at the start and is not copy-on-write: the workers
  of a cell share one page table.
- **Its own runtime.** `go`, `await`, `channel`, `select` and `yield`
  work inside a thread as in `main`, on the thread's own frames and
  channels, with the same limits (5.6) and the same 17 ns.
- **Its arguments**, by copy or by move, under 4.4.
- **Constants and resources**, shared and read-only.

The checker knows what each function instance reaches in each global
(lang/roots.c). `lang check` prints the copy with the stack report, so
that its cost is visible before a run: `thread fn digest copies 3
globals, 1,240 bytes`. A variable-size global is copied with its
elements.

**Current values, decided.** The other reading was that a thread's
globals start as a cell's do, from their initializers.

| | A copy of the starter's values (decided) | Initializers run again |
|---|---|---|
| What the thread knows at its start | The program's state, as a fork would | Its arguments alone |
| Cost of a start | Grows with what `f` reaches | The initializers of what `f` reaches |
| A global that holds a handle | Refused (4.3) | Allowed when its initializer makes the handle without the ring, as `channel` does |
| Next to a cell | Differs, and that is the difference between the two | The same rule for both |

Goose's tutorial says a worker has "its own copies of the globals it
uses" and that a worker which increments a global "increments its own
copy". It does not say which values the copy starts with (guess 15).

### 4.3 What a thread cannot reach

`spawn thread f` is an error, **E039 Thread**, when `f` or anything it
calls reaches one of these. The message names the path:
`E039 main:2 Thread digest reaches cap Display in global win through ui.draw`.

| Refused in a thread | Why | What to do instead |
|---|---|---|
| A global that holds a handle | A handle has one owner. A copy would make two. | Pass the handle as an argument, which moves it. |
| A persistent root | The store has one writer, and a root is mapped once. | Read what is needed in `main` and pass it. |
| A builtin that puts an op on the ring: `map`, `memcreate`, `memread`, `memwrite`, `walltime`, `randombytes`, `spawn`, `endpoint`, `sendraw`, `exit`, the display, input, clipboard, mailbox and record calls | The ring has one producer and the completion queue one consumer: the main thread. | Do it in `main` and send the result. |
| A `scrub fn` | `cell_scrub_call` erases the home worker's native stack. | Call it in `main`. |

Allowed, because `sv` serves them through the fault slot (section 6):
growing and trimming a data stack, `print`, `write`, a failed check and
`panic`.

Everything else is allowed: any function, any global without a handle,
`go`, channels, `sha256`, `encode`, `decode`, `load`, `store`,
`monotime`, `cpuTicks`, the atomics, and `spawn thread` itself.

Two things are decided at run time, since a handle does not say where
its object lives:

- **A channel that already crossed to another cell** cannot go to a
  thread, and a channel that went to a thread cannot go to another
  cell. Its operations are ring ops in one case and not in the other.
  The crossing ends the cell with a message that says so. **Q5.**
- **Dropping a capability or a cell** is a ring op with no result. A
  thread queues the drop for the main thread.

### 4.4 What crosses between threads

Arguments, the result, and every value on a channel between threads
follow the rules lang.md gives for a message between cells: the type is
flat, with no `ref`, `view` or bare slice. `arr T` crosses with its
elements. Channel ends, `cap Memory` and the other transferable handles
cross by move. A `task` stays in its thread.

- **One rule for both boundaries.** What can be sent to a cell can be
  sent to a thread, so a program moves between a cell and a thread by
  changing the kind word.
- **Channels, not queues.** Goose has one queue for each type, shared
  by all threads. G has channels with two ends that move, and a thread
  channel is one of those.
- **Guess:** the 4,000-byte limit of a cross-cell message need not
  apply, since the copy is inside one address space.
- **A channel becomes a thread channel** when one of its ends crosses,
  as a channel becomes a cross-cell channel today. Before that it is
  local and costs what it costs now (5.4).
- **A mapped record**, a Memory handle with a view `in` it, crosses with
  its mapping, which is valid in every thread. **Guess:** this needs
  only that the checker treat it as it treats the handle.

### 4.5 `await`, drop and the end of a thread

| | Rule |
|---|---|
| `await t` on a `thread T` | Suspends the coroutine until `f` returns, then gives `opt T`. `None` if the thread was canceled. |
| `f` returns | The thread ends. Its remaining coroutines are canceled and its handles dropped, as at the end of `main`. |
| Drop a `thread T` | Cancels the thread, as dropping a task cancels its coroutine. It takes effect when the thread next has no coroutine running. A thread that computes without suspending runs to its next suspension point. |
| `main` returns or the cell exits | Every thread ends with the cell. |
| A failed check or a fault in a thread | Ends the cell, with the message or the fault record. There is one address space. **Q4.** |

### 4.6 G is written and read by agents

- **A start form says it in the source.** An agent reads one definition
  at a time (`lang show`). `spawn thread f` tells it that `f` runs on
  another core with its own globals, without the rest of the program.
- **The compiler refuses with a reason.** An agent learns from an error,
  not from a profiler. E039 names the path to what cannot be reached and
  what to do instead.
- **The copy is the trap.** A thread that writes a global and expects
  `main` to see it compiles and runs wrong. Goose accepts this. **Guess:**
  the copy line of `lang check` and one sentence in the primer are
  enough. The benchmark below is the check.
- **"Thread" brings priors** about shared memory and locks. The model
  here has neither.

**Measure it** (agreed). [tools/primer-bench](../tools/primer-bench/README.md)
grades agents writing whole programs from the primer. All 130 runs of
its 13 tasks pass today ([g-primer](measurements/g-primer.md)). Add one
task that needs parallel work and one that tempts the copy trap, and run
them under each surface:

| Variant | Starts a coroutine | Starts a thread |
|---|---|---|
| a | `go f` | `spawn thread f` |
| b | `spawn coro f` | `spawn thread f` |

Graded: the pass rate, the tokens an agent spends, the primer's size,
and under b whether the 13 existing tasks still all pass. Step T3 is
enough to run it.

**Renaming `go` to `spawn coro f` (Q2).**

- For: the three starts would read as one feature, and each would say
  what it starts. And `go` brings Go's promise that the coroutine may
  run on another core, which is false in G.
- Against: `go` with `await` and channels is a surface agents already
  write correctly. `src/` has 115 uses, and the primer, lang.md and the
  fixtures change with them.
- Proposed: take the rename if variant b does no worse than a, as a
  change of its own that renames every use at once with no alias.

### 4.7 Sharing bytes

Two threads share mutable bytes the way two cells do: a Memory object
and `std.atomic`. `main` creates and maps the object, since both are
ring ops, and gives a thread a mapped record of it or of a clone.

A clone of a Memory handle is read-only, in a cell or across cells. So
two threads cannot both write one object, and a parallel fill of one
buffer by disjoint parts is not expressible. That is the single-writer
rule of m2.md 1 and it predates this work. **Q6.**

## 5) The generated runtime (lang/crt.c)

A program with no `spawn thread` gets today's runtime, byte for byte.
The build already requires identical C for identical input
(lang_plan.md 2), so a test can hold this. What follows is emitted only
for a program with `spawn thread`.

### 5.1 Thread-local globals

Every global of the program and every table of the generated runtime is
emitted `_Thread_local`. A thread's **block** is the memory that holds
its set. `TPIDR_EL0` points at the block of the thread a worker is
running, and EL0 may write that register.

- **Cost of an access.** clang's local-exec model for the cell target
  reads `TPIDR_EL0` once in a function and adds a constant for each
  global. Checked by compiling for `aarch64-unknown-none-elf`: one `mrs`
  a function, no call.
- **The main thread's block** is the image's own `.tdata` and `.tbss`,
  used in place. cell/start.S sets `TPIDR_EL0` to it before `cell_main`.
- **Two parts.** The emitter puts the program's globals in one named
  section and the runtime's state in another, so that a start copies
  from the first and clears the second. Checked: clang accepts a named
  section on a thread-local.
- **The cell runtime in `cell/` is not thread-local.** Its state is the
  cell's, and it takes locks (section 6).
- **The scheduler state in one struct.** The change that moves
  lang/crt.c's scheduler state into a struct makes that struct the
  thread-local, which is one base address for the whole runtime.

### 5.2 Starting a thread

```mermaid
sequenceDiagram
  participant S as starter, on its worker
  participant B as the new thread's block
  participant Q as ready queue
  participant H as a parked helper
  S->>S: take a free thread slot, or give None
  S->>B: copy the globals f reaches, with the elements of variable-size ones
  S->>B: clear the runtime's state
  S->>B: write f's arguments into its first frame, moving handles
  S->>Q: push the thread
  S->>H: one byte on the helper pipe, if a helper is parked
  H->>H: TPIDR_EL0 = the block#59; run the thread's scheduler
```

- **The starter copies.** It is the only writer of its globals, and it
  is not at a suspension point, so the copy is consistent with no lock.
- **The copy is of what `f` reaches.** The emitter writes one copy
  routine for each function named in a `spawn thread`. A fixed-size
  global is a `memcpy`. A variable-size global gets a data stack in the
  new thread and its live bytes.
- **`spawn thread` does not suspend.** It returns the handle at once.
- **Guess:** a start costs a few microseconds for a thread that reaches
  a few kilobytes of globals.

### 5.3 Which worker runs a thread

**Proposed (Q1): a thread runs on one worker at a time, and may resume
on another.**

A thread is in one of three states: **waiting** (every coroutine
parked), **ready** (queued for a worker) or **running**. One
compare-and-swap moves it.

- A helper takes a ready thread from the ready queue, points `TPIDR_EL0`
  at its block and runs its scheduler loop, which is today's `g_sched`.
- When the loop has nothing runnable, the thread becomes waiting and the
  helper takes the next ready thread, or parks (5.5).
- Whoever makes one of its coroutines runnable (5.4) moves it from
  waiting to ready and pushes it.
- The main thread never enters the ready queue. It runs on the home
  worker.
- With helpers, the home worker runs no other thread. Coroutines are not
  preempted, so a thread that computes for a second would stop input
  handling there.
- With no helper, the home worker runs ready threads when the main
  thread has nothing runnable. A cell started with `workers=1` is
  single-threaded and its schedule is a function of its input.

Why this and not one helper for the life of a thread, as in Goose:

| | A thread may resume on another worker | A thread keeps its helper |
|---|---|---|
| Live threads | Up to the thread slots, on any number of workers | At most the helpers |
| One CPU, or `workers=1` | Works, on the home worker | `spawn thread` gives `None`, or helpers must always exist |
| A recorder | Starts the cell with one worker | Cannot make the schedule repeat |
| Before step T5 | Threads run on the home worker, so T3 and T4 can be tested | Nothing runs until T5 |
| Cost | A state word and a queue | One pipe a helper, to wake the right one |

Moving is safe because a waiting thread is a block of memory and holds
no native stack. Nothing is stolen: there is one ready queue, a locked
FIFO of thread indices.

- **Fairness.** A thread that always has a runnable coroutine would keep
  its helper. Its loop returns to the helper after a bounded number of
  turns when the ready queue is not empty, and the thread goes to the
  queue's end.
- **A coroutine that computes without suspending** keeps its worker, as
  it does today. That is what a helper is for.

### 5.4 Channels between threads

A local channel is as it is today: a record in the thread's own tables,
used without a lock, 17 ns a round trip.

A channel becomes a **thread channel** when one of its ends crosses to
another thread in a `spawn thread` or in a message. The runtime then
moves it to a table that is the cell's and not a thread's, with its
buffered values in order, as lang/crtsv.c promotes a channel that
crosses to a cell.

- **The record** is a ring of fixed slots with a head, a tail and two
  lists of waiters, under one spin lock on one word. Ends can be cloned,
  so there may be many senders and many receivers.
- **A waiter** is a thread index, a frame index and the frame's
  generation.
- **Waking a waiter** in another thread: claim it with one
  compare-and-swap on the frame's `fired` word, append its frame index
  to that thread's **inbox**, a locked list in the cell's memory, and
  move the thread from waiting to ready. A thread drains its inbox into
  its run queue between turns.
- **`select`** over thread channels takes their locks in ascending
  index. A woken coroutine unlinks its other cases itself, under each
  channel's lock.
- **Semantics** are those of a channel across cells (lang.md "Channels
  across cells"): the declared depth, 16 at most, and a send that
  completes when the value is buffered or taken.
- **The thread record** has the same shape for `await`: a status, the
  result's bytes and one waiter.

**Guess:** a hand-off between two running threads costs what it cost
between two running cells, about 135 ns (2.5), since both move a cache
line between two cores. The ring measured there is the lock-free form
of the same record for one sender and one receiver. Start with the
lock, and take the lock-free ring where a measurement asks for it.
A thread that waits is woken by a pipe write inside the cell and not
through `sv`. **Guess:** a few microseconds, against 45 µs.

**Proposed:** compile the generated runtime for the Mac with a pthread
shim and run a seeded stress test under ThreadSanitizer before any
helper exists in a cell. A lost wake would hide in 5.4 and 5.5.

### 5.5 Parking and waking a worker

Two pipes carry wakes, one byte each (section 7).

- **A helper** with no ready thread adds itself to the parked count,
  looks once more, then reads the helper pipe. Whoever pushes a ready
  thread writes one byte if the parked count is not zero. The pipe is a
  counting semaphore: any parked helper may take the byte.
- **The home worker**, when the main thread has nothing runnable, does
  one of two things. If every other thread is waiting, the cell is idle:
  it issues `WAIT` as today, or reports the deadlock as today.
  Otherwise it sets an idle flag, looks once more at its inbox and the
  completion queue, and reads the home pipe.
- **Who wakes the home worker:** a thread that appends to the main
  thread's inbox, `sv` after it puts an event on the queue of a running
  cell (section 8), and the helper whose thread was the last to start
  waiting, so that the home worker sees the cell idle and issues `WAIT`.

So `WAIT` still means the whole cell is idle. `sv`'s deadlock rule, the
hand-off of m3.md 2 and the states the inspector shows read as they do
now.

### 5.6 Limits

| Limit | Value | Note |
|---|---|---|
| Threads in a cell, with the main thread | 8 | **Guess.** A slot is a state word, an inbox and a block. |
| Workers in a cell | 4 | `SYS_WORKERS_MAX`, section 9. |
| Frames, channels, channel buffer space | 128, 64, 64 KiB, in each thread | Today's, now a thread's. |
| Thread channels in a cell | 64 | **Guess.** |
| Data stacks | 64 in a cell today | **Q3:** a thread's copy of variable-size globals takes stacks, so 64 for the cell may be few. |
| A thread's block | The program's globals and the runtime's tables | From the cell's RAM, at the start. Its size is known at link time. |

## 6) The cell runtime (cell/)

- **Which thread am I.** `TPIDR_EL0` holds the block of the thread a
  worker runs. The cell runtime does not read it. It finds its worker,
  where it needs one, from the native stack it is on.
- **The ring stays the home worker's.** On a helper, `hcall` always
  takes the fault-slot path, as it does today inside a fault
  (`cell_handling_fault`). The ops `sv` serves there are `STACK_MAP`,
  `STACK_UNMAP`, `SPACE_MAP`, `SPACE_GROW`, `WRITE` and `PANIC`
  (sv/cell.c `cell_fault_call`), which is what growing, trimming,
  printing and failing need. An explicit `trim` on a helper therefore
  uses the fault slot where the home worker uses the ring
  (cell/stack.c `trim_pages`).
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
- **A fault on any worker ends the cell**, with the fault record.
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
  and `write` are already allowed, and a pipe is a semaphore. It also
  keeps a cell easy to carry to another kernel.
- **Two more pipes**, made by `sv` beside the two it makes now, only for
  a cell that gets helpers. The home pipe: the home worker reads, helpers
  and `sv` write. The helper pipe: helpers read, any worker writes. Both
  ends of each stay in the cell. `sv` keeps a nonblocking write end of
  the home pipe.
- **Signal stacks.** One 64 KiB stack per worker in the launcher's
  `.bss`, as the one today. `sigaltstack` is per thread. The handlers
  are shared.
- **A helper waits in launcher code** until the first wake. A program
  that never starts a thread never runs one.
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
`SIGSTOP` stops a thread group as it stops a task. `sv` does not know
what a thread is: it sees workers, and only as a count.

**Changed:**

| Where | Change |
|---|---|
| sv/main.c, start | Read `SYS_BINARY_WORKERS` with the other header words. Workers = 1 without it. With it, the least of `SYS_WORKERS_MAX`, the host's CPUs and the `workers=` option. Write the count in the boot info. |
| sv/task.c `spawn`, `exec_cell` | For more than one worker: two more pipes at descriptors 102 to 105, the count as the launcher's argument, and `vm->wake`, the home pipe's write end. |
| sv/task.c `vm_make` | Map the worker block (section 9) with the boot block. |
| sv/cell.c, where an event is published | After `cq_head` moves for a cell that is not waiting and has helpers: one nonblocking one-byte write to `vm->wake`. A full pipe is ignored. **Guess:** this is one site. |
| sv/cell.c, RAM | The start's commit and the share's charge step over the worker block as they step over the boot block. |
| sv/vm.h, sv/task.c comments | "single-threaded" becomes "one home thread". |

**Why keep the stop.** The alternative is that `sv` copy every slot and
buffer once and stop nothing. That may speed every cell. It is also a
rewrite of the rule `sv` is built on, across dozens of reads of cell
memory. Helpers do not need it: they reach `sv` only through the fault
slot. Keep it as a separate change with its own measurement.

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
notice. **Q7.**

**The web host** has one CPU, so every cell there gets one worker, the
launcher never calls `clone`, and threads run on the home worker (5.3).

## 9) ABI: cell/sys.h and cell/task.h

| Name | Value | Reason for the value |
|---|---|---|
| `SYS_BINARY_WORKERS` | a 32-bit word in the binary header after the ISA word | The most workers the program can use: 1, or `SYS_WORKERS_MAX` when it has a `spawn thread`. `sv` reads the header words at every start already. Not a bit of the flags word: that word can be a 4-aligned address, so only bits 0 and 1 are free in it (lang/croot.c). |
| `SYS_BINARY_WORKER` | a branch in the binary header after that word | Where the launcher enters a helper, as `SYS_BINARY_FAULT` is where it enters a fault. |
| `SYS_WORKERS_MAX` | 4 | `CONFIG_NR_CPUS`, the Pi 5's cores and the CPUs vzrun gives. |
| `SYS_WORKER_BLOCK_IPA` | the block below `SYS_BOOT_BLOCK_IPA` | Three native stacks of 512 KiB, each above 128 KiB that `sv` never maps. Committed at the start, only for a binary with the word. **Guess:** 512 KiB is enough. The home stack is 1 MiB. |
| `sys_boot_info.workers` | a new field | The count `sv` granted. Changes the struct's size and `SYS_BOOT_MAGIC`. |
| `TASK_PARK_FD`, `TASK_WAKE_FD` | 102, 103 | The home pipe: read end, write end. |
| `TASK_HELPER_PARK_FD`, `TASK_HELPER_WAKE_FD` | 104, 105 | The helper pipe. |
| `task_park`, `task_wake` | two stubs in cell/task.S | `read` and `write` of one byte, with the `EINTR` retry the existing stubs have. |

`struct task_event`, the ring, the completion queue and the fault slot
do not change. Thread blocks, the ready queue, the inboxes and the
thread channels are the program's memory, inside its RAM. `sv` and the
ABI do not see them. cell/cell.ld gains the two thread-local sections.

## 10) Amendments to the docs

AGENTS.md asks that the vision change in a change of its own. The vision
section of project.md says nothing of threads, so it does not change.
What changes is an invariant of concurrency.md, which binds every
milestone. That amendment goes first, alone, as a docs-only change, and
no code below G lands before a person has accepted it.

### concurrency.md 1, "Many cores", first paragraph

> A cell is an EL0 process with one **home thread**. Linux schedules it
> on a core, so parallelism between programs is many cells, the way it
> is many processes in Erlang or many renderers in Chrome. Concurrency
> inside a cell is asynchronous: its home thread reads messages from its
> ring and never blocks on another cell.
>
> A program can ask for **helper threads** in its cell (docs/lang.md 4,
> `spawn thread`). The launcher creates and seals them before the
> program is mapped. A helper runs a second instance of the program
> that has its own copy of the globals and shares no mutable memory with
> the first. It shares the cell's address space and capability table,
> never touches the ring, and reaches the supervisor only through the
> fault slot. A cell without helpers is single-threaded, and everything
> this document says of a single-threaded cell holds for it.

The second paragraph, on worker cells sharing Memory, stays. Add one
sentence: "Threads share bytes the same way, through a Memory view and
atomic operations."

### concurrency.md 2, the table

> | Execution context | Per Linux thread: user registers, FP/SIMD state, and any interrupted signal frame, including the Linux alternate stack. A helper that is parked holds none: a snapshot taken while every helper is parked needs the home thread's alone, and the destination's launcher makes new helpers. |

### concurrency.md 5.2, first paragraph and the invariant

> A cell without helpers whose only inputs are ring messages is a
> deterministic state machine. Record the input ring and the cell can be
> replayed anywhere [the rest as now].
>
> A cell with helpers is not: the order in which its threads' channel
> operations meet is not on the ring. A recorder therefore starts the
> cell with one worker, where every thread runs on the home thread in an
> order the program and its input decide. The run it records is one the
> cell with helpers could have taken, because threads share only
> channels and Memory views.
>
> **Invariant: all nondeterminism enters a cell through the ring, or is
> the schedule of its helpers, which a recorder does not give it.**

The stack-eviction paragraph stays. A stop stops every thread.

### concurrency.md 8, the M3 row

> | M3 | One home thread per cell, the only one that writes the ring and reads the completion queue. Helper threads exist only for a binary that asks (`SYS_BINARY_WORKERS`), are sealed before the program is mapped, and reach `sv` only through the fault slot. The completion queue is written while a cell can be running, with release/acquire ordering. Supervisor scheduling state belongs to the backend. |

### Other lines that become untrue

| Where | Now | Becomes |
|---|---|---|
| AGENTS.md 1 | "an isolated, single-threaded EL0 process" | "an isolated EL0 process" |
| project.md 1, 2 and 3 | "single-threaded" cell and task | "one home thread", with a pointer to concurrency.md 1 |
| project.md 3, decision 4 | "keeps just its two pipe ends" | adds the helpers and the two wake pipes |
| m3.md, opening | "Each cell executes in a single-threaded Linux EL0 process" | "Each cell executes in one Linux EL0 process" |
| lang.md 4 | title, "Coroutines", "Channels across cells", "Handles" | a "Threads" subsection, `thread T` in the handle table, the E039 row |
| lang-primer.md | no `spawn thread` | one line, if its token budget allows. It is measured. |

## 11) Steps

Milestone name: **T**. Each step builds, boots and runs `tests/hello`.

| Step | Builds | Acceptance |
|---|---|---|
| T0 | The concurrency.md amendment of section 10, alone. | A person accepts it. |
| T1 | Atomics on views. | Done: `std.atomic`. |
| T2 | Scheduler state of lang/crt.c in one struct. Under way as its own change. | Emitted programs behave as before. The 17 ns round trip holds. |
| T3a | `spawn f` becomes `spawn cell f`, everywhere at once. | The suite and the boot tests pass. The primer benchmark's 13 tasks still pass. |
| T3 | `spawn thread` in the parser and checker: `thread T`, the reach summary, E039, the flat rule for arguments and results, the copy line of `lang check`. Thread-local globals and the copy routine in the emitter. Threads run on the home worker (5.3), with `TPIDR_EL0` switched between blocks. | `build_` and `err_` fixtures. A program with two threads and a channel between them runs in a cell of today. Every program in `src/` without `spawn thread` emits identical C. The cost of a start and of a global access, recorded. |
| T4 | Thread channels, inboxes, the ready queue, `await` on a thread, cancel. Still one worker in a cell. The host stress test under ThreadSanitizer with real threads. | The stress test runs clean. `src/tests/pingpong.g` across two threads on one worker: the lock cost per round trip, recorded. |
| T5 | Workers below G: the launcher, the kernel check, the pipes, the worker block, `sv`'s write, the cell runtime's locks. A C test, `tests/workers.c`, runs a function on each helper and faults a stack on each. | The test passes on the Mac, and on the Pi when there is one. `tests/hello` in a cell with three parked helpers, before and after, as a measurement entry. The handoff, race and stack tests pass. |
| T6 | The compiler writes `SYS_BINARY_WORKERS`. Helpers take threads from the ready queue. | A parallel digest over 1, 2 and 4 workers. A latency test: input-to-frame time on the home worker while three threads compute. |
| Beside | The ring between cells under the cross-cell channels of lang/crtsv.c. The primer-bench task of 4.6. | By measurement. |
| Later | Per-entry worker counts for spawned cells. The copy-once drain. Split views for parallel writes. A lock-free thread channel. | By measurement. |

T3 and T4 need no ABI change and no change below G, so they can land
before T0 is argued out. A program gets real parallelism at T6, and
everything it does at T6 it already did, on one core, at T4. T5 is the
step that changes what a cell is.

## 12) Guesses and questions

### Measurements to take (AGENTS.md 2.5)

| What | Baseline | Step |
|---|---|---|
| A shared-memory ring between two worker cells, peer running and peer asleep (`tests.ringping`) | 91 to 104 µs in G over `sv` | Taken under load (2.5). Again on a quiet machine, as an entry, with the ring's change. |
| The parts of a spawn | 0.75 ms to `STARTED` | Taken (2.5). The 480 µs after `sv`'s part is not broken down. |
| A pipe wake between two workers of a cell | none | T5 |
| A `spawn thread` of a function that reaches 1 KiB and 1 MiB of globals | none | T3 |
| A loop over a global, plain and thread-local | none | T3 |
| `src/tests/pingpong.g` across two threads, one worker | 17 ns in one thread | T4 |
| `tests/hello` synchronous NOP with three parked helpers | 22 to 25 µs | T5 |
| The same round trip between two threads on two workers | none | T6 |
| Parallel SHA-256 of 64 MiB on 1, 2 and 4 workers | none | T6 |
| Frame time on the home worker while threads compute | 0.948 ms per compositor turn | T6 |
| primer-bench, a parallel task and a copy-trap task under variants a and b (4.6) | 130 of 130 runs pass | after T3 |

### Guesses to check before building on them

1. `wait4` with `WUNTRACED` reports one stop for a thread group once
   every thread has stopped, parked readers included. (8)
2. A one-byte write to a pipe wakes one blocked reader, not all. Linux
   has used exclusive waits there since 5.5. (5.5)
3. Strict mode kills only the offending thread, and a zombie leader
   still reports group stops. (8)
4. `sv` publishes `cq_head` for a running cell in one place. (8)
5. clang inlines LSE atomics under the cell flags. (6)
6. 512 KiB of native stack is enough for a helper. (9)
7. A mapped record crosses to a thread with no more than the checker
   treating it as its handle. (4.4)
8. Nothing in cell/stack.c touches a data stack while it holds its
   state. (6)
9. A thread starts in a few microseconds, hands off in about 135 ns
   and wakes a waiting peer in a few microseconds. (2.3, 5.2, 5.4)
10. lld places the two thread-local sections under cell/cell.ld, and
    the main thread can use the image's own in place. (5.1)
11. The promotion of a channel in lang/crtsv.c is a shape the thread
    channel can follow. (5.4)
12. The cross-cell message rules fit thread arguments without the
    4,000-byte limit. (4.4)
13. The copy line and one primer sentence keep agents out of the copy
    trap. (4.6)
14. Eight threads and 64 thread channels are enough. (5.6)
15. Which values a Goose worker's globals start with. Its tutorial
    says "its own copies of the globals it uses" and no more, and its
    spec's threads section (11.2) could not be fetched past the page
    limit of the tool that read it. (4.2)

### Questions

- **Q1.** May a thread resume on another worker (5.3)? Proposed: yes.
  It is what lets threads run with one worker, before T5 and under a
  recorder.
- **Q2.** Rename `go` to `spawn coro f` (4.6)? Proposed: if the
  benchmark shows no loss.
- **Q3.** Data stacks: 64 for the cell, or 64 for each thread (5.6)?
- **Q4.** A failed check in a thread ends the cell (4.5). Goose has a
  start that confines it to the worker. Wanted here, later?
- **Q5.** A channel cannot go both to a cell and to a thread (4.3). Good
  enough to start, or should the main thread forward between the two?
- **Q6.** Parallel writes to one Memory object (4.7). Out of scope here?
- **Q7.** A worker that dies alone (section 8). Accept it as a hung cell
  for now, or watch each thread with a `PIDFD_THREAD` descriptor, which
  the 7.3 kernel has?
- **Q8.** Worker count. Proposed: a binary with `spawn thread` gets
  every host core up to four, in every cell of that binary, and
  `workers=` caps it for tests and recording. Is a per-entry count
  wanted from the start?
- **Q9.** A thread cannot call `map`, `memcreate` or `walltime` (4.3).
  Good enough to start, or should `sv` serve more ops on the fault slot?
- **Q10.** Decided: a thread's globals start as a copy of the
  starter's current values (4.2).
- **Q11.** Decided: `spawn cell f` and `spawn thread f` (4.1).
- **Q12.** `spawn cell` is to start another binary always, and the
  same-binary start is to go (4.1). Open: the order. Proposed: after
  threads exist, as a change of its own.
