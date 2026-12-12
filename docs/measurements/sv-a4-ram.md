# 2026-12-12, A4 RAM extents, tests/hello

Five alternating pairs on a shared Apple M5 Max running macOS 27.2
with 16 KiB pages. Virtualization.framework ran Garden Linux 7.3.3
with 4 KiB pages, four vCPUs, 2,048 MiB RAM and EL0 cells. Nesting
was off. Each boot used a disposable store clone.

Each pair booted the saved image from `d40030b8` first, then the
image rebuilt with the extended host model tests. The supervisor and
C `tests/hello` binaries had identical SHA-256 sums across builds.
The kernel and runner were the same. Hello ran one million synchronous
NOPs and one million batched NOPs, 1,000 per doorbell, and checked
its counter against the supervisor clock. [Procedure](README.md#adding-an-entry)

| Pair | Before, synchronous µs / batched ns | After, synchronous µs / batched ns |
|---:|---:|---:|
| 1 | 1.140 / 6 | 1.142 / 5 |
| 2 | 1.152 / 5 | 1.186 / 5 |
| 3 | 1.154 / 5 | 1.143 / 5 |
| 4 | 1.156 / 5 | 1.160 / 5 |
| 5 | 1.168 / 5 | 1.153 / 5 |
| Median | 1.154 / 5 | 1.153 / 5 |

All ten cells exited zero. Synchronous times ranged from 1.140 to
1.168 µs before and 1.142 to 1.186 µs after. The median fell by 1 ns.
Batched times were 5–6 ns before and 5 ns in all five runs after.
The differences reflect run variation with the same guest code.
Hello exercises the doorbell path. It stays within the first GiB.
