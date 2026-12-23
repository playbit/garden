# 2026-12-22, starting a drag on Raspberry Pi 5

Physical Pi 5 Model B Rev 1.0, 8 GB, Active Cooler, 1280 × 720 Touch
Display 2. Native Linux 7.3.10-garden-pi5, 4 KiB pages, no nesting.
Paired one-shot Garden, RAM store, Dawn GLES on V3D, compact coverage,
KMS and normal scheduling. Baseline 032f5720. M7 acceptance 6–8.

## What the clocks cover

A temporary trace used monotonic timestamps on the Pi. The paired
debug client sent pointer records over Ethernet. The input clock starts
on the Pi, so network travel and touch sensing are outside these times.
Delivery ends at desktop input dispatch. For frames consuming movement,
age runs from the latest move to the compositor's shown acknowledgment.
A frame may coalesce moves or show only a cursor change. The render
interval runs from surface acquisition through GPU completion including
conversion, CPU work and any waits in the service. Flip intervals use
KMS acknowledgments. Neither measures light from the panel.

The Pi OS Goodix input device reported a 17 ms poll setting. The
Touch Display 2 overlay supplies no interrupt to the driver. At Garden's
250 Hz a 17 ms delayed work request rounds up to five ticks. Garden
now requests one tick (4 ms). I²C, scheduling and the controller's
scan rate still affect delivery.

## Physical touch

On the 4 ms image, nine physical strokes with movement produced
235 pointer moves. The mean within-stroke gap was 14.69 ms, with
a maximum of 32.01 ms. These are delivered moves, including any
coalescing. All nine showed zero reports from the slot decoder.
The kernel prefixes the Goodix device name with its I²C address,
so Bedrock's exact name check selected Linux pointer emulation.
Only the first finger moved the pointer. The previous timing
window had already rolled out of the log. These samples cannot
establish the controller scan rate or the gain over 17 ms polling.

The Pi OS event device had the direct-input property, the four
required multitouch axes and ten slots. The updated decoder read
those properties and initial slot values from the device. A Pi OS
test replayed synthetic slot changes plus ordinary pointer events
through that decoder. One finger produced a drag. Two, three and
four produced distinct scroll, pan and Skyview events.

On Garden with capability detection, a physical retest recorded
five four-finger strokes on the Skyview axis, two three-finger
strokes on the pan axis and three two-finger vertical scrolls.
The person using the Pi confirmed that the content scrolled, the rail
moved and Skyview opened. The trace recorded the first delta of each
gesture and its end or cancellation as fingers lifted.

The longer burst of Source scrolling after the taps had 57 flips
spanning 2.382 s from first to last acknowledgment. Median time from
acquisition through completion was 35.59 ms, over two 60 Hz refresh
periods. Scrolling changes the window's contents and cannot reuse
the entire body as a title drag can. The gesture log records sequence
numbers without timestamps, so this groups adjacent flips between
idle gaps over 500 ms. It does not measure the scroll's input latency.

## Home alone

Hold the caption for 250 ms, then send five seconds of horizontal
sinusoidal motion (±50 px, 5 radians/s) with ±6 px of vertical variation.
The first sample has zero displacement. Reported rates count all flips
during motion, including any extra redraws. Each row is one run.

| Requested moves/s | Mean delivered gap | Mean dispatch delay | Median render | p95 render | Mean move age at acknowledgment | Flips/s before → after |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 40 | 25.02 ms | 71 µs | 7.12 ms | 7.77 ms | 16.50 ms | 41.75 → 41.80 |
| 60 | 16.73 ms | 130 µs | 7.13 ms | 7.74 ms | 22.85 ms | 57.54 → 59.74 |
| 125 | 8.02 ms | 92 µs | 7.21 ms | 7.43 ms | 19.68 ms | 57.97 → 59.18 |

Before, the first acknowledgment after a move took 72.6–77.5 ms.
After, it took 15.4–21.9 ms. Keeping the raised body and stationary rail
ready at rest traded higher median render time (previously 4.5–4.6 ms)
for avoiding the initial 63–70 ms padded repaint. The 60 and 125 Hz
runs still had one and four gaps over 25 ms respectively. At 40 Hz,
86 gaps exceeded 25 ms. Quick rendering cannot supply missing samples.

An intermediate version lost the cache after cursor-only flips near
the viewport edge. It needed to repaint each newly exposed column
until the whole body was visible. At 125 Hz it delivered 274 flips in
five seconds, with a 27.24 ms p95 render. Validating the same two images
across cursor-only snapshots brought that to 296 flips and 7.43 ms p95.

## Two windows and repeats

Run tide_clock beside Home as in the [multi-window test](pi5-multi-window.md).
In an intermediate build, fading the neighboring caption repainted
the stationary picture for about 30 ms per frame at pickup. Keeping
the caption visible eliminated those misses. At 60 and 125 injected
moves/s the clock delivered 294 and 295 flips in five seconds. Median
render was 7.21 and 7.34 ms, p95 was 8.34 and 7.67 ms, respectively.
Mean dispatch delays were 257 and 146 µs. Mean move ages at
acknowledgment were 17.50 and 19.12 ms.

In separate 12-second runs of 1 px every 8 ms with reversals at
40 and 200 px, Home alone delivered 719 and 720 flips. The clock
beside Home delivered 720 in both runs. No timed readbacks.
The repeated captures at +24 px matched pixel for pixel in each
layout. These steady runs start after the first move.

## One 24 px step

Alternate a press held 280 ms before a step with sending press
and step together in one request. Check the flip count and title
position after 270 ms, return to origin and release. Run three of each kind
with Home alone and three of each with the clock beside Home. Then
narrow Home and repeat nine of each with the clock. Combined samples exercise the shape of the first
touch drag report after the motion threshold. They skip the wait
for that report. When there are two flips the trace cannot identify
which one first displaced the window.

| Input sequence | Trials | Flips per step | Median first render | Median first ack | First ack range | Within 16.67 ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Held, then move | 15 | 1 | 11.8 ms | 24.02 ms | 14.50–34.04 ms | 4/15 |
| Press and move together | 15 | 2 | 12.8 ms | 25.00 ms | 16.72–119.45 ms | 0/15 |

The title moved exactly 24 px in every trial. Both layouts each had
one combined-input outlier in their first six trials. Home alone took
119.45 ms and the clock took 66.65 ms. Both hit the cache. The long
part was between texture acquisition and entry to present (112.23 and
45.67 ms), before conversion and waiting for KMS. This trace does not
separate CPU scheduling, command replay and driver waits inside that
interval. After resizing Home with a drag from (672, 366) to (208, 366),
the nine combined trials peaked at 36.77 ms for the first acknowledgment.
A single flip is achievable with a held caption, but the end-to-end
one-refresh goal remains open.
