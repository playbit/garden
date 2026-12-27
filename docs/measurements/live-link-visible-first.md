# 2026-12-26, reading a peer's save before its disk flush, milliseconds from an edit to a checked read

For [M12–13](../file_system_plan.md#versioned-directories). Two people work on
the same project on two Mac minis, connected by the ordinary [live
link](../kvts.md#paired-filesystem-link). Each in turn edits a file, and a
program on the other mini waits for that file, reads all of it and checks it.
That took **45 ms at the median and takes 33 ms** now that the receiving
Garden shows a save before its disk flush. The slowest of 252 edits each way
went from 67 to 50 ms.

What a peer is told did not change: the sender counts a save as received only
once it is durable there. That word now comes 13 ms later, since the receiver
waits 25 ms for a flush that Bedrock starts anyway.

## Small edits

Edits of 5, 32, 64 and 96 bytes in turn, one at a time, from rest. Two passes
for each build, alternated, each of two boots with 64 edits each way. The
first edit after each boot is reported apart. Each cell is p50 / p95 / p99 /
max of 126 edits, nearest rank. Everything counts from the start of the edit
on the writer's own clock, except the close, which is its own duration.

| | Before | After |
|---|---:|---:|
| Pass 1, left to right, read and checked there | 45.1 / 56.0 / 60.5 / 60.6 | 32.7 / 45.1 / 46.8 / 48.8 |
| Pass 1, right to left | 45.7 / 56.2 / 58.4 / 58.5 | 31.6 / 41.8 / 42.7 / 43.7 |
| Pass 2, left to right | 46.1 / 60.2 / 63.1 / 63.7 | 33.2 / 44.4 / 47.1 / 47.4 |
| Pass 2, right to left | 45.2 / 59.3 / 65.8 / 67.2 | 32.8 / 44.1 / 47.3 / 50.5 |
| Durable there, pass 1, left to right | 41.6 / 51.4 / 54.9 / 57.2 | 55.2 / 66.1 / 70.2 / 81.6 |
| Writer's synchronous close, pass 1, left to right | 16.7 / 20.1 / 23.0 / 23.9 | 16.4 / 20.4 / 22.8 / 23.8 |
| Offered to the link, pass 1, left to right | 23.0 / 30.0 / 34.6 / 34.8 | 22.6 / 31.3 / 33.0 / 34.8 |

The first edit after a boot took 32 to 56 ms before and 22 to 37 ms after,
with one of 244 ms. The relays alone had a round trip of 0.45 to 0.50 ms at
the median.

The [earlier measurement](project-peer-reads.md) had 41.5 ms at the median and
1,528 ms at p99 on these two machines. It counted from a trigger in the
transport over a slower network, so only its tail is worth comparing.

## Larger files and ten saves in a row

One pass for each build, left to right and right to left. The burst has 30
samples each way and counts from the start of the first save to the check of
the last.

| Read and checked there | Before | After |
|---|---:|---:|
| 4,096 bytes, left to right | 86.4 / 116.0 / 119.6 / 120.4 | 73.8 / 95.5 / 100.0 / 181.2 |
| 4,096 bytes, right to left | 86.2 / 117.0 / 120.2 / 121.8 | 72.9 / 92.5 / 98.4 / 99.6 |
| Ten saves of 1,000 bytes, left to right | 631 / 723 / 735 / 735 | 531 / 702 / 731 / 731 |
| Ten saves of 1,000 bytes, right to left | 617 / 741 / 755 / 755 | 507 / 695 / 740 / 740 |

Another agent copied files on the left mini during the "before" pass with
4,096 bytes, for a few seconds at least. Its medians agree in both directions,
but take its tails with care.

A file of more than 96 bytes travels after its record, so it costs one more
round trip and one more write at each end.

In a burst the link falls behind the writer. A trace of one burst on one mini
shows why. The writer's filesystem service blocks for about 20 ms in each
synchronous close, and the link asks that service four times for each save.
Once the writer is done, a save leaves every 20 ms, of which the receiver
takes about 15.

## Over Wi-Fi

The minis' other network is shared and has long stalls, in the relays' own
round trips too. The medians went from 54.9 and 56.3 to 46.0 and 44.5 ms. The
p95 stayed above 1.1 s in both builds, so the change doesn't help there.

## What stands between this and a millisecond

- **The writer's own disk flush, 16 ms.** A save leaves only once it is
  durable at its writer. Otherwise a power cut could make the writer forget a
  save that others have, and give its number to another one.
- **About 4 ms to look up and replace the file** before that, and **about 2 ms
  from the close to the offer** after it.
- **About 10 ms from the offer to the checked read**: the network, the
  receiver's checks and commit, and the reader's own wake, lookup and read,
  which take 3 ms.

## Setup

Two M4 Pro Mac minis (Mac16,11) on macOS 27.0.1 and 27.2, connected by
Thunderbolt. EL0 cells, 256 MiB disks, otherwise [the usual
machine](README.md#the-usual-machine). No CI job ran on either during a run.
Before is main at 9e3116464 with the timing test, after adds the change.

```sh
python3 -B tests/fs-replica-timing.py --runs 2 --listen 169.254.173.3:47200
python3 -B tests/fs-replica-timing.py --runs 2 --join 169.254.173.3:47200
```

`--size 4096` and `--size 1000 --burst 10` give the larger ones.
