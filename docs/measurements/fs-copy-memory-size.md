# 2026-11-29, Memory size queries for filesystem copy, tests/hello

On the Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages. Garden
ran Linux 7.3.3 with 4 KiB pages, four CPUs and 2,048 MiB under
Virtualization.framework. Cells ran at EL0 with nesting disabled.

One boot of `./run.sh _build/tests/hello.bin` at e77016f8 and one
boot after adding the size query, in that order on the shared Mac.
Each guest timed one million operations.

| Operation | Before | After |
|---|---:|---:|
| Synchronous round trip | 24,741 ns | 24,807 ns |
| Batched NOP | 30 ns | 30 ns |

The synchronous times differed by 0.27%. This pair measures the existing
doorbell path. Copy's size query runs only when importing a Memory gift.
