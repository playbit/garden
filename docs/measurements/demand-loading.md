# 2026-11-12, a block loaded at its window's first access and a clean one evicted: a first access by kind of block, apps/bench, apps/kvbench, the pool's memory, sv's lock and apps/hello before and after

A live `SPACE_MAP` read every block it mapped into a unit of `sv`'s
block pool, under `sv`'s lock, and a unit stayed while a window mapped
it. Now a map loads nothing and a window has no memslot: the cell's
first access to it exits, `sv` loads the block, or finds the unit
another window loaded, makes the memslot and has the access run again;
a load that finds no free unit evicts the clean block taken longest ago
(docs/project.md 10; sv/space.c, `window_fill` and `unit_take`). A
snapshot map still loads at the map.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden
image, Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework. Other sessions' VMs on the Mac throughout,
the load average 4.4 to 7.7. Before is main at 8fe3260, after is this
change; the two booted turn and turn about in one sitting, three boots a
side of each app, each boot on a store image of its own, fresh. A range
is over the three boots.

## A first access, by kind of block

`apps/evict`'s timings: for each kind, eight blocks, each mapped alone
through a handle of its own and its first word loaded (or stored), the
map and the access timed in the cell with `CNTVCT_EL0`, the mean of the
eight. Before, the map does the read and the access takes the stage-2
fault that a memslot made at the map leaves to the first touch; after,
the map is an op and nothing more, and the access is the exit, the
load, the memslot and that same stage-2 fault.

| block | before: map, first access | after: map, first access | together, before and after |
|---|---|---|---|
| block 0 of two pages, a small unit | 802 to 816, 66 to 71 µs | 30 to 38, 879 to 909 µs | 869 to 888, 910 to 948 µs |
| a huge block of a whole revision | 783 to 821, 68 to 74 µs | 30 to 32, 857 to 882 µs | 857 to 889, 888 to 914 µs |
| a huge block of a revision of two pages | 762 to 767, 68 to 79 µs | 31 to 47, 834 to 853 µs | 833 to 842, 866 to 901 µs |
| a huge block never written | 66 to 67, 67 to 70 µs | 30 to 31, 149 to 154 µs | 135 to 137, 180 to 186 µs |
| the same, the first access a store | 65 to 68, 179 to 182 µs | 31 to 36, 187 to 189 µs | 244 to 250, 219 to 224 µs |
| a block another window has loaded: the first load | 66 to 125 µs | 127 to 133 µs | |

The read and its verification moved from the map to the first access
and cost what they cost, 0.75 to 0.8 ms a block whatever the
revision's size: a revision of two pages costs nearly what a whole one
does, its 512 pages hashed either way. What the mechanism adds is the
last row: a block already in the pool, where nothing is read, costs
127 to 133 µs at its first access against main's 66 to 67 (one boot
125), so about 60 µs more a block. That is one more exit to `sv` and
back, about 30 µs nested (`apps/hello`'s round trip below), a memslot
made in it, about 17 µs (docs/measurements/memslot-wait.md), and the
registers an MMIO load's run again reads and writes back (sv/vm_kvm.c,
`vm_access_again`), which were not timed apart. A block never written is
zeroed at its first access instead of at the map, 2 MiB, and costs
45 µs more together. A first store is one exit as before: the load,
the shadow and the writable memslot in one, 25 µs less together.

## A space larger than the pool

`apps/evict`: a space of 640 blocks, a quarter more than the pool's 512
huge units, each a revision of two pages but eight of whole ones,
mapped in one `SPACE_MAP` and read start to end, back, and start to end
again after a second cell has loaded 16 blocks of its own. Main
refuses the map. A first access is counted as one that left the cell
when it took 10 µs or more.

| pass | time | first accesses that left the cell | each, on average; the longest |
|---|---|---|---|
| the map of 640 blocks | 38 to 119 µs | | |
| start to end | 758 to 800 ms | 640 | 1.18 to 1.25 ms; 3.2 to 13.2 ms |
| end to start | 118 to 138 ms | 129 to 139 | 0.85 to 1.07 ms; 2.3 to 3.0 ms |
| start to end again, after the second cell | 492 to 552 ms | 513 to 516 | 0.95 to 1.07 ms; 1.8 to 2.2 ms |

First in, first out does what it is expected to: the second pass loads
only the 128 blocks the first evicted, one or two more where the
machine's memory refused a unit, and a third pass in the first one's
order loads nearly every block again, since each was evicted before its
turn came, as least recently used would have done too. A first access
from the cell is 1.2 ms where `sv` times its own part at 0.72 to 0.78 ms
on average (below): the rest is the exit, the access run again and the
stage-2 fault, about 0.3 ms with the eviction's memslot deleted in it.

## apps/bench

