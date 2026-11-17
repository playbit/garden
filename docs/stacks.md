# Data stacks in the cell runtime

Status: built, the B1 step of [docs/lang_plan.md](lang_plan.md). The
design it implements is [docs/lang.md](lang.md) section 3: a program has
a fixed number of data stacks, each a region of address space with a
bump pointer, and generated code bumps a stack's top and writes with no
check because the runtime maps the page on the first touch. This note
says where the stacks are, what tables map them, where the pages come
from, what the fault path does and what it costs. The Arm Architecture
Reference Manual (DDI 0487, "the Arm ARM") is cited by section title
wherever the code depends on it, and the same citations are in the code.

The runtime side is Tier A (AGENTS.md 2.6) and high blast radius: the
exception vectors and the stage-1 tables under every app.

## 1) The layout

```mermaid
flowchart TB
  subgraph low["TTBR0, the low half: 48-bit VA#59; a level-0 entry is 512 GiB, a level-1 entry 1 GiB"]
    subgraph e0["level-0 entry 0: its level-1 table"]
      DEV["entry 0: 0x0900_0000 the doorbell page, Device"]
      RAM["entries 1 to 511: 0x4000_0000 RAM, 511 GiB, identity-mapped: the first GiB as 2 MiB blocks, each GiB after it a block of 1 GiB#59; binary, .bss, the page pool, and at the first GiB's end the native stack (1 MiB), the CQ, boot info, ring"]
    end
    subgraph e1["level-0 entry 1, from 512 GiB: its level-1 table"]
      WIN["entries 0..255: 0x80_0000_0000 the window region, 256 GiB#59; Memory objects as 2 MiB blocks and 4 KiB pages, in tables from the page pool"]
      E1["entries 256..511: invalid"]
    end
    subgraph e2["level-0 entry 2, from 1 TiB: the stacks' level-1 table"]
      S0["entries 0 and 1: stack 0 at 0x100_0000_0000, 2 GiB usable, 4 KiB pages mapped on first touch"]
      G0["entries 2 and 3: the guard above stack 0, 2 GiB never mapped"]
      S1["entries 4 and 5: stack 1 at 0x101_0000_0000"]
      G1["entries 6 and 7: its guard"]
      SK["entries 4k and 4k + 1: stack k at 1 TiB + 4k GiB, k &lt; 64#59; entries 254 and 255 are the last guard"]
      E["entries 256..511: invalid"]
    end
  end
  POOL["the page pool: RAM pages from the end of .bss to RAM's end, but the boot state's block, handed out one at a time from the lowest up, taken back by trim"]
  POOL -- "a page mapped a second time, with RAM's attributes" --> S0
  POOL --> S1
  POOL --> SK
```

- **Stack k is 2 GiB of VA at `SYS_DATA_STACK_VA + k *
  SYS_DATA_STACK_STRIDE`**, 1 TiB + 4k GiB: entries 4k and 4k + 1 of the
  level-1 table that level-0 entry 2 of the low half points at, with
  entries 4k + 2 and 4k + 3 left invalid as a 2 GiB guard; k < 64, so
  the stacks and their guards are entries 0 to 255 of the 512. 2 GiB, so
  that one value can grow that large. 1 TiB is past every guest-physical
  address a cell has, 40 bits of them, so no identity mapping of the low
  half is ever in the stacks' way, whatever RAM and the window regions
  come to be; and a stack whose base is a multiple of its stride, a power
  of two, makes the fault handler's lookup three shifts.
- **The guard is as wide as the stack.** Generated code stores past a
  value's length with no check, and an element can be as large as a
  stack holds, so a store to any byte of an element that begins inside
  the stack lands in the stack or in its guard, never in the next stack.
  A guard is two invalid entries and costs nothing.
- **These are virtual addresses through TTBR0 that map RAM pages a second
  time.** The identity convention of the low half, VA equals IPA, holds
  for RAM, the doorbell and the window region only; a stack page's IPA is
  a RAM page's, somewhere in the pool, and the address a program holds is
  the stack address. M2's `SYS_SPACE_WINDOW_IPA`, 2048 windows at IPA
  768 GiB, is a different thing: an IPA that the high half's block entries
  point at, which sv backs with memslots, and which no low-half entry
  names.
