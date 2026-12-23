# 2026-12-22, inflated letters on the Pi 5

M7 acceptance 6–8. Physical Raspberry Pi 5 Model B Rev 1.0 with
8 GB, Active Cooler, Touch Display 2, 1280 × 720. Garden Linux
7.3.10-garden-pi5, 4 KiB pages, no nesting. Native Dawn on V3D
GLES with KMS. Same setup as [the original Balloons run](pi5-balloons.md).

## Workload

Start `balloons.main` from Home's Source view. Measure beside Home
and then fullscreen. The app draws a new shared RGBA16F texture
frame after each acknowledgment. Count completed KMS flips
between paired stats requests, timed on the Mac. Take screenshots
separately. No new caching or resolution change.

The first two builds drew inflated strokes in the fragment shader.
The compact renderer now splits out the fully covered interior of
a large, undimmed shared canvas when its texels line up with pixels
at scale one. Only the surrounding strips need the usual coverage
and area-filtering shader. The second build also corrected the B
outline and removed a repeated call in the string shader.

Temporary timestamps in the Pi service covered the last 384 flips.
The scene interval starts at surface texture acquisition and ends at
entry to present. The work interval starts at the previous completed
flip and ends when the GPU finishes the rotated SDR output, before
waiting for the next flip. These are elapsed times including waits,
not GPU timestamp queries.

| Fullscreen workload | Flips | Seconds | Flips/s | Median scene | Median work | p95 work |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Strokes, general image shader | 361 | 12.016 | 30.04 | 10.04 ms | 19.43 ms | 20.28 ms |
| Strokes, separate interior | 722 | 12.020 | 60.07 | 4.13 ms | 13.35 ms | 14.12 ms |
| Strokes, repeat | 1,802 | 30.015 | 60.04 | 4.12 ms | 13.68 ms | 13.81 ms |
| 3D foil meshes | 721 | 12.016 | 60.00 | 4.13 ms | 13.52 ms | 13.70 ms |
| 3D foil meshes, 69 taps | 1,828 | 30.448 | 60.04 | 4.17 ms | 13.43 ms | 13.62 ms |

## Mesh workload

The app builds a vertex buffer once at startup. Seven strokes use
16 vertices per ring and 194 ring intervals including the caps.
The app submits 18,624 vertices as 6,208 triangles, including the
degenerate triangles at the poles. It draws the sky, strings and
confetti first, then the rotating letters with depth testing, in
one pass. It discards the depth attachment after each frame. The
112-byte uniform supplies dimensions, time, positions, pop state
and orientation. There is no readback to test a hit.

Both timed fullscreen mesh runs had one shared picture update per
flip by count. No repeated update number appeared in the final
384 flips. During the second run the Mac sent a pointer tap roughly
every 430 ms, cycling between the lanes and four heights. Some taps
miss by design. In the last 256 intervals the median was 16.656 ms,
p99 16.662 ms and maximum 16.678 ms. Neither run had a framebuffer
readback. The timer does not measure finger-to-glass latency.

In separate checks, sample strongly colored pixels on a six-pixel
grid in each lane, tap a stroke and sample again after 220 ms.
The counts for A, B and C fell from 752, 1,002 and 966 to 31, 60
and 29 respectively, with confetti in the captures. A tap in the
opening of C kept it visible. These were injected pointer events
on the physical Pi.

With Home's Source view alongside Balloons, the mesh run produced
160 flips and 160 shared updates in 8.025 s. The median scene
interval was 38.79 ms and median work 45.28 ms. The common canvas
interior optimization does not solve the cost of repainting Home.

## Repeat without tracing

Rebuild the paired image without the temporary service counters,
boot once and measure again. There were no readbacks in either
interval. The stock counters measure completed flips only.
Percentiles and maxima cover the last 256 intervals.

| Layout | Flips | Seconds | Flips/s | Median | p99 | Maximum |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Beside Home | 381 | 19.015 | 20.04 | 49.968 ms | 49.975 ms | 49.975 ms |
| Fullscreen | 1,202 | 20.017 | 60.05 | 16.656 ms | 16.662 ms | 16.663 ms |
