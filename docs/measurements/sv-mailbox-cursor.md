# 2026-12-02, mailbox taker rotation, tests/hello

Three pairs of boots compared the A3 extraction at `1e7f71b` with the
cursor correction at `e755d6c`. Each pair booted the earlier supervisor
first, then the correction. Both images used the same kernel and C
`tests/hello` binary, with one EL0 cell and a disposable store clone.
Hello timed one million synchronous NOPs and one million batched NOPs in
groups of 1,000, using the cell counter and the supervisor clock.

The shared Apple M5 Max (Mac17,7, 18 logical CPUs) ran macOS 27.2 with
16 KiB pages. Garden Linux 7.3.3 ran under Virtualization.framework with
4 KiB pages, four vCPUs, 2,048 MiB and nesting disabled.
[Measurement procedure](README.md#adding-an-entry) · [Earlier extraction measurement](sv-a3-mailbox.md)

| Pair | Before, synchronous µs / batched ns | After, synchronous µs / batched ns |
|---:|---:|---:|
| 1 | 67.011 / 48 | 55.314 / 58 |
| 2 | 64.502 / 114 | 75.255 / 51 |
| 3 | 68.007 / 100 | 86.184 / 60 |

| Supervisor | Synchronous µs (min / median / max) | Batched ns (min / median / max) |
|---|---:|---:|
| Before | 64.502 / 67.011 / 68.007 | 48 / 100 / 114 |
| After | 55.314 / 75.255 / 86.184 | 51 / 58 / 60 |

All six boots completed. Local build and host checks overlapped parts of
the timing series. The paired differences changed sign for both metrics.
Hello measures the shared doorbell and ring path using NOPs. Taker
selection latency would require a mailbox workload.
