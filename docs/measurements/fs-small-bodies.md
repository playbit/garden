# 2026-12-26, small bodies kept in memory by the filesystem service

**An exact view opens in 0.4 ms where it took 156 ms**, in a project with
40 forked branches and 400 saves. The service read every body of up to 96
bytes back from the store, at two to five milliseconds each. A branch's revision is such a body, and opening an exact
view reads that of each branch in the project. The service now keeps these
bytes with the save they came from, which takes 96 KiB for 1,024 saves.

## On the service's archive

The archive that Init mounts for the real service, with 40 branches forked
from one save and then 400 saves of 200 bytes. Three rounds with the order
changed. Times are the range of each round's median. Main is `ebfd4b1f4`.
playbit/garden#868, at `6a39f2520`, makes each store lookup faster and was
not merged then.

| Per operation | Main | With #868 | With this change | With both |
| --- | --- | --- | --- | --- |
| Exact view, 400 saves | 152–168 ms | 5.6–5.8 ms | 0.43–0.45 ms | 0.42–0.51 ms |
| Exact view, 100 saves | 84–91 ms | 4.3–4.4 ms | 0.13 ms | 0.38–0.50 ms |
| Fork, 400 saves | 186–197 ms | 15.2–17.1 ms | 13.0–15.0 ms | 12.0–20.1 ms |
| Save, the last 50 of 400 | 26.9–34.9 ms | 13.7–14.8 ms | 26.9–28.9 ms | 13.6–16.7 ms |

Either change makes a fork fast. A save on this archive gets faster only
from #868. At 100 saves an exact view took longer with both than with this
change alone, for a reason not looked into.

The two tests below keep their records in the program's default store,
whose lookups #868 leaves as they are. Before is `c2d905eb7` and after is
the same with this change.

## The review story

The review story `tests.review_apart` of playbit/garden#842 at `81572c954`,
one run each way. It opened the same 266 exact views in both, on up to 44
branches, and stopped at the same act.

| Groups in the project | Views | Median before | Median after |
| --- | --- | --- | --- |
| 0–49 | 22 | 2.5 ms | 0.05 ms |
| 50–99 | 100 | 3.4 ms | 0.05 ms |
| 100–149 | 80 | 38.8 ms | 0.07 ms |
| 150–199 | 35 | 70.7 ms | 0.08 ms |
| 200–249 | 29 | 106.6 ms | 0.12 ms |
| All, sum | 266 | 9,534 ms | 19 ms |

The time followed the entries whose body somebody wrote, by a fork or a
publication, and not the number of saves. A test with 400 saves on two
branches took 0.2 ms before this change.

## With 512 earlier saves, default store

[branches.py](../../tools/branch-study/branches.py) `512 0`, three rounds
with the order changed. Times are the range of each round's median.

| Per operation | Before | After |
| --- | --- | --- |
| Fork | 86–103 ms | 14–20 ms |
| 64 bytes on a branch | 22.5–25.4 ms | 12.6–19.0 ms |
| 64 KiB on a branch | 35.0–42.1 ms | 34.4–41.0 ms |
| Cold reopen, 513 records | 2.6–3.7 s | 2.7–3.1 s |

The ranges of the last two overlap, so they show no change.

## Method and limits

An Apple M4 Pro, macOS 27.2, Garden Linux 7.3.3 with EL0 cells and no
nesting. Mac pages are 16 KiB and Linux pages 4 KiB. The guest has four
vCPUs and 2,048 MiB, or 4,096 MiB for the story. Other work ran on the Mac, with
a one-minute load of 9 to 95 on 14 CPUs, so compare the times only within
a table. The story's times come from `cpuTicks` around `views.open`, which
is not in the tree, and neither is the program for the archive.

A file body of more than 96 bytes is still looked up in the store, once in
a mount, when no open branch holds it. Not measured: such a view, and the
Raspberry Pi 5.
