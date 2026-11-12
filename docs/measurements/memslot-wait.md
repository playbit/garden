# 2026-11-12, the memslot's wait: what `KVM_SET_USER_MEMORY_REGION` waits for, hop by hop, and the starts and mappings with the callback on the caller's CPU and the call at real-time priority

`KVM_SET_USER_MEMORY_REGION` of a cell's RAM, one of the host calls of
a cell's start (sv/vm_kvm.c, `make_steps`), waits a millisecond or two
in one start of seventeen and 13 or 17 ms in one of a thousand, under
`sv`'s lock (docs/measurements/descriptor-table.md, "The other wait:
the memslot's"). What it waits for was read from the kernel there and
not shown: the grace period at the end of the call, or the `mmap_lock`
before it. This entry shows which, down to the hop, and measures the
two things that together take most of it away:
`srcutree.convert_to_big=1` on the kernel's line (run.sh), and the call
made at real-time priority (sv/vm_kvm.c, `memslot_set`). The word alone cures one wait and makes
another more frequent, which the fourth section shows.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework; every boot with `incognito=1`, other
sessions' VMs on the Mac throughout. The sides of a table differ in
what the table names and in nothing else, and were booted by hand turn
and turn about. Three sittings of one day. The first, the first three
sections, has `sv` and the apps of main at 048179b, before the table of
descriptors was grown at startup; the second and third, the rest, have
those of main at e0abb74, with it. The load of a table that names none
is three trees of `apps/cells`, 369 starts a boot and about 365 cells
at once.

## The wait, and which of the two it is

Timed inside `sv` by code that is not in the tree, a record a start,
printed at the end of the run: the ioctl of the cell's RAM (sv/vm_kvm.c,
`make_steps`), the CPU before and after it, and three calls made after
it for the timing alone: a `mincore` of the RAM's first page, which
takes the process's `mmap_lock` for reading as arm64's
`kvm_arch_prepare_memory_region` does and waits for no grace period
(mm/mincore.c); a second memslot of 64 KiB added to the new VM, which
takes both; and that memslot deleted, which takes no `mmap_lock` and
waits for two grace periods (virt/kvm/kvm_main.c, `kvm_set_memslot`: a
delete installs the slots twice). Six boots, 2,214 starts, the old line:

| Call | Median, us | 90th and 99th of a hundred | Of 0.5 ms or more | Those under 5 ms: median, range, us | Of 5 ms or more, us |
|---|---|---|---|---|---|
| the memslot of the cell's RAM | 43 | 738, 1,005 | 368, 16.6 % | 762, 501 to 1,443 | 12,876 |
| `mincore`, after it | 1 | 1, 2 | none; the longest 12 us | | |
| a second memslot added | 40 | 61, 780 | 59, 2.7 % | 743, 633 to 1,000 | 12,856 |
| that memslot deleted | 77 | 98, 184 | 9, 0.4 % | 883, 714 to 1,006 | 12,913 |
| `KVM_CREATE_VM`, before them | 61 | 95, 165 | 8, 0.4 % | 846, 658 to 994 | none |

The same wait, in one start of six in this sitting, and shorter: 0.5 to
1.4 ms. It goes by the CPU the thread was on before the call, which was
its CPU after it in all but 15 of the 4,428 starts of this entry's two
lines:

| The thread's CPU | 0 | 1 | 2 | 3 |
|---|---|---|---|---|
| starts there, and those whose memslot took 0.5 ms or more | 654, 16 | 468, 86 | 525, 132 | 567, 134 |

2.4 % on CPU 0 and 18 to 25 % on the others. That is not the
`mmap_lock`'s shape, which knows no CPU, and no `mincore` waited; and it
is the grace period's, whose callback the kernel runs on the boot CPU
(the next section). The memslot added and the one deleted right after
waited less often, the delete with its two grace periods least: by the
next section a wait ends when the thread on CPU 0 sleeps, and the calls
that follow at once find that CPU as the wait left it.

