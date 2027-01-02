# Many cores with cells

A G program uses more than one core by starting more cells. This plan
makes that cheap enough to be the only answer: one spelling for the three
things a program can start, fast messages between running cells, and large
data that crosses without a copy. Threads inside a cell were designed and
set aside on 2026-12-04, because a thread could do no I/O and its fault
would end the whole cell.

**Decided** marks design choices. **Guess** marks claims that still
need checking against code or a measurement.

[G specification, section 4](lang.md#4-concurrency-coroutines-in-a-cell-cells-across-cores) ·
[Mailbox protocol](mailbox.md) · [Concurrency in a cell](concurrency.md)

## 1) Where G stands

A round trip between two coroutines in one cell took 19.4 ns on the
M5 Max. Forcing both Channels through Bedrock in that same cell took
4.72 µs. The latter needed four exits per round trip. In separate
cells, the runtime can often combine a send with the next receive and
wait. [Placement experiment](measurements/channel-placement.md) ·
[Current two-cell measurements](measurements/current/g-ping.md)

For historical context, the December 4 prototype on a loaded Mac17,7
with Linux 7.3.3 took 271–434 ns per round trip on a shared ring with
both cells running and 85–158 µs with the peer asleep. Spawn to
`CELL_READY` took 753 µs at the median of 28 starts. These numbers
predate the current doorbell. Remeasure before using them to size jobs.

| Work | Next step |
|---|---|
| Many idle readers | [Measure receiver scheduling](#receiver-scheduling). |
| Many small jobs for workers | Reassess the benefit of a shared ring (C1). |
| Loops over shared pixels, samples or an index | C2a supports typed indexing. Vectorizing a mapped loop still needs proof of exclusive access (C2b). |

## 2) One word to start things: `spawn coro`, `spawn cell`, `spawn prog`

G has three ways to start something. Step **C0** (done) gave each its own
kind word after `spawn` and removed `go`: the forms, their errors and how
`spawn prog` tells a program's main from a `prog T` value are in
[the specification](lang.md#coroutines), section 4. Still to run for it:
`tools/primer-bench`, which must solve no fewer than its 130 of 130, since
agents know `go` from Go.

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

| | `spawn coro f args` | `spawn cell f args` | `spawn prog f "name" value in shared` |
|---|---|---|---|
| Starts | a coroutine in this cell | a cell of this program at `f` | a cell of another program at its main |
| Gives | `task T` | `opt cell` | `opt cell` |
| Runs | when this coroutine waits, on this cell's core | on its own, on any core | on its own, on any core |
| Globals | the same ones | its own, from their initializers | its own |
| Memory | shared | none shared, but a Memory object both hold | none shared, but a Memory object both hold |
| Arguments | values and moved handles | fixed-size message values and moved handles | zero or one transferable value |
| Its failure | ends this cell | ends that cell | ends that cell |
| Kept apart by | nothing | the language | Bedrock and the Linux kernel |
| Suspends the caller | no | until the child has started | until the child has started |

**G4 target.** [Program capabilities](system.md#program-capabilities-in-g)
use the same `spawn prog` operation. Dropping a prepared target releases
its hold. Dropping a returned `cell` stops that execution. Preserve the
[existing rules](lang.md#cells) for names, `in shared` bindings and refusal.

### 2.1 What `spawn cell` promises

The promise below is what a program may rely on. It is written so that
Bedrock can later run a `spawn cell` child inside its spawner's
address space, on a thread of its own, without any program changing.

1. **Its own globals.** They start from their initializers, never from
   the spawner's current values.
2. **Its own handles.** It holds what it was passed and what it makes.
   Nothing in G lets it name a handle of its spawner.
3. **Its own coroutines, channels and data stacks,** each with the
   [per-cell limits](lang.md#channels) (128 frames, 152 channels, 64 stacks).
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

**Decided 2026-12-04 (was Q2):** point 8 stands. A `spawn cell` child is
kept apart by the language only. This changes no code and no other
document now. AGENTS.md and [the project design](project.md) define a cell
as an isolated single-threaded process, and that stays true until someone
builds 2.2, in a change of its own.

Two rules follow, both already true and now stated:

- A program cannot observe an address, a process identity or which core
  it runs on. (`at address` is refused with E031.)
- `spawn cell` arguments stay under the cross-cell message rules. A borrow
  never crosses, even where an implementation could allow it.

### 2.2 What a thread behind `spawn cell` would take

Not planned. Recorded so that the promise above can be checked against it.

- **Bedrock.** A cell that shares its spawner's address space but has
  its own Cell object, capability table, ring and slot, so that points 2,
  5 and 6 hold unchanged. Its RAM, stacks and window sit at other addresses
  in the same space.
- **Compiler.** Globals and runtime state reached through a per-instance
  base in place of fixed addresses. Checked: clang emits local-exec TLS for
  the cell target, one `mrs TPIDR_EL0` per function.
- **Linux.** A task that shares the address space and can be stopped and
  ended alone. **Guess:** `clone` with `CLONE_VM` and without
  `CLONE_THREAD` gives that under the cell's seccomp filter and the mapping hook.
- **Elsewhere.** **Guess, from the seL4 manual as I remember it:** a seL4
  thread takes its capability space and its address space separately, so
  "own handles, shared address space" exists there as it stands.

What it would save is small as far as I can tell. Bedrock maps a frozen
binary's code and constants into every cell of it from one copy, its
Memory object, and copies only the rest (cell/sys.h, `SYS_BINARY_SHARED`;
[measured](measurements/shared-binary-text.md)). Globals, runtime state
and stacks are per instance either way. **Guess:** what is left to save
is page tables, well under 1 MiB a cell. Memory per idle worker cell is
not measured. That measurement comes before any of this work.

### 2.3 Retire global exit reporting

**Decided.** A renderer can run thousands of jobs while the desktop
and debugger are asleep. Each result belongs to the [owning Cell](concurrency.md#cell-completion-and-observation).
Bedrock can reuse a worker slot as soon as local teardown finishes.
No observer has to acknowledge an exit. There is no instance-wide
ordering between independent results.

[Publication after release](mailbox.md#6-cell_fork-and-the-cell-object)
and [offline churn](measurements/g4-worker-churn.md) already work.
Keep [queue and transfer tests](../bedrock/test/ring_test.c) and
[writer exclusion after release](../tests/start/admission.c).
Today [managed boots](m6.md#5-cells-at-run-time) still retain slots when
the boot queue fills. [Raw replication](kvr.md#progress-without-cell-exits)
and the gateway run independently. Init drains the reports without
forwarding them. The remaining boot fixtures still use the stream.

| Work | What replaces the report | What goes away |
|---|---|---|
| [G4 supervision](source_plan.md#supervise-each-launch-once) | Implemented. Init consumes ENDED by handle. The G root supervises Home. | Slot-based start chains and duplicate display supervision |
| [Watched launches](m6.md#targeted-completion-and-live-inspection) | Implemented. Return one result to the requester of an accepted START. | Broadcast, fan-out and early-exit caches |
| [Live inspection](m6.md#observing-the-live-cell-list) | Implemented. Refresh a visible list on coalesced change. Retire Home and Source links on closure or replacement. | Gateway dependence on every exit to refresh Home and disconnect peers |

[Display contention](../tests/desktop/contention.c) observes the original
display owner through armed CELLS inspection.

**Final deletion.** Convert boot fixtures including [slot reuse](../tests/incarnation.c)
and [start failure](../tests/start/init.c).
Remove `SYS_BOOT_EXITED`, its flags, the global dispatcher and the
[list of undelivered exits](../bedrock/main.c) with its checks and counters. Remove
`exit_owed`, `exit_next` and the long-lived done state. Keep a transient
teardown state as needed. Remove the exit reservation even if
[program requests](source_plan.md#retiring-the-executable-catalog)
still share the reader. Keep ordinary queue bounds and closure checks.

Remove the exit work from `bedrock_queue_left`. Today it also feeds
[test boot binaries](../bedrock/main.c) after WORDS. Exercise
more grants than fit at once and discard mid-stream. Preserve ordered
delivery and release of unsent holds. Delete the hook itself once that
last use moves. Keep fault records, first-cell recovery, deadlock and
last-cell behavior, diagnostics and writer exclusion.

**Acceptance.** Repeat the [worker test](../tests/bootstrap.py) with management absent, draining
and deliberately stalled. Use already prepared children. Retain the
first Cell across thousands of jobs, then collect its exact result once.
Fill the owner's completion queue separately. Compare throughput, peak
occupied execution slots and memory, ordinary Channel traffic and Hello.
No job waits for management to read. A supervisor can still exhaust its
own budget for retained objects.

### 2.4 Completing a test group

**D0 decision, pending implementation.** Expose the existing
`SYS_CELL_GROUP` as one scoped launch choice in G. Keep the owning
Cell and its move, wait, select and drop rules. Only a scoped launch
waits for the whole share. Ordinary children can outlive their parent.

Today [init](../apps/init.c) uses groups for headless previews.
[Bedrock](../bedrock/cell.c) requests stops when the root ends and
publishes the root's own result. [A supervisor could still see eight
live descendants immediately afterwards](measurements/test-groups.md).
For [tests](system.md#judging-a-test), use the following order.

```mermaid
sequenceDiagram
  participant S as G supervisor
  participant B as Bedrock
  participant T as actors
  participant W as Workers
  S->>B: Scoped launch on a fresh share
  B-->>S: Owning Cell
  B->>T: Run
  T->>W: Three jobs
  W-->>T: Results sum to 60
  W->>B: One worker faults after sending
  B-->>T: Fault on that worker's Cell
  T->>B: Root ends
  B->>B: Close admission and save root code
  B->>W: Stop remaining members
  B->>B: Finish every member's local teardown
  B-->>S: One private result with root code and abnormal count 1
```

1. Charge each admitted member to the root's share. Serialize admission
   with closure so a racing start either joins or fails cleanly. Include
   grandchildren even when they own their own Cell. Give tests private
   channels and writable resources. Keep Instance administration and
   independent launches outside the test.
2. At each descendant's final outcome, count a fault or positive exit
   exactly once. Exclude the root, success and `SYS_EXIT_STOPPED`.
   Preserve an earlier failure through cleanup. Keep one bounded total.
   Signal overflow as incomplete, never wrap or accept a saturated match.
   Each direct owner still gets its own child's exact result.
3. When the root ends, preserve its exact exit separately, close the
   share to starts and retain the bounded `group_stop` walk. Recycle
   execution slots independently of the observer. Keep one non-owning
   reference from the share to the original Cell object across transfers
   and slot reuse. Clear it on abandonment or publication. Dropping the
   last owner still stops the group. At a deadline request a stop and
   retain the handle through cleanup.
4. Publish once after the last local teardown, including VM, capability
   and RAM release. Wake the owner before checking for deadlock. Use
   the existing notification and take path for both fields together.
   A full queue, a move or a late wait must preserve the unconsumed
   result. Neither the slot nor cleanup waits for collection.

[The live count](../bedrock/main.c) falls at `CELL_DONE`, before
capability release. Prefer checking `share.cells` **after** RAM discard
in `cell_ended` only if every path from the decrement through discard
excludes unlocking, reentrant publication and premature share reuse.
Prove this for nested cleanup and failed starts too. Otherwise count
pending teardowns separately, adding a member only on successful
admission. Keep the scheduler free to release the lock during VM reap
while the member still counts as live.

A queued gift can remain usable. Observe [loan returns](concurrency.md#cell-completion-and-observation)
and revoke temporary grants separately. Waiting for every byte on the
share would hang on escaped resources.

**Acceptance.** Run two groups together. Race cancellation against
admission, lose a supervisor, transfer a handle with a full queue, reuse
the original slot before a late take and reject a second take. Check
writer release, delegated memory, counter overflow, timeout followed by
a clean run and the [failure controls](measurements/test-groups.md).
Measure Hello, time through teardown, occupied slots and retained bytes
with slow and absent owners. Preserve ordinary completion.

Delete the batch prototype's instance sweep and slot-log estimates.
Keep inspection for debugging. Omit the prototypes' separate peek,
start count and per-kind counters. No new group handle, per-exit history,
second consumer or dependency on `SYS_BOOT_EXITED`.

## Capacity inside one cell

**Decided for native G, M14 (A6/A6b).** Opening another project in Home
should cost the resources that project uses. A pair of coroutines passing
an integer should do the same work with a thousand unrelated readers
as with none, including after those readers go away.

Today the [native scheduler](../lang/native/coro.c) holds its records to
the [current limits](lang.md#channels). A higher Channel limit can cost
stack space in *every* coroutine. Dropping the last reader can drop a queued
reader, which drops its own messages. Dropping a finished task can do the
same through its result. The [stack check](../tools/native-stack.py) uses
both counts to bound this recursion. A temporary increase to keep
[Home running](https://github.com/playbit/garden/pull/1101) must still fit
that proof.

Keep the G operations, [placement](#3-channel-placement), ownership and
failure rules. Allocate records against the cell's memory budget. A real
allocation failure ends that cell with a diagnostic. Never wait for memory
that the caller might have to release. Services that accept outside work
still need admission control.

### Four changes

1. **Release owned values iteratively.** Mark the last reader closed
   immediately. Use the retiring Channel or completed task itself to link
   pending cleanup. Drain before another coroutine runs, without allocating
   or recursing down the ownership chain. Keep a cursor in the owner where
   release order matters. Release each value once, including unread grants.
   A writer may still own the Channel. A canceled task can still owe a
   completion. Recycle only after all such obligations end. Remove both
   count-based recursion allowances and [prove the new reserve](native_compiler_plan.md#4-account-for-coroutine-memory)
   before removing either limit.
2. **Keep offers with the operation.** A plain send or receive needs one.
   A `select` needs space for its own cases in a frame live through the
   wait, retry and final transfer or discard. Remove the per-task array
   sized by the maximum number of function parameters. Evaluate once,
   skip disabled send values and register only enabled cases that wait.
3. **Register waits at the resource.** Keep the runnable FIFO. Link pending
   sends and receives in arrival order at their Channel, separately from
   buffered values. Keep deadlines ordered among active timers and route
   [external completions](lang_plan.md#completion-dispatch) to their waits.
   Delete global matching and unlink searches. A diagnostic can still
   enumerate live records.
4. **Delete the native counts.** Task and Channel records are in
   [tables that grow](../lang/native/table.h), with saved deliveries and
   selected values in their owners. After 1–3, delete the native frame and
   Channel count constants and the scratch arrays of their size. Keep the
   proven bounds until then.

A cell keeps the pages of its records for reuse. Measure both live storage
and retained peaks. Returning whole pages, replacing the two buffer arenas
and changing [variable-size data stacks](stacks.md) are separate decisions.

### One wait, one outcome

Suppose task 7 waits for a local message on A, a Bedrock delivery on B or
a deadline. A sender gives it 41. The match commits before the task runs.

```mermaid
flowchart LR
    W["Task 7, one select"] -->|receive| A["A reader FIFO"]
    W -->|receive| B["B reader FIFO"]
    W -->|until| T["Deadlines"]
    A -->|41| C["Commit A once"]
    C -->|unlink| B
    C -->|remove| T
    C -->|after unlinking all cases| R["Runnable, holding 41"]
```

If B lost its last waiter, withdraw unused demand. If Bedrock already
posted a message, preserve it and its grants for the reader under the
[receive contract](concurrency.md#receiving-on-a-channel). A wake for
room only retries the original offers in source order. It cannot commit
a loser. Cancellation of an ordinary operation can withdraw it. Canceling
a task leaves a pending `select` intact. Preserve closure, repeated cases
on one endpoint, equal-deadline slot order and deterministic replay.

Update external demand as waiters join and leave. Retire lost demand
before assigning it to the oldest eligible waiter. Keep current alias,
prefetch and reply rules until [independent readers](#independent-readers)
land. Replace the per-turn reconstruction in `pulls` and its historical
high-water scan with work on changed readers. Bound submission batches
by available ring space, settle results before slot reuse and leave room
for waiting and reading the clock. Never sleep with runnable work or
report deadlock while an external completion can make progress.

### Acceptance

- Run [nested drops](../tests/compiler/nested_drop.g) and chains mixing
  queued endpoints and task results beside a parked task. Check one
  release per owner, stale handles, delayed completion, reuse and real
  exhaustion. Include [cancellation](../src/tests/channel_cancel.g),
  simultaneous readiness, moves, a full ring and late deliveries.
- Hold 1,000 simple coroutines and over 255 unbuffered Channels at once.
  Compare [local](measurements/current/g-ping-pong.md) and
  [two-cell](measurements/current/g-ping.md) exchanges alone, with 1,000
  unrelated idle Channels, with 1,000 unrelated waits and after closing
  a peak of 10,000 Channels. Count records visited, bytes, doorbells and
  latency. Check many waiters on one Channel and large choices separately.
  Repeat [Hello](measurements/current/hello.md) as the control.
- Reopen Home with saved settings, eight projects, six drawings, review
  and a run. Exercise [ten filesystem sessions](file_system_plan.md#sessions-and-data-stacks)
  with a linked peer and [QUIC admission](quic.md#stream-capacity) separately.
  Report the first remaining resource exhausted in each workload.

## 3) Channel placement

**Implemented 2026-12-14.** Keep `channel T`,
`wchan T`, `rchan T` and the operations on them. Choose the queue once,
at construction. [Lifetime rule](concurrency.md#channel-placement) ·
[Channel contract](lang.md#channels-across-cells)

For example, suppose a G launcher puts two
messages containing other endpoints on Home's Channel before it starts
Home. The compiler can see where the reader goes. Both messages go
straight to the final queue. Starting Home transfers only the reader.

```mermaid
sequenceDiagram
    participant L as Launcher
    participant B as Bedrock
    participant H as Home
    L->>B: Create Home Channel, depth 2
    L->>B: Boot with control and ready ends
    L->>B: Boot with request and reply ends
    L->>B: Spawn Home with reader
    B->>H: Reader for the same FIFO
    H->>B: Receive twice
    B->>H: Control and ready, then request and reply
```

### Receiver scheduling

Measure whether scheduling only receivers with outstanding pulls helps
a cell with many idle handles. Keep this independent of
[the delivery rule](mailbox.md#explicit-demand).

### Compiler and runtime

The [placement pass](../lang/placement.c) runs during the typed
[ownership walk](../lang/roots.c) for each compiled program. It joins
the two ends and places that can refer to the same endpoint, including
clones, globals, arguments, return values, coroutine results and select
bindings. Calls share their callee's parameters. Array indices, tuple
members and variants share a decision. Reads and writes of a record
field meet through the same enclosing value and field declaration.
Repeat until joining enclosing values no longer joins more fields.

A cell or program spawn, raw gift, imported end or unknown boundary
requires Bedrock. A message connects the carrier to all endpoints it
might contain, recursively through the **types and uses in the program**.
A Bedrock carrier must be able to transfer those ends. In the other
direction, a carrier of imported ends may need Bedrock to check rights.
For example, a filesystem worker can use a local provider or a provider
in another cell. The shared constructors in
[putobject](../src/sys/fs/shared.g) must work for both.

### Admission before lowering

A loan or a message layout with opaque capabilities such as Memory,
Display or Cell requires Bedrock rights checks. Buffered carriers of
endpoints take the conservative path too. The local arena might lack
room for the entire buffer when the pair is created. All endpoints it
can carry must already work with Bedrock in that case. Private
rendezvous can pass private endpoints directly.

The analysis bounds its tables and field passes. Hitting a limit
requests Bedrock for all transferable sites in that program.
[Construction](../lang/crt.c) always keeps local-only layouts and depths
in the cell, including WGPU events and optional bytes. Otherwise it
reserves the entire direct buffer or creates the Bedrock pair and
counts its reader before returning. All later operations use that
queue, including after a transfer.

[Experiment](measurements/channel-escape.md) ·
[Admission](measurements/channel-admission.md) ·
[Fixed placement measurements](measurements/channel-fixed.md) ·
[Compiler regression](../lang/test/build_placement.g) ·
[Private queues](../src/tests/channel_private.g) ·
[Prefilled boot](../src/tests/channel_boot.g) ·
[Transfer-only writer](../src/tests/channel_promotion.g)

### Independent readers

**B2 after [explicit demand](mailbox.md#explicit-demand).** Implement
[reader ownership](concurrency.md#reader-ownership) without asking G
whether two handles name the same queue. Keep ordinary `clone`, the
public Channel operations and the existing local fast path. Use the
counted implementation as the baseline. Test these changes separately.

1. **Independent pulls.** Try one credit count per active RECV slot
   and one list of requesting slots per cell and endpoint. Choose the
   cell in the existing rotation, then serve a requesting slot fairly.
   Unlink it at zero demand or departure. Poll behind earlier demand.
   Keep the sole device reader check where future prefetch needs it.
2. **Delete G coordination in the same prototype.** Remove receiver
   identity discovery, sticky alias flags, shared waiter counts, retry
   scans, substitution on departure and rewriting of completion events.
   Keep accepted values with their reader. Remove alias checks on fused
   waits only after proving progress when a reader moves.

The prototype replaces the shared 16-credit ceiling with up to 16 per
handle. Queue depth and completion queue (CQ) size stay fixed. More
demand can still accept more rendezvous sends and retain more values
and grants locally. Bound and measure that storage. Try one CLOSED per
handle with demand left at drain. Continue as CQ space returns, without
allocating a backlog of notices or walking every holder under the lock.

Use the [ring model](bedrock_plan.md#track-a-the-core-under-test),
[cancellation](../src/tests/channel_cancel.g) and [Mailbox grants](../src/tests/mail_grants.g).
Race cancellation before and after posting, including a losing `select`,
different decoders, a reused slot and a moved reader whose peer must
send before replying. Exercise 16 waiting clones plus a second handle,
more closing handles than CQ slots, and many handles competing against
one in another cell. Check one delivery or release per grant, independent
progress, FIFO and no idle demand.

Compare one reader first, then many active and idle readers. Record
slot and receiver bytes, peak retained storage, worst work under the
lock, generated code size, doorbells and paired Hello, ping-pong and
streaming results. Keep the mechanism only if total complexity falls
and the common path, fairness and resource bounds hold.

### One object per FIFO

**Independent B2 experiment.** Model a one-way Channel with one
object, one queue and counts of SEND and RECV holders, including
in-flight grants. Last writer lets readers drain. Last reader discards
queued values, releases grants and ends pending sends. Reclaim after
both sides leave. Compare a request stream and an independent event
stream with a native duplex connection.

```mermaid
flowchart LR
    CW["Caller writer"] --> R["Request FIFO · depth 16"] --> SR["Service reader"]
    SW["Service writer"] --> E["Event FIFO · depth 4"] --> CR["Caller reader"]
```

Measure which peer lookups, lifetime rules and forwarding exceptions
disappear. Count objects, handles per cell and attachments per message
for boot, devices, lending and a real service. A duplex grant may need
two attachment slots. Check rights, transfer-only grants, close in each
direction and the cost of partial failure. The [pool](mailbox.md#pooled-records-and-progress)
already reserves records only for usable directions. Report metadata
and payload reservations separately. Keep the paired ABI until those
callers and budgets justify a replacement.

### C1 after fixed placement

Reconsider a shared queue only after measuring the remaining cost
between cells. A third holder must be able to join without retiring
a ring or moving queued values. Preserve the G interface and treat
each peer as untrusted. The original performance goal remains a round
trip under 1 µs between running cells on a quiet machine, with no loss
when a peer sleeps and no regression in `tests/hello`.

## 4) Step C2: typed views of a Memory object

**Decided 2026-12-09 (was Q4).** Write `map T m` for typed access and
`map m` for bytes.

**C2a.** [Typed mappings](lang.md#typed-mappings) use ordinary views,
slices and borrows. A writer can use
`map u32 m` and a worker holding a READ clone can use `map slice u32 m`.
The compiler captures each numeric read once. A composite copy can mix
writes. [Tile measurements](measurements/typed-memory.md) compare a
mapped pixel loop with byte offsets and a private array.

```mermaid
flowchart LR
    M["4,096-byte Memory"] -->|writer| V["map u32 m<br/>1,024 pixels"]
    M -->|READ clone| S["map slice u32 reader<br/>1,024 pixels"]
    S -->|"pixels[7]"| T["one local u32"]
    T --> C["bounds check"]
    T --> U["index used after check"]
```

**C2b** needs proof of exclusive access before using private-buffer
code for a mapping. Revoking the lender's window alone leaves existing
clones able to read. C3 by itself does not give that proof.

## 5) Step C3: lend memory for the length of a call

**C3 is built.** [Lending Memory and Display](lang.md#lending-memory-and-display) describes
`send tx Job { pixels: lend m, lo, hi }`, `await m` and failure.
[Measurements](measurements/memory-lending.md) compare lending, moving
the handle back and copying through long-lived mappings. The worker
uses ordinary typed views. A result travels in a separate message.

## 6) Order

The [global exit transition](#23-retire-global-exit-reporting) can
proceed alongside Channel placement. Each consumer has its own test.

```mermaid
flowchart LR
  C["Cell completion after release"] --> G["G4 owns each launch"]
  C --> A["Targeted launch results"]
  A --> B["Remove gateway exit forwarding"]
  I["Live inspection and link closure"] --> B
  D["Delete global exit reporting"]
  G --> D
  B --> D
```

For Channel placement and shared Memory, follow this order.

```mermaid
flowchart LR
    M["Same-cell measurements"] --> P["Fixed Channel placement"]
    M --> B["Measure pooled I/O storage"]
    P --> R["Explicit receive demand"]
    R --> I["Independent readers"]
    R --> O["Study one object per FIFO"]
    R --> G["Measure G dispatch and reduce native adapters"]
    P --> C1["Reassess C1"]
    C2a["C2a typed views"] --> C3["C3 lending"]
    C3 --> C2b["C2b fast views with proven exclusivity"]
```

[G adapters and dispatch](lang_plan.md#channel-boundaries) and
[buffer storage](mailbox.md#pooled-io-storage) can proceed independently.
Keep each change buildable and reviewable on its own.

## 7) Out of scope

- Threads that share globals or a scheduler inside one cell.
- Starting a cell as a copy of a running one. Every cell page is a shared
  mapping of one Bedrock file, so Linux has no copy-on-write to offer.
- Making `spawn` itself faster. Of its 753 µs, task creation is about 70
  and about 480 pass after Bedrock's part, not yet broken down.
  Long-lived workers make it a start-up cost.
- Function values. Wanted, separate work.
