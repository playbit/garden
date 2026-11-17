# 2026-11-17, the cache of spaces' blocks sized by the machine (the pools, step 2, rsms/garden#231): a first access, an eviction, a commit and tests/hello against step 1, what the tables cost the cells, and what sv's lock is held for at a cell's end and at a drop

The block pool's huge units were 512, 1 GiB of blocks for every machine.
With this step they are half of what the machine holds at startup, never
fewer than 512 (sv/space.c, `space_init`); the units' records are one
mapping made at startup at the pool's size, and a unit's node is asked
of the room with the unit (`unit_room`); a block's unit is found by a
table, a free unit by a bitmap, a victim and a disposable shadow by
lists whose walks move each unit they pass to the newest end
(`list_take`), the dirty units by a list, where each was a scan of the
512 units of a kind; one space's dirty units, every slot's, are at most
what one COMMIT writes, 1,024; and a cell whose space windows have more
than four memslots ends its VM before they go (sv/cell.c,
`cell_finish`). This entry has what that costs where the pool stays 512,
what it buys where it grows, and what the larger cache does to `sv`'s
lock.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, nested under
Virtualization.framework; every boot with `incognito=1`, the VM's memory
2,048 MiB unless a size is named (`run.sh`'s `mem=`). Other sessions' VMs
ran on the Mac throughout, more of them for the main set below, whose
`tests/hello` reads 31 to 36 µs where a quiet Mac reads 29. "Before" is
rsms/garden#218 at 0adc50e6, the pools' first step, whose `sv` is
main's at 228a8f52 and the step; "after" is this PR's code on main at
228a8f52. Main gained rsms/garden#224, the store's step 3b, after the
sets were run, and then #218 itself, as 5c89bff9, with its review's
fixes; the PR was moved onto both. Neither build has them: of the paths
measured here #224 adds a check of a COMMIT's owners, and #218's fixes
a small unit's clearing in place while a VM is busy in a mapping's end,
which no test here makes. The two
builds' initramfs were booted turn and turn about by `_build/vzrun`
directly, three boots each unless said, with the same test binaries from
the share. Two earlier sets, of this PR before its first review's fixes
(the tables promised whole, the walks without the move, the pool's dirt
bounded for the pool), gave the same numbers where the fixes change
nothing, and are named below where they add something.

## The pool, and what its tables cost the cells

| VM | huge units | `sv: cells:` before | after |
|---|---|---|---|
| 2,048 MiB | 512 | 1,764 to 1,766 | 1,783 |
| 4,096 MiB | 896 | 3,770 to 3,772 | 3,790 to 3,798 |
| 8,192 MiB | 1,920 | 7,778 to 7,786 | 7,798 |
| 32,768 MiB | 7,936 | 31,805 to 31,808 | 31,825 to 31,826 (two boots) |

- What is promised whole is a unit's record, its entry in the table, its
  bit and its place in the list of dirty units, about 64 bytes a unit:
  less than 3 MiB on a machine of 128 GiB. A unit's node, 20 KiB, is
  asked for when the unit is first taken. Before, the nodes of 1,024
  units were 20 MiB of `sv`'s static data, promised whatever the pool
  held, and the cells line is that much higher on every size. With the
  nodes promised whole, the first sets read 1,761 on 2,048 MiB, 7,747
  to 7,749 on 8,192 and 31,658 to 31,659 on 32,768.

## 2,048 MiB: the pool as it was

`tests/evict`: a space of 640 blocks written in batches of 64 and
committed, then what a first access costs by kind of block, then the
whole space mapped once and read start to end, end to start, and start to
end again, each first access a load from the drive and, once the pool is
full, an eviction; then two seconds of `NOP` round trips beside a cell
that reads the space in a loop. `tests/pages`: a page of block 0
committed a thousand times. `tests/hello`.

| | before | after |
|---|---|---|
| a first access to block 0, small | 944 to 1,581 µs | 856 to 1,429 µs |
| to a block of a whole revision | 1,012 to 1,186 µs | 960 to 1,160 µs |
| to a block of a revision of two pages | 187 to 202 µs | 191 to 205 µs |
| to a block never written | 149 to 181 µs | 150 to 164 µs |
| a first store to a block never written | 181 to 210 µs | 180 to 198 µs |
| a first access to a block another window loaded | 139 to 150 µs | 133 to 150 µs |
| start to end: 640 first accesses, 128 of them evicting, each | 596 to 612 µs | 585 to 607 µs |
| end to start: 128 to 144 first accesses, each evicting | 345 to 576 µs | 384 to 533 µs |
| start to end again: 513 to 523, each evicting | 343 to 384 µs | 320 to 395 µs |
| a first access under `sv`'s lock, the run's mean, `sv`'s pool line | 192 to 202 µs | 187 to 210 µs |
| round trips beside the reader, mean | 96.1 to 102.0 µs | 92.1 to 113.1 µs |
| a commit of one page, `tests/pages` | 311 to 361 µs | 311 to 365 µs |
| `tests/hello`, synchronous | 31.5 to 31.8 µs | 31.4 to 35.6 µs |

- Nothing moved beyond the spread, which is wide on this Mac. The
  first sets, on a quieter one, had the commit of a page at 284 to 303
  µs before and 290 to 308 after over nine boots each, `tests/hello`
  at 29.2 to 32.1 before and 29.1 to 32.7 after, and a first access
  start to end at 535 to 548 before and 535 to 566 after.

## 8,192 and 32,768 MiB: the cache holds the space

| | before | after |
|---|---|---|
| start to end: 640 first accesses, each | 565 to 633 µs | 679 to 760 µs |
| end to start | 129 to 131 first accesses, 43 to 80 ms | 0 to 4, 1 to 2 ms |
| start to end again | 513 to 518 first accesses, 162 to 203 ms | 0 to 3, 0 ms |
| round trips beside the reader, mean | 92.5 to 114.6 µs | 32.3 to 35.0 µs |
| `sv`'s pool line: first accesses, units evicted | 8,013 to 9,035, 6,272 to 7,294 | 1,995, 0 |

Five boots each, three on 8,192 MiB and two on 32,768; the two sizes did
not differ. The after's few first accesses in the later passes are
counted by their time in the cell, which a busy host stretched past the
test's mark: `sv`'s pool line has none.

- Every block stays in the pool once loaded: the later passes leave the
  cell at no block, and the reader beside the probe loads nothing under
  the lock, so the probe's round trips are the machine's, a third of
  what they are while blocks are loaded.
- The first pass is slower, about 120 µs a block. It is the host's
  first touch: before, the units the batches wrote stay in memory and
  the pass loads 384 of its 640 blocks into units the host has not
  backed and the rest into evicted units; after, 512 of the 640 go into
  units never backed. One boot each of a first set on 8,192 MiB, an
  instance with the gateway into which `tests/evict` was loaded twice
  in turn: the second run's first pass is 217 µs a block before and 205
  after, every unit backed by then, and its second and third passes load
  128 and 518 blocks before and none after.
- At the run's end the pool holds 1.3 GiB of the host's after, 1 GiB
  before: free units keep their pages (docs/project.md 10).

## 4,096 MiB, two of tests/evict: a working set larger than the pool

Two cells of `tests/evict` at once, 1,280 blocks, on a pool of 896 huge
units after and 512 before.

| | before | after |
|---|---|---|
| start to end, each cell: 640 first accesses, each | 660 to 816 µs | 978 to 1,062 µs |
| end to start, each cell | 390 to 410 at 426 to 514 µs | 323 to 340 at 550 to 616 µs |
| start to end again, each cell | 407 to 449 at 373 to 527 µs | 458 to 549 at 423 to 626 µs |
| the longest round trip beside the readers, each probe | 17.9 to 19.8 ms | 31.4 to 33.4 ms, and 3.0 to 3.9 |

- The first pass is slower by the host's first touch of 768 units never
  backed, against 384 before. The later passes load fewer blocks and
  each a little slower: `sv` reads the drive through the guest's page
  cache, which was a second cache of the store's blocks, and a pool of
  1.75 GiB in a VM of 4 GiB leaves it less room. Not measured apart.
- The long round trips are two holds of `sv`'s lock, named in a first
  set by a scratch build in no commit that printed every hold past 4 ms
  with where it was given up, one boot: the drop of each cell's space
  capability with `cell_space_close`, right before it spawns its
  reader, 31.4 ms each, about 450 windows that have memslots deleted one
  by one (`space_release_cap`), which is not counted but the 896 units
  over two cells that read alike, about 70 µs a window. Before, the 512
  units left each cell about 256 such windows, 18 ms. By that rate a
  drop of a capability with 2,048 cached windows, which the larger pool
  allows, holds the lock about 150 ms. Named as debt in
  rsms/garden#231.
- The other probe saw 33 ms too in a first set's build, where a
  reader's end released its windows the same way; with the change to
  `cell_finish` the reader's VM ends first, and that probe's longest is
  3.0 to 3.9 ms. The same scratch build shows the VM's end at 15 ms the
  first time in a boot, which the slot's next start paid before.

## The limit on a space's dirt

Five `tests/dirty` at once on 8,192 MiB, each storing into a space of
its own until `sv` ends it: all five end at their slot's share, 256
huge units, whatever the others hold dirty, and 1,281 units are
discarded with the spaces. With the pool's dirty units bounded for the
pool, as before the first review, the fifth ended at the pool's 1,024
dirty units, its 202nd to 207th block in two boots. `tests/spacedirt`,
four of it on 8,192 MiB, two boots: the fourth cell ends at block 1,024
of the store the four share, with the line `... is clean, and a store
would make one unit more of the space hold writes not yet committed,
every slot's cells' together, than one COMMIT writes, 1024: they hold
1024`; a COMMIT of the store and a space of its own is `SYS_E_FULL`;
each alone commits.

## Not measured

- A machine of 128 GiB, and a pool past 7,936 units: a free unit's walk
  of the bitmap grows with it, by a word for 64 units.
- An eviction on a pool past 896 units, and the walks past many units
  that snapshot windows pin, which the move to the newest end makes once
  a turn of the list.
- The drop's hold on 2,048 cached windows, which is projected above.
- A Raspberry Pi.
