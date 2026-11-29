# 2026-11-27, transparent huge pages off: tests/hello, sv's memory, and what the kernel counts on a huge page

The kernel's policy went from always with `thp_anon=2M:always` on the
line to never with no word, and `sv`'s five `MADV_NOHUGEPAGE` calls went
with it. The GPU ring still asks for its three huge pages by name
(`MADV_COLLAPSE`). This entry has `tests/hello` before and after, the
runs that looked for where a difference might come from, what the
kernel counts on a huge page in each, and what a cell costs in the first
nine slots now that every slot is counted alike.

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages. The Garden guest
ran Linux 7.3.3 with 4 KiB pages, four CPUs and 2,048 MiB under
Virtualization.framework, EL0 cells, nesting disabled, every boot with
`incognito=1`. Before is main at 77130978 with its kernel, its `sv` and
its line; after is this change's. The two were built in one checkout and
kept as two sets of kernel, initramfs and runner, booted by hand with
one `hello.bin`. One sitting, 200 boots of `tests/hello`. No other VM
ran on the Mac. Its load average was 1.3 to 2.6 through the first seven
runs below and up to 4.3 through the last, and macOS's own daemons took
a core in bursts throughout (`signpost_reporter`, `spotlightknowledged`,
`photolibraryd`).

## tests/hello

The synchronous round trip, µs, by run, in the order they were made.
"word" is this change's kernel and `sv` with `thp_anon=2M:always` put
back on the line, which turns anonymous huge pages on again whatever the
kernel's default.

| Run | Arms: boots each, median, mean | The second less the first, by pair |
|---|---|---|
| 1. before and after, turn and turn about, before first | 6: before 22.158, 22.148; after 22.446, 22.422 | median +0.172, 6 of 6 above zero |
| 2. the same, after first | 6: before 22.130, 22.090; after 22.158, 22.373 | median +0.039, 3 above and 3 below |
| 3. four arms in rotation, each kit by its own runner | 6: before 22.022, 22.038; after 22.358, 22.442; word 22.984, 22.765; and an `sv` that collapses its table of slots into huge pages, 22.216, 22.321 | |
| 4. kernel by `sv`, one runner, the word in all four | 6: old and old 22.177, 22.268; old kernel, new `sv` 22.019, 21.982; new kernel, old `sv` 22.099, 22.299; new and new 22.120, 22.148 | |
| 5. after, by each kit's runner | 8: main's runner 22.080, 22.246; this change's 22.023, 22.092 | median -0.122, 2 above and 6 below |
| 6. before and after, the order of each pair by a coin, one runner | 16: before 21.705, 21.780; after 21.802, 21.979 | median +0.118, 13 above and 3 below |
| 7. after and word, by a coin, one runner | 16: word 21.719, 21.873; after 21.711, 21.907 | median +0.005, 8 above and 8 below |
| 8. before, word and after, an order drawn each round, one runner | 16: before 22.587, 22.505; word 22.512, 22.519; after 22.473, 22.360 | after less before: median +0.052, 8 above and 8 below |

Every boot of the sitting, by what it ran:

| | before | after |
|---|---|---|
| boots | 56 | 82 |
| a synchronous round trip, µs: median, mean, range | 22.121, 22.140, 21.499 to 24.067 | 22.044, 22.172, 21.503 to 23.367 |
| a batched op, ns: median, mean, range | 26, 26.6, 24 to 35 | 26, 26.5, 25 to 30 |

- **About a tenth of a microsecond slower in the pairs, cause not
  found.** Where before and after were booted as pairs, the change read
  slower in 30 of 44: runs 1, 2 and 6 by 0.04 to 0.17 µs at the median,
  22 of 28 pairs, and run 8, on a busier Mac, by 0.05 with as many pairs
  below zero as above. That is half a percent of the round trip. Run 3
  is left out of that count. Its rounds have both too, 5 of 6 slower and
  by 0.55 µs at the median, which makes 35 of 50 with it. But its
  rotation turned a step each round, so that main booted first in round
  1 and last in round 2, and the six boots between, the other three arms
  twice, were all slow ones of the third point below: the two rounds
  with the largest differences are those. The
  table of every boot is no before and after: 32 of its boots after, runs
  5 and 7, had no boot of main beside them.
- **Nothing that was taken apart carries one.** The two kernel images
  differ in 54 bytes, the build's date and the policy's flag. The
  instructions of `sv`'s serving loop (`cell_thread`, `serve`,
  `dispatch`) are the same in both, moved by 380 bytes. Old and new
  kernel and `sv` read alike with the word on (run 4), the two runners
  read alike (run 5), and the word alone, on this change's binaries,
  moved nothing (run 7). So the tenth of a microsecond is not `sv`'s own
  memory on small pages, and no one of the four carries it alone.
