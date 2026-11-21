# 2026-11-20, reclaimable live coroutine buffer tails, repeat creation and sibling quota

A worker appends 2,048 records of 512 bytes to its own buffer, then its
caller awaits it. On the next invocation the previous aliases can serve
the new buffer. The runtime claims each page before the first append
that reaches it. Under quota pressure, the supervisor can revoke just
the unused suffix while the cell is stopped.

The usual M5 Max (Mac17,7, 18 CPUs), macOS 27.2. Linux 7.3.3 used
4 KiB pages in a 2 GiB VM with four vCPUs and nesting disabled. All
boots used the same runner and kernel and a fresh store. The three
builds were merged main `14e341ac` (eager tail revoke), historical
`522ccb54` (whole-mapping reuse), and `9654d315` (live-tail reclaim).
Each guest used its own production runtime and matching supervisor.

Six rounds of `src/tests/cocache.g` ran all six orders of the three
builds. Per boot, each workload warms the slot once, then times
creation, work and await. The 1 MiB workloads time 32 workers each.
The tables report medians across boots and speedups as medians of
within-round ratios computed before rounding. Four independently
cool-started, alternating pairs of stock `tests/hello` compared main
and the prototype. Hello times a million synchronous NOPs and then a
million NOPs in batches of 1,000.

Admission required nominal thermal pressure, a hottest die reading of
at most 50 °C, one-minute load at most 6 and at least 80% CPU idle
over 15 seconds. Each accepted boot stayed within 52 °C and load 6
at the sampled points and averaged at least 75% CPU idle. The full
round was excluded if a member missed a gate or had no usable CPU
idle reading.

### Coroutine reuse

| Create, run and await | Main, eager revoke | Historical whole-stack reuse | Reclaimable tail (range) | Main / reclaimable, paired |
|---|---:|---:|---:|---:|
| Empty worker | 13.31 ns | 14.51 ns | 13.12 ns (12.61–14.20) | 1.01× |
| Append 2 KiB | 73.73 ns | 71.45 ns | 71.94 ns (71.61–71.94) | 1.03× |
| Append 1 MiB | 235.14 µs | 16.03 µs | 16.23 µs (15.94–16.35) | 14.47× |
| Append 2 KiB after 1 MiB | 73.40 ns | 72.91 ns | 73.57 ns (69.98–74.22) | 1.01× |
| Append 1 MiB and explicitly trim | 232.15 µs | 238.79 µs | 241.61 µs (227.04–251.06) | 0.96× |

All six 1 MiB comparisons favored the prototype, by 14.14–15.20×.
The historical policy kept the entire old mapping charged to its next
worker. Relative to that control, the new policy took 0.265 µs longer
at the median of the paired differences (−0.552 to +0.560 µs). The
complete guest took 275 supervisor events on main and 143
with either reuse policy in every accepted boot.

Four attempted triples were excluded because their Mach CPU counters
did not advance across one short boot. In the six accepted triples the
hottest die sensor read 40.6–42.8 °C, one-minute load was 2.59–4.81,
each boot averaged 83.4–92.0% CPU idle, and thermal pressure stayed
nominal.

### Stock NOPs

| Per NOP | Main, eager revoke | Reclaimable tail | Prototype minus main, paired |
|---|---:|---:|---:|
| Synchronous | 24.59 µs (24.27–25.16) | 24.69 µs (24.58–25.30) | +0.25 µs (−0.58 to +0.73) |
| Batched | 28.5 ns (28–31) | 29.5 ns (28–31) | +1 ns (−2 to +2) |

All four pairs passed the gates. Across the eight boots, the hottest
sensor read 41.6–50.5 °C, one-minute load was 2.74–5.86, and mean
CPU idle per boot was 82.1–86.0%, with nominal thermal pressure.
Every boot recorded 1,001,037 supervisor events. The stock benchmark
reports whole nanoseconds per batched NOP. These pairs give no
evidence of the earlier 28 to 45 ns gap.

### Where the time and quota went

A separate instrumented guest counted stack map and unmap requests
only within the timed windows, after warmup. The 32 repeated 1 MiB
workers issued 95 maps and 32 unmaps on main, and zero of either on
the prototype. The prototype still issued 95 maps and 32 unmaps when
the workers explicitly trimmed. These counts exclude warmup, test
output, and unrelated supervisor calls.

In a 222 MiB share, `src/tests/coshare.g` kept a 24 MiB worker live.
A sibling’s 190 MiB Memory request was refused on all 32 attempts.
With 16 KiB live in the next invocation, the same request succeeded
while the worker waited. The kernel reported 6,140 aliases removed
above byte 20,480. Five 4 KiB pages covered the 8-byte header and the
live integers. Each removed alias credited 16 KiB, releasing 95.9375 MiB
of quota. The owner’s private backing stayed charged. The owner verified
the live prefix while its sibling held the allocation, then regrew to
24 MiB and checked all 3,145,728 integers. Disabling only positive-offset
pressure revocations made the live-prefix request fail. After retirement
the kernel removed all 6,145 aliases and the sibling again obtained
190 MiB.

Run `./run.sh incognito=1 _build/tests/cocache.g.bin` for the workload,
`./run.sh incognito=1 _build/tests/coshare.g.bin` for the sibling
protocol, and `./run.sh incognito=1 _build/tests/cotail.g.bin` for the
same-cell and scope-handoff regressions.
