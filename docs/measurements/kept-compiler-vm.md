# 2026-12-31, a compiler VM kept between builds, seconds and MiB

**An edit of one test builds in 0.98 s instead of 1.25 s, and nine programs in
1.33 s instead of 1.83 s.** Compiling that one test takes the kept VM 8 ms. Reading the
source tree takes it half a second, for each build. That is now the largest part of a
small one.

[The trial](combined-test-batch.md#keeping-the-compiler-vm) had a gain of 1.3 s, at a load
average of 96 to 179. This is 23 to 48. Starting a VM suffers more from a busy Mac than
the rest of a build, so expect a gain between the two.

## Setup

M5 Max (Mac17,7, 18 CPUs, 128 GiB, macOS 27.2, 16 KiB pages), the minimal compiler VM
with Garden Linux 7.3.3 and 4 KiB pages. Other work kept the load average between 23 and
48. Main `6f251ec08` with [`--keep`](../source-build.md#keeping-the-vm-between-builds). All
arms use the same compiler and driver.

## A build with tools/programs.py

The nine tests `actors await_results grow live_tails math memory names result_stacks
tree`, a copy of `src` and an empty shared cache. Before each build a comment changes in
one test or in all nine, so that many programs compile. Wall time of the whole command.
Arms take turns, and the first one rotates. *Own* starts a VM for the build. *Kept* finds
one. *First* finds none and leaves one.

| Programs compiled | Rounds | Own | Kept | First |
|---|---:|---:|---:|---:|
| 1 of 9 | 12 | 1.25 (1.12–2.30) | 0.98 (0.92–1.10) | 1.30 (1.17–1.46) |
| 9 of 9 | 10 | 1.83 (1.33–2.34) | 1.33 (0.99–2.46) | 1.81 (1.36–2.50) |

Medians and ranges. In the same round the kept VM was sooner by 0.26 s in 12 of 12, and by
0.36 s in 9 of 10. The build that leaves one took 0.03 and 0.06 s longer.

## Where the time goes

`tools/native-build.py` alone, for `tests.tree.main`, 12 rounds of each in turn.

| | Jobs | Median, s | Range, s |
|---|---:|---:|---:|
| Own VM | 1 | 1.01 | 0.90–1.32 |
| Own VM | 8 | 1.15 | 1.07–1.48 |
| Kept VM | 1 | 0.67 | 0.61–0.98 |
| Kept VM | 4 | 0.66 | 0.62–0.77 |
| Kept VM | 8 | 0.67 | 0.63–0.82 |

A kept VM is made for the largest batch, two GiB and a CPU for each job. That costs a small
build nothing. In the kept VM of eight jobs the cell that prepares the source took
480 ms to read the 7.7 MB of it, and the compiler 8 ms for the program. A new VM reads
more slowly. Six of each in turn, at a load of 56, took 0.69 to 0.91 s in a new VM and
0.50 to 0.57 s in the kept one. So part of the gain is there, and not in the start.

## The VM between builds

After one build the VM's footprint on the Mac was 497 MiB. After 60 builds of
`tests.hello.main` it was 537 MiB, and it had been 536 after 20. A batch of 160 programs
left 894 MiB, and three small builds after it changed nothing. Those 160 had the same bytes
as in a VM of their own. Without work the VM took 1.3 s of CPU in about 90 s. It ended by
itself after its ten minutes.

Not measured: the gain for a large batch, an idle Mac, other Macs, and `gmake`, whose programs come
from `tools/programs.py` only for the tests.
