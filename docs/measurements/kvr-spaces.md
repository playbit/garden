# 2026-12-14, K4 discovery with a real Space notification

[Design](../kvr.md#discover-committed-stores) · [Guest](../../tests/kvrdiscovery.c) · [Earlier comparison](kvr-discovery.md)

**Keep B for raw discovery.** Between reads the reader retained zero
Space capabilities, windows and revision pins for discovery. At 64 trees
A held 64 of each. Each B read takes one handle and one block-zero
snapshot. The guest checks every close and retires all 64 writer Spaces
using `SYS_COMMIT_UNHELD` without releasing anything in the reader.
These counts say nothing about residency. On AArch64 the new state
fits in padding beside the delivery queue. Clang reports 80,664 bytes
for `struct cell` both ways.

## Method

[Usual VM](README.md#the-usual-machine), M5 Max, macOS 27.2, 16 KiB
host pages, Linux 7.3.3, 4 KiB guest pages, 4 vCPUs, 2 GiB, EL0,
no nesting. Base `850d5158` with this change on a shared Mac.
Run after `gmake` on six fresh disks.

```sh
./run.sh incognito=1 replicator=0 _build/tests/kvrdiscovery.bin
```

Times below are µs, median and range of six boot medians, 21 samples
each. The guest prints ns. The [#294 measurements](kvr-discovery.md)
used `8a053ffb` and a simulated wake in another sitting. They predate
prepared publication. Differences across the two runs include changes
in host load and code. Only the armed and unarmed commits below are
paired controls.

## Delivery and reconciliation

With the reader and writer in different cells, the interval from
immediately before the writer calls COMMIT until the reader takes
SPACES was **81.25 (74.38–86.00) µs**. It includes the commit and scheduling.
The writer sends the timestamp and expected root after committing.
The reader requires SPACES first and uses WAIT when the CQ is empty.
A 20 ms idle wait and a separate writer's private birth, write and
retirement produced no collection event.

For comparison with #294, the same cell writes and observes the next
workloads. It rebuilds one-row KVTs with increasing values. Time from
the last commit's return through consuming the event, inspecting all
pages, comparing IDs and generations, reading changed block-zero roots
and closing them. Compare every changed hash against the writer's copy
outside the timer. Scan includes event consumption and comparison. Each page
holds 256 records. The 4,165 rows include 4,096 private children and
five other Spaces. That takes 18 calls including the empty page.

| Trees | Rows | #294 B | Refresh | #294 scan | Scan |
|---:|---:|---:|---:|---:|---:|
| 1 | 6 | 97.12 | 111.98 (97.92–124.25) | 2.88 | 3.52 (3.12–3.92) |
| 8 | 13 | 97.50 | 106.19 (101.38–120.67) | 3.19 | 3.69 (3.38–4.04) |
| 64 | 69 | 104.37 | 113.46 (103.79–126.54) | 7.04 | 6.27 (5.42–6.71) |
| 64 | 325 | 101.29 | 115.67 (111.04–128.62) | 10.38 | 11.00 (9.83–11.67) |
| 64 | 581 | 105.50 | 128.71 (114.75–137.75) | 14.17 | 16.52 (14.79–17.71) |
| 64 | 1,093 | 115.02 | 145.50 (140.21–149.29) | 21.52 | 27.21 (25.92–28.04) |
| 64 | 4,165 | 162.06 | 198.92 (183.21–214.75) | 65.75 | 85.10 (79.25–91.83) |

With 64 trees in 69 rows, each burst below produced one wake.

| Changes | #294 B | Refresh |
|---|---:|---:|
| Eight commits to one | 113.96 | 124.83 (118.83–127.33) |
| Eight in one commit | 856.15 | 918.27 (878.17–1,002.71) |
| 64 in one commit | 7,310.17 | 8,979.17 (8,559.75–9,834.38) |

At 4,165 rows the scan accounts for about 43% of the sparse refresh.
Using the existing 512-row maximum took ten calls, **69.77 (63.92–74.67) µs**
to scan and 181.67 (165.12–196.58) µs to refresh. This second run followed the
256-row pass in each boot. Try larger pages first. A narrower interface
would still need a bound on records visited under the lock even when
all are private. Revisit it with actual G catalogs and change rates.

## Commit cost

Time only COMMIT, without SYNC, with 64 writer mappings. Alternate
an armed commit and an unarmed control rebuilding the same number of
trees. Read the first result without rearming, then arm on the control
scan. No other writer runs in this phase. Difference is the median
and range of the paired boot medians, armed minus unarmed.

| Rows | Trees changed | Armed | Unarmed | Difference |
|---:|---:|---:|---:|---:|
| 69 | 1 | 59.31 (52.75–65.25) | 58.04 (52.21–62.50) | 1.42 (-0.04–2.75) |
| 69 | 8 | 454.44 (436.58–476.04) | 453.40 (428.88–487.50) | 1.04 (-24.75–29.42) |
| 69 | 64 | 3,816.08 (3,472.17–4,141.92) | 3,734.15 (3,556.54–3,851.08) | 59.31 (-176.88–295.25) |
| 4,165 | 1 | 56.42 (53.25–64.71) | 56.42 (54.00–64.38) | 0.40 (-0.75–1.00) |

Every paired range spans zero. These samples do not resolve a stable
added cost for delivering one event. Both paths use the changed Bedrock
build, so this comparison cannot isolate the cost of checking an idle arm.

## Coverage

The fixture fills all 16 CQ slots before a birth and unlink, reuses
a record with a different ID at generation zero, and retires a private
ancestor of a visible child. It retries a refused map when window
slots return and a full cache after missing IDs free slots. The last
cross-cell write occurs after reading page one of the largest catalog.
The current scan reads no changed root. The latched pass finds the
writer's latest hash and the next reads none.

The reader is a C guest in the raw role. G dispatch, peer rounds and
session snapshots are outside these timings.

## Hello

Run `./run.sh incognito=1 _build/tests/hello.bin` with a million
synchronous NOPs and a million batched in groups of 1,000 per boot.
Alternate the saved `850d5158` and changed initramfs in pairs. Reverse
the order every pair within each set. The first four
pairs began with the base image. Two consecutive changed boots took
3,566 and 3,622 ns per round trip. Repeat eight pairs starting with
the changed image. This time the base had the longest runs. All
boots are included. Medians and ranges in ns on the same shared Mac.

| Pairs | Base sync | Changed sync | Base batched | Changed batched |
|---|---:|---:|---:|---:|
| First four | 1,603.5 (1,549–1,740) | 2,842 (1,677–3,622) | 7.5 (7–8) | 8 (7–32) |
| Next eight | 1,696 (1,389–4,314) | 1,559.5 (1,383–1,956) | 8 (7–20) | 7 (7–12) |
| All twelve | 1,603.5 (1,389–4,314) | 1,649.5 (1,383–3,622) | 8 (7–20) | 7 (7–32) |

The direction reversed between sets. These runs leave the effect on
doorbell time uncertain. Hello never arms collection delivery.
