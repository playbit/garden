# 2026-12-17, smooth corners, Mac window presentation

On the direct Mac window path, rounded clips had a median paired
change of 0 µs in the compositor. For 1,000 rounded boxes the paired
change was +2.5 µs, for 100 shadows −9.5 µs. Both square and rounded
1,000-box scenes stayed within the 4 ms turn budget on every measured
frame with the smooth shader in the first 12 pairs. The spread is
large compared with most of the differences. In a separate run under
heavier load, both builds missed the budget.

## Compositor turn

Each build's column is the median of 12 boot means in microseconds.
The last three columns use the difference within each pair, smooth
minus circular. The median difference can have a different sign from
the difference of the two medians. Each scene runs for 20 frames.

| Scene | Circular | Smooth | Paired change | Range of changes | Smooth faster |
|---|---:|---:|---:|---:|---:|
| 100 square boxes | 131.5 | 134.5 | −2.5 | −1346 to +25 | 7/12 |
| 1,000 square boxes | 315.5 | 326.0 | +3.0 | −963 to +76 | 6/12 |
| 1,000 boxes with radius 12 | 316.0 | 305.5 | +2.5 | −1072 to +26 | 5/12 |
| 100 shadows with radius and blur 8 | 125.5 | 116.0 | −9.5 | −1771 to +14 | 10/12 |
| 100 boxes under a radius 16 clip | 128.5 | 130.5 | 0.0 | −1641 to +241 | 6/12 |
| Mean across all 14 scenes | 389.6 | 406.7 | −26.6 | −1468 to +120.5 | 8/12 |

The worst individual turn for 1,000 square boxes went from 3,827 to
1,263 µs, for 1,000 rounded boxes from 4,442 to 643 µs. Other scenes
had long stalls on both builds. The worst turn across the entire
benchmark went from 47,173 to 78,203 µs.

## Presentation

Tick to present includes the time from delivering the drawable tick
through Dawn's present. Adding the time from present to Core Animation's
`presentedTime` estimates tick to display. These are elapsed intervals
including scheduling and queueing. The table gives boot medians in
microseconds, then their medians across boots and paired changes as above.

| Scene | Tick to present, circular | Smooth | Paired change | Paired tick to display change | GPU ring bytes per frame, both |
|---|---:|---:|---:|---:|---:|
| 100 square boxes | 573.8 | 592.2 | −0.2 | −20.3 | 13,440 |
| 1,000 square boxes | 750.1 | 739.2 | −29.6 | −6.4 | 128,640 |
| 1,000 boxes with radius 12 | 751.3 | 727.6 | −27.3 | −25.6 | 128,640 |
| 100 shadows | 575.2 | 531.3 | −45.4 | −41.9 | 13,440 |
| 100 boxes under a rounded clip | 560.5 | 550.9 | −1.1 | −13.4 | 13,440 |

Across the benchmark, median tick to display was 23.875 ms circular
and 23.874 ms smooth. The paired median changed by +2.6 µs, ranging
from −8.214 to +8.054 ms, about one refresh in either direction.
The median per-boot 95th percentile was 24.157 and 24.135 ms.
This run does not establish a visible latency improvement.

## Method

Apple M5 Max, macOS 27.2, 16 KiB host pages, Linux 7.3.3, 4 KiB
guest pages, four vCPUs, 2 GiB RAM, EL0 without nesting. The 1280 × 800
point background window had a 2560 × 1600 Metal drawable at 120 Hz.
[Direct Extended Display P3](../../src/sys/desktop/gpu.g) presented
without memory Display readback. Screenshot runs were separate.

Both builds used the same [scenebench](../../tests/scenebench.c)
including the added radius 12 workload, GPU cell, kernel and runner.
The circular compositor and catalog were built from `cd806388`. The
smooth build includes the [clip optimization](rounded-clips.md).
One pair warmed the pipelines. All 12 measured pairs completed in
one sitting, reversing the order each pair. A second Mac was locked
and supplied no visible window frames during warmup.

```sh
./run.sh display=1280x800 background=1 incognito=1 compositor=0 gpu=2 \
  _build/apps/compositor.g.bin _build/tests/scenebench.bin _build/apps/gpu.g.bin
```

The stock runner reports guest turn times and aggregate surface
statistics. A temporary runner recorded the same per-frame ring
byte counts and tick timestamps in `frame_presented`, keeping even
intervals longer than a refresh, plus the drawable presentation
timestamps in the view's `glass` callback. It printed the samples on
surface release. Presentation and traffic use frames 4–20 of each scene,
excluding teardown. All 2,856 ticks per build were timed. A nonzero
display time was available for 2,849 circular and 2,854 smooth frames.
The median display interval was 8.333 ms on both paths. Of intervals
with both timestamps, 322 of 2,840 circular and 157 of 2,848 smooth
exceeded 12.5 ms. Other system activity can also delay presentation.

## Under heavier load

After the scrollbar fixes in `df3b57a6`, the same Mac's one-minute
load average was 233 at the start and 226 at the end. The same runner
and circular baseline ran one warmup pair and four alternating pairs
with the revised compositor. The shader was unchanged. Keep these
turns separate from the first sitting. Times are in microseconds.

| Scene | Circular | Smooth | Paired change | Range of changes |
|---|---:|---:|---:|---:|
| 1,000 square boxes | 1,214.5 | 596.5 | −520.5 | −1169 to +532 |
| 1,000 boxes with radius 12 | 970 | 1,035 | +118 | −959 to +900 |
| 100 shadows | 693.5 | 506.5 | +130 | −783 to +646 |
| 100 boxes under a rounded clip | 258 | 569.5 | +311.5 | +140 to +762 |

The slowest square turn took 16.475 ms circular and 5.964 ms smooth,
the slowest rounded turn 8.083 and 15.145 ms. The smooth clip took
longer in all four pairs. The paired median change in tick to display
for that scene was +3.4 µs, ranging from −3.314 to +8.127 ms. The
change in load and wide spread leave the cause of the extra turn
time uncertain.

In a third sitting with `88f63c47`, the load average went from 118
to 101. After warmup, four alternating pairs gave median changes
of +110 µs for square boxes, −120 µs for rounded boxes, +21 µs for
shadows and +81.5 µs for the clip. The clip took longer in three of
four pairs, with changes from −1,857 to +229 µs. The worst square
and rounded turns were 6.989 and 4.896 ms circular, 2.767 and
1.583 ms smooth. None of these sittings measured an idle Mac.
