# 2026-12-17, direct Extended Display P3 on Mac, compositor time and window pixels

Drawing directly into the Metal drawable saved **42 µs (12.4%)** per
compositor turn in the median pair of runs. The direct path took less
time in the compositor in 10 of 12 pairs. Median time from refresh tick
to display stayed near 24 ms. The largest change in window pixels
was at [partial coverage](#partial-coverage).

## Frame cost

Both paths blend in encoded Extended Display P3. The linear path draws
into a readable texture and decodes the whole frame into the drawable.
The [direct path](../../src/sys/desktop/gpu.g) uses a readable
`RGBA16Float` drawable as the blending target, including for backdrop
blur. It skips the intermediate texture and final pass for presentation.

Each path’s column is the median of 12 runs. Savings are linear minus
direct **within each pair**, then the median and range of those differences.
The percentage above is the median of the 12 relative savings.

| Time in µs | Linear | Direct | Paired saving | Range of savings | Direct faster |
|---|---:|---:|---:|---:|---:|
| Compositor turn, all 13 scenes | 342.6 | 310.2 | 42.0 | −54.7 to 113.9 | 10/12 |
| Ten scenes without blur | 238.9 | 202.7 | 48.5 | −69.7 to 115.0 | 10/12 |
| Three scenes with blur | 732.8 | 728.0 | 13.2 | −103.0 to 205.0 | 6/12 |
| Median tick to Dawn present | 480.1 | 515.1 | −23.7 | −305.8 to 233.3 | 6/12 |
| Median tick to display | 24,102.2 | 24,056.2 | 19.1 | −41.4 to 124.1 | 9/12 |
| 95th percentile tick to display | 24,236.4 | 24,202.5 | 30.8 | 0.3 to 2,325.0 | 12/12 |

The blur scenes and tick-to-present measurements show no consistent
speedup. Every retained frame sent 624 fewer bytes on the GPU ring.

The median display interval was 8.333 ms on both paths. Of the intervals
with timestamps for both consecutive frames, 83 of 2,641 on the linear
path and 41 of 2,639 on the direct path exceeded 12.5 ms. Scheduling
and refresh variation can also cause long intervals, so these counts
alone cannot establish how many frames were dropped.

For M7’s 1,000 rectangles, the median compositor turn went from 372 to
325 µs, median tick to present from 637 to 595 µs and GPU ring traffic
from 129,264 to 128,640 bytes per frame. The turn budget is 4 ms.

## Timing method

- Apple M5 Max, macOS 27.2, 16 KiB Mac pages. The [usual Garden VM](README.md#november-2026-mac-setups)
  ran Linux 7.3.3 with 4 KiB pages, four vCPUs, 2 GiB RAM and EL0 cells
  with nesting disabled. The built-in display ran at 120 Hz. The
  1280 × 800 point window had a 2560 × 1600 pixel drawable.
- The baseline was `main` at `23b82c8a`. Its compositor binary came from
  `c1cb8fac`. Only Home files and docs changed between those revisions.
  The direct build was [#390](https://github.com/playbit/garden/pull/390)
  at `1247dfd3`. Both used the same Garden image, GPU cell and
  [scene benchmark](../../tests/scenebench.c).
- One cold pair warmed the display and caches. All 12 subsequent pairs
  completed in one sitting, alternating which build ran first. Each
  boot ran 20 frames of each scene. The turn is the average of the
  guest’s per-scene means, including all 20 frames. The per-frame
  timing and traffic comparisons use frames 4–20 of each scene and
  exclude the teardown frame, leaving 2,652 frames per path.
- Temporary runners logged the interval from delivering a tick to
  Dawn presenting the drawable, plus bytes sent on the ring. Adding
  Core Animation’s interval from present to `presentedTime` estimates
  tick to display. Missing timestamps were excluded from display
  statistics. There were 2,641 timed frames on the linear path and
  2,640 on the direct path. These intervals include scheduling and
  queueing. Screen capture ran separately.

Run the workload on each build with the following command. The stock
runner prints aggregate timings. The per-frame analysis above used
additional logging in the two runners.

```sh
./run.sh display=1280x800 background=1 incognito=1 compositor=0 gpu=2 \
  _build/apps/compositor.g.bin _build/tests/scenebench.bin _build/apps/gpu.g.bin
```

## Partial coverage

With an opaque background, the two paths agreed on all three patches.
When a pixel reaches the window with partial alpha, the direct path
gives the same result over the black window as over a black scene.
On the previous path, 50% white on a clear scene resolved to linear
0.5 before presentation, which appears as encoded 0.73535. The direct
drawable carries premultiplied encoded 0.5 with alpha 0.5, and the
window capture shows 0.5.

A separate G client drew large patches. These are encoded P3 red
components sampled at their centers. The HDR source had linear red 2.

| Background | 50% white | 25% white | 50% HDR red |
|---|---:|---:|---:|
| Clear scene, black window, previous linear path | 0.73535 | 0.53711 | 0.99951 |
| Clear scene, black window, direct path | 0.50000 | 0.25000 | 0.67627 |
| Opaque black in the scene, either path | 0.50000 | 0.25000 | 0.67627 |
| Opaque linear gray 0.25 in the scene, either path | 0.76807 | 0.65234 | 0.94482 |

ScreenCaptureKit’s local-display HDR preset captured Garden’s own
window as half-float Extended Display P3. Each comparison used the full
content area below the 64-pixel title bar. Only visible windows with
matching content were compared. One baseline capture still showed the
previous opacity and was repeated after redraw.

Across Boxes, Text, Backdrop and all 18 blend modes at 100% and 50%,
the largest absolute encoded channel difference was 0.000031. In
[the EDR probe](../../src/tests/edr.g), four pixels differed by more
than 0.001, all at partial coverage. The ten pairs of inspector TIFFs
were byte-identical. They preserve linear, premultiplied pixels before
window composition, so they cannot detect this difference.

Both sets of captures retained negative values and highlights from
−0.537 to 1.972 encoded, about −0.25 to 4.79 linear. The display
reported about 4× SDR-white headroom. These samples describe the
window pixels before the panel’s luminance limit.
