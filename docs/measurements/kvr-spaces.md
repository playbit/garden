# 2026-12-14, K4 discovery with a real Space notification

[Design](../kvr.md#discover-committed-stores) · [Guest](../../tests/kvrdiscovery.c) · [Earlier comparison](kvr-discovery.md)

**Keep B for raw discovery.** Between reads the reader retained zero
Space capabilities, windows and revision pins for discovery. At 64 trees
A held 64 of each. Each B read takes one handle and one block-zero
snapshot. The guest checks every close and retires all 64 writer Spaces
using `SYS_COMMIT_UNHELD` without releasing anything in the reader.
These counts say nothing about residency. On AArch64 the arm
fits in padding beside the delivery queue. Clang reports 80,664 bytes
for `struct cell` both ways. One shared boolean defers mailbox delivery
until the store has finished its work under the lock.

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
in host load and code. Compare armed and unarmed commits on the
same build to estimate the extra work of delivering an event.

## Delivery and reconciliation

With the reader and writer in different cells, the interval from
immediately before the writer calls COMMIT until the reader takes
SPACES was **76.08 (74.58–78.71) µs**. It includes the commit and scheduling.
The writer sends the timestamp and expected root after committing.
The reader requires SPACES first and uses WAIT when the CQ is empty.
A 20 ms idle wait and a separate writer's private birth, write and
retirement produced no collection event.

For comparison with #294, the same cell writes and observes the next
workloads. It rebuilds one-row KVTs with increasing values. Measure from
the last commit's return through consuming the event, inspecting all
pages, comparing IDs and generations, reading changed block-zero roots
and closing them. Compare every changed hash against the writer's copy
outside the timer. Scan includes event consumption and comparison. Each page
holds 256 records. The 4,165 rows include 4,096 private children and
five other Spaces. That takes 18 calls including the empty page.

| Trees | Rows | #294 B | Refresh | #294 scan | Scan |
|---:|---:|---:|---:|---:|---:|
| 1 | 6 | 97.12 | 104.94 (100.67–106.96) | 2.88 | 3.25 (3.12–3.33) |
| 8 | 13 | 97.50 | 106.52 (102.67–119.12) | 3.19 | 3.62 (3.42–4.04) |
| 64 | 69 | 104.37 | 111.71 (109.33–122.17) | 7.04 | 5.94 (5.79–6.50) |
| 64 | 325 | 101.29 | 118.67 (107.71–127.33) | 10.38 | 10.87 (9.96–11.79) |
| 64 | 581 | 105.50 | 127.15 (116.71–134.38) | 14.17 | 16.17 (15.29–17.25) |
| 64 | 1,093 | 115.02 | 142.94 (128.42–144.25) | 21.52 | 26.85 (24.33–27.33) |
| 64 | 4,165 | 162.06 | 197.00 (186.08–207.42) | 65.75 | 84.04 (80.42–89.54) |

With 64 trees in 69 rows, each burst below produced one wake.

| Changes | #294 B | Refresh |
|---|---:|---:|
| Eight commits to one | 113.96 | 118.83 (115.00–124.50) |
| Eight in one commit | 856.15 | 887.90 (866.42–973.50) |
| 64 in one commit | 7,310.17 | 7,551.65 (6,996.54–8,746.88) |

At 4,165 rows the scan accounts for about 43% of the sparse refresh.
Using the existing 512-row maximum took ten calls, **66.17 (64.04–68.88) µs**
to scan and 174.81 (171.42–180.42) µs to refresh. This second run followed the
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
| 69 | 1 | 58.35 (55.08–60.12) | 58.12 (54.96–62.75) | -0.10 (-2.62–0.79) |
| 69 | 8 | 440.04 (432.12–471.12) | 435.62 (416.88–465.17) | 9.98 (-5.83–16.21) |
| 69 | 64 | 3,597.92 (3,382.08–3,675.96) | 3,603.15 (3,383.38–3,692.04) | 4.98 (-143.67–238.46) |
| 325 | 1 | 55.58 (53.12–59.21) | 56.37 (52.04–60.00) | 0.12 (-2.83–1.08) |
| 581 | 1 | 59.33 (52.83–62.67) | 57.62 (52.62–59.83) | 2.31 (0.21–3.21) |
| 1,093 | 1 | 58.50 (53.00–60.62) | 58.81 (52.96–62.21) | -0.02 (-1.71–1.29) |
| 4,165 | 1 | 58.44 (53.54–63.79) | 56.44 (53.79–61.38) | 2.50 (-0.38–3.50) |

Only the 581-row range stays above zero. The samples do not resolve a stable
added cost for delivering one event. Both paths use the changed Bedrock
build, so this comparison cannot isolate the cost of checking an idle arm.

## Coverage

The fixture fills all 16 CQ slots before a birth and unlink, reuses
a record with a different ID at generation zero, and retires a private
ancestor of a visible child. It retries a refused map when window
slots return and a full cache after missing IDs free slots. A
cross-cell write occurs after reading page one of the largest catalog.
The current scan reads no changed root. The latched pass finds the
writer's latest hash and the next reads none. A final commit during
a transient read produces both SPACES and the handle's REVISION.
The snapshot still yields the old hash and the rescan sees the new one.

The reader is a C guest in the raw role. G dispatch, peer rounds and
session snapshots are outside these timings.

## Hello

Run `./run.sh incognito=1 _build/tests/hello.bin` with a million
synchronous NOPs and a million batched in groups of 1,000 per boot.
Alternate the saved `850d5158` and changed initramfs in pairs. Reverse
the order every pair. Medians and ranges in ns on the shared Mac.

| Pairs | Base sync | Changed sync | Base batched | Changed batched |
|---|---:|---:|---:|---:|
| Four, final build | 1,256 (1,214–1,322) | 1,217 (1,182–1,250) | 6.5 (5–7) | 6.5 (6–8) |
| Twelve, before deferring delivery (`fe083f47`) | 1,603.5 (1,389–4,314) | 1,649.5 (1,383–3,622) | 8 (7–20) | 7 (7–32) |

The earlier set included four pairs starting with the base, then
eight starting with the changed build to check outliers. The direction
reversed between those sets. Host load varied enough to leave the
effect on doorbell time uncertain. Hello never arms collection delivery.
