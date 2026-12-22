# 2026-12-22, local GPU ring, hello control

One baseline and one final boot of `./run.sh _build/tests/hello.bin`
on an Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages. The
Garden VM used Linux 7.3.3 with 4 KiB pages, four vCPUs, 2,048 MiB
and EL0 cells with nesting disabled. Both builds were based on
`9afda81a9` with the Pi display work. The second adds the local GPU
service path, including optional sealing of the cell pages file,
local Home gateway and RAM file for the initial store.

| C hello workload | Before | After |
|---|---:|---:|
| Synchronous, 1,000,000 NOPs, ns per round trip | 1,106 | 1,134 |
| Batched, 1,000,000 NOPs, 1,000 per doorbell, ns per NOP | 5 | 5 |

Two intermediate boots after the GPU and gateway changes measured
1,100 and 1,181 ns synchronous, 5 and 6 ns batched, respectively.
All four cells exited 0. The 24 MHz counter agreed with CLOCK to the
printed millisecond. No incomplete runs. One sample per build gives no
estimate of variation. Hello exercises the shared foundation with
the GPU disabled. It measures neither Pi performance nor GPU latency.
