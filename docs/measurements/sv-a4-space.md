# 2026-12-12, A4 Space windows, tests/hello

Five alternating pairs on a shared Apple M5 Max, macOS 27.2 with
16 KiB pages. Virtualization.framework ran Garden Linux 7.3.3 with
4 KiB pages, four vCPUs, 2,048 MiB RAM and EL0 cells. Nesting was off.
Every boot used a disposable store clone.

Each pair ran main at `266ba247` first, then the Space changes including
the fault-slot fix in the cell runtime. Each image used its own
supervisor and matching C `tests/hello` binary with the same kernel
and runner. Hello timed one million synchronous NOPs and one million
batched NOPs, 1,000 per doorbell, checking its counter against the
supervisor clock. [Procedure](README.md#adding-an-entry)

| Pair | Before, synchronous µs / batched ns | After, synchronous µs / batched ns |
|---:|---:|---:|
| 1 | 1.099 / 5 | 1.107 / 5 |
| 2 | 1.101 / 5 | 1.102 / 5 |
| 3 | 1.099 / 5 | 1.113 / 5 |
| 4 | 1.102 / 5 | 1.101 / 5 |
| 5 | 1.102 / 5 | 1.107 / 5 |
| Median | 1.101 / 5 | 1.107 / 5 |

All ten boots completed and the cells exited zero. Synchronous times
ranged from 1.099 to 1.102 µs before and 1.101 to 1.113 µs after.
The median rose by 6 ns. Hello times the common doorbell path. It
does not measure the cost of a Space fault or commit.
