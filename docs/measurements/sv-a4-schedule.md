# 2026-12-12, A4 scheduling, tests/hello

Five alternating pairs on a shared Apple M5 Max running macOS 27.2
with 16 KiB pages. Virtualization.framework ran Garden Linux 7.3.3
with 4 KiB pages, four vCPUs, 2,048 MiB RAM and EL0 cells. Nesting
was off. Every boot used a disposable store clone.

Each pair ran the Space window supervisor at `b493bfe3` first, then
the build with the flush wait and event decisions in the core. Both
used the same kernel, runner and C `tests/hello` binary. The cell timed
one million synchronous NOPs and one million batched NOPs, 1,000 per
doorbell, and checked its counter against the supervisor clock.
[Procedure](README.md#adding-an-entry)

| Pair | Before, synchronous µs / batched ns | After, synchronous µs / batched ns |
|---:|---:|---:|
| 1 | 1.122 / 5 | 1.107 / 5 |
| 2 | 1.122 / 5 | 1.107 / 5 |
| 3 | 1.113 / 5 | 1.108 / 5 |
| 4 | 1.124 / 5 | 1.118 / 5 |
| 5 | 1.126 / 5 | 1.120 / 5 |
| Median | 1.122 / 5 | 1.108 / 5 |

All ten cells exited zero. Synchronous timings ranged from 1.113 to
1.126 µs before and 1.107 to 1.120 µs after. The median fell by 14 ns.
The ranges overlap. Hello measures the common doorbell path and does
not exercise a flush wait or a hand-off.
