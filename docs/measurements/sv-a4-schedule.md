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
| 1 | 1.154 / 5 | 1.160 / 5 |
| 2 | 1.170 / 6 | 1.156 / 6 |
| 3 | 1.184 / 5 | 1.169 / 6 |
| 4 | 1.165 / 6 | 1.161 / 5 |
| 5 | 1.164 / 5 | 1.174 / 6 |
| Median | 1.165 / 5 | 1.161 / 6 |

All ten cells exited zero. Synchronous timings ranged from 1.154 to
1.184 µs before and 1.156 to 1.174 µs after. The median fell by 4 ns.
The ranges overlap. Batched results were 5–6 ns in both builds, with
medians of 5 ns before and 6 ns after. Hello measures the common
doorbell path and does not exercise a flush wait or a hand-off.