Three more boots with `nohlt` on the line, which has an idle CPU spin
and never halt (kernel/sched/idle.c, `cpu_idle_poll_setup`): 182 of
1,107 starts, 16.4 %, 505 to 1,449 us, median 745. So it is not the wake
of a CPU that the Mac's hypervisor had parked.

## The hops of a grace period, by a kernel built for it

`kvm_swap_active_memslots` ends in
`synchronize_srcu_expedited(&kvm->srcu)`: the thread queues a callback
that will wake it and sleeps (kernel/rcu/srcutree.c,
`__synchronize_srcu`). Four things then run in turn: an interrupt on
the thread's CPU that queues the grace period's work (`srcu_irq_work`),
a kernel worker on that CPU that runs the grace period (`process_srcu`),
a kernel worker on the CPU of the callback's queue that calls it
(`srcu_invoke_callbacks`), and the thread, woken.

A kernel that is not in the tree, 7.3.3 with a time and a CPU recorded
at each of those and at the end of the read-side section the thread
holds while it starts the grace period (`srcu_gp_start_if_needed`), and,
at each switch to a kernel worker, which thread it took the CPU from and
how (kernel/sched/core.c, `__schedule`: the thread's pid, its system
call, whether it was preempted or slept); a line printed for every
memslot install of 0.3 ms or more, any cell's and any call's. Three
boots a side, 1,107 starts each, the installs of 0.5 ms or more by the
hop that held most of the time:

| Where the time went | Old line: installs, median and range of the whole, us | With the word |
|---|---|---|
| the callback's worker waits for CPU 0, which is not the thread's | 276; 858, 500 to 1,692 | none: the callback is on the thread's CPU, 1 us after the grace period |
| the thread, woken, waits for a CPU | 121; 743, 508 to 1,346 | 74; 748, 503 to 1,168 |
| the grace period finds a reader, and its worker runs again and again | 12; 949, 608 to 16,889 | 10; 892, 761 to 12,942 |
| the grace period's worker waits for the thread's CPU | 8; 782, 555 to 1,063 | 10; 757, 511 to 898 |
| all | 417 | 94 |

A hop that did not wait, at the median of those lines: 5 us to the
interrupt, 7 to 8 to the grace period's worker, 2 for the grace period,
and then 18 us to the callback on CPU 0 and 17 back with the old line,
1 and 3 on the one CPU with the word.

**The callback on CPU 0.** A `srcu_struct` starts small, and while it is
small every callback goes on the boot CPU's queue
(`srcu_gp_start_if_needed`: `sdp = per_cpu_ptr(ssp->sda,
get_boot_cpu_id())` below `SRCU_SIZE_WAIT_CALL`) and is called by a
worker bound to that CPU (`srcu_schedule_cbs_sdp`,
`queue_work_on(sdp->cpu, ...)`). In each of the 276 the thread was on
another CPU, the grace period was over within 32 us of the call, CPU 0
was not idle when the callback was queued, and its worker was given
that CPU 0.5 to 1.6 ms later, 1 to 19 us before the callback ran. What
it took the CPU from: in 272 a thread of `sv` that went to sleep in
`futex`, not preempted, and in 4 a kernel thread that slept. A kernel
worker is a thread of the fair class like a cell's, and waking does not
give it the CPU from one that is within its slice
(kernel/sched/fair.c, `wakeup_preempt_fair`, `RUN_TO_PARITY`); so the
callback waits until the cell's thread on CPU 0 next sleeps: in a
`WAIT`, or on `sv`'s lock, which the thread that waits for the callback
holds.

**The thread's own turn.** In 121 and 74 the callback ran at once, on
a CPU 0 that was idle in 103 of the 121, and the thread it woke was not
running for 0.4 to 1.3 ms more, in 111 and 69 of them on the CPU it had
called on: while it slept, that CPU went to another thread of `sv`, and
it waits there behind what took its place.

