# 2026-11-16, a large cell's end by its range and by what it backed, the page-map read at an end gone (PR 203, its second review); the recount at the room's edge; the PR's images, a cell that waits and tests/hello against main

PR 203 made a cell's RAM 511 GiB of address range, committed a unit at
a first touch (docs/measurements/ram-511g.md). That entry timed the end
of cells that filled what they committed, to 5 GiB, and said 4 to 7 ms.
The PR's second review ended a cell that had committed 64 GiB and
touched little of it, and another cell's doorbell waited 45 to 65 ms.
This entry has that end by the cell's range and by what the host
backed, where the time went, and the same after the cure: a cell keeps
the sum of what `sv` owes for it, and its end reads nothing from the
host (sv/cell.h, `ram_owed`; sv/cell.c, `ram_release`). It also has
what the review found unmeasured or stale: the recount at the room's
edge, the sizes of the PR's images against main's with a cell that
waits, and where a data stack that runs away is refused; and
`tests/hello`, since the cure's round also put a check at the head of
every call into the VM layer (sv/vm_kvm.c, `vm_whole`).

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2), 128 GiB; the
Garden image, Linux 7.3.3, 4 KiB host pages, 4 CPUs, nested under
Virtualization.framework; every boot with `incognito=1`. 2,048 MiB but
for the large cells, which had 72,000 (`run.sh`'s `mem=`). Main at
e621e23, and the PR with main merged. Other sessions' VMs ran on the
Mac throughout: the load average was 6.6 to 10.3. A range is over runs.

## A large cell's end

A test that is not in the tree: one cell times `NOP` round trips while
a cell it spawned commits RAM's units in order by RAM's own addresses,
waits 300 ms and exits, twice for each size. The spawned cell stores
one byte in each unit, which the host backs with one huge page, 2 MiB,
whatever the unit's size: at 64 GiB that is 3,581 units in six extents
of `sv`'s memory, 65,530 MiB of range and about 7 GiB backed. Or it
stores a byte in every 2 MiB, so that all of it is backed. The share
was named, `garden load ... ram=66000`. The longest round trip of a run
fell within a millisecond of the spawned cell's last line, but for the
runs at 64 GiB, whose longest is the next section's.

What another cell waited at the end of a cell that touched a byte a
unit:

| the cell committed | in units at first touches, and backed | with the read, one boot | without it, four boots |
|---|---|---|---|
| 5 GiB | 1,661 and 3.2 GiB | 6.5 ms | 2.6 to 2.9 ms |
| 16 GiB | 2,557 and 5 GiB | 13.4 and 14.3 ms | 3.8 to 5.2 ms |
| 32 GiB | 3,069 and 6 GiB | 24.5 and 26.7 ms | 4.6 to 6.0 ms |
| 64 GiB | 3,581 and 7 GiB | 44.8 and 46.4 ms | 5.3 to 7.0 ms |

The units are every one below that offset but the two blocks of the
cell's start and the boot state's; `sv` printed the last row's count.

And of a cell that touched all of it, without the read, two boots:

| the cell committed and filled | |
|---|---|
| 5 GiB | 4.1 to 4.2 ms |
| 16 GiB | 11.5 to 11.8 ms in three runs, 51.4 in one |

Timed inside `sv`, by code that is in no commit:

| in the hold of the lock | with the read, at 64 GiB a byte a unit | without, the same | without, 16 GiB filled |
|---|---|---|---|
| the read of the host's page map for every unit not known whole | 39 to 40 ms | none | none |
| the VM's end | 0.4 ms | 0.3 to 0.4 ms | 0.2 to 0.3 ms |
| the extents unmapped | 3.8 to 4.2 ms | 4.3 to 4.8 ms | 9.9 to 10.3 ms |
| the first GiB's `madvise` | 0.6 ms | 0.7 ms | 0.7 to 0.8 ms |

- **The read was the range's cost.** A cell's end counted what its
  units lacked of the host's pages, to take that off what `sv` owes:
  every unit not known whole, which at the end of a cell that touched
  its RAM here and there is all of them, 0.6 ms a GiB of range. A cell
  now keeps that sum itself: each unit's promise is added to it, a
  recount sets it to what the recount found, and the end takes it off.
  It is also the whole of the cell's part, where the read left in the
  sum what the cell had been promised and had touched since.
- **What is left is the unmapping of what the host backed**, about
  0.67 ms a GiB past the first, and the first GiB's `madvise`. The
  range costs next to nothing: the extents went in 4.3 to 4.8 ms with
  6 GiB backed in 63 GiB of range, and in 2.6 to 2.8 with 4 GiB backed
  in 4.
- **Debt: the unmapping is in the hold.** By that rate a cell that
  filled 64 GiB ends in about 40 ms of the lock; none was run. Giving
  the extents back after the lock is given up would take it out, and
  is a change of its own: the slot is made free in the same hold, and
  a start into it maps its extents anew.
- **Each boot's first cell to end past its first GiB took 17 to 24 ms**,
  at 5 GiB in every boot, of either kind: the VM's end was 13.7 ms
  there, in the one boot that timed it, and 0.2 to 0.4 after. It is
  left out of the tables.
- **The 51 ms** was the first cell of its boot to fill 16 GiB. The next
  boot's first was 11.5; it was not found again and not explained.

## The recount at the room's edge

`sv` refuses by sums it keeps, and counts what it owes again from the
host only where the sums say no (sv/room.c, `room_has`). The recount
reads the page map of every unit of every cell that is not known whole
(sv/cell.c, `cell_ram_recount`), under the lock.

In each of the eight runs to 64 GiB without the read, on the machine of
72,000 MiB, the longest round trip was 37.9 to 41.0 ms, 0.6 to 1.0 s
into the run, as the cell committed the last of its units, and 0.3 s
before its end in the four runs that printed it. That is where the
cell's promises and the pages it had touched since come to the
machine's room together, the sums say no and `sv` counts again. The
review timed the recount itself there, at 25 to 39 ms. With the read
still at a cell's end the same stall was 22.1 and 38.0 ms.

- **A recount with a cell of 64 GiB that touched little is about
  40 ms of the lock**, 0.6 ms a GiB of range, as
  docs/measurements/ram-511g.md reckoned and did not measure.
- **Debt.** It runs once a sum says no, not at every start; a cell
  that fills its units is read only in its last unit or two. The cure
  would be a recount that asks the host for a range's count in one
  call, or a sum kept by the fault; neither is tried here.

## The images, a data stack that runs away, and a cell that waits

Every image is 8,192 bytes larger than on main: two constant level-1
tables, the stacks' and the window region's (cell/mmu.S,
`cell_l1_stack`, `cell_l1_window`; docs/measurements/stacks-2g.md and
windows-512g.md), beside the 256 KiB of `.bss` of the first.

| | main | this PR |
|---|---|---|
| `tests/hello` | 49,492 bytes | 57,684 bytes |
| `tests.user`, with two persistent roots | 98,896 bytes | 107,088 bytes |
| `tests/cells` | 76,352 bytes | 84,544 bytes |
| a slot's share of RAM past its cells' first 4 MiB, by `sv`'s line at startup | 220 MiB | 220 MiB |
| `tests/runaway` alone, a data stack that runs away: refused at | byte 233,009,152 of its stack | byte 232,742,912 |
| a cell that waits, of the host's memory, in a slot after the eighth, seven boots | 436 to 499 KiB, median 465 | 445 to 509 KiB, median 469 |

A cell that waits, as docs/measurements/gc-sections.md counted it:
three trees of `tests/cells` with `cells=250`, the two builds booted
turn and turn about; code in `sv` that is in no commit printed
`MemAvailable` of /proc/meminfo at every 25th `SPAWN`, and a cell is
what the 25th printed less the 225th, over 200.

- **The two tables are 8 KiB of every cell**: pages of the image, which
  a start writes whole. The count does not resolve them: the medians
  are 4 KiB apart and the means 0.3 (467.1 and 467.4), in a spread of
  60.
- **The 256 KiB of `.bss` are not in a cell that waits**, which that
  count would show: the level-2 tables are backed where a stack is used.
- **The runaway is refused 266,240 bytes sooner**, at a store to the
  same block of RAM, the first past its share: the pool has 66 pages
  fewer in the blocks a start commits, the 264 KiB of the two tables
  and the `.bss`, and the stack got 65 of them fewer for needing one
  level-3 table fewer.
- Both builds read above the 408 to 448 KiB of
  docs/measurements/gc-sections.md, three days before. `tests/cells`'
  image was 72,256 bytes then; what else moved main was not looked for.

## tests/hello

Two sittings of five pairs, main first in each pair of the first and
this PR first in the second.

| | main | this PR |
|---|---|---|
| synchronous round trip, ten boots | 30,796 to 36,874 ns, median 32,526 | 31,312 to 40,432 ns, median 32,990 |
| the same in the ten pairs, this PR less main | | +1,089, +8,040, -1,026, +1,111, +832; -3,937, +6,593, -268, -653, -1,668 ns |
| batched | 31 to 40 ns an op, and 66 once | 34 to 41 ns an op |

- **No difference**: five pairs of each sign. The check is three
  compares at the head of a call that enters the cell.
- Both builds read above the 29.1 to 30.5 µs of
  docs/measurements/gc-sections.md, for the Mac's load.

## Not measured

- A cell that filled more than 16 GiB.
- What a cell's end costs the cell that ends, apart from what others
  wait.
- A calmer machine.
