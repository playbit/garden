# 2026-11-12, the kernel's table of `sv`'s descriptors grown at startup: which host call of a start waited and at which descriptors, what a table costs, and the starts after

A start took 15 to 33 ms where another takes 2 or 3, under `sv`'s lock,
at the cells whose vCPU's descriptor was number 64, 128, 256 and 512
(docs/measurements/memory-room.md, "The old `sv` against the new"), and
the cause was read from the kernel and not shown. This entry shows it,
says what the table costs at each size, and has the starts with the
table grown once at startup (sv/main.c, `descriptors_table`; docs/m6.md
5, "How many cells").

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework; every boot with `incognito=1`. Other sessions'
VMs on the Mac throughout, the load average 2.5 to 4 in the first
sitting and 4 to 15 in the second. Two sittings,
because main moved between them. The first on main at 4cf7823, where a
cell that waits cost 6.4 MiB and three trees of `apps/cells` were the
280 cells the machine held. The second on main at 048179b, where it
costs 0.55 (docs/measurements/cell-ram-small-pages.md) and eight trees
are 970 cells: before is that main, after is this change merged with
it, and the numbers are that sitting's where nothing else is said. In
each, one checkout's app images on an initramfs with either `sv`, booted
by hand turn and turn about.

## Which call waits, and where

Each host call of a VM's making (sv/vm_kvm.c, `make_steps` and
`make_vcpu`) timed inside `sv` by code that is not in the tree, a line a
start with the two descriptors it was given; the same code on both
sides. Eight trees of `apps/cells`, 930 to 972 cells at once and 982 or
984 starts a boot, four boots a side.

The call that opens the vCPU's descriptor, at the first start that was
given each of these numbers, us:

| vCPU's descriptor | Before, four boots | After, four boots |
|---|---|---|
| 64 | 22,005 / 10,021 / 29,908 / 21,892 | 9 / 10 / 8 / 8 |
| 128 | 18,503 / 29,067 / 9,141 / 11,094 | 8 / 9 / 10 / 8 |
| 256 | 21,566 / 13,122 / 32,006 / 17,401 | 10 / 8 / 9 / 8 |
| 512 | 16,500 / 19,485 / 22,775 / 11,877 | 9 / 8 / 8 / 10 |
| 1,024 | 21,392 / 36,145 / 8,986 / 12,009 | 11 / 8 / 18 / 10 |

Every call over the four boots, us:

| Host call | Before, 3,934 starts: mean, longest | After, 3,936 starts: mean, longest |
|---|---|---|
| `KVM_CREATE_VM` | 140, 1,614 | 139, 2,765 |
| `KVM_ENABLE_CAP` | 1, 27 | 1, 20 |
| `KVM_SET_USER_MEMORY_REGION` | 212, 16,959 | 244, 16,962 |
| `KVM_CREATE_VCPU` | 107, 36,145 | 9, 171 |
| mmap of the exit record | 11, 938 | 12, 863 |
| `KVM_ARM_PREFERRED_TARGET` | 1, 32 | 1, 9 |
| `KVM_ARM_VCPU_INIT` | 4, 26 | 4, 140 |
| the ID registers | 4, 32 | 4, 48 |
| pc and x0 | 1, 29 | 1, 19 |
| all of them: mean; median, 90th and 99th of a hundred; longest | 485; 239, 1,032, 1,764; 36,484 | 419; 241, 1,060, 1,663; 17,197 |
| starts of 5 ms or more | 22: the 20 of the table before this, and 2 of the next section | 5, all of the next section |

Before, `KVM_CREATE_VCPU` takes 9.0 to 36.1 ms at descriptors 64, 128,
256, 512 and 1,024, in every boot, and under 0.2 ms at every other. The
VM's descriptor is never the one: `sv` has an odd number of its own
open, 11 on this line, so a VM's is odd and its vCPU's is the even one
after it. The first sitting had the same, five boots a side of three
trees: 20 of main's 1,537 starts at descriptors 64 to 512, 9.1 to
35.2 ms, and 8 to 13 us there after.

That is the kernel's table of the process's descriptors, Linux 7.3.3,
fs/file.c. A process starts with a table of 64 (include/linux/fdtable.h,
`NR_OPEN_DEFAULT`). A descriptor at or past the table's end has
`expand_files` call `expand_fdtable`, which allocates a table for one
more than that number, rounded up to a power of two (`alloc_fdtable`,
`roundup_pow_of_two`): 128 at descriptor 64, 256 at 128, and so on.
Between the allocation and the copy it waits where the table is shared:
`if (atomic_read(&files->count) > 1) synchronize_rcu();`, "make sure all
fd_install() have seen resize_in_progress or have finished their
rcu_read_lock_sched() section". `sv`'s threads share one table
(`CLONE_FILES`), and an RCU grace period on this kernel (HZ 250, four
CPUs) is the 9 to 36 ms. A process of one thread does not wait, and
nothing makes a table smaller while the process lives.

