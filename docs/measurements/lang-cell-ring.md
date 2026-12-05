# 2026-12-05, a ring under channels across cells, round trip and spawn

A channel whose two ends are in two cells now carries fixed-size,
handle-free values of up to 240 bytes through two shared Memory pages
while both cells run (docs/lang.md 4, "The ring"). `sv` carries only the
wake of a cell that sleeps, and every value that does not fit. What it
saves on a round trip between two running cells, what it costs a spawn
that carries a channel, and that `tests/hello` does not move.

[EL0 on the M5 Max](README.md#november-2026-mac-setups), Garden VM with
its defaults (Linux 7.3.3, 4 KiB Linux pages, 16 KiB Mac pages, no
nesting, 2 GiB). Base f9223b5 against the change applied to it, each in
its own worktree, built with `gmake`, run turn and turn about. Before each
boot the script waited until no other Garden VM or build ran. The 1-min
load was 1.5 to 2.7 for ping and hello, and up to 9.1 for the first
`rings` runs.

## tests/ping, two cells

1,000 round trips of an `int` between two cells on one channel each way.

| | base | this change |
|---|---|---|
| a round trip, ns | 90,658 / 91,668 / 88,223 | 344 / 324 / 332 |
| cell 0's exits | 2,055 / 2,068 / 2,056 | 46 / 46 / 46 |
| wall, ms | 92 / 93 / 90 | 2 / 2 / 2 |

The round trip drops by a factor of about 270. Cell 0 makes 46 exits
where it made two per round trip: its setup, its spawn and the end.

## tests/pingpong, one cell

1,000,000 round trips between two coroutines of one cell, which no ring
touches.

| | base | this change |
|---|---|---|
| a round trip, ns | 18.03 / 18.73 / 16.73 | 18.87 / 18.26 / 17.87 |

Inside the run-to-run spread.

## tests/hello

Three boots of each, alternating. 1,001,037 exits in every run.

| | base | this change |
|---|---|---|
| a synchronous round trip, ns | 22,544 / 22,123 / 22,158 | 22,105 / 22,079 / 22,208 |
| a batched op, ns | 27 / 26 / 28 | 25 / 26 / 26 |

`sv`, the doorbell and the cell's ring of ops are untouched.

## The time the cell polls before it sleeps

`G_RING_SPIN_US`, ping in the change's tree, three runs of each on the
first, busier sitting (1-min load 4.7 to 8.5, one value at 49).

| spin, µs | a round trip, ns | cell 0's exits |
|---|---|---|
| 0 | 6,974 / 62,413 / 8,555 | 213 / 1,612 / 246 |
| 5 | 696 / 1,272 / 701 | 54 / 68 / 55 |
| 20 | 347 / 344 / 411 | 46 / 46 / 48 |
| 100 | 319 / 363 / 383 | 45 / 46 / 46 |

20 µs, the default, is within the spread of 100. Not measured: ping
with the host under load at 20 and 0.

## A spawn that carries a channel

`tests/spawncount`, µs from each `spawn` to the child's first value, and
cell 0's exits. Runs 2 and 3; run 1 in each tree was the first boot of
a new store (fred after the first ended took 4.3 ms in both).

| | base | this change |
|---|---|---|
| fred, the first | 872 / 919 | 1,319 / 1,357 |
| fred, after the first ended | 816 / 838 | 1,296 / 1,295 |
| keeper | 956 / 966 | 1,096 / 1,098 |
| 4 workers | 570 / 606 | 628 / 682 |
| cell 0's exits | 76 / 76 | 137 / 137 |

A spawn that carries a channel end now also makes the ring: two Memory
objects, their maps and clones on both sides, some 0.4 ms on a small
spawn. `tests/actors` shows the same: 35–36 exits before, 49–50 after,
3 ms wall in both.

## tests/rings

10 of 10 boots printed every line through `rings: ok` and exited 0.
Cell 0: 312 to 321 exits, 16 to 17 ms.
