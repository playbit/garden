# 2026-12-22, Source scrolling on Raspberry Pi 5

M7 acceptance 6–8. Pi 5 Model B Rev 1.0 with 8 GB and Active Cooler.
Native 7.3.10-garden-pi5, 4 KiB pages, no nesting. One-shot RAM store,
GLES via native Dawn on V3D, compact coverage, KMS at 1280 × 720.
Based on 032f5720 with the [touch changes](pi5-touch.md).

## Full redraw cost

Home alone, Source on main, pointer in the namespace list. The paired
client sent a vertical wheel gesture tracing a cosine between offsets
0 and 344 over two seconds, 90 samples/s. Skip zero deltas. Force both
window layers to redraw every frame. A temporary switch omitted draw
calls by pipeline, leaving pass boundaries intact. These incomplete
frames isolate costs. The differences include interactions between draws.

| Draws omitted | Median acquire to GPU completion | p95 | Median flip interval |
| --- | ---: | ---: | ---: |
| None | 29.26 ms | 30.07 ms | 33.31 ms |
| Outlines, including text | 12.93 ms | 13.05 ms | 16.66 ms |
| Solid boxes | 27.28 ms | 28.15 ms | 33.31 ms |
| Interior fills | 25.76 ms | 26.61 ms | 33.31 ms |
| Image boxes | 28.90 ms | 29.84 ms | 33.31 ms |
| Outlines and solid boxes | 11.49 ms | 11.81 ms | 16.66 ms |

The ordinary group renderer without the layer split took 59.40 ms
median. That run also changes the edge blend passes. It cannot isolate
the cost of reusing a texture.

## Normal scrolling

Restore all drawing and the usual layer policy. Repeat the gesture
three times without stopping over six seconds. Each row is a separate
image. Cells contain median / p95 render time in ms including CPU work,
driver waits and panel conversion. The two input rates yielded 348 and
672 nonzero wheel updates. Each run delivered 29.7–30.0 flips/s.

| Trial | 60 samples/s | 120 samples/s |
| --- | ---: | ---: |
| Baseline | 28.34 / 29.15 | 28.43 / 29.23 |
| Place glyph curves directly in horizontal bands | 26.99 / 27.86 | 27.03 / 27.85 |
| Keep two crossings per scan and fetch the control point early | 28.18 / 29.02 | 28.23 / 29.02 |
| Replace inner branches with selects | 29.79 / 30.63 | 29.95 / 30.74 |

Compare RGBA16F captures at the top, after 140 and 196 more units,
back at the top and after both runs. All five matched the baseline
byte for byte in each trial. No captures during motion. None of these
experiments reached the next refresh. The direct lists also duplicate
control points across bands. All three experiments were removed.

In the baseline the mean interval from Pi input timestamp to desktop
dispatch was 74 and 83 µs respectively. For frames consuming movement,
mean age of the latest movement at the shown acknowledgment was 38.97
and 36.30 ms. These exclude Ethernet transit, physical touch sampling
and panel response. They do not capture the age of every coalesced event.
