# 2026-12-09, a share of a half: a tree of 883 cells, twelve trees of 5,262, a cell of 1 GiB with no ram= beside 1,863

A slot's default share of memory was an eighth of what the machine held
at `sv`'s startup. It is a half now (`sv/main.c`, `cells_limit_set`).
A start that names a share is unchanged. This entry counts what a share
holds before and after and runs the tests that fill one.
[How many cells](../m6.md#5-cells-at-run-time) · [bedrock/cell.h](../../bedrock/cell.h) · [tests/cells](../../tests/cells.c) · [tests/swell](../../tests/swell.c)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB unless said, `incognito=1`. Other
sessions' builds and a VM of another session shared the Mac throughout,
its load average over one minute 14 to 42.

## The builds and the boots

- **Before**: PR 148 at 223a1dc5, where a share is memory alone.
- **After**: this change on that commit.

One kernel. Each build's initramfs and test binaries were kept and booted
from a copy, the two turn and turn about where a row has both. The
scratch cell of 1 GiB, in no commit, is the one of
[a share of memory alone](share-memory-alone.md#1-gib-beside-the-trees-4096-mib),
built once and run by both. Every boot was complete.

## tests/hello

Four rounds, the order flipped every round.

| Build | Synchronous NOP | Batched NOP |
|---|---|---|
| Before | 1,236 / 1,206 / 1,222 / 1,294 ns | 6 / 6 / 5 / 6 ns |
| After | 1,224 / 1,207 / 1,240 / 1,385 ns | 6 / 6 / 6 / 9 ns |

The change is a constant read once at startup; the NOP path does not
reach a share.

## A slot's share

| | Before | After |
|---|---|---|
| `sv`'s startup line, 2,048 MiB, every boot of the series (9 before, 38 after) | 220 MiB, about 1,770 to 1,774 cells | 882 to 890 MiB, about 1,767 to 1,782 cells |
| The same on 4,096 MiB, one boot each | 466 MiB, about 3,739 cells | 1,868 MiB, about 3,738 cells |

## Cells at once

`tests/cells` grows a tree until a `CELL_FORK` is refused. Every cell of
a tree is charged to its root's share. Two boots a row, turn and turn
about.

| Run | Before | After |
|---|---|---|
| One tree: cells beside the root | 218, 218, at its share | 883, 883, at its share |
| Three trees, one boot | | 883 beside each root, 2,598 at once, each at its share |
| Twelve trees: cells at once at the most | 2,498, 2,569 | 5,265, 5,262 |
| The same: cells beside each root | 218 in all 24 | 883 in four trees of one boot and 887 in three of the other, 414 to 452 in the rest |
| The same: starts the share refused / the room refused | 12 / 0, both boots | 4 / 8 and 3 / 9 |

A cell that waits holds about half a megabyte, so twelve shares of 220
MiB fit the machine. Twelve of 886 do not: three or four trees reach
their shares, and the machine's room stops the others.

## tests/swell

The root makes 32 MiB of Memory objects, spawns cells of 11 MiB of its
share each until a `CELL_FORK` is refused, then grows its stack by
48 MiB.

| Run | Before | After |
|---|---|---|
| Four roots | 16 cells beside each, every `CELL_FORK` and every stack refused for its share | 37 to 76 cells beside each; 3 starts refused for the room and 1 for a share; two roots ended for "no room for a unit more", one for its share, and one had its whole stack |
| One root | | 76 cells; its stack refused for its share |
| Two roots, two boots | | 76 cells beside each; both stacks refused for their shares, the room refused nothing |
| Three roots, two boots | | 51 to 55 cells beside each; every `CELL_FORK` refused for the room; one boot: one root ended for the room and the other two had their whole stacks, the other: all three ended for the room |

At a half, four roots are twice the machine: they race for the room and
a root that loses ends by fault where a share would have stopped it.
The test's recipe is now one root for the share's refusal and three for
the room's.

One root beside a full block pool, one boot: `tests/evict` fills the
pool's 512 huge units, 1 GiB, beside one `tests/swell`. The root had 65
cells where alone it has 76, and both its last `CELL_FORK` and its
stack were refused for the room, not its share ("no room for a cell's
start" and "no room for a data stack's mapping"); `tests/evict` said ok.
A share of a half and a pool that keeps a half are the machine between
them.

## 1 GiB beside a tree, 4,096 MiB

One boot each: `run.sh mem=4096 agent=1 incognito=1 gateway=0
_build/apps/gateway.bin`, `garden load` of the cell of 1 GiB with no
`ram=`, and once it held, or was refused, `garden load` of `tests/cells`.

| Step | Before | After |
|---|---|---|
| The cell of 1 GiB, no share named | `MEM_CREATE` of 1 GiB refused: a share is 466 MiB | holds 1 GiB, a word stored in every page |
| `tests/cells` beside it | 464 cells beside the root, at its share | 1,863 cells beside the root, at its share |
| Cells at once at the most, by `sv`'s line at the halt | 467 | 1,867 |
| The cell of 1 GiB, 45 s on | | every word read back |

## The tests that fill a share

One boot each of the after build, all complete.

| Test | What it said |
|---|---|
| `tests/hog` with `tests/neighbour`, share 886 MiB | 221 objects of 4 MiB and 14 of 64 KiB, 906,112 KiB, twice; the neighbour got its megabyte; a spawn refused while it holds its share; of 8,192 KiB dropped a cell it spawned got 6,976 and a cell of a cell it spawned 5,952. Before, at 226 MiB: 56 and 15, 230,336 KiB |
| `tests/captable`, two boots | 65,530 clones; 87 cells spawned from it filled their tables, the next refused at 17,275 and at 35,963 clones; in the first a spawn was refused and made again once the reserve was dropped. Before, at 220 MiB: 21 cells, the next refused at 27,771 |
| `tests/churn` | 2,000 objects of 1 MiB, 8,000 Channels, 1,000 cells and 120 cells with parked Channels through one share of 886 MiB |
| `tests/runaway`, through the gateway | the default share ended it at byte 185,331,712 of its stack, `ram=1536` at 321,646,592 |
| `tests/grown`, no share named | entry 1 refused at byte 185,036,800 of stack 0 and entry 0 exits 1, as its recipe says of the usual machine |
| `tests/refuse` alone, `refuse=4`, `refuse=712` | ok, none refused; ok, the first spawn refused and made again; ok, the third |
| `tests/channel` | ok |
| `tests/promise`, one root / two / three | 73 cells beside each root and every `CELL_FORK` refused for its share, alone and with two; with three, 49 to 53 cells beside each, every `CELL_FORK` refused for the room; every page of the 64 MiB read back each time. Its recipe was three and eight at the share, nine at the room |
| `tests.startfail` | main holds 500 MiB and the worker's start, which makes 500 MiB more, ends in its start, where 120 MiB each fit a share of 884 MiB and the worker's body ran |
| `tests/dirty`, `tests/evict`, `tests/hoard` with `tests/tidy`, `tests/large`, `tests/memory`, `tests.memory` | as their recipes say; `tests/large` found an object of 512 MiB its share holds |

A trial of the half before `tests/captable` changed failed it with "a
leaf's spawn, result -5": where the share ends can fall between a leaf's
full table and the next leaf's start, by what the share is at the boot,
and there a spawn is refused, not a step of a table. The root now holds
a reserve of 4 MiB and drops it when a spawn is refused, and its tree may
be 400 leaves where it was 100.
