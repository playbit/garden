# 2026-11-12, `CONFIG_SCHED_MC` in the image's kernel: where a woken `sv` thread runs, on every path that wakes one

The Garden image's kernel had no `CONFIG_SCHED_MC`, so the scheduler had
no domain of the CPUs that share a cache, and `select_idle_sibling`
(kernel/sched/fair.c) returned its target: a woken thread went to the
CPU it last ran on or its waker's, never to an idle third, and waited
there behind another `sv` thread. That wait is a part of a start's
`KVM_SET_USER_MEMORY_REGION` that PR 119 (rsms/garden#119, its entry
docs/measurements/memslot-wait.md) found under three trees of
`apps/cells`: on run.sh's line, 0.5 to 1.4 ms in about one start of
six, and after its kernel word, 0.5 to 1.2 ms in one of 22. Its entry has
three boots a side with this option, which agree with the ones here.
PR 119 takes most of that wait away in its own way,
`srcutree.convert_to_big=1` on the kernel's line and the ioctl made at
real-time priority, and this entry measures both, run.sh's line as it
was before PR 119 and PR 119's `sv` with its line, which main has
since. This change is the one line in
linux/garden.config. It moves where every thread of `sv` wakes, so the
paths that wake one were measured with it and without.

The usual machine: Mac17,7, Apple M5 Max, macOS 27.2 (26B123); the
Garden image, Linux 7.3.3, 4 KiB host pages, 4 CPUs and 2,048 MiB,
nested under Virtualization.framework; every boot with `incognito=1`
and no window, other sessions' VMs on the Mac throughout (load average
4 in the first sitting, 6 in the second, 5.5 in the third).

## Method

Two kernel images built by linux/build.sh from the same sources and
compiler, the old from linux/garden.config as on main and the new with
this line added, kept side by side. Each boot is by
hand, `_build/vzrun` with run.sh's kernel line as it was before PR 119
(no `srcutree.convert_to_big=1` unless a row says so; "run.sh's line"
below is that line), one initramfs for
both kernels in a sitting, so the two columns of a sitting differ in the
kernel alone. The two kernels booted turn and turn about, the first of
each pair alternating by round. A boot that died with "Internal
Virtualization error", another session making cells at the same moment,
was booted again; one of 20 was lost after four tries.

Two sittings an hour apart. The first has `sv` and the apps of main at
048179b; the second has those of main at e0abb74, after PR 118 grew the
kernel's table of `sv`'s descriptors at startup. Ten rounds in each:
`apps/hello` in five of them; `apps/ping` with `apps/pong`;
`apps/handoff`, three passes a boot; `apps/spawn`; `apps/churn`; one
tree and three trees of `apps/cells`, and three trees with the word in
five rounds; `apps/stall`; `apps/race` with `apps/writer`; and
`apps/scenebench` beside `apps/compositor` with `compositor=0` on the
memory display. Then 20 more rounds of `apps/stall`, and of three trees
on an `sv` with timing code that is not in the tree, a record per start
of the ioctl of the cell's RAM (sv/vm_kvm.c, `make_steps`), with and
without the word. A third sitting, the same afternoon, booted three
trees 30 rounds a side on PR 119's `sv` at b0a41cc, which makes the
memslot ioctl at real-time priority, with that timing code and with
PR 119's line, the word on it. PR 119 was merged with that memslot
call unchanged; after b0a41cc it moved only the Display's holder from
priority 1 to 2, and three trees of `apps/cells` have no holder. Each
figure is as the app or `sv` prints it, and a
cell of a table is the median over the boots with the lowest and the
highest.

## The memslot at a start, three trees of `apps/cells`

369 starts a boot, the timing `sv`.

| Line, sitting | Kernel | Boots | Median, µs | 90th and 99th of a hundred, µs | Starts of 0.5 ms or more | Of 1 ms or more | Of 0.5 ms or more, per boot |
|---|---|---|---|---|---|---|---|
| run.sh's, first | old | 20 | 43 | 702, 1,021 | 14.7 % | 1.1 % | 7.6 to 21.1 % |
| | new | 20 | 42 | 332, 976 | 8.5 % | 0.9 % | 4.6 to 14.4 % |
| run.sh's, second | old | 19 | 47 | 780, 1,165 | 16.5 % | 3.0 % | 5.4 to 23.8 % |
| | new | 20 | 44 | 521, 1,059 | 10.3 % | 1.7 % | 4.9 to 15.2 % |
| with `srcutree.convert_to_big=1`, first | old | 20 | 15 | 47, 943 | 5.0 % | 0.8 % | 2.2 to 7.9 % |
| | new | 20 | 15 | 18, 686 | 1.3 % | 0.2 % | 0.3 to 3.0 % |
| the same, second | old | 20 | 16 | 48, 989 | 5.2 % | 1.0 % | 3.0 to 9.2 % |
| | new | 20 | 16 | 23, 746 | 1.8 % | 0.2 % | 0.5 to 3.5 % |

