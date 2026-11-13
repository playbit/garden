# 2026-11-13, the store's step 2, format version 3: commits, loads, flushes and small objects against version 2

`sv` keeps its store with the core, `lib/ostore.c`, format version 3
(docs/store.md, docs/store_plan.md step 2), where it kept version 2 of
`sv/store.c`. Every row of "The store" and of "The key-value store, the
tree and the sync" in README.md that a commit, a load or a flush
touches, `tests/hello`'s two numbers, and the step's own: a commit of
one page into an object of one page, a full block and 1 GiB, and as
many small objects as the core holds, created, committed and opened
again.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework. Before is main at b8f4821, after is this
change on it, the commit that is fdce47a since a rebase onto c85c49c,
which changes no file of the store; main's #146 and #147 were merged
after the measurements. The two were booted turn and turn about in one
sitting, three rounds of every program, each boot with `incognito=1` on
a store never written: main on a version 2 image of 8,193 extents, this
change on a version 3 image of 16 GiB. Other sessions' VMs on the Mac
throughout, the load average about 4. A range is over the three boots.

## `tests/hello`

| | main | version 3 |
|---|---|---|
| a synchronous round trip | 29.5 to 30.4 µs | 29.4 to 29.5 µs |
| a batched op | 32 ns | 32 to 34 ns |

## The store

| | main (version 2) | version 3 |
|---|---|---|
| `tests/bench`: `COMMIT` of 1 block with `SYNC` | 10.1 to 10.8 ms | 8.1 to 8.7 ms |
| of 1 block without, the doorbell; to its event | 343 to 496 µs; 8.0 to 8.6 ms | 286 to 333 µs; 8.1 to 9.0 ms |
| `COMMIT` of 32 blocks written whole, with `SYNC` | 67.7 to 71.3 ms | 68.5 to 70.2 ms |
| the same without, the doorbell; to its event | 50.5 to 67.0 ms; 15.4 to 17.3 | 51.0 to 53.9 ms; 16.1 to 18.5 |
| `COMMIT` of 256 blocks with `SYNC` | 473 to 515 ms | 484 to 508 ms |
| a flush alone, the records changed | 9.0 to 9.7 ms | 8.6 to 9.1 ms |
| a commit of one page of block 0, `tests/pages`'s thousand | 366 to 391 µs | 293 to 315 µs |
| bytes a commit of one page writes | 24,576 | 12,288 to 102,400, by the object (below) |
| a snapshot mapping of 1 block, block 0: copied, shared, from the drive | 53 to 58, 42 to 46, 728 to 773 µs | 52 to 54, 41 to 56, 82 to 84 µs |
| a snapshot mapping of 32 blocks: copied, shared, from the drive | 1.60 to 1.73 ms, 0.32 to 0.35, 24.3 to 25.0 | 1.46 to 1.62 ms, 0.31 to 0.33, 2.56 to 2.82 |
| `tests/pages`' snapshot of block 0 after the thousand commits | 63 to 67 µs | 62 to 70 µs |
| `REVISION` after a commit, over nine | 880 to 997 µs | 787 to 950 µs |
| `tests/bench`: a first load of each of 32 blocks written whole, read and hashed | 31.5 to 38.6 ms | 31.6 to 32.1 ms |
| `tests/evict`: a block's first access from the cell, block 0 of two pages | 894 to 924 µs | 813 to 936 µs |
| a block written whole | 880 to 905 µs | 957 to 1,069 µs |
| a block of two pages | 845 to 860 µs | 179 to 195 µs |
| a block never written; one another window loaded | 151 to 153, 129 to 138 µs | 144 to 150, 124 to 131 µs |
| 640 blocks start to end, more than the pool holds: a first access on average | 1,227 to 1,261 µs | 542 to 579 µs |
| a cell's round trips beside a cell whose every access loads a block, mean | 305 to 312 µs | 91 to 95 µs |
| `tests/space`: `COMMIT` of 3 blocks with `SYNC`; of 2 without, and its event | 13.9 to 14.1 ms; 405 to 481 µs, 9.0 to 9.4 ms | 12.1 to 15.9 ms; 329 to 340 µs, 7.9 to 9.8 ms |

What to take from it:

- A commit costs what version 2's did or less: one page into a block
  writes a page and the block's node twice, 12 KiB for an object of a
  block, where version 2 wrote a 24 KiB delta; the flush syncs twice as
  it did, so a `COMMIT` with `SYNC` is the same 8 to 10 ms, the two
  `fsync`s (docs/measurements/store-plan-reads-and-flush.md).
- A block of a few pages loads in one read: its node and the pages its
  last commit wrote are read together, up to eight pages, where version
  2 read a delta's manifest and then each extent its pages lay in. A
  block of two pages loads in a fifth of the time, a snapshot of one
  block from the drive in a ninth, and a cell that loads in a loop
  holds `sv`'s lock for so much less that another cell's round trip
  beside it waits a third as long.
- A block written whole loads as before, one read of 2 MiB and 512
  hashes, about 10% slower in `tests/evict` and the same in
  `tests/bench`.

## A commit of one page, by the object (`tests/objbench`)

200 commits of one page without `SYNC`, the doorbell timed by the cell,
into an object of one page, of one full block, and of 1 GiB with a page
in each block and the written block full; the bytes are `sv`'s commit
lines.

| the object | main | version 3 | bytes, version 3 |
|---|---|---|---|
| one page | 232 to 308 µs | 135 to 139 µs | 12,288: the page, a sparse level 1 node twice |
| one full block | 327 to 346 µs | 246 to 262 µs | 45,056: the page, a dense level 1 node twice |
| 1 GiB, its block full | 328 to 366 µs | 313 to 321 µs | 102,400: the page, the dense level 1 and level 2 nodes twice each |