- **The attributes are RAM's** (`cell/mmu.S`, `RAM_BLOCK`), as page
  descriptors: Normal write-back, inner shareable, access flag set, read
  and write at EL1, with execute never, since a data stack holds data.

## 2) The tables

A level-1 table in `.bss.pgtable`, filled by `cell_init` with the three
fixed entries plus one level-2 table page from the pool per declared
stack, cannot be built: the level-1 table is on the walk of every address
from the instruction after `cell_mmu_enable` turns the MMU on, and
`cell/start.S` touches no memory before that, so a level-1 table in
`.bss` would be zero when the first walk reads it. Filling it before the
MMU is on would give up the cache-coherency argument `cell/mmu.S` makes
(stores with stage 1 off bypass the caches, and the walker reads with
the cacheable attributes of `TCR_EL1`); switching `TTBR0_EL1` to a
second table after the MMU is on would add a table switch to the boot
for no gain. Two shapes remain:

| | constant level-1, 128 level-2 tables in `.bss.pgtable` | constant level-1 whose stack entries `cell_init` writes at run time, level-2 pages from the pool |
|---|---|---|
| `.bss` | 512 KiB of address space, zero as `sv` gave it like the rest and backed by the host only where a stack is used | nothing |
| pool pages | none | one per declared stack |
| startup work | none | one store per declared stack, a `dsb` |
| the promise in `cell/mmu.S` | unchanged: every table down to a level-2 table filled at run time is a constant in the binary, and nothing in `.bss.pgtable` is read before the runtime fills it | the level-1 table becomes a constant with holes the cell fills, written by the cell after boot |
| the handler's lookup | the level-2 table of stack k is `cell_l2_stack[k]`, an address the assembler knows | a load of the level-1 entry, or a side table |
| an undeclared stack's range | faults at level 2 (its level-2 table is zero); the handler refuses it by the count | faults at level 1, no count check |

**Decision: the first.** The level-0 table, with its three entries, and
two of the level-1 tables under them stay constants in `.rodata.pgtable`:
the first, with the doorbell's table, the table of RAM's first GiB and a
block entry for each GiB of RAM after it; and the stacks' own, which
for every k < 64 has entries 4k
and 4k + 1 pointing
at `cell_l2_stack[k]`, two zero level-2 tables side by side in
`.bss.pgtable`, one for each GiB of the stack, and entries 4k + 2 and
4k + 3 zero. 512 KiB of RAM's address space, backed where a stack is
used, buys a handler with no run-time level-1 state, a promise that
stays what it is, and one fewer thing `cell_init` does. The per-stack
level-2 tables are the heap's pattern (`cell_l2_heap`). The window
region's level-1 table is zero in `.bss.pgtable`, and its level-2 and
level-3 tables are pool pages taken when a mapping first needs one
(cell/mmu_window.c).
Level-3 tables are pool pages, taken at the first touch of each 2 MiB of
a stack, zeroed when taken since a page from the pool may hold what its
last user left, and returned when a trim empties them: at most 1,024 a
stack live at once, one for each 2 MiB of its 2 GiB that holds a page,
65,536 in all, every entry of the 128 level-2 tables. A program that
touches one page in each 2 MiB has a table for each of those pages,
which is 131,072 pages of the pool, a table and a page each, 512 MiB.

The Arm ARM sections the tables depend on: "VMSAv8-64 translation table
descriptor formats" (a table descriptor is bits[1:0] = 0b11 with the
next table's address in bits[47:12]; a level-3 page descriptor is
bits[1:0] = 0b11 with the output address in bits[47:12] and the
attributes `cell/pgtable.h` names) and "Translation table walks" (a
store to a descriptor reaches the walker after a `DSB`).

## 3) The pool

Free RAM is every page from the end of `.bss`, rounded up to a page, to
RAM's end at 512 GiB, but one block: the last of RAM's first GiB,
`SYS_BOOT_BLOCK_IPA`, whose first 832 KiB guard the native stack below
`SYS_STACK_BOTTOM` and whose rest is the boot state. The pool steps over
it. The native stack is exactly 1 MiB (`SYS_STACK_SIZE`): `cell/cell.ld`
asserts that the binary and `.bss` leave at least `SYS_POOL_MIN`, 1 MiB,
of pool below that block, and the binary's word (`SYS_BINARY_RAM`) names
the blocks the binary, `.bss` and that megabyte of pool take, which `sv`
commits at the start; the pool's units past them `sv` commits at the
cell's first touch of each, and only the next one (section 6). So what
ends a growing stack is `sv`'s refusal, for the slot's share or the
machine's room, and not the pool's end, which no machine reaches.

