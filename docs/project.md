# Garden — idea and plan

Garden is a substrate for software: a clean-slate operating system for
aarch64 (Raspberry Pi 5, and virtualized on Apple silicon) on which people
make everything from an "OS" of their own to full-screen games and little
apps. Every app is a hardware virtual machine, the kernel is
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
  little apps. [rsms/garden#89](https://github.com/rsms/garden/pull/89)
  did the first as an experiment: a desktop in the look of Mac OS 9
  that takes the compositor's place, its applications cells of their
  own. What Garden brings is what such software stands on, cells,
  capabilities, persistent memory, the GPU and the source graph, and
  the first programs on it. Its compositor and its home are two of
  those programs, in the source tree like any other (`apps.compositor`,
  `apps.home`), and a person's own can take their place.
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

What of it stands today, and what does not. Sections 6 and 7 hold the
plan and the open questions.

| the vision | built | not built |
|---|---|---|
| a substrate for an "OS" of one's own, games and apps | cells, capabilities, persistent memory, WebGPU and the app language; the compositor and the home as programs a root names by hash, and a root tried, activated and fallen back from ([source.md](source.md) 9) | a root that is a function of the language (source_plan.md G4); a cell replaced in place |
| an instance, a tree of cells | `sv`, init and `SPAWN`, on a Mac under Virtualization.framework | an instance on hardware: the Pi's milestone |
| source and data are an account's | the replicator keeps every tree store of an instance, its source graph among them, in step with a second instance's ([kvr.md](kvr.md)), the two joined by `garden link` on one Mac | an account: nothing built knows one, or which instances are one's; a path between two machines |
| source changed on one instance, its cell reloaded on another | a commit on either instance reaches the other's graph, and two commits made apart meet on one head ([source.md](source.md) 5) | building in an instance (G2); a running cell replaced by its new build (G3), here or on the other instance |
| a global graph of immutable blobs named by content hash | the graph's objects are immutable and named by the SHA-256 of their bytes ([source.md](source.md) 4), in each instance's own store | a graph beyond the instances that are linked; an object fetched by its hash |
| "Add by hash...", and an account's index | a cell started from the binary cache by a hash (`garden start`); the list of a tree's apps, derived in each instance ([source.md](source.md) 11) | both |

Where the documents on sync say "a Garden", "two Gardens" or "the other
Garden", they mean an instance.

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
- Apps are plain aarch64 (AAPCS) code. Isolation is hardware virtualization
  including the MMU (stage-2 translation), not Wasm or a software sandbox.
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
  subgraph host["Host: today Linux + KVM at EL2. Later: own EL2 hypervisor or seL4 with Linux caged as a driver domain"]
    SV["sv — supervisor, no libc<br/>capability tables, memory objects, channels, spaces, the Display, the input devices, the inspector's tables"]
    STORE["the store: persistent spaces on a block device"]
    GPU["GPU service: Dawn, behind its wire<br/>in vzrun on the Mac, a process beside sv on the Pi (M7)"]
  end
  subgraph cells["Cells — one hardware VM each, EL1, own stage-1 page tables"]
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
- **Cell**: one program running = one hardware VM with one vCPU
  (docs/concurrency.md 1). Runs at EL1 "flat" (no EL0 inside the cell to
  start with). Contains the *cell
  runtime* (exception vectors, stage-1 page tables, allocators, the hypercall
  shim, ~1-2k lines) plus the app's code. A cell starts cells, and one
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
  drives KVM. It parses memory written by cells, so everything it reads from a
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
- **Memory object**: host-owned pages that a cell maps into its guest-physical
  (IPA) space via a capability. Sharing a Memory object between two cells is
  the interop primitive: `sv` maps the same host pages into both stage-2
  tables. What persists is a space (section 5).
- **Ring + doorbell**: how a cell talks to `sv`. A cell writes operation slots
  into a shared ring and writes to a doorbell address, which traps. One
  doorbell can carry many operations. This mirrors `pb_syscall(ctx, op,
  a..f) -> i64`: positive handle, zero for status-only success, negative error.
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

1. **One level of virtualization.** The OS runs at EL2, cells at EL1. The Pi 5
   boots the kernel at EL2 and KVM works there. Cortex-A76 has no FEAT_NV so
   nothing can nest *on* the Pi, and nothing needs to. "Nested" only comes up
   when the whole OS runs as a VM on a Mac (M3 or later, macOS 27 or later).
2. **Linux + KVM as the host now; Linux caged later.** seL4 has Pi 5 support
   (kernel, Microkit, hyp mode) but no SMMU support and no display/GPU drivers,
   so Linux would run as a driver VM anyway. Make Linux the host today and keep
   every KVM, display and input call behind a thin layer (`vm_make`, `vm_map`,
   `vm_run`, `present`, `input_poll`) so that moving to seL4 or an own EL2
   hypervisor with Linux as a caged driver domain is a port of that layer.
   Android's AVF/pKVM is the production precedent for the end state. The
   host Linux is a kernel we build (no modules, only the drivers we need)
   with `sv` as init, never a distribution.
3. **Rings, not calls.** A VM exit costs microseconds (more when nested). Every
   interface is shared-memory ring + doorbell so that work batches. Scene-graph
   diffs and GPU command buffers batch naturally.
4. **Cells run EL1-flat.** No EL0 inside the cell for now. The hardware boundary
   is the sandbox; the cell runtime is a library, not a kernel.
5. **Scene graph, not pixels.** See vocabulary. GPU-heavy apps get a surface
   node that references a texture they render into.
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
7. **Hot reload = state/code split.** A cell is a durable state Memory object
   plus a transient binary. Reload tears the VM down, boots a new one and
   maps the same state back. There is no schema migration: a stored type
   changes only by gaining fields and variants at an end, so a new binary
   reads what an earlier one wrote and an earlier one what a new one wrote.
   A change of what the data means is plain code in the program, and any
   other change of a stored type ends the cell at its start
   ([docs/lang.md](lang.md) 3, "A type that changed").
8. **Two halves of the address space: volatile and persistent.** See section 5
   and docs/m2.md.
9. **Language for the core: strict C11 (clang + lld). Decided.** `sv/` and `cell/` are C11 and assembly. One toolchain, and the ABI is
   literally C structs. The supervisor's untrusted-input parsing is the place
   where a safer language would pay off; that gets fuzzing and sanitizers in
   process mode rather than a second language. The app language is a
   separate question (section 7); apps are cross-compiled on macOS, and
   nothing in the OS depends on which language produced them.
10. **Third-party code policy.** None at the foundation: none in `sv`, in
    the cell runtime or in a cell. Interfaces are not code: Linux UAPI
    headers for ioctl numbers and structs, the Arm ARM, the KVM API
    document. The toolchain (clang, lld, llvm-objcopy) is a build
    dependency, not part of the system. Two things beside the foundation
    are not ours: the host's kernel, and Dawn, which `vzrun` links on the
    Mac (decision 6). Dawn arrives as a package of libraries and headers
    that a script of ours builds apart and that the build only fetches,
    by its hash, so that nothing of Dawn's own build system is in ours.

## 4) M0 — the smallest piece that proves the bet

M0 proves that "every app is a hardware VM and the whole ABI is hypercalls" is
viable, and measures the cost. It is one host program, one cell binary, one
ring, five operations, and a number.

Everything after it is built on it, and what this section fixes holds for
every cell: where RAM, the doorbell and the ring are, the protocol, the
first five operations, how a cell starts. `cell/sys.h` is the truth for
every shape and number; the milestones of section 6 say what each added.

### Components

```
garden/
  AGENTS.md
  docs/project.md               this file
  docs/concurrency.md   many cores, migration, replication, placement
  docs/hypercell.md     trees of cells that move together: names, the revision guarantee, transfer protocol
  cell/sys.h             the ABI, single source of truth, shared by sv and cell
  sv/                   host supervisor for Linux/KVM, freestanding C + asm
  cell/                 cell runtime, freestanding C + asm, linker script;
                        cell/sys.h is the interface shared with sv
  tests/hello.c          first app, links against cell/; tests.hello is its
                        twin in the app language (docs/lang.md)
  Makefile              clang + lld, produces sv and _build/tests/hello.bin
  docs/measurements/    numbers: an entry per measurement, with machine
                        and mode; README.md has what it costs now
```

### Guest memory map (IPA)

```
CELL_RAM_IPA    0x4000_0000          RAM, CELL_RAM_SIZE = 511 GiB, to 512 GiB: a memslot over
                                     the blocks the binary's word names (BINARY_RAM) and one over the
                                     boot state at the start, then one a unit at the cell's first
                                     touch, in order: 2 MiB, and more from 2 GiB on (RAM_UNITS)
BOOT_END        0x8000_0000          the end of RAM's first GiB, where the boot state ends
BOOT_BLOCK_IPA  BOOT_END - 0x200000  the first GiB's last block: 832 KiB that no memslot covers,
                                     the native stack's guard, then the boot state's memslot from
                                     STACK_BOTTOM; the page pool steps over the block
DOORBELL_IPA    0x0900_0000          no memslot, any write exits to sv (KVM_EXIT_MMIO)
RING_IPA        BOOT_END - 0x10000   64 KiB: 64-byte header + 1023 slots
BOOT_INFO_IPA   BOOT_END - 0x20000   written by sv before boot
CQ_IPA          BOOT_END - 0x30000   the completion queue: 16 events of one page, written by sv
STACK_TOP       CQ_IPA               the native stack, 1 MiB, grows down, set by cell _start
entry           CELL_RAM_IPA         binary loaded at RAM base, _start is the first byte
WINDOW_IPA      0x80_0000_0000       the window region, 256 GiB from 512 GiB: Memory objects
SPACE_WINDOW_IPA 0xC0_0000_0000      the space windows, 2048 of 2 MiB from 768 GiB
```

The first 512 GiB above the doorbell's GiB are RAM's to grow into. The
second 512 GiB of the 40 bits hold the window region for Memory objects
(docs/m1.md 2.5) and the windows of spaces (docs/m2.md 4). The data
stacks are virtual addresses from 1 TiB, past every guest-physical one
(docs/stacks.md 1).

At entry: EL1h, MMU off, caches off, x0 = BOOT_INFO_IPA, DAIF masked.

```c
struct sys_boot_info {
  uint64_t magic;              // SYS_BOOT_MAGIC
  uint64_t ram_ipa, ram_size;
  uint64_t ring_ipa, ring_size;
  uint64_t doorbell_ipa;
  uint64_t boot_cap;           // the Channel endpoint the cell was started with, 0 if none
  uint64_t heap;               // the cell's heap space (section 5)
  uint64_t store;              // the cell's default store space (docs/kv.md 5)
  uint64_t identity[2];        // the store's identity (docs/kvt.md 5)
  uint64_t sync;               // the Channel to the replicator, 0 without one (docs/kvr.md 5)
  uint64_t entry;              // 0, or the index SPAWN was given (docs/mailbox.md 6)
  uint64_t flags;              // SYS_CELL_DISCARD: a development start (docs/lang.md 3)
};

struct sys_slot {              // 64 bytes
  uint32_t op;
  uint32_t flags;              // 0 but where an op defines a flag
  uint64_t a, b, c, d, e, f;   // scalar args, pointers are IPAs into the cell's RAM
  int64_t  result;             // >= 0 ok or handle, < 0 error
};

struct sys_ring {              // 64-byte header, then slots
  uint32_t magic;
  uint32_t slot_count;
  uint32_t head;               // written by the cell: slots [tail, head) are pending
  uint32_t tail;               // written by sv after processing
  uint32_t cq_head;            // written by sv: events [cq_tail, cq_head) are unread
  uint32_t cq_tail;            // written by the cell after reading an event
  uint8_t  pad[40];
  struct sys_slot slots[];
};

struct sys_fault {             // written by the cell's exception handler
  uint64_t esr, elr, far, spsr;
  uint64_t x[31];
  uint64_t sp;
};
```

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
  participant C as cell (EL1 guest)
  participant K as KVM
  participant S as sv (host userspace)
  C->>C: write slot at head, head = head + 1, dmb ish
  C->>K: str to DOORBELL_IPA
  K->>S: KVM_RUN returns KVM_EXIT_MMIO (is_write, phys_addr in doorbell page)
  S->>S: for each slot in [tail, head): validate, perform, write result
  S->>S: tail = head
  S->>K: KVM_RUN
  K->>C: resume after the str
  C->>C: read result from the slot
```

Synchronous use: one slot, one doorbell. Batched use: many slots, one doorbell.
Same ring, same code. `sv` drains the whole ring before resuming the vCPU,
so there is no ordering subtlety beyond the `dmb`; only a `WAIT` parks the
cell, and what happens meanwhile comes back as events on the completion
queue (docs/m1.md 2.3, docs/mailbox.md 4).

### `sv` (host supervisor)

Freestanding static aarch64 Linux binary. `_start` in assembly, raw `svc #0`
syscalls (`sv/linux.h`). No libc, no dynamic linker, no host headers:
`sv/kvm_abi.h` and `sv/linux.h` carry copies of the needed definitions and the
build uses `-nostdlibinc`.

What it does for one cell:

1. `sv <binary>`; read the binary.
2. `open("/dev/kvm")` once for every cell, `KVM_GET_API_VERSION` must be
   12; then a cell's `KVM_CREATE_VM(0)`.
3. `mmap` RAM (anonymous, private) and commit it in parts, a memslot each
   with `KVM_SET_USER_MEMORY_REGION`: slot 0 for the boot state at RAM's
   end, and `CELL_RAM_MEMSLOT` for the blocks from `CELL_RAM_IPA` that the
   binary's word names (cell/sys.h, `SYS_CELL_RAM_SIZE` and `SYS_BINARY_RAM`;
   sv/cell.h). Align every memslot to 64 KiB so it works on 4K, 16K and
   64K host kernels (Raspberry Pi OS's default `kernel_2712.img` uses 16 KiB
   pages).
