# 2026-12-13, G select operation results, Hello control

Apple M5 Max, macOS 27.2, 16 KiB host pages. Garden Linux 7.3.3 with
4 KiB pages under Virtualization.framework, four vCPUs, 2,048 MiB,
EL0 cells and nesting off.

Five alternating pairs of headless boots on a shared Mac. Each pair ran
the image from `5e6cc1bf` first, then the image with ordinary select
results, optional operands and migrated callers. Each boot used a fresh store clone. All ten finished.

| `tests/hello`, ns per NOP | Before, median (range) | After, median (range) |
|---|---:|---:|
| Synchronous | 1,236 (1,109–1,362) | 1,202 (1,120–1,423) |
| Batched | 6 (5–7) | 6 (5–6) |

Each boot ran one million synchronous NOPs and one million batched NOPs,
1,000 per doorbell. The ranges overlap. Hello is a C control. The
[receive test](../../src/tests/select_recv.g) exercises the G scheduler.