**The worker's turn.** In 8 and 10 the same, one hop earlier: the worker
that runs the grace period is bound to the thread's CPU and was given
it 0.5 to 1.0 ms after the interrupt, in 5 and 9 of them when a thread
of `sv` that had taken the CPU slept in `futex`.

**A reader.** In 12 and 10 the grace period's worker ran 56 to 100
times, and 468 to 492 in the six long ones, each time finding a reader
and queueing itself again. The reader is the thread itself: it left the
read-side section in which it starts the grace period 593 to 1,038 us
after its call, and 4.8 to 5.0 ms after it in the long ones, where
every other call of these boots leaves it after 7 to 46 us; and in the
16 short ones the whole call was over 15 to 58 us after it had. With
the word, where one
worker runs the grace period and the callback, that worker's turn began
by preempting the thread inside the memslot's call in 7 of the 8 short
ones. While the worker queues itself again without a delay the thread
does not run on that CPU: in the 16 short ones it left the section on
another CPU than it had called on, moved there after 0.6 to 1.0 ms. In
the six long ones nothing moved it; past two ticks the worker's turns
come a tick apart and more (`srcu_get_delay`), the thread ran in the
first gap, and the grace period was over at 12.8 to 12.9 ms in four and
at 16.9 in two. Those are the 12.8 to 12.9 ms and the 16.8 of this
entry's other tables, and the 12.95 and 16.95 ms of
docs/measurements/descriptor-table.md, which found them a tick apart.

## The word

`srcutree.convert_to_big=1` (Documentation/admin-guide/kernel-parameters.txt:
"1: At init_srcu_struct() time") gives an `srcu_struct` its tree of
nodes when it is made (`init_srcu_struct_fields`), as a VM's two are,
so that it is big from the start: a callback goes on the queue of the
CPU that asked and
is called by that CPU's worker. The default, 3, decides at boot by the
count of CPUs, 128 or more, and otherwise converts one only under
contention on its lock. The tree for four CPUs is one node (`NR_CPUS`
is 4, a leaf holds 16) of 96 bytes (include/linux/srcutree.h, `struct
srcu_node`), an allocation for each of a VM's two `srcu_struct`s; that
cost was read and not measured.

The timing code again, the same six boots turn and turn about with the
six of the first table, 2,214 starts a side:

| Call | Old: median, us; of 0.5 ms or more | New: median, us; of 0.5 ms or more |
|---|---|---|
| the memslot of the cell's RAM | 43; 368, 16.6 % | 14; 101, 4.6 % |
| its 90th and 99th of a hundred, its mean, us | 738, 1,005; 175 | 32, 872; 69 |
| those of 0.5 to 5 ms: median, range, us | 762, 501 to 1,443 | 770, 501 to 1,216 |
| those of 5 ms or more, us | 12,876 | 12,930 and 16,808 |
| a second memslot added | 40; 59, 2.7 % | 13; 13, 0.6 % |
| that memslot deleted | 77; 9, 0.4 % | 24; 19, 0.9 % |
| `KVM_CREATE_VM` | 61; 8 | 63; 11 |
| by the thread's CPU, 0 to 3: those of 0.5 ms or more | 16 of 654, 86 of 468, 132 of 525, 134 of 567 | 22 of 447, 20 of 438, 24 of 616, 35 of 713 |

A memslot is set in a third of the time when nothing waits, 14 us for
43, since nothing crosses to CPU 0 and back; and one start in 22 waits
where one in six did. The waits that are left are as long as they were,
and every CPU has its share of them.

## The word alone: the reader, twice as often

A second sitting, the word against the old line without the timing
code, had a snapshot of 32 blocks read from the drive slower with the
word in nine boots of ten, and `apps/bench`'s fill of a 512 MiB space
slower in thirteen of thirteen, 0.41 to 0.63 s for 0.36 to 0.44. A fill
is a first store to each block, an unmap and a map, with the block's
first touch between them.