4. `KVM_CREATE_VCPU(0)`, `mmap` the `kvm_run` area (`KVM_GET_VCPU_MMAP_SIZE`),
   `KVM_ARM_PREFERRED_TARGET` on the VM fd, then `KVM_ARM_VCPU_INIT` on the
   vCPU fd with that target and no features.
5. `KVM_SET_ONE_REG`: `pc = CELL_RAM_IPA`, `x0 = BOOT_INFO_IPA`. The VM is
   whole from here, or nothing of it is left (`vm_make`).
6. Copy the binary to RAM base. Write `sys_boot_info` and the ring header.
7. Loop on `KVM_RUN`, switch on `exit_reason`:
   - `KVM_EXIT_MMIO` write inside the doorbell page: drain the ring. Reads
     return zero. A store to a space's window that is closed opens it
     (docs/m2.md 3). A load or store in RAM's GiB that no memslot covers,
     here or as `KVM_EXIT_ARM_NISV`, is a block's first touch, which gets
     its own memslot and runs again, or the guard below the native stack
     or a block past what the slot may have, handed back to the cell as an
     external abort (`KVM_SET_VCPU_EVENTS`; sv/cell.c, `ram_access`).
     Anything else: print and terminate.
   - `KVM_EXIT_SYSTEM_EVENT`: terminate.
   - `KVM_EXIT_INTR` / `EINTR`: continue.
   - `KVM_EXIT_FAIL_ENTRY`, `KVM_EXIT_INTERNAL_ERROR`, unknown: dump
     `pc`, `x0..x30`, `sp`, `pstate` via `KVM_GET_ONE_REG` and terminate.
