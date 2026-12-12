# 2026-12-09, a share of memory alone: tests/hello, a tree of 224 cells, twelve trees of 2,552, 3,539 cells beside a cell of 1 GiB

A slot's share was two limits: a count of 128 objects
(`SYS_OBJECTS_SHARE`) and a share of memory. The count is gone. An
object is bytes of its owner's share of memory, 430 for its entry and
its rows and 68 KiB more for a Channel endpoint's queue, and a live cell
is a megabyte of the share it is charged to. This entry times
`tests/hello` before and after and counts the cells that live at once.
[How many cells](../m6.md#5-cells-at-run-time) · [bedrock/cap.h](../../bedrock/cap.h) · [tests/cells](../../tests/cells.c)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB unless said, `incognito=1`. Other
sessions' builds and VMs shared the Mac throughout. Its load average
over one minute was 91 to 173 during the first six rounds of
`tests/hello`, 135 to 172 during the next eight and 17 to 22 during the
last eight.

## The builds and the boots

- **Before**: `main` at 72275121.
- **After**: this change on that commit.

Both used one kernel and the cells' binaries of the after build, loaded
from the share: no cell reads what the change removed from `cell/sys.h`
but `tests/hog`, which ran on the after build alone. Each initramfs was
frozen before the series began. Each series ran turn and turn about, the
order flipped every round. Every boot was complete. The last eight
rounds of `tests/hello` ran on the same two initramfs after `main` at
efa7b06c was merged into the branch, with that build's `tests/hello`.

## tests/hello

Twenty-two rounds in three sittings. The last eight had the Mac
nearly to themselves.

| Build | Synchronous NOP, median (range) | Batched NOP, median (range) |
|---|---|---|
| Before, rounds 15 to 22 | 1,112 ns (1,106–1,125) | 5 ns (5–5) |
| After, rounds 15 to 22 | 1,106 ns (1,099–1,129) | 5 ns (5–5) |
| Before, rounds 7 to 14, under load | 1,505 ns (1,396–1,658) | 7 ns (6–9) |
| After, rounds 7 to 14, under load | 1,496 ns (1,422–1,720) | 7 ns (7–14) |
| Before, rounds 1 to 6, under more | 3,474 ns (1,970–3,938) | 7.5 ns (7–24) |
| After, rounds 1 to 6, under more | 3,813 ns (1,863–6,375) | 7.5 ns (7–80) |

In rounds 15 to 22 the after build was the faster of a pair five times
and the slower three, by 20 ns at the most either way. The NOP path
does not reach a share: `serve` in `sv` is the same 236 instructions in
both builds, 264 bytes further on. The change costs a doorbell nothing
that these runs show.

## sv and its startup line

| | Before | After |
|---|---|---|
| `.text` of `sv` | 309,566 bytes | 309,918 bytes |
| `.bss` of `sv` | 26,873,669 bytes | 26,873,669 bytes |
| Startup estimate, cells at 1 MiB, fourteen boots | 1,757–1,817 | 1,754–1,819 |
| A slot's share of memory, fourteen boots | 218–226 MiB | 218–226 MiB |
| The same on 4,096 MiB, one boot | | 3,725 cells, 464 MiB |

## Cells at once

`tests/cells` grows a tree until a `CELL_FORK` is refused. Every cell of
a tree is charged to its root's share.

| Run | Before | After |
|---|---|---|
| One tree: cells beside the root | 122, at 128 objects | 224, in a share of 226 MiB |
| Twelve trees on the line, two boots each: cells at once at the most | 1,432, 1,336 | 2,533, 2,552 |
| The same: cells beside each root | 122 in all 24 trees | 224 in the 12 of one boot (226 MiB), 218 in the 12 of the other (220 MiB) |
| The same: what refused each tree's last `CELL_FORK` | its count of objects | its share of memory, 12 starts of 12 in `sv`'s "RAM refused" line |
| The same: starts the machine's room refused | 0 | 0 |
| The same: entries of the object table made at the end | 1,792 | 2,816 |
| Three trees, one boot | | 644 at once, 216 beside each root (218 MiB) |

A cell that waits holds about half a megabyte, so the machine's room
held twelve shares of cells at a megabyte each and refused none.

After `main` at 98aa30bf was merged, where one op makes a cell and a
root's Cell object is of its own share, one boot each of the merged
build: a tree is 216 cells beside the root in a share of 218 MiB, and
twelve trees are 2,545 cells at once, 216 beside each root, none refused
by the machine's room. `tests/hello` on it read 1,161 ns and 5 ns.

## 1 GiB beside the trees, 4,096 MiB

One boot of the after build: `./run.sh mem=4096 agent=1 incognito=1
gateway=0 _build/apps/gateway.bin`. A scratch cell, in no commit, makes
a Memory object of 1 GiB, stores a word into every page, holds it for
45 s and reads every word back.

| Step | Result |
|---|---|
| `garden load <the cell>`, no share named | `MEM_CREATE` of 1 GiB refused: a share is 464 MiB |
| `garden load <the cell> ram=1100` | holds 1 GiB, a word stored in every page |
| Eight copies of `tests/cells` loaded at the same moment, once it held | 462 cells beside each of the eight roots, each tree stopped at its share |
| Cells at once at the most, by `sv`'s line at the halt | 3,539 |
| The cell of 1 GiB, 45 s on | every word read back |

The cell of 1 GiB needs `ram=` still: an eighth of this machine is
464 MiB.

## The tests that depend on a share

One boot each of the after build, all complete and passing:
`tests/hog` with `tests/neighbour`, `tests/refuse` alone, with
`refuse=4` and with `refuse=712`, `tests/swell` four times on the line,
`tests/churn`, `tests/channel`, `tests/captable`.

| Test | What it said |
|---|---|
| `tests/hog`, share 226 MiB | 56 objects of 4 MiB and 15 of 64 KiB, 230,336 KiB, twice; a spawn refused while it holds its share; of 8,192 KiB dropped a cell it spawned got 7,040 and a cell of a cell it spawned 6,016 |
| `tests/swell`, four roots, share 220 MiB | 16 cells beside each root, where `main` had 18 in a boot whose share was 226 MiB: a cell of that binary is 11 MiB of its share where it was 10 |
| `tests/churn` | 2,000 Channels and 300 cells through one share |
| `tests/captable` | 65,530 clones; 21 cells spawned from it filled their tables, the next refused at 27,771 clones |

## The host tests

`sv/test/cap_test.c` and `sv/test/ring_test.c` run under ASan and
UBSan and pass. Their hashes differ from `main`'s, as they must: a
stream's op is answered `SYS_E_FULL` where a share's memory is spent,
where it was at 128 objects, and the two seeds that filled a share with
128 Space capabilities now fill it with Memory objects first.

| | `main` | This change |
|---|---|---|
| Capability test, seeds 1 to 4 | 8f3de09a2b2206b0, 9784db3123669da2, d620dfa6ddcaa01e, a56bedc1aee08597 | d3373503e514002a, 6076b6d9768ab219, 76ffbfb80a569533, 82ba4d5e093710f7 |
| Ring test, 32 seeds | b391adc828bf07f7 | c6f0112eb1cfa257 |
