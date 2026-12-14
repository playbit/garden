# 2026-12-14, commit diagnostics, revision delivery and peer progress

[Earlier measurements](revision-latency.md) found long stalls around a
console write before Bedrock published REVISION. The baseline is
`016e0c53`. Both builds pin revisions and count commits, pages, nodes,
folds and flushes. The change records peak
transaction size for the shutdown report and removes the per-commit
clock samples, page location tracking, formatting and console write.

## Method

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages. Garden Linux
7.3.3, 4 KiB pages, 2 GiB, four vCPUs, EL0 without nesting. Each pair
used the same kernel, runner, test binaries and fresh incognito stores.
Only Bedrock and its build grant varied between the two initramfs
images. The build that went first alternated between pairs. Neither
image included extra timing probes.

The main series ran after the blob suite finished. Other builds kept the
shared Mac busy. macOS `top` sampled host CPU usage every two seconds.
All samples showed 0% idle. All timed pairs completed. No dedicated
machine was available. Compare builds within each series. The absolute
times do not transfer to the quieter runs in the earlier measurements.

## Delivery

[The writer](../../tests/revision.c) samples CLOCK before COMMIT.
[The reader](../../tests/revreader.c) samples CLOCK on observing REVISION,
before refreshing its mapping. Each boot checks ten revisions and reports
the mean of nine intervals. These include processing the commit,
publishing the event, scheduling the reader and reacquiring the lock.
The writer can be working on the next round by then. Subtracting the two
times cannot isolate the console write or the cost of waking a reader.

In 24 pairs the boot average fell 20 times. The median change computed
within each pair was −639.5 µs. Separate medians and ranges in µs follow.

| Interval | Before | After |
|---|---:|---:|
| Boot mean, median (range) | 2,201.5 (1,130–2,930) | 1,254.5 (568–2,182) |
| Individual event, median | 1,449.5 | 922.5 |
| Individual event, p95 | 6,107 | 3,356 |
| Individual event, maximum | 7,002 | 3,958 |

Of 216 events per build, 22 reached 5 ms before and none did after.
Each boot accounted for the same 13 commits, 774 data pages, 214 node
pages and three folds.

## One-page commits

[pages](../../tests/pages.c) updates one word in page 7 and commits
without SYNC 1,000 times. The cell times the loop, including the first
store after each commit. Median elapsed time per iteration fell from
1,713 µs (1,088–1,804) to 267 µs (209–350), faster in all six pairs.
The median paired change was −1,405 µs. Every full boot reported
1,013 commits, 1,049 data pages, 4,112 node pages and five folds.

This loop exercises the removed work repeatedly. It also includes
write faults, waiting for the lock, background flush interference
and scheduling. Its saving cannot be read as the time for one
console write or a reduction in durable flush latency.

## Mapping through first access

Each measurement starts after opening the handle and reserving the
address range. The first timing ends when the snapshot map returns.
The second includes the map and a checked byte load from each block.
The first reader maps with the writer open. The writer closes before
the second reader shares the first reader's frames. Both readers close
before reopening. The guest and host caches can still be warm.

Medians across the same 24 pairs, in µs. Ranges cover the full interval
through the first reads.

| Blocks and reader | Map before | Map after | Through reads before | Through reads after |
|---|---:|---:|---:|---:|
| 1, writer open | 28.5 | 26 | 120 (102–193) | 116 (96–177) |
| 1, shared | 4 | 4 | 5 (4–126) | 5 (5–19) |
| 1, reopened | 20 | 19 | 110 (87–188) | 107.5 (87–222) |
| 32, writer open | 1,014.5 | 1,027.5 | 3,374 (2,619–49,429) | 3,256 (2,587–34,646) |
| 32, shared | 52 | 53 | 88.5 (75–6,091) | 95.5 (80–4,050) |
| 32, reopened | 865 | 933 | 2,751 (2,183–6,876) | 2,734.5 (2,221–10,324) |

The 32-block time through first access fell in 13 pairs with the writer
open, nine when sharing and 13 after reopening. This does not establish
a consistent mapping improvement. Fresh readers still pay for the reread.

## Peer progress

[stall](../../tests/stall.c) counts another cell's timed NOP round trips
in three two-second windows. One writer changes a word and commits with
SYNC in a loop. Its replacement commits without SYNC and waits for
COMMITTED each time. The probe then runs alone. The number of commits
varies with the time taken by each write and flush. A long NOP includes
time off CPU as well as time waiting for the Bedrock lock.

Six pairs. Counts are thousands of completed calls per window, rounded
to the nearest thousand. The final column counts pairs where the probe
completed more calls after the change.

| Probe | Before, median (range) | After, median (range) | More calls |
|---|---:|---:|---:|
| Beside SYNC | 623 (507–739) | 679 (612–778) | 5 of 6 |
| Beside COMMITTED | 623 (411–760) | 558 (450–779) | 3 of 6 |
| Alone | 626 (346–813) | 610 (395–756) | 2 of 6 |

The writers together committed a median 218 times per boot before
(190–225) and 224 after (200–258). The probe made more progress in
most SYNC pairs. The COMMITTED pairs split evenly. Even alone
the median of the longest NOPs was 240 ms before and 269 ms after.
These data give no general guarantee about another cell's throughput
or worst delay.

Bedrock also measures its [longest publication](../../bedrock/space.c)
from closing grants through revision notification, under the lock and
before waiting for the drive. This maximum fell in all six pairs.
The median of those maxima fell from 12,112.5 µs (1,080–35,833) to
331 µs (91–28,990). It includes preemption and says nothing about
the typical hold. This shorter maximum can coexist with a stalled
peer that is waiting to be scheduled.

## Hello

In four pairs [Hello](../../tests/hello.c) reported a median synchronous
NOP of 2,039 ns (1,811–8,259) before and 2,492 ns (2,188–3,408) after.
Three of four pairs were slower. Batched medians were 7.5 ns (7–8) and
8 ns (8–15). Hello issues no store commits. The spread in this control
is another reason to limit the conclusions to these workloads and runs.

## Concurrent blob workload

A separate series ran alongside the large blob test and other builds.
All host samples showed 0% idle. In 12 revision pairs, nine boot averages
fell. The median paired change was −213.5 µs, while the separate medians
rose from 1,738.5 to 1,878 µs. The 95th percentile of the 108 intervals
per build fell from 6,005 to 3,678 µs. The 32-block map through first
access with the writer open rose from 3,154 to 17,063 µs at the median
and reached 110,451 µs on the second build.

In four stall pairs, median peer counts went from 333,482 to 298,540
beside SYNC and 335,417 to 318,043 beside COMMITTED. Each comparison
split two pairs each way. Even alone the probe's longest NOP had a
median of 269 ms before and 237 ms after. These runs show how sensitive
the tests are to host contention.
