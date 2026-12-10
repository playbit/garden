# 2026-11-12, a cell's RAM on small pages: what a cell costs, what the small pages cost, and the alternatives

A waiting cell occupied 6.4 MiB, including three 2 MiB huge pages for a few
hundred KiB touched. Compared variants that skip zeroing `.bss` and use small
host pages at both ends of RAM after the first eight slots
(`CELL_RAM_SMALL_HEAD`). [Baseline](cells-table.md).

[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), `incognito=1`.
One day, four
sittings; the load average was 2.3 to 3.6 through the two comparisons of
builds and up to 6.8 through the prototypes, other sessions' VMs among
it. A before and an after were booted turn and turn about.

## What a cell costs

Three `apps/cells` trees, `cells=280`. Temporary instrumentation read the
kernel's `sysinfo(2).freeram` every 25th spawn. Per-cell cost is the decrease
between the 25th and 275th spawns divided by 250. All but the last variant used
a temporary switch and a second image set.

| A cell's RAM | `.bss` zeroed by the cell | A cell that waits, MiB |
|---|---|---|
| huge pages throughout, as it was | yes | 6.35 |
| huge pages throughout | no | 4.36 |
| small pages throughout | yes | 2.40 |
| small pages throughout | no | 0.53 |
| the first block and the last small, huge between | no | 0.62 |
| the first block small, huge after it | no | 2.51 |
| the first two blocks and the last small, huge between, every slot | no | 0.54 and 0.57 |
| the same from slot 8 on, what is built | no | 0.50 and 0.51; 0.55 over 900 cells of eight trees |
| what is built, the first eight spawns, into the slots below 8 | no | 4.0 |

Small pages alone leave 2.4 MiB: the runtime's `.bss` is 2.0 MiB, of
which 1.3 are translation tables it fills as a program maps things, and
the loop that zeroed it touched every page. Leaving `.bss` alone on huge
pages saves one huge page of three. The two together are 0.53: the
slot's part of `sv`'s table, 0.14, and 0.4 that is the kernel's for a
VM, a vCPU and a thread, and some forty pages of RAM.

The first block alone is not enough for the small end: `.bss` ends
17 KiB into the second, and the page pool begins there, so a cell that
takes one page for a data stack touched a huge page. A small program in
the app language, measured as the free memory before and after a line of
one and of seven of an image, a cell being a sixth of the difference:

| Image | As it was | Small throughout | First and last block small | First two and last small |
|---|---|---|---|---|
| `apps.tree` | 7.2 MiB | 1.3 | 4.0 | 1.2 |
| `apps.fetch` | 7.6 | 1.3 | 3.1 | 1.3 |
| `apps/memory` | 10.3 | 4.5 | 5.3 | 4.6 |

Those lines ran with every slot alike. As built, a line's images are in
the first eight slots, on huge pages, and cost what the first column
says less the `.bss` loop's part; the 1.2 is such a program in a slot
after them.

## How many cells

Capacity was measured with the original startup limit and with
[per-start admission](memory-room.md).

Alone, with `SV_CELL_RAM` at 1 MiB in that limit: (2,002 - 1,696) / 1 =
306 cells where it was 43. Three trees of `apps/cells` reached it, 306
at once, 2 starts refused for the limit, 1,775 MiB free at the 300th
spawn. Eight trees with `cells=1000` stopped at 958 to 967 cells, where
each tree's share of the object table ends it, with 1,373 to 1,410 MiB
free: no panic, where there was one at 302 cells.

Merged, there is no such limit, and `SV_CELL_RAM` is what a start asks
the memory for: 1 MiB in a slot from the eighth on, 0.55 for a cell that
waits and 1.2 for a small program that ran, with half a megabyte of
image in it; and 7 MiB as before in the first eight slots
(`SV_CELL_RAM_HUGE`), two or three huge pages. One boot each:

| Run | Cells at once | What `sv` said |
|---|---|---|
| at startup | | the machine's memory holds about 1,792 more at 1 MiB a cell |
| `apps/cells`, three trees | 369 | each tree ended at its share; nothing refused for the memory |
| `apps/cells`, eight trees | 967 | the same |
| the same on a machine of 1,100 MiB, booted by hand | 971 | holds about 860 more; nothing refused |
| `apps/promise`, three trees, two boots | 243 and 245 | 3 times no room for a cell's start; the last asked for 1,024 KiB with 303,928 KiB available, 279,436 of them promised |
| `apps/swell`, four trees | 272 and the four roots | 67 to 69 cells a tree, the CELL_FORK after them refused for the memory; the roots 26 to 34 MiB into their 48, 120 MiB between them, at the kernel's panic |
| `apps/swell`, one tree | 127 | ended at its share; the root touched its 48 MiB and the run ended |

