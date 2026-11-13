# 2026-11-12, block 0 of every space on the host's small pages: the pool's memory, apps/kvbench, apps/kvtbench, apps/pages, apps/revreader and apps/hello before and after

`sv`'s block pool held every mapped block in a unit of 2 MiB on a huge
page, so a cell with any persistent state held 2 MiB of the host, and
4 MiB once a commit took a shadow, however little it stored. Now block 0
of every space, its shadow and its old revisions are in units on the
host's small pages that hold only the pages of the block that are not
zero, and every later block is in a 2 MiB unit as before (sv/space.c;
docs/revisions.md 3, "The pool"). A free small unit gives its pages back;
the commit's diff of a small unit reads only the pages the host has for
it or its shadow.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework; every boot with `incognito=1`. Other
sessions' VMs on the Mac throughout, the load average 4.5 to 5.2.
Before is main at 9b56e4f with one line added that prints the pool's
memory, after is this change; the two builds were booted turn and turn
about in one sitting, three boots a side of each app, each on a store of
its own, fresh for the times. A range is over the three boots.

## The pool's memory

What the pool holds of the host's memory, its pages present and mapped
exclusively in `/proc/self/pagemap` (sv/room.c, `room_absent`), on a
later boot of each app, at the end of its cell while its windows still
map its blocks, by a print added for the measurement and not kept.
After the cell, a small unit is free and holds nothing; `sv`'s line at
the end of a run now says what the pool holds then.

| run | before | after |
|---|---|---|
| apps/counter (a heap of one block) | 4,096 KiB | 4 KiB |
| apps/journal (a heap and a small table) | 8,192 KiB | 20 KiB |
| apps/kvt (a heap and a tree of 1,000 entries) | 6,144 KiB | 368 KiB |
| apps/notes (a heap, a store and a photo space a boot) | 40,960 KiB | 28,688 KiB |
| apps/kv (a store of 40 MiB) | 49,152 KiB | 42,544 KiB |
| apps/pages (32 blocks, a byte in each) | 71,680 KiB | 63,544 KiB |

A small object costs what it holds: the counter's heap is one page, the
journal's heap and table five. An object of many blocks saves its first
block and its first block's shadow, 2 to 4 MiB, and keeps 2 MiB for each
later block it maps, as `apps/pages` shows. Every app's sweep on a fresh
store and after a populating boot printed what it printed before
(the PR has the list).

## apps/kvbench

Each boot on a fresh store. `kvbench`'s store grows to 58 blocks with
the large load and 84 with the compaction, so a small transaction is in
block 0 and the large load in the huge units.

| what | before | after |
|---|---|---|
| 100 MiB of 4,080-byte values put and `kv_commit` | 102 to 109 ms | 103 to 108 ms |
| the large load's `cell_commit` with `SYNC` | 106 to 114 ms | 110 to 115 ms |
| `kv_compact` | 42 to 50 ms | 52 to 57 ms |
| the compaction's `cell_commit` with `SYNC` | 56 to 63 ms | 54 to 55 ms |
| `kv_verify` | 16 to 17 ms | 16 ms |
| 10,000 small entries put and `kv_commit` | 1.56 to 1.61 ms | 9.53 to 9.59 ms |
| one small put and `kv_commit`, after a `cell_commit` | 0.34 to 0.58 ms | 1.08 to 1.33 ms |
| `cell_commit` after it, without `SYNC` | 345 to 381 µs | 400 to 677 µs |
| `cell_commit` after it, with `SYNC` | 8 to 10 ms | 8 to 10 ms |
| 1,000 small transactions, a put and `kv_commit` each, no `cell_commit` between | 12.2 to 13.2 ms | 24.7 to 25.7 ms |
| `kv_get` of a present key | 166 ns | 208 to 250 ns |
| `kv_fork` | 0.37 to 0.41 ms | 2.38 to 2.54 ms |

