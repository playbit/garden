# 2026-11-12, the machine's memory asked at each start: what the kernel says, what the questions cost, what the machine holds, what `sv` keeps free, and what is not refused

`sv` decided at startup how many cells the machine may hold, 43 on
2,048 MiB, the two pools counted whole (docs/measurements/cells-table.md).
Now it asks the kernel what memory is available at each start, each
`MEM_CREATE` and each unit the block pool takes, and refuses with
`SYS_E_FULL` what the machine does not hold then (sv/room.h; docs/m6.md 5,
"How many cells"). This entry has what that rests on: which of the
kernel's numbers says what is left, what asking costs, how many cells a
machine holds now, what the 32 MiB that `sv` keeps free are made of, where
a run ends when cells touch memory no start was counted as, and the old
`sv` against the new on the paths that changed.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, nested under
Virtualization.framework, 2,048 MiB where nothing else is said; every
boot with `incognito=1`. One sitting, other sessions' VMs on the Mac
throughout: the load average was 2.5 to 6.5. Before is main at ac9b927
(built at c0d7d33, the same but for two comments), after is this change; where the two are compared they were booted by
hand turn and turn about, one checkout's app images on an initramfs
with either `sv`.

## What the kernel says is left

For this measurement `sv` printed /proc/meminfo and sysinfo(2) at every
25th spawn of three trees of `apps/cells` with `cells=1000`, and at every
spawn from the 270th, lines that are not in the tree. The kernel counts
2,002 MiB (`MemTotal` 2,050,232 kB).

| Cells live | `MemFree`, which is sysinfo's `freeram`, kB | `MemAvailable`, kB |
|---|---|---|
| 0, `sv` started | 1,997,804 | 1,964,276 |
| 103 | 1,318,768 | 1,285,304 |
| 203 | 669,352 | 635,888 |
| 299 | 38,144 | 4,684 |
| 300 | 34,048 | 588 |
| 301 | 29,952 | 0 |
| 303 | 26,096 | 0 |
| the panic, in the 304th start | 21,748 | |

The zone's watermarks, from the panic's own report: min 22,528 kB, low
28,160, high 33,792. `MemAvailable` is `MemFree` less 33.5 MiB all the
way: the high watermark, which is the kernel's reserve
(`totalreserve_pages`), with half of the 0.5 MiB of page cache added
back (mm/show_mem.c, `si_mem_available`; Documentation/filesystems/proc.rst,
"MemAvailable"). It is 0 while 34 MiB are still free, and the kernel gives
up ("Out of memory and no killable processes") where the free pages reach
the min watermark, 11 MiB further down. So `MemAvailable` is the number
to refuse by: it is 0 before the machine is out, and `freeram` never is.

What can be reclaimed in this image is little, and `MemAvailable` counts
it where `freeram` does not. There is no swap, so no anonymous page comes
back: a cell's RAM, the pools and `sv`'s data are the machine's until
`sv` gives them up. The initramfs is 9 MiB that cannot be evicted
(`Unevictable` 8,996 kB). The page cache of the share was 0.5 MiB after
three images were read from it, and the store's device's 0.5 MiB
(`Buffers` 548 kB), the slab 6 to 20 MiB with none of it reclaimable
(`SReclaimable` 0). A run that reads and writes the store grows the
device's cache, which the kernel drops when memory is asked for:
`freeram` would count it as taken.

## What the questions cost

Timed inside `sv`, 1,000 calls each where a call is under 10 us, by code
that is not in the tree.

| Question | ns |
|---|---|
| sysinfo(2) | 1,056 to 1,087 |
| the first 128 bytes of /proc/meminfo, one `pread` | 528 to 535 |
| the whole of it, 4 KiB | 541 to 553 |
| /proc/self/pagemap for one 2 MiB block, 512 entries, and their sum | 1,155 |
| mincore(2) of the same block, and the sum | 123 to 241 |
| pagemap for `sv`'s static data, 95 MiB | 60,792 |
| `room_has` as a start asks it, the answer yes, no object in the Memory pool | 654 to 749 |
| what a start adds to that for the heap (`space_boot_fresh`) when a unit holds each of its blocks, as at a SPAWN | 49 to 75 |
| the same for each block of the heap that no unit holds: one more pagemap question, by the row above and not timed | about 1,200 |
| `sv`'s own mappings counted again, which a `room_has` does before it says no | 60,041 to 65,875 |
| a `room_has` that says no, in a run | 63,416 to 72,500 |