```
0x4000_0000  the binary: .text (the vectors), .rodata (the constant tables), .data
             .bss, with the 128 level-2 tables in it: zero
             as sv gave it, zeroed by no one, backed where it is touched
__bss_end    the pool: free pages, handed out upward
0x7FE0_0000  SYS_BOOT_BLOCK_IPA: the native stack's guard, no memslot
0x7FED_0000  SYS_STACK_BOTTOM: the native stack, 1 MiB
0x7FFD_0000  SYS_STACK_TOP = the CQ, then the boot info, then the ring
0x8000_0000  SYS_BOOT_END: the pool again, to
0x80_0000_0000  SYS_CELL_RAM_END, 512 GiB
```

- **A bump and a stack.** A page number is the page's index in RAM,
  IPA minus `SYS_CELL_RAM_IPA` over 4 KiB. The pages never handed out
  are `[pool_next, pool_end)`, handed out from the lowest up, so that a
  growing stack walks RAM upward through blocks the cell has not touched
  yet, which is what the first-touch measurement wants to see. The
  pages a trim gives back are a stack, taken from first, the last given
  back the next out. The stack is kept in pages given back: a chunk is
  one such page, its first word the address of the chunk under it and
  the next 511 the addresses of pages given back; a page given back
  when the top chunk is full becomes the top chunk, and a chunk whose
  entries are all taken is the next page out itself. Every word a chunk
  holds is a page's address or 0, an invalid descriptor, which matters
  for a level-3 table a trim gives back while a walker may still hold
  it. `cell_stack_init` sets `pool_next` and nothing else: no cell's
  start writes anything here, and a program that never trims touches
  nothing of it. Decision: not an array of every free page, filled at
  the start, as it was: 32 KiB for 64 MiB of 16-bit numbers that every
  cell wrote, eight of the host's faults where a slot's pages are small,
  and numbers that no longer fit 16 bits past 256 MiB. Not an array of
  the pages given back, four bytes a page of RAM, which starts the pool
  that much later; not a list through every page given back, which
  stores into each and made a trim three times as slow; and not a
  bitmap, lowest first, which grew a stack after a trim a third more
  slowly than last in, first out (cell/stack.c says the numbers).
- **Every page in RAM is zero until the cell writes it** (sv's RAM is
  zero-filled), so a page handed out for the first time is zero. A page
  handed out again holds what its last user left. A data page is not
  zeroed: nothing reads a byte above a stack's top, and the language's
  checks keep generated code from reading before writing. A page taken
  for a level-3 table is zeroed, since the walker reads all of it.
- **One page per fault**, `SYS_DATA_STACK_PAGES_PER_FAULT`, set by the
  measurement in section 7; the handler is written for n, mapping the
  faulting page and the n - 1 after it that are not yet mapped and still
  inside the stack.
- **Running out ends the cell** with a line naming the stack and the
  depth of the touch, written with `WRITE` from inside the handler
  (the ring and the doorbell are RAM and a device page, both mapped),
  before the record path: the fault record that follows carries the
  touch's address and instruction.
- **So does a block `sv` refuses.** A page of the pool in a block not
  yet committed is committed at its first touch, the program's store
  into the stack or the handler's zeroing of a level-3 table, after
  `sv` has asked the slot's share and the machine's room (section 6).
  When either says no, `sv` hands the store back as a synchronous
  external abort, ESR_EL1's DFSC 0b010000, and the record path's
  `cell_stack_refused` writes `cell: stack k: sv has no RAM for byte
  n` before the fault record: k and n from `FAR_EL1`, the stack's
  address, or, when the abort came inside the page-in, where `FAR_EL1`
  is the table page's RAM address, from `cell_paging_far`, the address
  the page-in was paging in. The vectors take such an abort at that
  depth to the record path, not the last resort, since the ring is not
  what failed (cell/vectors.S, section 4). The record is then the
  page-in's: its ELR and registers are those of the handler's store,
  since the page-in saves neither `ELR_EL1` nor `SPSR_EL1` of the touch,
  and the instruction that grew the stack is in no record.

