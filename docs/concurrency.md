# Concurrency, placement and movement

Status: design direction. The items marked **invariant** bind every
milestone from M1 on, because they are cheap to keep from the start and
expensive to retrofit.

## Summary

- Many cores: one vCPU per cell, many cells. Parallel work that needs shared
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

A cell has one vCPU. The host scheduler spreads vCPU threads across cores, so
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

Multi-vCPU cells are not ruled out. A cell could ask for N vCPUs at creation
and get per-vCPU rings. The cell runtime would then need per-CPU stacks,
locks, TLB maintenance and PSCI `CPU_ON` handling, and snapshots would need to
quiesce every vCPU consistently. None of that is wanted until a measurement
shows a single vCPU plus worker cells losing to it.

## 2) What a cell is, so that it can move

Unix processes are hard to migrate because they are entangled with their
host: file descriptors, sockets, pids, `/proc`, System V shared memory, signal
state. A cell has none of that. Its state is:

| Part | Lives in | Serialized as |
|---|---|---|
| vCPU registers, system registers | KVM | `KVM_GET_ONE_REG` dump |
| RAM | a space | blocks, by write protection |
| Capability table | `sv` | list of (slot, generation, object id, rights) |
| Ring | inside RAM | nothing extra |
| Mapped persistent objects | the object store | ids plus IPA windows |
| Counter offset | KVM `CNTVOFF` | one integer |

A paused cell (cell/sys.h, "Pausing a cell") is out of `KVM_RUN`, a moment
after the pause is asked, since the op does not wait for the exit, and does
nothing itself until it is resumed. Its state still changes under it, by what
`sv` delivers: an event sent to it lands on its completion queue, in its RAM,
and the capabilities a message carries move into its table, as for any cell
that is slow to take them. So a move takes a paused cell as it takes a waiting
one, with `sv`'s deliveries to it held for the move. Whether it is paused is
`sv`'s, as which thread runs it is, and no part of the cell.

**Invariant: a cell never holds host state that is not a named object behind a
capability.** No host file descriptor, socket, thread, GPU handle or timer is
ever owned by a cell directly. Anything with host identity is an object with
an id that `sv` can re-resolve on another host.

GPU resources are the one exception, handled by the API: they are a cache.
WebGPU already defines device loss, and a cell that migrates receives exactly
that. It re-creates its pipelines and textures on the new host.

## 3) One mechanism

M2's `COMMIT(spaces)` writes a new revision for every dirty block of each
space, known because every writable mapping is read-only at stage 2 until
the cell's first write (docs/m2.md 3), syncs, and flips the superblock. If a cell's RAM is a space like any other, the same call
snapshots the cell.

```mermaid
flowchart LR
  D["dirty blocks<br/>(write protection at stage 2)"] --> S["snapshot:<br/>pages + registers + cap table"]
  S --> C["commit<br/>(persistent objects)"]
  S --> M["migrate:<br/>resume on another host"]
  S --> F["fork:<br/>resume on two hosts"]
  S --> R["recover:<br/>resume from last snapshot"]
```

Migration is KVM live migration in miniature: pre-copy while the cell runs,
then stop, copy the last dirty set and the registers, resume there. The
protocol, the lease, and the guarantee that a moved cell sees its objects at
the same revisions it was frozen with are in [hypercell.md](hypercell.md). The
counter offset is set so the cell's clock continues monotonically. Persistent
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

The phone is the important case. iOS cannot run virtual machines, so an iPhone
never runs a cell. It runs a native Playbit shell that composites scene graphs
from wherever cells live. Under this design that is not a special mode; it is
the ordinary path with a longer ring.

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

A single-vCPU cell whose only inputs are ring messages is a deterministic
state machine. Record the input ring and the cell can be replayed anywhere:
time-travel debugging, deterministic simulation testing in the Tiger Style
sense, crash recovery by replaying from the last snapshot, and forking a cell
to another machine with its input log. This is not how Garden keeps devices in
sync (5.1 is), but it is too useful to preclude.

**Invariant: all nondeterminism enters a cell through the ring.** Time is a
value `sv` writes (`CLOCK`, and the wall clock `TIME` of docs/time.md),
randomness is an operation, input is messages. The one
known leak is reading `CNTVCT_EL0` directly, which M0's benchmark does for
good reason; the app-facing time API goes through `sv`. Nothing enforces
determinism yet; the ABI just does not prevent it.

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
  Ampere hosted VMs) but feature sets differ: SVE, PAC, BTI, MTE. (LSE
  atomics are ARMv8.1 and present on every target named.) Cells are
  compiled for the Cortex-A76 feature set, ARMv8.2-A plus FP16, dot
  product, RCpc, CRC32, LSE and the AES/SHA1/SHA2 extensions, the most
  generous baseline that still includes the Pi 5 (docs/m1.md section 2.6),
  and `sv` masks the CPU ID registers so a cell never observes more than
  the baseline. KVM supports writing the ID registers per VM. **Invariant
  from M1**, when `sv` first configures a vCPU for real.
- **Page size.** Dirt is per 2 MiB block on every host (docs/m2.md 3), so
  the host page size, 4 KiB on the Mac VM and 16 KiB on the Pi, does not
  reach the snapshot format.
- **Floating point** is deterministic across these hosts for the same ISA
  baseline; fused and unfused sequences must be fixed by the compiler flags,
  not left to the backend.
- **Endianness** is little-endian everywhere.

## 8) What each milestone must respect

| Milestone | Obligation |
|---|---|
| M0 | None. Reading `CNTVCT_EL0` in the benchmark is fine. |
| M1 | ID-register masking to the baseline. Cell state is only named objects: Channels and Signals are objects with ids, not host handles. |
| M2 | A cell's RAM is a space. Snapshot and commit are one code path. Spaces are raw bytes; the structured flag comes with the schema. Open since a cell's RAM may pass 1 GiB (cell/sys.h, `SYS_CELL_RAM_SIZE`): the snapshot is of RAM's first GiB and does not take a cell that went past it, and a space holds 4 GiB at the most, so a larger cell is not a space until a space can be as large ([m2.md](m2.md) 5). |
| M3 | One host thread per cell and one lock in `sv`; the completion queue is written under a running cell with release and acquire, and the ring protocol is otherwise unchanged. A waiting cell's thread may run the vCPU of the cell it woke (docs/m3.md 2, the hand-off): which thread runs a vCPU is no part of a cell's state. |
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
