# Concurrency, placement and movement

Status: design direction. The items marked **invariant** bind every
milestone from M1 on, because they are cheap to keep from the start and
expensive to retrofit.

## Summary

- Linux schedules one task per cell. Cells share Memory through capabilities
  and submit data-parallel work to the GPU.
- Paired instances replicate persistent data through KV sync. Each cell
  executes locally. Account-wide replication is planned.
- Placement, remote display, live migration and deterministic replay are
  design directions. A portable snapshot must cover the task, its grants,
  its pending messages and the exact revisions of its mapped objects.
- A Channel may join cells on two machines. It promises a program the
  same on one machine as across two (section 6.1).

## 1) Many cores

A cell is a single-threaded EL0 process. Linux schedules its task on a core, so
parallelism is many cells, the way it is many processes in Erlang or many
renderers in Chrome. Concurrency inside a cell is asynchronous: it reads
messages from its ring and never blocks on another cell.

Shared-memory parallelism exists without threads: an app spawns worker cells
and hands each a capability to the same Memory object. Those cells are threads
in every way that matters (same pages, ordinary atomics and barriers on them)
and separate in every way that helps (own address space, own stack, own fault
domain, own ring). A worker that crashes takes nothing but itself.

Bulk numeric work goes to the GPU through the WebGPU subset's compute
pipelines, which is also where it belongs on a Raspberry Pi.

### Channel placement

In G a Channel carries values of one type in one direction. A service
can take both directions of a conversation in its entry argument.

```text
type Client = rec requests rchan Request, events wchan Event
```

