# 2026-11-13, the store's limits lifted: opens, flushes and commits at 1,022 and at 16,382 objects, and what the tables cost

The step after step 2 of docs/store_plan.md: objects 0 and 1 are trees
whose every node is one sparse page, the core holds 16,384 records for
1,024 and takes a device of 64 GiB for 16, and its reserve is at least
the largest flush. Measured: what the old sizes cost now, what the new
ones cost, and what the larger tables take from the machine.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework. Before is main at ae97bd3, after is this
change on it, but for one condition in the flush that was always false
and went after the runs. The two were booted turn and turn about in one
sitting, three rounds, on images of 16 GiB: with `incognito=1` on a
store never written where a row does not say otherwise. Other sessions'
VMs on the Mac throughout, the load average 3.8 to 4.9. A range is over
the three boots. `tests/objbench` makes objects until the store refuses
one; for the rows at 1,017 objects this change ran it with its count
held to 1,017, a build of the test that is not in the tree.

## What did not move

| | main | this change |
|---|---|---|
| `tests/hello`: a synchronous round trip | 31.1 to 32.5 µs | 30.5 to 31.7 µs |
| a batched op | 33 to 34 ns | 32 to 33 ns |
| `tests/bench`: `COMMIT` of 1 block with `SYNC` | 8.2 to 9.1 ms | 8.4 to 9.0 ms |
| of 1 block without, the doorbell; to its event | 299 to 310 µs; 8.5 to 9.0 ms | 279 to 317 µs; 8.3 to 9.1 ms |
| `COMMIT` of 32 blocks written whole, with `SYNC` | 68.1 to 69.3 ms | 70.4 to 71.6 ms |
| the same without, the doorbell; to its event | 52.9 to 64.2 ms; 16.7 to 18.4 | 53.2 to 57.3 ms; 15.8 to 19.0 |
| `COMMIT` of 256 blocks with `SYNC` | 492 to 512 ms | 509 to 520 ms |
| a flush alone, the records changed | 7.9 to 9.1 ms | 8.7 to 10.9 ms |
| a first load of each of 32 blocks written whole | 32.5 to 42.8 ms | 35.2 to 41.3 ms |
| `tests/pages`: a commit of one page of block 0, the thousand | 301 to 306 µs | 304 to 310 µs |
| `tests/objbench`: a commit of one page into an object of one page, a full block, 1 GiB | 134 to 160, 249 to 271, 317 to 342 µs | 132 to 161, 245 to 293, 309 to 352 µs |
| 1,017 objects of one page created, written and committed; of which the commits | 365 to 369 ms; 72 to 75 | 358 to 398 ms; 73 to 81 |
| a first read of each of them at the next boot, in a scattered order | 145 to 150 µs | 147 to 148 µs |

`COMMIT` of 32 and of 256 blocks with `SYNC` read 2% higher in every
round, 1.5 and 9 ms. Nothing in this change is on a block's write; the
same commits on the store of 16,000 objects below, run later, took 68.6
to 70.6 and 492 to 498 ms. Not explained, and not chased.

## Opening the store

`sv`'s line, the time of `ostore_open`. With 2 objects: four boots of
`tests/counter` on an image of its own, the last three. With 1,022:
`tests/objbench` once and then three boots more. With 16,382: the same
on this change.

| objects | main | this change |
|---|---|---|
| 2 | 3.9 to 4.3 ms | 6.5 to 6.9 ms |
| 1,022, every record main has | 12.4 to 12.8 ms | 10.1 to 10.5 ms |
| 16,382, every record this change has | refused | 72.0 to 82.3 ms |

- **A small store opens 2.6 ms slower.** Its reads are 11 of 270 pages
  in 1.8 to 1.9 ms, counted and timed by temporary code in `sv`; the
  rest is memory. The tables are in more places: the three bitmaps are
  2 MiB each where they were 512 KiB, and the records, the index and
  their pointers each begin a table of their own, so an open first
  touches about four more huge pages of `sv`'s static data than main's
  6 MiB did. That each costs most of a millisecond is an inference from
  the difference, not a measurement.
- **With 1,022 objects it opens 2.3 ms faster**, the 2.6 included: a
  level-1 node's pages are read a run of consecutive places a read,
  where main read a page a read, 97 of them.
- **With every record in use it is 77 ms**, 4.7 µs an object, and
  nearly all of it reads: 563 reads of 1,831 pages in 67 to 68 ms,
  119 µs a read. The 1,024 table pages and 516 buckets lie in about 530
  runs of three pages, because the 286 flushes of the run that made
  them each wrote the few pages that changed wherever the free space
  was. Nothing gathers them.

## With 16,000 and 16,377 objects

This change alone. `tests/objbench` until the store refuses, three
rounds with `incognito=1` and once on an image of its own; then three
boots more of it, which open each object. And `tests/bench`, three
boots, on an image a build of `tests/objbench` held to 16,000 objects
had filled, since `tests/bench` makes spaces.

| | |
|---|---|
| objects until the store refuses one | 16,377: 16,382 less the heap, the store and three |
| created, written and committed; of which the commits | 5.55 to 5.87 s; 1.21 to 1.28 s |
| an object, and its share of a commit | 0.35 ms and 0.075 ms, as at 1,017 |
| a first read of each at the next boot, in a scattered order | 192 to 194 µs |
| beside 16,000 objects: `COMMIT` of 1 block with `SYNC` | 8.6 to 9.1 ms |
| of 1 block without, the doorbell; to its event | 273 to 322 µs; 8.6 to 8.7 ms |
| a flush alone, the records changed | 9.1 to 10.1 ms |
| `COMMIT` of 32 blocks without `SYNC`, to its event | 20.5 to 21.3 ms |

A create and a commit cost at 16,000 objects what they cost at 1,000,
and so does a flush, whose two `fsync`s are its time. The flush after
32 whole blocks reads 2 to 3 ms longer than on an empty store, in three
boots of each. A first read is 45 µs slower than among 1,017 objects.
Not measured: why; the objects lie over sixteen times as much of the
drive.

## What the tables cost

| | main | this change |
|---|---|---|
| the core's tables, `struct ostore` | 6.0 MiB | 23.7 MiB |
| `sv`'s static data | 108.9 MiB | 126.6 MiB |
| cells the machine's memory holds at `sv`'s start, its "cells" line | 1,781 to 1,785 | 1,759 to 1,767 |

`sv` counts its static data as promised to it whether it is touched or
not (sv/room.c), so the 17.7 MiB are 17 cells of a machine of 2 GiB,
whatever the store holds. With the limits at 1 TiB and 131,072 records,
which this change had first, the tables were 234 MiB and the line said
1,546, one boot. docs/store_plan.md 12 has what is owed for it and the
way out.

## What to take from it

- Nothing a cell waits for moved: a round trip, a commit, a flush, a
  load.
- The table of objects costs what it holds. Sixteen times the objects
  are sixteen times the time to make them, and a flush beside them is
  the flush it was.
- An open is the one thing that grows with the count: 4.7 µs an object
  once flushes have scattered the records, 77 ms at the limit, where
  `sv` otherwise starts in 25. It is the price of holding objects 0 and
  1 in memory whole, and with the 2.6 ms of a small store's open it is
  part of what docs/store_plan.md 12 calls the debt.

Not measured: a device of more than 16 GiB under `sv` (the model test
formats one of 64 GiB and runs a seed on 32); an open after the table's
pages were written in one flush; the Pi.
