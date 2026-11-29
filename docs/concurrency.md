# Concurrency, placement and movement

Status: design direction. The items marked **invariant** bind every
milestone from M1 on, because they are cheap to keep from the start and
expensive to retrofit.

## Summary

- Many cores: one thread per cell, many cells. Parallel work that needs shared
  memory is several cells mapping one Memory object. Data-parallel work goes
  to GPU compute. No SMP inside a cell for now.
- A cell's complete state is registers, its RAM, its capability table, its
  ring, and the ids of the persistent objects it maps. Nothing else. That is
  what makes a cell movable.
- One mechanism, write protection per block, gives snapshot, commit,
  migration, fork-to-another-machine and crash recovery.
- Remote display falls out of the scene graph: the compositor can be on
  another machine, including a phone that cannot run cells at all.
- "Mirrored" means replicated *data*, not replicated execution: the same code
  on every device, each cell running locally, persistent objects converging by
  sync. This is what Playbit Archipelago already does with kvdb, and Garden
  does the same.
- Deterministic replay is a secondary tool (debugging, simulation testing,
  recovery), kept possible by routing all nondeterminism through the ring.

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

## 2) What a cell is, so that it can move

A cell has fixed Garden addresses and capabilities. Its launcher seals the
process with two pipe descriptors for the supervisor protocol. Linux owns
the task's registers, signal context and active mappings. The following
state would be needed to resume the cell elsewhere. Live task migration
is unimplemented.

| Part | Required representation |
|---|---|
| Execution context | User registers, FP/SIMD state, and any interrupted signal frame, including the Linux alternate stack |
| RAM and ring | Cell RAM blocks, ring and runtime bookkeeping, plus the launcher's writable process pages |
| Capability table | Slot, generation, object id and rights |
| Mappings | VA, backing object and offset, size and permissions, including stack aliases and open space windows |
| Supervisor protocol | Pending request or reply and whether the cell was waiting or paused |

`CELL_PAUSE` requests that the target stop. Events and capabilities can
still arrive afterward. A consistent snapshot would need both confirmation
that the task is stopped and a point where supervisor deliveries are held.

**Invariant.** App resources are named Garden objects. The pipe descriptors
and the Linux task identity belong to the execution backend. A destination
would recreate them locally and restore the app's objects by id.

GPU resources are the one exception, handled by the API: they are a cache.
WebGPU already defines device loss, and a cell that migrates receives exactly
that. It re-creates its pipelines and textures on the new host.

## 3) One mechanism

M2's `COMMIT(spaces)` writes a new revision for every dirty block of each
space, known because every writable mapping starts read-only in the task until
the cell's first write (docs/m2.md 3), syncs, and flips the superblock. If a cell's RAM is a space like any other, the same call
snapshots the cell.

```mermaid
flowchart LR
  D["dirty blocks<br/>(supervisor write protection)"] --> S["snapshot:<br/>pages + registers + cap table"]
  S --> C["commit<br/>(persistent objects)"]
  S --> M["migrate:<br/>resume on another host"]
  S --> F["fork:<br/>resume on two hosts"]
  S --> R["recover:<br/>resume from last snapshot"]
```

The proposed migration pre-copies RAM while the cell runs,
then stops the task, copies the last dirty set and registers, and resumes it on the destination. The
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
back to the origin. That is a policy table in `sv`, not an architecture
problem.

## 4) Remote display

Apps never own pixels. They submit scene-graph diffs over a ring, so the
compositor does not have to be on the same machine: the ring goes over the
network, input comes back the other way. Bandwidth is diffs, not frames.

An iPhone viewer can run a native shell that composites scene graphs
from a Garden instance on another machine. It needs the scene and input
protocols, while the instance hosts the cells.

Two things to build into the scene graph early so that network latency stays
out of the parts people feel:

- Declarative animations and scrolling executed by the compositor, so a 50 ms
  round trip shows up in content updates, not in motion.
