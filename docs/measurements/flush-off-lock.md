# 2026-11-10, the flush off the lock

A flush's writes and its two syncs are the flush thread's, outside `sv`'s
lock; only its begin, which copies the table, and its end hold it
(docs/m3.md 3). Before, the whole flush ran under the lock: on the
committing cell's thread for a `COMMIT` with `SYNC`, on the main thread
at the tick. The doorbell's path is as it was but for `COMMIT`. Apple M5
Max, macOS 27.2, the Garden image (Linux 7.3.3) nested under
Virtualization.framework, 4 KiB host pages, 4 CPUs, the memory display,
the disk in the `.full` synchronization mode, every run on a clone of
the store (`incognito=1`). The Mac was shared with other sessions, whose
load shows in the spread; "before" is main at 0349375 with `apps/stall`
added.

`apps/stall`: two seconds of NOP round trips, each timed, beside a cell
that commits one page in a loop. Five boots each, lowest to highest:

| `apps/stall`, a cell's round trips in 2 s | before | after |
|---|---|---|
| beside commits with `SYNC`: round trips | 1,289 to 1,576 | 27,323 to 49,167 |
| their mean | 1,274 to 1,557 µs | 41 to 73 µs |
| of 5 ms or more | 180 to 199 | 0 to 1 |
| of 1 ms or more | 182 to 200 | 16 to 165 |
| the longest | 12.4 to 22.3 ms | 2.4 to 17.3 ms |
| beside commits without `SYNC`, each waiting for its event: round trips | 15,540 to 21,349 | 29,288 to 53,352 |
| their mean | 94 to 129 µs | 37 to 68 µs |
| of 5 ms or more | 91 to 100 | 0 to 1 |
| of 1 ms or more | 118 to 181 | 3 to 90 |
| the longest | 9.6 to 15.3 ms | 1.1 to 10.6 ms |
| alone: round trips | 31,293 to 40,286 | 32,028 to 57,999 |
| their mean | 50 to 64 µs | 34 to 62 µs |
| of 1 ms or more, and the longest | 0 to 1, 0.3 to 1.3 ms | 0, 0.4 to 0.9 ms |

Before, one round trip in each flush waited for it: as many of 5 ms or
more as there were flushes. Three more boots after, on the change
rebased onto main at a0e0be0 and a quieter Mac: beside commits with
`SYNC` 47,190 to 50,894 round trips, 0 to 1 of 5 ms or more and 1 to 5
of 1 ms or more; beside commits without, 0 and 0 to 1. What is left
after is not the flush. With
the lock's holds timed per thread (a patch not in the tree, four boots)
the flush thread's longest hold was 93 to 276 µs, the begin with its
copy of 540,672 bytes or the end with its events. The committing cell's
thread holds the lock for more than 1 ms about once a commit, which is
the round trips of 1 ms or more: the commit's own work, of which the
window's close was up to 1.2 ms, the revision's write up to 0.45 ms and
the commit's line on the console up to 1.9 ms, and after it the window's
next open, up to 1.5 ms. That is docs/m3.md 4's refinement, not made
here. And about once a boot the same thread held the lock for 10 to
17 ms in a window's open or its close, where a memslot of the cell's VM
is deleted and made again: the round trips of 5 ms or more that are
left. The same holds, 12 to 17 ms, were in three of four boots of the
build before with the same timing in it, so they are not this change's;
what makes a memslot change take that long once in a few hundred is not
found.

The main thread, by the compositor beside `apps/slide` and `apps/stall`
(`compositor=0`), whose two seconds of motion fall into the commits with
`SYNC`. Three boots each:

| 124 frames beside commits with `SYNC` | before | after |
|---|---|---|
| `sv`: frame events read after their vblank, mean | 4,350 to 4,629 µs | 561 to 716 µs |
| the latest | 11.5 to 13.0 ms | 2.5 to 14.3 ms |
| the compositor's turns that began 4 ms or more after the vblank | 69 to 72 | 0 to 3 |
| `apps/slide`: frames of its 120 off the period by more than 2 ms | 9 to 26 | 0 |

The cost to the cell that commits, `main` and this change turn and turn
about, four boots each of `apps/bench` and `apps/space`, three of
`apps/race` with `apps/writer`:

| | before | after |
|---|---|---|
| `apps/bench`: `COMMIT` of 1 block with `SYNC` | 9.3 to 11.1 ms | 9.3 to 10.6 ms |
| of 1 block without, to its event, the cell waiting | 8.7 to 10.8 ms | 8.6 to 9.8 ms |
| `COMMIT` of 32 blocks with `SYNC` | 110 to 150 ms | 102 to 144 ms |
| a flush alone, the table changed, the boot's first | 22.6 to 38.9 ms | 27.9 to 47.5 ms |
| `apps/space`: the event of a commit without `SYNC`, at the wait | 9.3 to 13.9 ms | 9.2 to 11.9 ms |
| the same with the cell busy, at the tick | 18.4 to 19.1 ms | 18.1 to 19.4 ms |
| `apps/handoff`: the lender's `COMMITTED` into the borrowed cell's 100 ms | 30 to 35 ms | 32 to 42 ms |
| `apps/writer` beside `apps/race`, 100 rounds: rounds of 64 MiB per second | 42 / 52 / 51 | 165 / 196 / 186 |
| `apps/hello`, two boots: a round trip, a batched op | 33.4 and 35.8 µs, 37 and 35 ns | 31.8 and 32.5 µs, 34 and 36 ns |
| `apps/ping` with `apps/pong`: standing, batched, counted | 117 / 68 / 116 µs | 115 / 65 / 120 µs |

A commit with `SYNC` now wakes the flush thread and is woken by it, two
changes of thread more than before; they do not show in its time. The
writer beside the committer is the stall seen from a cell that works:
its first store to a block after a commit used to wait for the commit
and the flush behind it, and waits for the commit alone. It then
finished its 100 rounds when race had made 6 to 10 of its 20 commits,
the later ones finding nothing to write, so `apps/writer` fills 1,000
rounds now:
361 to 374 rounds per second over three boots, each of race's 20 commits
finding all 32 blocks written, 81 to 103 ms a commit at the median.

A cell that commits without `SYNC` back to back, never waiting, hears
of every flush: `apps/space` makes 227 to 240 such commits of one page
in a fifth of a second and takes 16 to 17 `COMMITTED` events meanwhile,
three boots. The change's first form kept one generation per cell and
told a cell only once its latest transaction was durable, which for
such a cell was never while it committed: the independent review's
probe counted 0 events in 2,274 commits in two seconds, against 82 in
949 on main.

A first run of the store's programs with this change fell into a busy
spell of the Mac, in which every flush took 25 to 32 ms and the run
three times its usual time: `apps/space`'s commit at the tick then had
its event after the 30 ms it allows, and `apps/handoff`'s lender its
`COMMITTED` after the borrowed cell's 100 ms. Both passed in every one
of the four boots each above and in the suite run again; the build
before was not run in that spell, so whether it would have failed there
too is not known.

Not measured: a drive whose `fsync` is a cache flush (the Pi), where the
flush is longer and the lock held no longer; the window (`display=1`);
several cells committing with `SYNC` at once, which share a flush by
construction and whose count of flushes was not taken; the store close
to full, where the extents of two flushes are pending instead of one.
