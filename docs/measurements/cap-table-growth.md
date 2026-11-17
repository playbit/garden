# 2026-11-16, a capability table that grows a step at a time: tests/hello, tests/ping, a CAP_CLONE and CAP_DROP pair, sv's "cells" line, a cell that waits, a table of 65,535 and its end

A cell's capability table was 256 slots of `struct cell`, with 258
records and two arrays of 256 for REVISION events, 22.5 KiB in every
slot of `sv`'s table of cells, written at every start; `cap_alloc`
walked from slot 1 for the lowest free slot, and a delivery walked the
table for the oldest message the cell may take. It is now a span of one
region `sv` maps at its start, `MAP_NORESERVE` and without huge pages:
a start writes a first step of 128 slots and 130 records, 10 KiB, and a
table grows 128 slots at a time to 65,536 where an op finds too few
free, each step charged to its slot's share (sv/cap.h, `struct
cap_table`; sv/cell.c, `cell_cap_grow`). `cap_alloc` pops a free list;
a delivery walks the cell's records in use, one an endpoint it takes
from, a list of the cell's, and no longer its table; whether a cell
holds the Display, the Input or the System is a count of its own, kept
as its slots enter and leave, and no walk of its table.

The usual machine (README.md): the Garden image, Linux 7.3.3, 4 KiB
host pages, 4 CPUs, 2,048 MiB, nested under Virtualization.framework,
every boot `incognito=1`. Two sittings, each of the two builds from its
own initramfs, booted turn and turn about, the order flipped every
round; other sessions' work ran on the Mac. `tests/hello` and
`tests/ping` with `tests/pong` are each build's own binaries from its
initramfs, with no share.

Two scratch cells, not in the tree, each one binary built from this
change's tree and booted from the share by both builds of a sitting,
since neither uses what changed: the longer pass of `NOP`s,
`tests/hello`'s batched pass made twenty times as long, five passes of
20,000 doorbells of 1,000 pushed `NOP`s, the best pass; and the pair,
one Memory capability cloned and the clone dropped, 500 pairs pushed to
a doorbell, the clone's handle reckoned before its result is read (the
clone takes the slot the drop before it freed, by the lowest index on
main and as the free list's first after), 2,000,000 pairs a pass, the
best of five passes, first with the few handles a cell starts with and
then with 250 more held.

A cell that waits, as docs/measurements/gc-sections.md counted it:
three trees of `tests/cells` with `cells=250`, `MemAvailable` of
/proc/meminfo at the first spawn into slot 25 less that at the first
into slot 225, over 200, all in slots from the eighth on. Temporary code
in `sv`, in both builds and in no commit, printed it at every spawn into
a slot whose index is a multiple of 25; one boot of each a round.

## The first sitting

Main at 4494b92 against this change on it, before the fixes its review
asked for (below) and before it was rebased onto main with #208 and
#219, which changed no path measured here. Ten rounds, the load average
5.8 to 8.0 where it was read.

| Measure | Before | After |
|---|---|---|
| `tests/hello`, sync, µs per round trip | 31.29 to 35.35, median 32.06 | 31.00 to 36.78, median 32.27 |
| `tests/hello`, batched, ns per op, in whole ns | 33 to 54, median 33.5 | 33 to 43, median 34 |
| `tests/hello`, exits | 1,001,037 | 1,001,037 |
| the longer pass of `NOP`s, the best of five passes, ns per op | 33.29 to 36.37, median 34.40 | 31.83 to 36.45, median 34.04 |
| `tests/ping` with `tests/pong`, 1,000 round trips standing, µs per round trip | 105.8 to 145.2, median 111.7 | 104.7 to 158.8, median 108.8 |
| the same, the send and the `WAIT` in one doorbell | 61.7 to 71.3, median 63.6 | 60.3 to 68.1, median 62.2 |
| the same, counted | 101.2 to 155.6, median 109.0 | 102.7 to 150.3, median 105.7 |
| a `CAP_CLONE` and the `CAP_DROP` of the clone, pushed, ns a pair, a few held | 82.53 to 100.16, median 85.19 | 82.44 to 94.22, median 85.82 |
| the same with 250 more held | 155.46 to 185.34, median 161.47 | 81.84 to 94.45, median 84.25 |
| `sv`'s "cells" line, the cells the memory holds at startup, every boot of the sitting, 50 each | 1,763 to 1,772, median 1,764 | 1,763 to 1,771, median 1,764 |
| a cell that waits, of the host's memory, KiB | 441 to 498, median 466 | 424 to 503, median 454 |

Taken round by round, where the two builds of a round were booted
minutes apart:

- **The pair with a few held** is higher after in six rounds of ten, by
  +0.14 ns in the median of the differences (-5.94 to +1.92): the same.
  A sitting before that, of this change before two of its commits, had
  it higher in seven of ten by +0.7: every op that gives a capability
  called `cell_cap_reserve` whatever it found, and `cap_drop` zeroed the
  slot with `memset`, a call in `sv`, which is built with
  `-fno-builtin`; the check of the free count is now inline, and the
  zeroing `__builtin_memset`.
- **The pair with 250 more held** is 75 ns less in the median, lower in
  every round (-71.8 to -90.9): main's `cap_alloc` walked from slot 1
  past the held slots for the lowest free one, where it pops a free list
  now. A table of 65,534 held costs what one of a few does (below).
- **The ping**, with the send and the `WAIT` in one doorbell, is 1.6 µs
  less in the median of the differences, lower in eight rounds of ten;
  standing, 1.1 µs, lower in seven. Each round trip has two deliveries,
  which walked 256 slots on main and walk the cell's two records of
  endpoints after.
- **The longer pass of `NOP`s** is +0.03 ns in the median of the
  differences, higher in five of ten (-2.02 to +1.85), and
  `tests/hello`'s sync round trip +0.22 µs, higher in six (-3.15 to
  +4.43): the same. `serve`, the doorbell's loop with `dispatch`
  inlined, has the same instructions on the `NOP`'s path; it differs in
  registers and in the offsets of `struct cell`'s fields, which is
  22.5 KiB smaller, so that a few loads lose the `add` of a large
  offset.
- **`sv`'s "cells" line** is the same: the region is address space the
  host backs only where tables grew, and no part of it is promised to
  the room. **A cell that waits** is 12 KiB less in the median, within
  the boots' spread: the slot's part of `sv`'s table of cells is
  22.5 KiB smaller, on huge pages its neighbours share, and the table's
  first step is 10 KiB of its own on three small pages, with the
  page-table pages of a span of its own.

## The second sitting

Main at 7b36371, with #209 in `sv`, against this change on it after the
review's fixes: the slots counted for the holders, and a cell's end
without the walks the review timed (below). Ten rounds of all, the
load average 15 to 23, three times the first's, so that a round trip's
longest is past a millisecond in both builds; then ten rounds of the
pair and the `NOP` pass alone, in the same load. Each row is ten boots
of each build.

| Measure | Before | After |
|---|---|---|
| `tests/hello`, sync, µs per round trip | 32.88 to 47.51, median 35.94 | 32.54 to 45.82, median 34.42 |
| `tests/hello`, exits | 1,001,037 | 1,001,037 |
| `tests/ping`, the send and the `WAIT` in one doorbell, µs per round trip | 63.2 to 104.6, median 71.1 | 62.2 to 242.7, median 69.1 |
| the longer pass of `NOP`s, its own rounds, ns per op | 32.25 to 43.04, median 34.76 | 32.14 to 42.17, median 34.81 |
| a `CAP_CLONE` and its `CAP_DROP`, a few held, its own rounds, ns a pair | 81.09 to 105.18, median 86.16 | 80.26 to 149.79, median 84.89 |
| the same with 250 more held | 151.26 to 246.57, median 160.53 | 80.54 to 139.12, median 85.25 |
| `sv`'s "cells" line, 50 boots each | 1,763 to 1,771, median 1,763 | 1,762 to 1,772, median 1,763 |
| a cell that waits, of the host's memory, KiB | 423 to 520, median 454 | 442 to 496, median 452 |

Round by round in the pair's and the pass's own rounds: the pair with a
few held -0.48 ns in the median of the differences, higher after in
four of ten; with 250 held 74 ns less, lower in every round; the pass
+0.01 ns, higher in five. In the first ten, `tests/hello`'s sync round
trip -1.1 µs, higher in four, and the ping's one-doorbell round trip
-1.0 µs, higher in three. The review's fixes cost a cell of a few
capabilities nothing the load leaves to be seen: what they add to an op
that enters or drops a slot is the counts' compares of its kind, which
were the holders' compares before.

## A table of 65,535

`tests/captable` on this change after the review's fixes, one boot:

```
captable: the clones in 8426 us as the table grew a step at a time, 4869 us again from its free slots
captable: a clone and its drop, 83.19 ns with a few handles held, 82.86 ns with all but one slot held
captable: a message to itself and its event, 31083.00 ns with a few handles held, 31527.00 ns with every slot held
```

- **A step.** The first fill grows the table from 128 slots to 65,536,
  511 steps, and takes longer than the same clones taken again from the
  free slots: over six boots, 3.9 to 7.8 µs a step, median 6.7, which
  writes 128 slots and 128 records, 10 KiB, into pages the host gives it
  then, and asks the machine's room, a read of /proc/meminfo.
- **A full table costs no doorbell more.** A clone and its drop, and a
  message the cell sends itself and its event, cost with every slot held
  what they cost with a few.
- **A delivery by the records it walks.** A scratch cell sent itself
  20,000 messages on one Channel, the best of three passes, with 2
  records in use and with 120, sixty Channels of SEND and RECV at both
  ends, what a share's 128 objects allow: 31.0 to 33.7 µs and 32.4 to
  34.1, three boots, so 3 to 12 ns a record.
- **A slot's share.** Each cell of the tree fills a table of 65,536
  slots and 65,538 records, 5 MiB charged to the share it was spawned
  under; 43 such beside the root's own, whose table stays at every slot
  after its clones are dropped, fill the share of 218 MiB that a slot
  has with 2,048 MiB of memory, and the 44th is refused a step after
  5,755 clones.

## A full table's end, and the walks over others' tables

A scratch cell, not in the tree, run as `compositor=0` to hold the
Input: it spawns a leaf with a handle, the leaf fills its table with
clones of it and says so, and exits at a word; once it has sent the
word, the root times synchronous `NOP`s one by one until the leaf's
ENDED comes, the longest of them being the leaf's end under `sv`'s
lock. Three leaves of each kind in one boot, on this change after the
review's fixes. Before them, the review of the change's head timed the
same with cells of its own.

| A leaf's table at its end | the other cell's longest `NOP`, before the fixes (the review's) | after |
|---|---|---|
| no clones | 0.34 to 0.37 ms | 0.38 to 0.52 ms |
| 65,530 Memory READ clones | 1.5 to 1.6 ms | 1.60 to 1.76 ms |
| 65,530 READ clones of its heap's Space | 34.3 to 34.5 ms | 1.52 to 1.62 ms |
| 65,530 READ clones of the Input | 653 to 677 ms | 1.57 to 1.65 ms |
| 65,530 RECV clones of an endpoint 100 other cells receive on | 39 to 40 ms | 1.8 to 3.2 ms |

A Space capability released its windows by a walk of all 2,048 of the
cell's, after the cell's end had released every one; the walk now stops
at the windows below the cell's top, none at its end. The end checked
an endpoint's list of receivers once for each slot; it checks it once
for each of the cell's records. The Input's holder asked for each READ
slot that left whether the cell held another by a walk from slot 1, the
square of the slots at an end; a count says it now. What is left is the
end itself, each slot leaving once, 1.5 to 1.8 ms for a full table and
in proportion for less, a cell's own work, done once, under its own
share.

The table is walked no more where `sv` asks of another cell: whether it
holds the Display, the Input or the System is its count, and the
replicator's look at whether another holds a space compares the space's
count of capabilities with its own. A page of INSPECT CELLS, the walk of
every cell's table for the System before, took 64 to 108 µs beside
eight cells of 65,000 capabilities each, through `garden cells`: what
the review timed beside 24 small tables, 0.1 to 0.2 ms, where it timed
5 to 23 ms beside 24 full ones, for a page's cost is now its records'
and no table's. A page of INSPECT CAPS still
walks the slots of the table it lists, free ones too, from where it
starts until its buffer is full.

## What a full table cost other cells at a doorbell, and costs now

A scratch cell held 65,000 clones and rang doorbells of 100 `NOP`s
while a cell it spawned timed 20,000 synchronous `NOP`s; built again
holding none, as the control; three boots of each, turn and turn about,
on this change while its delivery still walked the table and on it once
a delivery walked the records.

| The other cell's `NOP` round trip, µs, mean (the longest) | beside no table | beside a full one |
|---|---|---|
| the delivery walking the table | 36.5 to 42.0 (265 to 506) | 69.9 to 78.1 (549 to 1,319) |
| the delivery walking the records | 35.4 to 36.4 (222 to 358) | 36.0 to 38.6 (170 to 671) |

The walk of a full table, 2 MiB, 30 to 45 µs, was made at every
doorbell's delivery under `sv`'s lock, which every other cell's
doorbell waits for; a walk of the cell's records costs what the
endpoints it takes from are.

Not measured: a Raspberry Pi 5; a step timed alone, apart from the
difference of the two fills; a step refused for the machine's room.