Neither the kernel with the times nor timing code in `sv` showed it:
with either, the fill was as fast with the word as without. So a kernel
that only counts, not in the tree: in `kvm_swap_active_memslots`, for
each grace period, the turns its worker took (`process_srcu`), whether
the tick counter moved across it, and by how much; a line each 256
grace periods. With it the fill is slow again. `apps/bench` alone, and
three trees of `apps/cells`, three boots of each of four: main, the
word, the call at real-time priority (the next section), and both.

| | Main | The word | The priority | Both |
|---|---|---|---|---|
| `apps/bench`, its first 3,584 grace periods: those of 10 turns of the worker or more | 47 / 41 / 41 | 65 / 76 / 64 | 0 / 0 / 0 | 0 / 0 / 0 |
| the same: the most turns in one | 477 / 484 / 470 | 488 / 480 / 480 | 1 / 1 / 1 | 1 / 1 / 1 |
| the same: those across a tick, and of them across two | 200, 29 / 191, 26 / 198, 23 | 88, 41 / 91, 48 / 93, 42 | 131, 0 / 193, 0 / 195, 0 | 11, 0 / 6, 0 / 7, 0 |
| the same boots: the fill of 512 MiB, ms | 374 / 399 / 371 | 451 / 437 / 414 | 370 / 357 / 362 | 345 / 335 / 336 |
| the same boots: `SPACE_MAP` of 256 blocks, read and hashed, ms | 556 / 516 / 513 | 528 / 618 / 514 | 282 / 301 / 296 | 319 / 298 / 304 |
| three trees, the first 1,280 grace periods: those of 10 turns or more | 5 / 2 / 4 | 0 / 4 / 9 | 0 / 0 / 0 | 0 / 0 / 0 |
| the same: those across a tick, and of them across two | 49, 2 / 34, 1 / 54, 0 | 8, 0 / 11, 0 / 13, 5 | 56, 0 / 50, 0 / 49, 0 | 1, 0 / 2, 0 / 2, 0 |

A grace period of 10 turns or more is the reader of the section before
this one: the worker running again and again while the thread that
started the grace period is held inside its read-side section. One cell
that maps much meets it far more often than starts under three trees
do: in 41 to 47 of 3,584 grace periods on main, of which 23 to 29 run
past two ticks, 13 or 17 ms each. With the word it is 64 to 76, and 41
to 48 past two ticks: some 250 ms more in a run of two seconds, which
is what the fill and the reads from the drive pay. The word does what
it is for, in `apps/bench` too: the grace periods across one tick,
which are the callback waiting for CPU 0, go from 190 to 200 to about
90, of which nearly half now run past two.

Why the word doubles the reader's rate was not shown.

## The call at real-time priority

`sv` makes the call through `memslot_set` (sv/vm_kvm.c): a thread on the
default policy is put on `SCHED_FIFO` at the lowest real-time priority
for the call and back after it; a thread that is real time already, the
Display's holder's or the main thread, is left alone. A thread of the
default policy, as a kernel worker is, does not preempt a real-time
one, so the worker is not given the CPU while the thread is inside its
read-side section; and a real-time thread that wakes has its CPU at
once, whatever thread of the default policy took it while it slept. It
has to step back, and what is left is there.

The table of the section before this one has it: no grace period of
more than one turn of the worker, in `apps/bench` and under three
trees, with the old line and with the word; and with both, 6 to 11 of
3,584 grace periods across a tick in `apps/bench` and 1 to 2 of 1,280
under three trees, where main has 190 to 200 and 34 to 54. The priority
without the word leaves the callback on CPU 0 and its wait: 131 to 195
and 49 to 56 across a tick.

The timing code of the first section again, on main at e0abb74 with and
without the change, three trees, five boots of each turn and turn
about, 1,845 starts each:

