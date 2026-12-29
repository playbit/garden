# Garden architecture and milestones

Garden is an aarch64 operating system for building desktops, games and apps.
It runs on Apple silicon through Virtualization.framework, in a browser
through unkernel and [natively on Raspberry Pi 5](running.md#raspberry-pi-5).

## The vision

This section is what Garden is for. The rest of the document is the
design that serves it and the plan, and says of each part whether it is
built.

**I have one Garden.** I can open it on any device that runs Garden.
I can start on one machine offline and add devices later. When I sign
in and approve two VMs on my Mac and three hosted machines, I see the
same source refs, files and five running instances in each Home.
I can close my laptop and leave a training job running elsewhere.

**A program is identified by its source.** It declares what it needs
and can run wherever those needs can be met. I can share the program,
the resources it uses, or both. As the source evolves, a new revision
can replace a running program.

**I can develop Garden from Garden.** I boot Garden on my own hardware,
open the source of the system I'm using and change it. I can try a new
window manager, rebuild the compiler or change Bedrock itself. I can
boot my revision and recover the previous one with my work intact, all
on this machine. I need no second operating system to host a Garden VM.
The goal is for all of Garden, including Bedrock, to be written in G
and editable in Garden.

- **A substrate, not a desktop with apps on it.** People are expected to
  make everything on Garden: an "OS" of their own, full-screen games,
  little apps. [PR 89](https://playbit.garden/historical/pr89.md)
  did the first as an experiment: a desktop in the look of Mac OS 9
  that takes the compositor's place, its applications cells of their
  own. What Garden brings is what such software stands on, cells,
  capabilities, persistent memory, the GPU and the source graph, and
  the first programs on it. Its compositor and its home are two of
  those programs, in the source tree like any other (`sys.compositor`,
  `sys.home`), and a person's own can take their place.
- **An instance** runs Garden on virtual or physical hardware and has
  its own tree of cells. I can ask to run a program on an instance with
  enough GPU memory for a job, or choose a particular instance myself.
- **My work belongs to my Garden.** I can edit a program on one instance
  and reload it on another. Home brings my personal and shared
  [Spaces](spaces.md) together. I can use Garden without a Playbit
  account or ask Playbit to help me find my devices and keep my data.
- **The source graph is global**, and accessible to all users. The data
  of a leaf of the graph is an immutable blob, identified by its content
  hash.
- **All source is public but not indexed: its hash reveals it.** Nothing
  lists what the graph holds. I choose what to keep in my index.
- **Share a program.** I can send a friend a link to an exact source
  hash or a published name that resolves to a hash. They can run it or
  keep it in their index with its dependencies. Each Garden decides
  which resources to grant. Sharing the code alone gives my friend
  no access to my files.
- **Invite someone to a session.** We can each run the program in our
  own Garden and work together on the same data. The session identifies
  the current source revision and the resources we share. An update
  cannot grant itself additional access. Two strangers on the same
  local network can draw together without accounts, internet access
  or joining each other's Spaces.

```mermaid
flowchart TB
  G["the source graph: global<br/>immutable blobs named by content hash<br/>public, not indexed"]
  subgraph mine["my Garden"]
    X1["index"]
    D1["data"]
    I1["instance: a Mac<br/>a tree of cells"]
    I2["instance: a Pi<br/>a tree of cells"]
    X1 --- I1
    X1 --- I2
    D1 --- I1
    D1 --- I2
  end
  subgraph theirs["a friend's Garden"]
    X2["index"]
    I3["instance<br/>a tree of cells"]
    X2 --- I3
  end
  X1 -- "names parts by hash" --> G
  X2 -- "names parts by hash" --> G
  I1 -. "Share program by hash" .-> X2
  S["Drawing session"]
  S -->|"Current source hash"| I1
  S -->|"Current source hash"| I3
  I1 <-->|"Strokes"| D["Shared drawing"]
  I3 <-->|"Strokes"| D
```

**The first session we want to try is two people drawing together.**
I draw a line, then send an invitation. My friend opens it and sees
the line. We both draw and see each other's strokes as we work. I add
a brush to the program and share the update with the session. Both
of us can use the new brush without losing the drawing. My friend
leaves, opens the invitation again and sees what we drew.

[Milestones and acceptance criteria](#6-milestones-after-m0) · [Open questions](#7-open-questions)

## 1) Goals and constraints

- Clean slate. No existing software runs on it, nothing needs to be compatible.
- A substrate. Garden's own desktop is one thing built on it, and a
  person's own "OS", a game that takes the whole screen and a little app
  are others, each a tree of cells.
- Developers and users are the same people. Everyone is expected to make or
  modify software for it, mostly by asking an AI.
- One Garden across devices. The public source graph is global and
  unindexed. People share software by hash and decide which devices
  and programs have access to their private data.
- Built for AI tools: the entire desktop environment is inspectable as a graph
  or tree of typed information, not just pixels.
- Apps are native aarch64 code. Each cell runs as a single Linux task at EL0.
  Linux enforces its page permissions, and only Bedrock can grant mappings.
- Minimal or zero third-party code at the foundation. No GNU userland, no
  libc. Small, focused, auditable.
- Capability-based kernel, like Playbit's runtime (handle tables, rights masks,
  one scalar call convention, explicit errors).
- Target Apple silicon VMs and Raspberry Pi 5 hardware. The Mac VM and
  browser host run today. The Pi boots headless or runs Home on a Touch
  Display 2. The experimental desktop renders on V3D. The
  [KMS trial](running.md#raspberry-pi-5) presents GPU-written buffers
  directly on the panel.
- GPU API: WebGPU, remoted across the privilege boundary (decision 6).
- Apps interoperate through capabilities.

## 2) Architecture

One Garden can span many instances. Each machine starts a foundation.
The foundation starts the selected root cell. The root receives the
resources the installation supplies and chooses its children.

```mermaid
flowchart LR
  subgraph garden["One Garden"]
    direction LR
    subgraph mac["Mac VM"]
      direction TB
      H[Desktop root cell] --- B[Bedrock] --- L[Linux kernel] --- V[Virtual hardware]
    end
    subgraph pi["RPi5-a"]
      direction TB
      M[Map root cell] --- P[Bedrock] --- K[Linux kernel] --- D[Physical hardware]
    end
  end
```

Each installation keeps its own store and [boot choice](system.md#reusable-boot-media).
The two machines can share source and authorized data while running
different software. A machine can change its root without reinstalling
the foundation. The Pi is a target. The following diagram expands
one desktop instance.

**Bedrock is Garden's kernel.** It owns every cell, capability table,
memory object and channel. On Linux, Bedrock runs as a single freestanding
userspace process. The Linux kernel schedules the tasks and enforces the
page permissions that Bedrock grants.

This diagram shows the current startup exchange. The [planned removal
of the Linux service](source-build.md#compiling-without-a-linux-service)
delivers the private cache grant at boot. Native compilation already
runs inside a Garden cell.

```mermaid
flowchart TB
  subgraph host["Linux host"]
    CC["Compiler service<br/>startup authentication"]
    BEDROCK["Bedrock — Garden's kernel, running in userspace<br/>capability tables, memory objects, channels, spaces, the Display, the input devices, the inspector's tables"]
    STORE["the store: persistent spaces on a block device"]
    GPU["GPU service: Dawn, behind its wire<br/>in vzrun on the Mac, a process beside Bedrock on the Pi (M7)"]
  end
  subgraph cells["Cells — one confined EL0 task and one address space per app"]
    A["app A<br/>cell runtime + app code"]
    B["app B"]
    C["compositor<br/>holds the Display and the Input, keeps the scene graph, draws it with the GPU"]
    G["gpu cell (M7)"]
    T["Source cell<br/>graph and admission"]
    COMP["Native G compiler<br/>started by init for each job"]
  end
  A -- "rings + doorbell" --> BEDROCK
  B -- "rings + doorbell" --> BEDROCK
  C -- "rings + doorbell" --> BEDROCK
  T -- "private compiler endpoint" --> BEDROCK
  BEDROCK -- "startup exchange" --> CC
  T -- "read-only snapshot" --> COMP
  COMP -- "executable or diagnostic" --> T
  A -- "scene records: a ring in a Memory object" --> C
  B -- "scene records" --> C
  A -. "WebGPU's wire" .-> G
  C -- "WebGPU's wire" --> G
  G -- "the GPU ring" --> GPU
  BEDROCK --> STORE
  A <-. "shared Memory object (capability)" .-> B
```

### Vocabulary

- **Instance**: one running Garden, virtualized or on hardware: one Bedrock process,
  the store it opened and the tree of cells it runs. The diagram above is
  one instance.
- **Account**: a sign-in for Playbit services. Home and the AP client
  use it for [sharing](sharing.md) and presence. Source pins are local
  to an instance. In the [Spaces proposal](spaces.md), a filesystem
  identity and signed policy govern access to a personal or shared index.
  Bedrock's existing Space handles retain their storage meaning.

- **Cell**: an app and its runtime running in one Linux address space.
  A cell starts cells, and one
  it started ends when its Cell capability is dropped, as the end of the
  cell that holds it does, so an instance's cells are a tree
  (docs/mailbox.md 6).
- **Program**: what a cell runs. In the app language a function and what
  it reaches, named by its code hash, which covers every definition it
  reaches ([docs/source.md](source.md) 3). Compiled, it is a binary, a
  cache entry.
- **Source graph**: the source of what runs, as definitions, namespaces
  and commits, each an immutable object named by the hash of its
  content ([docs/source.md](source.md) 4). In the vision it is one
  graph for all users; today each instance holds its own in a store.
- **Bedrock** runs as `/init` on the Linux image. It starts and controls
  single-threaded children and treats everything it reads from a cell as
  untrusted input.
- **Capability**: a slot in a cell's handle table that names an object with a
  rights mask. A handle is an opaque positive 63-bit integer: slot index in
  bits 0..15, reuse generation in bits 16..62, bit 63 zero, index zero and
  generation zero invalid. The [shared ABI](../cell/sys.h) defines
  object kinds, rights and handle encoding.

- **Memory object**: pages owned by Bedrock. A capability grants access to
  them. Two tasks can map the same pages with different permissions.
- **Ring + doorbell**: a cell writes operation slots into shared RAM and makes
  one system call that its seccomp filter hands to Bedrock, waiting in it for
  the reply. One doorbell can carry many operations.
- **Scene graph**: clients publish retained nodes and resources to the display
  owner. Home and the standalone compositor render these trees through
  WebGPU and expose their geometry to the inspector. A surface client can
  also draw directly to the window. [Scene protocol](m4.md) · [WebGPU](m7.md) ·
  [The scene](scene.md)

- **Inspector**: a capability that lets AI tools read the capability graph,
  memory objects, and the scene tree as one uniform tree of typed records with
  stable IDs.

## 3) Decisions (with the one reason that matters)

1. **One address space per cell.** Linux owns the EL0 page tables. On the
   Mac, Virtualization.framework runs the whole Garden instance in one VM.
2. **Bedrock runs in userspace.** Only Bedrock holds the backing file for cell
   memory. Two ioctls on that file install a grant in a confined direct child
   or revoke one. Linux completes the target's TLB invalidation before a
   revoke returns. Capability checks and storage policy live in Bedrock.
   Add a small kernel mechanism only when measurements show that crossing
   the boundary is costly. Moving the shell into Linux would tie it to
   changing internal interfaces and turn shell faults into kernel faults.
   The [mapping code](../linux/task-map.inc) is GPL-2.0-only.
3. **Batch operations on the ring.** One doorbell serves a batch of
   operations. Applications submit scene records and GPU commands in batches.
4. **Confine the task before loading the program.** A fixed launcher keeps
   just the pipe end of its seal, installs its fault handler and a seccomp
   filter, whose listener Bedrock takes from it. Linux then allows exit, signal return, close and a write to that pipe,
   and hands one more call to Bedrock's listener for the filter (seccomp user
   notification): the doorbell. Strict seccomp allowed read and any write
   besides; it gave Bedrock no way to answer a cell on the cell's CPU, and the
   wake of a thread asleep on another CPU was most of a doorbell's cost
   ([sync doorbell](measurements/sync-doorbell.md)). The launcher
   acknowledges confinement before Bedrock grants application memory, and
   closes its copy of the listener once Bedrock answers. A cell
   can execute arbitrary native instructions with its EL0 permissions.
5. **Scene graph, not pixels.** See vocabulary. A canvas shows a
   texture its app renders. [Shared textures](m7.md#6-vzruns-side)
6. **WebGPU, by Dawn, remoted over its wire.** WebGPU was designed to be
   remoted across a privilege boundary (Chrome encodes in the renderer,
   executes in the GPU process over `dawn_wire`), which is exactly cell to
   host GPU service. Dawn validates requests from untrusted cells and
   compiles WGSL at run time. The Mac links Dawn into `vzrun` and uses
   Metal. On the Pi 5 the [trial](running.md#raspberry-pi-5) runs Dawn's
   native wire server over OpenGL ES on V3D, in a
   process beside Bedrock. A cell reaches it through the `gpu` cell, which
   holds the ring to it and relays (docs/m7.md decisions 2 and 7). The
   compositor is such a cell, and draws everything that is on screen this
   way: there is no software renderer, and on the Mac no display device
   in the guest, the window showing what the compositor draws on its
   WebGPU surface. Third-party graphics code stays behind the wire,
   outside Bedrock and outside every cell. The plan is
   [docs/m7.md](m7.md).
7. **Hot reload = state/code split.** Init can [replace a running app by
   label](source_plan.md#g3-the-loop-end-to-end) and give the new binary
   the same heap and default store. A stored type can gain fields and variants
   at an end. A fixed-size entry retains fields an earlier reader does
   not know. A stored `int` can also upgrade to a fieldless `enum#u32`
   when every live value names a declared tag. That upgrade is one-way.
   A change of what the data means is plain code in the program.
   An incompatible stored type ends the cell at normal startup
   ([docs/lang.md](lang.md) 3, "A type that changed").
8. **Two halves of the address space: volatile and persistent.** See section 5
   and docs/m2.md.
9. **Current language for the core.** `bedrock/` and `cell/` build with strict
   C11, assembly, clang and lld. The ABI is expressed as C structs.
   The [Bedrock core](#the-bedrock-core) builds a second time on the Mac
   so tests exercise the same decisions as the guest.
10. **Third-party code policy.** Garden owns the foundation.
    The interfaces Garden implements include Linux UAPI
    headers for ioctl numbers and structs, the Arm ARM, the Linux kernel API
    document. The toolchain (clang, lld, llvm-objcopy) is a build
    dependency, not part of the system. Two things beside the foundation
    are not ours: the host's kernel, and Dawn, which `vzrun` links on the
    Mac (decision 6). Dawn arrives as a package of libraries and headers
    that a script of ours builds apart and that the build only fetches,
    by its hash, so that nothing of Dawn's own build system is in ours.

## 4) M0 — the smallest piece that proves the bet

M0 measures the cost of one operation through the shared ring and of a
batch. The same runtime and Bedrock run ordinary apps and the benchmark.
`cell/sys.h` defines the binary layout, the boot record and every operation.

The [repository guide](../AGENTS.md#1-project-overview) maps subsystems to
source files.

### Cell memory map

| Region | Address or layout |
|---|---|
| Fixed Linux launcher | Starts at `0x3fe0_0000`. |
| Shared runtime | One Linux page at `0x3ffe_0000`, read and execute only. |
| App binary and volatile RAM | Starts at `0x4000_0000`. The binary declares its initial RAM. Further units are granted on first access. |
| Boot state | The end of the first GiB contains the guarded native stack, completion queue, boot info and submission ring. |
| Shared Memory objects | Windows start at `0x0080_0000_0000`. |
| Data stacks | Sparse, guarded ranges start at 1 TiB. |
| Persistent heap and spaces | Fixed heap at `0x0000_8000_0000_0000`, with other space mappings starting 1 TiB above it and a TiB for store records kept as extents starting 2 TiB above it. |

The runtime enters the flat binary at its RAM base with the boot-info address
in `x0`. Pointers passed to ring operations must name committed cell RAM.
Bedrock checks each range. The cell's trusted launcher text, signal
stack and the seal's pipe end exist before any app code runs.

The [ring ABI](../cell/sys.h) defines operations, argument ranges and
error codes. [Every operation, by area](syscalls.md)

### Protocol

```mermaid
sequenceDiagram
  participant C as EL0 cell
  participant K as Linux
  participant S as Bedrock
  C->>K: Publish ring, then the doorbell call
  K->>S: Notification on the listener, Bedrock woken on the cell's CPU
  Note over C: Held in the call
  S->>S: Validate and drain ring
  S->>K: Answer the call
  K-->>C: Reply as the call's return, cell woken on Bedrock's CPU
```

The cell cannot execute while its call waits for the answer, which gives
Bedrock a stable submission ring: once Bedrock has received the call,
only a fatal signal ends the wait
(`SECCOMP_FILTER_FLAG_WAIT_KILLABLE_RECV`). A kick that must interrupt a
cell that runs stops it with SIGSTOP instead. The completion queue also accepts
asynchronous deliveries with release/acquire ordering. A WAIT with no
deliverable event parks the cell, held in its call, until it has work.

### Bedrock and runtime

`bedrock/task.c` starts the fixed `/cell` executable, grants the binary's initial
RAM and boot state, handles doorbells and faults, and reaps the child at
exit. A binary no one can write has its code and constants granted read
and execute only from its Memory object, one copy for all of its cells
(cell/sys.h, `SYS_BINARY_SHARED`); a cell cannot write its own code. The Linux kernel's mapping interface checks the caller's relationship to
the target, the target's confinement and the backing file. A cell owns
neither a mapping descriptor nor a syscall that changes its address space.

Cells linked to the same implementation of `memcpy`, `memset` and
`memcmp` share one physical page. The [bootstrap link](../cell/runtime/runtime.ld.S)
or [guest build](source-build.md#selecting-a-runtime) binds three absolute
addresses and puts the SHA-256 of the target ISA, export names, addresses
and linked instructions in the [entry header](../cell/start.S). Calls
go directly to those addresses. Every task maps its page RX at
`SYS_RUNTIME_IPA`, in the launcher's 2 MiB region, reusing the launcher's
page table on 4 KiB Linux. A guard separates them from app RAM.
All mutable state belongs to the calling cell.

[Bedrock](../bedrock/task.c) embeds the bootstrap runtime. Boot and
catalog starts use it, so rolling back a system root restores its runtime
offline. A [direct app start](running.md#replace-one-cells-runtime) can
select a different runtime by the digest at `SYS_BINARY_RUNTIME`. Init
reads the exact artifact from the byte cache and holds it frozen across
the check, retirement of the old cell and start of the new one.

```mermaid
flowchart LR
    S[Stored Bedrock] --> A[Bootstrap page A]
    I[Init] -->|Frozen runtime B and app linked to B| V[Bedrock checks digest and exports]
    V --> B[Page B]
    A -->|RX| W[Witness]
    A -->|RX| G[Gateway]
    B -->|RX| E[Restarted editor]
    B -->|RX| F[Editor fork]
```

Bedrock checks the ISA and digest against the binary, including
the private copy if the binary has a writer. Each additional runtime gets
a fresh backing page with a read-only Bedrock view. Up to 64 additional
versions can be live together. A fork keeps its parent's version. The last
task using an additional version releases its page when reaped. Validation
establishes identity and layout. The code runs with the cell's authority.
[Build identity](source-build.md#from-clicker-to-an-executable)

Linux delivers synchronous faults on a separate signal stack. The launcher
passes the fault address, syndrome and registers to the flat binary's fault
entry. The runtime requests the appropriate RAM, stack or space grant from
Bedrock, which validates every request against its own records even
when a cell fabricates a fault. An unhandled fault ends that cell.

The [cell runtime](../cell/cell.h) provides synchronous calls and batched
submissions. [Hello](../tests/hello.c) prints a greeting, times one million
NOPs individually and in batches of 1,000, checks elapsed time against
Bedrock's monotonic clock and exits zero. [Measurement procedure](measurements/README.md)

### The Bedrock core

The [Makefile](../Makefile) names the files that make decisions without
calling Linux directly (`BEDROCK_CORE`). Calls resolve at link time to the
guest shell or the Mac test host, keeping host calls direct on the ring path.

The build rejects core dependencies on `bedrock/linux.h`, whose inline
calls could leave no symbol. After linking the core objects together it
checks every unresolved name in `_build/bedrock-core.names` against
`BEDROCK_SEAM`. That list includes [host.h](../bedrock/host.h) and whole
shell headers, so it admits more names than the core uses. Linking the
[ring test](../bedrock/test/ring_test.c) also requires a host implementation
for the calls it makes.

The [seeded tests](running.md#tests-by-subsystem) run under ASan and UBSan
before Bedrock links. The ring model can step one peer at selected lock
releases. It can miss a lost kick because the thread gets another turn.
Linux is trusted. The model substitutes for it, devices, boot and parts
of start admission. [Model limits](../bedrock/test/ring_test.c)
Check shell races separately with the real [threads and lock](m3.md#1-threads-and-the-lock).

### Build

The [Makefile](../Makefile) builds Bedrock, the launcher,
runtime and flat cell binaries. The [build guide](running.md#build-and-boot)
lists dependencies, target selection and boot commands.

### Acceptance

1. `gmake` succeeds with `-Werror`.
2. `./run.sh _build/tests/hello.bin` prints the greeting and both latency
   numbers and exits 0, on the Garden image on the Mac. The same test
   [also passes on the Pi 5](measurements/pi5-hello.md).
3. A deliberate fault in the app (load from address 0) prints a fault record
   with a sensible `ELR` and exits non-zero.
4. `_build/bedrock` is static with no undefined symbols and no interpreter.
5. The numbers are recorded under `docs/measurements/` with machine, kernel,
   host page size, and whether nested.

Browse [current Mac measurements by benchmark](measurements/current/).

## 5) Direction: volatile and persistent halves of the address space

Garden divides the 48-bit TTBR0 user address space at bit 47.

| Address range (inclusive) | Purpose |
|---|---|
| `0x0000_0000_0000_0000..0x0000_7fff_ffff_ffff` | Volatile code, stacks, scratch memory and shared Memory objects |
| `0x0000_8000_0000_0000..0x0000_ffff_ffff_ffff` | Persistent heap and mapped spaces |

A valid Garden pointer with bit 47 set is persistent. Arm64 Linux reserves
its separate TTBR1 address range for the kernel. EL0 lacks permission to
access those kernel pages. The Garden upper range remains inside TTBR0.

The design:

- Everything persistent is a **space**: an array of 2 MiB blocks with a
  128-bit id that Bedrock assigns and a cell never makes up, so that Bedrock owns
  the namespace and can renumber a space and tell its holders if two stores
  ever meet with the same id. A cell maps a space by capability: Bedrock maps
  the backing pages directly at the virtual addresses of its windows.
- A cell's **heap** is the space mapped at the fixed base of its high half,
  block i at the base plus i times 2 MiB, the same in every cell and every
  run. Pointers inside the heap are raw pointers and a graph of records is a
  graph of pointers, with no swizzling and no relocation. A cell maps exactly
  one heap and no pointer leaves it: other spaces hold bytes, are mapped
  where the runtime likes, and are named from the heap by id. There is no
  global persistent address space: the heap is the document, the binary is
  the program, and two cells share a pointer graph by sharing a heap.
- A cell's starter supplies its heap and default store as Space handles.
  Init opens both by the app's data label, usually its binary path. The
  printed name and descendant key travel separately. Same-binary workers
  share the admitted heap. Named workers receive their own durable table.
  A bare development start can fork the heap and store together.
  [Starts and spawns](mailbox.md#6-cell_fork-and-the-cell-object)
- Spaces live in Bedrock's own layout on a block device (a virtio-blk image on the Mac),
  in [format version 7](store.md#the-device), whose volume grows as it fills: a space
  is an object, a hash tree of its pages shaped like a page table whose
  top hash names its state; the table of objects and the index of their
  ids are objects too, written twice, and free space is a bit a page. A
  block loads on first access and can spill privately before commit.
- **Commit, not msync.** Persistence is explicit: `COMMIT(spaces)` on
  request, on quiesce, before hot reload. Bedrock knows the dirty blocks by
  write protection. A commit revokes writable mappings. The next store faults
  and Bedrock establishes a writable grant and accounts for its block
  (docs/m2.md 3). It writes the pages of each dirty block and the nodes
  above them, then flips the
  superblock. Any set of spaces is a transaction: after a crash
  all of it is there or none of it, never a torn block. Durable before the
  call returns with `SYNC`, at the next flush otherwise, with an event when
  it is. Copy-on-commit, like LMDB or ZFS: the block is the unit of
  mapping and of dirt, and a commit writes the 4 KiB pages that changed,
  the block whole when most of it did (docs/revisions.md).
- **Rules for persistent memory**: no pointer leaves the heap, no pointer
  into the volatile half, no function pointers; type ids for the runtime to
  resolve. In debug builds the commit scans dirty pages for aligned words
  that look like addresses outside the heap and refuses the commit (later).
- Spaces are bytes first. **Typed records with a schema** come on top, which
  makes them inspectable by the same inspector that reads the scene graph,
  and lets the commit-time check, and the read of a value whose type has
  gained fields since it was written, be precise instead of conservative. A space says whether it is local to the device or synced.
- **The key-value store** is the first structure on a space: an ordered
  map with copy-on-write pages, snapshots and forks, as a library in the
  cell runtime over one space ([docs/kv.md](kv.md)); kvdb's Merkle tree
  on it for diff and merge ([docs/kvt.md](kvt.md)); and sync between
  Gardens ([docs/kvts.md](kvts.md), [docs/kvr.md](kvr.md)).

Bedrock bounds each cell's simultaneous space windows. Its heap
reserves 1 TiB of address space. The store records changed 4 KiB pages.

## 6) Milestones after M0

M1 to M6, K1 to K6, B2 and EL0 process cells are built. M7 and the
source graph have open acceptance criteria. Item 10 tracks the remaining
work on persistent memory bounded by storage. Item 13 covers the account
and global graph beyond today's linked instances.

The [Bedrock checks](bedrock_plan.md#track-a-the-core-under-test) span
these milestones. [Modeling state transitions](bedrock_plan.md#a6-model-the-operation-stream)
beyond the clone rights decision remains open.

1. **M1.** Garden boots on the Mac. Cells exchange messages and Memory
   capabilities and sleep until an event arrives. [Boot and IPC](m1.md)
2. **M2.** An atomic commit on persistent spaces survives reboot.
   [Persistent blocks](m2.md) · [Stored-data contract](store.md)
3. **M3.** Linux schedules cells across cores. A Bedrock thread serves
   each cell. [Concurrency and acceptance](m3.md)
4. **M4.** Clients submit retained scene nodes and resources to the cell
   holding the Display. [Scene protocol](m4.md)
5. **M5.** The display owner routes input by capability. [Input routing](m5.md)
6. **M6.** A gateway cell serves the agent port. Mac tools inspect cells,
   capabilities, spaces and scenes, send input and control running cells.
   [Inspector, CLI and MCP](m6.md)
7. **K1–K6.** Cells store ordered keys in a copy-on-write [B+tree](kv.md).
   A [Merkle tree](kvt.md) supports diff, merge and [sync](kvts.md).
   The [replicator](kvr.md) synchronizes eligible stores, including those
   with no running owner. [Page revisions](revisions.md) and shared
   [snapshot mappings](snapshots.md) bound the cost of commits and reads.
8. **B2.** Channels have a mailbox in each direction, capability transfer
   and buffered or rendezvous sends. Spawn starts a child with an entry
   and a first message. [Mailbox and spawn](mailbox.md)
9. **M7.** Cells use WebGPU through the GPU cell, the shared ring and Dawn
   on the Mac. The G compositor draws to a window or a memory Display.
   External-display cadence and the worst measured compositor turn remain
   outside budget. [Graphics acceptance](m7.md#8-acceptance)
10. **Persistent memory bounded by storage.** Today a window loads its
    block at first access. Block 0 uses one of 512 sparse units. Later
    blocks use 2 MiB units from a shared pool sized to half of startup
    memory, with a minimum of 512 units. A load prefers disposable
    shadows and reloadable blocks before spilling a live write. Snapshots
    pin verified leaves and reload their frames on demand. Pending edits
    belong to their Space across spills and writer exit. Storage and
    shared metadata bound admission. A commit still admits at most
    1,024 dirty blocks and staged discards across all named Spaces.
    An unsatisfied first access ends the cell. The last live close
    outside the replicator discards its uncommitted writes. [Pool and commit](revisions.md#3-the-commit) ·
    [Sparse block measurements](measurements/pool-small-block-zero.md)

    The design calls for stable persistent addresses independent of
    residency. Private writes spill outside committed trees. In
    [steps 7c and 7d](persistent-memory.md#streaming-one-atomic-commit)
    a small writer must publish repeatedly and an earlier flush must
    finish while an editor prepares one 3 GiB save on a 2 GiB guest
    with room on the device. The image, project update, thumbnail
    creation and previous thumbnail retirement publish together.
    A reader keeps the previous image. Removing explicit persistent
    mapping follows separately.
    Volatile Memory objects remain transferable.
    Bedrock reserves replacement capacity at first write. Under disk pressure, reclaim only closed
    data retained on another machine. Bound the wait locally and name
    the failing root if capacity runs out.

    Open choices include the unit size beyond block 0, the 20 KiB
    level-1 node per sparse unit, eviction order without access bits,
    and tracking only writable windows at commit. Persistent roots share the source namespace under the
    started label. [Persistent roots](lang.md#persistent-roots) ·
    [Proposed working set and publication](persistent-memory.md) ·
    [Storage limits](store_plan.md#12-debt-memory-paid-for-the-limits-not-for-the-store) ·
    [On-disk contract](store.md)

11. **EL0 process cells.** Each app runs as a confined, single-threaded
    Linux process. Only Bedrock can map or revoke pages in it.
    [Task mappings](m1.md#14-task-mappings)
12. **The source graph and boot by hash.** The graph stores programs,
    sessions, commits and merges. Init can stage a root, activate it and
    fall back. A trusted Mac can build a graph revision through the source
    cell. Init builds on a cache miss and replaces the running cell at its
    label. A G root boots by its full source hash and starts its children
    with explicit grants. A recipient can fetch and build the selected revision. Converting the packaged desktop remains open. [Source graph](source.md) · [Plan](source_plan.md)
13. **Accounts, the global source graph and "Add by hash...".**
    Home can publish, fetch and pin a function by source hash through the
    Garden AP. A recipient can build and run the pin with the author
    offline. For an ordinary app, Home and the CLI can run the source hash with
    first-touch reads of public ranges. Add retains every chunk for offline use. The [sharing plan](sharing_plan.md) tracks release qualification.
    The [vault](vault.md) keeps the account key, signs its proofs and gives
    ordinary programs compartments under their data labels. Its
    [plan](vault_plan.md) covers a password on hardware and sync.
    [Account membership](../ap/guest.md#instance-discovery) lists connected
    instances. The replicator pairs two instances explicitly. Selection of
    stores, published symbols and a shared index remain open.
    [Spaces and persistent names](spaces.md) proposes founding a personal
    Space offline, then enrolling machines and linking optional services
    while keeping its FileRefs. Its [direct communication principle](spaces.md#direct-communication)
    applies even to two strangers with fresh instances, no accounts and
    no internet connection.
    Two paired filesystems can already sync complete edit groups. Encrypted
    membership between accounts is [filesystem step 7](file_system_plan.md#7-share-an-encrypted-filesystem-between-accounts).
    The [post-quantum migration plan](pqc_plan.md) starts with Garden-to-AP
    key exchange and covers the keys shared filesystems retain.

14. **Develop Garden in Garden.** On physical hardware, change the
    compiler and Bedrock in G, build and boot the changed system locally,
    then recover a working system after a failed trial without losing
    personal work. Do this without a Mac, a VM host or a remote builder.
    [A9](lang_plan.md#a9-developing-garden-in-garden) separates the hardware,
    compiler and system work so each can advance independently.

## 7) Open questions

- **What the vision leaves to design** (section 6, item 13).
  - **Account and instance.** Home signs in with a Playbit account
    through the Garden AP. The [offline plan](spaces.md#implementation-plan)
    still needs a tested recovery procedure and a choice of which
    stores to share. A space is to say whether it is
    local or synced (section 5). Today's replicator syncs a store when its
    root 0 is a tree (docs/kvr.md 3). Init selects default stores by label.
    Whoever joins two instances' sockets pairs their stores by id.
  - **Availability.** The [first fetch](sharing.md#follow-one-hash) uses an
    online peer offering the published root. Who keeps a root available
    after all those peers disconnect remains open.
  - **Publishing and fetching.** A shared function's source hash identifies
    its text and the exact source it reaches. A published symbol maps an
    owned name to a hash. The ownership, update and discovery permissions
    for published names remain to be designed.
  - **What an index holds.** Today an instance has refs, each the head
    of one tree of namespaces, and the list of that tree's apps. What
    a personal index is beside those, and how a cell that was added
    by its hash sits beside a person's own definitions of the same
    names, is open.
  - **What is source.** Public is for good: an immutable blob that
    someone holds cannot be taken back. Work not yet committed stays in
    its instance today (docs/source.md 4, sessions). Which edits stay
    private and which become public remains open.
- **What does G still need?** New apps use [G](lang.md). Garden already
  [builds them locally](source-build.md) through C. A language that can
  produce a flat freestanding aarch64 binary against the cell ABI can
  also target Garden. Which operations need new language support to
  implement the whole system in G? The
  [QUIC release qualification](sharing_plan.md#quic-release-qualification)
  exercises a move to G against an independent peer. When G should
  emit machine code directly is a separate question.
- **Placement and movement.** Each cell runs in one single-threaded Linux
  task. Moving running cells between hosts requires a portable snapshot and
  a placement lease. [Movement invariants](concurrency.md) ·
  [Cells on other machines](machines_plan.md)

## 8) Risks

- A chatty ABI makes everything slow. Rings and batching are the design
  answer; M0's numbers are the test.
- The GPU driver is the one place that cannot be clean-slate. Isolate it.
- Persistent memory without a crash-consistency story is corruption waiting to
  happen. Commit via write protection is the answer (docs/m2.md 3).
- The scene graph can become a second DOM that AI cannot fit in context. Keep
  node types few and boring.
- Source that its hash reveals is public to whoever has the hash, for
  good. A key or a person's data written into a definition goes where
  the definition goes. They belong in private storage, and the tools
  that write source have to keep them out of it.
- Agent-written C silently corrupting persistent data. Debug-build commit
  checks, sanitizers in process mode, fuzzing of everything Bedrock parses.
- Pi 5 support in mainline Linux is incomplete (RP1, PCIe, display), so the
  Pi kernel is built from the Raspberry Pi tree. Still Linux, so the
  third-party policy is unchanged, but it is a second kernel config to keep
  in step with the Mac one.

## 9) Dev environment

- **Mac on Apple silicon (macOS 27 or later):** the Linux kernel and initramfs
  run under Virtualization.framework. The store is a disk image.
  Bedrock and the launcher are static arm64 Linux executables.
- **Raspberry Pi 5** boots a [one-shot image](running.md#raspberry-pi-5)
  from the SD card using `tryboot.txt` or [starts Garden by default](running.md#standalone-pi-5-and-recovery)
  with Raspberry Pi OS for recovery. The kernel comes from the Raspberry
  Pi tree. The initramfs carries Bedrock, the launcher and either hello,
  the panel test with init, or the Home desktop with init and a GPU service.
  The store lives in RAM by default. KMS can use a
  [persistent file](running.md#persistent-pi-5-store) on the SD card. Keep the
  [foundation reusable](system.md#reusable-boot-media)
  across root changes.
- **Toolchain:** clang, lld, llvm-objcopy. See the [build dependencies](running.md#build-dependencies)
  for the other tools used on the Mac.

## 10) Precedents and references

- Android Virtualization Framework / pKVM / microdroid: apps as VMs in
  production, Linux as a driver domain under a small EL2 hypervisor.
- seL4 + Microkit + libvmm: a verified capability microkernel with VM support
  on the Pi 5; the candidate for the caged-Linux end state.
- Fuchsia Scenic, Apple's Core Animation render server: retained scene graph
  across a privilege boundary.
- Chrome's `dawn_wire`: WebGPU as a remote protocol.
- Solo5 (`hvt` tender on KVM, MMIO hypercalls on aarch64, unikernels as
  guests): the closest existing analog to Bedrock plus the cell runtime, and what
  MirageOS uses to run OCaml without an OS underneath.
- Twizzler (UC Santa Cruz): objects with 128-bit IDs, invariant pointers,
  persistent memory as the primary abstraction.
- Opal, Mungi, Nemesis: single-address-space operating systems.
- Unison: code as definitions named by a hash of what they are, with
  names a layer over the hashes; the closest precedent for the source
  graph's code hash and for passing software on by a hash.
- Git: immutable objects named by their content, and history as commits
  over trees of them, which is the shape of the source graph's store.
- Playbit runtime: `docs/runtime-capabilities.md` and
  `docs/internal/native-syscall-abi.md` in `~/playbit/archipelago` for the
  capability table and the scalar syscall contract this design reuses.
- TigerBeetle TIGER_STYLE and NASA/JPL "The Power of Ten" for how
  Bedrock and the cell runtime are written (see AGENTS.md).
