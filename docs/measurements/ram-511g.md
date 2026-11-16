# 2026-11-15, a cell's RAM 511 GiB of address range, committed in units that grow (PR 203, step 3): a cell at 5 GiB, and tests/hello, the stacks, memset and memcpy and a spawn against main

A cell's RAM was 1 GiB, committed a block of 2 MiB at its first touch
in any order. With this change its range is 511 GiB, to 512 GiB of the
guest-physical addresses; the boot state stays at the end of the first
GiB and the page pool steps over its block; a unit is a block in the
first 2 GiB and doubles with the address from there; `sv` grants a
first touch only of the unit after the last one committed; and `sv`'s
memory for RAM past the first GiB is an extent at a time, mapped when a
cell reaches it and unmapped at the cell's end (cell/sys.h,
`SYS_CELL_RAM_SIZE`, `SYS_RAM_UNITS`; sv/cell.c, `ram_access`,
`ram_extent_of`). This entry has what a cell past its first GiB costs,
which nothing could be before, and what the change costs a cell that
stays under it, which should be nothing.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2), 128 GiB; the
Garden image, Linux 7.3.3, 4 KiB host pages, 4 CPUs, nested under
Virtualization.framework; every boot with `incognito=1`. 2,048 MiB but
for `tests/grown`, which had 49,152 (`run.sh`'s `mem=`). Main at 9acc220
and this change on it, with steps 1 and 2 of the same PR
(docs/measurements/stacks-2g.md, windows-512g.md). Main's initramfs and
images were copied aside before the change and booted by hand with
`run.sh`'s line, turn and turn about with this change's. Other
sessions' VMs ran on the Mac throughout: the load average was 3.9 to
8.7. A range is over boots.

## A cell at 5 GiB

`tests/grown`: a cell fills data stack 0 to its 2 GiB, a word a page,
then stack 1 to 2 GiB and stack 2 to 1 GiB, reads every page back,
trims stack 1 and fills stack 3 with 1 GiB of the pages given back. It
runs twice, the second in the slot and the share the first left. Four
boots.

| | the first cell | the second, in its slot |
|---|---|---|
| RAM to 2 GiB, units of 2 MiB: stack 0, 2 GiB | 1,197 to 1,223 ms | 667 to 698 ms |
| RAM from 2 to 4 GiB, units of 4 MiB: stack 1, 2 GiB | 1,162 to 1,192 ms | 646 to 665 ms |
| RAM from 4 to 5 GiB, units of 8 MiB: stack 2, 1 GiB | 561 to 592 ms | 316 to 326 ms |
| the trim of a stack of 2 GiB, 524,288 pages and 1,024 tables | 62 to 66 ms | 62 to 63 ms |
| 1 GiB filled from the pages given back | 53 to 55 ms | 53 ms |
| exits of the cell | 1,725 to 1,726 | 1,725 |
| units committed at first touches, of 5,130 MiB | 1,663 | 1,663 |
| extents of `sv`'s memory beyond the slot's | 3 | 3 |

- **A GiB of stack touched for the first time is about 0.6 s**, the
  host's backing of 512 huge pages (docs/stacks.md 7), and a little less
  as the units grow: 599 to 612 ms a GiB with 2 MiB units, 581 to 596
  with 4 MiB, 561 to 592 with 8. The exits are the difference: 1,021 for
  the first 2 GiB, 512 for the next 2, 130 for the fifth.
- **1,663 memslots where blocks of 2 MiB would be 2,565**, and the
  difference grows with the cell: 3,583 at 64 GiB against 32,768.
- **The second cell is nearly twice as fast** on the same addresses.
  The Mac backs the VM's memory at its first use too, which the first
  cell's numbers hold and the second's do not: the first cell's end
  gave the pages back to the Garden image's kernel, not to the Mac.
- **The second cell runs at all** because the first one's end took its
  5,130 MiB off the share, which holds 5,972 on this machine, and
  unmapped its extents, which `sv` maps anew.
- **Pages given back are filled at 19 GiB a second**: no host fault and
  no exit, the page-in alone.

On the usual 2,048 MiB the same image is refused at its share, at byte
232,161,280 of stack 0, with the stack's line and its fault record.

## A large cell's end

A cell's memory goes back to the host where the cell ends, under `sv`'s
lock, in which no other cell's doorbell is answered (sv/cell.c,
`cell_ended`). With the cell's VM still there, the host takes its
stage-2 entries away a block at a time as the pages under them go:
timed inside `sv` for a cell of 5 GiB, the extents' unmapping took 185
to 191 ms and the first GiB's `madvise` 52 to 61, 45 to 50 ms a GiB.
With the VM ended first the same two took 2.3 to 2.6 ms and 0.6 ms, and
the VM's end 0.2 to 18 ms. So a cell whose RAM went past its first GiB
ends its VM before its pages; one that stayed in its first GiB keeps
its VM to the slot's next start, as on main.

What another cell waits: a test that is not in the tree timed `NOP`
round trips in one cell while a cell it spawned filled data stacks and
exited, twice for each size, on the 49,152 MiB VM. The longest round
trip of each run fell at the spawned cell's end:

| the spawned cell held | the VM kept to the slot's next start | the VM ended first |
|---|---|---|
| nothing spawned | 240 µs | 94 µs |
| 900 MiB, all in its first GiB | 80.6 and 42.7 ms | 79.6 and 42.7 ms: its VM is kept, as on main |
| 2,948 MiB | 234 and 155 ms | 3.9 and 4.2 ms |
| 5,120 MiB | 320 and 230 ms | 6.7 and 6.9 ms |