| The memslot of a cell's RAM | Main | The word | The word and the priority |
|---|---|---|---|
| median, 90th and 99th of a hundred, mean, us | 43, 757, 1,020; 188 | 15, 48, 962; 79 | 17, 20, 765; 32 |
| of 0.5 ms or more | 300, 16.3 % | 89, 4.8 % | 30, 1.6 % |
| those under 5 ms: median, range, us | 789, 501 to 1,865 | 749, 521 to 4,878 | 781, 620 to 1,020 |
| of 5 ms or more, us | 16,860 and 16,921 | 16,845 and 16,847 | none |
| by the thread's CPU, 0 to 3: those of 0.5 ms or more | 22 of 630, 67 of 329, 104 of 413, 107 of 473 | 28 of 533, 33 of 610, 20 of 504, 8 of 198 | 6 of 548, 6 of 372, 11 of 488, 7 of 437 |

The three calls that read and set the policy are 2 us of the median.
One start in sixty still waits 0.6 to 1.0 ms, and none longer.

Little of that is inside the ioctl. The kernel with the times, three
trees, three boots each: of 85 installs of 0.5 ms or more with the word
alone, 71 are the woken thread waiting for a CPU, 8 the reader and 6
the grace period's worker waiting for the thread's CPU; with the
priority as well there are 3 in 1,107 starts, each the worker waiting,
505 to 914 us, in two of them for a thread of `sv` on that CPU to sleep
and in one for a kernel thread. The worker is the kernel's and on the
default policy; nothing of `sv`'s moves it.

