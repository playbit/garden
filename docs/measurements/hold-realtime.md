# 2026-11-12, a memslot's thread back on the default policy when it gives `sv`'s lock up: where the step back waits, and what the rest of the hold at real-time priority costs

`sv` sets a memslot with the calling thread on `SCHED_FIFO` priority 1
(sv/vm_kvm.c, `memslot_set`; docs/measurements/memslot-wait.md). Until
this change the thread stepped back to the default policy right after
the ioctl, and that step back was most of what was left of the
memslot's wait: the kernel reschedules a thread that changes to the
default class (Linux 7.3.3, kernel/sched/fair.c, `switched_to_fair`),
can give the CPU to another thread, and the thread then waited 0.3 to
1 ms with `sv`'s lock held in one call of 130 under three trees of
`apps/cells` (memslot-wait.md, "The call at real-time priority"). The
change makes the step up once a hold, at the first memslot, and the step
back in `sv_unlock`, after the lock word is released and its waiter
woken (sv/main.c, `sv_hold_realtime`, `hold_step_back`). This entry
measures where the step back's wait went, what the thread pays for it,
and everything a hold at real-time priority could slow.

The usual machine: Mac17,7, Apple M5 Max, macOS 27.2; the Garden image,
Linux 7.3.3 with `CONFIG_SCHED_MC` (main at 9b56e4f), 4 KiB host pages,
4 CPUs and 2,048 MiB, nested under Virtualization.framework; every boot
with `incognito=1` and no window. Main at 9b56e4f against the change on
it, the two `sv`s in two initramfs images of one build, booted by hand
with run.sh's line turn and turn about, in three blocks of one
afternoon. Each boot waited until no other VM ran on the Mac and began
then; other sessions' VMs came and went, and the load average was 4 to
7 in the first two blocks and 2 to 3 in the third. A cell of
a table is the median over boots with the lowest and the highest.

## Where the step back waits

Timing code that is not in the tree, the same in both `sv`s: for each
memslot call, the step up, the ioctl, and on main the step back; for
each hold that set a memslot, the time from the end of its last call to
the lock's release (and its waiter's wake), and with the change the time
from the release to the step back's return. Three trees of
`apps/cells`, four boots a side, about 1,110 calls a boot by cells'
threads, three to a start (its RAM, and two mappings the new cell
makes), in about as many holds; one hold a boot is the setup's, on the
main thread, which steps back before it makes the threads and not at
its unlock (sv/main.c, `sv_main`), so the change's holds that step back
are one a boot fewer than those that set a memslot:

| | Main | The change |
|---|---|---|
| calls by a cell's thread; holds that set a memslot | 4,440; 4,428 | 4,438; 4,427 |
| the step up: median, 99th of a hundred, longest, us | 3.0, 5.5, 41 | 3.0, 5.7, 92 |
| the ioctl: median, 99th, longest, us | 15.1, 97, 842 | 15.2, 102, 943 |
| the step back under the lock: median, 99th, longest, us; of 0.3 ms or more | 2.5, 8.6, 953; 18 | none under the lock |
| a call, all of it under the lock: median, 99th, mean, us | 21.6, 113, 45.4 | 18.6, 106, 40.3 |
| calls of 0.3 ms or more under the lock, and of 0.5 ms | 21, 18 | 4, 2 |
| the end of the hold's last call to the release: median, 99th, longest, us; of 1 ms or more | 219, 942, 3,861; 41 | 196, 573, 1,757; 31 |
| the release to the step back's return: median, 99th, longest, us | | 3.0, 1,056, 5,509 |
| the same: of 0.3 ms or more, and of 0.5 ms | | 129, 115 |

The wait is gone from under the lock: 18 calls a sitting of four boots
waited 0.3 ms or more in a step back that kept every other cell off the
lock, and none does. A call under the lock is 3 us shorter at the
median, the step back that is no longer in it. What a start does after
its memslot under the lock, the hold's tail, is not longer for the
priority it is done at.

The thread pays for it after the lock, and more often: 129 of the 4,423
holds that step back wait 0.3 ms or more in the step back, up to 5.5 ms, where main's
step back waited in 18 of 4,440 calls. Under the lock the threads that
want it sleep on its futex, so the reschedule has few to pick from;
after the release the waiter just woken is runnable, often on this
CPU, and the reschedule gives it the CPU. So the thread now hands its
CPU to the lock's next holder, who runs at once, and goes on after it.
That is the trade the change makes, and it is visible in nothing timed
below: a start's own time, which includes the spawning thread's step
back, is what it was.

## Every path the change touches

Without the timing code. `apps/hello` four boots a side; `apps/spawn`
ten; three trees of `apps/cells` twelve, six in the first block and six
in a second an hour later, whose two other rounds ran while the Mac's
load average was 7 to 13 and every spawn on both sides took two to
eight times as long, and are left out; `apps/churn` five; `apps/bench`
six in the first block and eight in the second; `apps/revision` with
`apps/revreader` eight; `apps/race` with `apps/writer` four;
`apps/stall` four; and `compositor=0` with `apps/compositor`,
`apps/scenebench` and `apps/bench` beside them four, on the memory
display: the Display's holder beside a cell that commits.