- Resources (images, glyph atlases, GPU surfaces' presented textures)
  referenced by content hash and transferred once.

**Invariant: the scene-graph protocol is self-contained messages.** It never
depends on shared memory existing between app and compositor; shared memory
is an optimization of the transport, not part of the protocol.

## 5) Replication: data, not execution

Two ways to have "the same program on several devices":

### 5.1 Replicated data (the Playbit way; primary)

Playbit Archipelago already runs N distinct processes, one per device, each
working locally and offline, with state converging through data
synchronization in kvdb: a local-first key-value store with a CRDT layer,
hybrid logical clocks, a Merkle-ized prolly tree so sync cost is proportional
to the difference, last-writer-wins with a pluggable resolver, and a
`no_std`, sans-io core. Garden does the same thing one level down:

- A "mirrored" app is the same code on every device, with one cell per device,
  each running independently.
- The persistent objects the cells share converge by sync. Nothing about
  execution is replicated.
- Works offline, reconciles when reconnected, and no two devices need to agree
  on timing, scheduling or input order.
- The devices that run cells are the instances of one account
  (docs/project.md, "The vision"): what converges is the account's data
  and its part of the
  source graph, which is a structured object like any other
  ([source.md](source.md) 4), so that the code a cell runs is in step
  across them as its data is.

The consequence for the persistent-memory design (docs/project.md section 5): raw
pages have no merge semantics. A page edited on two devices cannot be
reconciled. So persistent objects come in two kinds:

| Kind | Contents | Writers | Sync |
|---|---|---|---|
| Structured | records with clocks, kvdb-style, inside the object | any device | merges by record |
| Raw | pages | one device at a time (single-writer, ownership transfers with a lease) | whole-object, last committed generation wins |

Document state that several devices edit is structured. Caches, indices,
decoded media and anything one device owns are raw. In the app language
a persistent root of a fixed size is an entry of a structured object, the
instance's table, and one that grows is a raw object
([lang.md](lang.md) 3, "Persistent roots"). The sync engine for
structured objects can run inside the cell that owns the document (kvdb's core
is `no_std + alloc` and sans-io, so it can run in a cell as app-level code, or
its design can be reimplemented in C11 if it needs to be in the foundation).
[kv.md](kv.md) settles the split: the store is a library in the cell
runtime over one space, in C11 (K1), with the tree on it (K2,
[kvt.md](kvt.md)); the sync engine runs in the owning cell, as a pair of
state machines over a Channel whose far end is a cell in another Garden,
reached through a console port and a socket on the host (K3,
[kvts.md](kvts.md)); the replicator, a system cell, keeps every tree
store in step with the peer's whether its owner runs or not, through a
snapshot mapping at the committed revision and, for a running owner,
batches its runtime applies between the program's turns (K4,
[kvr.md](kvr.md)).

### 5.2 Replicated execution (deterministic replay; secondary)

A single-threaded cell whose only inputs are ring messages is a deterministic
state machine. Record the input ring and the cell can be replayed anywhere:
time-travel debugging, deterministic simulation testing in the Tiger Style
sense, crash recovery by replaying from the last snapshot, and forking a cell
to another machine with its input log. This is not how Garden keeps devices in
sync (5.1 is), but it is too useful to preclude.

**Invariant: all nondeterminism enters a cell through the ring.** Time is a
value `sv` writes (`CLOCK`, and the wall clock `TIME` of docs/time.md),
randomness is an operation, input is messages. The one
known leak is reading `CNTVCT_EL0` directly, which M0's benchmark does for
good reason; the app-facing time API goes through `sv`. Direct user-mode observations of native CPU features and of shared
memory can also vary between hosts or runs. Replay of arbitrary native
code is not implemented.

Stack evictions are input in the per-stack offer words at the end of
the ring. While a task is stopped, the supervisor can revoke a suffix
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
naming in [hypercell.md](hypercell.md) section 1): cells that share Memory
objects or Channels move together, so machine-local capabilities between
them stay valid. Network-transparent Channels between
groups come later, if a use case needs them; the group invariant keeps the
first version simple.

The control plane is a directory: object id → replicas, cell group → host.
Its natural home is the account's sync service, which already knows every
device the account is signed in to.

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
  (cell/sys.h, `SYS_BINARY_ISA`), and `sv` refuses to start one on a host
  that lacks any of it. So a binary moves between hosts that have its
  target's feature set, and one that is to run on every host is built for
  the least target.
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
| M3 | One execution thread per cell. The completion queue is written while a cell can be running, with release/acquire ordering. Supervisor scheduling state belongs to the backend. |
| M4 | Scene-graph protocol is self-contained messages with content-addressed resources. Compositor-side animation and scroll. The compositor is a cell. |
| K3 | The sync engine for structured objects is app-level code in the owning cell, a pair of state machines over a Channel; `sv` copies bytes and parses no frame ([kvts.md](kvts.md) decision 3). |
| K4 | A cell reads another's store only at a committed revision, pinned, with a `REVISION` event when there is a newer one: the revision guarantee of hypercell.md 2 as an op's flag. The owner stays its store's one writer; the replicator's entries reach it through its runtime ([kvr.md](kvr.md) decisions 1 and 4). |
| Later | Time and randomness through the ring; placement policy; cell-group migration. |

## 9) Open questions

- Conflict semantics beyond last-writer-wins: settled in
  [kvt.md](kvt.md) decision 7.
- Where the structured-object sync engine runs: settled in
  [kvts.md](kvts.md) decision 3.
- Whether a single-writer raw object's lease should be a capability (it
  probably should: holding the write capability is holding the lease).
  On one machine, for a program's default store, it is: `sv` refuses a
  start of a program that keeps persistent roots while another live
  cell holds its store with WRITE (docs/kv.md 5). Open: every other
  space, and the lease between machines.
- How much of placement is automatic versus explicit ("run this on the Pi").