`MemAvailable` costs half of what sysinfo does. A start's question is
0.7 us of its 3 ms, and each block of the Memory pool that holds an
object adds 1.2 us. `sv`'s own mappings are counted again only where the
answer would be no, since their pages only come and never go: a refusal
costs 65 us.

mincore is five to nine times cheaper than pagemap and is not used,
because it answers another question. One read of a byte in an untouched
2 MiB block, by `sv` itself:

| The block | mincore: in memory, KiB | pagemap: present and exclusive, KiB |
|---|---|---|
| untouched | 0 | 0 |
| after one read | 2,048 | 0 |
| after one write | 2,048 | 2,048 |

A read of memory never written maps the kernel's zero page, a huge one
under `thp_anon=2M:always`: present, shared, and no memory of the
machine's until the first write. mincore would have `sv` take a block it
only read for backed. A cell's read through stage 2 does take a page of
its own: the 4 MiB objects `apps/churn` reads and never writes were
present and exclusive at their end.

For scale: the host backs a 2 MiB block in 0.55 ms here (64 MiB touched
page by page took 17.7 ms), which is why `sv` counts what it promises
and does not touch it in place of counting: a `MEM_CREATE` of 64 MiB
would hold `sv`'s lock for 18 ms.

## What the machine holds

`apps/cells`, a tree of cells that wait, the image several times on the
line since one tree stops at its share of the object table, 122 cells;
no `cells=`. `apps/promise` is the same with 64 MiB of Memory objects
made by each root first and touched after the refusal. Three boots each.

| Run | Before | After: cells at once | `sv`'s line of the last refusal: available, of it promised, KiB |
|---|---|---|---|
| three trees | 43 by the limit; with `cells=1000` the panic in the 302nd to 304th start | 280 / 280 / 280 | 128,316 to 130,836, and 91,020 to 93,068 |
| eight trees | | 282 / 281 / 281 | 121,208 to 124,456, and 88,972 |
| three trees of `apps/promise` | with `cells=280` the panic, as the roots write their objects | 250 / 248 / 250, every page of the 192 MiB written and read back | 302,908 to 316,928, and 269,196 to 277,388 |
| three trees, the machine 1,280 MiB | 8, a line's: the limit's sum gave 0 | 162 | 131,464, and 93,068 |

Every run ended with every cell ended and `sv: all cells exited`. The
line at startup says "about 256 more at 7 MiB a cell" on 2,048 MiB and
"about 148" on 1,280: a cell that waits takes 6.4, so more fit than the
line says.

Of the 125 to 128 MiB that are available where the last start is
refused, 87 to 91 are `sv`'s own promise, its static data and the memory display's
two buffers that nothing has touched, and 32 are what it keeps free.
The promise of the static data is mostly the endpoints' queues, 64 MiB,
of which a run touches what its Channels use.

What an ended cell leaves: after a run of 282 or 283 cells that all
ended, 1,703 to 1,745 MiB were available where 1,905 were at the start,
0.6 to 0.7 MiB a cell: its slot's part of the table, its thread and its
last VM, which goes at the slot's next start. Its RAM is not among it
since this change: before, the pages stayed with the slot.

The block pool, `apps/pressure` (a space three fifths of the pool, then
a shadow for each of its blocks) on a machine of 1,100 MiB, the smallest
that maps the pool: before, the kernel's panic; after, `pressure: ok`
with 195 units not taken (`sv: memory: 195 times no room for a unit of
the block pool`), each a shadow done without, the commit hashing those
blocks whole. On 768 and 1,024 MiB `sv` does not start, before or
after: the kernel refuses the block pool's mapping.

