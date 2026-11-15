# 2026-11-13, STARTED and ENDED on the Cell handle: tests/hello and a spawn's start

Every cell's runtime now rings `SYS_OP_STARTED` alone between
`cell_init` and `cell_main` (cell/start.S), and `sv` tells the holder of
a spawned cell's Cell handle when it starts and when it ends
(docs/mailbox.md 6). What that costs: one exit more for every cell's
start, nothing on the ring's path of an op, and nothing at a spawn but
that exit and an event to the holder.

The boots were on the usual machine (README.md): the Garden image, Linux
7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework. They ran main at fa0f894 against this change
on it, turn and turn about, each from its own initramfs with no share
(an image of one does not run under the other's `sv`, whose boot magic
differs), on a clone of the store image. Other sessions' VMs ran on the
Mac: the load average was 5.8 to 7.1 during the spawns.

## tests/hello

Three boots of each, alternating.

| | main | this change |
|---|---|---|
| a synchronous round trip, ns | 36,516 / 36,216 / 32,422 | 33,003 / 32,216 / 34,186 |
| a batched op, ns | 38 / 34 / 34 | 41 / 38 / 36 |
| the cell's exits | 1,001,036 | 1,001,037 |

The ring is untouched: the round trips overlap, and the boots' spread
is the Mac's. The one exit more is the cell's `STARTED`.

## A spawn's start

`tests/spawn` prints, for each of its two children of entry 1, the time
from its `SPAWN` to the child's `cell_main`, which now comes after the
child's `STARTED`. Five boots of each, alternating; the first child
goes into a slot never used, the second into the one it left.

| | main | this change |
|---|---|---|
| the first child, us | 4,900 / 5,162 / 4,529 / 4,965 / 4,937, median 4,937 | 5,935 / 4,220 / 4,917 / 5,009 / 5,091, median 5,009 |
| the second child, us | 5,781 / 3,146 / 2,342 / 7,392 / 2,691, median 3,146 | 2,908 / 2,517 / 2,397 / 8,975 / 2,846, median 2,846 |

The exit `STARTED` adds, about 30 us by `tests/hello`'s round trip, is
inside the spread of a spawn on a loaded Mac, which is milliseconds.
Each spawned child shows `exits=6` where it showed 5.

## Not measured here

What the language's `spawn` will wait for once it parks until the
child's `STARTED` or `ENDED` (rsms/garden#181, step 3), and a run of
spawns back to back in one coroutine: that is a later step's change,
and its entry.