A large object is unmoved: its blocks past the first are on huge pages
as before; the compaction, which rewrites block 0 among the rest, is 5
to 10 ms slower. What a small table costs now is in the rows below it.
Every page of block 0 a cell touches first is a stage-2 fault, about
30 µs nested, where a huge page was one fault for 2 MiB: the 10,000
small entries touch some 250 new pages, 8 ms. A commit remakes the
windows' memslots read-only, which drops their stage-2 entries, so the
cell's first transaction after a `cell_commit` faults again on every
page of block 0 it touches, and its first store takes the shadow, a
copy of the block's pages that are not zero into pages the host gives
then: together 0.7 ms more for that transaction. The three were not
separated. Between `cell_commit`s a small transaction is 12.5 µs more,
25 µs, for the pages its copy-on-write touches first, three a
transaction. A read is 25 to 50 % slower, a page of stage 2 where there
was a block. The spike that measured the whole pool on small pages
(design record of 2026-11-12, section 16; not in the tree) had 158 to
178 ms for the 1,000 transactions and 1.6 s for the large load.

## apps/kvtbench

Each boot on the store the sweeps left, a store of its own a boot.

| what | before | after |
|---|---|---|
| 10,000 entries into the map, one transaction | 1.52 to 1.62 ms | 9.51 to 9.59 ms |
| 10,000 entries into the tree, one transaction, a put | 6.6 to 7.3 µs | 8.2 to 9.0 µs |
| 1,000 transactions of one put into the map, each | 11.2 to 11.4 µs | 17.4 to 19.0 µs |
| 1,000 transactions of one put into the tree, each | 62 to 65 µs | 62 to 65 µs |
| `kvt_get` of a present key | 166 ns | 291 to 333 ns |
| the merge of 1,000 | 7.2 to 8.0 ms | 8.4 to 12.8 ms |

The same costs as `apps/kvbench`'s: pages of block 0 touched first, and
reads through a stage 2 of pages. A tree's transaction is unmoved, its
hashing larger than its faults.

## apps/revision with apps/revreader

A snapshot mapping of the store's blocks under the writer, its store a
round ahead (docs/kvr.md 2).

| what | before | after |
|---|---|---|
| a snapshot of 1 block: copied, shared, from the drive | 81, 44, 748 to 755 µs | 55 to 58, 44 to 45, 768 to 778 µs |
| of 32 blocks | 1.63 to 1.70, 0.44 to 0.46, 23.7 to 23.8 ms | 1.61 to 1.63, 0.44 to 0.46, 23.6 to 24.1 ms |

The block of one is block 0: its copy is the pages it holds. Read from
the drive it is 20 µs slower, read whole into a buffer and its pages
that are not zero copied into the unit.

## apps/pages

Each boot on a fresh store: page 7 of block 0 committed a thousand
times, a commit each, and a snapshot of block 0 after them.

| what | before | after |
|---|---|---|
| a commit of one page, of the thousand | 565 to 692 µs | 369 to 468 µs |
| a snapshot of block 0 after them | 86 to 110 µs | 63 to 65 µs |

Faster: the commit compares and the snapshot copies the pages the host
has for the unit and its shadow, a few, where they compared and copied
2 MiB. `sv`'s commit line on a later boot, one page of block 0: 239 and
301 µs before, 183 and 187 after.

## apps/hello

| | before | after |
|---|---|---|
| a synchronous round trip | 31.1 to 32.2 µs | 30.6 to 31.6 µs |
| a batched op | 33 to 45 ns | 33 to 34 ns |

The ring is not on this path; unmoved.

## The cells line

`sv`'s count at startup of the cells the memory holds, at 1 MiB a cell,
is 1,783 or 1,784 where it was 1,792 or 1,793, in every boot of the
sweeps: the small units' manifests, 18 KiB each, 9 MiB, and the 2 MiB
buffer a small block is read into are `sv`'s static data, which the
room counts as promised until the host has backed it (sv/room.c).

## Not measured

The cost of a small unit's release beside many cells: it is a
`madvise(MADV_DONTNEED)`, which KVM's MMU notifier hears in every VM of
`sv`'s, one per cell, and a commit of a block 0 releases its shadow.
The head that was measured differs from the PR's by one check, a read
of the page map, about 1 µs, when a small unit is taken. The Pi, whose
pages are 16 KiB and whose faults are not nested.
