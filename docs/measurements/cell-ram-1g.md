# 2026-11-13, a cell's RAM 1 GiB: a start, an end, a cell that waits, the page pool and snapshot= against 64 MiB

`SYS_CELL_RAM_SIZE` went from 64 MiB to 1 GiB (cell/sys.h), the data
stacks' page pool from an array of every free page, filled at every
start, to a bump and a stack of the pages given back kept in those
pages (cell/stack.c), and `snapshot=` to the blocks of the RAM that hold
pages (sv/space.c). This entry has what a start and an end of a cell
cost the host, what a cell that waits holds of its memory, the pool's
page-ins and trim, `snapshot=`, `tests/hello`, and what a cell that
runs away takes.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework; every boot with `incognito=1` but the
snapshot's, which ran on a fresh store image of 16 GiB per pair of
boots. Main at f471769 and this change on it, booted turn and turn
about. Other sessions' VMs ran on the Mac throughout: the load average
was 5.5 to 8.3 in the first sitting and 3.7 to 7.7 in the second. A
range is over boots.

The host calls of a start and an end were timed by temporary code in
`sv`, in both builds and in neither commit: `sv_now_ns` around the
slot's RAM mapping and advice (`vm_ram_alloc`), `vm_make`, the
`MADV_DONTNEED` of a reused slot's RAM and of an ended cell's, and the
kernel's free memory (sysinfo(2), `freeram`) at every 25th spawn.

## A start and an end

Three trees of `tests/cells` with `cells=250`, two boots a build; a
cell that waits is the free memory at the 25th spawn less that at the
225th, over 200 spawns, all in slots from the eighth on.

| | main, 64 MiB | 1 GiB |
|---|---|---|
| a cell that waits, of the host's memory | 517, 523 KiB | 536, 523 KiB |
| a slot's RAM mapped and advised, mean of 250 | 17.9, 12.3 µs | 19.7, 19.9 µs |
| `vm_make`, mean of 250 to 290 | 106, 114 µs | 102, 106 µs |
| `MADV_DONTNEED` of an ended cell's RAM, mean of 249 to 289 | 361, 371 µs | 328, 376 µs |
| `MADV_DONTNEED` of a reused slot's RAM, mean of 40 | none reused | 73 µs |
| a leaf's spawn to its byte, at a tree's 10th cell and its last | 2.9 to 5.9 ms | 2.8 to 5.8 ms |

A boot of the same on main at f9572c1 against the prototype of this
change, earlier the same day, had a reused slot's `MADV_DONTNEED` at 76
and 61 µs, means of 79 and 38, and one spawn of 45 ms among 2.2 to
4.8, which did not come again in the boots above.

- Nothing of a start or an end grows with RAM's size: the calls are the
  same, and the kernel walks the page tables a cell touched, not the
  range.
- A cell that waits holds what it held, within the spread of the
  count. Two things move it by less than that, and against each other:
  the pool no longer writes 32 KiB at the start, and a slot's 1 GiB has
  one or two of the host's page tables of 4 KiB to itself, where slots
  of 64 MiB shared one among some fifteen.

## The page pool

`tests/stack`, three boots a build, the second sitting.

| | main | 1 GiB, the stack in chunks |
|---|---|---|
| the pool with `tests/stack`'s image | 15,562 pages | 261,330 pages, 1,020.8 MiB |
| a trim of 4,096 pages and 8 level-3 tables | 522 to 552 µs | 521 to 528 µs |
| the same pages again, a page-in | 124 to 139 ns | 127 to 129 ns |
| growing by 1 MiB after the trim, 256 page-ins | 22.8 to 25.0 µs | 24.3 to 27.2 µs |

Shapes of the pool tried on the way, each in the same sittings against
main:

| Shape | What decided |
|---|---|
| a list through every page given back | a trim of 4,096 pages 1.45 and 1.92 ms against 0.52 and 0.53 |
| an array of the pages given back, in `.bss` | 1 MiB of `.bss` at 1 GiB, the pool 1 MiB later |
| a bitmap of the pages given back, the lowest out first | growing by 1 MiB after the trim 32.9 to 42.3 µs in four boots, against 22.8 to 40.3 on main, three of four at 23 to 24 |

`tests.grow`'s 1 MiB of pushes after a trim is 1.16 to 1.25 ms with this
change, nine boots in three sittings, and 0.52 to 1.18 ms on main, 21 boots, which is fast in
some boots and not in others, more often slow as the load rises; the
pushes with the pages mapped are 1.10 to 1.20 ms on both, and the last
entry to measure it had 1.08 to 1.13 ms after a trim
(docs/measurements/cell-ram-small-pages.md). The fast boots are not the
pool's order or place: the pool of this change on main's 64 MiB, the
same with main's 32 KiB of `.bss` restored, an array of the pages given
back in main's order, and main's array with a bump for the pages never
handed out were 1.17 to 1.39 ms in all of 15 boots; main's array with
the bump and the start's fill of the array put back was 0.95 ms in one
boot of three. What makes a boot fast is not known; it comes only
with the fill of 32 KiB at a cell's start, which this change removes.

## snapshot=

`snapshot=0 tests/counter.bin` on a fresh store, twice, two pairs a build.

| | main, 32 blocks | 1 GiB, the blocks that hold pages |
|---|---|---|
| the snapshot at the cell's end | 32 blocks, 11 to 18 ms | 2 blocks written, 510 zeros, 9 to 14 ms |
| the next boot's check | 32 of 32 verify | 2 of 2 verify |

The whole RAM, 512 blocks, took 66 to 75 ms, four boots, against 12 to
14 for 32 (format version 3; 1,151 ms and 262,145 pages written on
version 2).

## tests/hello

| | main | 1 GiB |
|---|---|---|
| a synchronous round trip | 31,346 to 31,803 ns | 31,335 to 31,676 ns |
| a batched op | 34 ns | 34 to 35 ns |

## What a cell may touch

A C cell that touches one data stack a page at a time until the pool is
empty, against main at f9572c1, one boot each: main's ends at byte
63,623,168, this change's at byte 1,068,290,048, and the run goes on;
two of them at once on this change end the run in the kernel's panic
("Out of memory and no killable processes"). `tests/swell`, four trees:
the kernel's panic on both, the roots at 36 and 34 MiB of their 48. A
cell's RAM committed and grown by an op, refused by `sv` when the
machine has no room, is the change after this one.
