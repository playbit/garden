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
[Current two-cell measurements](measurements/README.md)

For historical context, the December 4 prototype on a loaded Mac17,7
with Linux 7.3.3 took 271–434 ns per round trip on a shared ring with
both cells running and 85–158 µs with the peer asleep. Spawn to
`CELL_READY` took 753 µs at the median of 28 starts. These numbers
predate the current doorbell. Remeasure before using them to size jobs.

| Work | Next step |
|---|---|
| Many small jobs for workers | Fix Channel placement, then reassess the benefit of a shared ring (C1). |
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

| | `spawn coro f args` | `spawn cell f args` | `spawn prog f "name" end in shared` |
|---|---|---|---|
| Starts | a coroutine in this cell | a cell of this program at `f` | a cell of another program at its main |
| Gives | `task T` | `opt cell` | `opt cell` |
| Runs | when this coroutine waits, on this cell's core | on its own, on any core | on its own, on any core |
| Globals | the same ones | its own, from their initializers | its own |
| Memory | shared | none shared, but a Memory object both hold | none shared, but a Memory object both hold |
| Arguments | values and moved handles | fixed-size message values and moved handles | one channel end, typed by the target's `endpoint T` |
| Its failure | ends this cell | ends that cell | ends that cell |
| Kept apart by | nothing | the language | Bedrock and the Linux kernel |
| Suspends the caller | no | until the child has started | until the child has started |

