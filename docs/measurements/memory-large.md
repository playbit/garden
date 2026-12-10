# 2026-11-16, a large Memory object: made, mapped, filled, sent and dropped, and what the cells beside it wait (the pools, step 1, [PR 218](https://playbit.garden/historical/pr218.md)); and tests/hello, a map, the spaces' first accesses and a spawn against main

The baseline had a 512 MiB pool, a 64 MiB per-slot share and a 512 MiB mapping
region. The new path gives each object of a block or more a separate host
mapping limited by its slot's share and available RAM. Cells map blocks in a
256 GiB region. Large mappings end outside the supervisor lock on `CAP_DROP`,
`MSG_SEND` or `CELL_FORK`; an exiting cell destroys its VM first. The host memory
is also released outside the lock.
[Window-block measurements](window-blocks.md) cover the first two commits.

[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), 128 GiB host,
`incognito=1`. Guest RAM 2,048 MiB except `mem=40000` MiB for 16 GiB objects.
Other
sessions' VMs ran on the Mac throughout. A range is over boots or runs.

## Before: a large object on main

Stock main could not allocate this object. A temporary build of 4494b92 used a
32 GiB pool, lifted the share limit and identity-mapped 64 GiB above the window
region. One cell created and mapped the object, stored a byte every 2 MiB and
dropped it. A neighbor timed `NOP` round trips. One boot.

| | 1 GiB | 4 GiB | 16 GiB |
|---|---|---|---|
| `MEM_CREATE` | 1.0 ms | 3.0 ms | 10.9 ms |
| `CAP_DROP`: the memslot deleted, in the hold | 183 ms | 418 ms | 1,757 ms |
| and the object's memory given back, in the hold | 1.6 ms | 5.6 ms | 21 ms |
| what the other cell's doorbell waited at the drop | 185 ms | 424 ms | 1,779 ms |

- The making is `sv`'s read of the host's page map for the run of the
  pool, 0.6 ms a GiB; the giving back is that read again and the pages.
- The drop is the host's: it takes a memslot's stage-2 entries away one
  by one (Linux 7.3.3, arch/arm64/kvm/mmu.c:2694,
  `kvm_arch_flush_shadow_memslot`; hyp/pgtable.c:1162,
  `stage2_unmap_walker`).

## After: an object of 16 GiB

`tests/large` ran with a 40,000 MiB guest and `ram=20000`. Three successive
cells reused one slot, verified each page was zero, stored a word per page and
read the words back. They respectively dropped the object, sent it to the first
cell, or exited with it mapped after a refused send. The first cell timed
neighboring `NOP` round trips. Three boots, the last two with temporary `sv`
timers.

| | |
|---|---|
| `MEM_CREATE` | 40 to 50 µs |
| `MEM_MAP` and the runtime's 8,192 block entries | 1.1 to 1.3 ms |
| a word stored in every page, memory the image's kernel had not used | 10.9 to 11.6 s |
| the same in memory it had | 6.1 to 6.6 s |
| every word read back | 4.5 to 4.7 s |
| the drop, in the cell that drops, the first of a boot | 1.51 to 1.81 s |
| the send, the refused send and the receiver's drop, in the cell | 0.63 to 0.78 s |
| the object's memory unmapped, after the lock | 10.0 to 14.7 ms |
| the longest hold of `sv`'s lock by another cell through all of it | under 3 ms |
| **the longest round trip of the cell beside it** | **22.6 to 28.3 ms** |

- **Made in 45 µs where it was 10.9 ms**: a mapping new from the host
  holds no page, so nothing is read.
- **A mapping's end is the cell's own wait.** 39 to 49 ms a GiB, and 94
  to 113 the first time in a boot; `sv`'s lock is held through none of
  it, and no hold by another cell reached 3 ms in the two boots that
  timed every hold. The only holds past that were the first cell's own:
  its commit of the heap, 11 ms, and its `CELL_FORK` into the slot of the
  boot's first ended cell, 18 and 25 ms, the first VM a boot ends
  (docs/measurements/ram-end.md).
- **A refused send leaves the object where it was**: the memslot made
  again, one call to the host, and every word read back at the address
  the cell had.