## What `sv` keeps free

32 MiB, for what a check cannot see: memory cells take after a check
has passed. Three parts were measured.

Starts in flight. A start is granted when the room is there, and its
cell touches its pages a moment later. For this `sv` kept the lowest
`MemAvailable` it read at any check or any cell's end, a line that is
not in the tree. With three trees the lowest was the reading of the
refused start itself: nothing went below what the checks allow. With
eight trees starting side by side it was 1.9 and 3.2 MiB below, two
boots.

A start that takes more than it is counted as. A cell of `apps/swell`
is laid out over four huge pages, its 48 MiB of `.noinit` between the
image and `.bss`: four trees of it stop at 210 to 214 cells where
`apps/cells` has 280, 8.5 MiB a cell against the 7 a start asks for.

Cells that touch more as they run. The resident part of each cell's
64 MiB at its end, by pagemap, a line that is not in the tree:

| Cell | Its RAM in memory at its end, MiB |
|---|---|
| `apps/hello`, `spawn`, `churn`'s 170, `hog`, `pressure`, `pages`, `board`, `bench`, `kvbench`, `rects`, `scenebench`, `slide`, `apps.grow` | 6 |
| `apps/kv`, `apps/init` | 8 |
| `apps/compositor`, with one client | 16 |
| `apps/stack` | 22 |

An image larger than 2 MiB is not among these parts: `sv` writes the
image into the RAM itself, so a start asks for its blocks. A cell with a
52 MiB image, an app made for this and not kept, asks for 59 MiB at its
start, and its tree stops at 29 cells with 32.6 MiB left beside the
promised. An independent review found the same tree leave 14.7 MiB less
than nothing there while a start asked for 7 MiB whatever its image.

Most cells are three huge pages. The compositor is 9 MiB over the 7 its
start was counted as, and `apps/stack`, the largest in the tree, 15.
With the 3.2 in flight and 1.5 for a start like `apps/swell`'s that is
29 MiB, and 32 are kept.

