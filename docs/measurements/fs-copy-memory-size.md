# 2026-11-29, Memory size queries for filesystem copy, tests/hello

[EL0 on the M5 Max](README.md#november-2026-mac-setups).

One boot of `./run.sh _build/tests/hello.bin` at e77016f8 and one
boot after adding the size query, in that order on the shared Mac.
Each guest timed one million operations.

| Operation | Before | After |
|---|---:|---:|
| Synchronous round trip | 24,741 ns | 24,807 ns |
| Batched NOP | 30 ns | 30 ns |

The synchronous times differed by 0.27%. This pair measures the existing
doorbell path. Copy's size query runs only when importing a Memory gift.