8. On `EXIT`: print the cell's line with its code, exit count and wall time.

Many cells (docs/m1.md), each on a host thread (docs/m3.md), events through
the ring and a blocking `WAIT`, and persistence (docs/m2.md) came after M0.
Not there: an in-kernel GIC, timers and interrupts into a cell, more than
one vCPU in a cell, process mode.

### `cell` (cell runtime) and `tests/hello`

Freestanding C and assembly for `aarch64-unknown-none-elf`, compiled with
`-mgeneral-regs-only` (no FP/SIMD in the runtime), linked with a linker script
that puts `_start` at the first byte, then `llvm-objcopy -O binary`.

`_start`:
1. Keep x0 (boot info). Set `sp = STACK_TOP`. `.bss` is not zeroed: it
   is zero already, since `sv` gives a cell RAM that is zero outside the
   binary and the boot state (`cell/sys.h`, `SYS_CELL_RAM_SIZE`), and a
   page of it that the program never touches is one the host never backs.
2. Install the exception vector table (`VBAR_EL1`, 2 KiB aligned, 16 entries of
   0x80 bytes). Every synchronous exception or SError from the current EL saves
   `x0..x30`, `sp`, `ESR_EL1`, `ELR_EL1`, `FAR_EL1`, `SPSR_EL1` into an
   `sys_fault`, submits `PANIC`, then loops in `wfi`; but a translation
   fault in a data stack maps a page and returns (docs/stacks.md 4).