After, the table is grown once before `sv` has a second thread, and no
`KVM_CREATE_VCPU` of 3,936 starts took longer than 171 us.
/proc/self/status says `FDSize: 64` before `descriptors_table` and
`FDSize: 32768` after it, which took 136 to 150 us.

## The other wait: the memslot's

One wait is left in a VM's making, and it is not the table's:
`KVM_SET_USER_MEMORY_REGION` of the cell's RAM.

| | Before | After |
|---|---|---|
| starts whose `KVM_SET_USER_MEMORY_REGION` took 1 ms or more | 206 of 3,934 | 253 of 3,936 |
| those of 1 to 5 ms: the range, the median, us | 1,000 to 2,297, 1,143 | 1,001 to 2,412, 1,147 |
| those of 5 ms or more, us | 12,945 and 16,959 | 12,949, 12,966, 16,937, 16,942 and 16,962 |
| the first sitting: 1 ms or more; the range and the median of those under 5 ms; the longer | 94 of 1,537; 1,013 to 2,361, 1,548; 16,904 in a sixth boot | 109 of 1,547; 1,049 to 2,733, 1,562; 17,071 |

One start in seventeen waits a millisecond or two there and one in a
thousand 13 or 17 ms, on both sides alike, at descriptors that have
nothing in common (1,130 and 1,372 before; 314, 440, 772, 1,042 and
1,792 after). The 14.9 ms seen at descriptor 388 while
docs/measurements/memory-room.md was measured fits the long kind in its
size and in falling on no power of two; that run timed the VM's making
as one number, so it is not shown to be one.

What it waits for was not shown. The call installs the slot through
`kvm_swap_active_memslots`, which ends in
`synchronize_srcu_expedited(&kvm->srcu)` (virt/kvm/kvm_main.c), a grace
period of the new VM's own SRCU that the kernel's workers run
(kernel/rcu/srcutree.c, `process_srcu`); and before that it takes the
process's `mmap_lock` for reading (arch/arm64/kvm/mmu.c,
`kvm_arch_prepare_memory_region`), which a writer holds off. The long
waits are of two lengths, 12.95 and 16.95 ms to a twentieth of a
millisecond, 4 ms apart, which is this kernel's tick: a delay counted in
ticks, as SRCU's are (`srcu_get_delay`, in jiffies), and not what a
lock's holder would leave. The image's kernel has no tracing to say
more. It is a start's to pay, under `sv`'s lock, as before this change.

## What a table costs

A descriptor duplicated onto a number and closed, before any thread, and
/proc/meminfo read before and after, by code that is not in the tree.

| The number asked for | The table, descriptors | `MemAvailable`, KiB | `Slab`, KiB | The dup3, us |
|---|---|---|---|---|
| 262,207, every index's last | 524,288 | -4,352, four boots alike | +4,368 to +4,432 | 1,242 to 1,283 |
| about 28,700, what `sv` asks for on this machine | 32,768 | -256 / -256 / -256 / -384 | not read | 136 to 150, with its two closes |
| 16,383 | 16,384 | -128, four boots alike | +140 to +228 | 41 to 54 |
| 2,047, one boot | 2,048 | 0 | 0 | 7 |
| 1,023, one boot | 1,024 | 0 | 0 | 5 |

A table is a pointer a descriptor and two bits, with a bit more for
each 64 (`alloc_fdtable`): 4 MiB and 129 KiB for 524,288, which the
kernel takes as 4,096 and 256 KiB; 256 and 8 KiB for 32,768. The
descriptors of every index, 64 of `sv`'s own and two for each of 131,072
cells, are 262,208, 64 past a power of two, so their table is the next
one: 4.25 MiB, eight cells that wait.

So the table is not sized for every index. It is sized for the slots
the machine's memory could come to: the room at startup over 128 KiB a
slot, which is less than a slot's part of `sv`'s own table, 142 KiB,
and a quarter of the 0.5 MiB a slot holds for the run once a cell has
been in it (docs/measurements/cell-ram-small-pages.md); no more than
the limit of slots, and no more than the descriptors `sv` may open. On
2,048 MiB that is about 14,300 slots, 28,700 descriptors and a table of
32,768: 256 KiB, a seventeenth of the other, on a machine whose room is
3,300 cells that wait by its size over 0.55 MiB, and on which 972 have
run. A machine with 16 GiB of room or more gets the
table of every index, 4.25 MiB of those. A run that came past its table
would have it grown by the kernel as before, with the wait.

What the table is with a limit that is not PID 1's, set by code that is
not in the tree, and with `cells=`:

| The limit of descriptors, or `cells=` | `sv`'s line: at most | `FDSize` after |
|---|---|---|
| 262,208, PID 1's | 131,072, every index there is | 32,768 |
| 1,024 | 480, by the descriptors `sv` may open | 1,024 |
| 200 | 68, by the descriptors | 256 |
| 64, and 40 | 8, a line's | 64, not grown |
| `cells=20` | 20 | 128 |
| `cells=1000` | 1,000 | 4,096 |

