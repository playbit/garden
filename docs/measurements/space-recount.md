# 2026-12-18, peer latency when recounting large Memory objects

On pbmini2 compare `b339acc4` (including [waiting threads](space-turns.md))
with [skipping empty blocks](../m6.md#5-cells-at-run-time) including
the deferred release guard at `8246d4b4`. Apple M4 Pro,
macOS 27.2 with 16 KiB pages, Garden Linux 7.3.3 with 4 KiB pages,
four vCPUs, EL0 without nesting. Incognito boots at nice 19. The
build going first alternated by round.
The first 15 pairs and first hello pair waited for CI to stop.
We repeated 6 boots where a worker appeared by shutdown.
After a long CI queue, we repeated one unpaired baseline boot and
ran the remaining 47 pairs and five hello pairs when at least 60%
of the CPU was idle over one second and at least 16 GiB was free,
inactive or speculative. Both builds used the same rule in a pair.
A worker detected before or after either boot puts a pair in the
CI group. Checks at those endpoints can miss short jobs.
The paired tables below use only the guarded build for the change.
An earlier comparison without the guard (`d93d9603`, same 62 pairs,
no worker detected) admitted 539/539 → 699/699 requests. Peak peer
NOP was 7.83 → 2.21 ms and worst lateness 7.84 → 3.54 ms. The
overlap test below explains the need for the guard.

Arrows go from baseline to change. Times include scheduling and give
observed delays without a guaranteed upper bound.

## Where the peer waited

The previous 7.98 ms NOP began 109.80 ms into a 117.77 ms request
for 3,750 MiB. The worst NOP during scans in that boot was 0.91 ms.
A peer had reserved 3,820 MiB and touched none of it.

In four separate diagnostic boots per build we timed the driver's
reclamation batches and recounts inside allocation requests. Baseline
diagnostics waited for no CI. The guarded diagnostics used the spare
capacity rule. In the 7.68 ms reproduction the peer called NOP
0.24 ms into a 1.70 ms batch. Bedrock retried admission under the same lock. The retry
recounted outstanding promises in 6.18 ms, including 6.10 ms for
the holder alone. The lock handoff between batches cannot help
during that recount.

The holder has 1,910 blocks of 2 MiB. After one empty block the
new count can charge all remaining holes in one seek. Both paths
charged the full 3,820 MiB every time. Times in µs are median /
maximum over samples inside 11 → 12 requests.

| Diagnostic stage | Samples | Before → after |
|---|---:|---:|
| Reclaim one batch | 649 → 700 | 1,783.75 / 2,344.88 → 1,813.77 / 2,527.04 |
| Full recount | 14 → 12 | 6,013.52 / 6,377.12 → 87.42 / 106.04 |
| Holder within that recount | 14 → 12 | 5,931.46 / 6,291.50 → 4.60 / 5.29 |

The longest overlapping NOP with the change took 2.30 ms during
a 2.53 ms reclamation batch. We left batching unchanged.

## Cost by layout

In a separate two-vCPU, 512 MiB guest, both counters measured the
same 256 MiB extent. After one warm-up per layout, alternate order
for 21 pairs and check every count against the pages written. Times
in µs are median (range). Empty blocks between occupied ones can
add seeks without saving a residency check.

| Pages written | Before | After |
|---|---:|---:|
| None | 271.29 (262.54–284.29) | 2.25 (2.17–2.33) |
| First and last | 435.83 (435.62–445.00) | 13.54 (13.46–13.71) |
| One per alternate block | 546.75 (545.79–554.25) | 553.17 (552.83–565.00) |
| One per block | 570.46 (566.42–647.75) | 609.33 (566.75–662.92) |
| All | 59.25 (59.17–61.71) | 59.42 (59.25–59.50) |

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

The first 15 pairs include six 8 GiB extra-pressure pairs, the
first seven timestamped cases and the first pressured fork and
860 MiB pairs with the original driver. The later pairs differ in
workload as well as machine load. Compare builds within each row.
Maxima in ms include any host contention. A compute gap is time
between consecutive reads of the counter in a running cell.

| Start condition | Pairs | Admitted | Peer NOP | Wake lateness | Compute gap | ≥1 period late / due |
|---|---:|---:|---:|---:|---:|---:|
| Waited for no CI | 15 | 106/106 → 141/141 | 7.85 → 2.39 | 7.71 → 3.47 | 0.10 → 0.12 | 0/6120 → 0/6120 |
| Spare capacity, CI | 47 | 416/416 → 537/537 | 60.65 → 148.05 | 59.99 → 140.15 | 8.53 → 14.12 | 9/21576 → 75/21576 |

Time in ms, median / maximum of per-boot peaks.

| Start condition | NOP during request | Wake lateness | Compute gap |
|---|---:|---:|---:|
| Waited for no CI | 4.62 / 7.85 → 1.91 / 2.39 | 3.77 / 7.71 → 2.99 / 3.47 | 0.06 / 0.10 → 0.06 / 0.12 |
| Spare capacity, CI | 2.02 / 60.65 → 2.02 / 148.05 | 3.27 / 59.99 → 2.94 / 140.15 | 0.05 / 8.53 → 0.07 / 14.12 |

The peak NOP overlapping a request was lower in 37/62
pairs. Keep the CI trials separate when assessing the 8 ms stall.
A compute gap can show interference but cannot identify the cause
of a particular wait.

All peers covered every request. In 62 pairs, admissions
522/522 → 678/678. Longest NOP during a
request 60.65 → 148.05 ms. Across the entire window,
longest NOP 60.65 → 148.05 ms, worst lateness
59.99 → 140.15 ms and longest compute gap
8.53 → 14.12 ms. Deadlines at least one period late
9/27696 → 75/27696, at least two 6/27696 → 41/27696.

### Extra pressure

In the 8 GiB guest the driver checks blocks 1–1,979 and asks for
3,750 MiB beside a 3,820 MiB holder. The first six pairs start
iterations for 2.6 s with 3.4 s of peer sampling. Timed loops can
issue different numbers of requests. The entire final scan was
observed in 3/6 → 6/6 boots, minimum coverage
0.0% → 100.0%. Partial scans contribute only observed samples.
Times in ms are median / maximum of each boot's measurement.

| 3.4 s window | Before → after |
|---|---:|
| Admitted | 18/18 → 18/18 |
| Longest NOP overlapping a request | 6.39 / 7.85 → 2.01 / 2.39 |
| Longest NOP during scans | 3.50 / 6.22 → 0.75 / 0.81 |
| Worst wake lateness during scans | 4.80 / 7.71 → 2.24 / 2.38 |
| Longest NOP across the whole window | 6.39 / 7.85 → 2.01 / 2.39 |
| Worst wake lateness across the whole window | 5.92 / 7.71 → 3.09 / 3.47 |

Six more pairs fixed the count at three requests and sampled for
6 s, covering all four scans. CI was present in all six pairs.
Times in ms are median / maximum.

| 6 s window | Before → after |
|---|---:|
| Admitted | 18/18 → 18/18 |
| Longest request | 118.76 / 121.14 → 113.53 / 167.51 |
| Longest NOP overlapping a request | 6.21 / 6.39 → 2.38 / 13.78 |
| Longest NOP during scans | 1.01 / 7.44 → 0.95 / 6.92 |
| Worst wake lateness during scans | 2.36 / 8.10 → 2.26 / 13.40 |
| Final scan duration | 594.43 / 1058.45 → 591.43 / 696.22 |
| Longest NOP during the final scan | 0.48 / 7.44 → 0.52 / 5.79 |
| Worst wake lateness during the final scan | 2.18 / 8.10 → 2.20 / 5.96 |
| Longest NOP across the whole window | 6.26 / 7.44 → 2.55 / 13.78 |
| Worst wake lateness across the whole window | 5.74 / 8.10 → 3.74 / 15.93 |

The 13.78 ms NOP in the changed build overlapped a 162.32 ms
request in round two. Two gaps in the compute peer overlapped
that NOP, the longest 1.95 ms. The median peak during requests
fell but the maximum rose.

Pool growth refusals can lead to reuse in a successful fill. The
short runs had 228 → 468 refusals across
3 → 3 boots and the long runs
167 → 185 across 2 → 2
boots. Pressure varies even with the same holder.

### Original driver and timestamped scans

Same [requests and controls](reclaim-batches.md#workload), 2.6 s of
iterations and 3.4 s of sampling. First ten pairs with the original
driver, three per 2 GiB case and two per larger case. All delays in
these two tables are maxima in ms. The request column includes only
overlapping NOPs. The last two columns cover the whole window.

| Case | Admitted | NOP during request | Peer NOP | Wake lateness |
|---|---:|---:|---:|---:|
| Pressured fork | 12/12 → 42/42 | 60.65 → 148.05 | 60.65 → 148.05 | 59.99 → 140.15 |
| 860 MiB | 23/23 → 33/33 | 2.76 → 2.21 | 2.76 → 2.21 | 3.36 → 6.44 |
| 1,840 MiB | 12/12 → 13/13 | 9.25 → 2.27 | 9.25 → 2.27 | 11.36 → 3.13 |
| 3,750 MiB | 6/6 → 6/6 | 6.40 → 2.56 | 6.40 → 2.56 | 5.53 → 3.23 |
| All | 53/53 → 94/94 | 60.65 → 148.05 | 60.65 → 148.05 | 59.99 → 140.15 |

CI was present in 8/10 pairs. The longest request took 116.42 → 148.37 ms.

In another 36 pairs with scan timestamps (six per 2 GiB case, three
per larger case), peers saw the entire last scan in 28/36 → 35/36
boots. CI was present in 29/36 pairs. The same sampling limits apply.

| Case | Admitted | NOP during request | Peer NOP | Wake lateness |
|---|---:|---:|---:|---:|
| Pressured fork | 24/24 → 102/102 | 2.19 → 2.08 | 2.19 → 2.08 | 3.44 → 2.91 |
| 860 MiB | 48/48 → 66/66 | 2.41 → 3.02 | 2.41 → 3.02 | 3.65 → 3.38 |
| 1,840 MiB | 20/20 → 21/21 | 4.62 → 2.59 | 4.62 → 2.59 | 3.25 → 3.34 |
| 3,750 MiB | 9/9 → 9/9 | 6.25 → 2.30 | 6.48 → 2.30 | 7.60 → 3.43 |
| Control fork | 155/155 → 155/155 | 0.28 → 0.29 | 1.41 → 1.57 | 2.35 → 2.27 |
| 800 MiB | 113/113 → 116/116 | 5.54 → 5.15 | 5.54 → 7.56 | 6.80 → 9.04 |
| 860 MiB after unmap | 48/48 → 63/63 | 2.02 → 4.30 | 3.67 → 10.34 | 4.28 → 16.14 |
| All | 417/417 → 532/532 | 6.25 → 5.15 | 6.48 → 10.34 | 7.60 → 16.14 |

With an 810 MiB holder, a scan can repeatedly try to grow the pool
before reusing backed frames. Each attempt can require a fresh
count of the same untouched holder. In the six timed pairs with
pressured forks, the median / maximum of per-boot median scan times
was 750.19 / 769.00 → 80.84 / 81.97 ms. In the control with no holder
it was 32.20 / 32.86 → 32.41 / 32.68 ms.

### Long fork calls with CI active

Both peaks in the original driver came in its third pressured fork
pair. The baseline NOP began 1.89 ms into a 62.51 ms fork and took
60.65 ms. With the change, the NOP began 0.34 ms into a 148.37 ms fork and
took 148.05 ms. The compute peer recorded no gap of 50 µs or more
overlapping either call. The timer peer waited too. No timings
inside those forks are available. This rules out a continuous pause
of the entire guest but does not isolate host scheduling or assign
the extra wait to the new counter. Both peaks exceed the 8 GiB
allocation stall this change addresses.

We kept those observations and repeated the original pressured fork
in four additional alternating pairs under the same spare capacity
rule. A worker was present in 8/8 boots. All requests succeeded
(16/16 → 68/68). Peak peer NOP was 2.32 → 6.70 ms, worst
timer lateness 3.66 → 6.97 ms and largest compute gap
0.21 → 1.16 ms. These extra boots are separate from the 62 pairs.

### Four forks in 2 GiB

Four pairs with the 810 MiB holder and 4.5 s of peer sampling,
covering the entire final 519-block scan. CI was present in 4/4 pairs.
Times in ms are median / maximum over boots.

| 4.5 s window | Before → after |
|---|---:|
| Admitted | 16/16 → 16/16 |
| Longest request | 3.77 / 3.87 → 2.23 / 2.26 |
| Longest NOP overlapping a request | 1.99 / 2.06 → 1.89 / 1.91 |
| Longest NOP during scans | 1.74 / 1.85 → 0.52 / 0.58 |
| Worst wake lateness during scans | 3.34 / 3.59 → 2.23 / 2.34 |
| Final scan duration | 769.84 / 803.37 → 80.61 / 81.17 |
| Longest NOP during the final scan | 1.59 / 1.73 → 0.32 / 0.38 |
| Worst wake lateness during the final scan | 3.18 / 3.59 → 1.70 / 2.12 |
| Longest NOP across the whole window | 1.99 / 2.06 → 1.89 / 1.91 |
| Worst wake lateness across the whole window | 3.34 / 3.59 → 2.23 / 2.34 |

## Doorbell control

Six alternating pairs of `./run.sh incognito=1 _build/tests/hello.bin`.
One million NOPs per mode and 1,000 per batched doorbell.
CI was present in 5/6 pairs. Median (range) in ns per operation.

| Mode | Before → after |
|---|---:|
| Synchronous | 1,169 (1,145–1,330) → 1,162.5 (1,144–1,180) |
| Batched | 6 (6–18) → 6 (5–6) |
