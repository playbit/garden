# 2026-12-17, peer stalls during a Space scan

Compare `b96bb0b4`, which includes [bounded reclamation](reclaim-batches.md),
with a [turn for a waiter](../m3.md#1-threads-and-the-lock) before
resolving a Space fault. Apple M4 Pro, macOS 27.2 with 16 KiB pages,
Garden Linux 7.3.3 with 4 KiB pages, four vCPUs, EL0 without nesting.
Fresh incognito boots on the same shared host at nice 19. The first
build in each pair alternated by round. No paired run was excluded.
Wall times include scheduling. Each arrow goes from baseline to change.
These are observations, with no guaranteed maximum.

## Why a waiter lost hundreds of milliseconds

A scan can lose a grant to eviction between visits to a block. A fault
stops the task. The service thread takes the lock and loads the block.
Although it drops the lock to resume the task, it can win the lock
again at the next fault before a woken peer runs.

In two diagnostic boots per build we timed entry through successful
acquisition in `lock_slow`. Counters recorded completed fills and time
in the full recount of memory promises for pool units. During the
longest wait by the 120 Hz peer before the change, it tried to sleep
on the mutex 184 times. Other threads took the fast path 366 times.
Each row describes one acquisition in the pressured fork workload.

| Longest wait | Elapsed | Fills | Recounts | Time in recounts |
|---|---:|---:|---:|---:|
| Before | 570.60 ms | 364 | 364 | 539.73 ms |
| After | 16.95 ms | 11 | 11 | 17.11 ms |

The counters advance on completion, so a recount can include work
that started before the wait. Under pressure even a free
unit can need fresh backing, so `unit_free` can trigger a recount
before `unit_take` evicts a backed unit. The change leaves those
checks intact. It gives the peer a chance to run between faults.

## Final scan, fully observed

A cell verifies the marker and zeros on 519 blocks, forks a child,
waits for it to end and repeats for four starts. It then verifies all
519 blocks once more. A peer holds 810 MiB of untouched Memory in the
2 GiB guest. Four pairs timed each scan and sampled peers for 4.5 s,
covering every final scan. Times in ms are median / maximum across
boots. Each boot contributes the final scan duration, its longest
overlapping peer NOP and the largest wake lateness for a timer due
during that scan. All 16 forks per build succeeded.

| Final scan | Before → after |
|---|---:|
| Time for the scanner | 762.01 / 819.32 → 754.16 / 754.82 |
| Longest peer NOP | 481.40 / 555.10 → 5.11 / 5.85 |
| Longest wake lateness | 686.96 / 762.25 → 8.54 / 13.18 |
| At least two periods late / due | 353/367 → 0/353 |

## Repeat of the original benchmark

In the [same workloads](reclaim-batches.md#workload) the driver starts
iterations for 2.6 seconds. Peers sample for 3.4 seconds. One peer calls
NOP every 250 µs when runnable. Another waits for 408 deadlines at
120 Hz. The third checks gaps between counter reads. NOPs and compute
gaps shorter than 50 µs are omitted. Both builds use ordinary images
without internal timing probes. Samples come from the cells.

First we ran ten pairs using the original driver, three each
for the 2 GiB cases and two each for 4 and 8 GiB. Times are the largest
individual delays in ms anywhere in the sampling window. Late counts
use two periods (16.67 ms). The number of requests varies with elapsed
time. Each deadline counts separately even if a single stall spans many.

| Request | Admitted | Peer NOP | Wake lateness | Late / due |
|---|---:|---:|---:|---:|
| Pressured fork | 12/12 → 12/12 | 669.44 → 5.67 | 742.44 → 17.64 | 1059/1224 → 1/1224 |
| 860 MiB | 24/24 → 24/24 | 202.49 → 5.00 | 241.03 → 8.27 | 636/1224 → 0/1224 |
| 1,840 MiB | 14/14 → 14/14 | 247.45 → 6.22 | 243.66 → 4.79 | 454/816 → 0/816 |
| 3,750 MiB | 8/8 → 8/8 | 211.83 → 7.33 | 327.76 → 6.67 | 558/816 → 0/816 |
| All | 58/58 → 58/58 | 669.44 → 7.33 | 742.44 → 17.64 | 2707/4080 → 1/4080 |

Within requests, the largest overlapping NOP was 7.33 → 7.33 ms.
The caller itself waited up to 110.69 → 108.79 ms.
The largest recorded compute gap during sampling was 0.14 → 0.09 ms.
All requests fit within the sampling windows in this series.

Next, 36 pairs with scan timestamps in the driver, six per 2 GiB
case and three each for 4 and 8 GiB. These use the same 3.4 s sampling
window. The peer intervals fully contained the last scan in
30/36 → 27/36 boots. The table covers the whole sampling window,
including partial scans. One 8 GiB boot with the change also ended
peer sampling before all requests finished. All admissions count.
Units and columns match the original driver table.

| Request | Admitted | Peer NOP | Wake lateness | Late / due |
|---|---:|---:|---:|---:|
| Pressured fork | 24/24 → 24/24 | 719.59 → 6.41 | 752.83 → 13.71 | 2091/2448 → 0/2448 |
| 860 MiB | 48/48 → 48/48 | 235.19 → 5.49 | 255.66 → 9.16 | 1286/2448 → 0/2448 |
| 1,840 MiB | 21/21 → 21/21 | 150.27 → 5.16 | 244.62 → 4.42 | 651/1224 → 0/1224 |
| 3,750 MiB | 12/12 → 12/12 | 186.24 → 23.98 | 395.92 → 17.88 | 813/1224 → 1/1224 |
| Control fork | 156/156 → 156/156 | 179.06 → 1.30 | 199.74 → 4.31 | 283/2448 → 0/2448 |
| 800 MiB | 120/120 → 122/122 | 154.52 → 3.25 | 173.98 → 3.78 | 349/2448 → 0/2448 |
| 860 MiB after unmap | 50/50 → 52/52 | 233.86 → 5.01 | 229.24 → 9.11 | 1332/2448 → 0/2448 |
| All | 431/431 → 435/435 | 719.59 → 23.98 | 752.83 → 17.88 | 6805/14688 → 1/14688 |

Among deadlines due during scans, 7619/8743 → 21/8833 were at
least one period late and 6799/8743 → 1/8833 at least two.
The lock handoff allows any registered contender to win. Several
other threads can still run before a particular waiter.

## Doorbell control

Six alternating pairs of `./run.sh incognito=1 _build/tests/hello.bin`,
one million NOPs per mode and 1,000 per batched doorbell.
Median (range) in nanoseconds per operation.

| Mode | Before → after |
|---|---:|
| Synchronous | 1,034 (1,026–1,038) → 1,033.5 (1,031–1,039) |
| Batched | 5 (5–5) → 5 (5–6) |