Temporary `room_now` instrumentation sampled eight trees every hundredth spawn
and at shutdown, two boots. From spawn 25 to 925 (900 cells), `MemAvailable`
fell 0.53 MiB per cell, matching `freeram`. Room started at 1,793 MiB, reached
1,247 and 1,239 MiB with about 930 cells live, and ended at 1,283 and 1,290
MiB. Exiting recovered 36 and 51 MiB. After subtracting the 27 MiB retained by
a 20-cell run, each of the 975 used slots retained about 0.5 MiB in its table,
thread and last VM. [Earlier measurements](memory-room.md) found 0.6 to 0.7 MiB
retained when a live cell cost 6.4 MiB. Batched kernel counters reported 0 or
248 KiB per exit, too coarse to measure individual frees.

Cells that wait no longer fill a machine `sv` starts on: a line holds
eight images, a tree 123 cells, and 984 of them are 0.55 GiB. So the
leaves of `apps/promise` and `apps/swell`, which are there to fill it,
take 6 MiB of their RAM each before they wait, a byte in each of three
blocks past the first 4 MiB: what a cell cost before, and the two tests
end as docs/measurements/memory-room.md has them, 245 cells where it has
250 and the same 120 MiB.

## What small pages cost, every slot on them

The build before against one with the two ends small in every slot,
three boots a side. A first touch of a 4 KiB page is a nested fault
again, 29 us, where 2 MiB were one.

| Measure | Before | Small ends in every slot |
|---|---|---|
| `apps/cells`, one tree: a leaf's spawn to its byte at the 10th cell, the 100th, the last, us | 2,996 / 3,037 / 3,081, 3,026 / 3,145 / 3,266, 3,050 / 3,218 / 3,124 | 1,849 / 1,800 / 1,947, 1,821 / 1,834 / 1,957, 1,819 / 1,803 / 1,891 |
| `apps/spawn`, a CELL_FORK to the child's first doorbell, us, two a boot | 3,624, 3,977 / 3,603, 3,594 / 3,479, 5,914 | 2,628, 2,244 / 2,275, 2,172 / 2,273, 2,263 |
| `apps/churn`, a spawn into the slot the last cell left, to its end, ms | 2.07 / 2.12 / 2.09 | 2.54 / 2.49 / 2.49 |
| `apps/stack`, 4,096 page-ins on RAM never touched, ns a page | 2,137 / 2,197 / 2,160; 8 or 9 pages over 10 us | 3,813 / 3,835 / 3,823; 256 or 257 over 10 us |
| `apps.grow`, 1 MiB of pushes on RAM never touched, ms | 1.31 / 1.41 / 1.38 | 8.15 / 8.06 / 8.03 |
| the same after a trim | 1.13 / 1.08 / 1.11 | 1.83 / 1.86 / 1.76 |
| the same with the pages mapped | 1.11 / 1.07 / 1.14 | 1.13 / 1.14 / 1.08 |
| `apps.cogrow`, on RAM never touched, ms | 1.40 / 1.43 / 1.37 | 7.97 / 8.07 / 8.12 |
| `apps/churn`, a Memory object of 1 MiB made and dropped, ns | 66,193 / 67,244 / 66,434 | 66,815 / 66,349 / 66,308 |
| `apps/hello`, sync, ns a round trip, two boots | 29,698 / 30,672 | 30,104 / 29,911 |
| `apps/hello`, batched, ns an op; exits | 33 / 33; 1,001,035 | 33 / 33; 1,001,035 |

- A start into a slot never used is faster, 1.8 ms where it was 3.0:
  some forty small faults cost less than three huge pages that the
  outer hypervisor has to back for the first time and a loop over
  2 MiB.
- A start into a slot used before is 0.4 ms slower: there the huge
  pages were memory the outer hypervisor had backed already.
- A megabyte of data stack touched for the first time is 7.5 to 8 ms
  where it was 1.4, in the 2 MiB or so of the pool below RAM's 4 MiB.
  `apps/stack`'s 16 MiB are 15.7 ms where they were 8.9: its first
  megabyte on small pages, the rest on huge. With small pages
  throughout they were 119 ms, 29,009 to 29,639 ns a page.
