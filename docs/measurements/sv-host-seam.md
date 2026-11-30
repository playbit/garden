# 2026-11-29, A0 supervisor host seam, hello and the capability table

Main at ad29d046 and the seam built on it. The usual machine (Apple M5
Max, Mac17,7, macOS 27.2), Linux 7.3.3, 4 KiB guest kernel pages, four
vCPUs and 2,048 MiB under Virtualization.framework, nesting off. The
Mac's page size is 16 KiB. Other work shared the machine.

Ten paired rounds. Each round booted both initramfs images for
`tests/hello`, then both for `tests/captable`, using the same kernel
and cell binaries. The first build in each pair alternated by round.
Each boot used a private clone of the same disk (`incognito=1`).
After round six, three additional control rounds used the baseline
image in both positions. The table covers all ten before/after rounds.
The last column uses the within-round differences, after minus before.

| Per operation | Before, median (range) | After, median (range) | Paired median (range) |
|---|---:|---:|---:|
| Hello sync, µs | 33.11 (24.56–68.40) | 30.95 (24.03–41.02) | −4.67 (−27.38 to +9.66) |
| Hello batch, ns | 38.5 (29–204) | 31.5 (28–45) | −8 (−167 to 0) |
| Clone and drop, few slots held, ns | 88.86 (79.19–246.19) | 90.73 (78.11–142.71) | −1.09 (−138.44 to +5.75) |
| Clone and drop, all but one slot held, ns | 89.92 (78.11–163.34) | 91.61 (80.98–210.63) | +0.16 (−11.92 to +47.29) |

The same-image controls differed by as much as 9.80 µs for sync and
16 ns for batch. Both paired median changes in hello were smaller than
this variation. Batch was lower or equal with the seam in all ten
pairs. Hello reported 1,001,037 exits on every boot.

In the first six rounds the baseline clone/drop with few slots ranged
from 80.80 to 246.19 ns. In the last four, the before/after medians
were 81.86/84.08 ns with few held and 83.32/85.07 ns with all but one
held, close to the 83 ns in [cap-table-growth](cap-table-growth.md).
The paired median changes in those four rounds were +0.12 and −1.07 ns.
The supervisor's writable sections measured 256 bytes of data and
119,702,728 bytes of BSS on both builds.
