# 2026-12-11, A4 volatile grants, tests/hello

Five alternating pairs on a shared Apple M5 Max with macOS 27.2 and
16 KiB pages. The Garden VM used Virtualization.framework, Linux 7.3.3
with 4 KiB pages, four vCPUs, 2,048 MiB RAM and EL0 cells. Nesting was
disabled. Each boot used a disposable store clone.

Each pair booted the supervisor from `2dd380dd` first, then the A4
supervisor. Both images used the same initramfs file list with only
the source of `/init` changed. The same C `tests/hello` binary timed
one million synchronous NOPs and one million batched NOPs (1,000 per
doorbell), checking its counter against the supervisor clock.
[Procedure](README.md#adding-an-entry)

| Pair | Before, synchronous µs / batched ns | After, synchronous µs / batched ns |
|---:|---:|---:|
| 1 | 2.358 / 7 | 1.825 / 10 |
| 2 | 1.534 / 79 | 1.422 / 8 |
| 3 | 1.384 / 7 | 1.404 / 7 |
| 4 | 1.355 / 7 | 1.360 / 7 |
| 5 | 1.362 / 7 | 1.356 / 7 |
| Median | 1.384 / 7 | 1.404 / 7 |

All ten boots completed. Synchronous times ranged from 1.355 to
2.358 µs before and 1.356 to 1.825 µs after. The baseline's 79 ns
batch result is included. The 20 ns difference in synchronous medians
is small compared with the spread. Hello measures the common doorbell
path. The grant checks run only in the host tests.
