# 2026-12-18, CI parallelism and 120 Hz peer wake lateness

pbmini2, 14-core M4 Pro, 48 GiB, macOS 27.2, 16 KiB Mac pages.
Garden `5f81239f0`, Linux 7.3.3, 4 KiB guest pages, four vCPUs, 2 GiB,
EL0, no nesting. Incognito, ordinary console output. The probes and
replayed jobs ran at nice 19. Registered CI jobs kept their usual priority.

## Where the time went

The [96.53 ms wake](fork-delay.md#repeat-after-review) fell in the
parent's sweep and sleep between forks. The compute cell stopped making
progress for 67.02 ms and the next fork began 146.66 ms after the
missed deadline. Both CI slots were busy at the samples before and
after the boot. That run has no trace inside the timer thread.

In a diagnostic image, timestamp the timed wait, its return and
reacquisition of Bedrock's lock. Record lock holds over 0.5 ms in memory.
On each vCPU pin a separate FIFO priority 1 thread that sleeps for
1 ms and records returns over 0.4 ms late. Print after sampling. In
eight boots with active CI workers the largest wake delay was 10.54 ms.

Replay two copies of the Tests host step together. In five diagnostic
boots the worst wake was 125.84 ms late between forks. The thread
started waiting 8.24 ms before the deadline. It returned 112.02 ms
late, took another 13.81 ms to reacquire the lock and the cell resumed
0.01 ms later. No recorded long lock hold intersected that wait.
A compute gap of 134.67 ms ended as the timed wait returned. Each
vCPU's timer also ran late, with individual delays overlapping the
missed interval by 30.58, 92.41, 112.02 and 102.59 ms. The host had
up to 27 runnable Clang processes in that boot.

This reproduces guest scheduling delays under host CPU contention.
It cannot identify the precise scheduling history of the earlier wake.
Two runner slots each used all 14 CPUs as their make job count.
The language tests also start their own parallel shells outside make's
jobserver. Budget five jobs per slot at each level to allow for four
vCPUs. Other work can still compete with the VM.

## Replaying both slots

Restore the same uninstrumented image for both settings. Start two
fresh checkouts with `_build/lang` built, as after the formatting step.
Run `CI=true gmake -j14 test-host test-lang-docs` in both, or use
`-j5` and export `GARDEN_TEST_JOBS=5`. Run ten consecutive boots
starting during compilation, then let both jobs finish. Repeat in
reverse order, 14 / 5 / 5 / 14. Sample host processes about every
0.2 s. No additional registered CI worker was observed in these four
runs. A separate exploratory eight-boot run at five workers overlapped
live CI and another diagnostic VM. It peaked at 29.90 ms and is
excluded from this comparison.

In each boot, the parent reads one byte from each of 519 Space blocks
and forks, waiting for each child to exit. It repeats for 2.6 s with
short sleeps. Three peers measure NOPs every 250 µs, gaps in a compute
loop holding an 810 MiB object, and 408 absolute deadlines at 120 Hz.
Count each late deadline, including those passed during a single
stall. Record NOPs and compute gaps of at least 50 µs.

All 40 boots completed. Both host jobs were still running at the last
boot of each run. Peak sampled runnable Clang counts in order were
27 / 11 / 11 / 28. Both jobs finished after approximately 58.95 /
60.32 / 59.80 / 58.58 seconds respectively.

| 20 boots per setting | 14 workers | 5 workers |
|---|---:|---:|
| Forks admitted | 245/245 | 244/244 |
| Wake lateness median / p99 / max (ms) | 0.82 / 14.99 / 83.08 | 0.79 / 3.67 / 19.43 |
| At least one frame late | 180/8,160 | 14/8,160 |
| At least two frames late | 68/8,160 | 1/8,160 |
| At least one frame late between forks | 62/4,943 | 4/5,223 |
| Worst wake between forks (ms) | 45.12 | 9.73 |

Between forks means the deadline and the return both fell after a
fork returned and before the next fork began. The 83.08 ms maximum
was due during a fork. The original 96.53 ms and diagnostic 125.84 ms
observations are outside these pairs.

| Median / worst per-boot maximum (ms) | 14 workers | 5 workers |
|---|---:|---:|
| Wake lateness | 4.88 / 83.08 | 3.43 / 19.43 |
| Compute gap | 1.18 / 99.29 | 0.87 / 10.70 |
| NOP | 4.39 / 83.42 | 3.74 / 12.04 |
| NOP overlapping a fork | 3.79 / 57.43 | 3.64 / 4.18 |
| Fork | 4.28 / 86.69 | 4.37 / 8.97 |

The lower worker count reduced long stalls in both pairs. It also
extended the host step by about 1.3 s on average. These runs give
no bound for unrelated workloads or even the next CI job.

## Hello smoke boots

The CI change leaves the runtime untouched. One initial boot took
1,152 ns synchronous and 5 ns batched per NOP. After rebuilding,
two serial boots took 1.56 and 1.44 s (1,179 and 1,176 ns synchronous,
both 5 ns batched). Two cells in one boot took 2.08 s (1,795 and
1,806 ns synchronous, 7 and 5 ns batched). These separate smoke
boots did not run inside the paired replays.
