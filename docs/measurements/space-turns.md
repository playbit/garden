# 2026-12-18, waiting for the Bedrock mutex during Space scans

On top of [the first handoff for faults](space-scan.md), compare
`308b42e4` with [one slow acquisition per registered contender](../m3.md#1-threads-and-the-lock).
Apple M4 Pro, macOS 27.2 with 16 KiB pages, Garden Linux 7.3.3 with
4 KiB pages, four vCPUs, EL0 without nesting. Fresh incognito boots
on the same shared machine at nice 19. The build going first alternated
by round. No benchmark boot was excluded.
Times include scheduling. Each arrow goes from baseline to change.
These are observed delays, with no guaranteed upper bound.

## What took 24 ms

In the earlier 8 GiB run the 23.98 ms peer NOP began 3,329.66 ms
into the driver's run, during its fourth scan. The preceding allocation
had completed. The longest single fill took 6.06 ms. Nearby NOPs took
about 6, 12, 18 or 24 ms. That run did not trace mutex acquisitions.

In a separate diagnostic boot with a 3,820 MiB holder, a single slow
acquisition by the NOP peer took 30.54 ms. Five fills finished during
that wait. Five full recounts of memory promises took 30.40 ms,
including 30.04 ms measuring residency of large shared mappings.
Counters advance at completion and can include work already underway.
At the limit, a free pool unit can need fresh backing. Admission checks
what is still owed before falling back to an already backed frame.

These diagnostic images had timing counters and extra probe binaries
in the initramfs. Their samples are separate from the comparisons.

The scanner could repeatedly resume after a different peer acquired
the lock. Even with no pool recounts during the wait, a timer peer in
a diagnostic boot with a 3,750 MiB holder waited 10.29 ms across
25 fills. The new turn counts registered contenders once. A late
arrival can win without adding to that count. Allocation and residency
checks are unchanged.

## Extra pressure in the 8 GiB guest

Six pairs repeat the [large scan](reclaim-batches.md#workload) with
the holder increased from 3,750 to 3,820 MiB. The driver checks blocks
1–1,979 and still requests 3,750 MiB. Time in ms is median / maximum
of each boot's worst sample. A NOP counts in full when it overlaps a
scan. The timer counts when due inside a scan.

All requests fit in the 3.4 s sampling window. Peers observed the
whole final scan in 4/6 baseline and 3/6 changed boots. The least
coverage by any peer was 40.2% and 83.0%, respectively. Partial
scans contribute only observed samples.

| During scans | Before → after |
|---|---:|
| Longest peer NOP | 2.55 / 29.51 → 3.47 / 6.22 |
| Worst 120 Hz wake lateness | 26.65 / 58.95 → 4.75 / 7.59 |
| Deadlines at least two periods late / due | 40/1974 → 0/2000 |
| Worst individual fill over the boot, maximum | 6.24 → 6.45 ms |

Across the whole sampling interval, longest NOP 29.51 → 7.56 ms
and worst wake lateness 58.95 → 7.59 ms. Admissions
18/18 → 17/17. The number of iterations depends on elapsed time.
The baseline refused pool growth in two boots and the change in
three (116 → 194 refusals). A refusal can lead to reuse within a
successful fill. The median of the six per-boot NOP peaks rose
even as the worst delay fell.

### Follow-up with the entire fourth scan in view

Because the standard window could end early, we ran six more pairs
with the same 3,820 MiB holder. The driver made exactly three
3,750 MiB requests. Peers sampled for 6 s with space for twice as
many observations. All four scans in every boot finished inside
this window. Admissions 18/18 → 18/18. Times in ms are the median /
maximum of each boot's measurement.

| 8 GiB guest | Before → after |
|---|---:|
| Longest NOP over all scans | 1.88 / 30.06 → 1.05 / 6.63 |
| Worst wake lateness over all scans | 17.10 / 25.20 → 2.35 / 7.69 |
| Fourth scan duration | 581.86 / 1,249.65 → 575.07 / 1,229.34 |
| Longest NOP during fourth scan | 0.89 / 24.29 → 0.45 / 6.63 |
| Worst wake lateness during fourth scan | 4.53 / 18.24 → 2.04 / 7.69 |
| At least two periods late / due during fourth scan | 3/496 → 0/491 |

Over all 6 s, the longest NOP was 30.06 → 7.98 ms and worst
wake lateness 25.20 → 7.69 ms. Deadlines at least one period
late 108/4320 → 0/4320. Refusals to grow the pool totaled
210 → 262. Two boots per build accounted for all the refusals.
The slowest fourth scans came in different rounds, so the maxima
compare the two series. The follow-up is separate from the original
56 pairs.

## Same workloads and sampling windows

Use the [same probes](space-scan.md#repeat-of-the-original-benchmark).
The driver starts iterations for 2.6 s. Peers sample for 3.4 s. One
calls NOP every 250 µs when runnable, one waits for 408 deadlines
at 120 Hz and one checks counter gaps. NOPs and gaps below 50 µs
are omitted. Guest images have no diagnostic counters added.
All requests fell within the sampling windows. The tables give peak
delays in ms across the whole sampling window.
Each deadline at least two periods late (16.67 ms) counts separately.

Ten pairs with the original driver, three for each 2 GiB case and
two for each larger case.

| Request | Admitted | Peer NOP | Wake lateness | Late / due |
|---|---:|---:|---:|---:|
| Pressured fork | 12/12 → 12/12 | 6.18 → 2.06 | 23.58 → 3.66 | 2/1224 → 0/1224 |
| 860 MiB | 24/24 → 24/24 | 5.71 → 1.88 | 19.00 → 3.30 | 1/1224 → 0/1224 |
| 1,840 MiB | 14/14 → 14/14 | 5.53 → 4.49 | 10.32 → 3.22 | 0/816 → 0/816 |
| 3,750 MiB | 7/7 → 7/7 | 7.62 → 6.57 | 30.09 → 7.71 | 4/816 → 0/816 |
| All | 57/57 → 57/57 | 7.62 → 6.57 | 30.09 → 7.71 | 7/4080 → 0/4080 |

Within these requests, longest overlapping peer NOP
7.62 → 6.57 ms. The caller itself waited up to
116.36 → 113.55 ms. The largest compute gap during sampling
was 0.18 → 0.08 ms.

Another 36 pairs use driver timestamps around scans. Six pairs per
2 GiB case and three each for 4 and 8 GiB. The sampling window covered
the complete final scan in 30/36 → 30/36 boots. Partial scans
contribute only samples observed in the window.

| Request | Admitted | Peer NOP | Wake lateness | Late / due |
|---|---:|---:|---:|---:|
| Pressured fork | 24/24 → 24/24 | 6.22 → 2.18 | 16.57 → 3.65 | 0/2448 → 0/2448 |
| 860 MiB | 48/48 → 48/48 | 5.69 → 1.97 | 15.61 → 3.67 | 0/2448 → 0/2448 |
| 1,840 MiB | 21/21 → 21/21 | 5.56 → 4.57 | 17.96 → 3.78 | 1/1224 → 0/1224 |
| 3,750 MiB | 9/9 → 9/9 | 5.76 → 7.37 | 26.35 → 5.98 | 6/1224 → 0/1224 |
| Control fork | 156/156 → 157/157 | 1.30 → 0.80 | 4.99 → 2.06 | 0/2448 → 0/2448 |
| 800 MiB | 122/122 → 122/122 | 3.25 → 1.67 | 3.90 → 2.22 | 0/2448 → 0/2448 |
| 860 MiB after unmap | 48/48 → 49/49 | 6.97 → 2.92 | 16.10 → 4.26 | 0/2448 → 0/2448 |
| All | 428/428 → 430/430 | 6.97 → 7.37 | 26.35 → 5.98 | 7/14688 → 0/14688 |

In these three 8 GiB pairs the peak NOP during scans was
2.28 → 0.96 ms. The largest NOP overlapping
an allocation in those same boots rose from 5.76 to 7.37 ms.
The original driver saw the opposite direction. The sample does
not establish a change in allocation delays.

## Fully observed final scan in the 2 GiB guest

Four pairs with four forks, a peer holding 810 MiB throughout the last
519-block scan and 4.5 s of sampling. Admissions 16/16 → 16/16.
Times in ms are median / maximum across boots.

| Final scan | Before → after |
|---|---:|
| Scan duration | 718.24 / 781.09 → 720.54 / 743.93 |
| Longest overlapping peer NOP | 4.15 / 4.82 → 1.51 / 1.61 |
| Worst wake lateness | 7.33 / 8.45 → 3.29 / 3.39 |
| Deadlines at least two periods late / due | 0/352 → 0/346 |

## Original 56 pairs

Over the four series, all requests succeeded (519/519 → 520/520).
Of 23,376 deadlines per build, 228 → 0 were at least one period
late and 54 → 0 at least two. The longest compute gap was
0.18 → 0.12 ms. These probes measure response times without drawing.

## Doorbell control

Six alternating pairs of `./run.sh incognito=1 _build/tests/hello.bin`.
One million NOPs per mode and 1,000 per batched doorbell. Median
(range) in nanoseconds per operation.

| Mode | Before → after |
|---|---:|
| Synchronous | 1,033.5 (1,026–1,052) → 1,033.5 (1,025–1,056) |
| Batched | 5 (5–5) → 5 (5–5) |
