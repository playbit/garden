# 2026-12-22, Balloons on Raspberry Pi 5

M7 acceptance 6–8. Physical Raspberry Pi 5 Model B Rev 1.0 with 8 GB,
Active Cooler and Touch Display 2 at 1280 × 720. Garden Linux
7.3.10-garden-pi5 with 4 KiB pages, no nesting. One-shot RAM store,
native Dawn on V3D GLES, KMS. Based on 032f5720 with the
[touch changes](pi5-touch.md) and Balloons.

## Workload

From Home's initial Source view launch `balloons.main` and leave Home
beside it. Each acknowledgment lets the app draw again. One uniform
holds the clock, dimensions and three positions, sizes and burst
fractions. One instanced draw renders the sky and balloons into a
shared linear RGBA16F texture. The app sends a new frame even if
there has been no input. Confetti is drawn only during pops.

Measure 19 seconds with both windows visible. Use the title bar
to take Balloons fullscreen and let it settle for three seconds.
Measure another 20 seconds. No taps, captures or framebuffer readbacks
during either interval. Divide the change in the KMS flip count by
elapsed time between paired stats requests on the Mac. Interval
percentiles cover the final 256 intervals. Flip counts can include
repeated images and do not measure touch latency.

## One texel per pixel

The original image shader walks each source pixel covered on each axis,
even for a single aligned texel. The change skips those loops when both
steps are one, the footprint starts at an integer coordinate and the full
texel is inside the source bounds. Fractional crops, resizing and edge
filtering still use the original area weights. No new caching.

| Shader | Layout | Flips | Seconds | Flips/s | Median interval | p99 interval |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Direct sample | Beside Home | 381 | 19.008 | 20.04 | 49.97 ms | 49.98 ms |
| Direct sample | Fullscreen | 601 | 20.021 | 30.02 | 33.31 ms | 33.32 ms |
| Original | Beside Home | 286 | 19.012 | 15.04 | 66.62 ms | 66.64 ms |
| Original | Fullscreen | 601 | 20.020 | 30.02 | 33.31 ms | 33.32 ms |
| Direct sample, repeat | Beside Home | 380 | 19.011 | 19.99 | 49.97 ms | 49.98 ms |
| Direct sample, repeat | Fullscreen | 601 | 20.011 | 30.03 | 33.31 ms | 33.32 ms |

A paired tap at A replaced it with confetti while B continued to rise.
This is simulated pointer input on the physical Pi. On the Mac an
offscreen run also popped all three letters in quick succession.
