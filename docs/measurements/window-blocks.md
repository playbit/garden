# 2026-11-16, the window regions 256 GiB each and a Memory window mapped by blocks (the pools, step 1, rsms/garden#218): a map, a block's first access, tests/hello, the binaries and their start blocks against main

A cell saw mapped Memory objects in 512 MiB of guest-physical addresses
at 512 GiB, installed as 4 KiB pages in 256 level-3 tables of every
binary's `.bss`, and the blocks of spaces in windows from 516 GiB. With
the step's first two parts the space windows begin at 768 GiB, and the
Memory objects' window region is the 256 GiB below that, each whole
2 MiB of a mapping installed as one level-2 block entry and the rest as
pages, in tables the runtime takes from the page pool when a mapping
first needs one (cell/sys.h, `SYS_WINDOW_IPA`, `SYS_SPACE_WINDOW_IPA`;
cell/mmu_window.c). Objects still came from the pool of 512 MiB in the
tree this entry measured: those two parts and nothing after them. This entry has what that costs a map, a space's
first accesses and the ring, which should be nothing, and what it gives
back: a map of whole blocks, and a megabyte of every binary's `.bss`.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework; every boot with `incognito=1`. Main at 4494b92
and that tree, each built in a checkout of its own and booted turn and
turn about, main first, five rounds of eight recipes. Other sessions'
VMs ran on the Mac throughout and it was busy: the load average was 8.9
to 10.3. A range is over the five boots, with the median.

## A map

`tests.mapbench`: the first `map` of a handle, and 10,000 more of the
same handle, each a call to `sv` and the runtime's install of the
mapping again.

| | main | this change |
|---|---|---|
| 4 KiB, the first map | 49.6 to 62.7 µs, 51.9 | 51.0 to 54.8 µs, 54.2 |
| 4 KiB, again | 33.6 to 40.9 µs, 34.7 | 32.7 to 35.8 µs, 33.7 |
| 64 KiB, the first | 49.9 to 61.6 µs, 55.0 | 51.3 to 55.3 µs, 53.9 |
| 64 KiB, again | 34.0 to 42.2 µs, 37.5 | 34.5 to 37.6 µs, 35.7 |
| 1 MiB, the first | 81.8 to 109.3 µs, 83.8 | 81.0 to 93.4 µs, 85.2 |
| 1 MiB, again | 69.3 to 81.3 µs, 70.3 | 66.0 to 72.0 µs, 68.9 |
| **4 MiB, the first** | 186.9 to 226.3 µs, 193.3 | **46.0 to 53.4 µs, 49.3** |
| **4 MiB, again** | 170.2 to 200.1 µs, 180.5 | **32.5 to 35.9 µs, 34.9** |

- **A mapping of whole blocks is two entries where it was 1,024**: a
  map of 4 MiB costs what a map of a page does, the call to `sv`. It
  was 140 µs of descriptors and TLB invalidations more, each time.
- **A mapping under a block is what it was**: the same pages, in a
  level-3 table that came from the pool where it was in `.bss`. The
  first map of a cell also takes and zeroes a level-2 table, which the
  first rows do not show against the spread.

## The space windows at 768 GiB