| Measure | Main | The change |
|---|---|---|
| `apps/hello`, sync, ns per round trip | 30,590 (29,961 to 31,359) | 30,623 (29,853 to 33,504) |
| `apps/hello`, batched, ns per op | 35 (32 to 35) | 34 (33 to 34) |
| `apps/hello`, exits | 1,001,035 | 1,001,035 |
| `apps/spawn`, the first child, its SPAWN to its first line, us | 3,139 (3,029 to 3,254) | 3,136 (3,074 to 3,751) |
| `apps/spawn`, the second, us | 2,233 (2,136 to 2,447) | 2,244 (2,172 to 2,844) |
| three trees, 36 a side: a leaf's spawn at a tree's 10th cell, us | 3,228 (2,324 to 6,012) | 3,168 (2,461 to 6,563) |
| the same at the 100th | 4,650 (3,097 to 10,363) | 4,558 (2,835 to 7,593) |
| the same at the last: median, and of 10 ms or more | 6,696; 14 | 6,629; 15 |
| the same: a tree's burst of ends, ms | 92 (63 to 158) | 84 (58 to 135) |
| `apps/churn`, a Memory object of 1 MiB made and dropped, ns | 69,375 (68,555 to 72,258) | 69,475 (68,261 to 70,888) |
| `apps/churn`, a Channel made and dropped, ns | 92,107 (90,593 to 94,813) | 92,327 (91,672 to 92,696) |
| `apps/churn`, the run, ms | 1,910 (1,874 to 1,927) | 1,881 (1,875 to 1,906) |
| `apps/bench`, the run, first block, ms | 1,795 (1,575 to 2,626) | 2,045 (1,543 to 2,794) |
| `apps/bench`, the run, second block, ms | 2,148 (1,827 to 2,724) | 2,224 (1,721 to 2,570) |
| `apps/bench`, second block: fill 512 MiB, a space, ms | 492 (369 to 584) | 514 (365 to 635) |
| the same: `COMMIT` of 256 blocks with `SYNC`, ms | 654 (547 to 1,114) | 628 (493 to 821) |
| the same: `SPACE_MAP` of 256 blocks, read and hashed, ms | 370 (284 to 485) | 379 (268 to 489) |
| the same: `COMMIT` of 32 blocks without `SYNC`, ms | 66.1 (54.4 to 74.7) | 70.6 (52.7 to 108.9) |
| `apps/revreader`: a `REVISION` after its commit's call, the mean of nine, us | 1,170 (885 to 1,498) | 1,240 (865 to 7,771) |
| the same: a snapshot of 1 block, copied, shared, from the drive, us | 92, 50, 852 | 106, 48, 882 |
| the same of 32 blocks, us | 2,864, 614, 28,532 | 2,570, 480, 27,899 |
| `apps/writer`, rounds of 64 MiB a second beside `apps/race`'s commits | 223 to 350 | 283 to 368 |
| `apps/race`, its 40 commits of 32 blocks, us | 82,774 (50 to 942,737) | 83,600 (12,026 to 388,125) |
| `apps/stall` beside commits with `SYNC`: mean, ns; the longest, us | 35,984 (34,634 to 41,266); 932 (743 to 1,246) | 33,785 (32,864 to 37,699); 931 (540 to 1,918) |
| `apps/stall` beside commits without: mean, ns; the longest, us | 35,118 (33,075 to 37,020); 848 (750 to 1,224) | 34,517 (32,225 to 37,274); 758 (566 to 12,986) |
| `apps/stall` alone: mean, ns; the longest, us | 34,096 (30,791 to 35,954); 222 (115 to 369) | 33,682 (31,770 to 35,015); 298 (196 to 407) |
| beside `apps/bench`: the compositor's turn after a vblank, mean, us | 7,744 (7,343 to 8,732) | 8,854 (7,362 to 11,458) |
| the same: the longest, ms; turns of 4 ms or more of 101 | 455 (443 to 481); 6 (5 to 8) | 449 (430 to 484); 7 (6 to 7) |
| the same: `apps/scenebench`'s 1,000 rects composited, mean, us | 1,060 (797 to 1,119) | 951 (870 to 1,364) |