- **A boot's number is mostly the host's.** About a boot in four reads
  0.4 to 1 µs above the rest in every arm (11 of 56 before, 20 of 82
  after, past 22.5 µs), and they come in clusters: six boots in a row in
  run 3, while main's turn fell on either side. With eight `hello` on
  the line at once, one boot each, a round trip is 7.0 to 7.7 µs before
  and 7.1 to 8.3 after, and a batched op 9 to 42 ns. The single cell's
  other 15 µs I take to be the wake of an idle CPU through the Mac,
  which the Mac's other work would move; that was not measured apart.
- Run 3's arm that asked for the table of slots on huge pages was built
  from temporary code and is not in the tree.

## What is on a huge page

`/proc/meminfo` at the end of a run, printed by temporary code in
`sv_exit` that is not in the tree, one boot each. The cells have ended
by then and their pages gone back, so what is counted is `sv`'s own and
the ring.

| A run of | kB | before | after |
|---|---|---|---|
| `tests/hello` | `AnonHugePages` | 28,672 | 0 |
| | `ShmemHugePages` | 0 | 0 |
| | `AnonPages` | 28,908 | 7,544 |
| | `MemFree` | 1,962,420 | 2,002,884 |
| | `MemAvailable` | 1,929,176 | 1,993,680 |
| `tests/gpuring`, `gpu=0` | `AnonHugePages` | 32,768 | 0 |
| | `ShmemHugePages` | 6,144 | 6,144 |
| | `AnonPages` | 33,476 | 8,432 |
| | `MemAvailable` | 1,889,864 | 1,941,308 |

- The ring is three huge pages under either policy: `MADV_COLLAPSE`
  asks none (mm/shmem.c, `shmem_huge_global_enabled`, the forced case).
- No other shmem was on a huge page before either: a cell's RAM, the
  Memory objects and the block pool are a memfd, and the kernel's policy
  for its internal shmem mount was never in both builds
  (`CONFIG_TRANSPARENT_HUGEPAGE_SHMEM_HUGE_NEVER`, the default).
- What the old policy reached was `sv`'s own anonymous memory, 14 huge
  pages for a run of one cell: by the code, its table of slots, the
  block pool's records and its static data, each taken 2 MiB at a touch.
  On small pages that is 21 MiB less, and
  the machine has 40 MiB more free at the end of the run. The other 19
  were not found: the page cache, shmem and the slab read alike.
- **The kernel's reserve is smaller too**, which is 23 of the 63 MiB
  that `MemAvailable` gained. `MemFree` less `MemAvailable`, which is the zones'
  high watermark but for half a megabyte of cache and slab, is 33,244 kB
  before and 9,204 after. With a huge-page
  policy on, the kernel raises its least free memory to eleven
  pageblocks, 22 MiB (mm/khugepaged.c,
  `set_recommended_min_free_kbytes`); with none it is what the machine's
  size gives, 5.6 MiB at 2 GiB (mm/page_alloc.c,
  `calculate_min_free_kbytes`). So between `sv`'s refusal and the
  kernel's own floor there were 32 MiB kept and 11 of the kernel's, and
  there are 32 and some 4 now (sv/room.c, `ROOM_KEPT`). No run here came
  near it; the 32 were not sized again.
- `sv`'s line at startup says the memory holds 1,768 to 1,776 more
  cells, six boots, where main's says 1,748 or 1,749, and a slot's share
  is 220 to 222 MiB for 218.

## A cell in the first nine slots

A start into slots 0 to 8, a line's eight and init's, was counted as
7 MiB, from when their RAM was on huge pages throughout
(docs/measurements/cell-ram-small-pages.md, 4.0 MiB for a cell that
waits). One tree of `tests/cells` on this change, one boot, with
`MemAvailable` printed before each spawn by temporary code: the seven
leaves spawned into slots 2 to 8 took 832 kB together, where seven on
huge pages took 28 MiB, and the 92 in slots 9 to 100 took 193 kB each on
average. `MemAvailable` moves in steps of some 250 kB, so seven cells
say that those slots are no dearer than the others and not what a cell
costs. Nor do the 193 kB say it against an older figure: the 442 to
496 KiB of docs/measurements/cap-table-growth.md are of 200 cells under
nested KVM, each with a VM and a vCPU, and a cell that waits has not
been measured that way as a task.

## Not measured

The Raspberry Pi 5. A desktop in a window: the compositor's frame times
were not compared. The store's timings, which run through the same
shmem pages before and after. What a first-eight-slot cell cost on main:
the kernel's rule above is what says it was the same.
