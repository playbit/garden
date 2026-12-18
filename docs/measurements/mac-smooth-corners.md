# 2026-12-17, smooth corners, Mac window presentation

On the direct Mac window path, rounded clips had a median paired
change of 0 µs in the compositor. For 1,000 rounded boxes the paired
change was +2.5 µs, for 100 shadows −9.5 µs. Both square and rounded
1,000-box scenes stayed within the 4 ms turn budget on every measured
frame with the smooth shader. The machine was under load, and the
spread is large compared with most of the differences.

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