Version 2 wrote 24,576 bytes for each, a delta extent's head, its
manifest and the page.

## Small objects (`tests/objbench`)

Objects of one page, a word written in each, created and committed 64 to
a commit until the store refuses one, in each of the three rounds above;
then, on an image of its own for each build, not incognito, the first
boot once and the second three times turn and turn about: each object
opened by id in a scattered order, object k × 1,021 mod the count, and
its word read, which loads its block.

| | main | version 3 |
|---|---|---|
| objects until the store refuses one | 251: 256 spaces less the heap, the store and three | 1,017: 1,022 records less the same |
| created, written and committed | 278 to 318 ms, of which the commits 18 to 19 | 344 to 364 ms, of which the commits 72 to 74 |
| opening the store at the next boot | not printed | 15.6 to 17.9 ms, with every record in use |
| a first read, which loads its block, from the cell | 1,210 to 1,231 µs | 143 µs |
| the same under `sv`'s lock | 1,131 to 1,155 µs | 67 to 68 µs |

A commit costs the same an object in both, 0.07 ms. The open is a read a
page of objects 0 and 1, 64 and 33 of them with every record in use, and
one read of the free-space area's front copy, 262 pages. A load of a
block of one page is one read of its node's first copy and the page
after it. Two reads, the node and then its page, took 256 µs a load
under the lock with the same objects, and one read of 32 pages 74 to
77 µs, three boots of each with a window of 8, 32 and 1 page
(lib/ostore.h, `OSTORE_PREFETCH`); in the order the objects were
written, the guest's readahead brings the next object's pages in with
the last, and one read gains nothing there.

## The key-value store, the tree and the sync

| | main | version 3 |
|---|---|---|
| `tests/kvbench`: a transaction of one put and `kv_commit`, in block 0, over 1,000 | 18.2 to 19.0 µs | 18.3 to 18.9 µs |
| the first such transaction after a `cell_commit`, its pages faulted again and the shadow taken | 0.58 to 0.92 ms | 0.63 to 0.95 ms |
| `cell_commit` after one small transaction, without `SYNC`; with | 340 to 359 µs; 9 ms | 253 to 448 µs; 8 ms |
| the big load's `cell_commit` with `SYNC`, 100 MiB | 101 to 111 ms | 102 to 108 ms |
| the compaction's `cell_commit` with `SYNC` | 54 to 57 ms | 55 to 56 ms |
| `cell_space_open` and `cell_kv_open` of the store | 1 ms | 1 ms |
| `tests/kvtbench`: a transaction of one put into the tree, over 1,000 | 60 to 62 µs | 59 to 62 µs |
| the tree store's `cell_commit` with `SYNC` | 13 to 15 ms | 14 to 15 ms |
| `tests/kvsyncbench`, `fork=1`: a pull over the boot Channel, 10 and 1,000 apart | 0.96 to 1.49 ms, 21.0 to 22.8 | 0.88 to 1.21 ms, 19.6 to 23.9 |
| the snapshot of 10,000 entries | 151 to 159 ms | 151 to 179 ms |
| the replicator between two instances linked by `garden link`: a direct pull, 1,000 apart | 23.2, 41.6 and 48.1 ms | 25.5 to 47.3 ms, four pulls |
| a pull through the owner's runtime, 1,000 apart | 47.7 ms | 47.5 ms |
| a commit on one Garden to the program's notice on the other, `tests/kvrbench` loaded while linked | 39.3 ms | 38.3 ms |

The replicator's rows are fewer: each a pair of instances on images of
their own, three pairs a build, and a pair's replicators did not always
begin their pull within the link's 14 seconds, on either build; the
pull through the runtime and the notice ran once a build, on 3254245,
the head before the last commit, which changes only how many pages a
node's read takes. A pull's time is the link's round trips through two
console ports and the owner's acknowledgements (docs/measurements/
k6-snapshots.md), and it moved with neither format.

## What building it found

Four things the first measurements of this change found, each cured in
a commit of its own before the rounds above:

- **`sv`'s commit line**, which names where the first block went for
  `tools/corrupt.sh`, was two dozen writes to the console, each an exit
  to the host: 250 µs of every commit of `tests/pages`, 534 to 557 µs a
  commit with it and 288 to 290 without. Built in a buffer and written
  once, it costs nothing that shows.
- **The core's small copies and compares were calls.** `sv` is built
  with `-fno-builtin`, so a word or a hash copied and two hashes
  compared were calls to `sv`'s functions, `is_zero` a call every eight
  bytes of a page and a hash compare a byte loop: a commit of 32 blocks
  written whole with `SYNC` took 78.8 to 88.7 ms where main took 71.6 to
  76.9, and a snapshot of one block from the drive 950 to 2,900 µs where
  main took 777 to 818.
- **The read of a node's window took pages that were free**, never
  written since the host started and in no cache, so it waited for the
  drive, behind a flush's `fsync` when one was in flight, under `sv`'s
  lock: a snapshot of one block from the drive took 181 to 3,601 µs
  right after `tests/bench`. The window now ends at the first free page.
- **The index of ids filled a bucket at 901 to 919 objects**, splitting
  at half its average load, where linear hashing leaves a bucket not yet
  split at twice the average; split at a quarter, 1,017 objects fit in
  every run.

## Not measured

A Raspberry Pi 5, where a read is no exit to a host. The flush by its
steps, which docs/measurements/store-plan-reads-and-flush.md timed for
version 2 with a patch: version 3's flush writes the records' changed
pages and the bitmap's twice where version 2 hashed and wrote its table
whole, 0.2 ms, and syncs twice as it did. Stores with more objects than
the core holds in memory, 1,022, which a later step lifts. A store that
is full or fragmented. `sv`'s boot to its first cell against main's.
