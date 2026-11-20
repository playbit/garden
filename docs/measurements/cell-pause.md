# 2026-11-19, CELL_PAUSE, tests/hello's round trips before and after

The usual machine (README.md): Apple M5 Max, the Garden image under
Virtualization.framework, nested, Linux 7.3.3, 4 KiB host pages, 4 CPUs
and 2,048 MiB.

`SYS_OP_CELL_PAUSE` (cell/sys.h, "Pausing a cell") adds to the path of
every exit one load of the cell's `paused` flag in its thread's loop
(sv/cell.c, `cell_thread`), and to the wake of a waiting cell one more
(`wake_if_waiting`); the deadlock rule compares the runnable cells with
those asleep for a pause where it compared them with zero. Nothing else
on the doorbell's path changed.

Method: `tests/hello` booted by `_build/vzrun` straight from two
initramfs files kept aside, the base's (cd8bebcd) and the change's,
turn and turn about, three boots each, `incognito=1`, in two sittings.
In the first the Mac's load average rose from 8 to 75 as other work
started, which moved every boot by more than any change does; the
second, with the load at 9 to 11, began with the change's build.

| Sitting | Build | Synchronous round trip, µs | Batched op, ns |
|---|---|---|---|
| 1, load 8 to 75 | base | 44.9, 37.1, 31.7 | 39, 35, 40 |
| | pause | 45.6, 40.9, 40.3 | 54, 45, 45 |
| 2, load 9 to 11 | pause | 31.7, 31.2, 31.3 | 34, 34, 34 |
| | base | 31.2, 31.2, 35.3 | 33, 34, 39 |

What to take from it: in the quiet sitting the two builds are the same,
31.2 to 31.7 µs and 34 ns for the change, 31.2 to 35.3 µs and 33 to
39 ns for the base; the first sitting's order, base first in each pair
while the load climbed, puts the change behind in all three pairs and
measures the load. Both builds are above README.md's row, 29.1 to
30.5 µs, on this day; the change moved no number, so the row stays.

Not measured: a pause's own cost, a kick and a futex sleep as a stop
has, which no round trip pays.
