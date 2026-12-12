# 2026-12-09, the object table grown on demand: tests/hello, sv's static data, the startup estimate, tests/cells past 1,024 objects, 1,428 cells beside a cell of 1 GiB

`sv`'s objects were a static table of 1,024 with a queue of 69,000
bytes beside every entry, a Channel endpoint or not. The table and the
queues are now address space reserved at startup. The table is made 256
entries at a time, a Channel's two queues are made with it, and what is
kept with no object goes back to the host where the machine's room is
short. This entry times `tests/hello` before and after, and counts
`sv`'s static data, its startup estimate and the cells that live at
once.
[How many cells](../m6.md#5-cells-at-run-time) · [bedrock/cap.c](../../bedrock/cap.c) · [tests/cells](../../tests/cells.c)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB unless said, `incognito=1`. Other
sessions' builds and VMs shared the Mac throughout. Its load average
over one minute was 21 to 25 during the `tests/hello` series and 92
during the single-tree series.

## The builds and the boots

- **Before**: `main` at a4e0336c.
- **After**: this change merged with that commit.

Both used one kernel and the same binaries of the cells: the before
initramfs is the after one with `main`'s `sv` in its place, since no
cell reads what the change removed from `cell/sys.h`. Each initramfs
was frozen before the series began, and each series ran turn and turn
about, the order flipped every round. Every boot was complete.

## tests/hello

Six rounds.

| Build | Synchronous NOP, median (range) | Batched NOP |
|---|---|---|
| Before | 1,208 ns (1,197–1,228) | 5 ns (5–6) |
| After | 1,222 ns (1,186–1,254) | 5 ns (5–5) |

The NOP path does not reach the object table. The medians differ by
less than either build's range.

## sv's static data and the startup estimate

| | Before | After |
|---|---|---|
| `.bss` of `sv` | 97,849,909 bytes | 26,873,669 bytes |
| Startup estimate, cells at 1 MiB, six boots | 1,701–1,707 | 1,773–1,774 |
| A slot's share of memory, six boots | 212 MiB | 220 MiB |
| The same on 4,096 MiB, one boot | 3,676 cells, 460 MiB | 3,740 cells, 468 MiB |

`sv`'s static data is promised whole at startup. The 67.4 MiB of
queues left it, and a map of the table's free entries, 128 KiB, joined
it. A share is an eighth of what the machine holds at startup, so it
grew with what `sv` no longer promises. A Channel now costs its two
queues when it is made, 139,264 bytes of the host's 4 KiB pages, where
1,024 queues cost 67.4 MiB whether a Channel used them or not: the
change costs more memory than `main` did only past 507 Channels at
once, of the 512 its table could hold at the most.

## Cells at once

`tests/cells` grows a tree until a `CELL_FORK` is refused. A tree is 123
cells at its share of 128 objects.

| Run | Before | After |
|---|---|---|
| Twelve trees on the line, two boots each: cells at once at the most | 972, 972 | 1,459, 1,402 |
| The same: trees that reached 122 cells beside the root | 2 and 1 of 12 | 12 and 12 of 12 |
| The same: entries of the table made at the end | 1,024, a constant | 1,792 |
| 4,096 MiB, a cell holding 1 GiB and fourteen trees loaded beside it, one boot each | 934 | 1,428 |
| The same: trees that reached 122 | 2 of 14 | 14 of 14 |

Before, the trees stopped where the table of 1,024 was full, with most
of the machine's memory free. After, every tree stops at its own
share.

The cell of 1 GiB is a scratch cell, in no commit: it makes a Memory
object of 1 GiB, stores a word into every page, holds it for 25 s and
reads every word back. It was started with `garden load <binary>
ram=1100` on a boot of the gateway with `mem=4096`, and each tree with
`garden load` of a copy of `tests/cells` under a name of its own, all
fourteen at the same moment once the cell said it held its GiB. The
cell read every word back in both builds.

## What a spawn and a tree's end take

`tests/cells` says what a leaf's spawn took, from the `CELL_FORK` to the
leaf's first byte, and how long the tree's end took.

| Series | Quantity | Before, median (range) | After, median (range) |
|---|---|---|---|
| One tree, six rounds | A leaf's spawn at the tree's 10th cell | 563 µs (296–919) | 400 µs (266–573) |
| One tree, six rounds | The tree's end | 58 ms (22–339) | 31 ms (13–150) |
| Three trees, three rounds, nine trees | A leaf's spawn at the 10th cell | 1,003 µs (872–1,590) | 1,457 µs (1,129–1,999) |
| Three trees, three rounds, nine trees | A leaf's spawn at the 100th cell | 1,502 µs (601–1,675) | 1,229 µs (864–2,222) |
| Three trees, three rounds, nine trees | The tree's end | 29 ms (16–39) | 22 ms (15–25) |

The ranges overlap in every row and the order of the medians changes
from row to row. These runs show no cost of the change to a spawn or to
a tree's end, and are too noisy under this load to show one of less
than a few hundred microseconds.

## The host tests

`sv/test/cap_test.c` and `sv/test/ring_test.c` run under ASan and
UBSan. The capability test's four hashes are `main`'s. The ring test's
hash differs from `main`'s, 879ac085104a185b, because the test refuses
the n-th call to the host and the room is now asked for a table step
and for a Channel's queues: with those asks left out of the count, in a
scratch copy, the hash is `main`'s.