- With `.bss` zeroed and small pages throughout, a spawn was 18 to
  24 ms, the loop's 512 faults.
- The ring, a Memory object and a Channel did not move.

## A write to a page first read

`apps.grow`'s fill after a trim, 1.8 ms where it was 1.1, is not the
page-ins. A throwaway program timed a read of one byte in each of 256
pages a cell had filled, 17 ticks, after one first touch of another
page:

| The first touch of another page | The 256 pages' next read |
|---|---|
| a read | 15 to 17 ticks |
| a write | 15 ticks |
| a write to a page read before; a read and then a write; the first page of another data stack | 15,371 to 15,891 ticks: 640 to 662 us, 2.5 us a page |
| the same, the 256 pages on a huge page | 5,145 to 5,573 ticks: 0.85 us for 4 KiB |

Reading untouched memory maps a read-only zero page. The first write replaces
it and invalidates its stage-2 entry. Afterward, touching each previously used
page again cost 2.5 us, suggesting the outer hypervisor invalidated the cell's
whole stage-2 mapping. That inference comes from timings. A stack page-in can
trigger it when the walker reads the level-2 table in `.bss` before the handler
writes there. The earlier huge-page build wrote all of `.bss` at startup.

## Why the first eight slots keep huge pages

A desktop offscreen, `garden boot` with the compositor and the gateway,
and `garden load` of a client, which says when its first frame was shown
after the load. The number is in steps of the display's 16.7 ms and its
mean moves by 8 ms from boot to boot of one build; six loads of
`apps/rects` and three of `apps.clicker` a boot, two or three boots.

| Build | `apps/rects`, ms | `apps.clicker`, ms |
|---|---|---|
| before | 26 to 43, a boot's mean 32.8 and 33.6 | 10.2 to 14.0 |
| huge throughout, `.bss` not zeroed | 23 to 39, 31 to 32 mostly | 9.4 to 13.7 |
| small ends in every slot | 38 to 66 | 13.5 to 32.2 |
| small throughout | 40 to 69 | 14.2 to 24.5 |
| small ends in every slot, `.bss` zeroed | 44 to 57 | 22.3 to 39.0 |
| what is built, the client in slot 2 | 29 to 47, a boot's mean 32.6, 31.8 and 40.4 | 9.9 to 12.0 |
| what is built, the client in slot 8 beside five other clients | 38 to 59, a boot's mean 42.0, 41.6 and 58.5 | 14.3 to 24.9, mean 17.8 |
| before, the same eighth slot and five clients | 46 to 51, a boot's mean 48.3 and 49.2 | 15.0 to 16.5, mean 15.9 |

Small pages in every slot delayed first frame by 10 to 25 ms as the compositor,
gateway, init and client faulted pages. Skipping `.bss` zeroing had no
measurable effect here. The first eight slots retain the host page policy and
are allocated first. `apps.clicker` in a later slot paid about 2 ms for its own
faults. The spread for `apps/rects` obscured the difference.

The build before against what is built, three boots a side, the tests in
a line's slots but `apps/cells`' leaves:

| Measure | Before | After |
|---|---|---|
| `apps/cells`, a leaf's spawn at the 10th cell, the 100th, the last, us | 3,064 / 3,087 / 3,120, 3,090 / 3,406 / 3,099, 2,913 / 2,990 / 3,206 | 1,824 / 1,939 / 1,953, 1,847 / 1,882 / 1,906, 1,768 / 1,885 / 1,915 |
| the tree's end, 120 cells, ms | 23 / 23 / 23 | 25 / 24 / 24 |
| `apps/spawn`, us, two a boot | 3,635, 3,645 / 3,552, 3,587 / 3,414, 3,482 | 3,219, 2,110 / 3,641, 2,112 / 3,713, 2,436 |
| `apps/churn`, a spawn into the slot the last cell left, to its end, ms | 2.09 / 2.06 / 2.26 | 1.38 / 1.41 / 1.45 |
| `apps/stack`, on RAM never touched, ns a page | 2,273 / 2,190 / 2,177 | 2,217 / 2,161 / 2,173 |
| `apps.grow` on RAM never touched, after a trim, ms | 1.47, 1.26 / 1.36, 1.16 / 1.42, 1.14 | 1.31, 1.10 / 1.37, 1.09 / 1.34, 1.08 |
| `apps/churn`, a Memory object of 1 MiB; a Channel, ns | 67,344; 89,888 / 66,529; 88,822 / 73,150; 102,939 | 66,582; 88,629 / 66,987; 89,387 / 68,565; 92,457 |
| `apps/hello`, one boot, the load average 4.2 | | 29,216 ns; 31 ns; 1,001,035 exits |