- **A cell that exits with the object mapped stalls nobody**: its VM
  ends first. In the boot whose probe took the refused send apart from
  what came after it, the longest round trip from there through the
  cell's exit was under 1 ms.

A fourth boot, of the PR's last tree and with the Mac busier (reading
the words back took 5.5 to 7.0 s): the ends took 1.1 to 2.8 s, the
longest round trips beside them were 24 to 43 ms, and the first cell
made 4,890 to 64,457 round trips while a mapping ended, which the test
counts since.

## What is left: the Mac stops every cell at a mapping's end, 25 to 34 ms a GiB

The neighbor still waited 22 to 28 ms at least once per unmap. To isolate time
outside `sv`, a temporary test spun on the timer without making calls from
unmap start until the next event.

| the end of a mapping of 16 GiB | it took | gaps of 10 ms or more between two reads of the timer | the longest |
|---|---|---|---|
| a drop | 1,764 ms | 15 | 29.2 ms |
| a send | 743 ms | 15 | 24.7 ms |
| a send refused | 783 ms | 15 | 31.0 ms |

- **Fifteen each time, one for each GiB but the last.** The kernel
  unmaps a memslot's stage-2 range a part at a time and flushes the
  VM's TLB after each (arch/arm64/kvm/mmu.c:62, `stage2_apply_range`;
  hyp/pgtable.c:1208, the deferred flush of `kvm_pgtable_stage2_unmap`;
  hyp/vhe/tlb.c:154, `__kvm_tlb_flush_vmid_range`). My reading of the
  count is that the host of the Garden image, which emulates that flush
  for a nested VM, holds every vCPU of the image while it does: a cell
  that makes no call cannot wait for `sv`. Not confirmed beyond the
  count and the code.
- **So on this Mac the end of a large mapping in a cell that lives on
  costs every cell about 25 ms a GiB**, in pieces of 22 to 31 ms spread
  over the end: 15 of them in 0.7 to 1.8 s for 16 GiB, where it was one
  wait of 1.8 s. Not measured on a machine where the host is not
  nested.
- **Debt.** A VM's end has no such stall, so the cure that is `sv`'s
  would be a new VM for a cell that drops a large mapping and lives on:
  its registers and its other memslots moved over. Not tried.