The rest is `memslot_set`'s own step back to the default policy, which
the review of this change found. Timing code around its three parts,
three trees, four boots with both, 4,444 calls, three to a start (its
RAM's memslot, and two mappings the new cell makes):

| Where a call of 0.3 ms or more spent it | Calls | us |
|---|---|---|
| the step up to `SCHED_FIFO` | none | |
| the ioctl | 1 | 936 |
| the step back to the default policy | 34: 10, 7, 12 and 5 a boot | 318 to 1,012 |

In those 34 the ioctl took 11 to 15 us. The kernel reschedules a thread
that changes to the default class (kernel/sched/fair.c,
`switched_to_fair`), and the thread it then picks can be the one this
thread took the CPU from when it woke; that it is that thread was not
traced. So the woken thread's wait is not cured: it comes after the
ioctl, in one call of 135 at 0.5 ms or more (33 of 4,444), where the
word alone has it inside the ioctl in about one of 47 (71 in three
boots of some 1,110 calls), and it is still under `sv`'s lock. In
`apps/bench`, where no other thread is there to be picked, two boots of
2,447 calls had none.

**How long the thread is real time.** For the ioctl, which is asleep
for the grace period and otherwise works. The thread's own CPU time
across the ioctl, by `getrusage`, two boots of `apps/bench` with both:
a memslot added, the first eleven of a boot, is 10 to 22 us of wall
time and 8 to 24 by the thread's count, which is not exact to a few
microseconds, and one a boot is 80 and 95 of which 13 and 12 are the
thread's; a window of one block deleted is 78 to 79, 74 the thread's,
since a delete unmaps what the cell touched; and four deletes a boot
are milliseconds, all of it the thread's: two mappings of 32 blocks,
1.6 to 2.0 ms, a Memory object's, 3.7, and a mapping of 256 blocks,
13.5 to 14.5. Main does that work under the lock too, on the default
policy. So the priority is the lowest real-time one, and the Display's
holder is one above it (sv/main.c, `sv_thread_policy`), where it was
the lowest: the holder is above every cell as it was.

## Main against the word, and against both

The third sitting, without timing code, `sv` and the apps of main at
e0abb74, the stock kernel; three sides turn and turn about. The Mac was
busy: load average 5 to 7, another session booting trees of cells for
much of it. The rows of `apps/spawn` and `apps/cells` are a third pass,
made when no other VM ran; two passes before it lost boots to "Internal
Virtualization error" and had spawns of 6 to 10 ms on every side.

| Measure | Main | The word | The word and the priority |
|---|---|---|---|
| `apps/hello`, sync, ns per round trip | 32,893 / 34,053 / 33,521 | 32,209 / 32,495 / 31,295 | 35,343 / 31,265 / 31,337 |
| `apps/hello`, batched, ns per op | 37 / 34 / 39 | 34 / 33 / 33 | 41 / 33 / 34 |
| `apps/hello`, exits | 1,001,035 | 1,001,035 | 1,001,035 |
| `apps/spawn`, a SPAWN to the child's first doorbell, the first of a boot, ten boots: median, range, us | 3,505, 3,239 to 4,235 | 3,428, 3,154 to 4,239 | 3,362, 3,109 to 4,155 |
| the same, the second of a boot | 2,594, 2,368 to 3,023 | 2,476, 2,226 to 3,086 | 2,490, 2,207 to 3,185 |
| `apps/cells`, one tree, four boots: a leaf's spawn at the 10th cell, the 100th and the last, us | 2,090, 2,222, 2,207 / 1,933, 2,252, 2,122 / 2,087, 2,346, 2,433 / 2,008, 2,073, 2,236 | 2,049, 2,164, 2,371 / 1,923, 2,129, 2,187 / 2,430, 2,249, 2,588 / 2,246, 2,068, 2,264 | 1,935, 2,078, 2,232 / 2,094, 2,230, 2,195 / 1,980, 2,097, 2,211 / 2,246, 2,096, 2,249 |
| the same: the burst of 122 ends, ms | 69 / 70 / 73 / 68 | 65 / 64 / 73 / 63 | 66 / 63 / 65 / 70 |
| `apps/cells`, three trees, six boots, 18 trees: a leaf's spawn at a tree's 10th cell, us: median, range | 3,805, 2,926 to 6,708 | 3,606, 2,873 to 5,771 | 3,319, 2,277 to 7,464 |
| the same at a tree's 100th cell | 4,390, 3,071 to 7,521 | 3,838, 2,559 to 5,334 | 4,426, 2,912 to 6,963 |
| the same at a tree's last cell: median, and those of 10 ms or more | 5,172; seven, 18,019 to 114,021 | 4,151; three, 12,339 to 78,666 | 3,505; three, 16,101 to 80,080 |
| the same: a tree's burst of ends, ms: median, range | 96, 74 to 157 | 76, 68 to 109 | 79, 69 to 131 |
| the same: cells at once | 364 to 369 | 362 to 369 | 357 to 369 |
| `apps/bench`, six boots, us: the first store to each of 32 blocks after a commit | 13,707, 12,493 to 23,916 | 11,131, 10,281 to 27,625 | 10,798, 10,384 to 10,896 |
| `apps/bench`: fill 64 MiB, a Memory object | 39,648, 38,601 to 40,842 | 40,359, 38,958 to 42,383 | 39,993, 38,676 to 44,195 |
| `apps/bench`: fill 64 MiB, a space | 48,780, 46,964 to 51,419 | 73,326, 49,602 to 105,770 | 45,831, 45,233 to 47,401 |
| `apps/bench`: fill 512 MiB, a space | 390,967, 380,537 to 505,073 | 484,196, 455,275 to 524,000 | 340,463, 333,647 to 379,037 |
| `apps/bench`: `SPACE_MAP` of 32 blocks without revisions | 35,041, 22,142 to 36,077 | 47,488, 32,737 to 54,872 | 22,208, 21,381 to 22,651 |
| `apps/bench`: `SPACE_MAP` of 32 blocks, read and hashed | 57,668, 29,744 to 73,677 | 53,038, 41,708 to 57,834 | 28,055, 27,525 to 28,582 |
| `apps/bench`: `SPACE_MAP` of 256 blocks, read and hashed | 486,840, 448,855 to 534,323 | 555,280, 504,824 to 619,172 | 294,364, 224,481 to 313,823 |
| `apps/bench`: `COMMIT` of 32 blocks without `SYNC`, and with it | 54,770, 51,871 to 58,537; 75,626, 70,087 to 92,047 | 51,968, 50,241 to 54,767; 71,317, 68,354 to 84,540 | 52,224, 51,482 to 53,291; 69,949, 69,059 to 77,415 |
| `apps/bench`: `COMMIT` of 256 blocks with `SYNC` | 477,214, 469,262 to 539,023 | 461,193, 444,792 to 495,411 | 450,466, 421,121 to 495,495 |
| `apps/bench`: the run, ms | 2,067, 2,006 to 2,240 | 2,215, 2,157 to 2,315 | 1,605, 1,563 to 1,636 |
| `apps/revreader`, eight boots, a snapshot mapping of 1 block, us: under the writer's handle (a copy); shared; from the drive | 125, 112 to 182; 95, 70 to 134; 799, 781 to 907 | 90, 80 to 121; 47, 42 to 49; 794, 754 to 971, and one of 13,332 | 87, 84 to 93; 46, 44 to 50, and one of 83; 771, 760 to 809 |
| the same of 32 blocks, the three paths | 2,622, 1,721 to 3,335; 1,321, 404 to 1,790; 39,523, 26,677 to 55,926 | 1,771, 1,640 to 2,175; 420, 395 to 538; 42,077, 37,640 to 69,277 | 1,978, 1,730 to 2,190; 480, 451 to 567; 24,790, 24,234 to 25,926 |
| the same: a `REVISION` after its commit's call, the mean of nine, us | 2,282, 1,637 to 6,345 | 2,024, 1,378 to 3,616 | 2,036, 793 to 5,498 |
| `apps/race` with `apps/writer`, four boots: the writer's rounds of 64 MiB a second | 352 to 365 | 352 to 387 | 365 to 381 |
| `apps/churn`, five boots: a Memory object of 1 MiB made and dropped, ns | 72,038, 69,629 to 83,144 | 74,025, 69,232 to 85,762 | 73,162, 69,275 to 75,234 |
| `apps/churn`: a Channel made and dropped, ns | 97,969, 92,942 to 101,535 | 100,499, 93,729 to 102,212 | 96,614, 92,122 to 99,552 |
| `apps/churn`: the run, its 2,016 objects mapped and its 170 cells started and ended, ms | 2,363, 2,222 to 2,977 | 2,233, 1,975 to 2,674 | 2,066, 1,958 to 2,181 |

The ring's path is not touched and `apps/hello` says so: the exits are
the same to the exit, and the round trip is 31.3 to 35.3 us on every
side of a busy Mac. A Memory object made and dropped, a Channel, and a
Memory object filled cost what they did: none sets a memslot in the
part that is timed.

**One cell that maps.** This is where the change is large, and where
the word alone is worse than main. With both, `apps/bench` runs in 1.6 s
where it took 2.1: a space of 512 MiB is filled in 0.34 s for 0.39,
`SPACE_MAP` of 256 blocks read from the drive takes 0.29 s for 0.49 and
of 32 blocks 28 ms for 58, 32 fresh blocks map in 22 ms for 35, and the
first store to a closed window is 337 us a block for 428. The spread
goes with the waits: the six boots' fill of 64 MiB is within 2.2 ms
where main's is within 4.5 and the word's ranges over 56. A snapshot of 32
blocks read from the drive is 24 to 26 ms in every boot, where main has
27 to 56 and the word 38 to 69.

**A snapshot that is its memslots.** Shared, 46 us for 95 a block and
0.48 ms for 1.32 for 32 blocks; copied, 87 for 125. These are the
word's: 27 to 29 us a grace period for the trip to CPU 0 and back. The
priority costs 2 us a memslot of it, 0.48 ms for the word's 0.42.

**Starts.** A start sets one memslot, and the wait the timing code
counts is one start in six on main. In a start's whole time it is
small: a cell alone has its first spawn in 3.4 to 3.5 ms on every side, a
leaf's spawn under three trees is 3.3 to 3.6 ms at a tree's 10th cell
for main's 3.8 and not told apart at its 100th, and a tree's cells are
ended in 76 to 79 ms for 96. A tree's last cell with three trees waits
63 to 114 ms on every side when it falls into another tree's burst of
ends (docs/measurements/descriptor-table.md).

A `REVISION` after its commit, `apps/race` and `apps/churn`'s run are
not told apart in this sitting.

## What is left

With both, under three trees, the memslot of a cell's RAM takes 0.6 to
1.0 ms in one start of sixty, and of all the memslot calls, three to a
start, one in 130 takes 0.3 ms or more: 34 of 35 of those in the
thread's step back to the default policy, where another thread is
picked before it, and the grace period's worker waits for the CPU in
about one install of a thousand. No call was seen to wait longer. In
`apps/bench` 6 to 11 of 3,584 grace periods cross a tick.

The step back could be made after `sv`'s lock is given up and not
before: the reschedule would then cost the thread a turn and nobody the
lock. It would also keep a cell's thread real time, one below the
Display's holder, for everything it does under the lock after a
memslot, a commit's hashing among it. That is a decision about the lock
and is not made here.

A lead was measured in the first sitting, before the priority, and is
not in this change. The image's kernel has no
`CONFIG_SCHED_MC`, so its scheduler knows no group of CPUs that share a
cache, and a thread that wakes is put on the CPU it last ran on or on
the waker's and on no other, idle or not (kernel/sched/fair.c,
`select_idle_sibling`, which returns its target where there is no such
domain). A kernel with it, three boots of each line turn and turn about
with three of the kernel without, the timing code in `sv` at 048179b,
1,107 starts each:

| The memslot of the cell's RAM | Old line | With the word |
|---|---|---|
| the image's kernel: median, us; of 0.5 ms or more | 43; 17.6 to 20.9 % | 15; 3.3 to 5.4 % |
| with `CONFIG_SCHED_MC`: median, us; of 0.5 ms or more | 43; 12.2 to 13.6 % | 15; 1.1 to 1.6 % |

Most of what it took away there is the woken thread's wait, which the
priority moves to the step back and makes rarer; what it does with the
priority in place, and to everything else that wakes, was not measured
here.

## Not measured

- The Pi, and any host that is not nested.
- What the tree of nodes costs a VM in memory; it was read from the
  source as two allocations of 96 bytes.
- Why the grace period's worker is given the CPU while the thread that
  started the grace period is inside its read-side section, and why
  the word doubles how often. The preemption was seen. On this kernel
  (`PREEMPT_LAZY`) a woken worker's claim on the CPU is a lazy one,
  which a thread in the kernel honours at the next tick and not before;
  the rate under three trees, 22 in some 9,000 grace periods, fits a
  tick of 4 ms landing in the 10 us between the worker's wake and the
  thread's sleep, and the rate in `apps/bench`, 41 to 47 in 3,584, does
  not. Neither was shown.
- The Display's holder's thread and the main thread, which are real
  time already and set memslots as they did: no run here times theirs.
  Nor a frame's lateness beside a cell that deletes a large memslot,
  before or after: the holder's priority is above that cell's by rule,
  and no run with a display was made.
- What a cell's thread at real-time priority for the length of a delete
  keeps off its CPU. The other cells wait for `sv`'s lock on either
  policy; the kernel's own threads bound to that CPU, which on main
  could be given it during the delete, wait for its end: 14 ms for a
  mapping of 256 blocks, and as long as the largest mapping a cell may
  have, which was not looked up.
- A `REVISION`'s delay, `apps/race` and `apps/churn`'s run, which the
  third sitting's boots do not tell apart. `apps/churn`'s run was 2,070
  to 2,110 ms on main against 1,843 to 1,870 with the word in three
  boots a side of the first sitting.
- The first store to a closed window by the cell that timed it for
  docs/measurements/window-access-run-again.md, 264 to 274 us a block
  as a mean of 20 rounds: that cell is not in the tree. `apps/bench`
  times one round right after a commit, and its number is the row
  above.
- One shared snapshot of 1 block took 144 and 148 us in two of six
  boots with the word when the change was first reviewed, and 83 in one
  of eight with both here; the others are 41 to 53.