## 4) The fault path

```mermaid
flowchart TB
  E["any exception: cell_fault_entry#59; x0 and x1 stashed in TPIDR_EL1 and TPIDR_EL0"] --> D{"cell_fault_depth nonzero?"}
  D -- yes --> SV{"EC = 0x25 and DFSC = 0x10, an external abort: an access sv refused?"}
  SV -- no --> LAST["head = tail, empty doorbell#59; sv dumps the registers and ends the cell"]
  SV -- yes --> REC
  D -- no --> EC{"ESR_EL1.EC = 0x25, Data Abort from the current EL#59; and DFSC a translation fault at level 2 or 3?"}
  EC -- no --> REC["the record path: every register, ESR, ELR, FAR, SPSR into cell_fault_record#59; cell_fault on its own stack#59; PANIC"]
  EC -- yes --> FAR{"FAR_EL1 - 1 TiB: bit 31 clear (not a guard)#59; and (offset &gt;&gt; 32) &lt; cell_stack_count?"}
  FAR -- no --> REC
  FAR -- yes --> SAVE["x0..x18 and x30 on the native stack, 160 bytes#59; depth = 1"]
  SAVE --> C["cell_stack_fault(far) in cell/stack.c: a level-3 table page from the pool when the level-2 entry is invalid, then one page per fault, dsb ishst"]
  C -- "mapped" --> RET["depth = 0, registers restored, eret: the instruction retries"]
  C -- "the pool is empty" --> MSG["WRITE: stack k, byte n, the pool is empty"] --> REC
```

- **Classification before any memory access through SP.** The record
  path writes its record through `adrp` addresses and only then
  moves to its own stack, because the faulting code's stack may be the
  problem. The fast path keeps that: with x0 and x1 in `TPIDR_EL1` and
  `TPIDR_EL0` (unused otherwise: there is no EL0 and no thread-local
  storage), it reads `ESR_EL1` and `FAR_EL1`, and only a fault that is a
  stack page-in touches the native stack. A fault in the prologue that
  pushes the registers would be a second exception with `FAR` outside
  the stacks and `cell_fault_depth` still zero, which takes the record
  path.
- **What is a stack page-in.** Arm ARM, "ESR_EL1, Exception Syndrome
  Register (EL1)": `EC`, bits[31:26], is 0b100101 for a Data Abort taken
  without a change in Exception level; "ISS encoding for an exception
  from a Data Abort": `DFSC`, bits[5:0], is 0b000100 to 0b000111 for a
  Translation fault at level 0 to 3. A touch in a declared stack's 2 GiB
  whose 2 MiB has no level-3 table yet is level 2, and one whose page is
  not mapped is level 3, so the test is `DFSC & 0b111110 == 0b000110`.
  A touch in a guard is a translation fault at level 1 (the level-1
  entry is invalid) and takes the record path on the `DFSC` test alone;
  a touch in an undeclared stack's 2 GiB is level 2, and the count test
  refuses it. "FAR_EL1, Fault Address Register (EL1)" holds the faulting
  virtual address of a synchronous Data Abort taken to EL1. The stack
  index is (`FAR` - 1 TiB) >> 32 and the guard bit is bit 31 of the
  same difference; an address below 1 TiB wraps to a huge index, and an
  address above the last stack is an index of 64 or more, so one
  unsigned compare against `cell_stack_count`, which `cell_init`
  asserted is at most 64, refuses both.
- **Entry and return.** Arm ARM, "Exception entry": `ELR_EL1` holds the
  preferred return address, which for a synchronous Data Abort is the
  address of the instruction that faulted; `SPSR_EL1` holds `PSTATE`,
  the condition flags included, and `PSTATE.DAIF` is set on entry.
  "Exception return": `ERET` restores `PC` from `ELR_EL1` and `PSTATE`
  from `SPSR_EL1`, and is a context synchronization event. So the
  handler may use the flags and need not save them, and the retry of the
  instruction is the hardware's.