| | main | this change |
|---|---|---|
| a cell's first access to its heap, under the lock (`tests/hello`, `sv`'s line) | 1,816 to 2,689 µs, 1,993 | 1,754 to 2,295 µs, 2,043 |
| a block of a whole revision, its first load (`tests/evict`) | 1,151 to 1,302 µs, 1,208 | 1,067 to 1,281 µs, 1,138 |
| a block never written, its first load | 155 to 194 µs, 180 | 149 to 210 µs, 167 |
| 640 first accesses start to end, each | 603 to 798 µs, 715 | 572 to 664 µs, 618 |
| a first access under the lock, the mean of about 8,470 (`sv`'s line) | 192 to 255 µs, 240 | 175 to 208 µs, 199 |
| round trips beside a cell that reads the space in a loop, the mean | 103 to 208 µs, 118 | 92 to 108 µs, 106 |
| a first store to each of 32 blocks after a commit (`tests/bench`) | 11.1 to 14.7 ms, 12.9 | 11.2 to 14.8 ms, 12.3 |
| a first load from each of 32 blocks, read and hashed | 33.6 to 45.6 ms, 36.3 | 33.5 to 43.3 ms, 35.2 |

- **Nothing moved.** The host's stage-2 walk is as deep at 768 GiB as
  at 516, and every range overlaps.

## The ring, and the rest

| | main | this change |
|---|---|---|
| `tests/hello`, synchronous round trip | 32,862 to 38,308 ns, 33,816 | 32,626 to 36,140 ns, 34,311 |
| the same in the five pairs, this change less main | | -1,893, +3,146, -236, +469, -3,770 ns |
| `tests/hello`, batched | 36 to 44 ns an op, 38 | 33 to 35 ns an op, 35 |
| `tests/ping`, 1,000 round trips standing, each | 123 to 1,944 µs, 137 | 107 to 161 µs, 133 |
| the same batched, the hand-off | 66.3 to 81.8 µs, 72.0 | 62.1 to 73.6 µs, 68.1 |
| filling a Memory object of 64 MiB (`tests/bench`) | 40.3 to 50.0 ms, 47.4 | 38.6 to 46.5 ms, 42.9 |
| filling a space of 64 MiB | 77.4 to 97.3 ms, 88.2 | 73.7 to 90.3 ms, 85.6 |
| a resource of 4,000 KiB sent to the compositor (`tests/scenebench`) | 20.0 to 23.5 ms, 22.5 | 20.1 to 23.4 ms, 21.2 |
| the compositor's composites, the mean of 101 | 1,950 to 5,370 µs, 2,357 | 2,302 to 2,707 µs, 2,449 |
| 1,000 rects composited, the mean | 1,849 to 2,684 µs, 2,239 | 2,188 to 3,055 µs, 2,295 |
| a leaf's `SPAWN` to its byte at the tree's 10th cell (`tests/cells`) | 1,900 to 3,118 µs, 2,376 | 1,612 to 2,341 µs, 1,975 |
| the same at its 100th | 2,097 to 8,780 µs, 2,450 | 1,747 to 2,241 µs, 2,110 |
| a tree of 122 cells ended | 62 to 970 ms, 69 | 48 to 65 ms, 58 |
| one page-in, the fault alone (`tests/stack`) | 176 to 590 ns, 211 | 167 to 218 ns, 189 |
| the same on RAM never touched | 2,449 to 5,797 ns a page, 3,173 | 2,429 to 2,860 ns a page, 2,596 |
| a trim of 4,096 pages and 8 tables | 547 to 777 µs, 565 | 517 to 649 µs, 520 |

- **The round trip's pairs differ by both signs.** `sv` differs from
  main's by one comment here, so the batched op, which is `sv`'s loop
  alone, reads lower for the machine and not for the change; main's
  boots were the first of each round and have the wider ranges in most
  rows.
- **Filling an object of 64 MiB is no slower**, by blocks at stage 1
  where it was pages: the host's 32 huge pages are what it costs.

## The binaries

Every table of the window region left the binary: 257 pages of `.bss`,
the level-2 table and its 256 of level 3, and the level-1 table, which
was a constant page of the binary and is now a zero page of `.bss`.

| | main | this change |
|---|---|---|
| `tests/hello` | 57,684 bytes | 53,588 bytes |
| `tests.user`, with two persistent roots | 107,088 bytes | 107,088 bytes |
| `tests/cells` | 84,544 bytes | 80,448 bytes |
| `apps/init` | 120,648 bytes | 116,552 bytes |
| the page pool with `tests/stack`'s binary | 133,954,658 pages | 133,954,915 pages |
| binaries of 107 whose word names one block fewer at a start | | 33 |
| of those, binaries that named more than two | | 10 |

- **96 of the 107 binaries are 4,096 bytes smaller**, the level-1 table;
  ten are the size they were and one is 3,712 bytes smaller. Why those
  eleven differ was not looked at.
- **`.bss` is 1 MiB smaller in every binary**, 256 pages net, and the
  pool begins 257 pages sooner.
- **Ten binaries are promised 2 MiB less at every start** and charged as
  much less to their slot's share: `apps/init` (4 blocks to 3),
  `apps/gateway` (13 to 12), `apps.compositor` (21 to 20), `apps/source`
  (84 to 83), `tests/gpuclient`, `tests/kv`, `tests/rects` and
  `tests.sized` (3 to 2), `tests.linkbench` (8 to 7) and
  `tests.wgputest` (13 to 12). The other 23 named two blocks and name
  one; a start commits two at the least, so nothing changes for them.
  rsms/garden#203 had four binaries cross the other way for its 256 KiB of
  `.bss` (docs/measurements/stacks-2g.md): three of them are back.

## Not measured

- A cell that waits. Its binary is a page smaller, which the count of
  docs/measurements/ram-end.md did not resolve at two pages.
- A mapping larger than 512 MiB, or a cell that maps more than that in
  its life: an object is still cut from the pool of 512 MiB at this
  commit. The entry of the commits after this one has them.
- A map when the page pool has no page for a table.
- A calmer machine.
