# 2026-12-14, G scheduler, waiting behind unread messages

Apple M5 Max, macOS 27.2, 16 KiB Mac pages. Virtualization.framework,
four vCPUs, 2,048 MiB, Garden Linux 7.3.3 with 4 KiB pages and EL0 cells
without nesting. Headless boots on a shared machine with a throwaway
store clone each time. The two builds use the same Garden image and cell
runtime. Each pair ran G programs compiled with `dc6ef519` (#252 and
#260 merged), then the same sources with the scheduler change. Tables
show medians and full ranges.

## A blocked reader

Two variants of [the timer test](../../src/tests/timer.g) send two
3,008-byte records before passing their reader to a child. Only the
first fits the stash. Before receiving either, the child sleeps for
250 ms or starts a borrower, lends 4 KiB through a buffered Channel and
awaits the return. The borrower sleeps for 250 ms and writes 42. The
child checks elapsed time, the returned value where applicable and the
order of both records. The parent stays alive another 20 ms after the
acknowledgement so the child can exit.

For five alternating pairs per case, one temporary image counted
`VM_EXIT_DOORBELL` in `cell_run` and collected Linux `wait4` user plus
system time at reap. Each row covers the waiting child's entire life,
including startup and drain. CPU excludes its Bedrock thread, the
parent, the borrower and the Mac host. All measured children exited normally.

| Wait | Quantity | Before | After |
|---|---|---:|---:|
| Deadline | CPU, µs | 81,946 (80,663–87,205) | 160 (151–165) |
| Deadline | Doorbells | 150,269 (114,231–161,163) | 13 |
| Loan return | CPU, µs | 90,165 (79,891–95,068) | 176 (163–251) |
| Loan return | Doorbells | 152,423 (118,898–177,364) | 20 |

Ordinary `WAIT` kept reporting the second record. With the
[head observed before dispatch](../m3.md#2-waiting-and-waking), the
same record does not satisfy another wait. The deadline or a new arrival
ends it.

## Channels and lending

Doorbells over the whole run, including startup and teardown, in
the same five pairs. Counts for [G ping](../../src/tests/ping.g)
cover both cells. For the [pixel worker](memory-lending.md) they
cover the parent across all sizes and protocols.

| Workload | Before | After |
|---|---:|---:|
| Ping | 2,033 | 2,033 |
| Pixel worker | 2,002 (1,985–2,035) | 2,013 (1,998–2,051) |

For timing, each uninstrumented build ran seven times per test,
alternating as above. Ping reports the average of 1,000 Channel round
trips. In [tests.lend_bench](../../src/tests/lend_bench.g) the worker
inverts the RGB channels of every pixel. Each boot averages eight
4 MiB round trips per method after one warmup.

| Round trip | Before | After |
|---|---:|---:|
| Ping, ns | 3,399 (3,130–10,101) | 3,226 (3,151–3,581) |
| Lend, µs | 502.68 (472.42–624.07) | 505.20 (456.21–585.85) |
| Move out and back, µs | 531.69 (487.22–630.48) | 574.43 (492.62–2,118.49) |
| Copy, µs | 1,219.34 (1,132.18–6,579.72) | 1,220.23 (1,099.62–1,542.67) |

## Hello

The same series included seven pairs of boots of the C
[hello](../../tests/hello.c) cell, which does not use the G scheduler.
Each boot measures one million synchronous NOPs and another million
batched 1,000 per doorbell.

| NOP | Before | After |
|---|---:|---:|
| Synchronous, ns | 1,849 (1,487–3,189) | 1,723 (1,459–3,089) |
| Batched, ns | 8 (7–69) | 8 (7–19) |

The timing ranges overlap in every workload, including the C control.
These runs show a reduction in CPU and doorbells while blocked. They
do not establish a change in round-trip speed. No budget changed.