- **The save set.** The page-in is C, `cell_stack_fault` in
  `cell/stack.c`, so the handler saves what C may clobber: x0 to x18
  (x16 and x17 are the linker's scratch, x18 is a temporary on this
  target) and x30, the link register `bl` overwrites; x19 to x29 and
  `SP` are callee-saved and come back as they were. The runtime is built
  with `-mgeneral-regs-only`, so the app's SIMD and floating-point
  registers are untouched, as are `ELR_EL1`, `SPSR_EL1`, `ESR_EL1` and
  `FAR_EL1`: the doorbell store of an out-of-pool `WRITE` leaves the cell
  at stage 2 and takes no EL1 exception.
- **The page-in.** The level-2 entry of the touched 2 MiB: when invalid,
  a page from the pool is zeroed and installed as a level-3 table. The
  level-3 entry of the touched page is asserted invalid (the fault said
  so, and a nonzero invalid entry would be a runtime bug), and a page
  from the pool is installed as a page descriptor with RAM's attributes.
  `dsb ishst` makes the descriptors visible to the walker. No TLB
  maintenance: Arm ARM, "General TLB maintenance requirements": a TLB
  never holds an entry that would generate a Translation fault, so there
  is no stale entry to remove; and "Using break-before-make when
  updating translation table entries" requires the sequence only when a
  valid entry is changed, never for an invalid entry becoming valid.
- **A fault inside the handler** sees `cell_fault_depth` nonzero and
  takes the last-resort path: the ring may be the problem, so
  the cell rings an empty doorbell and sv terminates it with a register
  dump. An access of the handler's that `sv` refused is not such a
  fault: a block of RAM it would not commit, or a frame of the
  handler's C below the native stack, in the guard (cell/sys.h,
  `SYS_BOOT_BLOCK_IPA`), comes back as a synchronous external abort,
  `DFSC` 0b010000, and takes the record path at either depth, in a
  stack's page-in and in a space slot's (cell/mmu_space.c). It cannot
  loop: `sv` ends the cell at its next touch of RAM not committed.
- **Nothing on this path allocates or calls sv.** The pool's chunks,
  the tables and the stack data are RAM; the only `WRITE` is the one before
  the cell ends. A page's first touch in a block not yet committed leaves
  the cell for `sv` at stage 2, below the handler and unseen by it
  (section 6).

## 5) The API

In `cell/cell.h`, implemented in `cell/stack.c`:

- **`const uint32_t cell_stack_count`**: how many stacks the program
  uses, 0 to `SYS_DATA_STACKS_MAX`. A program defines it; the emitter
  defines it from the count `lang/stacks.c` computes (A5, `lang/emit.c`).
  **Decision:**
  `cell/stack.c` defines it weak with the value 0, so that a C app that
  declares no stacks needs nothing; an app that defines the symbol
  overrides the weak definition at link time, one of the runtime's two
  weak symbols, with `cell_starts_itself` (cell/hcall.c). The
  alternative, every C app defining the symbol, is a line in every app.
- **`cell_stack_base(k)`**: the base address of stack k, asserting k
  below the count. The emitter may compute `SYS_DATA_STACK_VA + k *
  SYS_DATA_STACK_STRIDE` itself; the function is for C apps.
