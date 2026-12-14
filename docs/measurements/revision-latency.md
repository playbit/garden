# 2026-12-14, revision delivery and the first snapshot read

[The original three pairs](revision-pins.md#notification-delay) showed
a 669 to 2,513 µs increase. A smaller increase persisted across more
boots. The reader's clock includes two sources of long pauses outside
the store write. Bedrock prints a commit diagnostic before publishing
the event. The reader can also wait for the Bedrock lock twice after
the event is visible.

## Method

Same shared M5 Max, macOS 27.2 with 16 KiB host pages, Garden Linux
7.3.3 with 4 KiB pages, four vCPUs, 2 GiB, EL0 without nesting.
Every boot used a fresh incognito disk. The parent is `dc6ef519`
including the WAIT and CLOCK change. Pins is `1226f912`. The last
variant also grants an existing read-only frame at map time when
another reader already has it. No variant changes the device format.

The same [writer](../../tests/revision.c) and
[reader](../../tests/revreader.c) ran on each image. Alternate which
build goes first in consecutive pairs. The reader's boot average covers
the nine commits whose writer clock arrives with the next check. The
writer samples CLOCK before COMMIT and the reader calls CLOCK on seeing
REVISION, before it refreshes the snapshot. All boots completed and
checked the ten revisions. CPU idle samples from macOS `top` describe
the shared host during the runs. There was no dedicated machine.

## Delivery

These are medians of the printed boot averages, with ranges in µs.
Runs without probes used the ordinary Bedrock images.

| Pairs | Median host idle | Parent | Pins | Pairs slower with pins |
|---|---:|---:|---:|---:|
| 12 | 60% | 1,410 (986–3,313) | 1,570 (868–2,919) | 7 |
| 24 | 30% | 1,679 (928–5,861) | 1,998 (1,371–10,999) | 18 |
| 12, quieter repeat | 63% | 1,253 (542–1,739) | 1,525 (1,042–1,876) | 10 |
| 12 with probes, quieter repeat | 63% | 1,356 (743–1,609) | 1,809 (1,149–1,960) | 12 |
| 24 with probes | 49% | 1,351 (934–1,846) | 1,687 (1,237–2,084) | 19 |

Temporary builds recorded monotonic timestamps in fixed arrays and
printed them at shutdown. The two endpoints matched each printed
interval to the microsecond. One of 216 matched rounds lacked a parked
reader on one side. The following means use the other 215 pairs, in
µs per event. The rows partition elapsed time. Preemption can extend
any interval.

| Interval | Parent | Pins |
|---|---:|---:|
| Writer CLOCK to COMMIT entry | 2.2 | 2.6 |
| Check, revoke grants, list and prepare writes | 30.8 | 31.1 |
| Write, release diff shadows and end store transaction | 327.9 | 377.1 |
| Commit diagnostic and remaining metadata before notification | 284.0 | 724.3 |
| Walk windows and publish to the completion queue | 3.8 | 4.1 |
| Publication through wake and reader thread returning from futex wait | 16.0 | 15.2 |
| Reader acquiring the lock to finish WAIT | 199.9 | 145.6 |
| Finish WAIT and prepare to run | 1.2 | 1.2 |
| Resume reader, observe event and return to Bedrock for CLOCK | 9.1 | 9.7 |
| Reacquire lock for CLOCK | 465.8 | 381.5 |
| Dispatch through clock sample | 1.1 | 1.0 |
| **Total** | **1,341.8** | **1,693.3** |

The wake call itself averaged 5 µs on both sides and overlaps thread
scheduling. The writer could close and reopen the store and fault in
the next round while the reader waited. Subsequent writer turns held
the lock for a mean 638 and 500 µs before the reader's CLOCK.
Parking the writer until the reader sampled CLOCK reduced mean time
from queue publication to CLOCK to 27 and 30 µs in 12 more pairs.

The quieter traced repeat gave a similar breakdown. Across 107
matched parked rounds, the mean diagnostic interval rose from 261 to
717 µs, publication from 2.9 to 3.1 µs and wake through futex return
from 14 to 16 µs. The two lock waits together fell from 685 to 618 µs.

The diagnostic interval in the 24 pairs had medians of 67 and 74 µs but exceeded 1 ms
13 and 44 times respectively. It includes [tx_say](../../bedrock/store.c),
a synchronous console write under the lock. The measurements locate
these stalls but cannot explain why they occurred more often with pins.
The line supplies page locations to [corrupt.sh](../../tools/corrupt.sh).
Changing its ordering or buffering would affect other workloads.

## Controlling for the console and competing writer

In isolated builds, omit only the console write from `tx_say` and keep
the formatted record. The writer waits for an acknowledgement sent
after the reader's clock sample. In 16 alternating pairs under heavy
load (0% median host idle), 142 of 144 paired rounds had both readers
parked. Mean time was 473 versus 570 µs. The store write itself took
355 µs on both sides. Detaching the disposable diff shadow took 0.4
versus 91 µs. The old reader kept the writer's shadow alive across
commit. Independent pins let Bedrock return the sparse shadow's backing
at commit. This comparison measures when that work happens, excluding
later reader close.

The quieter control (12 pairs, 63% median idle) had 108 matched
rounds. Mean time rose from 368 to 412 µs, with shadow release rising
from 0.4 to 42.6 µs. The write itself took 298 and 299 µs. This isolates
a cost that repeated even when console stalls and writer competition
were absent. Neither control is an estimate of ordinary delivery time.

Skipping the sparse shadow would avoid its copy and release. In a
separate ten-pair trial with these controls under heavy load it raised median time per
event from 550 to 986 µs. The median store write rose from 366 to
790 µs because more pages needed hashing. Keep the disposable diff
shadow. No timing probes, changes to console output or extra messages
are part of the runtime.

## Map through first access

The reader samples its counter before mapping, on return and after
checking one byte of every block. The two numbers in each cell are
median map time and median total through the reads, both in µs.
Each block holds one nonzero page. The first reader opens under a
live writer, the next shares the revision after the writer closes,
and the last reopens after both readers close.

Twelve groups of three boots ran all six orders twice during a quieter
period (63–73% idle, median 71%). All three builds used the same
reader binary and ordinary commit diagnostics.

| Blocks and reader | Parent | Pins | Pins with direct shared grant |
|---|---:|---:|---:|
| 1, writer open | 26.5 / 28 | 17.5 / 82.5 | 19 / 84.5 |
| 1, shared | 3 / 3 | 1 / 6.5 | 3 / 4.5 |
| 1, reopened | 61.5 / 62.5 | 13 / 74 | 14 / 76 |
| 32, writer open | 1,294.5 / 1,346.5 | 700.5 / 2,118.5 | 701 / 2,097 |
| 32, shared | 34 / 62.5 | 5 / 158 | 35.5 / 69 |
| 32, reopened | 1,510.5 / 1,541 | 626 / 1,828.5 | 632.5 / 1,835.5 |

Granting a resident frame moves work into the map and saves a fault per
shared block. All 12 shared 32-block totals fell, from 147–475 to 63–77
µs. This also held in 12 groups on the busy host (median idle below
1%), from 166–252 to 70–121 µs. A reader that never touches those
blocks pays the extra grant cost at map time.

For a fresh pin the store verifies the bytes without a destination,
then loads and verifies again on demand. The 32-block total with the
writer open ranged from 1,271–1,597 µs on the parent and 2,017–3,137
µs with direct shared grants. Keeping all verified bytes would populate
even unread frames. A free huge frame keeps its backing at the pool's
high water mark. The change only grants frames that another reader has
already loaded. Neither mapping nor retention requires a frame.

Median boot-average delivery in these same groups was 1,162.5 µs on
the parent (753–1,382), 1,703 with pins (1,277–1,820) and 1,556 with
direct shared grants (924–1,889). The final build was slower than the
parent in 11 of 12 groups. The shared reads occur after the delivery
test, so the difference between pin builds gives no evidence that the
grant change speeds up notifications.

## Hello

Four alternating pairs before and after granting a resident frame
directly. One million synchronous NOPs and one million batched, 1,000
per doorbell. Each boot checked the counter against CLOCK.

| Run | Synchronous ns | Median ns | Batched ns | Median ns |
|---|---|---:|---|---:|
| Quieter, pins | 1113, 1095, 1094, 1083 | 1094.5 | 5, 5, 5, 5 | 5 |
| Quieter, direct shared grant | 1107, 1107, 1113, 1095 | 1107 | 5, 5, 5, 5 | 5 |
| Busy, pins | 1571, 1487, 1413, 1393 | 1450 | 7, 8, 8, 8 | 8 |
| Busy, direct shared grant | 1455, 1519, 1467, 1441 | 1461 | 8, 7, 8, 8 | 8 |
