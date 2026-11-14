# 2026-11-13, the store counts what its next flush owes: commits, flushes and creates beside main, and what the reserve holds back

The step after the store's limits (docs/store_plan.md 5, decision 18):
the core counts the pages its next flush takes at the most and refuses
an operation the free pages would not cover above the reserve, and the
reserve is a sixty-fourth of the device again, where it was at least the
largest flush and an extent. On the cell-to-`sv` path the change is a
count kept where a record page is marked and one compare at a create, a
grow and a transaction's begin. Measured: whether a commit, a flush or a
create moved.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework. Before is main at fa0f894, after is this
change on it. The two were booted turn and turn about in one sitting,
five rounds, main first in each, with `incognito=1` on an image of
16 GiB never written: `tests/bench`, `tests/objbench`, and in rounds 1
to 3 `tests/hello` after them. Other sessions' VMs on the Mac
throughout. Round 1 began as this session's builds ended, the load
average 10.7; it read 4.7 after round 3 and 3.7 after round 5.

## The rows

A range is over rounds 2 to 5, four boots; round 1 is beside it.

| | main | this change | round 1: main, this change |
|---|---|---|---|
| `tests/bench`: `COMMIT` of 1 block with `SYNC` | 8.2 to 8.9 ms | 8.3 to 9.4 ms | 8.6, 8.5 |
| of 1 block without, the doorbell; to its event | 288 to 338 µs; 7.8 to 8.2 ms | 282 to 303 µs; 7.8 to 10.4 ms | 306, 437; 9.2, 8.8 |
| `COMMIT` of 32 blocks written whole, with `SYNC` | 66.1 to 71.0 ms | 67.6 to 69.8 ms | 69.3, 76.1 |
| the same without, the doorbell; to its event | 51.6 to 53.1 ms; 16.4 to 18.3 | 51.8 to 53.2 ms; 16.2 to 18.2 | 53.4, 63.7; 19.2, 18.5 |
| `COMMIT` of 256 blocks with `SYNC` | 403 to 454 ms | 406 to 408 ms | 416, 495 |
| a flush alone, the records changed, rounds 2 and 3 | 7.8 to 8.3 ms | 7.7 to 8.3 ms | 8.1, 8.4 |
| the same, rounds 4 and 5 | 10.4, 23.5 ms | 22.1, 21.9 ms | |
| `tests/objbench`: a commit of one page into an object of one page, a full block, 1 GiB | 133 to 142, 242 to 258, 317 to 329 µs | 138 to 146, 244 to 254, 317 to 323 µs | 148, 265, 332; 184, 321, 418 |
| 16,377 objects of one page created, written and committed; of which the commits | 5.57 to 5.79 s; 1.21 to 1.25 | 5.55 to 5.90 s; 1.20 to 1.25 | 5.75, 6.34; 1.24, 1.34 |
| `tests/hello`, rounds 2 and 3: a synchronous round trip; a batched op | 31.0 to 32.2 µs; 33 ns | 30.9 to 33.2 µs; 33 to 34 ns | 35.8, 31.2; 40, 33 |

- **Nothing moved.** In rounds 2 to 5 every row of the change lies in
  main's range or within a few percent of it, on either side.
- **Round 1 is the load, not the change.** The change's boots of
  `tests/bench` and `tests/objbench` in it read 10 to 25% high in most
  rows, the commit of 256 blocks among them, where the change is one
  compare beside 131,072 pages hashed and written; main's `tests/hello`,
  which ran just before them, is at
  35.8 µs where it is 31 to 33 otherwise. The four rounds after it do
  not repeat it.
- **The flush alone in rounds 4 and 5 is the method.** It is the first
  flush of a boot, and in those rounds a boot came seconds after the
  boot before it, with no 32 s of `tests/hello` between: it took
  10.4 ms once and 22 to 24 ms three times, on either build. Not
  chased; a flush's time is its two `fsync`s, the host's.
- **The stores end the same.** After `tests/bench` 4,046,286 pages are
  free on both builds in every boot, and after `tests/objbench`
  4,138,855: the flushes take the pages they took.
- `sv`'s "cells" line says 1,764 to 1,767 on both: the count is 136
  bytes of `struct ostore`.

No row of [README.md](README.md) is replaced.

## What the reserve holds back

By the constants, not measured: what no cell's operation may take.

| device | main | this change |
|---|---|---|
| 256 MiB, the smallest | 3,649 pages, 14.3 MiB | 1,024 pages, 4 MiB |
| 912 MiB and more | a sixty-fourth | a sixty-fourth |
| 16 GiB, the image `make` creates | 65,536 pages, 256 MiB | the same |

On main a flush took its pages from the reserve. Now it takes them from
above it, and an operation is let in only with them free: beside the
reserve and its own pages a create asks for 28 free pages, a clone for
32, a grow for 8, a transaction of n blocks for 4 n + 4 beside the 573 n
of its blocks, and all of them for what is owed already.

Measured once on each build, under `sv` on an image of 256 MiB, a file
of that size in place of `_build/store.img`: `tests/notes` booted again
and again, each boot a commit of 10 blocks that takes 4,099 pages, until
a commit is refused.

| | main | this change |
|---|---|---|
| notes posted before a commit is refused | 14 | 15 |
| pages free of 65,536 when it is refused | 8,118 | 4,019 |

A transaction of 10 blocks asks for 5,730 pages above the reserve: main
refuses the fifteenth with 8,118 free, 3,649 of them its reserve, and
the change takes it and refuses the sixteenth. The refused commit is the
cell's failure, `sv` runs on, and the next boot opens the store.

## How close the count is

From the model test (`lib/test/ostore_test.c`, `flush_begin`), which
counts what is owed again from the marks before every flush's begin and
compares it with the pages the flush took: 427 flushes that were owed
pages, in the seeds and the phases after them.

| a flush of | owed | took |
|---|---|---|
| a commit or a grow on a store of a few objects | 8 | 4 |
| a create on the same | 16 | 8 |
| 40 to 99 creates, on a store of up to 2,600 objects | 30 to 152 | 22 to 148 |
| 2,250 creates | 438 | 432 |
| a device filled until a grow is refused (`room`) | 1,278 | 1,274 |
| every record and bucket the core holds (`records`) | 3,134 | 3,130 |

The count is over by 4 pages in 280 of them, by 6 in 34 and by 8 in
112, whatever the flush's size: two for each node counted above level 1
that a tree of one node does not have. Once it is over by 14, in the
phase that fills one bucket, where splits left three buckets as they
were. After the flush of the filled device 10 pages were free above the
reserve.

## What to take from it

- The count costs nothing that a boot can show, on a commit, a flush or
  a create.
- A device under 912 MiB gives cells what the larger reserve held back,
  10.3 MiB of the smallest, one commit of 16 MiB more on a device of
  256 MiB. `sv`'s 16 GiB image is as it was.
- What is held back for a flush is what it takes and at most 8 pages
  more.

Not measured: a store within a few hundred pages of full under `sv`,
where a create's and a grow's refusals are (the model test fills one to
the page); the Pi.