- **`cell_stack_trim(k, top)`**: unmaps every page of stack k above
  `top`, a byte offset from the base (the page holding byte `top - 1`
  stays; `top` 0 unmaps everything), and returns the pages to the pool,
  with every level-3 table that is left empty. Valid to invalid: the
  entries are zeroed, `dsb ishst`, `tlbi vaae1is` by VA for every page
  unmapped (Arm ARM, "TLB maintenance instructions": by VA, all ASIDs,
  EL1&0 regime, Inner Shareable, at every level of lookup, so that a
  cached table entry of a freed level-3 table goes too; the last-level
  form `vaale1is` would leave it), then `dsb ish` and `isb` ("Ordering
  and completion of TLB maintenance instructions"). The scan is bounded
  by the stack's high-water mark, one past the highest page it ever had
  mapped since its last trim, not by the stack's size, and the TLB is
  invalidated only in the 2 MiB of that span that had a level-3 table,
  every page of each, 512 invalidations and about 58 µs: a trim costs by
  the 2 MiB of the stack that held a page and not by how far apart they
  lay, and 124 ns a page for a stack filled page after page
  (docs/measurements/trim-span.md).
- **The fixed limits** in `cell/sys.h`, each with its reason:
  `SYS_DATA_STACKS_MAX` 64, `SYS_DATA_STACK_SIZE` 2 GiB,
  `SYS_DATA_STACK_STRIDE` 4 GiB, `SYS_DATA_STACK_PAGES_PER_FAULT` 1,
  `SYS_POOL_MIN` 1 MiB, `SYS_STACK_SIZE` 1 MiB; 511 pages given back
  to a chunk; the 128 level-2 tables in `.bss.pgtable`; at most 1,024 live
  level-3 tables a stack, which `cell/stack.c` counts and asserts.
- **The assertions across the boundary.** `cell_init` guarantees: the
  count is at most 64; `.bss` ended inside RAM and the pool holds at
  least `SYS_POOL_MIN`; no page is handed out or given back yet; the
  128 level-2 tables are zero (`.bss`). The handler checks: the index it
  computed is below the count (assembly) and below 64 (C); the level-2
  entry is zero or a table descriptor; the level-3 entry is zero; the
  page it takes is inside RAM and not a page the binary, `.bss` or the
  native stack occupy; the live level-3 table count is within its bound.
  Trim checks the same about every entry it clears, and a page taken
  from a chunk is checked to be one the pool handed out.

## 6) What the invariants mean here

- **docs/concurrency.md 2 and 8 (M2): a cell's RAM is a space.** The
  stack pages, the level-3 tables, the level-2 tables and the pool's
  chunks are all RAM pages, so the snapshot of a cell's RAM carries them
  as it carries everything else, and a cell resumed from it has its
  stacks mapped as they were: the stage-1 tables are the cell's own and
  the handler needs nothing from the host. Nothing here holds host state
  (invariant, section 2), and nothing here is nondeterministic (section
  5.2): the same program takes the same faults in the same order and
  hands out the same pages. What `snapshot=` writes today is RAM's first
  GiB, and it does not take a cell whose RAM went past it: a space holds
  4 GiB at the most (sv/space.c, `RAM_BLOCKS`). A larger cell is a space
  once a space can be as large as it is, which is the store's limit to
  lift.
- **docs/m2.md 4: the high half is the persistent half.** The stacks are
  in the low half, volatile, rebuilt by every boot from a zero `.bss`;
  a persistent root that is not fixed-size (lang.md 3) is a run of the
  space slots in the high half, whose blocks the same vector maps at
  their first touch by a second classification, a translation fault in
  the slots, and `cell_space_fault` (cell/mmu_space.c; lang_plan.md
  A8b), a block and one to four hcalls where a stack takes a page from
  the pool and none.
- **The stage-2 side is sv's.** RAM is committed a part at a time,
  a writable memslot each (cell/sys.h, `SYS_CELL_RAM_SIZE`): the
  blocks the binary's word names, the pool's first megabyte among them,
  at the start, and every unit of the pool past them at the cell's
  first load or store in it, an exit to `sv`, which sets the unit's
  memslot and runs the access again (sv/cell.c, `ram_access`). A unit
  is a block, 2 MiB, in RAM's first 2 GiB, and doubles from there each
  time the address does, 512 units to a doubling (cell/sys.h,
  `SYS_RAM_UNITS`): about one exit a 2 MiB of stack grown for the first
  time, 45 µs more on the Mac
  (docs/measurements/cell-ram-first-touch.md), and fewer as a cell
  grows, 1,663 for its first 5 GiB (docs/measurements/ram-511g.md).
  **Only the next unit**: the pool hands its pages out from the lowest
  up, so the pool's first touches arrive one unit after another, and
  `sv` takes a first touch anywhere else for a stray store and refuses
  it. That is why the pool has no other order (section 3). `sv` asks
  the slot's share of RAM and the machine's room first, and a unit they
  do not hold is refused (section 3). A stack page's
  first touch in a committed block is a stage-2
  fault KVM resolves without sv, and that is the first-touch cost
  section 7 measures: one a 2 MiB block, since the host's pages are
  huge (M2 step 9), in the first eight slots, where section 7's
  programs ran. In a slot after those it is one fault a page, 29 µs on
  the Mac, for the pool's pages in the first 4 MiB of RAM, which the
  host backs with small pages there so that a cell that uses little
  costs little (sv/cell.c, `CELL_RAM_SMALL_HEAD`; docs/m6.md 5, "What
  a cell costs"), and one a block above that. The pool hands out its
  lowest page first, so a program's first 2 MiB of stacks or so, less
  what its `.bss` has over the runtime's 2 MiB, are on the small pages:
  7.5 ms for a megabyte touched for the first time, where huge pages
  take 0.6
  (docs/measurements/cell-ram-small-pages.md).

## 7) Measurements

AGENTS.md 2.5. Apple M5 Max, macOS 27.2, the Garden image under
Virtualization.framework with nested virtualization, our kernel with
4 KiB pages and `thp_anon=2M:always` from `run.sh`, `CNTFRQ_EL0`
24 MHz (one tick is 41.7 ns, so a per-page number is an average over
many pages). `tests/stack` takes the numbers; the full table is
[docs/measurements/lang-b1-data-stacks.md](measurements/lang-b1-data-stacks.md).

| Measurement | Result, three boots |
|---|---|
| one page-in, the fault alone (4,096 pages touched one byte each, on RAM the cell had touched) | 106, 109 and 108 ns per page; the slowest page 375, 5,833 and 458 ns |
| the same on RAM the cell had never touched: the host's first touch too | 2,435, 2,427 and 2,361 ns per page; 9, 11 and 9 pages, one per 2 MiB block, at about 750 µs; about every second page at 1 to 10 µs |
| growing by 1 MiB, 256 page-ins, warm RAM | 23.0, 23.1 and 22.0 µs; the same pages touched once mapped, 1.9 µs |
| trim of 4,096 pages and 8 level-3 tables | 525, 507 and 503 µs: 124 ns per page, the TLBI mostly |
| the pool with `tests/stack`'s binary | 15,562 pages, 60.8 MiB, when RAM was 64 MiB; 261,330 pages, 1,020.8 MiB, at 1 GiB (docs/measurements/cell-ram-1g.md); 133,954,659 pages, 511 GiB less the binary, `.bss` and the boot state's block, with RAM's range to 512 GiB (docs/measurements/ram-511g.md); 133,954,915 with the window region's tables out of `.bss` (docs/measurements/window-blocks.md) |

- **The page-in** is about 108 ns, 2.6 ticks, from the exception to the
  retry. Growing by 1 MiB on warm RAM costs 23 µs in page-ins, against
  2 µs to touch the same pages once mapped.
- **The first touch of a RAM page** is the host's cost, not the cell's:
  2.4 µs per page on average, of which the handler is 0.1. One nested
  fault at KVM's level covers 2 MiB (M2 step 9's huge pages) and takes
  about 750 µs, the block zeroed and backed under the nested host; and
  the outer hypervisor backs the VM's memory lazily at a granule the
  cell cannot see, about every second page at 1.7 µs. Pre-population by
  `sv` would move about 40 ms per cell to its creation and remove
  nothing, so `sv` does not pre-populate.
- **Pages per fault stays 1.** The page-in is a twentieth of what a
  fresh page costs anyway; a value of a hundred bytes takes one page and
  not four; and the number to revisit is A5's, where the fill of a `buffer
  byte` is in the measurement with the faults.

## 8) Decisions

Each is a `Decision:` comment at the place in the code.

1. The stacks' level-1 table is a constant and points at 128 level-2
   tables in `.bss.pgtable`, two a stack (section 2).
2. `cell_stack_count` is weak with the value 0 in `cell/stack.c`
   (section 5).
3. Data pages are not zeroed when handed out; table pages are (section 3).
4. The pool is filled highest page first, so that pages go out lowest
   first (section 3).
5. The classification is in assembly, the page-in in C with the
   caller-saved set on the native stack (section 4).
6. The page-in does no TLB maintenance; trim invalidates by VA at every
   level (sections 4 and 5).
7. Trim takes a byte offset and keeps the page holding the last byte
   below it (section 5).
8. An empty level-3 table goes back to the pool at trim, so that a
   stack holds the tables its pages need and no more (section 2).
9. `SYS_DATA_STACK_PAGES_PER_FAULT` is 1, by the numbers of section 7.
