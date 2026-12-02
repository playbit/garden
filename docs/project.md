# Garden — idea and plan

Garden is a substrate for software: a clean-slate operating system for
aarch64 (Raspberry Pi 5, and virtualized on Apple silicon) on which people
make everything from an "OS" of their own to full-screen games and little
apps. Every app runs in its own EL0 address space, the kernel is
capability-based in the same way as the Playbit runtime, the source of what
runs is a graph of immutable parts named by their content hash that belongs
to no one computer, the whole desktop is a queryable graph rather than
pixels, and the software is written by AI tools for people who are both the
users and the developers.

## The vision

This section is what Garden is for. The rest of the document is the
design that serves it and the plan, and says of each part whether it is
built.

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
- **An instance is one running Garden**, virtualized or on hardware. An
  instance has a tree of running cells.
- **The source graph and the data are an account's, not a computer's.**
  Neither is specific to one computer: both are associated with a user
  account. So the source of a cell can be changed on one instance and
  its running cell reloaded on another machine.
- **The source graph is global**, and accessible to all users. The data
  of a leaf of the graph is an immutable blob, identified by its content
  hash.
- **All source is public but not indexed: its hash reveals it.** Nothing
  lists what the graph holds. What a person has of it is their index,
  which is their account's.
- **Software is passed on by a hash.** I make something as a cell and
  send the hash of that cell's program to a friend. My friend chooses
  "Add by hash...", enters the hash, and their index now includes the
  cell I made, with everything it depends on, which the graph gives
  under that hash.

```mermaid
flowchart TB
  G["the source graph: global<br/>immutable blobs named by content hash<br/>public, not indexed"]
  subgraph mine["my account"]
    X1["index"]
    D1["data"]
    I1["instance: a Mac<br/>a tree of cells"]
    I2["instance: a Pi<br/>a tree of cells"]
    X1 --- I1
    X1 --- I2
    D1 --- I1
    D1 --- I2
  end
  subgraph theirs["a friend's account"]
    X2["index"]
    I3["instance<br/>a tree of cells"]
    X2 --- I3
  end
  X1 -- "names parts by hash" --> G
  X2 -- "names parts by hash" --> G
  I1 -. "a program's hash, sent by any means#59;<br/>Add by hash" .-> X2
```

[Milestones and acceptance criteria](#6-milestones-after-m0) · [Open questions](#7-open-questions)

## 1) Goals and constraints

- Clean slate. No existing software runs on it, nothing needs to be compatible.
- A substrate. Garden's own desktop is one thing built on it, and a
  person's own "OS", a game that takes the whole screen and a little app
  are others, each a tree of cells.
- Developers and users are the same people. Everyone is expected to make or
  modify software for it, mostly by asking an AI.
- Not one computer's. The source graph and a person's data are
  associated with their account, not with a machine; the source graph is
  global, public and not indexed, and software is passed on by its hash.
- Built for AI tools: the entire desktop environment is inspectable as a graph
  or tree of typed information, not just pixels.
- Apps are native aarch64 code. Each cell runs as a single Linux task at EL0.
  Linux enforces its page permissions, and only the supervisor can grant mappings.
- Minimal or zero third-party code at the foundation. No GNU userland, no
  libc. Small, focused, auditable.
- Capability-based kernel, like Playbit's runtime (handle tables, rights masks,
  one scalar call convention, explicit errors).
- Runs on a Raspberry Pi 5 (BCM2712, Cortex-A76, GIC-400, VideoCore VII) and
  as a VM on a Mac.
- GPU API: WebGPU, remoted across the privilege boundary (decision 6).
- Apps can interoperate. Apps hot reload.

## 2) Architecture

