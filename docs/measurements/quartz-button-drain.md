# 2026-12-18, Mac button dispatch in rendered Home

M5 Max, macOS 27.2, 16 KiB host pages, built-in trackpad and 120 Hz display.
Garden Linux 7.3.3, 4 KiB pages, four vCPUs, 2 GiB, EL0 without nesting.
Home ran in a 1392 × 600 point window with FIFO presentation and two
drawables. The Mac was 81% idle before launch.

## Alternating clicks

An instrumented build of the [Mac runner](../vzrun.md#1-the-input-port) alternated
ordinary AppKit dispatch and the Quartz-triggered drain on successive
clicks. Both edges of a click used the same path. The first 51 complete
clicks included 20 right clicks. Times start at the original Quartz
timestamp. The two endpoints are the view's button handler and Bedrock
putting the record on the compositor's completion queue. The clock
handshake took 241 µs, giving about ±0.12 ms uncertainty in guest times.

| Path | Button transitions | View median / p95, ms | Compositor queue median / p95, ms |
|---|---:|---:|---:|
| Ordinary | 50 | 3.870 / 8.641 | 4.208 / 8.857 |
| Quartz-triggered | 52 | 0.953 / 1.383 | 1.185 / 1.666 |

All 52 drains reached their button. In a separate run under heavy build
load, 61 of 62 did. The remaining attempt found an empty queue and
AppKit delivered the press 8.37 ms after its timestamp.

## Order and motion

In the 30-second idle run, 2,264 forwarded samples produced 2,737 records
including button positions and separate scroll axes. Every record matched
in order by kind and timestamp with one constant clock offset. This count
includes the press that began the final drag. The window was still being
dragged when the test ended, so that press is outside the click comparison.

Median / p95 times to the compositor queue were 0.667 / 0.887 ms for
movement, 0.551 / 0.943 ms for scrolling and 0.642 / 0.862 ms for dragging.
From seconds 14 through 18, all 500 moves were forwarded and Metal reported
479 displayed frames. No button drain ran during that interval. The input
times exclude rendering and presentation.
