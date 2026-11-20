# 2026-11-20, EL0 data stack growth with range grants

The two builds ran in six alternating pairs on an Apple M5 Max (18
logical CPUs), macOS 27.2. Garden’s Virtualization.framework guest had
2 GiB, four CPUs, Linux 7.3.3, 4 KiB pages and nesting off. Each pair booted the
single-page supervisor from `63fa8dcf` and the range-grant supervisor on
fresh disks, alternating which went first. Both ran the same
`tests/stack.c`, linked against their respective runtimes, from the same
path on a share. Before each of the twelve stack boots, the Mac reported
nominal thermal pressure, 43.5–46.5 °C across its die sensors, 84.5–91.6%
CPU idle and a one-minute load of 3.02–3.18.

| Per boot, median (minimum–maximum) | One page per grant | Range grants |
|---|---:|---:|
| First 1 MiB of a previously untouched stack | 7.677 ms (7.507–8.002) | 0.273 ms (0.260–0.287) |
| Grow 1 MiB after trim, on recycled RAM | 7.380 ms (6.987–8.602) | 0.205 ms (0.190–0.212) |
| Write the same 256 pages again, already mapped | 2.812 µs (2.375–3.250) | 2.271 µs (2.208–2.375) |
| Fresh 4 KiB page touch, mean over 4,096 | 30.260 µs (29.604–31.690) | 1.042 µs (1.014–1.094) |
| Recycled 4 KiB page touch, mean over 4,096 | 29.882 µs (29.510–30.116) | 0.585 µs (0.556–0.624) |
| Trim 4,096 pages and eight directories | 198.8 µs (195.4–211.3) | 196.3 µs (188.7–201.0) |

The 1 MiB loops write one byte per 4 KiB page and take one timestamp at
each end. Fresh growth starts at page zero. Warm growth starts at page
one, after the test has populated and trimmed a larger stack down to its
first page. The median of the six paired speedups was 28.2× fresh and
37.3× warm. In separate boots the supervisor’s cell-exit counter,
sampled around the warm loop with the inspection calls themselves
subtracted, counted 256 events before and four after. Both mapped controls
counted zero. Individual Linux faults within a granted range are handled
inside the kernel. Fragmented backing, stack-directory boundaries and
short grants can require additional events.

The 2 GiB guard still faulted at `0x0000_0100_8000_0000` on stack zero.
With a 224 MiB share, runaway growth was refused at the same backing
address, `0x42e00000`, on both builds. Its first refused stack byte moved
from 47,583,232 to 47,579,136. The linked binary’s end of BSS moved
the start of its page pool from `0x40088000` to `0x40089000`.
In a separate 2 MiB share, three sparse aliases and a 1,984 KiB Memory
object left room for one alias. A sequential fault received that one page
and trimming two pages made both charges available for regrowth.

Three alternating pairs of `tests/hello` on the same guest measured a
median synchronous round trip of 25.30 µs (24.23–25.80) and 24.00 µs
(23.97–24.75), respectively. Batched calls took 29 ns on both (28–39
and 28–29). The earlier KVM comparison and its local EL1 page-table
updates are recorded in [EL0 data stacks](el0-data-stacks.md).

To repeat the workload, run `./run.sh incognito=1 _build/tests/stack.bin`
after building. The cold and warm 1 MiB loops print separate times.