3. Enable the MMU with an identity map of the low half (`cell/mmu.S`).
   With the MMU off, memory is treated as Device memory: unaligned accesses
   fault and nothing is cached, which makes the benchmark meaningless.
   `TTBR0_EL1` maps the doorbell page as Device-nGnRnE and RAM as Normal
   write-back in 2 MiB blocks; the window region and the data stacks are
   filled at run time, and `TTBR1_EL1` is the persistent half (section 5).
   Every other address is invalid, so a wild access faults inside the
   cell. `T0SZ = 16`, 4 KiB granule, `IPS` = 40 bits, `MAIR_EL1` with
   attr 0 = `0x00` (Device) and attr 1 = `0xFF` (Normal WB). `tlbi
   vmalle1`, `dsb sy`, `isb`, then `SCTLR_EL1 |= M | C | I`, `isb`. The
   tables above those filled at run time are constants in the binary, and
   the enable sequence is assembly, since it runs before the MMU is on.
4. Call `cell_main(boot_info)`. If it returns, submit `EXIT(0)`.

Runtime API for apps (all in `cell/cell.h`):

```c
int64_t hcall(uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f); // one slot, one doorbell
void    hcall_push(uint32_t op, uint64_t a, ...);  // enqueue without ringing
void    hcall_flush(void);                        // one doorbell for everything queued
void    cell_write(const void* p, uint64_t n);     // WRITE
void    cell_exit(int64_t code);                   // EXIT
uint64_t cell_ticks(void);                         // CNTVCT_EL0 (isb before the read)
uint64_t cell_ticks_per_second(void);              // CNTFRQ_EL0
```

