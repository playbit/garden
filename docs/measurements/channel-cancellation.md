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

## Balanced comparison

The initial separate series gave different times on this shared host.
I repeated the measurements in four pairs with the order AB, BA, BA,
AB. A uses pooled I/O `243424a7`. B uses `f8d46258`, before the
follow-up for the last alias of a shared reader. The benchmarks use
no aliased readers. Each configuration ran hello, direct and forced
Bedrock in separate boots. For A I rebuilt Bedrock and the compiler
from the pooled tree, replaced `/init` in the same image manifest and
used its generated C for both placement controls. Both builds used
the same hello binary and cell runtime objects.

| Quantity, ns | Pooled I/O | Median | With cancellation | Median |
|---|---|---:|---|---:|
| Synchronous NOP | 1414, 1442, 1679, 1392 | 1,428.00 | 1379, 1185, 1234, 1614 | 1,306.50 |
| Batched NOP | 8, 7, 7, 8 | 7.5 | 7, 6, 6, 8 | 6.5 |
| Direct rendezvous | 25.70, 28.89, 26.21, 26.90 | 26.555 | 24.08, 22.58, 21.31, 25.55 | 23.33 |
| Forced Bedrock | 6492.61, 6715.87, 6796.70, 6539.98 | 6,627.92 | 5358.15, 5798.97, 8435.76, 7741.68 | 6,770.33 |

Direct rendezvous took seven cell exits per boot. Forced Bedrock took
4,000,015. The synchronous NOP comparison changed direction between
the separate and paired runs. The ranges overlap, and the runs do not
establish a speed change.

After correcting delivery when the last copy of the pull handle leaves,
five more hello boots reported 1,104, 1,114, 1,103, 1,111 and 1,095 ns
synchronous and 5, 7, 5, 5 and 5 ns batched. The medians were 1,104
and 5 ns. These boots had no alternating baseline.
