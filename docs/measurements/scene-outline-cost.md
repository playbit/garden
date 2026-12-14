# 2026-12-13, outline glyphs, time to finish a frame

[Moving the 50 labels to GlyphRun](scene-glyph-runs.md) added 0.15 ms
to draw and 5.34 ms to the memory Display composite. The clocks stop
at different points. In [rungpu](../../src/sys/desktop.g), the temporary
draw timer stopped as soon as the scene was recorded.
[Queue submission](../../src/std/wgpu/queue.g)
appends to the wire buffer. [SDR conversion](../../src/std/paint/sdr.g)
adds another pass and a texture-to-buffer copy. Mapping the result
flushes pending work and waits for the pixels. The composite clock
stops there, before presenting. A window skips this readback.

## Separating the waits

Same [M5 Max Garden VM](README.md#the-usual-machine), EL0 without
nesting, macOS 27.2, Metal, incognito, 1280 × 800 at 60 Hz. Use
`tests/scenebench.c` with the client timer and builds from the previous
entry. Compare bitmap (27722c44), positioned ([#257](https://github.com/playbit/garden/pull/257)
at 1762ec8b), the same positioned build with the glyph clip, and a
diagnostic build of 1762ec8b that returns 1 from WGSL `coverage`.
This last control draws solid
quads with the same 2,400 placements and original geometry. It gives
wrong pixels on purpose. Each build used its own shader catalog.

Four rounds of four boots, rotating each variant through each position.
Time with `cpuTicks` in the compositor. On even frames add
`wgpu.queue.onsubmittedworkdone` after `gpu.frame` and after submitting
the SDR pass and copy, before `mapasync`. On odd frames take the same
timestamps without waiting. Log after timing. Skip the first pair of
each scene to exclude warmup. Of 20 frames per scene per boot this leaves 36
per variant and timing method over four boots. All 16 boots completed.

Medians in ms. Each column has its own median. The two waits serialize
work and include wire flush, GPU service, host scheduling, execution and
the reply. These are elapsed times, with no GPU timestamp queries.

| With two extra waits | Bitmap | Positioned | Clipped | Solid control |
|---|---:|---:|---:|---:|
| Sync, walk and record scene | 0.46 | 0.40 | 0.42 | 0.41 |
| Wait for scene | 1.53 | 7.55 | 4.97 | 1.57 |
| Record and wait for SDR and copy | 0.93 | 0.97 | 1.06 | 0.96 |
| Map, transfer 4,096,000 bytes and unmap | 6.56 | 6.64 | 6.76 | 6.60 |
| Whole composite | 9.49 | 15.47 | 13.34 | 9.49 |

| Without extra waits | Bitmap | Positioned | Clipped | Solid control |
|---|---:|---:|---:|---:|
| 50 rows, draw | 0.42 | 0.38 | 0.42 | 0.39 |
| 50 rows, whole composite | 8.50 | 14.27 | 11.72 | 8.53 |
| Range of four boot medians | 8.41–8.64 | 11.19–14.47 | 11.32–13.59 | 8.40–8.67 |
| Empty composite | 7.67 | 7.75 | 7.79 | 7.97 |
| 1,000 boxes, whole composite | 8.47 | 8.41 | 8.67 | 8.37 |

One-minute load averages were 214–231 at boot. All five one-second
`iostat` samples at the start of each of the 16 boots showed 0% CPU
idle to the nearest percent.
The scene wait nevertheless tracked analytic coverage. Removing its
shader work brought the whole frame within 0.04 ms of bitmap.
The positioned scene wait had boot medians of 6.79–7.82 ms against
4.94–5.01 ms clipped. Without the waits, clipping saved time in
three of four rounds. These runs cannot reconstruct individual stalls
in the earlier measurement.

## Work avoided

The outline preparer pads each side by 1/8 of the longer ink dimension,
or 1/10 of the longer padded dimension. Keep that box for mapping the
curves. Clip only the quads for locally prepared Inter and CJK glyphs,
leaving a 16-bit coordinate step and just over half a device pixel
around the ink. An outline supplied by a client can use its entire box.

For the 50 rows, dump the prepared bounds of the printable Inter
glyphs, scale to 14 units per em and intersect each quad with its
16-glyph packet. Summing areas including overlaps gives approximately
373,000 square pixels before and 196,000 after, down 47%. This estimates
geometry. Hardware fragment counts can differ. The 150 puts, 62,400
scene bytes and zero traffic per unchanged frame stay the same.
The measured compositor binary grew from 960,612 to 962,260 bytes.

Four exploratory rounds (24 boots, same timing, six variants) also
tried finding side crossings in the horizontal band scan. The median
composite without extra waits was 13.88 ms versus 13.79 ms unchanged.
A prototype clip alone took 11.67 ms and the combination took 11.48 ms.
Their boot medians overlapped (9.51–11.90 and 11.37–12.08 ms).
The smaller change keeps the shader and outline format intact.

## Stock composite timer

Three more rounds rotated each build through each position with the
stock compositor and no extra waits or probes. All nine boots completed.
As in the original measurement, take all 20 frames including cold starts,
then the median of the three boot means. Times in ms, with the range of
means for the rows. One-minute Mac load averages were 208–232 at boot.

| Stock timer | Bitmap | Positioned | Clipped |
|---|---:|---:|---:|
| 50 rows, composite | 8.58 (8.56–12.88) | 14.60 (14.11–15.32) | 12.01 (11.94–12.46) |
| 50 rows, present to shown | 15.59 | 18.94 | 15.39 |
| Empty composite | 9.09 | 9.75 | 9.20 |
| 1,000 boxes, composite | 8.75 | 8.78 | 8.36 |

The clip saved 2.59 ms at the median and still left a 3.43 ms gap to
bitmap. Even an empty memory Display composite exceeded the unchanged
4 ms budget. The 6–7 ms to map and transfer a frame in the probe is a
separate cost shared by all variants. No idle-host or window timing
was taken here.
