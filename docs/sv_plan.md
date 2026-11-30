# A small supervisor: a checked core, and what leaves `sv`

The capability core has a checked host interface and a seeded host test
(A0–A1). Init supplies starts with data grants (B1). The reachability
baseline below identifies its commit so the count can be reproduced.

[Project design](project.md) · [Shared ABI](../cell/sys.h) ·
[Mailbox Channels](mailbox.md) · [The store's model test](../lib/test/ostore_test.c)

## Goal

`sv` is what stands between cells. The goal is that the code a cell's
bytes can reach is as small as it can be, makes no host call of its own,
has a specification in Lean that its rules are proved on, and is run
against that specification and a fuzzer on the Mac.

Track A establishes the test boundary used by the other tracks.

- **Track A** changes how `sv` is built, not what it does. The deciding
  code is separated from the Linux calls and compiled a second time for
  the Mac, as `lib/ostore.c` is. No change to `cell/sys.h`, to a cell's
  authority or to the cost of an op.
- **Track B** moves policy and formats out of `sv` into cells. Each move
  changes who holds an authority and adds messages to a path, so each
  needs a design note and numbers.
- **Track C** is the core in G, where Garden's guest code is to end up
  (docs/project.md section 7). The language cannot hold `sv` yet. Track
  A is arranged so that nothing in it is lost at the port.

The number to watch is **reachable lines**: the lines of the functions
that can run because of bytes a cell wrote. Those enter at three places,
a doorbell (`serve`), a fault (`cell_access`, `cell_fault_call`) and the
delivery of a message. Run `gmake sv-reachable` for the count by file.

## Where `sv` stands

At `ad29d046`, **13,154 of 24,533 lines** are reachable from the cell
roots. The host roots reach **5,223 of 24,533** lines. The columns
overlap. Each counts physical lines from the start of a reachable
function's definition through its closing brace, including comments
and blank lines. For assembly the span is the entry label through
`.size`. An inline function in a header counts once across all callers.

| Part | Files (a stem includes its `.c` and `.h`) | Total lines | Cell roots | Host roots |
|---|---|---:|---:|---:|
| Capabilities, objects, endpoints, queues | `cap` | 1,913 | 1,092 | 463 |
| The ring's ops, delivery, RAM and stacks, a cell's thread | `cell` | 5,008 | 3,494 | 819 |
| Spaces in memory | `space` | 3,381 | 2,260 | 130 |
| The store | `store`, `lib/ostore.c` | 5,064 | 2,965 | 1,459 |
| Starts, spawns, exits, the flush, the lock, PID 1's work | `main.c`, `sv.h`, `start.S` | 3,152 | 1,166 | 619 |
| The machine's memory | `room` | 460 | 201 | 176 |
| The task, confinement and grants | `task.c`, `task_mem.c`, `vm.h` | 590 | 374 | 58 |
| The boot space and the restart | `boot` | 772 | 233 | 111 |
| Devices | `port`, `udp`, `clipboard`, `time`, `display`, `input`, `input_abi.h`, `input_script.c`, `gpu`, `png` | 3,151 | 847 | 1,103 |
| The inspector | `inspect` | 286 | 208 | 0 |
| Linux calls, memory primitives, printing | `linux.h`, `mem`, `print` | 579 | 227 | 198 |
| Hashing | `sha256`, `lib/sha256.c` | 177 | 87 | 87 |
| **Sum** | | **24,533** | **13,154** | **5,223** |

The cell roots are `serve`, `cell_access` and `cell_fault_call`.
On a doorbell, `cell_run` calls `cell_drain` to check for an empty ring
before `serve`. A parked WAIT resumes directly at `serve` in `cell_turn`.
The host roots are the calls in `sv_main`'s loop over ready descriptors
and the flush thread's entry. The count follows possible source calls
from each group, including each clone site's own child entry.

What the plan rests on:

- **One lock serializes everything `sv` does for a cell** (docs/m3.md 1).
  Between two points where the lock is given up, `sv` is a sequential
  state machine, which is what a model test can drive.
- **`sv` has no host test and the tree has no fuzzer.** The libraries
  have model tests under ASan and UBSan that gate the build
  (`$(B)/ostoretest.ok` gates `sv`'s link). docs/project.md decision 9
  and section 8 name fuzzing of what `sv` parses, and nothing does it.
- **`cap.c` is nearly pure already.** It makes 13 distinct calls out of
  itself: prints, three questions to `room.c`, two allocations and a
  discard in `task_mem.c`, three direct Linux calls for the pool, and
  four into `main.c` and `cell.c`.
- **`sv` runs on two kernels now**, Linux under vzrun and unkernel in a
  browser tab (docs/web.md). A written seam toward the host serves both.
- **`sv` boots a root out of the store before any cell exists**
  (`boot_root_choose`). This is what makes the store hard to move.
- **A cell has no timer** but the one on the UDP Channel
  (`struct sys_udp_timer`). Several moves in track B would need one.

## The shape

```mermaid
flowchart TB
  subgraph guest["in the guest"]
    cells["cells"] -- "the ring, faults" --> core["the core: capabilities, delivery, the ring's ops, grants"]
    core -- "sv/host.h" --> shell["the shell: Linux calls, threads, the lock, epoll"]
    shell --> linux["Linux or unkernel"]
  end
  subgraph mac["on the Mac"]
    drivers["the invariant test, the fuzzer, the conformance run"] --> core2["the core, the same sources"]
    core2 -- "sv/host.h" --> model["a model host: it records grants, wakes and memory"]
    drivers --> spec["the specification in Lean, and its theorems"]
  end
```

The core keeps its files and its direct calls. `sv/host.h` declares what
it asks of the host. The shell defines those functions for Linux and the
model defines them for the Mac, chosen at link, so there is no function
pointer and no cost on the ring's path. A Makefile list names the core's
files, and a check on their objects fails the build when one refers to a
symbol that `sv/host.h` does not declare.

## Track A: the core under test

A step that moves code on the doorbell's path measures `tests/hello`
before and after, turn and turn about (AGENTS.md 2.5). The batched op
is 26 ns, and code placement alone has moved it by a nanosecond before.

**A0. Host interface and reachability count.** Run `gmake sv-reachable`
for the count by file. The build checks every unresolved symbol of the
core against [the host interface](../sv/host.h). The first core file is
[`sv/cap.c`](../sv/cap.c).

**A1. Capabilities and objects.** The [seeded host test](../sv/test/cap_test.c)
compiles the same core under ASan and UBSan. After every operation it
checks handle generations, granted rights, object reference counts,
receiver lists and per-slot charges. Its four-byte input records and
answer hash also define a replay format for fuzzing and the G port.

**A2. The ring as bytes.** `serve_slots`, `dispatch`, `read_handles` and
each op's argument checks run against a buffer that stands for a cell's
RAM. This is the fuzz target that decision 9 promises. In the model
`sv_die` is a failure: `cell.c` calls it 99 times, and no bytes of a
cell's may reach one. ASan finds a read outside the buffer. A hook
rewrites shared memory between two reads of it, since another cell can
write a Memory object while `sv` reads a payload there.

**A3. Channels and delivery.** The mailbox code moves out of `cell.c`
into a file of its own as it joins the core (`holder_enter` to
`op_msg_recv`, about 1,300 lines). After every op: a message sent is
taken once or discarded under the close rule; a taker gets its messages
in send order; a credit is never spent twice; a pending sender hears
`TAKEN` or `CLOSED` once; capabilities in transit are conserved; a
completion queue never holds more than `SYS_CQ_ENTRIES`.

**A4. Grants.** The model host records every `task_map` and
`task_unmap`. After every op, each grant in each task is its RAM, its
ring and boot state, a stack alias, a Memory object it holds a
capability to with no more than that capability's rights, a display
buffer it holds, or a window of a space it holds; and none of them
outlives its capability or its cell. This is the statement of isolation,
and the step that brings `space.c`'s mechanism into the core, with
`lib/ostore.c` on a buffer as the store behind `sv/store.h`.

The places where an op gives the lock up in its middle (`vm_busy`, the
mappings ended ahead of their op, `sv_flush_wait`, the hand-off) become
two calls of the core, a begin and an end, so that the test can run
other cells' ops between them.

**A5. What runs when.** One harness turns a byte string into ops on the
core over the model host. Verification and fuzzing run on occasion and
their tools are optional (Rasmus, 2026-11-29): a Mac without Lean builds
and boots Garden, and a target that lacks its tool says so.

| Run | When | Needs |
|---|---|---|
| The invariant test: fixed seeds, the checks of A1 to A4 after every op, under ASan and UBSan | in `gmake`, when a core file changed: it is a regression test, and `sv` is not linked unless it passes | nothing new |
| `gmake fuzz`: the harness under libFuzzer | on occasion | Homebrew LLVM, which the build has (`libclang_rt.fuzzer_osx.a`) |
| `gmake conform`: the same op streams through the Lean model and the core, their results compared | on occasion | Lean |
| `gmake prove`: the theorems about the Lean model | on occasion, and when the model changes | Lean |

**A6. The specification in Lean.** Written by hand if C0 finds that the
compiler cannot make it (C1). A model of the core's state and one
transition for each op, with machine integers where the code has them.
It then grows a part for each of A1 to A4. It is kept in the tree,
under `sv/spec/`, with its toolchain pinned beside it.

- **Theorems** are about the rules, for any number of cells and slots:
  rights never grow along a clone or a move, the counts are conserved,
  the statement of isolation in A4 holds at the start and after every
  transition, a message is taken once.
- **Conformance** is what ties the theorems to the code. A theorem is
  about the model. The model is a program, so `gmake conform` runs it
  beside the core on the fuzzer's op streams and compares what each
  answers. A review of the model against the code, by a reader who did
  not write it, comes with every change to the model.
- **Drift** is the risk of a model written by hand: the core changes
  and the model does not, and the theorems go on passing about rules
  `sv` no longer follows. Two guards until the model is generated (C1).
  The conformance run finds a difference its streams reach. And the
  model records the hash of the core's sources and of the op table it
  was written against, so that `gmake prove` and `gmake conform` say
  "stale" when either changed since. The second says that something
  changed and not what.

Lean, and not a bounded checker of the C, because the core's C is to be
replaced by G and a proof about the rules outlives the language they are
written in. The class of error a C checker finds is what ASan and UBSan
find under the fuzzer until then.

**A7. The documents.** docs/project.md decision 9 becomes true as
written, section 6 gets this work as an item, and docs/running.md gets
the recipes.

The order is A0, A1, then C0, then A2, A3 and A4. A1 is the smallest.
A2 has the most value for its size, since it is where a cell's bytes
are parsed. The C0 hand translation identified the subset a Lean emitter
would need. Building that emitter (C1) still depends on a decision to
port the core.

| Assignment (one owner per row) | Owns | State |
|---|---|---|
| The count (A0) | the tool under `tools/`, its target, the numbers in this file | done, rsms/garden#335 |
| The seam and the capability test (A0, A1) | `sv/host.h`, the core list and the symbol check, `sv/test/`, what changes in `cap.c` | merged in [#337](https://github.com/rsms/garden/pull/337) and [#338](https://github.com/rsms/garden/pull/338) |
| B1's note | B1's section of this file | done, rsms/garden#339 |
| B1, built | `struct sys_cell_start`, the open by label, `op_cell_start` and `sv_cell_start`, init's `cell_start`, B1's tests | starter-supplied grants and writer exclusion by object built; 13,295 cell-reachable lines |
| The capability table in G (C0) | G replay, hand translation, measurements and findings | Complete. [Results and reproduction](#c0-a-trial-of-the-capability-table-in-g) · [Reviewed experiment](https://github.com/rsms/garden/pull/363) |
| The ring as bytes (A2) | the ring's ops in `cell.c`, their part of `sv/test/` | A1 merged. A2 shares `cell.c` with B1. |

## Track B: what leaves `sv`

Something leaves when a cell's bytes reach it, when it is policy or a
format and not the mechanism of isolation, and when the move's cost has
been measured. What no cell's bytes reach (the mounts, the command line,
the cells' limit) only has to stay out of the core's list of files, and
needs no executable of its own in front of `sv`.

A message between two cells costs about 50 µs for a request and its
reply (docs/measurements/el0-cells.md). That is the unit every move
below is priced in.

**B1. Starter-supplied data (implemented).** Init chooses the heap,
default store and descendant key on the boot, cache and recovery paths.
It opens the two data labels with its System handle and passes Space
handles to `CELL_START`. A label controls what the inspector displays.
The granted Spaces determine what data the child can access.

```mermaid
sequenceDiagram
    participant I as init
    participant S as sv
    participant C as new cell
    I->>I: Choose data labels and derive spawn key
    I->>S: SPACE_OPEN with System, heap label, HEAP
    S->>S: Derive ID with the heap salt
    S-->>I: Heap handle
    I->>S: SPACE_OPEN with System, store label, DEFAULT_STORE
    S->>S: Derive ID with the store salt
    S-->>I: Store handle
    I->>S: CELL_START with both Space handles, struct size and optional resource Memory
    S->>C: Move the Spaces and give the child READ on its resources
    S-->>I: Slot and incarnation
```

`struct sys_cell_start` is 328 bytes. Word `c` carries that size and
word `d` the optional executable-resource Memory handle. The starter must
hold the sole capability, with READ and DUPLICATE and no writers. Admission
checks the target slot’s budget. A successful start transfers the memory
charge to that slot and grants the child READ. Failed starts preserve the grants. Bare development runs still use bootstrap selection.
Same-binary and program spawns resolve their heap and named table locally.
C2 can reuse init's common start path. [Start and spawn contract](mailbox.md#6-spawn-and-the-cell-object) · [ABI](../cell/sys.h)

For a one-writer start, count WRITE holders of the actual default store,
excluding the incoming grant and the replicator's holdings. A queued WRITE
or a second WRITE in init is a conflict. A writable replicator mapping
on either space separately blocks label acquisition and start. Release a
partly acquired pair before retrying. [Writer rules](kv.md#5-the-runtime-and-the-embedders)

Only successful start gives birth to a provisional label root. A
starter-supplied, cell-created NEW space stays NEW until committed.
Spawning a new durable child beneath it fails without consuming the
attachments. Pre-owner v3 named tables reopen through the original
labelled default store and matching `spawn_root`, including through its
named descendants. [Ownership and recovery](store.md#object-0-the-records)
· [Start measurements](measurements/sv-b1-start-grants.md)
· [Writer checks](measurements/sv-b1-store-writer.md) · [Guest tests](running.md#tests-by-subsystem)

**B2. The clipboard to its cell.** `clipboard.c` keeps device framing
and each session's rights, 389 lines of which a cell reaches 207.
`sys.clipboard` exists. `sv` would keep a port and the cell the rest.

**B3. Test facilities.** The frame dump (`png.c` and the hashes in
`display.c`) can be a cell that reads frames through `INSPECT`, which
`inspect_display` already serves. The input script needs a timer in a
cell. The UDP Channel's deadline is one caller of such a thing and the
script would be the second, so a general one-shot deadline on a Channel
is justified only when both use it.

**B4. The store: a gate, not a step.** The store and the spaces are
5,225 of the cell-reachable lines at `ad29d046`, so `sv` cannot become
small while it holds them. Track A puts under test the files that hold
7,421 of the reachable lines: `cap`, `cell`, `space`, `room` and the
task's. It does not make `sv` small. B1 moves a choice and books no
lines until it is built and counted, B2's file has 207 reachable lines
and B3's two have 111, so with B1 to B3 done about 12,800 lines are
still reachable. The store is not moved in this plan:

- `sv` reads the boot space out of the store to find init, before any
  cell runs.
- A first store to a closed window costs 83 µs today
  (docs/measurements/el0-cells.md), and a store behind a cell adds a
  message round trip to a block's load and to a commit.
- `lib/ostore.c` has the strongest test in the tree, crashes included.

What the plan does instead is keep `sv/store.h` as the seam, 186 lines
today, and put the mechanism on `sv`'s side of it under A4's model. A
trial then answers three questions before anyone decides: whether a
read-only core is enough for `sv` to boot a root, what a commit and a
first access cost through a cell, and what `sv` must still check of what
the store cell says.

**B5. The small devices stay.** The ports, UDP, time, input, the
display's tick and the GPU ring's set-up are about 2,000 lines of which
a cell's bytes reach about 530, and each needs a host call a confined
cell cannot make. The count by device is available from `gmake sv-reachable`.

## Track C: the core in G

G is where `sv` is to end up (docs/project.md section 7), and
docs/lang_plan.md section 5 leaves the rewrite as a decision of its own.
This track says what the language lacks for it and how track A prepares
it. It schedules one trial and no port.

What G already gives the core: no recursion and no function pointers,
which Tier A asks for; checked arithmetic and no unchecked mode; and
`load` and `decode`, which copy a value out of bytes and then judge the
copy, the way a cell's bytes have to be read.

What is missing:

- **A target that is not a cell.** G compiles against the cell runtime.
  Its data stacks are backed by `sv` through faults, and in `sv` there
  is only the host below.
- **Raw code.** `raw fn`, `asm` and `at` are parsed and refused with
  `E031` (docs/lang_plan.md A9). The shell needs them, and the host's
  calls with them.
- **A call from C into G.** There is none, by a decision
  (docs/m7.md 10, decision 4). A C shell cannot call a G core, so the
  core in G would be the program and the shell its runtime, with
  `sv/host.h` as the builtins of that target.
- **Threads.** A G program is one single-threaded cell. `sv` runs a
  thread for each cell under one lock.
- **A failed check traps.** In `sv` a trap ends the instance, so "no
  bytes of a cell reach a trap" has to be shown, not assumed.

How track A serves the port: the core is the part with no host call and
no thread of its own, so it is the part G can hold first. The Lean model
and the op streams do not know which language the core is in. A G core
is accepted when it answers the streams as the C core and the model do.

### C0. A trial of the capability table in G

The G cell matched the C harness on all 4,096 operation results and all
four A1 seed hashes. The [measurement entry](measurements/sv-c0-cap-pair.md)
records six alternating pairs of boots. The G timer covers local table
and object operations. The C timer includes a ring submission for each
operation and one doorbell per 500 clone/drop pairs.

CBMC 6.11.0 checked the emitted C for one clone or move, followed on
success by lookup and drop. All four cases passed for every rights-mask
byte, including same-table moves and a destination at generation wrap.
A broader check of one arbitrary four-byte operation from a populated
fixture reached its 120 CPU-second limit without a verdict.

The hand translation covered all nine G table functions. Lean 4.36.0
checked rights and slot counts on that model.
For a successful clone or move, the child’s rights are a subset of the
source’s. A clone adds one slot for its object and uses one free slot.
A move preserves every object’s slot count and the total free count,
including when both handles belong to the same table. These proofs cover
tables of 384 slots. Counts for queued capabilities, free-list integrity
across restart and growth, general trap freedom and equivalence with
the emitted C remain open.

**Implication for C1.** A move installs its child before removing its
source. When both indices refer to the same table, removal must read the
table produced by installation. A Lean emitter for this subset can return
the updated array for the whole borrowed view and represent a trap
separately from an operation’s normal refusal. The other constructs needed
here were records, fixed arrays, checked arithmetic and indexing, early
returns and bounded loops. Links, retargeting references, growable
buffers and coroutines fell outside the table subset. If a port is
approved, this subset gives C1 a first target. [Language proposals](lang_proposals.md#10-explicit-modular-multiplication-for-hash-functions)

**Reproduction.** The runnable cells, CBMC harness and pinned Lean model
are in the [reviewed commit `4e7221f0`](https://github.com/rsms/garden/commit/4e7221f04e270b92002503a09aba0cb4f3e68591)
from [PR #363](https://github.com/rsms/garden/pull/363). In a separate Garden checkout:

```sh
git fetch origin refs/pull/363/head
git switch --detach 4e7221f04e270b92002503a09aba0cb4f3e68591
gmake
sv/test/c0/compare.sh
```

For the optional proof and bounded checks, run `sv/spec/c0/prove.sh` and
`sv/test/c0/cbmc.sh table` in that checkout. The [trial write-up](https://github.com/rsms/garden/blob/4e7221f04e270b92002503a09aba0cb4f3e68591/docs/sv-c0.md)
gives the four hashes, checker assumptions and time-limited command.

### C1. Lean from G

A second emitter in `lang/`, beside the one for C:
the checked program as Lean definitions, a trap as an error value. With
it the model of what the code does is not written by hand and cannot
fall behind: a change to the core changes the Lean, and a theorem the
change breaks stops `gmake prove`. G suits this. It has no recursion, no
function pointers and no general heap, every borrow has a root, and
arithmetic is checked, which is what lets a program be read as plain
functions.

- What stays written by hand is what to prove. A6's model becomes the
  short statement of the rules, and the theorems say the generated
  definitions behave as it does.
- Those proofs are harder than A6's, being about tables with free lists
  and generations and not about sets.
- The emitter is trusted to mean what the C emitter means. The
  conformance run checks that: the Lean and the C of one G program,
  on the same streams.
- It needs the core in G, so it follows C0 and a decision to port.
- It is not built first, or for the whole language. The C emitter is
  about 14,000 of the compiler's 45,000 lines, by its files' names, and
  a second back end has to follow every change to the language from the
  day it exists. G also has what does not read as plain functions
  without design: references that retarget and join, views, links,
  coroutines, and `while` and `loop` with no bound. C0 says which of
  these the core uses, and the emitter covers that subset and refuses
  the rest.

### C2. Init in G, and checked

`apps/init.c` is 3,611 lines of C and
holds every root capability, and with B1 it decides which data a cell
gets. It is one single-threaded cell, which is what G is for. G cannot
start a cell yet: `lang/sys.c` has no System capability, so
`CELL_START`, `CELL_STOP`, `HALT` and `INSPECT` are not in its surface.
Once init is in G, C1 covers it too. What to prove of it first is B1's
table: a name always gets the same spaces, and two names never share
one.

## Decisions

Decided on 2026-11-29:

- Track A first.
- Verification and fuzzing run on occasion, and their tools are
  optional.
- The invariant test runs in `gmake` and gates `sv`'s link.
- G is the destination, for `sv` and for init.
- B1: the starter decides which data a cell gets. It lands in
  `apps/init.c` first and is ported with init (C2), and its ABI, as B1
  writes it, is approved for implementation.

Open:

1. **Lean for the rules, and no checker of today's C.** Recommended, and
   what this plan assumes. C0 tried a bounded checker on the C emitted
   by the G compiler.
2. **The Lean model in the tree**, maintained, where Playbit's practice
   elsewhere is a proof made on demand and kept out of the repository.
3. **Where the occasional runs happen.** A nightly run on the test Mac is the
   obvious place for the fuzzer, with the corpus kept under `_build/`.
4. **Its place in docs/project.md section 6**, and its name.

## Not in this plan

- Linux stays trusted, and it is far larger than `sv`.
- A proof that the code is the model. Conformance runs and review stand
  in for it. Named debt: a difference no stream reaches is not found.
- The lock, the futex wakes and the threads. The model is sequential but
  for the begin and end pairs of A4. Named debt: a race in the shell is
  outside every check here, and the cure is a checker that runs threads.
- The port of `sv` to G beyond C0's trial, and the shell in any form.
- `sv` inside the Linux kernel. A doorbell is two pipe exchanges today,
  22 µs, and would be a trap there. Against it: Linux's interfaces
  inside the kernel change with every release where its system calls do
  not, and `sv` runs on two kernels with the Pi's to come; code there is
  GPL-2.0-only, as `linux/task-map.inc` is; a fault in the shell would
  be the kernel's;
  and on seL4 the supervisor is a server outside the kernel. Garden's
  way so far is a small mechanism in the kernel where a measurement
  shows the boundary to be the cost, which `linux/task-map.inc` is, 118
  lines. The core has no host call, so only the shell would ever move,
  and the question can wait for a measurement that asks it.
