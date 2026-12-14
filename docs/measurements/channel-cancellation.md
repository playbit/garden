# 2026-12-14, withdrawing ordinary Channel operations

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages, Linux 7.3.3
with 4 KiB pages, EL0 process cells, no nesting. Headless incognito
VMs on a shared host. Times are in nanoseconds.

## Hello

Five boots per build with `./run.sh incognito=1 _build/tests/hello.bin`.
The pooled baseline is `cb46b2af`. The additional test and documentation
in `243424a7` leave the runtime unchanged. Each boot reports one million
synchronous NOPs and one million batched NOPs.

| Build | Synchronous | Median | Batched | Median |
|---|---|---:|---|---:|
| Pooled I/O | 1142, 1143, 1131, 1111, 1112 | 1131 | 6, 5, 5, 5, 6 | 5 |
| With cancellation | 1404, 1351, 1329, 1358, 1427 | 1358 | 8, 7, 7, 7, 7 | 7 |

The baseline ran first. These separate series on a shared host do not
isolate the cost of withdrawal. Hello exercises the common ring path.

## Same-cell rendezvous

Three alternating pairs of [the placement controls](channel-placement.md#method)
with the cancellation change. Each `tests.ping_pong` boot checks one
million round trips. The Bedrock control promotes both empty pairs at
creation in the generated C. Neither run cancels a task.

| Path | Round trips, ns each | Median | Exits per boot |
|---|---|---:|---:|
| Direct | 26.71, 28.50, 27.85 | 27.85 | 7 |
| Forced Bedrock | 6430.49, 6425.56, 7899.12 | 6430.49 | 4000015 |

The [recorded baseline](channel-placement.md) was 19.40 ns direct
and 4,721 ns through Bedrock. The control forces placement only in
the measurement binary. Production still chooses the original path.