Each ran `apps/spawn` to its `ok`. Across a restart, a root staged and
activated whose `sv` is the one with that code: the instance's first
life grows the table, the restart executes /init and that the root's
`sv`, and the life after the two execves says `FDSize` 32,768 before
`descriptors_table` and after. The kernel kept the table, and `sv` asks
again all the same, since an execve from a process whose table is still
shared makes a new one that fits what is open (kernel/fork.c,
`unshare_files`; fs/file.c, `dup_fd`).

## The old `sv` against the new

Turn and turn about, without the timing code. Each number is a boot's.
The Mac was busier than in the first sitting, its load average 4 to 15,
and the second of the five rounds and the sixth and seventh of
`apps/churn`'s thirteen fell into spells that slowed both sides.

| Measure | Before | After |
|---|---|---|
| `apps/hello`, sync, ns per round trip, five boots | 29,480 / 30,416 / 29,858 / 28,994 / 30,465 | 31,844 / 30,444 / 29,781 / 34,976 / 29,440 |
| the same in the first sitting, three boots | 29,632 / 29,011 / 29,191 | 29,190 / 28,989 / 30,601 |
| `apps/hello`, batched, ns per op | 32 / 33 / 32 / 31 / 32 | 39 / 32 / 32 / 33 / 32 |
| `apps/hello`, exits | 1,001,035, every boot | 1,001,035, every boot |
| `apps/spawn`, a SPAWN to the child's first doorbell, us, eight boots: the first, into a slot never used, the median and the range | 3,348, 2,958 to 4,333 | 3,608, 3,278 to 5,932 |
| the second, into the slot the first left | 2,486, 2,008 to 2,714, and one of 30,695 | 2,416, 2,060 to 3,836 |
| `apps/churn`, a Memory object of 1 MiB made and dropped, ns, 13 boots: the median, the range | 70,702, 66,620 to 105,505 | 70,162, 66,366 to 128,986 |
| `apps/churn`, a Channel made and dropped, ns, five boots | 89,112 / 123,476 / 94,325 / 89,080 / 95,327 | 89,158 / 93,330 / 89,921 / 88,982 / 111,668 |
| `apps/churn`, the run with its 170 cells started and ended, ms, 13 boots: the median, the range | 2,165, 2,079 to 5,046 | 2,179, 2,065 to 4,174 |
| `apps/cells`, one tree: a leaf's spawn at the 10th cell and the 100th, us, five boots | 1,771, 1,959 / 2,432, 3,214 / 1,962, 1,835 / 1,781, 1,845 / 1,986, 1,983 | 1,813, 1,893 / 2,626, 11,519 / 1,829, 1,912 / 1,794, 1,831 / 1,850, 1,885 |
| the same at the tree's last cell, its 122nd, whose vCPU is descriptor 256 | 25,568 / 31,827 / 14,871 / 31,948 / 31,544 | 2,046 / 3,847 / 1,999 / 2,071 / 2,029 |
| `apps/cells`, one tree: the burst of 122 ends, ms | 62 / 92 / 60 / 64 / 64 | 61 / 99 / 61 / 62 / 59 |
| `apps/cells`, eight trees, with the timing code: cells at once, four boots | 944 to 972 | 930 to 971 |

The ring's path is not touched and `apps/hello` says so: the exits are
the same to the exit, and the round trip is where the Mac's load puts
it, 29.0 to 30.5 us before and 29.4 to 31.8 after with one boot of 35.0,
where the first sitting, quieter, had 29.0 to 30.6 on both sides. A
Memory object, a Channel and a start cost what they did. One row moved:
a start that fell on a table's growth is a start like the others, so the
last cell of one tree of `apps/cells`, whose vCPU is descriptor 256, is
spawned in 2.0 to 2.1 ms, 3.8 in the busy round, where it took 14.9 to
31.9.

What still makes a spawn long, on both sides: the memslot's wait of the
section above, a millisecond or two in one start of seventeen; and
another tree's burst of ends. A tree's last spawn that falls into the
ends of a tree beside it waits for them under `sv`'s lock: 74 to 188 ms
before and 78 to 200 after for ten and twelve of the 32 trees of the
eight-tree boots, where a burst takes 86 to 298 ms; and in the first
sitting one of 71 ms, after, where a tree was still spawning as
another's cells ended.

## Not measured

- What `KVM_SET_USER_MEMORY_REGION` waits for in one start of seventeen:
  the section above has where it could be and which way the long waits
  point, and no more.
- A machine that holds more cells than its table was sized for. None is
  known: it would take cells of under 128 KiB each.
- A Raspberry Pi 5, where `sv` is not PID 1: no device path yet
  (AGENTS.md 4). The table follows the limit it is given there, which
  the rows with a lower limit stand in for.