Everything else stays as [the specification](lang.md#cells) has it: the
optional name word, `in shared` bindings, the naming rules, what `None`
means, and that dropping a `cell` stops it.

### 2.1 What `spawn cell` promises

The promise below is what a program may rely on. It is written so that
Bedrock can later run a `spawn cell` child inside its spawner's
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

**Target.** [Cell completion and observation](concurrency.md#cell-completion-and-observation)
lets a supervisor wait for its own child without involving init. Today
Bedrock also sends every exit in order to init. Init forwards them to
the gateway and uses selected exits to trigger replication scans. Keep
the current path until each consumer has a replacement.

1. **Make release observable through the Cell.** Check the ordering in
   [`cell_finish`](../bedrock/cell.c). It calls `cell_notify_ended`
   before releasing Spaces and capabilities. An owner on another core
   can read its completion queue while Bedrock holds the lock. Check
   both publication of `ENDED` and collection through `CELL_TAKE`,
   including across any unlock during teardown. Preserve the result if
   the handle moves between the two.
   Interleave stop, fault and exit with commit preparation, a full
   completion queue and a handle in transit. Reopen the child's named
   table immediately after await. Repeat with a queued conflicting grant
   and require refusal until it is released. Preserve startup failure
   information and one result even when an earlier holder got the notice.
2. **Exercise a system with no listener.** In [G4](source_plan.md#g4-the-root-function-in-the-language)
   close the initial reader after installing the offline catalog.
   Run thousands of workers with a bounded live set. Retain an early
   result past slot reuse. Check exact results, fault isolation, dropped
   handles, bounded memory and progress without the first cell reading
   exits. Keep serving program requests on managed boots.
3. **Move the consumers independently.** Let supervisors account for
   the children they start. Preserve client teardown before reusing a
   connection, vault grant retirement before regrant and first-frame
   acknowledgement before boot confirmation. Replace exit-triggered
   [replication scans](kvr.md#progress-without-cell-exits) and
   [agent broadcasts](m6.md#targeted-completion-and-live-inspection)
   separately. Keep the incarnation check on external controls.
4. **Remove the ordered stream.** Once all callers and fixtures have
   moved, delete `SYS_BOOT_EXITED`, the owed-exit list and counters,
   `exit_owed`, `exit_next`, `bedrock_queue_left` and the lifecycle
   reservation in the program request queue. Remove init's
   `pending_behind` chains once a new occupant can be wired without
   waiting for an old broadcast. Keep genuine pending resource requests.
   Delete obsolete protocol tests and constants with their last users.

Run the churn test again with the management reader open and deliberately
behind. Measure worker throughput, peak occupied slots and memory.
Retain fault records, deadlock and last-cell rules, the first cell's
restart policy and replicator writer exclusion. None requires a global
exit history.

## 3) Channel placement

**Decided 2026-12-14, implementation pending.** Keep `channel T`,
`wchan T`, `rchan T` and the operations on them. Choose the queue once,
at construction. [Lifetime rule](concurrency.md#channel-placement) ·
[Current promotion](lang.md#channels-across-cells)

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

### Compiler and runtime

1. Classify each construction site. Follow **both** ends through clones,
   calls and returns, coroutine arguments, globals, aggregates, queues and
   choices. Mark sites reaching a cell or program spawn, a raw gift or
   another export. A send with `lend` requires Bedrock even within one
   cell. Imported endpoints already have a home.
2. Propagate that requirement back through the values a Bedrock queue
   may carry, including nested endpoints, until the set stops growing.
   The same function can receive either kind of endpoint. Unknown uses of
   transferable endpoints take the Bedrock path from creation.
3. Lower a proven private Channel to direct operations only when the
   observable contract holds. Keep the existing support for values that
   must stay local, such as [WGPU events](../src/std/wgpu.g) and
   [optional bytes](../src/tests/select_recv.g). Establish their
   legality independently of optimization. A missed optimization must
   never turn a valid program into a compile error or a failed send.
4. For everything placed in Bedrock, create the endpoints at the declared
   depth and count the reader before the first operation. Transfer the
   endpoint by the ordinary holder rules. Delete promotion, the temporary
   probe Channel, recursive queue checks, replay of buffered and parked
   sends, and the select wait for a local queue to drain.

**First check.** The [compiler experiment](measurements/channel-escape.md)
found both Channels in `tests.ping_pong` private through `spawn coro`
and both in `tests.ping` exported at cell spawn. The
[prefilled boot test](../src/tests/channel_boot.g) preserves the example
above even when the desktop changes. Its five pairs all need Bedrock.

**Acceptance.** Compare forced Bedrock and direct execution where both
are legal. Check FIFO and declared depth, rendezvous, acceptance, close
after draining, cancellation, `select` with competing ready cases and
the disposal of losing values. Include clones through helpers, a nested
Channel inside a buffered message, a parked sender at spawn, a loan and
a receiver that exits. Exercise desktop startup and the gateway.

Resolve today's differences explicitly before switching the default.
A borrowed grant can move locally but cannot be delegated. A local
queue can hold its own reader. Bedrock limits depth to 16 and checks
payload size and attachments. Preserve the [cancellation rule](lang.md#handles)
for both placements.
The choice of code generation must never decide any of these outcomes.
Keep tests of rights, ownership and FIFO when retiring tests specific
to migration.

### Admission before lowering

**Proposed, pending a language decision.** Determine whether a pair can
cross from its message representation and declared depth, independently
of escape analysis. Keep local storage for the
[layouts and depths that require it](measurements/channel-escape.md#local-support).
Refuse an attempt to export such an endpoint at the boundary. A missed
optimization cannot make its creation fail. Keep the ordinary Channel
API for both kinds of storage. A pair confined by its layout or depth
cannot accept a fresh loan that requires Bedrock. Refuse a message
carrying such a confined endpoint on a transferable pair at the
original send, including when the carrier uses direct storage.

For a pair that can cross, apply the same admission rules even when
both ends stay here. These proposals change some currently successful
local sends. Settle them before replacing the expectations in
[`tests.lend`](../src/tests/lend.g).

| Decision | Proposed rule and consequence |
|---|---|
| Borrowed Memory | A fresh `lend` requires Bedrock. Refuse forwarding a borrowed grant on a transferable pair, even to a local reader. Return the grant once and retain `await m`. Keeping local forwarding on that same pair would require a way to guarantee confinement independent of the optimizer. |
| Cycles and copies | Refuse a pair's own reader at send. A distinct writer clone can go when its rights permit. A transfer-only endpoint moves once. An accepted send owns its transfer even if an earlier offer is still parked. A losing offer cannot consume that authority. Keep the [one-writer test](../src/tests/channel_promotion.g). |
| Size and attachments | Check the actual payload and present attachments at send. Refuse more than 4,000 bytes or more than eight present attachments as a terminal failure. An earlier valid message remains accepted. No later attempt to pass the endpoint can inspect or reject its backlog. |
| Depth | Each declared slot must accept one admissible message. A depth-one byte queue must accept the 2,052-byte web body. Today's local byte allowance can make that poll choose default. Use Bedrock from creation if direct storage cannot guarantee the declared capacity. Never clamp deeper private queues. |
| Selection | Check cases in source order. A terminal refusal selects the send with `false`. A full buffer or missing taker leaves it pending. Validate and dispose of moves once, with no ownership transfer by a losing case. Preserve the ordinary cancellation rule and the separate lifetime of asynchronous posts. |

Keep the [existing select rules](lang.md#channels). Prepare enabled
offers once and drop losing values. A retry reuses the same offers.
Dropping a task in a choice leaves it pending.

Start direct lowering with private pairs for which those checks and
storage are straightforward, such as a rendezvous of integers. Keep
rights-sensitive transfers on Bedrock until direct delivery has the
same ownership effects. Propagate that choice to all nested endpoints
before allocation. For shared filesystem provider code, the same
constructor can serve a local worker and an imported provider. If their
uses cannot be separated, choose Bedrock for the shared site.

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

**C3 is built.** [Lending Memory](lang.md#lending-memory) describes
`send tx Job { pixels: lend m, lo, hi }`, `await m` and failure.
[Measurements](measurements/memory-lending.md) compare lending, moving
the handle back and copying through long-lived mappings. The worker
uses ordinary typed views. A result travels in a separate message.

## 6) Order

The [global exit transition](#23-retire-global-exit-reporting) can
proceed alongside Channel placement. Each consumer has its own test.

```mermaid
flowchart LR
  C["Cell completion after release"] --> G["G4 supervision and worker churn"]
  C --> A["Targeted launch results"]
  S["Store discovery and retry"] --> D["Delete global exit reporting"]
  G --> D
  A --> D
```

For Channel placement and shared Memory, follow this order.

```mermaid
flowchart LR
    M["Same-cell measurements"] --> P["Fixed placement and removal of promotion"]
    M --> B["Measure pooled I/O storage"]
    P --> C1["Reassess C1"]
    C2a["C2a typed views"] --> C3["C3 lending"]
    C3 --> C2b["C2b fast views with proven exclusivity"]
```

[Buffer storage](mailbox.md#pooled-io-storage) can proceed independently.
Keep each change buildable and reviewable on its own.

## 7) Out of scope

- Threads that share globals or a scheduler inside one cell.
- Starting a cell as a copy of a running one. Every cell page is a shared
  mapping of one Bedrock file, so Linux has no copy-on-write to offer.
- Making `spawn` itself faster. Of its 753 µs, task creation is about 70
  and about 480 pass after Bedrock's part, not yet broken down.
  Long-lived workers make it a start-up cost.
- Function values. Wanted, separate work.
