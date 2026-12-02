# 2026-12-02, last SEND drop, tests/hello

Three alternating pairs compared the A3 supervisor at `df33427` with
receiver rotation on close at `3c7a617`. Each pair booted the earlier
image first. Each boot ran the same C `tests/hello` binary as one EL0
cell, with one million synchronous NOPs and one million batched NOPs
(1,000 per doorbell). Hello checked its counter against the supervisor
clock.

The shared Apple M5 Max (Mac17,7, 18 logical CPUs) ran macOS 27.2 with
16 KiB pages. The Garden VM used Virtualization.framework, Linux 7.3.3
with 4 KiB pages, four vCPUs, 2,048 MiB of RAM and a disposable store
clone. Nesting was disabled. [Measurement procedure](README.md#adding-an-entry)

| Pair | Before, synchronous µs / batched ns | After, synchronous µs / batched ns |
|---:|---:|---:|
| 1 | 74.569 / 72 | 64.592 / 60 |
| 2 | 46.284 / 55 | 38.865 / 42 |
| 3 | 76.652 / 61 | 63.091 / 67 |
| Median | 74.569 / 61 | 63.091 / 60 |

All six boots completed. The synchronous times ranged from
46.284 to 76.652 µs before and 38.865 to 64.592 µs after. Host
tests and builds overlapped part of the series. Hello measures the common
doorbell path. These runs leave the latency of closing a channel unmeasured.
