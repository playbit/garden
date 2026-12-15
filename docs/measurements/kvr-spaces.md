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

The absolute timings varied with the run. Two earlier sets of six
boots (`fe083f47` and `31bddc2b`) took 81.25 and 76.08 µs for delivery,
113.46 and 111.71 µs for one changed tree at 69 rows, and 198.92
and 197.00 µs at 4,165 rows. Even the unarmed one-tree control at 69
rows fell from about 58 to 41 µs. The final change only moved spawn
delivery and tested a named fork after timing. Do not infer a speedup
from the comparison with #294.

## Delivery and reconciliation

With the reader and writer in different cells, the interval from
immediately before the writer calls COMMIT until the reader takes
SPACES was **50.67 (47.29–52.21) µs**. It includes the commit and scheduling.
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
| 1 | 6 | 97.12 | 82.44 (79.38–83.75) | 2.88 | 2.56 (2.54–2.58) |
| 8 | 13 | 97.50 | 82.29 (80.54–83.88) | 3.19 | 2.77 (2.71–2.79) |
| 64 | 69 | 104.37 | 82.46 (81.33–85.96) | 7.04 | 4.25 (4.21–4.46) |
| 64 | 325 | 101.29 | 85.46 (84.46–86.62) | 10.38 | 7.62 (7.54–7.67) |
| 64 | 581 | 105.50 | 89.35 (88.58–92.96) | 14.17 | 11.33 (10.96–11.71) |
| 64 | 1,093 | 115.02 | 97.50 (96.38–98.29) | 21.52 | 18.75 (18.46–18.92) |
| 64 | 4,165 | 162.06 | 141.17 (137.33–143.79) | 65.75 | 61.52 (58.42–62.58) |

With 64 trees in 69 rows, each burst below produced one wake.

| Changes | #294 B | Refresh |
|---|---:|---:|
| Eight commits to one | 113.96 | 83.60 (82.54–87.08) |
| Eight in one commit | 856.15 | 649.15 (639.04–660.04) |
| 64 in one commit | 7,310.17 | 5,200.42 (5,128.04–6,666.21) |

At 4,165 rows the scan accounts for about 44% of the sparse refresh.
Using the existing 512-row maximum took ten calls, **49.94 (47.75–50.46) µs**
to scan and 128.46 (127.08–131.38) µs to refresh. This second run followed the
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
| 69 | 1 | 41.44 (40.88–44.50) | 41.35 (40.54–43.25) | 0.38 (-0.62–1.46) |
| 69 | 8 | 312.73 (309.08–317.08) | 311.27 (306.83–315.08) | 1.83 (-2.42–7.12) |
| 69 | 64 | 2,492.62 (2,428.54–2,606.21) | 2,459.04 (2,427.17–2,577.75) | 51.69 (-149.21–158.12) |
| 325 | 1 | 40.04 (39.71–41.12) | 40.02 (39.50–41.17) | -0.08 (-0.58–0.54) |
| 581 | 1 | 40.35 (39.67–41.29) | 40.23 (39.42–41.38) | 0.21 (-1.71–0.54) |
| 1,093 | 1 | 40.79 (40.12–42.67) | 40.58 (39.79–41.38) | 0.23 (-0.21–1.75) |
| 4,165 | 1 | 41.69 (40.54–42.71) | 41.50 (40.42–42.79) | -0.17 (-1.21–1.38) |

Every paired range spans zero. The samples do not resolve a stable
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
A named fork publishes a new store and wakes the reader without a
writer COMMIT.

The reader is a C guest in the raw role. G dispatch, peer rounds and
session snapshots are outside these timings.

## Hello

Run `./run.sh incognito=1 _build/tests/hello.bin` with a million
synchronous NOPs and a million batched in groups of 1,000 per boot.
Alternate the saved `850d5158` and changed initramfs in pairs. Reverse
the order every pair. Medians and ranges in ns on the shared Mac.

| Pairs | Base sync | Changed sync | Base batched | Changed batched |
|---|---:|---:|---:|---:|
| Four, final build | 1,069.5 (1,062–1,098) | 1,069.5 (1,063–1,081) | 5 (5–5) | 5 (5–5) |
| Four, before deferring spawn delivery (`31bddc2b`) | 1,256 (1,214–1,322) | 1,217 (1,182–1,250) | 6.5 (5–7) | 6.5 (6–8) |
| Twelve, before deferring delivery (`fe083f47`) | 1,603.5 (1,389–4,314) | 1,649.5 (1,383–3,622) | 8 (7–20) | 7 (7–32) |

The earlier set included four pairs starting with the base, then
eight starting with the changed build to check outliers. The direction
reversed between those sets. Host load varied enough to leave the
effect on doorbell time uncertain. Hello never arms collection delivery.
