# Bedrock: a small checked core and what moves to cells

The core runs the capability table, ring operations, Space windows and
store without Linux calls. Seeded tests on a Mac model host gate the
build and also run under a fuzzer (A0–A4). The optional Lean checks
start with the rights decision in `CAP_CLONE` (A5–A6). Init supplies
starts with data grants (B1).

[Project design](project.md) · [Shared ABI](../cell/sys.h) ·
[Mailbox Channels](mailbox.md) · [The store's model test](../lib/test/ostore_test.c)

## Goal

Bedrock is what stands between cells. The goal is that the code a cell's
bytes can reach is as small as it can be, makes no host call of its own,
has a specification in Lean that its rules are proved on, and is run
against that specification and a fuzzer on the Mac.

Track A establishes the test boundary used by the other tracks.

- **Track A** changes how Bedrock is built, not what it does. The deciding
  code is separated from the Linux calls and compiled a second time for
  the Mac, as `lib/ostore.c` is. No change to `cell/sys.h`, to a cell's
  authority or to the cost of an op.
- **Track B** moves policy and formats out of Bedrock into cells. Each move
  changes who holds an authority and adds messages to a path, so each
  needs a design note and numbers.
- **Track C** is the core in G, where Garden's guest code is to end up
  (docs/project.md section 7). The language cannot hold Bedrock yet. Track
  A is arranged so that nothing in it is lost at the port.

The number to watch is **reachable lines**: the lines of the functions
that can run because of bytes a cell wrote. Those enter at three places,
a doorbell (`serve`), a fault (`cell_access`, `cell_fault_call`) and the
delivery of a message. Run `gmake bedrock-reachable` for the count by file.

## Where Bedrock stands

A Bedrock lock serializes the core between calls that release the
lock. The Linux shell implements the host interface used by the core.
The Mac model links the same core and checks its
invariants under ASan and UBSan before Bedrock links. The mailbox trace
checks delivery order and send completions.
The grant traces check volatile and persistent mappings through revocation and task exit.
[Capability test](../bedrock/test/cap_test.c) · [Ring test](../bedrock/test/ring_test.c) · [Reachability baseline](measurements/sv-host-seam.md#reachability-baseline) · [Reachable lines with A2](measurements/sv-a2-ring-bytes.md#reachable-lines)

Both the Mac VM and the browser host run Bedrock on Linux. It opens
the store to select a root before starting any cell. These boot and
mapping requirements constrain a future move of the store to a cell.

## The shape

```mermaid
flowchart TB
  subgraph guest["in the guest"]
    cells["cells"] -- "the ring, faults" --> core["the core: capabilities, delivery, the ring's ops, grants"]
    core -- "bedrock/host.h" --> shell["the shell: Linux calls, threads, the lock, epoll"]
    shell --> linux["Linux or unkernel"]
  end
  subgraph mac["on the Mac"]
    drivers["the invariant test, the fuzzer, the conformance run"] --> core2["the core, the same sources"]
    core2 -- "bedrock/host.h" --> model["a model host: it records grants, wakes and memory"]
    drivers --> spec["the specification in Lean, and its theorems"]
  end
```

The core keeps its files and its direct calls. `bedrock/host.h` declares what
it asks of the host. The shell defines those functions for Linux and the
model defines them for the Mac, chosen at link, so there is no function
pointer and no cost on the ring's path. A Makefile list names the core's
files, `BEDROCK_CORE`, and three checks hold them to the seam:

- No core file reads `bedrock/linux.h`, whose calls are inline and leave no
  symbol.
- Every symbol the core leaves unresolved is declared by `bedrock/host.h` or
  by the header of a shell module the Makefile lists, `BEDROCK_SEAM`.
- The host tests link the core with the model alone, so a call the model
  does not define fails the build.

The build lists the core's unresolved symbols in `_build/bedrock-core.names`.
They cover the host interface, the shell's tables, states, starts and lock,
tasks, devices, block I/O, memory and printing.

Named debt: `BEDROCK_SEAM` lists whole headers, so the second check admits
more than the core uses. The exact list is what the model defines.
Moving the remaining declarations into `bedrock/host.h` would make the header
the list.

## Track A: the core under test

A step that moves code on the doorbell's path measures `tests/hello`
before and after, turn and turn about (AGENTS.md 2.5). Record the host and guest configuration with the paired results.

**A0. Host interface and reachability count.** Run `gmake bedrock-reachable`
for the count by file. The build checks every unresolved symbol of the
core against the seam, [the host interface](../bedrock/host.h) first. The
core includes [capabilities](../bedrock/cap.c), [ring and cell lifecycle](../bedrock/cell.c),
[mailbox delivery](../bedrock/mailbox.c), [Space windows](../bedrock/space.c)
and [the store](../bedrock/store.c).

**A1. Capabilities and objects.** The [seeded host test](../bedrock/test/cap_test.c)
compiles the same core under ASan and UBSan. After every operation it
checks handle generations, granted rights, object reference counts,
receiver lists and per-slot charges. Its four-byte input records and
answer hash also define a replay format for fuzzing and the G port.

**A2. The ring as bytes.** The [ring test](../bedrock/test/ring_test.c) runs
the ring core over a model of the shell: the doorbell, the fault and
the fault slot, every op's argument checks, delivery, and a cell's start
and end. This is the fuzz target that decision 9 promises.

```mermaid
flowchart LR
  bytes["a byte string"] --> sched["which slot's thread steps"]
  sched --> step["cell_step, the core"]
  step -- "vm_run" --> task["the model's task: slots, ring header, faults, from the bytes"]
  task --> step
  step -- "the seam" --> model["the model: cells' table, grants, starts, devices"]
  step --> checks["after the step: counts, lists, ring rules"]
```

- **Bytes in.** A byte picks the thread that steps. Where the step enters
  `vm_run`, the next bytes are what the cell's task did: slots with
  arguments an op may accept, some with one hostile field, a write to
  the ring's header, a fault, or the task's end.
- **RAM** uses a sparse mapping for the slot's first GiB and separate
  extents for later units. Only granted units are accessible. Ordinary
  ring buffers must still fit in the first GiB.
- **A failure** is `bedrock_die` or one of the core's own checks, a
  sanitizer's report, or a check of the test's: each object's counts
  against the capabilities in the tables and the queues, at most one
  active writer except for Spaces, the Instance and Clipboard, whole
  receiver lists, a cell ended for a ring out of protocol,
  no wake lost and no pause uncounted, a parked WAIT served before its
  cell runs, and at a run's end no object, promise or charge left.
  No bytes of a cell's may reach a core invariant failure.
- **Shared memory changes under Bedrock.** While a step runs, the tasks
  that other threads are inside write Memory objects they hold with
  WRITE, a binary's words among them, and release events. They write wherever the core
  asks whether it holds the lock, which is at every change of a table or
  a queue, and between a start's read of a binary and its copy.
- **The thread is a step.** `cell_step` is one turn of a slot's thread
  and says when to sleep. The shell's loop calls it for good
  ([`bedrock/host.c`](../bedrock/host.c)). The test calls it in the order the
  bytes say, and lets a thread go on as the real one does in one hold of
  the lock, until it sleeps or is at a task's door. The task then runs
  while other threads step. Inside a doorbell another thread can step
  only where the core lets go of the lock (A4).

Sixteen bugs planted in `cell.c` one at a time, among them a dropped
bounds check, a hold not taken, a clone that gives WRITE, an unchecked
`cq_tail` and a wake that is lost, each fail in the build's 32 streams.
The streams reach 73% of `cell.c`'s lines. Fuzzing from them found no
failure in the core.
[Coverage, the planted bugs and hello](measurements/sv-a2-ring-bytes.md)

Named debt, each a part the model stands in for, so no run reaches the
code behind it: the flush timer and reclamation thread, ports,
UDP, the clipboard, the inspector's records, the program catalog, init and its
`EXITED` messages and other interleavings within
a step. The model's starts and spawns are a second, smaller
`bedrock_cell_spawn`, and can differ from `main.c`'s. A
thread of the model always steps again. A missing kick can go
unseen outside the directed hand-off checks. The [A2 coverage report](measurements/sv-a2-ring-bytes.md#the-host-tests)
lists four wake sites the streams missed then.

**A3. Channels and delivery.** The ring dispatches mailbox operations to
[`bedrock/mailbox.c`](../bedrock/mailbox.c). On the same model host, a second boot
reads the seed as a trace of single-slot doorbells. Two senders share both sending
endpoints, and two takers receive on both the rendezvous and the buffered
channel. The model tracks numbered payloads and their Space capabilities, chooses the oldest eligible
message for each taker, and records the completions owed as messages enter
the buffer, rendezvous or are discarded. After every op it checks credits,
queue contents, the sender's backlog and every unread CQ entry. The trace
fills the CQs, closes each side with work pending and reuses a sender's slot.
It checks offers after independent CQ tail releases and after another
taker's pull, each taker's MESSAGE followed by CLOSED when the last SEND
drops with queued messages, close notification after a later take,
and a deferred TAKEN ahead of its reply when a bidirectional cell frees
a single CQ entry.
The mixed ring streams also check pending counts and FIFO sequence numbers.
Paired hello measurements for the [extraction](measurements/sv-a3-mailbox.md),
[taker rotation](measurements/sv-mailbox-cursor.md),
[per-message offers](measurements/sv-mailbox-offers.md) and the
[last SEND drop](measurements/sv-mailbox-close.md).

```mermaid
flowchart LR
  bytes["Trace bytes"] --> op["One ring operation"]
  op --> core["Production mailbox"]
  op --> model["Expected queues, credits and completions"]
  core --> check["Compare after the operation"]
  model --> check
```

**A4. Grants.** After every operation each grant must belong to a live
task and cover only the pages its cell may access, with at most the
permissions of the capability or RAM region that justifies it.

The [ring test](../bedrock/test/ring_test.c) records the initial mappings and
each successful `task_map`, preserving offsets and permissions through
partial unmaps. It checks the grants after each served slot and at step
boundaries. It matches each cell's committed RAM, shared binary,
native stack and boot records, checks stack aliases against that cell's
RAM and page count, and matches Memory and Display windows to active
handles, including their generations. Reaping removes the task's grants.
The next incarnation must start with an empty map.

The grant trace runs a peer's doorbell inside the existing unlocked host
calls. Closing the receiver during either of two large revokes makes the
send fail. Both grants must return at their old addresses with their
original permissions. If the host refuses a restore, the grant stays
revoked and the cell stops. On a successful retry the borrower holds
the loan through exit. Its lender tries to map during reap and must
wait for the return. [Paired hello measurements](measurements/sv-a4-volatile.md)

```mermaid
sequenceDiagram
  participant A as Sender
  participant S as Ring core
  participant H as Model host
  participant B as Receiver
  A->>S: Lend writer and move reader
  S->>H: Revoke first or second grant with lock released
  B->>S: Close last receiver
  H-->>S: Revoke completed
  S->>H: Restore both grants with original permissions
  S-->>A: SYS_E_CLOSED
```

The Space trace runs the same `bedrock/space.c`, `bedrock/store.c` and
[`lib/ostore.c`](../lib/ostore.c) as the guest. Linux supplies the block
device in [`bedrock/store_device.c`](../bedrock/store_device.c). The test supplies
a fresh 256 MiB buffer per run. The [store test](../lib/test/ostore_test.c)
continues to cover power cuts and recovery.

For each window the model checks the cell's active handle, block,
address and rights. Either view can lack a grant before a fault or
after eviction. A snapshot has a pin until release and any grant is
read-only. The model compares each grant with the pool's backing pages.
While a task is stopped in a large revoke, another cell can change which
pages its windows should map. The task must settle those changes before
resuming.

```mermaid
sequenceDiagram
    participant A as Writer
    participant S as Space pool
    participant B as Reader
    A->>S: Commit block with byte 11 and unmap
    B->>S: Read snapshot of 11
    A->>S: Read same snapshot through a second handle
    S-->>B: Both readers share a read-only frame
    B->>S: Drop large Memory, stop with lock released
    A->>S: Prepare block for writing
    S-->>B: Evict both snapshot grants before resume
    A->>S: Write 22, spill, reload and write 23
    A->>S: Spill and commit
    S-->>B: REVISION without a snapshot grant
    B->>S: Reload both views
    S-->>B: Live byte 23 and snapshot byte 11
    B->>S: Drop another large Memory
    A->>S: Discard live block
    S-->>B: Revoke live grant before resume, snapshot still 11
```

Two opens through a writable owner can grant WRITE to the same block.
The trace checks that commit closes both writable grants and that dropping
one handle keeps the other mapped. Under memory pressure the pool can evict
the last snapshot frame and reload it after publication. The trace also
checks rollback of a partial map, an unreadable leaf at map and on
checked reload, retry after repair, the last live close and slot reuse. Writes to
two Spaces interleave. A commit naming only the child must leave the
unmapped owner's edits pending. A second commit names the child once and
the owner twice, publishing a discard and both edits. Last live close under
a pin must abandon data and zeros together and refund the writer.
The mixed stream submits Space operations and faults. [Paired hello measurements](measurements/sv-a4-space.md)

**Steps inside an operation.** At a large revoke, reap, output drain,
flush wait or entry to a borrowed task, a byte can run another slot's
thread. The interrupted operation stays on the stack. The peer takes
one normal step with scheduling disabled inside it. The model checks
grants at the interruption and audits the world after the peer steps.
A flush can also begin and end on separate steps of the mixed stream.

The guest and model share [the wait loop and the delivery of flush
events](../bedrock/cell.c). The shell supplies the wake and sleep. In the
model a waiter can finish a flush already in flight, including one
another waiter requested. Each caller keeps its original target.

```mermaid
sequenceDiagram
    participant A as Cell A
    participant F as Flush worker
    participant B as Cell B
    B->>B: Commit without SYNC, park at WAIT
    A->>A: Send to B, commit with SYNC, then WAIT
    A->>B: Release deferred wake before unlocking
    A->>F: Wait for generation G
    F->>F: Begin G including B's first commit
    B->>B: Resume on own thread, commit G+1
    F-->>B: COMMITTED for G
    alt B requested SYNC
        F-->>B: Flush G+1 and finish B's wait
        F-->>A: Return original target G
    else B committed asynchronously
        F-->>A: Return G
        F-->>B: COMMITTED for G+1 at next flush
    end
```

The hand-off trace runs a third cell while the lender's thread is
inside the borrowed task. Completing the lender's asynchronous commit
or giving the borrowed cell the Display must kick the thread and end
the lend. Only the commit wakes the lender.
[Paired hello measurements](measurements/sv-a4-schedule.md)

The RAM trace steps past the guarded boot block. The longest seeded
walk faults in every subsequent unit through the end of RAM at 511 GiB.
The host reserves sparse address ranges, and the test touches only a few
pages. The checks compare grants to the ABI's unit boundaries, bind each
extent to one incarnation and reconcile RAM and stack charges with shares
and promises. A refused first mapping can leave a reservation until exit
without granting or charging the unit. Mixed reboots can also place the
peer one fault from its first extra extent.
[Paired hello measurements](measurements/sv-a4-ram.md)

```mermaid
sequenceDiagram
    participant C as Cell in slot 1
    participant S as Bedrock core
    participant H as Model host
    C->>S: Fault past the first GiB
    S->>H: Reserve an extent and grant one unit
    C->>S: Map a page on a data stack
    S->>H: Alias the same backing
    Note over C,H: Slot 0 writes its own page at the same address
    C->>S: Exit
    S->>H: Reap grants and release the extent
    Note over C,H: Slot 1 reads zero on reuse, slot 0 keeps its data
```

**A5. What runs when.** One harness turns a byte string into ops on the
core over the model host. The fuzz and verification tools are optional
locally. A Mac without Lean builds and boots Garden,
and a target that lacks its tool says so.

| Run | When | Needs |
|---|---|---|
| The invariant tests, `captest` and `ringtest`: fixed seeds, capabilities, ring, mailbox delivery, grants and interleaved operations under ASan and UBSan | in `gmake`, when a core file changed: they are regression tests, and Bedrock is not linked unless they pass | nothing new |
| `gmake fuzz`: the ring test's harness under libFuzzer, for `FUZZ_SECONDS`, 300 unless given. [Recipes](running.md#tests-by-subsystem) | on occasion | Homebrew LLVM, which the build has (`libclang_rt.fuzzer_osx.a`) |
| `gmake conform` compares the core's clone rights decisions with Lean on the ring streams | in [CI](../.github/workflows/conform.yml) when the ring test's inputs, model, toolchain pin or build rules change | Lean |
| `gmake prove` checks the theorems about the Lean model | on occasion, and when the model changes | Lean |

The [first rule](../bedrock/spec/Clone.lean) begins after argument and handle
validation and ends before reservation. On each call the test host records
the object kind, held rights, full 64-bit request and the core's decision.
Lean compares its own decision for those inputs. For example, a Space with
READ and DUPLICATE can grant SNAPSHOT and DUPLICATE. The child can clone
SNAPSHOT again but cannot recover READ. The proofs cover attenuation and
transitivity for every input of those widths.
[Run the checks](running.md#bedrock-conformance-and-proofs) · [Paired hello measurements](measurements/sv-a5-clone.md)

```mermaid
flowchart LR
    S[Seed or replay file] --> R[Existing ring harness]
    R --> C[Core clone decision]
    C -->|Kind, held rights, request| L[Lean rule]
    C -->|Actual answer| M[Compare]
    L -->|Expected answer| M
    L --> P[Prove limits on granted rights]
```

The model takes the source rights from the trace. It does not yet model
lookup, room, installation, the resulting handle or the rest of the
operation stream. Those state transitions remain for A6.

**A6. The specification in Lean.** Model the core state and one
transition per op using the implementation's integer widths. A hand-written
model can precede C1. Generating a model depends on the port decision.
It then grows a part for each of A1 to A4. It is kept in the tree,
under `bedrock/spec/`, with its toolchain pinned beside it.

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
  Bedrock no longer follows. CI compares the decisions reached by the
  32 fixed seeds. Review changes to the rule against the model even when
  those streams find no difference.

Lean, and not a bounded checker of the C, because the core's C is to be
replaced by G and a proof about the rules outlives the language they are
written in. The class of error a C checker finds is what ASan and UBSan
find under the fuzzer until then.

**A7. The documents.** docs/project.md decision 9 becomes true as
written, section 6 gets this work as an item, and docs/running.md gets
the recipes.

A0 through A4 and the C0 trial are complete. A5 runs the first A6 rule.
The optional Lean emitter (C1) depends on a decision to port the core.

## Track B: what leaves Bedrock

Something leaves when a cell's bytes reach it, when it is policy or a
format and not the mechanism of isolation, and when the move's cost has
been measured. What no cell's bytes reach (the mounts, the command line,
the cells' limit) only has to stay out of the core's list of files, and
needs no executable of its own in front of Bedrock.

A message between two cells costs about 50 µs for a request and its
reply (docs/measurements/el0-cells.md). That is the unit every move
below is priced in.

**B1. Starter-supplied data (implemented).** Init chooses the heap,
default store and descendant key on the boot, cache and recovery paths.
It opens the two data labels with its Instance handle and passes Space
handles to a root's `CELL_SPAWN`. A label controls what the inspector displays.
The granted Spaces determine what data the child can access.

```mermaid
sequenceDiagram
    participant I as init
    participant S as Bedrock
    participant C as new cell
    I->>I: Choose data labels and derive spawn key
    I->>S: SPACE_OPEN with Instance, heap label, HEAP
    S->>S: Derive ID with the heap salt
    S-->>I: Heap handle
    I->>S: SPACE_OPEN with Instance, store label, DEFAULT_STORE
    S->>S: Derive ID with the store salt
    S-->>I: Store handle
    I->>S: CELL_SPAWN with the Instance, both Space handles and optional blob Memory in its struct
    S->>C: Move the Spaces and give the child READ on its blob Memory
    S-->>I: Cell handle, slot and incarnation
```

`struct sys_cell_spawn` is 448 bytes. Word `b` carries that size and
its `assets` field the optional blob Memory handle. The starter must
hold the sole capability, with READ and DUPLICATE and no writers. Admission
checks the target slot’s budget. A successful start transfers the memory
charge to that slot and grants the child READ. The image's blob catalog is
the exception: any READ handle to it serves and no slot is charged. Failed starts preserve the grants. Bare development runs still use bootstrap selection.
Same-binary and program spawns resolve their heap and named table locally.
The [G root milestone](source_plan.md#g4-the-root-function-in-the-language) can reuse init's common start path. [Start and spawn contract](mailbox.md#6-cell_fork-and-the-cell-object) · [ABI](../cell/sys.h)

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

**B2. Clipboard device framing.** The clipboard cell serves desktop
clients. Bedrock still frames device traffic and checks each
session's rights. The proposed split leaves the port in Bedrock.
[Clipboard authority and protocol](clipboard.md)

**B3. Test facilities.** The frame dump (`png.c` and the hashes in
`display.c`) can be a cell that reads frames through `INSTANCE_INSPECT`, which
`inspect_display` already serves. An input script in G can wait for the next event
time with `select` and `until`, as the QUIC dispatcher does for its next
deadline. The UDP Channel carries datagrams, path errors and route discovery.

**B4. Store placement.** Keep the `bedrock/store.h` interface exercised by A4.
Three constraints govern a later placement trial.

- Bedrock reads the boot space out of the store to find init, before any
  cell runs.
- Serving storage from a cell adds a message round trip to a block load
  and to a commit. [First-access measurements](measurements/el0-cells.md)
- The existing store model exercises crash recovery. [Model test](../lib/test/ostore_test.c)

The trial must establish whether a read-only core is enough for Bedrock to boot a root, what a commit and a
first access cost through a cell, and what Bedrock must still check of what
the store cell says.

**B5. The small devices stay.** The ports, UDP, time, input, the
display's tick and the GPU ring's setup each require host calls available
only to Bedrock. The count by device is available from `gmake bedrock-reachable`.

## Track C: the core in G

G is where Bedrock is to end up (docs/project.md section 7), and
docs/lang_plan.md section 5 leaves the rewrite as a decision of its own.
This track says what the language lacks for it and how track A prepares
it. C0 is complete. Starting a production port remains an open decision.

What G already gives the core: no recursion and no function pointers,
which Tier A asks for; checked arithmetic and no unchecked mode; and
`load` and `decode`, which copy a value out of bytes and then judge the
copy, the way a cell's bytes have to be read.

What is missing:

- **A target that is not a cell.** G compiles against the cell runtime.
  Its data stacks are backed by Bedrock through faults, and in Bedrock there
  is only the host below.
- **Raw code.** `raw fn`, `asm` and `at` are parsed and refused with
  `E031` (docs/lang_plan.md A9). The shell needs them, and the host's
  calls with them.
- **A call from C into G.** There is none, by a decision
  (docs/m7.md 10, decision 4). A C shell cannot call a G core, so the
  core in G would be the program and the shell its runtime, with
  `bedrock/host.h` as the builtins of that target.
- **Threads.** A G program is one single-threaded cell. Bedrock runs a
  thread for each cell under one lock.
- **A failed check traps.** In Bedrock a trap ends the instance, so "no
  bytes of a cell reach a trap" has to be shown, not assumed.

How track A serves the port: the core is the part with no host call and
no thread of its own, so it is the part G can hold first. The Lean model
and the op streams do not know which language the core is in. A G core
is accepted when it answers the streams as the C core and the model do.

### C0. A trial of the capability table in G

The trial matched the C harness on 4,096 operation results. Its hand-written
Lean model checked rights and slot counts for the fixed table. Queued
capabilities, general trap freedom and equivalence with emitted C remain
open. If the core port goes ahead, C1 can begin with the fixed-array,
bounded-loop subset exercised here. The model must return the updated
borrowed table on a same-table move and distinguish traps from refusals.
[Trial limits and reproduction](historical/sv-capability-trial.md) · [Paired timings](measurements/sv-c0-cap-pair.md)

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

[G4](source_plan.md#g4-the-root-function-in-the-language) replaces
`apps/init.c` with a trusted first cell and ordinary G programs.
G already has child spawn and [Instance inspection](../src/std/instance.g).
Expose independent start, stop by incarnation and halt as their authorized
callers move to G. Keep desktop choices in the desktop.

Once C1 covers the G starter, check its grant policy. Reopening a data
label must return the same spaces, and distinct labels must receive
distinct spaces. A [child name chain](system.md#two-ways-to-start-a-program)
must remain distinct from a label with the same printed name.

## Decisions

- Track A first.
- The fuzz and verification targets run on occasion. Their tools are optional.
- The invariant test runs in `gmake` and gates Bedrock's link.
- G is the destination, for Bedrock and for init.
- B1: the starter decides which data a cell gets. Init implements B1 in `apps/init.c`.
  G4 moves this policy to the G starter. C2 checks it.

Open:

1. **Lean for the rules, and no checker of today's C.** Recommended, and
   what this plan assumes. C0 tried a bounded checker on the C emitted
   by the G compiler.
2. **Maintaining the Lean model in the tree.** The first rule is in
   `bedrock/spec/`. Playbit's practice elsewhere is a proof made on demand
   and kept out of the repository.
3. **Where the occasional runs happen.** A nightly run on the test Mac is the
   obvious place for the fuzzer, with the corpus kept under `_build/`.
4. **Its place in docs/project.md section 6**, and its name.

## Not in this plan

- Linux stays trusted, and it is far larger than Bedrock.
- A proof that the code is the model. Conformance runs and review stand
  in for it. Named debt: a difference no stream reaches is not found.
- The lock, the futex wakes and the threads. The model is sequential but
  for the begin and end pairs of A4. Named debt: a race in the shell is
  outside every check here, and the cure is a checker that runs threads.
- The port of Bedrock to G beyond C0's trial, and the shell in any form.
- Bedrock inside the Linux kernel. A doorbell is a seccomp-notified call
  today, a switch on one CPU, and would be a trap there. Against it: Linux's interfaces
  inside the kernel change with every release where its system calls do
  not, and Bedrock runs on two kernels with the Pi's to come; code there is
  GPL-2.0-only, as `linux/task-map.inc` is; a fault in the shell would
  be the kernel's;
  and on seL4 the supervisor is a server outside the kernel. Garden's
  way so far is a small mechanism in the kernel where a measurement
  shows the boundary to be the cost, which `linux/task-map.inc` is, 118
  lines. The core has no host call, so only the shell would ever move,
  and the question can wait for a measurement that asks it.