In a line's slot a start into a slot used before is 1.4 ms where it was
2.1: two huge pages where there were three, and no loop.

## 16 KiB

The following alternatives were evaluated separately from the shipped layout.

- **Multi-size huge pages.** `thp_anon=16K:always` backs anonymous
  memory with 16 KiB folios (Documentation/admin-guide/mm/transhuge.rst,
  "Boot parameters"). KVM on arm64 maps a huge page at stage 2 only at
  the size of a PMD: `transparent_hugepage_adjust` in
  arch/arm64/kvm/mmu.c says "Only PMD_SIZE THPs are currently
  supported", and `kvm_s2_resolve_vma_size` takes a contiguous-PTE size
  down to a page. So a 16 KiB folio is four faults. Run, `.bss` not
  zeroed: a cell that waits 0.54 MiB with 16 KiB and 0.82 with 64 KiB;
  `apps/stack` 27,205 and 26,752 ns a page, every page over 10 us, where
  4 KiB pages are 29,000; `apps.grow`'s megabyte 7.96 and 7.84 ms. A
  fault in the kernel saved for every four, a tenth of the time, and
  nothing of the nested ones.
- **`KVM_PRE_FAULT_MEMORY`**, which would map a range without a fault
  each: x86 and s390 select it (`KVM_GENERIC_PRE_FAULT_MEMORY`), arm64
  does not in 7.3.3.
- **A kernel with 16 KiB pages**, built for this from the same sources
  with `CONFIG_ARM64_16K_PAGES`, no huge pages, `.bss` not zeroed: a
  cell that waits is 1.31 MiB, the kernel's own part larger with its
  pages; `apps/spawn` 1,866 and 1,741 us; `apps/stack` 8,474 ns a page,
  a fault at 33 us for 16 KiB; `apps.grow`'s megabyte 3.27 ms. A third
  of the 4 KiB pages' time for a first touch, and 2.4 times their
  memory for a cell that waits. And it is the kernel that page-maps
  every space window, fills five times slower
  (docs/measurements/16k-pages.md), which is why it was not taken
  before. It is the Pi's kernel, where a fault is not nested.

## A layout that keeps huge pages

An unbuilt layout would put the native stack, completion queue, boot info and
ring beside the image in `cell/sys.h`. With `.bss` untouched, two huge pages
cost 4.4 MiB. Moving the last block's contents projects one 2.0 MiB page plus
0.4 MiB overhead (2.4 MiB total), consistent with 2.5 MiB measured for a small
first block and one huge page. That is four and a half times the small-page
cost and one start fault instead of two. Using a data stack would still touch a
second block unless its pool also moved.

## Not measured

- A cell that uses its RAM in a slot after the eighth, but for
  `apps/cells`' leaves, the client in slot 8 and the programs run when
  every slot had small ends.
- The compositor's frame times beside a cell that takes the fault of
  "A write to a page first read": its own RAM is on huge pages, where
  that fault was 0.85 us for 4 KiB.
- More than 967 cells: a line's eight trees end there. A slot from the
  eighth on is five mappings to the kernel now where a slot was one, its
  vCPU's exit record: the two small ends of its RAM, the blocks between,
  the mapping's slack and that record. Counted by the change's review as
  the lines of `/proc/self/maps` at the end of a run: 176 with 40 cells,
  577 with 120, 1,510 with 306. So the kernel's limit of 65,530 mappings
  a process (`vm.max_map_count`) would be reached at some 13,000 slots,
  where it was 65,000; no machine here has the 15 GiB for that many, and
  nothing in `sv` counts it: the start past it is one the host
  refuses.
- A Raspberry Pi 5: a fault there is not nested, and the kernel's pages
  are 16 KiB.
- Two instances that make cells at the same moment: the Mac's
  hypervisor ends one of them, "Internal Virtualization error", at 48
  to 60 cells made; three tries of three with main's `sv` as well.
  Runs it ended were run again. Its mechanism is not known.
