# 2026-11-11, the cells' table in chunks: what a cell costs, the limit from the machine's memory, and what happens past it

`sv`'s table of cells was an array of eight. It is a directory of chunks
of 64 slots now, each chunk a mapping made at the first start into it
(sv/sv.h), and how many slots it may have is decided at startup from the
machine's memory, or by `cells=<n>` (sv/main.c, "The cells' limit";
docs/m6.md 5, "How many cells"). This entry has the numbers that limit is
made of, what the machine does past it, what a start and a burst of ends
cost with hundreds of cells, what the walks over the slots cost, and
main's `sv` against this one on the paths that were there before.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, nested under
Virtualization.framework, 2,048 MiB where nothing else is said; every
boot with `incognito=1`. One sitting; the load average was 1.6 to 2.9
through the comparison of the two builds and up to 3.4 through the rest,
another session's VMs among it.

## What a cell costs

`apps/cells` grows a tree of cells that wait, each a leaf that has sent
one byte, until a SPAWN is refused. For this measurement `sv` printed the
kernel's count of free memory (sysinfo(2), `freeram`) at every 25th
spawn, a line that is not in the tree. Three runs: `cells=280` and
`cells=1000` with 2,048 MiB, of which the kernel counts 2,002 MiB, and
`cells=5000` with 1,280 MiB, of which it counts 1,247.

| Cells live | Free, MiB: 2,048 MiB, `cells=280` | 2,048 MiB, `cells=1000` | 1,280 MiB, `cells=5000` |
|---|---|---|---|
| 26 | 1,773 | 1,776 | |
| 76 | 1,459 | 1,456 | 702 |
| 126 | 1,142 | 1,142 | 383 |
| 176 | 816 | 820 | 71 |
| 226 | 496 | 498 | panic at 182 |
| 276 | 177 | 177 | |
| 301 | (the limit: 280) | 24, panic at 302 | |