- **At 128 MiB too, once at each end.** The PR's posted review
  ([PR 218](https://playbit.garden/historical/pr218.md), its finding 7) timed the gaps between the turns of
  a cell beside ends of 128 MiB to 1 GiB, with `NOP`s and with no call
  at all: one gap in each end, 4.4 to 4.9 ms at 128 MiB, 8.7 and 9.8 at
  256 MiB, 17.5 at 512 MiB and 30 to 36 ms at 1 GiB, about 34 ms a GiB,
  in a drop, a send and a refused send alike; none at the exit of a
  cell with the object mapped, in twelve exits, but 15.7 and 21.8 ms
  where that exit was the boot's first VM to end. `tests/large` times
  its turns whole since and shows the same (the next section).
- **What decides the stop is how the cell touched the pages, by the
  review's boots, and not confirmed beyond them.** None where a cell
  had stored a word in every 2 MiB only (16 GiB, 92,971 round trips
  beside its end of 3.35 s, the longest 1.8 ms), and none where it had
  read each page before it stored into it and not after. The full stop
  where it stored without reading first, and where it read the pages
  back, as `tests/large` does. So a test that fills an object another
  way does not see this debt, and its cure may lie nearer than a new
  VM. Not looked into here.

## An object of 128 MiB, on the usual machine

`tests/large` on 2,048 MiB, where a share is 220 MiB: four boots. In
six more, of the test as it counts them since, the first cell made 86
to 109 round trips while each mapping ended; on a build of `sv` that
deletes the memslot in the hold, in no commit, it made 1, and 1 again
beside the cell the test then runs once more, and the test fails.

| | |
|---|---|
| `MEM_CREATE` | 40 to 96 µs |
| `MEM_MAP` and the 64 block entries | 63 to 102 µs |
| a word stored in every page, the first cell of a boot | 83 to 102 ms |
| the same in the cells after it | 50 to 63 ms |
| every word read back | 35 to 41 ms |
| a drop, a send or a refused send, in the cell | 6.2 to 9.6 ms |
| the longest `NOP` round trip of the cell beside it, as the test timed then | 134 to 547 µs: not what a cell waits, as follows |
| windows settled after a cell's VM was busy, a boot | 2 |

**Timing blind spot.** In the four boots above, a `SYNC` heap commit lasting at
least 8 ms covered the entire unmap. Timing only `NOP`s missed the host pause. Without
`SYNC`, the pause fell on a `NOP` beside the third cell before Channel
creation. Across the final and earlier builds it took 1.0 to 6.2 ms in
seventeen boots and 0.3 ms in one. Twelve exits with the object still mapped
did not stall the neighbor.

Timed as whole turns, a `NOP` and what the turn takes from the queue,
the commit with it, five boots on the tree that answers that review:

| | |
|---|---|
| the first cell's longest turn beside the cell that drops | 4.9 to 5.6 ms |
| beside the cell that sends | 4.8 to 5.6 ms |
| beside the cell whose send is refused | 3.9 to 5.5 ms |
| the drop, a boot's first end | 15.9 to 26.0 ms |
| the send and the refused send | 7.0 to 8.6 ms |
| the round trips the first cell made while each mapping ended | 92 to 583 |
| windows settled after a cell's VM was busy, a boot | 2 or 3 |

So beside a mapping of 128 MiB that ends, every cell waits 4 to 6 ms,
once: the Mac's stop, in no hold of `sv`'s lock.

## The paths the step touched, against main

Separate builds of main (4494b92) and the pre-review change, five alternating
rounds, main first. Both columns exclude round five, when load rose from 10 to
27. Load was 9 to 10 in the other four. Each range is followed by its median.

| | main | this step |
|---|---|---|
| `tests/hello`, synchronous round trip | 30,089 to 32,613 ns, 31,063 | 30,780 to 32,665 ns, 31,197 |
| the same in the four pairs, this step less main | | +2,576, -9, -1,576, +20 ns |
| `tests/hello`, batched | 33 to 37 ns an op, 34 | 33 to 35 ns an op, 34 |
| `tests/ping`, 1,000 round trips standing, each | 103 to 155 µs, 108 | 105 to 110 µs, 106 |
| the same batched, the hand-off | 59.5 to 72.7 µs, 61.3 | 61.7 to 64.1 µs, 61.9 |
| a Memory object of 1 MiB made and dropped (`tests/churn`) | 69.4 to 78.8 µs | 69.9 to 77.6 µs |
| a Channel made and both ends dropped | 92.1 to 104.8 µs | 93.2 to 104.0 µs |
| a `map` of 4 KiB, the first, and again (`tests.mapbench`) | 47.7 to 50.3 and 31.4 to 35.0 µs | 49.0 to 56.6 and 31.3 to 35.4 µs |
| a `map` of 4 MiB, the first, and again | 179 to 186 and 159 to 176 µs | 47 to 100 and 31.4 to 35.1 µs |
| filling a Memory object of 64 MiB (`tests/bench`) | 38.7 to 41.1 ms, 39.4 | 38.3 to 40.8 ms, 38.9 |
| a cell's first access to its heap, under the lock | 1,877 to 2,071 µs, 1,907 | 1,803 to 1,990 µs, 1,952 |
| a first access under the lock, the mean of about 8,470 (`tests/evict`) | 173 to 215 µs, 176 | 175 to 184 µs, 178 |
| a first store to each of 32 blocks after a commit (`tests/bench`) | 10.0 to 12.1 ms, 11.0 | 10.7 to 11.1 ms, 10.8 |
| a first load from each of 32 blocks | 31.9 to 36.3 ms, 32.3 | 32.3 to 35.2 ms, 33.4 |
| `COMMIT` of 1 block without `SYNC` | 295 to 398 µs | 301 to 438 µs |
| `COMMIT` of 32 blocks with `SYNC` | 69.0 to 78.5 ms | 68.4 to 72.5 ms |
| commits of a page without `SYNC` in 200 ms (`tests/space`), three boots apart from the rounds | 581 to 598 | 576 to 587 |
| a leaf's `CELL_FORK` to its byte at the tree's 10th cell (`tests/cells`) | 1,622 to 2,168 µs, 1,722 | 1,686 to 2,004 µs, 1,774 |
| a tree of 122 cells ended | 49 to 75 ms, 52 | 47 to 51 ms, 48 |
| the compositor's composites, the mean of 101 (`tests/scenebench`) | 2,060 to 2,468 µs, 2,200 | 2,202 to 2,691 µs, 2,383 |
| a resource of 4,000 KiB sent to the compositor | 19.6 to 19.9 ms, 19.8 | 19.5 to 23.0 ms, 20.1 |

- **Nothing moved but the map of whole blocks**, which
  docs/measurements/window-blocks.md has. The round trip's pairs differ
  by both signs. A window's memslot is made from its record now, and a
  send goes through `op_leaving`: neither shows.
- A slot's share on the usual machine is 220 MiB for its cells' RAM and
  their Memory objects together, where the objects had 64 MiB of their
  own: `tests/hog` takes 55 objects of 4 MiB. Three cells on a line that
  each make objects of 1,984 KiB until they are refused make 113 each,
  219 MiB, their shares: the pool of the objects under a block is
  address space now, 4 GiB, where at 512 MiB those three would have
  filled it at 264 objects between them (the PR's review).
  `tests/runaway`, alone, is refused at byte 233,791,488 of its stack,
  where it was 232,742,912 (docs/measurements/ram-end.md): the megabyte
  the window's tables gave the pool.

## The pool of the objects under a block gives back what it keeps

Empty pool blocks retained their cleared host pages. In a temporary test, eight
cells each held up to 113 objects of 1,984 KiB for 4 s and dropped them. The
empty 4 GiB address pool then held 1.7 GiB of a 2,048 MiB guest, and all eight
cells were refused a 128 MiB allocation. `pool_trim` returns empty blocks
before recounting available RAM when space appears insufficient. The following
results use a temporary timer in `sv`.

| | |
|---|---|
| the eight cells again: the 128 MiB each asked for | made, all eight |
| the trim that gave 1.7 GiB back, under the lock, one call to the host | 1.2 ms |
| a trim of 64 runs of blocks that held pages, how many not counted, beside the eight cells | 262 µs |
| the same 64 runs with nothing left in them | 49 to 52 µs |
| one call for a pool that holds nothing, beside one cell | 17 to 27 µs |
| the same beside 100 cells that wait | 26 to 36 µs, and 69 to 95 the first time |
| 11 runs with nothing in them, beside one cell | 19 to 38 µs |
| 5 runs with nothing in them, beside 100 cells | 44 to 53 µs |

- **A block that goes back is 1.0 to 1.4 µs**, and a trim is asked only
  where a block lost its last object since the last one and the sums
  say no.
- **A call costs more beside more cells**: a run more is under 1 µs
  beside one cell and 4 to 5 beside a hundred. Not measured beside more
  than a hundred, nor with more than 64 runs: the pool's 1,024 objects
  leave 1,025 at the most.

## On main with the table that grows: a clone and its drop

On 2026-11-17, `tests/captable` measured the extra handle lookup in
`op_leaving` before `CAP_DROP`. Separate builds of
[the growing capability table](cap-table-growth.md) at 482ee966 and the change
on that base, six alternating boots each, main first. Host load 5.5 to 7.8.

| | main | this step |
|---|---|---|
| a `CAP_CLONE` of a Memory capability and the `CAP_DROP` of the clone, a pair, a few handles held | 82.41 to 83.17 ns | 85.38 to 86.31 ns |
| the same with all but one of 65,535 slots held | 82.52 to 84.42 ns | 85.04 to 86.37 ns, and one boot at 96.73 |
| a message a cell sends itself and its event, a few handles held | 30.50 to 31.22 µs | 30.90 to 31.13 µs, and that boot at 34.24 |
| the same with every slot held | 30.41 to 32.74 µs | 30.86 to 31.06 µs, and that boot at 35.66 |
| 65,530 clones as the table grew, and again from its free slots | 6.7 to 8.3 and 4.8 to 5.0 ms | 7.6 to 7.8 and 4.7 to 4.9 ms, that boot 9.1 and 5.8 |

- **A drop is 3 ns more**, 3.5% of the pair, in every boot: the look
  ahead of the op. A count of a cell's large mappings would spare the
  cells that have none the look; not built.
- **A message is what it was.** The one boot was slow in every line.
- **`tests/captable`'s forty-fourth cell is refused at 4,859 clones
  where main has 5,755**, seven steps of its table sooner: the object
  of a page that the test clones is 64 KiB of the pool, and a slot's
  Memory objects are in the share its tables are in, a share that is
  counted in bytes since #217 (sv/cap.h, `share_held`).
- `tests/hello` on the step there: 31,307 and 31,972 ns a round trip,
  34 and 37 ns an op batched, two boots, no build of main beside them.

## What the posted review found, measured

Four follow-up tests on 2026-11-17 used a0108ae1 as the base. Each compared the
change with the relevant fix absent or reverted, using temporary test cells.
Other VMs and builds kept host load at 7 to 20.

**A small unit freed while a VM is busy** (finding 2). To give a small
unit's pages back, `sv` called `madvise` under its lock, and the host
asks every VM that maps them first: a VM in the slow end of a memslot,
which a window that is gone may still have its memslot in, answers
when that end lets it. Six cells on a line, each with 110 spaces of a
block committed, so that their blocks 0 are more than the 512 small
units, each looping for 8 s: an object of 64 MiB made, mapped, stored
into in every page and dropped, then a word of every space read. About
40,000 evictions a boot.

| | `madvise` whatever VM is busy, three boots | cleared in place while one is, three boots |
|---|---|---|
| small units freed while a VM was busy | 2,225 to 3,018 | 4,332 to 4,895 |
| of them, 1 ms or more under the lock | 181 to 256 | 0, in the two boots that timed them |
| the longest | 5.4 to 8.6 ms | 49 and 54 µs, the mean 4 and 5 µs |
| freed with no VM busy, by `madvise` in both | 32,820 and 39,840, none of 1 ms, the longest 82 and 188 µs | |
| windows settled after their cell's VM was busy | 414 to 578 | 944 to 1,115 |
| the longest first access under the lock | 7.0 to 17.2 ms | 7.5 to 14.8 ms |

- **The wait was there: one free in twelve while a VM was busy took a
  millisecond or more, up to 8.6 ms, under the lock.** Cleared in place
  it takes microseconds.
- **The longest first access is not this**: it is as long either way.
  A first access here loads a block from the drive under the lock, and
  the Mac's stop at each end of 64 MiB falls into whatever hold it
  finds; neither was taken apart.
- **Only the units a busy VM maps waited.** The table's second column
  cleared every small unit freed while any VM was busy. That left an
  eviction made for the machine's room giving the room nothing while a
  VM was busy (the review of the fixes), so the rule was made exact: a
  unit is cleared in place only where a busy cell's window left it with
  its memslot still in that cell's VM, until every VM has been idle
  again (sv/space.c, `unit_left`). Three boots of the same six cells
  with that: 990 to 1,034 units cleared in place, as many as windows
  settled; and 3,200 to 3,826 freed by `madvise` while a VM was busy
  that none of them mapped, none of a millisecond, the longest 55 to
  80 µs. `tests/large` clears none: the units its commits free are
  shadows no VM maps.
- **A unit so cleared is given to no block until every VM has been
  idle** (the next review): a page of it that a cell only read is the
  host's zero page, and a store into it is a copy that asks the VMs as
  the `madvise` does (Linux 7.3.3, mm/memory.c:4035, `wp_page_copy`).
  Read in the kernel, not timed. Two boots of the six cells with that:
  1,691 and 1,861 units cleared in place, as many as windows settled,
  about 45,000 evictions, every read as written.

**Concurrent set and unmap.** In a 12,000 MiB VM with a 6,000 MiB share, one
cell mapped a 4 GiB object, touched every block and dropped it four times. Its
neighbor cloned, mapped and dropped a small object about 20,000 times. Timers
in `sv` surrounded each memslot call and unmap. Three alternating boot pairs.

| | the unmapping in one call | in steps of 256 MiB |
|---|---|---|
| an unmapping of 4 GiB after the lock, twelve of each | 2.7 to 3.4 ms | 2.9 to 3.7 ms |
| the memslot sets under the lock that overlapped one and took 100 µs or more | twelve, one at each: 425 to 562 µs | five: 107 to 145 µs |
| sets of 100 µs or more with no unmapping near, a boot | 17 to 40, the longest 166 to 271 µs | 13 to 38, the longest 216 to 831 µs |

- **The wait is for a seventh of the unmapping, not all of it**: 0.11
  to 0.14 ms a GiB, where the review read the whole 0.67 ms a GiB out
  of the kernel. The host tells the VMs while a range's entries go, and
  frees the pages after.
- **In steps a set waits no longer beside an unmapping than it ever
  does.** One call for 64 GiB would have been about 8 ms by that rate.

**Lender during drop.** A lender sent a word and waited in one doorbell
sixteen times. Its borrower held a filled, mapped 128 MiB object and either
spun for 10 ms or dropped it on receipt. A third cell sent timestamps to the
lender every 2 ms. One boot per variant.

| | the lend allowed, as it was | a cell that maps a large object not lent a thread |
|---|---|---|
| `sv`'s hand-offs | 13 taken, 13 recalled | 13 refused |
| the third cell's messages reached the first, while the second spun | within 105 to 148 µs | within 106 to 176 µs |
| while it dropped 128 MiB, 7.9 to 9.6 ms | within 3.2 to 3.5 ms in five of eight drops, 0.1 to 0.3 in three | within 0.10 to 0.41 ms in all eight |

What the rule costs is a hand-off to any cell that maps an object of a
block or more, whatever it does with it. Today that is the GPU's cell,
which maps the ring: `tests/gpuclient` has 23 hand-offs refused where
it had 26 taken, in some 66,000 frames; a request and its answer there
was 132 µs in the suite's boot of this tree and 174 µs in its boot of
the tree before, hours apart on a busy Mac, so not told apart.

**Drop and allocation in one doorbell.** A 1,400 MiB VM with a 1,300 MiB share
held one 600 MiB object. A cell touched every block, then submitted `CAP_DROP`
and a new 600 MiB `MEM_CREATE` together, three times. Before the unmap fix all
three allocations failed and succeeded in the next doorbell. With it all three
succeeded immediately.

**A start in a slot whose ended cell's objects another cell holds**
(finding 1). A cell makes an object of 216 MiB, sends it to a second
and exits; then, through the gateway, a binary with 16 MiB of `.bss`,
`tests/runaway`, and the first again. As the review ran it on the
step's head then: the first refused, `tests/runaway` ended 4 MiB into
its stack, in the slot the ended cell left. Now: each starts in
another slot; the first runs twice, and `tests/runaway` ends at byte
233,791,488, its own share.

**The clone and its drop again.** The look ahead of an op is now asked
only of a cell that has a large mapping, by a count. `tests/captable`
on main at a0108ae1 and here, six rounds turn and turn about with the
Mac's load at 11 to 15: the pair 91.6 to 122.6 ns on main and 83.9 to
111.4 ns here, here less main -9.2, +3.5, +6.9, +8.5, -11.2 and
-6.2 ns: the Mac's noise, both ways. `tests/hello` in eight pairs, four
in each order, with the load at 9 to 30: 30,480 to 42,821 ns on main,
31,779 to 40,231 ns here, here less main +2,393, +2,231, +3,165,
+5,131, -9,619, +1,507, +4,082 and -1,936 ns, as noisy. Neither says
anything of a few nanoseconds, and neither was run on a quiet machine.

## Not measured

- An object larger than 16 GiB, and more than one at once.
- A mapping's end on a host that is not nested, where the flush is the
  CPU's own.
- A window settled after a busy VM, beyond the two a boot of
  `tests/large` makes: what it costs the cell is a memslot's making.
- A start or a unit of RAM refused for memory that was being unmapped
  after the lock: the room reads smaller for 0.67 ms a GiB.
- A calmer machine.
- A trim of the small objects' pool beside more than a hundred cells.
- An unmapping in steps of more than 4 GiB, and a memslot set beside
  one of 64 GiB.
- `tests/hello` and the clone and its drop on the step's last tree
  against main on a quiet machine.
- What the first accesses of 7 to 17 ms under the lock are made of,
  in the run of the six cells.