The longest start was 12.9 to 17.1 ms on every line and kernel but one
(1.9 ms, run.sh's line, new, first sitting): the SRCU worker's spin past
two ticks that PR 119's entry describes, which this does not touch.

## The same on PR 119's `sv`, its line

30 boots a side, 369 starts a boot, the third sitting. A leaf's spawn is
the median of each boot's three trees, then the median over boots.

| Kernel | Memslot median, µs | 90th and 99th, µs | Starts of 0.5 ms or more | Of 1 ms or more | Of 0.5 ms or more, per boot | The longest | A leaf's spawn at the 10th cell, ms | At the 100th, ms |
|---|---|---|---|---|---|---|---|---|
| old | 17 | 22, 742 | 1.47 % | 0.24 % | 0.3 to 3.0 % | 1.4 ms | 3.12 | 3.81 |
| new | 17 | 22, 101 | 0.62 % | 0.05 % | 0.0 to 1.4 % | 1.3 ms | 2.86 | 3.48 |

The per-boot share of slow starts is lower on the new kernel by a
rank-sum test's z of 4.4, the leaf's spawn at the 10th and the 100th
cell by z of 2.9 and 2.1.

## Everything else

First sitting old and new, then second sitting old and new. `apps/stall`
is 30 boots a side in each sitting, `apps/hello` five, the passes of
`apps/handoff` 30 and the trees of three-tree boots 30, or 15 with the
word; every other row is ten boots a side.

| Measure | First, old | First, new | Second, old | Second, new |
|---|---|---|---|---|
| `apps/hello`, sync, ns per round trip | 30,713 (29,170 to 30,999) | 29,037 (28,985 to 31,751) | 29,711 (29,345 to 39,867) | 31,011 (29,334 to 41,093) |
| `apps/hello`, batched, ns per op | 32 (31 to 34) | 31 (31 to 34) | 36 (31 to 40) | 34 (31 to 35) |
| ping and pong, standing, ns | 104,192 (102,137 to 107,983) | 103,230 (101,433 to 107,394) | 109,051 (105,309 to 122,090) | 107,536 (102,786 to 119,024) |
| the same, batched (handed off) | 60,183 (57,763 to 63,321) | 59,938 (57,940 to 64,362) | 62,106 (57,799 to 66,609) | 59,427 (58,056 to 62,950) |
| the same, counted | 104,042 (101,961 to 109,523) | 103,284 (101,867 to 109,386) | 109,826 (105,880 to 113,040) | 106,393 (102,354 to 110,525) |
| `apps/handoff`, an exit, ns | 30,117 (28,955 to 33,055) | 30,586 (28,748 to 40,320) | 30,040 (28,892 to 38,718) | 30,878 (28,939 to 37,479) |
| `apps/handoff`, a round trip in two doorbells a side, ns | 103,890 (102,037 to 109,417) | 103,945 (102,438 to 125,742) | 109,656 (104,240 to 126,315) | 110,122 (101,767 to 132,380) |
| `apps/handoff`, in one doorbell a side, ns | 61,070 (57,833 to 73,370) | 60,190 (57,575 to 80,181) | 60,205 (57,920 to 70,611) | 61,984 (57,912 to 71,828) |
| `apps/handoff`, a third cell's message to the lender, µs | 135 (128 to 145) | 135 (127 to 160) | 136 (130 to 159) | 139 (130 to 152) |
| `apps/handoff`, the lender's `COMMITTED`, ms | 23 (19 to 25) | 20 (19 to 21) | 22.5 (20 to 28) | 20 (19 to 26) |
| `apps/spawn`, the first child, its SPAWN to its first line, µs | 3,393 (3,240 to 3,701) | 3,324 (3,261 to 3,778) | 3,478 (3,381 to 3,998) | 3,626 (3,353 to 4,346) |
| `apps/spawn`, the second, µs | 2,392 (2,029 to 2,601) | 2,390 (2,216 to 2,509) | 2,463 (2,134 to 3,005) | 2,304 (2,068 to 2,654) |
| `apps/churn`, a Memory object of 1 MiB made and dropped, ns | 71,573 (66,041 to 81,735) | 71,392 (66,259 to 73,775) | 69,583 (66,002 to 73,584) | 67,045 (66,100 to 73,957) |
| `apps/churn`, a Channel made and dropped, ns | 94,796 (88,274 to 110,404) | 94,832 (88,280 to 98,830) | 93,232 (88,072 to 100,375) | 89,940 (88,175 to 99,956) |
| one tree, a leaf's spawn at the 10th cell, µs | 1,925 (1,816 to 2,035) | 1,950 (1,840 to 2,118) | 1,942 (1,845 to 2,168) | 1,958 (1,843 to 2,215) |
| one tree, at the 100th, µs | 2,010 (1,868 to 2,128) | 2,008 (1,894 to 2,303) | 2,051 (1,882 to 2,757) | 1,993 (1,870 to 2,560) |
| one tree, at the last, µs | 18,255 (10,304 to 27,330) | 24,172 (11,307 to 38,779) | 2,124 (1,953 to 2,469) | 2,109 (1,989 to 2,449) |
| one tree, the burst of 122 ends, ms | 66 (62 to 81) | 67 (64 to 69) | 77.5 (58 to 83) | 67.5 (63 to 89) |
| three trees, a leaf's spawn at the 10th cell, µs | 3,473 (2,420 to 6,112) | 3,134 (2,388 to 4,098) | 3,448 (2,464 to 5,211) | 3,146 (2,623 to 7,431) |
| three trees, at the 100th, µs | 4,270 (2,792 to 21,914) | 3,545 (2,871 to 5,565) | 4,362 (3,232 to 22,285) | 3,764 (3,059 to 10,771) |
| three trees, at the last, µs | 4,522 (1,087 to 123,390) | 4,188 (1,708 to 88,182) | 5,032 (2,088 to 98,743) | 3,804 (1,733 to 84,743) |
| three trees, a burst of ends, ms | 75 (70 to 188) | 75.5 (72 to 115) | 80.5 (65 to 157) | 77 (68 to 168) |
| three trees with the word, at the 10th, µs | 3,127 (2,307 to 5,234) | 2,774 (2,440 to 3,311) | 2,885 (2,324 to 5,746) | 3,152 (2,330 to 4,320) |
| three trees with the word, at the 100th, µs | 3,658 (2,508 to 5,687) | 3,274 (2,784 to 3,822) | 3,428 (2,858 to 5,497) | 3,416 (2,800 to 4,997) |
| `apps/stall` beside commits with `SYNC`: mean, ns | 33,125 (31,781 to 35,453) | 32,942 (31,764 to 35,693) | 35,178 (32,252 to 65,477) | 34,508 (31,959 to 68,826) |
| the same: the longest, µs | 1,340 (584 to 17,960) | 1,357 (700 to 13,538) | 3,930 (649 to 43,676) | 2,552 (739 to 54,593) |
| the same: round trips of 1 ms or more | 1.5 (0 to 12) | 2 (0 to 9) | 5 (0 to 140) | 3 (0 to 105) |
| `apps/stall` beside commits without: mean, ns | 31,976 (30,239 to 33,775) | 31,036 (30,258 to 34,011) | 33,302 (30,414 to 60,709) | 33,122 (30,366 to 67,744) |
| the same: the longest, µs | 952 (574 to 13,615) | 1,006 (589 to 13,143) | 2,390 (661 to 54,912) | 1,201 (629 to 43,377) |
| `apps/stall` alone: mean, ns | 30,047 (28,819 to 33,337) | 29,812 (28,954 to 32,815) | 31,576 (28,962 to 41,874) | 31,665 (28,942 to 45,348) |
| `apps/race`, a commit of 32 blocks beside the writer, the median of 20, µs | 71,073 (70,076 to 77,816) | 72,154 (67,561 to 76,962) | 72,293 (69,803 to 90,397) | 70,888 (66,452 to 87,214) |
| `apps/writer`, 1,000 rounds of 64 MiB, ms | 2,602 (2,522 to 2,658) | 2,588 (2,486 to 2,662) | 2,592 (2,547 to 3,579) | 2,592 (2,539 to 3,607) |
| the compositor's turn after a vblank, mean, µs | 514 (488 to 645) | 525 (463 to 673) | 610 (514 to 751) | 575 (512 to 1,341) |
| the same, the longest, µs | 1,038 (905 to 1,248) | 995 (816 to 1,269) | 1,184 (936 to 5,223) | 1,117 (1,033 to 6,973) |
| the same, turns of 1 ms or more of 101 | 4 (0 to 15) | 1 (0 to 11) | 3.5 (0 to 13) | 3 (1 to 37) |
| `sv`'s frame events read after their vblank, mean, µs | 446 (426 to 512) | 453 (393 to 517) | 486 (422 to 578) | 473 (436 to 1,009) |
| `apps/scenebench`, 1,000 rects composited, mean, µs | 1,248 (1,129 to 2,353) | 1,364 (1,098 to 2,710) | 2,134 (1,218 to 2,550) | 1,596 (1,181 to 2,751) |
| `apps/scenebench`, an empty frame composited, mean, µs | 791 (731 to 1,113) | 744 (730 to 1,137) | 944 (759 to 1,071) | 831 (746 to 1,106) |

`apps/hello` made 1,001,035 exits on every boot; ping and pong's `sv`
line said 1002 hand-offs taken on 39 boots and 1001 on one, new, which
apps/pong's waiting allows (AGENTS.md 4); `apps/handoff`'s line said
3007 taken, 2 recalled, 1 and 2 ended on all 40 boots; `apps/churn` left
no object in use. The kernel's time to `Run /init`, over the 350 boots
a side of both sittings, was 25.3 ms at the median on the old kernel and
25.5 on the new, the new spread less (the middle half 24.5 to 26.0 ms
against 23.4 to 27.1).

## What to take from it

The option takes away two in five of the slow memslots on run.sh's
line, two in three with the word alone, and three in five of what is
left of them on PR 119's `sv`. A start's memslot waited 0.5 ms or more
in 8.5 and 10.3 % of starts where it waited in 14.7 and 16.5 on
run.sh's line, in 1.3 and 1.8 % where it waited in 5.0 and 5.2 with the
word, and in 0.62 % where it waited in 1.47 on PR 119's `sv`; the
per-boot ranges moved down with them. The median start is what it was:
the wait is a tail, a woken thread queued behind another `sv` thread on
its own CPU while a third was idle. With the option the scheduler sees
the four CPUs as sharing a cache and puts the woken thread on the idle
one. Three trees show it end to end on run.sh's line, a leaf's spawn at
the 100th cell 3.5 and 3.8 ms at the median where it took 4.3 and 4.4,
and 5.6 and 10.8 ms the slowest of 30 where it took 21.9 and 22.3; and
on PR 119's `sv`, 2.86 and 3.48 ms at the 10th and 100th cell where it
took 3.12 and 3.81. With the word alone, five boots a side, the second
sitting showed no gain at either cell where the first did: too few
boots to say, and that line without PR 119's `sv` change is not one
anyone will run.

One more thing moved, for the better, in both sittings: the lender's
`COMMITTED` in `apps/handoff`, 20 ms where it was 22.5 and 23 (a rank-sum
z of 3.0 over the 20 boots a side). The lender's thread is lent then,
running the borrowed cell, and the event reaches it by a kick
(sv/cell.c, `cell_wake`), which no scheduler places and which the third
cell's message, delivered the same way, shows unchanged. What moved is
upstream of it, among the flush's own wakes: the flush thread's futex
wake (sv/main.c, `flush_request`), the main thread's on the flush tick,
the flush thread's after each write and `fsync` to the drive
(sv/store.c), and its wait for `sv`'s lock after them, any of which
could queue behind the borrowed cell's 100 ms on one CPU. Which of them
it was was not traced.

Nothing else moved by more than the two sittings differ from each
other: the exit, both kinds of round trip and the hand-off's counts,
what a lent thread costs when a third cell's message comes, a spawn
alone, an object or Channel made and dropped, a cell beside another's
commits, a commit beside a writer, and the compositor's turn after a
vblank. Where a median moved by more than a few percent, the other
sitting moved the other way or not at all (`apps/hello`'s sync,
`apps/scenebench`'s composites, the longest round trip beside commits
with `SYNC`). A round trip in one doorbell a side is handed off, the
woken cell run on the thread that woke it, so no thread wakes there;
the round trip in two doorbells a side, which wakes one, is what it was.

The one thing it made slower is gone from main. Before PR 118, the
start of the 122nd cell grew the kernel's table of `sv`'s descriptors
and waited for an RCU grace period there (`expand_fdtable`, fs/file.c).
Over 40 boots of one tree a side in the first sitting, ten from the
table and 30 more on the timing `sv`, that start took 24.2 ms at the
median on the new kernel against 19.4 on the old (11.3 to 44.9 against
10.3 to 46.6; a rank-sum test's z is 2.2, about one chance in 30 of
so large a difference by luck). On main that table is grown
once at startup and the start takes 2.1 ms on either kernel. A wait for
a grace period of RCU proper, `synchronize_rcu`, is where to look first
if a later path is slower with the option.

## Not measured

A window (`display=1`) and what the compositor does at 120 Hz, the GPU
ring and its `gpu` cell, input, the store's benchmarks (`apps/bench`,
`apps/kvbench`), `apps/refuse`, every path but three trees on PR 119's
`sv` (its change is in the memslot call alone), and a Raspberry Pi 5, whose CPUs and
caches are another topology. Where a thread woke, CPU by CPU, was not
traced: the kernel has no scheduler tracing, and the effect is read off
the times.