- **Past its first GiB the end of these cells is 4 to 7 ms of the
  lock**, where it grew by about 50 ms a GiB. They filled what they
  committed, and went no further than 5 GiB. A cell that commits a
  large range and touches little of it took far longer, for a read of
  the host's page map at its end that is since gone: its end by its
  range and by what it backed, before that cure and after, is
  docs/measurements/ram-end.md.
- **Inside its first GiB it is what it is on main**: up to 80 ms for a
  cell that filled most of it. The same cure would end that. It is not
  taken here because it moves the end of every such cell's VM from its
  slot's next start to the cell's own end, which is a change to cells
  this one leaves as they were.

## A cell under 1 GiB, against main

Five rounds of `tests/stack`, `tests.grow`, `tests/cells` and
`tests/membench`, then `tests/hello` four times each, strictly
alternating.

| | main | this change |
|---|---|---|
| `tests/hello`, synchronous round trip, four boots | 29,383 to 32,201 ns | 29,963 to 31,133 ns |
| the same in the four pairs, this change less main | | -1,068, +288, +580, +582 ns |
| `tests/hello`, batched | 32 to 34 ns an op | 32 to 33 ns an op |
| one page-in, the fault alone (`tests/stack`) | 110 to 255 ns | 107 to 329 ns |
| the same on RAM never touched | 2,261 to 2,288 ns a page | 2,257 to 2,303 ns a page |
| growing by 1 MiB, warm RAM | 22.3 to 23.9 µs | 21.4 to 25.6 µs |
| a trim of 4,096 pages and 8 tables | 472 to 506 µs | 473 to 510 µs |
| `tests.grow`, 1 MiB of pushes on fresh RAM | 1.907 to 2.052 ms | 1.912 to 1.966 ms |
| a leaf's `SPAWN` to its byte at the tree's 10th cell (`tests/cells`) | 1,492 to 1,631 µs | 1,562 to 1,680 µs |
| the same at its 100th | 1,601 to 1,727 µs | 1,640 to 1,813 µs |
| a tree of 122 cells ended | 46 to 50 ms | 45 to 72 ms |
| `memset` of 1 MiB (`tests/membench`) | 12.0 to 13.2 µs | 12.0 to 13.2 µs |
| `memcpy` of 1 MiB | 15.0 to 15.8 µs | 11.9 to 15.8 µs |
| what `sv`'s "cells" line says the memory holds at startup | 1,764 to 1,766 cells | 1,763 to 1,765 cells |

- Nothing moved that the load did not move more. The round trip's
  pairs differ by both signs.
- **A spawn** reads 65 µs more at the median in this sitting and read
  200 µs less in an earlier one of four rounds, with a level-1 block
  for RAM's first GiB: I take it for the load. A start's own work grew
  by a `memset` of 640 bytes where it was 64.
- **The pool** is 133,954,659 pages for `tests/stack`'s image, 511 GiB
  less the image, `.bss` and the boot state's block. It is never the
  limit: the share and the machine's room are.

## memset and memcpy of 4.6 MiB, and RAM's first GiB as one block

`tests/membench`'s largest rows move between two bands from one spell
of the machine to the next, in every build:

| | the fast band | the slow band |
|---|---|---|
| `memcpy` of 4.6 MiB | 72 to 75 µs | 76 to 80 µs |
| `memset` of 4.6 MiB | 55 to 57 µs | 60 to 63 µs |

The first two sittings had this change in the slow band in 9 boots of
13 and main in 2 of 13, which read as a cost of mapping RAM's first GiB
as one level-1 block, 1 GiB, where it was 512 blocks of 2 MiB. Two
builds were made to test that: one with the first GiB in blocks of
2 MiB again, and one with the test's buffers moved to where main has
them in a block. A third sitting of six rounds, the three builds turn
and turn about, had all of them, main too, in the slow band for four
rounds and in the fast band for two.

- **The bands are the machine's, not a build's.** No build differs from
  another in a round of the third sitting by more than the rounds
  differ.
- **The first GiB keeps its blocks of 2 MiB all the same** (cell/mmu.S,
  `cell_l1`): the map of everything a cell under 1 GiB touches is then
  the one it was, at the price of one table. Each GiB above it is a
  level-1 block.

## Not measured

- A recount of what `sv` owes (sv/cell.c, `cell_ram_recount`) with a
  cell past its first GiB: it reads the host's page map for every unit
  not yet whole, 1.2 µs for each 2 MiB (docs/measurements/cell-ram-room.md).
  For a pool that fills the pages it takes that is its last unit or
  two. A program that touches a page here and there in each large unit
  leaves every unit short of whole, and a recount then reads all of its
  RAM, under `sv`'s lock, where a cell of 1 GiB was 0.6 ms at the most.
  No run here came near the machine's room, so none recounted; one in
  docs/measurements/ram-end.md did, with a cell of 64 GiB.
- A cell past 5 GiB, where a unit is 16 MiB and more, and a fourth
  extent: docs/measurements/ram-end.md has cells to 64 GiB, in six.
- A slot's next start after a cell with 1,663 memslots, apart from
  `tests/grown`'s second cell, which was not timed.
- A calmer machine.
