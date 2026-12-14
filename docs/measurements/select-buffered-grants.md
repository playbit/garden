# 2026-12-13, G select on buffered grants, Hello control

Apple M5 Max, macOS 27.2, 16 KiB host pages. Garden Linux 7.3.3 with
4 KiB pages under Virtualization.framework, four vCPUs, 2,048 MiB,
EL0 cells and nesting off.

Five alternating pairs of headless boots on a shared Mac. Each pair
started with the image from `7cbf9003`, followed by the same tree with
the G select retry and buffered handle diagnostic. Each boot used a
fresh clone of the store. All ten finished.

| `tests/hello`, ns per NOP | Before, median (range) | After, median (range) |
|---|---:|---:|
| Synchronous | 1,068 (1,048–1,103) | 1,094 (1,052–1,107) |
| Batched | 5 (5–5) | 5 (5–5) |

Each boot ran one million synchronous operations and one million
batched operations, 1,000 per doorbell. The synchronous ranges overlap.
Hello is a C control. It does not exercise the G scheduler.
The [G regression](../../src/tests/lend.g#L247-L263) checks that draining
a local grant wakes a select waiting to pass the channel's writer.
