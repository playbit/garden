# 2026-12-17, block pool reclamation and stalls in other cells

On top of [the first reclamation check](pool-reclaim.md), compare
Garden `e8e02530` with [bounded reclamation](../m6.md#5-cells-at-run-time).
Apple M4 Pro, macOS 27.2 with 16 KiB pages, Garden Linux 7.3.3
with 4 KiB pages, four vCPUs, EL0 cells without nesting. Fresh
incognito boots at nice 19. The two series ran in succession on
the same shared machine. Background work overlapped some early
baseline runs. Wall times include Linux and host scheduling.

## Workload

One cell writes 42 to the start of block 1 of a Space and commits
synchronously. It checks the marker and zeros in blocks 1–519 in a
2 GiB guest before each call, then drops the object or waits for the
child to exit. It checks the bytes again at the end. One variant
unmaps before requesting Memory and remaps afterwards. A peer holds
810 MiB of untouched Memory during the pressured fork and both 860 MiB
cases. The control forks the same child without this pressure. The
800 MiB case also has no holder. In 4 and 8 GiB guests the cell reads
1,023 and 1,979 blocks and asks for 1,840 and 3,750 MiB with 1,800 and
3,750 MiB held respectively.

Three peers run for 3.4 seconds. One calls NOP every 250 µs when
runnable, one waits for 408 deadlines at 120 Hz and one, also the
holder, reads the counter in a loop. Timings use the 24 MHz virtual
counter. The driver starts iterations for 2.6 seconds, with pauses
before and after each call. Faster iterations mean more requests.
Each table includes refusals. All measured requests fit within the
three peers' sampling windows.

Read each arrow as baseline → candidate. Times are milliseconds.
Peer NOP is the longest single synchronous call overlapping a request.
Wake lateness is measured at the cell for deadlines due during the
request. The last column counts deadlines at least two 120 Hz periods
late. The benchmark measures response time
without rendering frames.

## Instrumented runs

Six boots per 2 GiB case in alternating case order and three per larger
case, 36 boots per build. Temporary counters around `space_reclaim`
recorded returned units and elapsed time in memory until shutdown.
One candidate 800 MiB run overlapped a CI worker. We excluded that
boot and repeated it.

| Request | Admitted | Caller, median / max | Peer NOP, max | Wake lateness, max | ≥16.67 ms late / due |
|---|---:|---:|---:|---:|---:|
| Child control | 154/154 → 156/156 | 0.17 / 0.37 → 0.14 / 0.29 | 0.34 → 0.28 | 0.13 → 0.10 | 0/1 → 0/2 |
| Child under pressure | 12/24 → 24/24 | 2.48 / 3.00 → 3.39 / 3.73 | 2.98 → 1.96 | 2.57 → 2.72 | 0/9 → 0/16 |
| 800 MiB | 124/124 → 120/120 | 4.08 / 7.89 → 4.98 / 5.20 | 7.73 → 3.43 | 5.76 → 3.87 | 0/66 → 0/70 |
| 860 MiB | 48/48 → 48/48 | 27.29 / 29.20 → 25.78 / 28.82 | 29.16 → 4.99 | 28.33 → 5.91 | 67/162 → 0/150 |
| 860 MiB after unmap | 41/56 → 50/50 | 25.51 / 35.85 → 24.51 / 25.88 | 36.39 → 4.78 | 33.16 → 5.00 | 50/132 → 0/146 |
| 1,840 MiB | 11/21 → 21/21 | 54.39 / 57.70 → 50.47 / 54.74 | 57.49 → 6.54 | 57.03 → 4.78 | 97/139 → 0/127 |
| 3,750 MiB | 5/10 → 12/12 | 114.09 / 116.89 → 106.42 / 115.77 | 116.88 → 8.21 | 115.16 → 7.14 | 119/138 → 0/155 |

Across all cases, admissions were 395/437 → 431/431. The longest single
reclamation pass took 108.73 → 2.52 ms. The largest number of units in
one pass was 1,829 → 32.
The maximum sum of reclamation times for one caller was 110.97 → 103.14 ms.
Time between batches is excluded from this sum. The caller still
waits for the full operation. Deadlines at least one 120 Hz period
late fell from 453/647 to 0/666. Those at least two periods late
fell from 333/647 to 0/666.
The busy peer recorded counter gaps of at least 50 µs. Its largest
overlapping gap was 1.05 → 0.08 ms.

## Without internal probes

Three boots each for the two 2 GiB cases and two each for the larger
guests. Admissions were 43/58 → 58/58. One-period misses were
223/271 → 0/270, two-period misses 177/271 → 0/270.

| Request | Admitted | Caller, median / max | Peer NOP, max | Wake lateness, max | ≥16.67 ms late / due |
|---|---:|---:|---:|---:|---:|
| Child under pressure | 6/12 → 12/12 | 2.44 / 2.99 → 3.41 / 3.69 | 2.95 → 2.03 | 2.68 → 2.12 | 0/2 → 0/6 |
| 860 MiB | 23/24 → 24/24 | 27.08 / 28.03 → 25.56 / 27.44 | 28.02 → 4.66 | 26.08 → 5.00 | 26/74 → 0/73 |
| 1,840 MiB | 9/14 → 14/14 | 53.22 / 54.78 → 50.52 / 52.80 | 54.79 → 4.76 | 53.85 → 5.84 | 60/88 → 0/84 |
| 3,750 MiB | 5/8 → 8/8 | 112.29 / 117.17 → 108.55 / 114.10 | 117.00 → 8.62 | 113.92 → 5.79 | 91/107 → 0/107 |

## Scope and pressure checks

Fifteen baseline refusals after unmapping came from one boot with
an 862 MiB share. They occurred before reclamation. In an intermediate
build that checked per-CPU lists only at final admission, the same
issue cost four requests on a boot with an 860 MiB share. In a separate
diagnostic boot, Linux had 65,256 KiB on per-CPU free lists. Including
them in the startup estimate gave 1,786 MiB instead of 1,723 MiB before
the share split. The candidate uses this estimate at boot and at final
admission. Both builds subtract outstanding promises and keep 32 MiB.

In a separate boot of each guest size two cells held both
allocations concurrently. They wrote and verified one byte per
4 KiB page of 810 + 860, 1,800 + 1,840 and 3,750 + 3,750 MiB.

The tables isolate the requests. Across entire boots, including the
Space scans, peak NOP time was 785.04 → 584.88 ms and peak wake
lateness was 777.13 → 773.11 ms. Long waits outside the requests
remain. A limit on units per batch gives no wall-clock guarantee.

## Ordinary doorbell control

Six alternating pairs of `./run.sh incognito=1 _build/tests/hello.bin`
on the uninstrumented images, one million NOPs per mode per boot,
1,000 per batched doorbell. Median and range in ns per operation.

| Mode | Baseline | Candidate |
|---|---:|---:|
| Synchronous | 1,030.5 (1,027–1,033) | 1,030 (1,028–1,030) |
| Batched | 5 (5–5) | 5 (5–6) |
