# 2026-12-18, fork diagnostics and peer latency

On pbmini2, compare `36c0b4f1f` with Bedrock reporting starts and exits
outside its lock, then with the Mac runner buffering console output too.
M4 Pro, 48 GiB, macOS 27.2, 16 KiB host pages. Garden Linux 7.3.3,
4 KiB pages, four vCPUs, 2 GiB, EL0 processes, no nesting.
Use disposable incognito boots at nice 19. Alternate which build goes
first each pair. Check for a CI worker at launch and return. A worker
can change load during a boot. These samples give no latency bound.

## Which part of fork waited

The [earlier 148.05 ms NOP](space-recount.md#long-fork-calls-with-ci-active)
started 0.34 ms into a 148.37 ms fork. It has no internal timestamps.
Repeat that workload with an in-memory trace of the parent's admission,
task launch, mapping, diagnostic and publication, printed after the run.
Across 24 boots started with CI active, 387 forks, the worst overlapping
NOP took 12.17 ms during a 14.55 ms fork. Admission including recovery
took 5.99 ms, the clone 0.72 ms and the write for the start line 7.72 ms.
The console record lock itself took under 1 µs. The first attempt at
instrumentation failed before any usable samples.

To isolate that write, pipe the runner's output, read through the boot
channel announcement, fill the pipe from a second writer and stop
reading for 475 ms. This covers the first fork after the initial scan.
Only the output sink changes. In four traced boots the write itself took
144.82–154.20 ms of a 147.19–156.23 ms fork. The longest overlapping
NOPs took 146.72–155.96 ms. The original CI run wrote to a file.
This reproduces the mechanism and scale without establishing what held
up the host in that run.

## Full output pipe

The driver reads 519 blocks of 2 MiB, forks a child, waits for its end
and repeats for 2.6 seconds. An 810 MiB Memory object adds pressure.
Peers sample a NOP every 250 µs, a 120 Hz deadline and a compute-only
loop for 3.4 seconds. Record NOPs and compute gaps from 50 µs up.
The NOP metric includes the whole call, even when only part overlaps
a fork. Wake lateness is time from the deadline to observed return.

Four uninstrumented pairs per comparison. The first fork's duration
and the largest NOP and timer delay starting in the 200 ms from that
fork's start, ranges over boots in ms.

| Build | First fork | NOP | Timer |
|---|---:|---:|---:|
| Original, first series | 148.97–158.67 | 148.50–158.47 | 141.51–158.53 |
| Bedrock only | 1.93–2.09 | 1.53–1.77 | 1.72–150.27 |
| Original, second series | 143.48–158.40 | 142.96–157.92 | 140.31–150.25 |
| Bedrock and runner | 2.04–2.30 | 1.59–8.85 | 1.41–11.01 |

No worker at launch in the first series. The Bedrock change alone
freed the lock, but the timer still lost about 150 ms in three boots.
[Linux waits for the console buffer with interrupts disabled](../vzrun.md#8-the-time-port).
A bounded socket lets the VM service return the buffer while the Mac
writer waits for stdout. A long enough stream can still fill the socket.
The child reports before running, so it can still wait for the console.

In the second series a worker was present at 5/8 launches. Over the
whole window, median / worst per-boot maximum in ms and totals.

| Metric | Original | Both changes |
|---|---:|---:|
| Forks admitted | 64/64 | 56/56 |
| Longest fork | 154.67 / 158.40 | 2.21 / 14.30 |
| Peer NOP | 154.38 / 157.92 | 1.88 / 8.85 |
| Wake lateness | 150.04 / 150.25 | 2.33 / 16.90 |
| Compute gap | 0.60 / 2.92 | 0.07 / 10.93 |
| At least one 120 Hz interval late | 72/1,632 | 11/1,632 |
| At least two intervals late | 66/1,632 | 1/1,632 |

The worst patched boot completed five forks and also had the largest
compute gap. The other three completed 17 each. Counts vary with how
many scans finish. Every admitted child produced a start followed by
its exit in these runs.

## With ordinary output

With the 810 MiB holder, eight alternating pairs. A CI worker was
present before and after every boot. Allow boots regardless of CPU
load in this series, with at least 16 GiB free, inactive or speculative.
Host idle at launch ranged from 14% to 69%. All fork calls were covered.
Median / worst of the per-boot maxima in ms, or totals.

| Metric | Original | Both changes |
|---|---:|---:|
| Forks admitted | 129/129 | 121/121 |
| Longest fork | 2.50 / 30.96 | 2.32 / 14.85 |
| NOP overlapping a fork | 2.08 / 21.75 | 1.96 / 5.02 |
| Worst lateness for deadlines during forks | 22.09 | 3.88 |
| At least one interval late during forks | 2/37 | 0/35 |
| All NOPs | 2.08 / 21.75 | 1.96 / 7.66 |
| All wake lateness | 2.35 / 22.09 | 2.35 / 44.41 |
| Compute gap | 0.06 / 13.06 | 0.44 / 15.25 |
| At least one interval late overall | 4/3,264 | 13/3,264 |

The overall timer tail got worse. No fork overlapped the 44.41 ms
late wake or came within 70 ms of it. The compute peer had a 15.25 ms
gap during that wait. CI loads were unequal, and these maxima do not
establish a change in timer performance outside forks.

Four pairs without the holder, same driver with stdout going to a file.
CI present at 4/8 launches. The NOP and timer tails were worse in the
patched series. The patched boot with the largest NOP completed seven
forks and also recorded a 9.06 ms compute gap. The other boots completed
26 each. Median / worst per-boot maximum in ms.

| Metric | Original | Both changes |
|---|---:|---:|
| Forks admitted | 104/104 | 85/85 |
| Longest fork | 0.30 / 0.43 | 0.20 / 2.57 |
| NOP overlapping a fork | 0.22 / 0.27 | 0.16 / 3.46 |
| Wake lateness | 1.88 / 2.14 | 2.09 / 8.54 |

All series except the eight CI pairs required at least 60% host idle at the
pre-boot sample and 16 GiB of free, inactive or speculative pages.
This leaves room for load to change between the sample and the run.

## Four forks and the last scan

Four pairs, four forks per boot with the holder, 4.5 seconds of peer
sampling. CI present at 2/8 launches. All final scans covered. Both
builds admitted 16/16. Median / worst per-boot maximum in ms.

| Metric | Original | Both changes |
|---|---:|---:|
| Longest fork | 2.11 / 2.23 | 1.98 / 2.08 |
| NOP overlapping a fork | 1.80 / 1.89 | 1.65 / 1.70 |
| Final scan duration | 81.88 / 82.42 | 83.13 / 85.43 |
| Final scan NOP | 0.32 / 0.36 | 0.44 / 0.56 |
| Final scan wake lateness | 1.90 / 1.98 | 1.94 / 2.03 |

## Doorbell control

Six pairs of `./run.sh incognito=1 _build/tests/hello.bin` without CI.
Synchronous median (range) 1,060 (1,047–1,068) → 1,054 (1,050–1,062)
ns. Batched 5 (5–6) → 5 (5–5) ns per op. With both changes, two
concurrent hellos took 1.503 s (1,240 and 1,245 ns synchronous, 10 and
8 ns batched). Two serial boots took 1.335 and 1.327 s (1,078 and
1,076 ns synchronous, both 5 ns batched).

## Repeat after review

The primary pairs above preceded two review fixes. EXIT now refuses a
racing stop, and the runner exits directly if its console cannot drain.
Repeat against the same baseline with those fixes in `28c0031a4`.
CI workers were present before and after every boot. Maxima in ms.

| Four pairs each | Full pipe | Ordinary output with holder |
|---|---:|---:|
| Admitted | 61/61 → 68/68 | 66/66 → 40/40 |
| Longest fork | 157.63 → 2.59 | 2.69 → 13.47 |
| NOP overlapping a fork | 157.27 → 2.00 | 2.24 → 4.82 |
| All NOPs | 157.27 → 2.00 | 2.38 → 11.55 |
| All wake lateness | 150.27 → 2.29 | 8.49 → 96.53 |
| Compute gap | 5.04 → 0.15 | 6.09 → 67.02 |

With ordinary output the direction reversed. Worst lateness for a timer
due in a fork rose from 2.28 to 17.63 ms. Host idle at launch ranged
from 0 to 66%. A separate low-priority runner build overlapped part of
this series. The 96.53 ms timer delay fell between forks and included
the compute peer's 67.02 ms gap. The blocked pipe shows a repeatable
improvement. The ordinary-output runs do not show a consistent speedup.

Three additional hello pairs with CI had synchronous medians of
1,184 → 1,178 ns (ranges 1,165–1,693 and 1,177–1,184) and batched
medians of 6 → 6 ns (6–10 and 5–6).