```mermaid
flowchart TB
  subgraph host["Linux kernel and userspace supervisor"]
    SV["sv — supervisor, no libc<br/>capability tables, memory objects, channels, spaces, the Display, the input devices, the inspector's tables"]
    STORE["the store: persistent spaces on a block device"]
    GPU["GPU service: Dawn, behind its wire<br/>in vzrun on the Mac, a process beside sv on the Pi (M7)"]
  end
  subgraph cells["Cells — one confined EL0 task and one address space per app"]
    A["app A<br/>cell runtime + app code"]
    B["app B"]
    C["compositor<br/>holds the Display and the Input, keeps the scene graph, draws it with the GPU"]
    G["gpu cell (M7)"]
    T["toolchain cell (later)"]
  end
  A -- "rings + doorbell" --> SV
  B -- "rings + doorbell" --> SV
  C -- "rings + doorbell" --> SV
  T -- "rings + doorbell" --> SV
  A -- "scene records: a ring in a Memory object" --> C
  B -- "scene records" --> C
  A -. "WebGPU's wire" .-> G
  C -- "WebGPU's wire" --> G
  G -- "the GPU ring" --> GPU
  SV --> STORE
  A <-. "shared Memory object (capability)" .-> B
```

### Vocabulary

- **Instance**: one running Garden, virtualized or on hardware: one `sv`,
  the store it opened and the tree of cells it runs. The diagram above is
  one instance.
- **Account**: what a person's index of the source graph and their data
  are associated with, in place of a computer (the vision). Nothing
  built knows an account yet.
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
- **Supervisor (`sv`)**: the host program that owns all cells. It is the kernel
  from the app's point of view: it holds every capability table, every memory
  object, every channel. On Linux it is a single static no-libc process that
  starts and controls single-threaded children. It parses memory written by cells, so everything it reads from a
  cell is untrusted input.
- **Capability**: a slot in a cell's handle table that names an object with a
  rights mask. A handle is an opaque positive 63-bit integer: slot index in
  bits 0..15, reuse generation in bits 16..62, bit 63 zero, index zero and
  generation zero invalid. A table's generations go round: the generation
  catches a use after a drop, which no correct program makes, so a table is
  never out of them, whatever other cells send it (`cell/sys.h`,
  `SYS_HANDLE`). Object kinds (`cell/sys.h`): Memory (mappable region with
  rights), Channel (messages that carry capabilities), Space (persistent
  blocks, section 5), Display, Input, System (READ is the inspector, WRITE
  changes what runs) and Cell (a cell `SPAWN` started).
- **Memory object**: pages owned by the supervisor. A capability grants access to
  them. Two tasks can map the same pages with different permissions.
- **Ring + doorbell**: a cell writes operation slots into shared RAM, sends one
  event on its response pipe, and waits for a reply on its command pipe.
  One doorbell can carry many operations.
- **Scene graph**: apps never own pixels. An app owns a subtree of a retained
  scene graph (rects, text, images, GPU-surface nodes) that it submits to the
  compositor, a cell holding the Display, over a ring in a Memory object
  (docs/m4.md). The compositor renders. The scene graph *is* the desktop, so
  inspection is free. (Precedents: Fuchsia Scenic, Core Animation render
  server.)
- **Inspector**: a capability that lets AI tools read the capability graph,
  memory objects, and the scene tree as one uniform tree of typed records with
  stable IDs.

## 3) Decisions (with the one reason that matters)

1. **One address space per cell.** Linux owns the EL0 page tables. On the
   Mac, Virtualization.framework runs the whole Garden instance in one VM.
2. **A userspace supervisor.** Only `sv` holds the backing file for cell
   memory. Two ioctls on that file install a grant in a confined direct child
   or revoke one. Linux completes the target's TLB invalidation before a
   revoke returns. Capability checks and storage policy live in `sv`.
3. **Batch operations on the ring.** One pipe exchange serves a batch of
   operations. Applications submit scene records and GPU commands in batches.
4. **Confine the task before loading the program.** A fixed launcher keeps
   just its two pipe ends, installs its fault handler and enters strict
   seccomp. Linux then allows read, write, exit and signal return. The
   launcher acknowledges confinement before `sv` grants application memory.
   A cell can execute arbitrary native instructions with its EL0 permissions.
