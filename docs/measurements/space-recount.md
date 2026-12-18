# 2026-12-18, peer latency when recounting large Memory objects

On pbmini2 compare `b339acc4` (including [waiting threads](space-turns.md))
with [skipping empty blocks](../m6.md#5-cells-at-run-time) at `d93d9603`.
The overlap test below also measures the deferred release guard.
Apple M4 Pro,
macOS 27.2 with 16 KiB pages, Garden Linux 7.3.3 with 4 KiB pages,
four vCPUs, EL0 without nesting. Incognito boots at nice 19. The
build going first alternated by round. We excluded and repeated
four boots with CI active at completion.
Arrows go from baseline to change. Times include scheduling and give
observed delays without a guaranteed upper bound.

## Where the peer waited

The previous 7.98 ms NOP began 109.80 ms into a 117.77 ms request
for 3,750 MiB. The worst NOP during scans in that boot was 0.91 ms.
A peer had reserved 3,820 MiB and touched none of it.

In four separate diagnostic boots per build we timed the driver's
reclamation batches and recounts inside allocation requests. In the
7.68 ms reproduction the peer called NOP 0.24 ms into a 1.70 ms
batch. Bedrock retried admission under the same lock. The retry
recounted outstanding promises in 6.18 ms, including 6.10 ms for
the holder alone. The lock handoff between batches cannot help
during that recount.

The holder has 1,910 blocks of 2 MiB. After one empty block the
new count can charge all remaining holes in one seek. Both paths
charged the full 3,820 MiB every time. Times in µs are median /
maximum over samples inside 11 → 12 requests.

| Diagnostic stage | Samples | Before → after |
|---|---:|---:|
| Reclaim one batch | 649 → 702 | 1,783.75 / 2,344.88 → 1,787.25 / 2,319.67 |
| Full recount | 14 → 13 | 6,013.52 / 6,377.13 → 84.58 / 88.79 |
| Holder within that recount | 14 → 13 | 5,931.46 / 6,291.50 → 4.54 / 5.13 |

The longest overlapping NOP with the change took 2.09 ms during
a 2.32 ms reclamation batch. We left batching unchanged.

## Cost by layout

In a separate two-vCPU, 512 MiB guest, both counters measured the
same 256 MiB extent. After one warm-up per layout, alternate order
for 21 pairs and check every count against the pages written. Times
in µs are median (range). Empty blocks between occupied ones can
add seeks without saving a residency check.

| Pages written | Before | After |
|---|---:|---:|
| None | 302.29 (277.75–323.04) | 2.33 (2.17–2.46) |
| First and last | 438.96 (437.96–505.04) | 14.04 (13.79–14.08) |
| One per alternate block | 574.00 (550.21–577.75) | 580.96 (556.96–590.96) |
| One per block | 618.25 (575.96–626.21) | 618.42 (576.25–625.29) |
| All | 59.25 (59.12–59.42) | 59.50 (59.38–60.50) |

## Overlap with a deferred release

Bedrock can release an extent after dropping the lock. A seek in
another extent of the same file can then wait behind the discard.
Count an untouched 128 MiB extent starting 1 ms after a child begins
discarding a different 128 MiB extent filled by the parent. Use the
same two-vCPU guest and alternate a full `mincore` count with the
extent counter, four samples each. Both return 128 MiB missing.
Times are median (range) in µs.

| Build | Full count | Extent counter |
|---|---:|---:|
| Initial seek, `d93d9603` | 286 (266–290) | 3,537.5 (3,505–3,634) |
| With release in progress | 291 (279–292) | 279.5 (272–284) |

The fixture sets the release indicator directly during the real
discard. This isolates the choice of counter. In Garden each thread
with deferred work increments a shared count before releasing the
Bedrock lock and decrements it after freeing the last extent. While
the count is nonzero the extent counter uses the full count.

## Paired runs

Repeat the [same workloads](space-turns.md#same-workloads-and-sampling-windows)
without diagnostic counters. Each boot has a driver, a peer issuing
a NOP every 250 µs when runnable, a 120 Hz timer and a compute peer.
Calls count in full if they overlap a request or scan. Timer samples
count when due in that interval. NOPs and compute gaps below 50 µs
are omitted. Probes measure responsiveness without drawing.

Across 62 pairs all peers covered every request. Admissions were
539/539 → 699/699. The longest NOP overlapping a request took
7.83 → 2.21 ms. Across the entire window,
longest NOP 7.83 → 2.21 ms, worst lateness
7.84 → 3.54 ms and longest compute gap
0.17 → 0.19 ms. Neither build woke a full period late
on any of its 27,696 deadlines.

### Extra pressure

In the 8 GiB guest the driver checks blocks 1–1,979 and asks for
3,750 MiB beside a 3,820 MiB holder. The first six pairs start
iterations for 2.6 s with 3.4 s of peer sampling. Timed loops can
issue different numbers of requests. The entire final scan was
observed in 5/6 → 6/6 boots, minimum coverage
98.8% → 100.0%. Partial scans contribute only observed samples.
Times in ms are median / maximum of each boot's measurement.

| 3.4 s window | Before → after |
|---|---:|
| Admitted | 18/18 → 18/18 |
| Longest NOP overlapping a request | 6.17 / 7.78 → 1.95 / 2.19 |
| Longest NOP during scans | 0.78 / 6.02 → 0.70 / 0.80 |
| Worst wake lateness during scans | 2.38 / 6.75 → 2.29 / 2.30 |
| Longest NOP across the whole window | 6.17 / 7.78 → 1.95 / 2.19 |
| Worst wake lateness across the whole window | 4.86 / 7.32 → 3.23 / 3.53 |

Six more pairs fixed the count at three requests and sampled for
6 s, covering all four scans. Times in ms are median / maximum.

| 6 s window | Before → after |
|---|---:|
| Admitted | 18/18 → 18/18 |
| Longest request | 114.89 / 124.26 → 105.11 / 110.40 |
| Longest NOP overlapping a request | 6.62 / 7.83 → 2.00 / 2.04 |
| Longest NOP during scans | 3.45 / 6.71 → 0.70 / 0.81 |
| Worst wake lateness during scans | 4.90 / 7.84 → 2.29 / 2.39 |
| Final scan duration | 577.06 / 1263.29 → 582.36 / 587.07 |
| Longest NOP during the final scan | 0.52 / 6.59 → 0.47 / 0.52 |
| Worst wake lateness during the final scan | 2.19 / 7.49 → 2.19 / 2.29 |
| Longest NOP across the whole window | 7.03 / 7.83 → 2.00 / 2.04 |
| Worst wake lateness across the whole window | 6.66 / 7.84 → 2.76 / 3.54 |

Pool growth refusals can lead to reuse in a successful fill. The
short runs had 17 → 359 refusals across
1 → 3 boots and the long runs
386 → 99 across 3 → 1
boots. Pressure varies even with the same holder. In the long runs
the median final scan took about 5 ms longer even as the maximum fell.

### Original driver and timestamped scans

Same [requests and controls](reclaim-batches.md#workload), 2.6 s of
iterations and 3.4 s of sampling. First ten pairs with the original
driver, three per 2 GiB case and two per larger case. All delays in
these two tables are maxima in ms. The request column includes only
overlapping NOPs. The last two columns cover the whole window.

| Case | Admitted | NOP during request | Peer NOP | Wake lateness |
|---|---:|---:|---:|---:|
| Pressured fork | 12/12 → 51/51 | 1.99 → 1.80 | 1.99 → 1.80 | 3.59 → 2.78 |
| 860 MiB | 24/24 → 33/33 | 1.98 → 1.99 | 1.98 → 1.99 | 3.25 → 2.93 |
| 1,840 MiB | 14/14 → 14/14 | 4.44 → 2.13 | 4.44 → 2.13 | 4.03 → 3.15 |
| 3,750 MiB | 7/7 → 8/8 | 6.01 → 2.19 | 6.01 → 2.19 | 5.13 → 3.28 |
| All | 57/57 → 106/106 | 6.01 → 2.19 | 6.01 → 2.19 | 5.13 → 3.28 |

The longest request took 109.55 → 105.17 ms.

In another 36 pairs with scan timestamps (six per 2 GiB case, three
per larger case), peers saw the entire last scan in 30/36 → 35/36
boots. The same sampling limits apply.

| Case | Admitted | NOP during request | Peer NOP | Wake lateness |
|---|---:|---:|---:|---:|
| Pressured fork | 24/24 → 102/102 | 2.03 → 1.83 | 2.03 → 1.83 | 3.40 → 2.22 |
| 860 MiB | 48/48 → 66/66 | 2.09 → 2.11 | 2.09 → 2.11 | 3.54 → 3.32 |
| 1,840 MiB | 21/21 → 21/21 | 4.42 → 2.02 | 4.42 → 2.02 | 3.92 → 3.44 |
| 3,750 MiB | 9/9 → 10/10 | 6.01 → 2.21 | 6.01 → 2.21 | 6.23 → 2.81 |
| Control fork | 157/157 → 156/156 | 0.31 → 0.30 | 0.64 → 0.64 | 2.34 → 2.10 |
| 800 MiB | 121/121 → 120/120 | 1.80 → 1.80 | 1.80 → 1.80 | 2.49 → 2.72 |
| 860 MiB after unmap | 50/50 → 66/66 | 1.75 → 1.72 | 2.62 → 1.72 | 3.47 → 3.41 |
| All | 430/430 → 541/541 | 6.01 → 2.21 | 6.01 → 2.21 | 6.23 → 3.44 |

With an 810 MiB holder, a scan can repeatedly try to grow the pool
before reusing backed frames. Each attempt can require a fresh
count of the same untouched holder. In the six timed pairs with
pressured forks, the median / maximum of per-boot median scan times
was 733.52 / 770.79 → 80.32 / 81.08 ms. In the control with no holder
it was 30.36 / 32.13 → 30.24 / 30.46 ms.

### Four forks in 2 GiB

Four pairs with the 810 MiB holder and 4.5 s of peer sampling,
covering the entire final 519-block scan. Times in ms are median /
maximum over boots.

| 4.5 s window | Before → after |
|---|---:|
| Admitted | 16/16 → 16/16 |
| Longest request | 3.64 / 3.68 → 2.05 / 2.30 |
| Longest NOP overlapping a request | 1.97 / 2.00 → 1.62 / 1.97 |
| Longest NOP during scans | 1.77 / 1.92 → 0.50 / 0.52 |
| Worst wake lateness during scans | 3.34 / 3.59 → 2.27 / 2.34 |
| Final scan duration | 792.71 / 800.06 → 80.16 / 82.60 |
| Longest NOP during the final scan | 1.67 / 1.73 → 0.32 / 0.36 |
| Worst wake lateness during the final scan | 3.16 / 3.59 → 1.86 / 2.18 |
| Longest NOP across the whole window | 1.97 / 2.00 → 1.62 / 1.97 |
| Worst wake lateness across the whole window | 3.34 / 3.59 → 2.27 / 2.34 |

## Doorbell control

Six alternating pairs of `./run.sh incognito=1 _build/tests/hello.bin`.
One million NOPs per mode and 1,000 per batched doorbell. Median
(range) in nanoseconds per operation.

| Mode | Before → after |
|---|---:|
| Synchronous | 1,071.5 (1,049–1,096) → 1,068 (1,054–1,096) |
| Batched | 5 (5–6) → 5 (5–6) |
