# 2026-11-15, data stacks of 2 GiB from 1 TiB (PR 203, step 1): the page-in, a stack's growth, tests/hello and the images' start blocks against main

A data stack was 1 GiB of address space at 4 GiB + 2k GiB, one level-1
entry of the cell's one level-1 table, with a guard of 1 GiB. With this
change it is 2 GiB at 1 TiB + 4k GiB, two entries of a level-1 table of
the stacks' own under level-0 entry 2, with a guard of 2 GiB, and each
stack has two level-2 tables in `.bss` where it had one (cell/sys.h,
`SYS_DATA_STACK_VA`; cell/mmu.S, `cell_l1_stack`). The handler's test
shifts by one bit more (cell/vectors.S). Nothing of `sv` changes. This
entry has what that costs the page-in and a stack's growth, which it
should not, the ring, which it does not touch, and what it does cost:
256 KiB more of `.bss` in every image, and 4,096 bytes more of the image
itself, the stacks' level-1 table. What the image's bytes cost a cell
that waits was measured for the PR whole, with the table of its second
step: docs/measurements/ram-end.md.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework; every boot with `incognito=1`. Main at 9acc220
and this change on it. Only the images differ, so one `sv` ran both:
main's images were copied aside before the change and booted from the
copy, turn and turn about with this change's. Five rounds of the stack
programs, then `tests/hello` six times each in two sittings, the second
strictly alternating. Other sessions' VMs ran on the Mac throughout: the
load average was 4.9 to 8.3. A range is over boots.

## The page-in and a stack's growth

`tests/stack`, `tests.grow`, `tests.cogrow` and `tests.pingpong`, five
boots of each build.

| | main | this change |
|---|---|---|
| one page-in, the fault alone, 4,096 pages (`tests/stack`) | 131 to 182 ns, median 159 | 141 to 180 ns, median 158 |
| the same on RAM never touched, the host's faults too | 2,399 to 2,717 ns a page | 2,433 to 2,443 ns a page |
| growing by 1 MiB, 256 page-ins, warm RAM | 23.5 to 39.5 µs, median 26.0 | 23.8 to 29.3 µs, median 24.1 |
| a trim of 4,096 pages and 8 tables | 504 to 556 µs | 504 to 530 µs |
| `tests.grow`, 1 MiB of pushes after a trim | 1.157 to 1.347 ms | 1.158 to 1.175 ms |
| `tests.grow`, with the pages mapped | 1.147 to 1.228 ms | 1.143 to 1.192 ms |
| `tests.grow`, on fresh RAM | 2.061 to 2.111 ms | 2.042 to 2.122 ms |
| `tests.cogrow`, after a trim | 1.156 to 1.200 ms | 1.158 to 1.190 ms |
| `tests.cogrow`, with the pages mapped | 1.142 to 1.223 ms | 1.147 to 1.219 ms |
| `tests.cogrow`, on fresh RAM | 2.011 to 2.127 ms | 1.401 to 1.508 ms |
| `tests.pingpong`, 1,000,000 round trips | 19.4 to 22.7 ms | 19.0 to 24.1 ms |
| the pool with `tests/stack`'s image | 261,284 pages | 261,219 pages |

- The page-in, a growth and a trim are what they were. The handler's
  two instructions changed their operands and nothing else.
- The page-in reads 131 to 182 ns in both builds in this sitting, where
  docs/stacks.md 7 has 106 to 109: the load, not a build.
- **`tests.cogrow` on fresh RAM is 0.6 ms less, and that is where the
  pool begins, not the page-in.** On main that image's `.bss` ends 18 KiB
  below RAM's second block, so the timed megabyte runs into the block and
  the host backs it, a huge page, inside the timer. Here `.bss` ends
  242 KiB into that block, which is backed before the timer starts. The
  difference is one block's backing, 620 to 710 µs
  (docs/measurements/cell-ram-first-touch.md). `tests.grow`'s megabyte
  crosses into the second block in both builds and reads the same.
- The pool is 65 pages smaller: the 64 new level-2 tables and the
  stacks' level-1 table.

## tests/hello

| | main | this change |
|---|---|---|
| synchronous round trip, six boots | 31,340 to 32,748 ns | 31,378 to 32,969 ns |
| the same in the four alternating pairs, this change less main | | +237, +445, -1,115, -1,198 ns |
| batched, 1,000 `NOP`s a doorbell | 33 to 34 ns an op | 33 to 39 ns an op |
| exits | 1,001,037 | 1,001,037 |

- The round trip is the same: the pairs differ by both signs, and by
  less than the load moved either build between boots.
- The batched number is a thousand round trips timed in whole
  milliseconds. Its 36, 37 and 39 came in three of this change's six
  boots, each beside that boot's slowest round trips; main had none in
  its six. One `sv` ran both builds and the cell's code on this path is
  the same, so I take it for the load, and did not look further.

## The images' start blocks

An image's word names the blocks of RAM a start commits and, past the
first two, promises whole (cell/sys.h, `SYS_IMAGE_RAM`): the image,
`.bss` and 1 MiB of pool, rounded up to 2 MiB. With 256 KiB more of
`.bss`, 4 of the 105 images cross into one more block:

| image | main | this change |
|---|---|---|
| `apps/init` | 3 | 4 |
| `tests/gpuclient`, `tests/rects`, `tests.sized` | 2 | 3 |
| the other 101 | | the same |

Each of the four is promised 2 MiB more at its start and charged it to
its slot's share. The level-2 tables themselves are backed only where a
stack is used. The level-1 table is a page of the image, which a start
writes whole: every cell holds its 4 KiB.

## Not measured

- A stack filled past 1 GiB: a cell's RAM is 1 GiB until this PR's
  third step, so no stack can hold that much yet. `tests/guard` writes
  a stack's last byte, 2 GiB up, and reads it back.
- A calmer machine.
