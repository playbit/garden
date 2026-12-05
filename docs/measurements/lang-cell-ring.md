# 2026-12-05, a ring under channels across cells, round trip and spawn

A channel whose two ends are in two cells now carries fixed-size,
handle-free values of up to 240 bytes through two shared Memory pages
while both cells run (docs/lang.md 4, "The ring"). The sender makes the
ring after four values through `sv`. After that, `sv` carries only the
wake of a cell that sleeps. This entry measures what that saves on a
round trip between two running cells, that a spawn carrying a channel
pays nothing for it, and that `tests/hello` does not move.

[EL0 on the M5 Max](README.md#november-2026-mac-setups), Garden VM with
its defaults (Linux 7.3.3, 4 KiB Linux pages, 16 KiB Mac pages, four
vCPUs, 2 GiB, no nesting). Base f9223b5 against the change applied to
it, each in its own worktree, built with `gmake` and run turn and turn
about. Before each boot the script waited until no other Garden VM or
build ran and the 1-min load was under 8. Another session's Rust build
kept the load at 5.4 to 8.0. Two sittings: the first ran an earlier
shape of the change that made the ring at the spawn, and the second ran
this one. `hello.bin` and the kernel are byte for byte the same in both
trees of both sittings. Every G test binary is 11 to 13 KiB larger.

## tests/ping, two cells

1,000 round trips of an `int` between two cells, one channel each way.
The time includes the first four round trips through `sv` and the
making of the ring.

| | base | this change |
|---|---|---|
| a round trip, ns | 90,757 / 90,091 / 90,234 | 1,370 / 1,270 / 1,243 |
| cell 0's exits | 2,066 / 2,038 / 2,051 | 57 / 54 / 54 |
| wall, ms | 93 / 92 / 92 | 3 / 3 / 3 |

The round trip drops by a factor of about 70 over the run. In the first
sitting, with the ring made at the spawn, the same loop took
344 / 324 / 332 ns against 90,658 / 91,668 / 88,223 ns: that is a
round trip on the ring alone. The difference is the four round trips
through `sv` and the ring's setup, about 1 ms, spread over 1,000.

## tests/pingpong, one cell

1,000,000 round trips between two coroutines of one cell. No ring is
involved.

| | base | this change |
|---|---|---|
| a round trip, ns (second sitting) | 18.60 / 17.97 / 18.95 | 19.09 / 19.36 / 19.86 |
| a round trip, ns (first sitting) | 18.03 / 18.73 / 16.73 | 18.87 / 18.26 / 17.87 |

The second sitting is 5% slower, and its ranges do not overlap. The first
sitting's ranges do. Since the second sitting, the scheduler no longer
calls into the ring code when the cell has no ring. That change has not
been measured.

## tests/hello

Three boots of each, alternating. 1,001,037 exits in every run.

| | base | this change |
|---|---|---|
| a synchronous round trip, ns (first sitting, load 1.7 to 1.9) | 22,544 / 22,123 / 22,158 | 22,105 / 22,079 / 22,208 |
| a batched op, ns | 27 / 26 / 28 | 25 / 26 / 26 |

The second sitting, at load 5.4 to 8.0, gave 22,137 to 32,593 ns in
both trees. `sv`, the doorbell and the cell's ring of ops are untouched.

## The time the cell polls before it sleeps

`G_RING_SPIN_US`, ping with the ring made at the spawn, three runs of
each, at a 1-min load of 4.7 to 8.5 (one value at 49).

| spin, µs | a round trip, ns | cell 0's exits |
|---|---|---|
| 0 | 6,974 / 62,413 / 8,555 | 213 / 1,612 / 246 |
| 5 | 696 / 1,272 / 701 | 54 / 68 / 55 |
| 20 | 347 / 344 / 411 | 46 / 46 / 48 |
| 100 | 319 / 363 / 383 | 45 / 46 / 46 |

20 µs, the default, is within the spread of 100. Not measured: ping
with the host under load at 20 and 0.

## A spawn that carries a channel

`tests/spawncount`, µs from each `spawn` to the child's first value,
three runs of each, alternating.

| | base | this change |
|---|---|---|
| fred, the first | 1,162 / 912 / 888 | 1,218 / 933 / 878 |
| fred, after the first ended | 845 / 838 / 825 | 840 / 913 / 803 |
| keeper | 1,280 / 1,016 / 810 | 1,221 / 980 / 896 |
| 4 workers | 590 / 569 / 588 | 591 / 627 / 616 |
| cell 0's exits | 81 / 77 / 76 | 80 / 76 / 77 |

The spawns are within the spread. In the first sitting, with the ring
made at the spawn, fred took some 1,315 µs against 880, and cell 0
made 137 exits against 76: the two Memory objects, their clones and maps
on both sides. `tests/actors`: 35 exits in both trees, and a wall of 2 ms
before and 3 ms after in each of its three runs.

## tests/rings

10 of 10 boots printed every line through `rings: ok` and exited 0.
Cell 0: 293 to 297 exits, 20 to 29 ms, at a 1-min load of 11.6.
