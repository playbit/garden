# 2026-12-06, float scene records and the box: the compositor's draw, the rings' bytes and a corner's coverage, before and after

Step 1 of [the UI system](../ui_plan.md): a node record of 192 bytes in
float units in place of 120 in whole ones, a painter instance of 128
bytes in place of 64, and one box with four radii, a fill and a border
where there were a rect and an image. Before is Garden `c9f17577`, the
build of [the baselines](ui-baseline.md). After is this change.

## The machines

As [the baselines'](ui-baseline.md#the-machines): the M5 Max without a
window, the memory Display at 1280 × 800; and the web host in headless
Chromium 149 at two pixels to a CSS pixel. The Mac's one-minute load was
2.5 to 3.4 through the paired series. The screen was locked, so no
window drew.

## `tests/scenebench` on the Mac

Four compositors, booted turn and turn about beside `tests/scenebench`,
eight rounds: the base's and this change's, each as it is and with the
clock read before the memory Display's read back (the baselines' "draw
alone" probe). The base's compositors ran the base's `scenebench`.
Microseconds: the median of the eight boots' mean composite times, then
the least and the most.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 16 (15–18) | 19 (17–20) | 2,624 (2,510–2,731) | 2,626 (2,480–2,714) |
| 100 rects | 94 (90–97) | 98 (95–100) | 1,694 (1,661–1,733) | 1,711 (1,697–1,807) |
| **1,000 rects** | **174 (167–180)** | **196 (191–214)** | 1,884 (1,871–1,890) | 1,998 (1,984–2,083) |
| A full-tile image | 118 (113–121) | 112 (108–117) | 2,050 (2,028–2,069) | 1,863 (1,833–1,879) |
| 50 lines of 48 glyphs | 158 (151–159) | 205 (203–222) | 1,940 (1,919–2,006) | 1,948 (1,926–1,966) |

The slowest single draw of 1,000 rects in the 160 frames was 350 µs
before and 376 µs after; with the read back, 2,056 and 2,507 µs. The
budget is a 4 ms turn.

What moved is the bytes: 1,000 instances are 128,000 bytes where they
were 64,000, and 2,400 glyphs 307,200 where they were 153,600.

A first form of this change sent the painter's uniform, the target's
size and scale, with every frame, where the base sends it when the
target changes. That added 65 µs to every draw, an empty frame's
included (83 µs against 18). The uniform is sent when it differs from
what the shader has, as before.

A put of a rect into the scene ring took 25 and 30 ns before (the two
series' medians, 25 to 48 over 16 boots) and 49 and 50 ns after (30 to
58). The record is 208 bytes of the ring where it was 144: a 16-byte
header and the 192-byte node. A delete took 12 to 13 ns before and 13
to 14 after.

## `tests/scenebench` in the tab

Four loads of the page after, against the baselines' six. A frame's
bytes on the GPU ring, the page's time from tick to present, and the
compositor's work in thousands of instructions.

| Scene | Ring bytes, before | After | Tick to present, before | After | Instructions, before | After |
|---|---:|---:|---:|---:|---:|---:|
| An empty frame | 520 | 520 | 0.9 ms | 0.8 | 184 | 182 |
| 100 rects | 7,040 | 13,440 | 1.25 | 1.2 | 435 | 432 |
| **1,000 rects** | **64,640** | **128,640** | 2.8 | 3.0 (2.9–3.1) | 1,817 | 2,116 |
| A full-tile image | 704 | 768 | 0.95 | 0.85 | 394 | 421 |
| 50 lines of 48 glyphs | 154,240 | 307,840 | 2.3 | 3.4 (3.35–3.45) | 1,862 | 2,644 |

The text's frame is the one that moved: 2,400 instances of 128 bytes are
written by emulated code there, 0.8 million instructions more a frame.

## Home's first frame

**Mac**, the baselines' probe in both builds, eight boots each, turn
about, load 2.5 to 2.9.

| | Before | After |
|---|---:|---:|
| Elements, puts | 117, 87 | 111, 81 |
| Those puts as scene ring bytes | 13,008 | 17,632 |
| Launch to `home: on screen` | 709 ms (695–720) | 707 (700–719) |
| Describing the window | 865 µs (825–1,169) | 876 (844–923) |
| Laying it out | 7 µs | 7 |
| Reconciling | 43 µs (41–44) | 50 (49–53) |
| Compositing that frame, with the read back | 4.28 ms (3.91–4.86) | 4.30 (3.89–4.52) |

Six nodes fewer: a button was a box inside a box a unit larger, and is
one box with a border.

**Tab**, four loads after: the first present, which holds Home, 418 ms
after navigation start (414 to 423), as before. Its frame is 2,741,176
bytes of the GPU ring where it was 2,717,952, the second frame 68,096
where it was 36,288, and compositing the first 6.8 million instructions
(6.7 to 6.9) where it was 6.5.

## A corner's coverage

`tests.canvas` draws a white shape into a target of 96 × 64 pixels at
each display scale and compares every pixel's alpha with the area of the
pixel the shape covers, which it integrates by 256 slices. The largest
difference, in hundred-thousandths of a pixel:

| Pixels to a unit | A square box between pixels | A disc, radius 3.35 units | Radii of 1, 2.5, 4 and 0 units, at two places | Radius 1 unit, at 16 places between pixels | A round box of 0.6 × 0.45 units | A border of 1.25 units alone | A rounded clip |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 0.5 | 29 | 38 | 40 | 49 | 3 | 37 | 48 |
| 1 | 48 | 44 | 48 | 49 | 5 | 48 | 48 |
| 1.5 | 39 | 43 | 47 | 49 | 7 | 47 | 48 |
| 2 | 24 | 47 | 48 | 49 | 12 | 48 | 48 |
| 2.5 | 0 | 44 | 48 | 50 | 15 | 48 | 45 |
| 3 | 12 | 62 | 53 | 50 | 31 | 53 | 48 |
| 3.5 | 24 | 52 | 49 | 50 | 44 | 49 | 48 |
| 4 | 48 | 48 | 48 | 47 | 38 | 48 | 48 |

The target's alpha is a binary16, which steps by 49 hundred-thousandths
below 1: most of each figure is that step.

The coverage went through four forms. By the distance to the corner's
arc alone, a ramp a pixel wide, the largest difference was 0.075 and did
not fall with the radius: a ramp is the area only for an edge along the
pixels. As the area a straight edge covers at the arc's distance and
angle, 0.064, at a radius of 1.5 pixels. Less what the arc's bend
leaves of it, the cube of the edge's length in the pixel over 24 times
the radius, 0.014 at the places the test then drew, and as its review
found by moving the shapes, 0.04 at a radius of a pixel and 0.09 at
half a pixel. The fourth is the area itself: the part of the pixel in
the box's rectangle, less what of it lies in each corner's square
outside the arc, where the area under the arc is the trapezoid under its
chord and the bow between chord and arc. In binary32 that is within
0.001 of the area up to a radius of 8,000 pixels and 0.003 at 20,000,
by a model of the shader's arithmetic against the same in binary64.

The area costs the fragment stage a little, which shows where a frame
waits for the GPU, in the figures with the read back. `scenebench` beside
the compositor with the third form and with the fourth, six boots each,
turn about, load 3.2 to 3.8: 1,000 rects 1,988 µs (1,970–2,007) and
2,034 (2,030–2,044), the text 1,954 (1,942–1,973) and 1,976
(1,957–2,121), the image 1,871 (1,852–1,897) and 1,881 (1,857–1,888). A
box with no radius leaves `cover` before its corners. Taking every box
through them made the 1,000 rects 2,212 µs (2,180–2,235) against 2,089
(2,074–2,123).

Five changes to the shader, each run alone, each fail the test: the
border's inner corners left at the box's radii, the bow left out, two
corners' radii exchanged, a rounded clip's radii taken as zero, and an
image's filter reading the texel after a source narrower than one.

A disc of radius 6 units moved a tenth of a unit 20 times: the centre
of its alpha was within 0.02 pixel of where it should be at each step,
at 0.5, 1, 1.5 and 2 pixels to a unit.

`tests/rects`' two frames are the base's pixel for pixel: boxes on whole
pixels, a disc image at its size and three times it, a megabyte of
gradient at half its side.

## Not measured

A window on the Mac, as in the baselines: the screen was locked. Glass
time, input latency, the Raspberry Pi. `tests/hello` ran once after as a
check that the build boots, 22.655 µs and 26 ns: this change touches no
ring of `sv`'s, doorbell, scheduling, fault or mapping.
