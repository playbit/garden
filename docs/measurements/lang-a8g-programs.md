# 2026-11-26, A8g program spawn, guest hello

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages. Virtualization.framework
ran Linux 7.3.3 with 4 KiB pages, four vCPUs, 2,048 MiB and nesting disabled.
Each boot ran one C hello binary with a disposable store.

Three boots of A8e at `c10781fc` alternated with three boots of the A8g
supervisor. Each used the matching binary and measured one million NOPs
in each mode.

| Time per operation | A8e, in boot order | A8g, in boot order |
|---|---|---|
| Synchronous round trip, ns | 26,030 / 43,834 / 23,449 | 73,641 / 23,747 / 25,191 |
| Batched, ns | 55 / 28 / 27 | 28 / 28 / 29 |

Median synchronous time was 26.030 µs before and 25.191 µs after. The
synchronous measurements varied by up to a factor of three on this shared
Mac. Median batched time was 28 ns in both builds.

After store step 3c and A8f landed, one boot of main at `392cb161` and
one boot with the reviewed A8g changes ran the same hello workload on
the same machine. Both cells exited 0.

| Time per operation | Main with A8f | Main with A8f and A8g |
|---|---:|---:|
| Synchronous round trip, ns | 25,972 | 22,872 |
| Batched, ns | 28 | 28 |