The caller keeps the request writer and event reader. The two streams
can have different depths and close independently. Pass a reply writer
in a request when only that request needs an answer. Keep native duplex
[Mailbox endpoints](mailbox.md#1-the-model) at the protocol boundary.

**Decided 2026-12-14.** A Channel has one identity, one authoritative
FIFO per direction and one set of semantics for its lifetime. Passing
an endpoint never moves or inspects queued messages. A clone adds a
holder. Neither operation changes where the queue lives.

Choose placement at creation. G keeps one API. When the compiler proves
that both ends stay in one cell and direct delivery preserves the
contract, it can use the cell's own storage and scheduler. Otherwise a
transferable Channel starts in Bedrock. The rules for acceptance, order,
ownership, selection and close travel with the Channel. A link between
machines joins two Channels (section 6.1).

The [compiler](cells_plan.md#3-channel-placement) follows uses of both
ends in each program. [Message layout and declared depth](lang.md#channels-across-cells)
determine whether a Channel can cross cells, even when the compiler
cannot prove confinement. Pooling storage for I/O is independent of
placement.

### Waiting inside a cell

**Design for native G.** A Channel or a suspended coroutine costs storage
in its cell. Work to match a message depends on the operations waiting
for that resource. An idle reader elsewhere in the cell, or a peak of
readers since closed, should add no work to the match. One choice may
wait at several resources but commits once. Remove every registration
before resuming its owner. [Plan and acceptance](cells_plan.md#capacity-inside-one-cell)

### Receiving on a Channel

A reader gives permission to receive. Only a
[receive request](mailbox.md#4-receiving) supplies demand. Creating,
acquiring, cloning or forwarding a reader requests nothing.

Suppose a launcher sends 41 with a Memory grant, then 42, and passes
the reader through a cell that never reads it. Even if that cell runs
for a while, the final recipient can take both messages in order.

```mermaid
sequenceDiagram
    participant Q as Channel FIFO
    participant B as Forwarder
    participant C as Consumer
    Note over Q: 41 with a Memory grant, then 42
    B->>C: Forward the unopened reader
    C->>Q: Request one message
    Q-->>C: Post 41 and the grant to C
    Note over Q: 42 stays queued
    Note over C: Later cancellation cannot retract 41
```

The boundary is acceptance by the receiver. If B had requested a
message and Bedrock had posted 41 to B's completion queue, B would
own 41 and its grant. Passing the reader would leave 42 for C.
Canceling before delivery withdraws unused demand. A losing `select`
case follows the same rule. Preserve these outcomes for direct local
operations and for each local Channel a link joins.

### Reader ownership

**Design after explicit demand.** A capability gives permission, a
request supplies demand and acceptance assigns the message and its
grants to the requesting reader. This refines the cell-level rule
above. The [current G runtime](mailbox.md#9-the-runtime-and-the-language)
can redirect a delivery between handles. [B2 follow-up](cells_plan.md#independent-readers)
removes that behavior.

A local `clone rx` shares the reader, its waiters and accepted values.
A separately acquired RECV handle starts an independent reader, even
when it names the same FIFO in the same cell. Each message goes to
one reader. Duplicating a capability creates no request and gives the
cell no extra turn against another cell.

Suppose two native handles in one cell name the same FIFO. A requests
a packet, then B requests bytes. The sender sends 41 with a Memory
grant, then 42. A gets the first delivery.

```mermaid
sequenceDiagram
    participant Q as FIFO
    participant A as Reader A
    participant B as Reader B
    Q->>A: Post 41 and Memory to the completion queue for A
    Note over A: Another select case wins before dispatch
    Q->>B: Post 42 for B
    Note over A: A or a local clone can still receive 41
```

If A cancels **before** the post, withdraw its unused request. B can
take 41 under B's own wire checks. If A cancels **after** the post,
only A's decoder may interpret 41. Poll, prefetch and a losing
`select` follow the same rule. FIFO orders acceptance, independently
of the order in which coroutines run.

Moving or dropping the last local holder retires that reader's unused
demand and releases unread deliveries and grants exactly once. A new
holder gets only the capability. Other readers keep their own requests
and results. Each reader consumes its accepted values before reporting
closure.

### Cell completion and observation

**Design target.** Completion is a private result on the owning Cell.
A change in resource availability belongs to the resource. A manager
can observe the live collection without receiving the results of its
members. A slow observer must never delay teardown or slot reuse.
[Today's global reporting](m6.md#5-cells-at-run-time) still holds ended
slots when init falls behind. [Transition plan](cells_plan.md#23-retire-global-exit-reporting)

Consider a program that runs a thousand short jobs, reusing a handful
of worker slots. It can keep the first worker's Cell and await it after
another worker has run in that slot. An idle desktop or disconnected
debugger has no part in either operation.

```mermaid
sequenceDiagram
  participant P as Owner
  participant B as Bedrock
  participant W as Worker
  participant N as Next worker
  P->>B: Start W
  B-->>P: Owning Cell
  W-->>B: Exit with code 7
  B->>B: Finish teardown and retain result on the Cell
  B->>N: Reuse the execution slot
  P->>B: Await the original Cell
  B-->>P: 7, once
```

| Question | Where the answer lives |
|---|---|
| How did this child end? | [Await its Cell](lang.md#cells). Moving the handle carries the unconsumed result. |
| Has all the work in a scoped test ended? | [D0 target](cells_plan.md#24-completing-a-test-group) — take the root code and abnormal descendant count together after the last local teardown. Ordinary Cell completion stays local to one cell. |
| Can the session deliver more messages? | Receive until its Channel closes and drains. Endpoints may outlive their creator. |
| Can I reuse a lent object? | Await that object's return. A Cell completion and a loan return can arrive in either order. |
| What is running now? | Inspect the instance. Address a particular occupant by slot and full incarnation. |
| Can a blocked operation proceed? | Recheck the resource after a relevant change. Only the operation can grant access. |

By the time completion becomes observable, the cell can no longer run
or hold grants. A grant in a queued message or another holder's table
can still prevent access. Reuse the execution slot when local teardown
finishes, even if the owner has a full completion queue. Keep the
result on the [Cell object](mailbox.md#6-cell_fork-and-the-cell-object)
until taken or abandoned. Dropping the last owning handle requests a
stop and gives up observation. A supervisor that needs the result keeps
the handle while requesting shutdown. An accepted stop request alone
proves neither completion nor return of a loan. Retire a connection
on closure or explicit revocation according to its contract. Closing
a sending endpoint alone cannot revoke grants held by a live client.

## 2) What a cell is, so that it can move

A cell has fixed Garden addresses and capabilities. Its launcher seals the
process with a seccomp filter whose listener carries Bedrock protocol. Linux owns
the task's registers, signal context and active mappings. The following
state would be needed to resume the cell elsewhere. Live task migration
is unimplemented.

| Part | Required representation |
|---|---|
| Execution context | User registers, FP/SIMD state, and any interrupted signal frame, including the Linux alternate stack |
| RAM and ring | Cell RAM blocks, ring and runtime bookkeeping, plus the launcher's writable process pages |
| Capability table | Slot, generation, object id and rights |
| Mappings | VA, backing object and offset, size and permissions, including stack aliases and open space windows |
| Bedrock protocol | Pending request or reply and whether the cell was waiting or paused |

`CELL_PAUSE` requests that the target stop. Events and capabilities can
still arrive afterward. A consistent snapshot would need both confirmation
that the task is stopped and a point where Bedrock deliveries are held.

**Invariant.** App resources are named Garden objects. The seccomp listener
and the Linux task identity belong to the execution backend. A destination
would recreate them locally and restore the app's objects by id.

GPU resources are the one exception, handled by the API: they are a cache.
WebGPU already defines device loss, and a cell that migrates receives exactly
that. It re-creates its pipelines and textures on the new host.

## 3) One mechanism

Write protection lets Bedrock identify dirty persistent blocks.
Commit publishes their new revisions. A live-cell snapshot would also
need the execution and Bedrock state listed above. Saving the optional
RAM snapshot at exit does not produce a resumable task. [Commit and RAM snapshot](m2.md#5-operations)

```mermaid
flowchart LR
  D["Dirty persistent blocks"] --> C["Commit object revisions"]
  C --> S["Proposed snapshot at pinned revisions"]
  T["Stopped tasks, RAM, registers, rings and grants"] --> S
  S --> M["Migration, fork or recovery"]
```

The first proposed transfer stops the tasks and copies their state.
Pre-copying dirty RAM while tasks run is a later optimization. The
protocol, the lease, and the guarantee that a moved cell sees its objects at
the same revisions it was frozen with are in [hypercell.md](hypercell.md). The
destination needs a monotonic clock for portable apps. A cell can read the
native architectural counter today, so continuity for those reads is open. Persistent
objects are not copied with the cell; the destination maps them by id from its
own replica, and fetches missing pages on demand from any host that has them
(post-copy, which works because objects are addressed by id, not by location).

Fork-to-production is the same snapshot resumed somewhere else while the
original keeps running. Capabilities to host-local things (a camera, the
local display) are resolved by the destination's policy: deny, stub or proxy
back to the origin. That is a policy table in Bedrock, not an architecture
problem.

## 4) Remote display

A proposed remote viewer would relay scene updates to a compositor on
another machine and send input back to the client. Today the client and
display owner exchange scene records on a local shared ring. The viewer
would transfer each named resource by hash and run animation and scrolling
locally. Direct GPU surface presentation is a separate path.

**Invariant.** Scene records must remain self-contained so a transport
can copy them between machines. [Scene protocol](m4.md#52-scene-protocol)

## 5) Replication: data, not execution

Two ways to have "the same program on several devices":

### 5.1 Replicated data (the Playbit way; primary)

A mirrored app runs one independent cell per device. Its structured
records converge through tree comparison and merge. The replicator syncs
eligible tree stores on two explicitly paired instances. It reads a
committed snapshot and delivers batches to a live owner's runtime between
turns. On the raw link it can apply updates itself if Bedrock admits a
writable mapping. A grant queued in a Channel still excludes that
mapping after its sender exits.
[Tree merge](kvt.md) · [Peer comparison](kvts.md) · [Owner and replicator](kvr.md)

**[K4 raw replication](kvr.md#progress-without-cell-exits).** An explicit binding
identifies the store an owner will update. Closure retires that binding.
A resource change can wake a refused operation. Only the operation
establishes whether it can proceed. Neither discovery nor retry depends
on observing a cell exit.

Raw pages have no general merge rule. A growing G root keeps its bytes in
a local space, while its ID is held in the document table. Sharing raw
objects between devices would need a single-writer lease and revision
transfer. Account-wide store selection and these leases remain open.
[Persistent roots](lang.md#persistent-roots) · [Account questions](project.md#7-open-questions)

### 5.2 Replicated execution (deterministic replay; secondary)

A single-threaded cell whose only inputs are ring messages is a deterministic
state machine. Record the input ring and the cell can be replayed anywhere:
time-travel debugging, deterministic simulation testing in the Tiger Style
sense, crash recovery by replaying from the last snapshot, and forking a cell
to another machine with its input log. This is not how Garden keeps devices in
sync (5.1 is), but it is too useful to preclude.

**Invariant: all nondeterminism enters a cell through the ring.** Time is a
value Bedrock writes (`CLOCK`, and the wall clock `TIME` of docs/time.md),
and a deadline is reached when a `WAIT`'s result says so.
Randomness is an operation, input is messages. The app-facing time API goes through Bedrock. Native code can also read
`CNTVCT_EL0`, CPU features and concurrently modified shared memory. Replay of arbitrary native
code is not implemented.

Stack evictions are input in the per-stack offer words at the end of
the ring. While a task is stopped, Bedrock can revoke a suffix
and tag its boundary as evicted. A recorder captures each affected stack
and its page boundary at that stop. Replay revokes those same suffixes
and publishes the tagged words before resuming there. A snapshot after
revocation preserves the words with the ring and the surviving aliases
with the mapping table (section 2).

```mermaid
flowchart TB
  subgraph phone["iPhone"]
    SH["shell + compositor (viewer only)"]
  end
  subgraph mac["Mac"]
    A1["doc X cell"] --- O1["object X replica"]
  end
  subgraph pi["Raspberry Pi"]
    A2["doc X cell"] --- O2["object X replica"]
  end
  subgraph cloud["hosted VM"]
    A3["batch cell (forked)"] --- O3["object X replica"]
  end
  O1 <-. "sync (structured records)" .-> O2
  O2 <-. "sync" .-> O3
  O1 <-. "sync" .-> O3
  A1 -- "scene graph" --> SH
  A2 -- "scene graph" --> SH
```

## 6) Placement

Sharded is the default: each cell runs in exactly one place, and a small
placement policy decides where. Inputs to that policy, in rough priority:

1. Where the input is. Latency-sensitive cells follow attention: the cell
   moves to the device whose screen and hands it is interacting with. This is
   the inversion that "seamless movement" buys: compute follows the user, not
   the data.
2. Where the data is. A cell that touches a large raw object runs where the
   object's pages are.
3. Capacity and power. Nothing heavy runs on a battery when a wall-powered
   host is reachable.
4. Capabilities. A cell that needs the camera runs where the camera is.

The unit of placement and migration is a **hypercell** (the process tree;
naming in [hypercell.md](hypercell.md) section 1): its cells move
together, so the Memory objects and machine-local capabilities they share
stay valid. Placement is explicit first, and made at a start: the
spawner says where the new hypercell runs. Two hypercells on different
machines are joined by Channels alone (6.1).

Placement needs live information about hosts and replicas. A saved
[machine or service record](spaces.md#what-a-fileref-names) can identify
the intended peer. Nearby discovery or the account service can suggest
a route. Verify the current boot and permission to place work separately.

### 6.1 Channels between machines

A Channel reaches a cell on another machine through a **link**: a cell on
each machine holds the local end and relays what is sent. Bedrock sees two
local Channels, and none of its rules change ([mailbox.md](mailbox.md)).
What a link cannot do is let a program conclude about the far program
what it could about a neighbour. So a Channel promises the lesser thing
on one machine too, and a program need not know which it has.
[Plan](machines_plan.md)

```mermaid
flowchart LR
  subgraph M1["machine 1"]
    A["cell A"] -- "Channel" --> L1["link cell"]
  end
  subgraph M2["machine 2"]
    L2["link cell"] -- "Channel" --> B["cell B"]
  end
  L1 -- "network" --> L2
```

**Invariant: a Channel promises a program nothing a link could not keep.**

- **A completed send was accepted, not received.** The message is in the
  buffer or with a holder of the receiving end, which may be passing it
  on. Only an answer says the program it was meant for has it.
- **Cancellation withdraws an incomplete ordinary Channel operation.**
  A poll can take a waiting send until withdrawal. Acceptance in the
  declared buffer or by a receiver is irrevocable. A sender that gets
  `false` can rely on its message never being delivered. A canceled
  receiver leaves no new demand. Its cell owns messages already accepted.
  Dropping a task in a `select` leaves the choice pending.
- **Order is per direction of one Channel.** Messages sent on different
  Channels arrive in no promised order relative to each other.
- **Memory in a message that may cross machines is frozen.** One machine
  maps its pages and another fetches them by hash, and no program can
  tell which happened. Memory that cells write to and share stays inside
  a hypercell.
- **A queue is on one machine.** The receiving end of a Channel can move
  to another machine. It is not held on two.
- **No room is a wait, never a failure.** An ordinary send can wait
  for acceptance. A `select` send must be accepted at the instant it
  wins. Until then the sender keeps the value. When space in the buffer
  or a receiver becomes available, the sender can try again. A wake
  reserves nothing. [Mailbox protocol](mailbox.md#3-sending-depth-pending-sends-taken)
  Byte-stream ports wake senders on drain or close. `sendraw` never
  waits, clipboard and network devices report no room as `false`
  ([decision 14](mailbox.md#13-decisions)), and a
  cell with all 128 pending slots used cannot start another per-handle
  wait. Blocking `select` sends then share one wake for a free slot.
- **A lost link is a close, after a grace period.** While the period
  runs the link holds its Channels open, and a path that returns
  delivers what was sent meanwhile, once and in order: a slow peer. When
  it ends, a hypercell started over the link is ended on its machine
  first, and then each side's ends close as a peer's exit closes them.
  A close is final. A later connection is a new link.

#### The link on one instance

[sys.link.run](../src/sys/link.g) runs twice. Each cell owns local
Channel ends. Only bytes pass between them. In this example Ping
creates Channel 0, keeps its writer and starts the near link with
its reader. Ping's first offer brings the reader for
requests and the writer for replies. The message number gives the two
directions fresh ids, even when the link reuses a slot.

```mermaid
sequenceDiagram
  participant P as Ping
  participant N as Near link
  participant F as Far link
  participant Q as Pong
  P->>N: Spawn with Channel 0 reader
  P->>N: value, reply writer, request reader
  N->>F: Data 0/1, value, both ends present
  F->>Q: value and two new local ends
  F-->>N: Taken 0/1
  P->>N: 41
  N->>F: Data 3/1, 41
  F->>Q: 41
  F--xN: Taken 3/1 lost
  N->>F: Data 3/1 again
  F-->>N: Taken 3/1 again
  Q->>F: 42
  F->>N: Data 2/1, 42
  N->>P: 42
  N-->>F: Taken 2/1
```

Channel 0 allows one outstanding offer. Each attached direction allows
four records in flight. A send succeeds when the local end accepts it.
With a blocked destination and no delivery credit returned, the link
can take four values in addition to the source Channel's own queue.
A prefilled reader uses the same four slots as later traffic.
The [near link](machines_plan.md#23-the-network-is-a-cell) pulls one
opening offer at a time.
Only a reply from the program proves that the program has read a value.

The source retains each record until Taken. The sink admits a contiguous
prefix in order and has one local send in progress. It discards later
records beyond a gap until retry. A duplicate waits for delivery or gets
its acknowledgement again. Taken for a later record acknowledges every
earlier record in the direction, even after a lost reply. Finish waits for
the final Taken. A failed local delivery returns Stop and releases
the opposite reader. A refused first message releases its attached ends.

Values queued before transfer stay at the source until the link accepts
the offer and requests them. A stalled sink can hold up the next pull.

Export each direction once. Two separate offers of clones of the same
writer would get different ids and could reorder sends to one queue.
`sys.link.request` creates a fresh reply writer for the offer. Clone
the writer after delivery so all the clones use the same queue.

A local send discovers a last reader's drop only when it tries to send.
To release an idle direction, `sys.link.Reader` holds the sending end of
a second, local Channel. Keep the reader whole while using its data end.
The last holder's drop wakes the link, which retries Stop until the other
link acknowledges it and drops its reader. This includes Channel 0,
even when all eight slots are busy. Stop carries the next expected
sequence number. An offer accepted before the close survives a lost
acknowledgement. An offer still waiting for room releases its ends.

The [test path](../src/tests/link.g) advances the two clocks even when
it cuts the traffic between them. The far link dates a renewal from
the tick it sent the answered ask. The near link waits a term plus a
margin from the tick it sent its last answer. On expiry the link cell
exits, dropping all its ends together.

#### Across two instances

The [direct path](spaces.md#direct-communication) should use the same
link as the relay. Changing routes within the lease to the same verified
conversation preserves sequence numbers, outstanding credit, pending
closes and the lease. A different boot or an expired lease requires a
new conversation. Neither route requires a shared filesystem.

[The AP adapter](../src/sys/ap/channel.g) runs in the AP cell. It owns
one membership on the account's authenticated connection. A separate
[link cell](../src/sys/link.g) runs the same credit, sequence and
close rules as the seeded path. Once it has a peer, it waits up to
30 seconds to [confirm a conversation](../ap/guest.md#channels-between-instances).
Far's link cell acknowledges starting its lease before its AP client
confirms to Near. Rejoining resets neither deadline.
A different peer appearing on the topic cannot inherit the conversation.

```mermaid
sequenceDiagram
  participant A as Ping
  participant N as Near link
  participant AP as AP clients and relay
  participant F as Far link
  participant B as Pong
  A->>N: Offer 41 and two Channel ends
  N->>AP: Data 0/1
  AP->>F: Verified Data 0/1
  F->>B: 41 and two local ends
  F-->>N: Taken 0/1 via AP
  A->>N: 4000 bytes
  N->>F: Prefix 3/1 and Tail 3/1 via AP
  A->>N: Records 2 through 5
  N->>F: Records 2 through 4
  F->>B: One 4000-byte message
  F--xN: Taken 3/1 lost
  Note over N,F: Rejoin with new peer IDs, confirm the same link
  N->>F: Retry both parts of record 1
  F-->>N: Taken 3/1 without another delivery
  N->>F: Record 5
  F->>B: Record 2
  F-->>N: Taken 3/2
```

The first Channel's opening value and an attached Channel's element
have independent types. The opening value is fixed and has up to 3,952
bytes beside the three optional handles. The AP path carries byte arrays
(including named arrays) up to the full local 4,000 bytes on the attached
Channels. Their encoding adds an eight-byte count. A frame has a 40-byte
fixed part. For more than 3,960 encoded bytes, send the first 64 as
Prefix and the rest as Tail. Both have the same direction and number.
A receiver saves at most one prefix per direction. A missing prefix
leaves the tail unanswered. Both pieces use one credit, one ordered
delivery and one Taken. Give every direction a turn at its oldest
record before the next round. When the local AP queue fills, resume at
the blocked direction, remembering which records still need their Tail.
After queuing both parts the sender retries the whole record every
500 ms until acknowledged. The link retains the value across retries.

The far side asks every two seconds and on reconfirmation, since
the old stream can lose an Ask. If the local AP queue is full,
retry the pending Ask or the latest Answer before ordinary traffic on
the next turn. Far's 30-second term runs from sending the last
answered ask. The near side waits 35 seconds from
answering the last newer ask. The extra five seconds allow for clock
rate differences and teardown. With only answers cut, asks can reach
the near side until the far side expires. The near end can therefore
take almost 65 seconds to close. Neither AP receipts nor data renew
the term. The link checks its own deadline before processing input and
wakes at least every 100 ms when idle. Expiry drops all the local
ends, including blocked workers. A new membership cannot restart them.

The guest monotonic clock can stop while the Mac sleeps. The link also
counts elapsed [host-corrected wall time](time.md). It brackets each
wall read with two monotonic reads so a scheduling delay alone cannot
count as sleep. A forward clock step may close a link early.
After an observed backward step, it measures from the corrected clock
without giving back any time already counted. It keeps every observation.
On a rollback the new baseline can be early by the duration of that
read, so the link can close that much earlier. Sleep and an offsetting
wall change between samples cannot be distinguished. Host correction
arrives asynchronously,
so a guest can run before it learns how long it slept. This suffices
only for a link between independently running cells. Remote spawn
requires a sleep-inclusive clock and an execution barrier that checks
expiry before the worker runs on wake.

## 7) Portability constraints

- **ISA baseline.** aarch64 everywhere (Pi 5, Apple silicon VMs, Graviton or
  Ampere hosted VMs, a browser tab) but feature sets differ: SVE, PAC, BTI,
  MTE. (LSE atomics are ARMv8.1 and present on every target named.) Cells
  are compiled for their build target's feature set (Makefile, `TARGET`;
  docs/m1.md section 2.6). The default target's is the Cortex-A76's,
  ARMv8.2-A plus FP16, dot product, RCpc, CRC32, LSE and the AES/SHA1/SHA2
  extensions, the most generous that still includes the Pi 5. The web
  target's is less, ARMv8.0 with CRC32, LSE and AES/SHA1/SHA2, which is
  what its emulated CPU has. Linux exposes native CPU features to EL0. A
  binary says what it was compiled for in a word of its header
  (cell/sys.h, `SYS_BINARY_ISA`), and Bedrock refuses to start one on a host
  that lacks any of it. A binary also needs the [shared runtime](project.md#bedrock-and-runtime)
  it was linked against. A program rebuilt for another runtime keeps its
  source identity and gets a new binary identity.
- **Page size.** Dirt is per 2 MiB block on every host (docs/m2.md 3), so
  the snapshot format is independent of Linux page size. The current
  cell backend uses 4 KiB pages for data stack grants.
- **Floating point** is deterministic across these hosts for the same ISA
  baseline; fused and unfused sequences must be fixed by the compiler flags,
  not left to the backend.
- **Endianness** is little-endian everywhere.

## 8) What each milestone must respect

| Milestone | Obligation |
|---|---|
| M0 | None. Reading `CNTVCT_EL0` in the benchmark is fine. |
| M1 | Compile for the build target's instruction baseline, and say it in the binary. Resource capabilities name Garden objects. |
| M2 | A cell's RAM is a space. Snapshot and commit are one code path. Spaces are raw bytes; the structured flag comes with the schema. Open since a cell's RAM may pass 1 GiB (cell/sys.h, `SYS_CELL_RAM_SIZE`): the snapshot is of RAM's first GiB and does not take a cell that went past it, and a space holds 4 GiB at the most, so a larger cell is not a space until a space can be as large ([m2.md](m2.md) 5). |
| M3 | One execution thread per cell. The completion queue is written while a cell can be running, with release/acquire ordering. Bedrock scheduling state belongs to the backend. |
| M4 | Scene-graph protocol is self-contained messages with content-addressed resources. Compositor-side animation and scroll. The compositor is a cell. |
| K3 | The sync engine for structured objects is app-level code in the owning cell, a pair of state machines over a Channel; Bedrock copies bytes and parses no frame ([kvts.md](kvts.md) decision 3). |
| K4 | A cell reads another's store only at a committed revision, pinned, with a `REVISION` event when there is a newer one: the revision guarantee of hypercell.md 2 as an op's flag. The owner stays its store's one writer; the replicator's entries reach it through its runtime ([kvr.md](kvr.md) decisions 1 and 4). |
| Later | Time and randomness through the ring; placement policy; cell-group migration. |

## 9) Open questions

- Conflict semantics beyond last-writer-wins: settled in
  [kvt.md](kvt.md) decision 7.
- Where the structured-object sync engine runs: settled in
  [kvts.md](kvts.md) decision 3.
- Whether a single-writer raw object's lease should be a capability (it
  probably should: holding the write capability is holding the lease).
  On one machine, for a program's default store, it is: Bedrock refuses a
  start of a program that keeps persistent roots while another live
  cell holds its store with WRITE (docs/kv.md 5). Open: every other
  space, and the lease between machines.
- How a start names where to run: one machine ("run this on the Pi"), or
  a kind of machine that a policy resolves to one ("a GPU and 8 GiB").
- Which message types may cross machines: a rule for the compiler to
  check, beside the one for crossing cells
  ([lang.md](lang.md#channels-across-cells)).