A cell is 6.38 and 6.39 MiB over the 250 cells from 26 to 276, and 6.32
over the hundred from 76 to 176 of the smaller machine. It is three huge
pages of the cell's RAM, 6 MiB, since `thp_anon=2M:always` makes a touch
a whole 2 MiB: the image with the start of `.bss`; the rest of `.bss`,
where the runtime's page tables are; and the last 2 MiB, with the stack,
the completion queue, the boot info and the ring. The slot's part of a
chunk is 0.14 MiB (a slot is 141,760 bytes: its entry 35,264, its 2,048
space windows 40,960, its thread's stack 65,536). The 0.25 MiB left is
the kernel's: the VM, the vCPU, the thread and the stage-2 tables. The
line back to no cell says 63 MiB are in use when `sv` has started: the
kernel, the initramfs and what `sv` has touched of its own.

So `SV_CELL_RAM` is 7 MiB, and `SV_RAM_OWN` is the two pools whole,
1,536 MiB, and 160 MiB: those 63, and `sv`'s static data, 95 MiB
(`llvm-size`), most of it the endpoints' queues, which the host backs as
they fill. The limit on the usual machine is (2,002 - 1,696) / 7 = 43
cells; the descriptors, 262,208 after `sv` raised its limit as PID 1,
would allow 131,072. With 1,280 MiB the memory gives none and the limit
is the eight of a line. With 512 MiB `sv` does not start, as before this
change: the kernel refuses the mapping of the Memory pool, which is
larger than the machine.

Most of the 6.4 MiB is the rounding to huge pages: the three regions a
waiting cell touched are a few hundred KiB between them. A cell's RAM on
4 KiB pages would cost a tenth; that is another change, with the nested
faults it brings back (docs/measurements/m2-step-8-huge-pages.md).

## Past the machine's memory

Nothing refuses. `cells=1000` on 2,048 MiB: 302 starts, then

```
init invoked oom-killer: gfp_mask=0x440dc0(GFP_KERNEL_ACCOUNT|__GFP_ZERO|__GFP_COMP), order=0
Out of memory and no killable processes...
Kernel panic - not syncing: System is deadlocked on memory
```

and `vzrun` gives up after 120 s ("the guest is still running"). The same
at 182 starts with `cells=5000` on 1,280 MiB, and at 301 starts on
2,048 MiB with no limit at all, the table in chunks before the limit was
written. Linux grants a mapping it cannot back (the default overcommit),
and `sv` is the one process, which the kernel cannot kill. No start
returned an error in any of the three: the host's refusals that `sv`
counts (`SYS_E_FULL`, docs/m6.md 5) are of descriptors, threads and
address space, not of memory. That is why the pools are counted whole in
the limit: with them empty the machine holds 300 cells, and a limit near
that would leave a commit or a `MEM_CREATE` to find the memory gone.

## A start, and a burst of ends

`apps/cells` times a leaf's spawn from the SPAWN to the leaf's byte, and
the burst from the root's drop of its Cell handles to the close of a
Channel every cell of the tree holds an end of.

| Run | Cells beside the root | A spawn at the 10th cell, the 100th, the last, us | The burst, ms | `sv`'s lines |
|---|---|---|---|---|
| the limit as it comes | 42 | 2,945 / none / 2,872 | 8 | 1 start refused for the limit |
| `cells=20` | 19 | 2,913 / none / 3,386 | 3 | 1 refused |
| `cells=280`, two boots | 279 | 2,899 / 2,905 / 3,014 and 2,934 / 3,203 / 2,947 | 59 and 60 | 1 refused |
| `first=1`, under init, two boots | 41 | 2,963 / none / 2,937 and 2,935 / none / 2,954 | 8 and 8 | 1 exit owed to init and 9, 0 never told |
| `cells=250 first=1`, two boots | 248 | 2,977 / 2,939 / 3,020 and 2,910 / 3,024 / 2,887 | 53 and 50 | 217 owed and 217, 185 at once and 200, 0 never told |

A start is 3 ms beside 10 cells and beside 280: the walk for the lowest
free slot does not show. An end is 0.2 ms with its line on the console,
279 of them in 60 ms. Under init the burst is more ends than init's boot
queue of 16 and its completion queue hold: 217 of 249 EXITEDs waited in
their slots, up to 200 at once, and every one reached init, the root's
last.

## The walks over the slots

Measured once, by code that is not in the tree: at the end of a run of
200 cells `sv` walked the slots in use, reading a state and a window
count from each, eight times with 96 MiB written before each to empty
the caches, then a thousand times running.

| Slots | A walk with nothing cached, ns | A slot | A walk cached, ns | A slot |
|---|---|---|---|---|
| 65 | 1,760 | 27 | 28 | 0.4 |
| 100 | 3,708 | 37 | 48 | 0.5 |
| 200 | 2,880 | 14 | 105 | 0.5 |

Between 15 and 40 ns a slot cold, the entries being 142 KiB apart and
the loads independent; half a nanosecond warm. At 15 ns: 7 us for 500
slots, 75 us for 5,000, 2 ms for every index there is. That is what is
left in a cell's end (`cells_count_check`), a start (`free_slot`), a
flush (`flush_took`, `flush_ended`) and, twice and with a slot's first
windows, a commit (sv/space.c, `commit_close` and `revision_notify`).

What this change took out was not measured, and is said from the sizes:
a cell's end read every capability slot of every cell, 8 KiB a cell,
4 MiB with 500; a commit read every space window of every cell twice,
41 KiB a cell, 20 MiB a pass with 500. The first is now a walk of the
object table, 1,024 entries whatever the cells; the second stops at the
windows a cell maps.

## Main's `sv` against this one

Every cell that `sv` finds by its index is now one load further away, the
directory's pointer. One checkout and one set of app images, booted by
hand turn and turn about on an initramfs with either `sv`, three boots a
side. Before is the branch this one stands on, main at 737b874 with the
exits owed to init (9333c47).

| Measure | Before | After |
|---|---|---|
| `apps/hello`, sync, ns per round trip | 28,608 / 28,730 / 28,674 | 28,687 / 28,688 / 28,822 |
| `apps/hello`, batched, ns per op | 31 / 31 / 31 | 31 / 31 / 32 |
| `apps/hello`, exits | 1,001,035 | 1,001,035 |
| `apps/ping` with `apps/pong`, standing, ns per round trip | 110,721 / 102,777 / 120,804 | 104,428 / 100,894 / 104,385 |
| the same, batched: the send and the `WAIT` in one doorbell, handed off | 57,479 / 57,200 / 58,230 | 57,352 / 57,425 / 58,550 |
| the same, counted | 101,839 / 103,604 / 103,416 | 103,511 / 101,544 / 102,501 |
| ping and pong, `sv`'s line | 1001 taken, 1002, 1002 | 1002 taken on the three |
| `apps/churn`, a Memory object of 1 MiB made and dropped, ns | 66,461 / 65,354 / 65,990 | 65,403 / 65,158 / 67,016 |
| `apps/churn`, a Channel made and dropped, ns | 93,069 / 87,651 / 89,065 | 87,648 / 87,437 / 89,161 |
| `apps/churn`, the run with its 170 cells started and ended, ms | 2,208 / 2,111 / 2,189 | 2,140 / 2,115 / 2,203 |
| `apps/spawn`, a SPAWN to the child's first doorbell, us, two a boot | 5,034, 3,611 / 3,406, 3,425 / 3,614, 3,582 | 3,515, 3,511 / 3,490, 3,471 / 3,636, 3,647 |

Nothing moved: the two columns of every row overlap, and the counts are
the same to the exit. The one load more is not to be seen in 28.7 us of
a nested exit, nor in a round trip between two cells. A cell's end reads
the object table now where it read eight capability tables, and
`apps/churn`'s 170 ends take what they took.

## Since #110: a tree is one share

Everything above was measured on main at 737b874, where a spawned cell
had a share of the object table of its own slot's. Since #110 (62c8eb3)
a spawned cell is charged to its spawner's share, so one tree of
`apps/cells` stops at its root's 128 objects whatever the limit: 122
cells beside the root with `cells=250`, the SPAWN refused with
`SYS_E_FULL`, no start refused for the limit. The runs of 250 and 280
cells are three trees now, the image three times on the line. Run again
on this branch with main at 7124de4 merged in, one boot each, the load
average not read:

| Run | Cells at once | `sv`'s lines |
|---|---|---|
| the limit as it comes | 43 | 1 start refused for the limit |
| `cells=250 first=1`, one tree under init | 124 | 0 refused for the limit; 90 exits owed, 74 at once, 0 never told |
| `cells=250 first=3`, three trees under init | 250 | 2 refused; 223 owed, 117 at once, 0 never told |
| `cells=280`, three trees | 280 | 2 refused |

A spawn's time with three trees growing at once is not the table's row
above: 2 to 9 ms, three cells starting side by side.

## Not measured

- A commit beside hundreds of cells, directly: the walk's cost above is
  the estimate.
- An endpoint with many receiving cells
  (docs/measurements/cells-receiver-records.md, "Not measured"): no
  program here has more than one, and an offer still finds its place in
  the endpoint's list by a walk from its first record.
- More than 302 cells: the machine's memory ends there. Cells made by
  SPAWN are a Cell object each, so the object table's 1,024 entries would
  be next, before any index.
- A cell that uses its RAM: the limit counts cells that wait.
- A Raspberry Pi 5, where `sv` is not PID 1 and the descriptors' hard
  limit is what it gets.