Nothing is told apart. Over the 36 trees a side, a rank-sum test puts
each of the four rows of three trees within a z of 0.9. Of the 14 pairs
of `apps/bench` boots the change's ran faster in six, one of the first
block's six and five of the second's eight, the Mac's load rising
through the first; over all 14 a side the runs are 2.08 s against 2.22
at the median and a rank-sum z of 0.3. The
spawn's longest of ten with the change, 3,751 and 2,844 us, are one boot.
The change's column has a long tail in three rows of the first block,
one boot of four each: a round trip beside commits without `SYNC` of
13 ms, a `REVISION` of 7.8 ms after its commit, and the compositor's
mean turn of 11.5 ms. Those rows touch commits, which a cell's thread
now does at priority 1, so they were booted four more rounds a side
turn and turn about an hour later, with the load average at 2 to 3 and
the change at its last revision (a new thread's policy no longer counted as
one set on another's behalf, sv/main.c, `slot_thread`). Main first:

| Measure, the third block | Main | The change |
|---|---|---|
| `apps/stall` beside commits with `SYNC`: mean, ns; the longest, us | 33,907 (32,913 to 34,366); 742 (619 to 795) | 33,408 (32,663 to 34,045); 626 (579 to 714) |
| `apps/stall` beside commits without: mean, ns; the longest, us | 32,390 (31,475 to 34,695); 674 (453 to 2,040) | 32,216 (31,693 to 32,712); 714 (489 to 881) |
| `apps/stall` alone: mean, ns; the longest, us | 30,968 (30,402 to 31,440); 232 (159 to 698) | 31,296 (30,517 to 32,310); 202 (103 to 277) |
| `apps/revreader`: a `REVISION` after its commit's call, the mean of nine, us | 986 (818 to 1,046) | 888 (851 to 1,034) |
| the same: a snapshot of 32 blocks, copied, shared, from the drive, us | 2,788, 450, 27,645 | 1,978, 332, 29,396 |
| beside `apps/bench`: the compositor's turn after a vblank, mean, us | 10,446 (7,827 to 13,427) | 9,600 (8,444 to 12,952) |
| the same: the longest, ms; turns of 4 ms or more of 101 | 513 (426 to 608); 6 (6 to 7) | 500 (420 to 563); 6 (6 to 7) |

Two of the three tails did not come back: the longest round trip
beside commits without `SYNC` is 0.9 ms with the change and 2.0 on
main, and a `REVISION` 1.0 ms on both. The third did, on both sides:
the compositor's mean turn reaches 13.0 ms with the change and 13.4 on
main, so the first block's 11.5 ms is within what main does in a
sitting.

`apps/hello` made 1,001,035 exits on every boot; the ring's path
through `sv_unlock` reads one more word and a flag, and its round trip
is what it was.

**The Display's holder beside a cell that commits.** Its turns after a
vblank are as long on main: 0.43 to 0.48 s once a run, the lock held by
`apps/bench`'s commit of 256 blocks, which hashes them under it on
either policy. The holder is above a cell's thread in priority on both,
and waits for the lock on both; nothing here moves that.

## How long a thread is real time

From its first memslot to the end of its hold. The same timing code,
`apps/bench` alone, three boots a side: 7,341 calls, 7,338 of them by
the cell's thread on the default policy, in 1,011 holds, of which three
are the setup's. Main stepped up and back 7,338 times, the change 1,008. The hold's tail after its last call, the part
that was not real time before, was a millisecond or more in four holds a
boot: two commits of 32 blocks, 47 to 61 ms, a commit of 256 blocks,
0.39 to 0.45 s, and one of 1.4 to 1.6 ms; and as long on main, which
does the same work under the lock on the default policy. The step back
after the lock took 3.6 us at the median and 21 at the longest: one cell
alone has nobody to hand its CPU to.

So a cell's thread can now be real time for half a second, one below the
Display's holder, while it hashes a commit's blocks. The kernel's
threads bound to its CPU, which on main could take the CPU from it in
that time, wait for it: real-time throttling is off in the image's
kernel (`sched_rt_runtime_us` is the period, a second; Linux 7.3.3,
kernel/sched/rt.c), and what they get is the fair server's, 50 ms of
every second on a CPU where a real-time thread runs, deferred until
they have waited (kernel/sched/deadline.c, `fair_server`). The other
cells wait for the lock on either policy.

## What to take from it

The change does what it was made for and no more: the step back's wait
is out from under the lock, 18 calls of four boots that held every other
cell 0.3 to 1 ms are none, and a hold makes one step up and one back
however many memslots it sets. The thread pays for it with a turn after
the lock, 0.3 ms or more in one hold of 34 under three trees, which
gives its CPU to the next holder; and nothing measured end to end, the
starts, the ring, a cell that maps much, the commits, the reads from the
drive, the holder's frames, moved either way by more than the boots of
one side differ.

## Not measured

- The Pi, and any host that is not nested.
- A run with a window: a display at the screen's rate, a frame's
  lateness beside a cell that commits, with the holder's thread above
  that cell's in priority as before. The memory display's 60 Hz was
  measured.
- What the kernel's threads bound to a CPU wait while a cell's thread
  hashes a commit there at real-time priority. No row timed the kernel's
  own work, and no counter counted it.
- Why the step back after the lock waits 0.3 ms or more seven times as
  often as it did under it; that it is the woken waiter that takes the
  CPU was inferred, not traced.
