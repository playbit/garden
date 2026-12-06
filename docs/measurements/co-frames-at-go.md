# 2026-12-05, coroutine frames sized at go: what a G program's start is promised, and go and await

[Garden VM on the M5 Max](README.md#november-2026-mac-setups), EL0,
2,048 MiB, 4 KiB Linux pages, `incognito=1`. Before is main at
`8dda31c9`. After is this change. The test binaries of both were built in
one checkout, by main's `lang` and by this change's, linked with this
change's cell runtime, and booted under one `sv`. The Mac was shared:
other sessions were compiling through the sitting, at a load average of 7
at its end.

## The start

A G program's `.bss` held `g_cos`, 129 coroutine records, each with room
for the largest root's frame. `sv` promises a binary's `.bss` whole at its
start and charges the blocks past the first two to the slot's share
(docs/m6.md 5). Each frame is now its root's size, taken from the cell's
pool at `go` (`cell_pool_run`) and kept on its root's list. The numbers
are the binaries' words (cell/sys.h, `SYS_BINARY_RAM`) for all 196 G
programs this tree builds.

| | Before | After |
|---|---|---|
| Blocks past the first two at a start, the 196 summed | 3,305 | 381 |
| G programs whose start is two blocks | 76 | 140 |
| `sys.home`, the word and what its start promises | 64, 124 MiB | 30, 56 MiB |
| `sys.compositor` | 63, 122 MiB | 28, 52 MiB |

What is left past two blocks in the 56 programs is their own fixed-size
globals and the runtime's `.bss`: 512 KiB of stack directories and the
default store's 536 KiB in every cell.

## go and await

`tests/cocache`, six boots of each build, turn and turn about. Each line
is the time for all the calls in one boot. Medians, with the range.

| Workload | Calls | Before | After |
|---|---|---|---|
| empty root | 4,096 | 57.8 µs (54.8–62.7), 14.1 ns each | 62.5 µs (60.8–66.1), 15.2 ns each |
| 2 KiB of records | 128 | 9.60 µs (9.42–9.75) | 9.92 µs (9.75–10.33) |
| 2 KiB after 1 MiB | 128 | 9.42 µs (9.17–9.63) | 9.71 µs (9.21–10.08) |
| 1 MiB of records | 32 | 546 µs (542–552) | 548 µs (543–556) |
| 1 MiB, trimmed | 32 | 6.04 ms (5.97–6.12) | 5.98 ms (5.86–6.57) |

A `go` and its `await` cost about 1 ns more, and a small worker 2 ns more
a call: the frame is on a page of its own, apart from its record, and its
root's list is taken from and given to. Large workers do not move.

`tests/spawnbench`, the same six pairs of boots: an unnamed spawn took
420 µs on average before and 407 after, medians of the boots' averages,
within the boots' spread.

## tests/hello

One boot after: 29,591 ns per round trip and 36 ns batched, where the
sitting's first boot before was 23,467 and 27. The binary links nothing
this change adds (`cell_pool_run` is not in it), and `sv` is unchanged:
the difference is the Mac's load, which rose through the sitting.

## Not measured

The Raspberry Pi 5. A program whose roots each come and go many times
with different sizes: frames are kept per root, so the RAM a cell holds
for frames is the most of each root that lived at once, summed over its
roots.
