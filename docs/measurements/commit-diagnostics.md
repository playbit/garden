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

The quieter repeat used the same two images as the earlier runs on
the saturated Mac. Both predate the mailbox pool change in #268.
Median CPU idle sampled by macOS `top` every two seconds was 87% for
revision delivery and 84% for one-page commits. Every pair completed.
Compare builds within each series. The earlier results under contention
are [below](#saturated-host).

## Delivery

[The writer](../../tests/revision.c) samples CLOCK before COMMIT.
[The reader](../../tests/revreader.c) samples CLOCK on observing REVISION,
before refreshing its mapping. Each boot checks ten revisions and reports
the mean of nine intervals. These include processing the commit,
publishing the event, scheduling the reader and reacquiring the lock.
The writer can be working on the next round by then. Subtracting the two
times cannot isolate the console write or the cost of waking a reader.

In 24 pairs the boot average fell 21 times. The median change computed
within each pair was −482 µs. The table gives separate medians and
ranges in µs. The 95th percentile uses the nearest rank.

| Interval | Before | After |
|---|---:|---:|
| Boot mean, median (range) | 1,431 (1,033–1,887) | 1,070 (634–1,350) |
| Individual event, median | 1,102.5 | 1,023 |
| Individual event, p95 | 4,119 | 1,803 |
| Individual event, maximum | 5,096 | 2,134 |

Of 216 events per build, four reached 5 ms before and none did after.
The biggest difference was in the slower events.
Each boot accounted for the same 13 commits, 774 data pages, 214 node
pages and three folds.

## One-page commits

[pages](../../tests/pages.c) updates one word in page 7 and commits
without SYNC 1,000 times. The cell times the loop, including the first
store after each commit. Median elapsed time per iteration fell from
309 µs (300–353) to 93 µs (90–95), faster in all six pairs.
The median paired change was −215 µs. Every full boot reported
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
| 1, writer open | 17 | 15 | 79 (71–139) | 77 (70–140) |
| 1, shared | 3 | 2 | 3 (3–8) | 3 (3–63) |
| 1, reopened | 13 | 13 | 73.5 (67–134) | 72 (66–85) |
| 32, writer open | 650.5 | 660 | 1,941.5 (1,879–3,205) | 1,961 (1,885–3,342) |
| 32, shared | 32 | 31 | 59 (49–88) | 58.5 (53–73) |
| 32, reopened | 593 | 598.5 | 1,698 (1,649–1,916) | 1,714 (1,666–1,859) |

The 32-block time through first access fell in nine pairs with the writer
open, eight when sharing and 13 after reopening. With the writer open,
the median paired change was +52 µs. The mapping path is unchanged.
Timing the map alone misses the work to reload a fresh reader's frames.

## Peer progress

[stall](../../tests/stall.c) counts another cell's timed NOP round trips
in three two-second windows. One writer changes a word and commits with
SYNC in a loop. Its replacement commits without SYNC and waits for
COMMITTED each time. The probe then runs alone. The number of commits
varies with the time taken by each write and flush. A long NOP includes
time off CPU as well as time waiting for the Bedrock lock.

Median host idle was 90%. Across six pairs, median calls per two
seconds and ranges were as follows, in thousands.

| Probe | Before | After | Pairs with more calls |
|---|---:|---:|---:|
| Beside SYNC | 1,820 (1,809–1,834) | 1,810 (1,788–1,835) | 1 of 6 |
| Beside COMMITTED | 1,876 (1,873–1,886) | 1,875 (1,855–1,886) | 2 of 6 |
| Alone | 1,921 (1,805–1,926) | 1,915 (1,845–1,929) | 3 of 6 |

The writers together completed a median 391 commits per boot before
(385–400) and 389.5 after (383–398). The median of each boot's longest
locked publication fell from 3,142 µs (173–3,539) to 90.5 µs (50–184),
lower in all six pairs. This covers grant closure through revision
notification, before the durability wait.

No probe NOP reached 1 ms on either build. The longest publication
may fall outside a timed NOP, including while the probe is settling.
Peer throughput was slightly lower beside SYNC and nearly unchanged
beside COMMITTED. These runs show no gain in sustained peer progress.

## Hello

Four pairs at 83% median host idle gave synchronous NOP medians of
1,089 ns (1,047–1,158) and 1,079.5 ns (1,051–1,122). The median paired
change was −1 ns. All batched measurements were 5 ns per call.

## Saturated host

Other builds kept the Mac at 0% idle throughout the earlier series.
Across 24 pairs the median boot average fell from 2,201.5 to 1,254.5 µs.
It fell in 20 pairs, with a median paired change of −639.5 µs. Event p95
fell from 6,107 to 3,356 µs. Mapping 32 blocks through first access
took 3,374 and 3,256 µs under the writer, 88.5 and 95.5 µs shared,
and 2,751 and 2,734.5 µs after reopening. One-page commits took
1,713 and 267 µs per iteration at the median over six pairs.

In six earlier stall pairs, counts are thousands of completed calls per window, rounded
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

### Hello

In four pairs [Hello](../../tests/hello.c) reported a median synchronous
NOP of 2,039 ns (1,811–8,259) before and 2,492 ns (2,188–3,408) after.
Three of four pairs were slower. Batched medians were 7.5 ns (7–8) and
8 ns (8–15). Hello issues no store commits. The spread in this control
is another reason to limit the conclusions to these workloads and runs.

### Concurrent blob workload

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
