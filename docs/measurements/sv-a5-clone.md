# 2026-12-12, A5 clone rights, tests/hello

Five alternating pairs on a shared Apple M5 Max running macOS 27.2
with 16 KiB pages. Virtualization.framework ran Garden Linux 7.3.3
with 4 KiB pages, four vCPUs, 2,048 MiB RAM and EL0 cells. Nesting
was off. Each boot used a disposable store clone.

Each pair booted the saved image from `0c32da79` first, then the
image rebuilt with the clone rights check factored out. The supervisor and
C `tests/hello` binaries had identical SHA-256 sums across builds.
The kernel and runner were the same. Hello ran one million synchronous
NOPs and one million batched NOPs, 1,000 per doorbell, and checked
its counter against the supervisor clock. [Procedure](README.md#adding-an-entry)

| Pair | Before, synchronous µs / batched ns | After, synchronous µs / batched ns |
|---:|---:|---:|
| 1 | 1.435 / 9 | 1.483 / 8 |
| 2 | 1.510 / 8 | 1.577 / 8 |
| 3 | 1.555 / 9 | 1.539 / 8 |
| 4 | 1.504 / 8 | 1.531 / 8 |
| 5 | 1.561 / 9 | 1.555 / 7 |
| Median | 1.510 / 9 | 1.539 / 8 |

All ten cells exited zero. Synchronous times ranged from 1.435 to
1.561 µs before and 1.483 to 1.577 µs after. The median rose by 29 ns.
Batched times ranged from 8 to 9 ns before and 7 to 8 ns after.
The differences reflect run variation with the same guest code.
Hello exercises the doorbell path. It does not request a clone.