5. **Scene graph, not pixels.** See vocabulary. A proposed surface
   node would let an app embed a texture it renders. [Surface nodes](m7.md#11-after-m7)
6. **WebGPU, by Dawn, remoted over its wire.** WebGPU was designed to be
   remoted across a privilege boundary (Chrome encodes in the renderer,
   executes in the GPU process over `dawn_wire`), which is exactly cell to
   host GPU service. The implementation is Dawn, a prebuilt static library
   from a contained build, not a subset of our own: its validation is the
   boundary toward an untrusted cell, and it compiles WGSL at run time. On
   the Mac it runs on Metal inside `vzrun`, since the Linux host there has
   no Vulkan; on the Pi 5 it will run on V3DV (Vulkan 1.3, Mesa 24.3+) in
   a process beside `sv`. A cell reaches it through the `gpu` cell, which
   holds the ring to it and relays (docs/m7.md decisions 2 and 7). The
   compositor is such a cell, and draws everything that is on screen this
   way: there is no software renderer, and on the Mac no display device
   in the guest, the window showing what the compositor draws on its
   WebGPU surface. Dawn and Mesa are the third-party code that
   cannot be avoided; they stay behind the wire, outside `sv` and outside
   every cell, and do not shape the system. The plan is
   [docs/m7.md](m7.md).
7. **Hot reload = state/code split.** Init can start a new binary with the same
   heap and default store. Replacing a running cell by label is a
   [remaining source milestone](source_plan.md#g3-the-loop-end-to-end). A stored type can gain fields and variants
   at an end. A fixed-size entry retains fields an earlier reader does
   not know. A stored `int` can also upgrade to a fieldless `enum u32`
   when every live value names a declared tag. That upgrade is one-way.
   A change of what the data means is plain code in the program.
   An incompatible stored type ends the cell at normal startup
   ([docs/lang.md](lang.md) 3, "A type that changed").
8. **Two halves of the address space: volatile and persistent.** See section 5
   and docs/m2.md.
9. **Current language for the core.** `sv/` and `cell/` build with strict
   C11, assembly, clang and lld. The ABI is expressed as C structs.
   Fuzzing and sanitizers exercise the supervisor's input parsing in
   process mode. Section 7 records the intended move of guest C to G.
10. **Third-party code policy.** Garden owns the foundation. The temporary
    [QUIC cell](sharing.md#the-quic-cell) is the one guest exception for its
    QUIC library and required TLS/crypto backend. When G takes over, remove
    both and the exception. The interfaces Garden implements include Linux UAPI
    headers for ioctl numbers and structs, the Arm ARM, the Linux kernel API
    document. The toolchain (clang, lld, llvm-objcopy) is a build
    dependency, not part of the system. Two things beside the foundation
    are not ours: the host's kernel, and Dawn, which `vzrun` links on the
    Mac (decision 6). Dawn arrives as a package of libraries and headers
    that a script of ours builds apart and that the build only fetches,
    by its hash, so that nothing of Dawn's own build system is in ours.

## 4) M0 — the smallest piece that proves the bet

M0 measures the cost of one operation through the shared ring and of a
batch. The same runtime and supervisor run ordinary apps and the benchmark.
`cell/sys.h` defines the binary layout, the boot record and every operation.

### Components

```
garden/
  AGENTS.md
  docs/project.md               this file
  docs/concurrency.md   many cores, migration, replication, placement
  docs/hypercell.md     trees of cells that move together: names, the revision guarantee, transfer protocol
  cell/sys.h             the ABI, single source of truth, shared by sv and cell
  sv/                   host supervisor for Linux, freestanding C + asm
  cell/                 cell runtime, freestanding C + asm, linker script;
                        cell/sys.h is the interface shared with sv
  tests/hello.c          first app, links against cell/; tests.hello is its
                        twin in the app language (docs/lang.md)
  Makefile              clang + lld, produces sv and _build/tests/hello.bin
  docs/measurements/    numbers: an entry per measurement, with machine
                        and mode; README.md has what it costs now
```

### Cell memory map

| Region | Address or layout |
|---|---|
| App binary and volatile RAM | Starts at `0x4000_0000`. The binary declares its initial RAM. Further units are granted on first access. |
| Boot state | The end of the first GiB contains the guarded native stack, completion queue, boot info and submission ring. |
| Shared Memory objects | Windows start at `0x0080_0000_0000`. |
| Data stacks | Sparse, guarded ranges start at 1 TiB. |
| Persistent heap and spaces | Fixed heap at `0x0000_8000_0000_0000`, with other space mappings starting 1 TiB above it. |

The runtime enters the flat binary at its RAM base with the boot-info address
in `x0`. Pointers passed to ring operations must name committed cell RAM.
The supervisor checks each range. The cell's trusted launcher text, signal
stack and pipe ends exist before any app code runs.

The first five operations; the rest are in `cell/sys.h`, each with the
document that specifies it:

| op | name | args | result |
|---|---|---|---|
| 0 | NOP | — | 0 (used for the round-trip benchmark) |
| 1 | WRITE | a = IPA of bytes, b = length | bytes written to sv's stdout, or negative error |
| 2 | EXIT | a = exit code | does not return |
| 3 | CLOCK | — | host CLOCK_MONOTONIC in nanoseconds |
| 4 | PANIC | a = IPA of `sys_fault` | sv prints the record and terminates the cell |

Every IPA argument is bounds-checked by `sv` against the cell's committed RAM before use.
Unknown ops return a negative `Unsupported` error. Unused slots must be zero.

### Protocol

```mermaid
sequenceDiagram
  participant C as EL0 cell
  participant S as Userspace sv
  participant K as Linux
  C->>S: Publish ring and write doorbell event
  S->>K: Stop task via pidfd and wait for stop
  K-->>S: Task stopped
  S->>S: Validate and drain ring
  S->>K: Continue task
  S-->>C: Resume reply
```

A cell may write an event and keep executing. Waiting for the kernel stop
gives the supervisor a stable submission ring. The completion queue also
accepts asynchronous deliveries with release/acquire ordering. A WAIT with
no deliverable event parks the cell until it has work.

### Supervisor and runtime

`sv/task.c` starts the fixed `/cell` executable, grants the binary's initial
RAM and boot state, handles doorbells and faults, and reaps the child at
exit. The kernel's mapping interface checks the caller's relationship to
the target, the target's confinement and the backing file. A cell owns
neither a mapping descriptor nor a syscall that changes its address space.

Linux delivers synchronous faults on a separate signal stack. The launcher
passes the fault address, syndrome and registers to the flat binary's fault
entry. The runtime requests the appropriate RAM, stack or space grant from
`sv`. The supervisor validates every request against its own records even
when a cell fabricates a fault. An unhandled fault ends that cell.

The [cell runtime](../cell/cell.h) provides synchronous calls and batched
submissions. [Hello](../tests/hello.c) prints a greeting, times one million
NOPs individually and in batches of 1,000, checks elapsed time against the
supervisor's monotonic clock and exits zero. [Measurement procedure](measurements/README.md)

### Build

- `sv`: `clang --target=aarch64-linux-gnu -std=c11 -ffreestanding -nostdlib
  -nostdlibinc -fno-builtin -fno-stack-protector -fno-pic -O2 -Wall -Wextra
  -Werror`, linked with `-nostdlib -static -fuse-ld=lld -Wl,--no-pie`.
- `cell` + app, for the default target (`TARGET=web` compiles for less,
  docs/web.md): `clang --target=aarch64-unknown-none-elf
  -march=armv8.2-a+fp16+dotprod+rcpc+crypto -ffp-contract=off -std=c11
  -ffreestanding -nostdlib -nostdlibinc -fno-builtin -fno-stack-protector
  -fno-pic -O2 -Wall -Wextra -Werror -ffunction-sections -fdata-sections`,
  `cell/`'s objects with `-mgeneral-regs-only` too, linked with `-nostdlib
  -fuse-ld=lld -Wl,--gc-sections -T cell/cell.ld`, which keeps what
  `_start` reaches, then `llvm-objcopy -O binary`.
- The `Makefile` builds everything (AGENTS.md section 4). No cmake, no cargo.

Everything builds on macOS directly with Homebrew LLVM (`clang`, `lld`,
`llvm-objcopy`); nothing includes a host header. Running cells needs the Garden kernel and its task mapping interface.

### Acceptance

1. `make` succeeds with `-Werror`.
2. `./run.sh _build/tests/hello.bin` prints the greeting and both latency
   numbers and exits 0, on the Garden image on the Mac. A Pi 5
   (native) waits for the Pi's milestone.
3. A deliberate fault in the app (load from address 0) prints a fault record
   with a sensible `ELR` and exits non-zero.
4. `sv` is static with no undefined symbols and no interpreter.
5. The numbers are recorded under `docs/measurements/` with machine, kernel,
   host page size, and whether nested.

Current Mac measurements are in [the measurement index](measurements/README.md).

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
  128-bit id that `sv` assigns and a cell never makes up, so that `sv` owns
  the namespace and can renumber a space and tell its holders if two stores
  ever meet with the same id. A cell maps a space by capability: `sv` maps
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
  [Starts and spawns](mailbox.md#6-spawn-and-the-cell-object)
- Spaces live in `sv`'s own layout on a block device (a virtio-blk image
  now, NVMe later), format version 6 ([docs/store.md](store.md)): a space
  is an object, a hash tree of its pages shaped like a page table whose
  top hash names its state; the table of objects and the index of their
  ids are objects too, written twice, and free space is a bit a page. A
  block is loaded at the first access to it and evicted when clean.
- **Commit, not msync.** Persistence is explicit: `COMMIT(spaces)` on
  request, on quiesce, before hot reload. `sv` knows the dirty blocks by
  write protection. A commit revokes writable mappings. The next store faults
  and `sv` establishes a writable grant and accounts for its block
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

The supervisor bounds each cell's simultaneous space windows. Its heap
reserves 1 TiB of address space. The store records changed 4 KiB pages.

## 6) Milestones after M0

M1 to M6, K1 to K6, B2 and EL0 process cells are built. M7 and the
source graph have open acceptance criteria. Item 10 tracks the remaining
work on persistent memory bounded by storage. Item 13 covers the account
and global graph beyond today's linked instances.

1. **M1.** Garden boots on the Mac. Cells exchange messages and Memory
   capabilities and sleep until an event arrives. [Boot and IPC](m1.md)
2. **M2.** An atomic commit on persistent spaces survives reboot.
   [Persistent blocks](m2.md) · [Stored-data contract](store.md)
3. **M3.** Linux schedules cells across cores. A supervisor thread serves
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
    memory, with a minimum of 512 units. A load can evict the oldest clean
    block. Dirty or pinned units stay resident. Each slot can dirty half
    the units of each kind. A space's dirty blocks and staged discards
    must fit a 1,024-block commit. An unsatisfied first access ends the
    cell. The last live close outside the replicator discards its
    uncommitted writes. [Pool and commit](revisions.md#3-the-commit) ·
    [Sparse block measurements](measurements/pool-small-block-zero.md)

    The design calls for stable persistent addresses independent of
    residency. Let uncommitted blocks spill to disk outside committed
    trees so storage bounds a cell's writes. That would remove the dirty
    share and explicit persistent mapping operation. Volatile Memory
    objects remain transferable. Reserve room for new and replacement
    pages at first write. Under RAM pressure, release unused units first,
    then revoke clean mappings. Under disk pressure, reclaim only closed
    data retained on another machine. Bound the wait locally and name
    the failing root if capacity runs out.

    Open choices include the unit size beyond block 0, the 20 KiB
    level-1 node per sparse unit, eviction order without access bits,
    and tracking only writable windows at commit. Persistent roots share the source namespace under the
    started label. [Persistent roots](lang.md#persistent-roots) ·
    [Storage limits](store_plan.md#12-debt-memory-paid-for-the-limits-not-for-the-store) ·
    [On-disk contract](store.md)

11. **EL0 process cells.** Each app runs as a confined, single-threaded
    Linux process. Only the supervisor can map or revoke pages in it.
    [Task mappings](m1.md#14-task-mappings)
12. **The source graph and boot by hash.** The graph stores programs,
    sessions, commits and merges. Init can stage a root, activate it and
    fall back. A trusted Mac can build a graph revision through the source
    cell. Init-driven builds on cache miss, replacement by label and a G
    root function remain open. [Source graph](source.md) · [Plan](source_plan.md)
13. **Accounts, the global source graph and "Add by hash...".** What
    the vision asks beyond item 12, with the source-reference design and
    implementation in [source.md](source.md#sharing-source-by-hash).
    The [sharing design](sharing.md) covers local retention, peer transfer
    and the Garden access point. The [plan](sharing_plan.md) connects the
    direct-link implementation to the AP and QUIC tracks. The
    [vault plan](vault_plan.md) covers where an instance keeps the account
    key and other secrets.
    - **Sync.** The replicator keeps every tree store of an instance in
      step with a second instance's, a store whose owner is not running
      among them ([docs/kvr.md](kvr.md)). It pairs two instances by a
      socket on one Mac, and knows no account and no third instance.
    - **Content names.** A source object is named by the SHA-256 of its
      bytes and hashed when it is read, so it can come from anywhere and
      be checked ([docs/source.md](source.md) 4). A program is named by
      its code hash, which covers all it reaches
      ([docs/source.md](source.md) 3). A second Garden can fetch a
      published program by its full source hash over `garden link`.
      It pins the verified closure locally and builds and runs it with
      the author offline. [Two-instance recipe](running.md#share-a-program-between-two-gardens).
    - **A list of what can be started.** Each instance derives the apps
      of its tree into an index ([docs/source.md](source.md) 11), which
      a launcher is to read. An account's index, and what adding a hash
      puts in it, is not that index yet.
    - **Reload.** Init reopens a cell's data by label when it starts a new
      build of the program (decision 7). The new build finds the same
      state. The step that does it on one instance is source_plan.md G3.
14. **Later, maybe:** a code generator of our own in the toolchain cell,
    so that nothing is compiled outside Garden.

## 7) Open questions

- **What the vision leaves to design** (section 6, item 13).
  - **Account and instance.** Garden will use an existing Playbit account
    through its own access point. Device enrollment and the choice of which
    stores an account shares remain open. A space is to say whether it is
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
    an account's index is beside those, and how a cell that was added
    by its hash sits beside the account's own definitions of the same
    names, is open.
  - **What is source.** Public is for good: an immutable blob that
    someone holds cannot be taken back. Work not yet committed stays in
    its instance today (docs/source.md 4, sessions), and data is the
    account's; where each line is drawn is open.
- **App language.** The OS fixes only the contract: a flat aarch64 binary,
  the cell runtime's C API, and `cell/sys.h`. Any language that can emit
  freestanding aarch64 code against a C ABI qualifies, and apps are
  compiled on another computer (macOS) for now. New apps are written in
  the app language designed for this OS ([docs/lang.md](lang.md), its
  plan [docs/lang_plan.md](lang_plan.md)), which compiles to C; the C
  apps stay beside their twins until it is stable. Open: when the
  language is stable enough for the C apps to go.
- **Guest implementation in G.** The intended destination for Garden's C
  code running in the guest, including `sv` and the cell library, is G.
  Which language and tooling milestones make each conversion practical is
  open. The [QUIC plan](sharing_plan.md#the-quic-cell-and-the-g-replacement)
  gives one system cell a concrete replacement test.
- **Multiple threads per cell** or one task with async rings. Start single;
  see `docs/concurrency.md` for why and for what must stay true so that cells
  can move between machines.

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
  the definition goes. They belong in an account's data, and the tools
  that write source have to keep them out of it.
- Agent-written C silently corrupting persistent data. Debug-build commit
  checks, sanitizers in process mode, fuzzing of everything `sv` parses.
- Pi 5 support in mainline Linux is incomplete (RP1, PCIe, display), so the
  Pi kernel is built from the Raspberry Pi tree. Still Linux, so the
  third-party policy is unchanged, but it is a second kernel config to keep
  in step with the Mac one.

## 9) Dev environment

- **Mac on Apple silicon (macOS 27 or later):** our kernel and initramfs
  run under Virtualization.framework. The store is a disk image. The
  supervisor and the launcher are static arm64 Linux executables.
- **Raspberry Pi 5, later:** our kernel + initramfs on the SD card, named
  in `config.txt` (`kernel=` and `initramfs ... followkernel`), built from
  the Raspberry Pi kernel tree with our own config. Not before M1 is done.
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
  guests): the closest existing analog to `sv` plus the cell runtime, and what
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
- TigerBeetle TIGER_STYLE and NASA/JPL "The Power of Ten" for how the
  supervisor and cell runtime are written (see AGENTS.md).
