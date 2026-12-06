# 2026-12-05, a start of one block and a pool floor of 512 KiB: what a start maps and is charged, and what fits

[Garden VM on the M5 Max](README.md#november-2026-mac-setups), EL0,
2,048 MiB, 4 KiB Linux pages, `incognito=1`. Before is the head of
playbit/garden#62, `85a6f29f`, coroutine frames sized at `go`. After is
this change, `SYS_RAM_START_LEAST` 2 → 1 and `SYS_POOL_MIN` 1 MiB →
512 KiB. Each build was frozen as a kit of its own `sv` and test binaries,
and the two were booted turn and turn about in one sitting, each boot
when no other Garden VM ran on the Mac.

## What a start maps and is charged

The binaries' words (cell/sys.h, `SYS_BINARY_RAM`): the blocks from RAM's
base that the binary, its `.bss` and the pool's floor take, which a start
maps, at least `SYS_RAM_START_LEAST`. The blocks past that floor are
charged to the slot's share and promised to the machine's room at the
start. The first block, or the first two before, and the boot state are
not asked of the machine: a start is counted as `SV_CELL_RAM`, 1 MiB.

| | Before | After |
|---|---|---|
| C binaries (97) that start in one block | 0 | 70 |
| G binaries (201) that start in one block | 0 | 84 |
| What a cell may touch unasked, past the start's 1 MiB | about 4.2 MiB | about 2.2 MiB |
| Blocks charged at a start, the C binaries summed | 146 | 168 |
| Blocks charged at a start, the G binaries summed | 381 | 496 |
| `tests/hello`, `tests/cells`: start maps | 4 MiB | 2 MiB |
| `sys.home`, `sys.compositor`: words | 30, 28 | 29, 28 |

Every binary still past one block is charged one block more at its
start: the block the floor of two left unasked.

## What fits

Two boots of each kit, alternated. The counts are `sv`'s and the tests'
own lines.

| Run | Before | After |
|---|---|---|
| `tests/cells`, three trees: cells live beside each root | 122, all six trees | 122, all six trees |
| `tests/cells`, three trees: cells at once at the most | 369, 369 | 368, 366 |
| `tests/swell`, four trees: starts refused, cells at most | 4, 72 and 4, 72 | 4, 72 and 4, 71 |
| `tests/promise`, three trees: starts refused, cells at most | 3, 45 and 3, 45 | 3, 45 and 3, 45 |

A leaf of `tests/cells` was charged nothing at its start before and is
charged nothing now, so its trees stop where they stopped, at their
slot's share of capability-table and object charges.

## tests/hello

Three boots of each kit, alternated.

| | Before | After |
|---|---|---|
| One synchronous NOP | 23,402, 22,512, 22,948 ns | 22,580, 22,563, 22,582 ns |
| One batched NOP | 27 ns each | 27 ns each |

## Not measured

The Raspberry Pi 5. What a waiting cell costs the host: neither change
touches a page that was not touched before, and a mapping's untouched
pages cost no RAM. A program whose pool runs past 512 KiB before its
first stack grows: it asks `sv` for its next unit at that touch, a round
trip earlier than before.