Under the 32 the kernel has 11 MiB of its own on this machine, the
distance from `MemAvailable` 0 to the panic ("What the kernel says is
left").

## Past what is kept: `apps/swell`

Nothing refuses a cell's touch of its own RAM. Four trees of
`apps/swell` fill the machine until their SPAWNs are refused; then each
root writes to 48 MiB of its RAM that no start was counted as, 2 MiB at
a time, saying how far it is. The run ends in the kernel's panic, and
the lines before it say how much the four had touched.

| Kept free | Cells at the refusals | Touched by the four roots before the panic, MiB |
|---|---|---|
| 32 MiB, as in the tree | 210 | 120 |
| 0, by a word that is not in the tree | 214 | 92 |

The 32 MiB bought 28 MiB of touching. That the run came as far as 120
is `sv`'s own promise: its static data and display buffers stayed
untouched through the run, some 90 MiB that were held back for them and
that the roots took. Had `sv` used its own, the roots would have had the 32
and the kernel's 11. One root alone, in a tree that stops at its share
with the machine half empty, touches its 48 MiB and the run ends well.

So the hole is as large as before in kind: cells that together touch
more than is left end the run. What changed is how much is left when
they start to, which was nothing at 302 cells and is what `sv` keeps
free and has promised itself now.

## The old `sv` against the new

Three boots a side, turn and turn about. Each number is a boot's.

| Measure | Before | After |
|---|---|---|
| `apps/hello`, sync, ns per round trip | 28,988 / 29,102 / 29,283 | 29,494 / 31,083 / 29,072 |
| the same in an earlier sitting, the build that asked mincore | 29,069 / 29,223 / 28,848 | 29,061 / 29,165 / 29,110 |
| `apps/hello`, batched, ns per op | 32 / 31 / 32 | 31 / 34 / 31 |
| `apps/hello`, exits | 1,001,035 | 1,001,035 |
| `apps/ping` with `apps/pong`, standing, ns per round trip | 104,504 / 119,576 / 109,367 | 103,846 / 108,321 / 109,922 |
| the same, batched | 57,595 / 60,854 / 58,260 | 57,724 / 58,332 / 58,365 |
| `apps/spawn`, a SPAWN to the child's first doorbell, us, two a boot | 3,640, 3,446 / 3,554, 3,486 / 3,710, 3,583 | 5,015, 3,498 / 4,699, 4,575 / 3,623, 3,661 |
| `apps/churn`, a Memory object of 1 MiB made and dropped, ns | 65,855 / 65,369 / 68,940 | 65,886 / 71,791 / 66,501 |
| `apps/churn`, a Channel made and dropped, ns | 88,101 / 87,582 / 91,757 | 88,727 / 97,617 / 88,646 |
| `apps/churn`, the run with its 170 cells started and ended, ms | 2,157 / 2,153 / 2,209 | 2,111 / 2,380 / 2,146 |
| `apps/pages`, a commit of one page, of a thousand, us | 1,321 / 1,828 / 1,982 | 1,588 / 1,083 / 750 |
| `apps/board`, the cell's wall time, ms, six boots | 144 to 173, median 149.5 | 142 to 159, median 149 |
| `apps/cells`, one tree: a leaf's spawn at the 10th cell and the 100th, us | 3,080, 2,892 / 3,158, 2,917 / 3,092, 3,122 | 3,129, 2,984 / 2,969, 3,089 / 3,124, 3,362 |
| the same at the tree's last cell, its 122nd | 3,114 / 2,946 / 3,233 | 35,616 / 29,628 / 30,181 |
| `apps/cells`, one tree: the burst of 122 ends, ms | 28 / 25 / 28 | 52 / 57 / 81 |

The ring's path is not touched and `apps/hello` says so: the exits are
the same to the exit, and the round trip is within what the Mac's load
moves it by (the second "after" boot of the later sitting had another
session's VM beside it: its batched number moved with it). A start, a
Memory object, a Channel and a commit cost what they did. The second
start of `apps/spawn` is into a slot a cell left, whose pages went at
the end now and at that start before: the same.

Two rows moved.

A cell's end takes 0.2 to 0.4 ms more, 0.43 to 0.66 ms where it was 0.20
to 0.23: the madvise that gives its RAM back, which takes the VM's stage-2
entries with it. A slot that is started again paid that at the start
before, so `apps/churn`, which ends 170 cells and starts 150 into slots
they left, takes what it took. A burst of ends that nothing follows is
what got slower.

The tree's last spawn takes 30 ms, and the memory's question is 4 us of
it. The time is in the VM's making, and it is there for the cells of
index 26, 58, 122 and 250 of a run, and was before this change a cell
later: the cells whose vCPU's descriptor is number 64, 128, 256 and 512, where the kernel grows the process's descriptor table
and, the process having threads, waits for an RCU grace period first
(fs/file.c, `expand_fdtable`). 15 to 33 ms each time, timed inside `sv`
by code that is not in the tree. This change opens two descriptors more
at startup, /proc/meminfo and /proc/self/pagemap, which moved the third
of those onto the tree's 122nd cell, the last, one of the three cells
`apps/cells` times; before, it fell on the cell of index 123, which one
tree does not come to. It holds `sv`'s lock while it waits. Not cured here: a table
grown once at startup, while `sv` is one thread, would not wait.

## Not measured

- A desktop that runs for hours: what `sv`'s own promise is once its
  queues, ports and buffers have been used, and how often the 32 MiB
  are reached.
- A Memory pool with many objects: the question is 1.2 us for each
  block that holds one, 0.3 ms with all 256 held, by the sum and not by
  a run.
- A machine with a display in a window: the buffers are `sv`'s own
  mappings there too, 8 MiB at 1280x800 and 64 at a full screen, and
  are counted the same; no run with a window was made.
- A Raspberry Pi 5: 16 KiB pages, where a pagemap entry is a 16 KiB
  page and a block 128 of them, and `sv` is not PID 1.
- More than one machine size past 1,280 MiB.