`tests/hello.c` (and `tests.hello`, its twin in the app language, which
prints the same lines and measures the same, lang_plan.md A4):
1. `cell_write("hello from cell\n")`.
2. Synchronous benchmark: 1,000,000 × `hcall(NOP)`. Report ns per round trip.
3. Batched benchmark: 1,000 batches of 1,000 pushed `NOP`s, one flush each.
   Report ns per operation.
4. Cross-check elapsed time against two `CLOCK` calls.
5. `cell_exit(0)`.

### Build

- `sv`: `clang --target=aarch64-linux-gnu -std=c11 -ffreestanding -nostdlib
  -nostdlibinc -fno-builtin -fno-stack-protector -fno-pic -O2 -Wall -Wextra
  -Werror`, linked with `-nostdlib -static -fuse-ld=lld -Wl,--no-pie`.
- `cell` + app: `clang --target=aarch64-unknown-none-elf
  -march=armv8.2-a+fp16+dotprod+rcpc+crypto -ffp-contract=off -std=c11
  -ffreestanding -nostdlib -nostdlibinc -fno-builtin -fno-stack-protector
  -fno-pic -O2 -Wall -Wextra -Werror -ffunction-sections -fdata-sections`,
  `cell/`'s objects with `-mgeneral-regs-only` too, linked with `-nostdlib
  -fuse-ld=lld -Wl,--gc-sections -T cell/cell.ld`, which keeps what
  `_start` reaches, then `llvm-objcopy -O binary`.
- The `Makefile` builds everything (AGENTS.md section 4). No cmake, no cargo.

Everything builds on macOS directly with Homebrew LLVM (`clang`, `lld`,
`llvm-objcopy`); nothing includes a host header. Only running `sv` needs
`/dev/kvm`.

### Acceptance

1. `make` succeeds with `-Werror`.
2. `./run.sh _build/tests/hello.bin` prints the greeting and both latency
   numbers and exits 0, on the Garden image on the Mac (nested). A Pi 5
   (native) waits for the Pi's milestone.
3. A deliberate fault in the app (load from address 0) prints a fault record
   with a sensible `ELR` and exits non-zero.
4. `sv` is static with no undefined symbols and no interpreter.
5. The numbers are recorded under `docs/measurements/` with machine, kernel,
   host page size, and whether nested.

Measured under nested virtualization on the Mac: about 30 µs per
synchronous round trip, which is the nested exit, and 33 ns per batched
operation (docs/measurements/README.md). Expected on the A76 natively:
single-digit microseconds per synchronous round trip.

## 5) Direction: volatile and persistent halves of the address space

Built in M2 (docs/m2.md). Written down here because it shapes the cell
runtime (two allocators, two page-table roots).

aarch64 already splits the virtual address space in two: `TTBR0_EL1` translates
`0x0000_0000_0000_0000..0x0000_FFFF_FFFF_FFFF` and `TTBR1_EL1` translates
`0xFFFF_0000_0000_0000..0xFFFF_FFFF_FFFF_FFFF` (48-bit VA, two separate page
table roots). Addresses like `0x1000_0000_0000_0000` are not valid VAs on this
architecture (bits 48..63 must be all zero or all one), so the split is:

- **Low half, TTBR0: volatile.** Code, stacks, scratch heaps, caches, decoded
  images, GPU staging. Rebuilt on every boot and every hot reload.
- **High half, TTBR1: persistent.** The app's document: the state that makes it
  a living document. Survives reboots. Mapped to NVMe.
- Test for "is this pointer persistent" is the sign bit: one instruction.

The design:

- Everything persistent is a **space**: an array of 2 MiB blocks with a
  128-bit id that `sv` assigns and a cell never makes up, so that `sv` owns
  the namespace and can renumber a space and tell its holders if two stores
  ever meet with the same id. A cell maps a space by capability: `sv` maps
  the blocks' pages into the cell's stage 2 at 2 MiB IPA windows and the
  cell runtime maps each window with one level-2 block entry in its TTBR1
  tables.
- A cell's **heap** is the space mapped at the fixed base of its high half,
  block i at the base plus i times 2 MiB, the same in every cell and every
  run. Pointers inside the heap are raw pointers and a graph of records is a
  graph of pointers, with no swizzling and no relocation. A cell maps exactly
  one heap and no pointer leaves it: other spaces hold bytes, are mapped
  where the runtime likes, and are named from the heap by id. There is no
  global persistent address space: the heap is the document, the binary is
  the program, and two cells share a pointer graph by sharing a heap.
- **Spawn chooses the heap**: new, shared with another cell, or a
  copy-on-write fork of one, which content-addressed revisions give for
  nothing. Other spaces a child may open are capabilities granted at spawn.
- Spaces live in `sv`'s own layout on a block device (a virtio-blk image
  now, NVMe later), format version 3 ([docs/store.md](store.md)): a space
  is an object, a hash tree of its pages shaped like a page table whose
  top hash names its state; the table of objects and the index of their
  ids are objects too, written twice, and free space is a bit a page. A
  block is loaded at the first access to it and evicted when clean.
- **Commit, not msync.** Persistence is explicit: `COMMIT(spaces)` on
  request, on quiesce, before hot reload. `sv` knows the dirty blocks by
  write protection: every mapping of a block is read-only at stage 2 until
  the cell's first write to it, one exit (`KVM_MEM_READONLY`; docs/m2.md
  3), and closes again at the commit. `sv` writes the pages of every
  dirty block that changed and the nodes above them, then flips the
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

Constraints that bound this: the KVM IPA space defaults to 40 bits (1 TiB),
so the amount of persistent data *mapped at once* per cell is bounded (4 GiB
of windows in M2); the high half is 47 bits per cell, of which the heap
reserves 1 TiB; 2 MiB, the block, is the unit of dirt and of writing, so the
host page size (16 KiB on Raspberry Pi OS by default) does not enter.

## 6) Milestones after M0

M1 to M6, K1 to K6 and B2 are built. M7 and the source graph are being
built. Persistent memory that need not be resident, process mode and
what follows them are not started, and neither is what the vision asks
beyond the source graph of one instance (item 13).

1. **M1** Garden boots on its own and cells talk. Mac only: a kernel we build
   (stable Linux, from `tinyconfig`, built on the Mac by `linux/build.sh`)
   plus an initramfs with `sv` as `/init`, booted by Virtualization.framework
   with nested virtualization. Then two cells: a capability table, Memory
   objects mapped by both, Channels that carry payloads and capabilities, and
   a `WAIT` operation so a cell sleeps until an event arrives. No vGIC and no
   interrupts into cells: every event enters through the ring. The full
   specification, acceptance criteria and order of work are in
   [docs/m1.md](m1.md). The Raspberry Pi 5 is a later milestone.
2. **M2** Persistent blocks: TTBR1 half, a block store on virtio-blk,
   commit via write protection in transactions, reboot and the state is still
   there. The specification is in [docs/m2.md](m2.md).
3. **M3** Cells on host threads: one thread per cell, scheduled by the
   kernel across the cores, one lock in `sv`. The specification is in
   [docs/m3.md](m3.md).
4. **M4** Scene graph compositor as a cell holding the Display; apps
   submit nodes over rings. The specification is in
   [docs/m4.md](m4.md).
5. **M5** Input routing by capability. The specification is in
   [docs/m5.md](m5.md).
6. **M6** Garden from the outside: an agent port carrying typed records,
   a gateway cell with the agent's capabilities, live input, cells
   loaded, paused and stopped at run time, the inspector over `sv`'s tables
   (cells, capabilities, spaces) and the compositor's scene tree, and
   `garden`, the Mac program that boots instances and speaks MCP for it,
   so that Claude Code drives a running Garden without a screenshot.
   The specification is in [docs/m6.md](m6.md).
7. **K1, K2, K3, K4, K5, K6** The key-value store on a space: the
   copy-on-write B+tree with snapshots and forks as a library in the cell
   runtime ([docs/kv.md](kv.md)), kvdb's prolly tree on it for
   diff and merge ([docs/kvt.md](kvt.md)), sync between
   Gardens ([docs/kvts.md](kvts.md)), the replicator, a system
   cell that keeps every store in step with the peer's
   ([docs/kvr.md](kvr.md)), and page revisions in the store
   under them, so that a transaction costs the pages it changed
   ([docs/revisions.md](revisions.md)), and snapshots that
   share the pool with the live blocks and a root hash in the meta page,
   so that the replicator's reads cost nothing
   ([docs/snapshots.md](snapshots.md)).
8. **B2 Mailbox Channels and SPAWN** The Channel becomes a mailbox: one
   queue per direction with any number of holders, closed by the count of
   capabilities with SEND or RECV, a buffer depth set at creation, a
   TAKEN event that completes an unbuffered send, a pull that lets two
   cells receive from one queue, capabilities that move with a message
   and WRITE exclusive by construction, and `SPAWN`, a cell from the same
   binary with an entry index and a first message, ended by dropping its
   Cell capability. The app language's channels across cells
   ([docs/lang.md](lang.md) 4) are built on it. The specification is
   in [docs/mailbox.md](mailbox.md).
9. **M7** WebGPU for cells, and the compositor on the GPU: Dawn in
   `vzrun`, a ring in guest memory to it, a `gpu` cell, a client of
   Dawn's wire in the app language, and the compositor written in the
   language and drawing with it and with nothing else: the software
   renderer and the 2D display path, a virtio-gpu device with DRM in
   `sv`, are gone, and `sv`'s Display is in memory. The display on
   hardware will want that DRM code again: [docs/m4.md](m4.md) 2 names
   the commit that has it. The plan, and what of it is built, is in
   [docs/m7.md](m7.md).
10. **Persistent memory bounded by storage.** A block of a space takes
    a unit of `sv`'s block pool from the first access through a window
    that maps it, and gives it back when a load finds the pool short
    and the block is clean (docs/revisions.md 3, "The pool"); that part
    is built. Block 0 of a space takes a small unit, one of 512 on the
    host's small pages that holds the block's pages that are not zero,
    so that a small object costs what it touches; every later block a
    huge unit of 2 MiB, for every cell together, the units half of what
    the machine holds at startup and never fewer than 512. What is not
    built is the rest of this item: a block with writes not yet
    committed stays in its unit, so what all cells have written and not
    committed is bounded by the pool, and a space's by what one commit
    writes, 1,024 blocks, and a first access that finds every unit dirty or
    pinned ends its cell with a message. The pool keeps its size and
    what it holds: a clean block read once stays in memory a cell wants
    until a load evicts it, and a free huge unit keeps its pages for the
    next block, so the pool holds what it held at its fullest, up to
    half the machine. Giving that memory back to cells that find no
    room is a design of its own: the free units' pages first, which
    cost no memslot, then clean blocks, whose eviction deletes memslots
    under `sv`'s lock. Until that
    is built, the cells charged to one slot may hold half of each kind's
    units dirty (`SYS_DIRTY_SHARE`), the store that would pass it ends
    the storing cell, and a space's writes not yet committed go with its
    last capability, or its last but the replicator's, so that a program
    that never commits is ended
    itself and leaves the other half to the rest. A share of the pool
    for each cell is the wrong bound past that step: what limits a
    cell's persistent memory is the machine's storage, and RAM is a
    cache of it. The design, with no specification yet:
    - **An address is a name, not a reservation.** The persistent half
      is all that `TTBR1_EL1` translates, 256 TiB, and a root reserves
      address space as a data stack does. What a cell has mapped at one
      moment is its windows, one memslot each and so at most about
      32 GiB under KVM's 32,767 memslots a VM, which the runtime
      recycles, the least recently used first.
    - **RAM is a cache.** A window may exist without a unit, a block's
      unit is loaded at the window's first access, and a clean block is
      evicted when the pool is short: built, in `sv` alone, the oldest
      clean block loaded the first to go (sv/space.c, `unit_take`;
      docs/measurements/demand-loading.md). A block with writes not yet
      committed leaves RAM too, to places no committed state reaches, so that
      RAM does not bound what a cell writes between commits. No cell
      has a share of the block pool then, and `SYS_DIRTY_SHARE` goes.
      `MAP` goes with this step, since a mapping is then address space
      and nothing else; `MEM_CREATE` stays, for the volatile buffers a
      cell hands to another.
    - **Growth waits, for a bounded time.** An object grows when it
      needs more of the local store than it has: a store into a page it
      never had, or a commit's pages beside those they replace, until
      the flush that frees those. `sv` finds
      both at the cell's first write to a block in a transaction. It
      first evicts from the drive what no cell has open and another
      machine holds; when that frees nothing the cell ends with a
      message that names the root. It never waits on the network.
    - **Names.** What a program keeps is named in one namespace with
      the source graph, under the name its cell was started with
      ([docs/lang.md](lang.md) 3, "Persistent roots").

    Open: the unit held in RAM past an object's first block, 2 MiB
    today, where a smaller one costs a stage-2 fault a page and saves
    RAM for objects that touch few pages of a block
    (docs/measurements/pool-small-block-zero.md); a small unit's
    level 1 node, 20 KiB whatever the block holds, which bounds how many
    small objects can be loaded at once; the order evictions go in,
    first in first out today, since `sv` sees no access bits; and
    `sv`'s walk of every window at every commit, which has to become a
    count of the open ones.

    The store's format for all of this is version 3
    ([docs/store.md](store.md)), planned in
    [docs/store_plan.md](store_plan.md), whose steps 1 and 2 are built:
    `sv`'s store ends at objects, an object is a hash tree shaped like
    a page table whose top hash names its state, a small object takes
    its pages of the drive and no extent, the store's own records are
    written twice and there is no parent revision, and a clone copies
    one pointer. Not built: an object's owner and its deletion, more
    objects than the 16,382 the core holds in memory, and the key-value
    store giving pages back.
11. **Process mode** for the cell ABI (same binary runs as a host process with
    a trampoline instead of a doorbell) when CI or non-nesting Macs need it.
12. **The source graph and boot by hash.** The app language's source as
    a graph in a store with its history, an init cell that holds the
    root capabilities in place of `sv`'s role options, binaries cached by
    the hash of what they were compiled from, and the compiler's front
    end in a cell with the host's C compiler behind a port. The
    specification is in [docs/source.md](source.md), the steps in
    [docs/source_plan.md](source_plan.md). It builds the graph of one
    instance, its meeting with a second instance's, and the loop in
    which a person changes a program and tries it where they are.
13. **Accounts, the global source graph and "Add by hash...".** What
    the vision asks beyond item 12, with no design yet and nothing
    started; section 7 has the questions a design answers first. The
    parts that exist to build on:
    - **Sync.** The replicator keeps every tree store of an instance in
      step with a second instance's, a store whose owner is not running
      among them ([docs/kvr.md](kvr.md)). It pairs two instances by a
      socket on one Mac, and knows no account and no third instance.
    - **Content names.** A source object is named by the SHA-256 of its
      bytes and hashed when it is read, so it can come from anywhere and
      be checked ([docs/source.md](source.md) 4). A program is named by
      its code hash, which covers all it reaches
      ([docs/source.md](source.md) 3); a start takes the hash of a
      binary's bytes today and a program's hash from source_plan.md G2.
      Nothing fetches an object by its hash yet
      ([docs/blobs.md](blobs.md)).
    - **A list of what can be started.** Each instance derives the apps
      of its tree into an index ([docs/source.md](source.md) 11), which
      a launcher is to read. An account's index, and what adding a hash
      puts in it, is not that index yet.
    - **Reload.** A cell's state is kept under the name it was started
      with and outlives every change of its code (decision 7), so a
      cell replaced by a new build of its program finds its state: the
      step that does it on one instance is source_plan.md G3.
14. **Later, maybe:** a code generator of our own in the toolchain cell,
    so that nothing is compiled outside Garden.

## 7) Open questions

- **What the vision leaves to design** (section 6, item 13). None of
  these is decided:
  - **What an account is.** How a person has one, how an instance comes
    to be an account's, and what tells an account's data from a
    device's own: a space is to say whether it is local or synced
    (section 5), and today a store is synced when its root 0 is a tree
    and never otherwise (docs/kvr.md 3). A store's id derives from the
    name its cell was started with, the same on every instance, and two
    instances are paired by whoever joins their sockets.
  - **Where the global graph is, and how a hash finds its bytes.** An
    instance holds its whole graph in its own store, and sync carries a
    tree's entries between two instances; nothing asks anyone for the
    object of a hash.
  - **Which hash is sent.** A program's hash is a code hash: it names
    what the program does, with its names erased, and names no object of
    the graph. An object of the graph is named by its content, and a
    definition's text refers to others by their full names, which mean
    something only under a root namespace. So what "Add by hash..."
    takes, and how the graph gives the source and all it depends on
    under it, is to be designed.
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
- **Rust or Zig for `sv` later?** Rust (`no_std`, zero crates) would pay off
  on untrusted-input parsing in `sv` and on typed persistent pointers, and
  fights the persistent-memory model (ownership assumes one process lifetime).
  Zig's explicit allocators fit the two-allocator model well but the language
  still moves. Only with evidence from fuzzing.
- **Multiple vCPUs per cell** or single vCPU with async rings. Start single;
  see `docs/concurrency.md` for why and for what must stay true so that cells
  can move between machines.

## 8) Risks

- A chatty ABI makes everything slow. Rings and batching are the design
  answer; M0's numbers are the test.
- Nested virtualization on the Mac adds exit overhead and needs M3+ with macOS
  15+. Process mode is the fallback for dev machines that cannot nest.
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

- **Mac (M3 or later, macOS 27 or later):** our own kernel (stable Linux,
  built on the Mac by `linux/build.sh`) + initramfs booted directly by
  Virtualization.framework with nested virtualization on. No distribution;
  the one disk is the store's image, in `sv`'s own layout. `sv` is
  cross-compiled on the Mac and includes no host
  headers (`sv/kvm_abi.h`, `sv/linux.h`).
- **Raspberry Pi 5, M0:** Raspberry Pi OS 64-bit. The default kernel
  (`kernel_2712.img`) uses 16 KiB pages; KVM is enabled. Verify `/dev/kvm`
  exists. NVMe via the PCIe connector for the persistence work later.
- **Raspberry Pi 5, later:** our kernel + initramfs on the SD card, named
  in `config.txt` (`kernel=` and `initramfs ... followkernel`), built from
  the Raspberry Pi kernel tree with our own config. Not before M1 is done.
- **Toolchain:** clang, lld, llvm-objcopy. The build's other dependencies
  are in AGENTS.md section 5.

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