| row | before | after |
|---|---|---|
| `SPACE_MAP` of 32 blocks without revisions | 20.8 to 21.1 ms | 69 to 71 µs |
| fill 64 MiB, a space: the stores, the first to each block an exit | 57.6 to 65.8 ms | 75.3 to 78.5 ms |
| the two together | 78.4 to 86.6 ms | 75.4 to 78.6 ms |
| first store to each of 32 blocks after a commit | 10.7 to 11.1 ms | 10.8 to 11.0 ms |
| fill 512 MiB, a space (the map of 256 blocks before it not timed) | 374 to 396 ms | 499 to 508 ms |
| `COMMIT` of 256 blocks with `SYNC` | 496 to 516 ms | 534 to 600 ms |
| `SPACE_MAP` of 32 blocks with revisions | 27.4 to 37.8 ms | 32 to 34 µs |
| a first load from each of them, read and hashed | 2.4 to 2.7 ms | 31.2 to 38.5 ms |
| `SPACE_MAP` of 256 blocks with revisions | 327 to 352 ms | 33 to 34 µs |
| a first load from each of them, read and hashed | 18.8 to 21.2 ms | 373 to 432 ms |

The two rows of first loads are new in `apps/bench` with this change:
its rows "SPACE_MAP of 32 blocks, read and hashed" and "of 256" timed the
map alone, which reads nothing now. A map and the loads of a space are
what the map was before; 256 blocks cost 7 to 16 % more together, the
60 µs a block of the mechanism. The 256-block commit's own work, by its
line, is 437 to 456 ms before and 448 to 496 after, 29 blocks hashed
without a shadow in both: the rest of the row is the flush, whose
`fsync` varied. A first store after a commit is unchanged, since the
window keeps its unit through the commit.

## apps/kvbench

| row | before | after |
|---|---|---|
| `cell_space_open` and `cell_kv_open` of a store of 84 blocks | 68 to 72 ms | 1 ms |
| `kv_verify` of it, every page read | 15 to 16 ms | 39 to 43 ms |
| `kv_fork` | 1.82 to 2.61 ms | 2.45 to 2.64 ms |
| a scan of 11,002 entries | 407 to 458 µs | 422 to 459 µs |
| `kv_get` of a present key | 208 to 250 ns | 208 ns |
| 10,000 small entries put and `kv_commit` | 9.41 to 9.66 ms | 9.16 to 9.56 ms |
| 100 MiB of values put and `kv_commit` | 95 to 102 ms | 93 to 101 ms |

The open reads block 0, where the meta page is, and nothing else, so it
costs a millisecond where it read every block of the store. The verify,
which reads every page in use, pays for the blocks it reaches, 24 to
28 ms more, where the open saved 67 to 71: 57 of the store's 84 blocks
are free after the compaction and nothing reads them. The rest of the
rows run on blocks already loaded and do not move.

## The pool's memory

What the pool holds of the host's memory at the end of a cell, while
its windows still map what it touched, by a print added for the
measurement and not kept, on the second boot of each app, as
docs/measurements/pool-small-block-zero.md measured it.

| run | before | after |
|---|---|---|
| apps/counter (a heap of one block) | 4 KiB | 4 KiB |
| apps/journal (a heap and a small table) | 20 KiB | 20 KiB |
| apps/kvt (a heap and a tree of 1,000 entries) | 376 KiB | 368 KiB |
| apps/notes (a heap, a store and a photo space a boot) | 28,688 KiB | 28,688 KiB |
| apps/kv (a store of 40 MiB, read back) | 42,544 KiB | 26,160 KiB |
| apps/pages (32 blocks, a byte in each) | 63,544 KiB | 63,544 KiB |

A cell that touches every block it maps holds what it held; one that
maps more than it reaches holds only what it reaches: `apps/kv`'s second
boot reads back 1,000 entries and opens its store, 8 of its 20 huge
blocks never touched.

## sv's lock

A load holds `sv`'s lock while it reads the block from the drive and
verifies it, as the map did. `sv`'s pool line at the end of an
`apps/evict` run: 4,114 to 4,248 first accesses, 0.72 to 0.78 ms each
under the lock on average, the longest 3.5 to 13.0 ms (the eviction's
memslots and a slow read together); 2,373 to 2,507 units evicted.

What another cell's doorbell waits meanwhile, as apps/stall measures it
(docs/measurements/flush-off-lock.md): `apps/evict`'s two seconds of NOP
round trips beside a cell that reads the 640 blocks in a loop.

| beside | round trips | mean | longest | of 1 ms or more |
|---|---|---|---|---|
| a cell whose every access loads a block | 6,439 to 6,859 | 292 to 311 µs | 2.9 to 3.3 ms | 17 to 61 |

A cell that streams through more than the pool holds has the lock most
of the time, and every other cell's op waits a load behind it, ten times
its own round trip on average. Main cannot run that cell, but holds
the lock longer in one go: a map of 32 blocks holds it 27 to 38 ms, one
of 256 blocks 0.33 to 0.35 s, during which no op of any cell is served.
Taking the drive's read out of the lock, as the flush's write was
(docs/m3.md 3), is what would bring the wait down to a memslot's.

## apps/hello

| | before | after |
|---|---|---|
| a synchronous round trip | 28.9 to 30.9 µs | 29.5 to 31.2 µs |
| a batched op | 31 to 33 ns | 32 to 33 ns |

The round trip does not touch a window. Its run has one exit more
than before, the first access to its heap's block 0, whose header the
runtime reads before `cell_main`.

## Not measured

A Raspberry Pi 5. An order of eviction other than first in, first out.
A workload of many cells loading at once. The register handling of an
MMIO load run again, apart from the exit's other parts.
