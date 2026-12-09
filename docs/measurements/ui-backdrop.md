# 2026-12-09, backdrop: what glass costs

Step 10 of [the UI system](../ui_plan.md): a box can be filled with what
the frame has under it, blurred, with its colour over the blur
([the plan](../ui_plan.md), 3.8). In the series, before is Garden
`4345f47c`, [the GPU stream](ui-gpu-stream.md), and after is this
change on that commit, as it was before three things. One is how glass
in a dimmed scene is dimmed: two conditions a box of glass, of which
the bench's scenes take the side that does nothing. One is when the
painter's two textures grow, in a picture's first pass and no longer
before it: they grow in the first frame that needs them larger, which
is not the least of a scene's frames. The third is `main` as it has
moved since, which the change is on now: `sv`, init and how a program
gets its blob constants changed there, and nothing of how a frame is
drawn. The series was not run again. The same compiler built both. The
sizes and `tests/hello` are of this head and of the `main` it is on,
`9c0df9d0`.

## The machine

[The baselines'](ui-baseline.md#the-machines) Mac: the M5 Max, no
window, the memory Display at 1280 × 800, 60 frames a second. It was
shared, and busy: a boot started only while the one-minute load was
under 12, and the load at a boot's start was between 4.6 and 11.8, 7 at
the median. The tables have the least composite of a boot, as
[the scopes' entry](ui-scopes.md#the-machines) has it and for its
reason: the median of the boots' leasts, then the least and the most.

## The scenes there were

Four compositors beside `tests/scenebench`, 30 rounds, turn and turn
about: before and after, each as it is and with the clock read before
the memory Display's read back ([the baselines'](ui-baseline.md) "draw
alone"). Before ran the bench's ten scenes and after its thirteen, of
which these are the ten. Microseconds.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 8 (5 to 13) | 7 (4 to 13) | 1,381 (1,066 to 1,947) | 1,384 (1,118 to 1,858) |
| 100 rects | 44 (29 to 95) | 52 (28 to 95) | 1,623 (1,129 to 3,115) | 1,504 (1,125 to 2,342) |
| 1,000 rects | 189 (149 to 326) | 201 (141 to 347) | 1,970 (1,549 to 2,596) | 1,940 (1,561 to 2,594) |
| A full-tile image | 17 (13 to 26) | 18 (13 to 27) | 1,655 (1,238 to 2,223) | 1,609 (1,209 to 2,049) |
| 50 lines of 48 glyphs | 146 (128 to 296) | 149 (128 to 362) | 1,910 (1,450 to 3,307) | 1,778 (1,394 to 2,523) |
| 100 shadows of blur 8, corners of 8 | 36 (26 to 102) | 38 (24 to 80) | 2,419 (1,977 to 3,682) | 2,402 (2,034 to 3,563) |
| 100 rects in a group at a half, one picture | 64 (50 to 161) | 66 (49 to 137) | 1,812 (1,314 to 3,171) | 1,768 (1,398 to 2,962) |
| 100 rects in a group with a rounded clip | 38 (27 to 87) | 43 (29 to 89) | 1,542 (1,178 to 2,895) | 1,555 (1,193 to 3,149) |
| 8 groups at a half of two rects that overlap, 8 pictures | 106 (88 to 175) | 108 (86 to 145) | 1,808 (1,359 to 2,568) | 1,825 (1,382 to 2,553) |
| 100 rects that shimmer | 39 (27 to 70) | 41 (28 to 82) | 1,516 (1,111 to 2,088) | 1,510 (1,232 to 2,015) |

No scene is told apart: each pair's medians are within the other's
least and most, drawn alone within 12 µs of each other. From a present
to its frame shown is 15.9 to 16.2 ms before and after for every scene
but two, which are as they were: the empty frame, a boot's first (17.0
and 16.7), and the shimmer (32.0).

What the change adds to a frame with no glass: the boxes that read are
counted while the frame's rows are placed, and a frame with none is
drawn straight onto its target as before, with no texture and no pass
for one.

## Glass

The bench's last three scenes are its second, 100 rects, with glass
over them. The same 30 boots of the compositor after. Microseconds, and
milliseconds in the last row.

| | 100 rects | Under one pane of 320 by 200, blur 8 | Under one pane over the tile, blur 24 | Under 8 panes of 120 by 200, blur 8 |
|---|---:|---:|---:|---:|
| Draw alone | 52 (28 to 95) | 80 (66 to 102) | 88 (71 to 159) | 208 (184 to 292) |
| With the read back | 1,504 (1,125 to 2,342) | 1,960 (1,566 to 2,410) | 2,362 (2,000 to 3,224) | 3,536 (3,149 to 4,068) |
| From a present to its frame shown, ms | 16.2 | 17.0 | 16.2 | 16.2 |

**A pane of glass costs the compositor's own side 20 to 40 µs.** It
ends the part of the frame staged so far and stages three or four
passes for its picture, and a frame with glass ends with one more that
draws the ground onto the target: 28 and 36 µs more than the 100 rects
alone for one pane, 156 for eight.

**With the GPU's work, a pane costs a quarter to one millisecond a
frame.** The read back waits for the GPU, so its figure has what the
passes cost there: 0.46 ms more for a pane of 320 by 200 at a blur of
8, 0.86 ms for one over all 1,280 by 800 at a blur of 24, and 2.03 ms
for eight panes, a quarter of a millisecond each. A tick is 16.7 ms at
60 frames a second and 8.3 at 120. What the same passes cost with a
window, where nothing is read back, was not measured.

The time from a present to its frame shown is as without glass. The
first glass scene's 17.0 has that scene's first frame in its mean,
below.

## The first frame with glass

The painter builds the backdrop's two pipelines when a box first reads
(`std.paint.backdrop`), and the store makes the ground then. In the
series that is the first frame of the first glass scene, which is the
scene's most: 13,638 µs with the read back (10,612 to 19,562 over the
30 boots) where the scene's least is 1,960, and 248 µs drawn alone
(139 to 530). **The first frame with glass takes about 11 ms more, on
the host**, once in a compositor's life: a frame that is a tick late at
60 frames a second. These boots were not the build's first, so the
host had the shaders it compiled before.

## By blur and by size: a trial

One boot each of bench scenes that are not kept, the least composite
of 20 frames with the read back, the one-minute load between 11.7 and
14.5. The columns are two builds of the painter: with a picture's mean
taken in one pass of up to 16 pixels a side, and as it is, in passes of
4 a side. A blur under 12 pixels is the same code in both, so those
rows show what two boots differ by: 0.2 to 0.6 ms. Microseconds.

| 100 rects under | One pass | Passes of 4 |
|---|---:|---:|
| No glass | 1,563 | 1,768 |
| A pane of 16 by 16, blur 24 | 2,076 | 1,874 |
| A pane of 640 by 400, blur 24 | 3,401 | 2,398 |
| A pane over the tile, blur 1 | 2,759 | 3,050 |
| blur 2.9 | 3,414 | 3,970 |
| blur 5.9 | 2,468 | 2,864 |
| blur 8 | 2,240 | 2,411 |
| blur 23.9 | 2,584 | 2,404 |
| blur 24 | 3,846 | 2,507 |
| blur 64 | 4,060 | 2,222 |

**A pane whose picture is the mean of 16 by 16 pixels cost 2.3 ms with
the mean in one pass, and costs 0.7 with it in two of 4 by 4.** At a
blur of 24 pixels the picture has a texel for 16 by 16 pixels, 4,000
texels under the tile. One pass reads 256 pixels for each, a million
reads, as many as the pass for a blur of 23.9 makes for its 16,000
texels of 64 pixels, and that pane cost 1.0 ms: a loop in one fragment
is not spread over the GPU as fragments are. So a pass takes the mean
of 4 pixels a side at most (`MEAN`, `src/std/paint.g`), and a coarser
picture takes a second pass.

**The costliest glass for its area is the least blurred.** Under a
deviation of 3 pixels the picture is of the target's own pixels, and a
pass of the Gaussian reads up to 23 of them for each: over the whole
tile at 2.9 pixels that was 1.9 and 2.2 ms more than no glass, where
every blur from 8 pixels was 0.5 to 0.7 more as the painter is now. A
coarser picture under 3 pixels is not the rule because it is further
from the Gaussian: see "How near the Gaussian", by hand.

The pane of 16 by 16 pixels is what glass costs whatever its size: the
frame drawn onto the ground in two parts, four passes for the picture
and the ground drawn onto the target. In its two boots that was 0.1
and 0.5 ms.

## The most a program's glass costs: a trial

A frame draws 8 boxes of glass at most. One boot each of two benches
with scenes that are not kept, at this head, the least composite of 20
frames with the read back, the one-minute load 13.8 and 15.8.
Microseconds.

| 100 rects under | |
|---|---:|
| No glass | 1,511 |
| A pane over the tile, blur 2.9 | 3,271 |
| 8 panes over the tile, blur 2.9 | 6,725 |
| 8 panes over the tile, blur 24 | 5,618 |
| 100 boxes of a color over the tile, each 3 parts in 100 opaque | 5,149 |
| 200 | 8,874 |
| 400 | 9,673 |
| 800 | 16,829 |
| 1,600 | 33,961 |

**Eight panes over all of the display at the costliest blur cost 5.2
ms a frame more than none, which is what 100 to 200 boxes over all of
it cost**, and a scene may hold 4,096 nodes. So what a program can
make the compositor spend on a frame is bounded by counts, as it was,
and glass does not raise it. At 2,560 by 1,600 a pane over all of it
under 3 pixels is past the textures' limit and is made at half the
texels, as many as here. That was not run.

| An empty frame under | Textures as the panes need | Textures of the tile's size |
|---|---:|---:|
| No glass | 1,680 and 1,540 | |
| A pane of 16 by 16, blur 24 | 1,713 | 1,967 |
| 8 panes of 16 by 16, blur 24 | 3,701 | 3,576 |

The painter's two textures do not shrink while glass shows, and each
pass of a picture clears the whole of the one it draws onto. After a
pane over the tile had made them 1,344 by 832 the small panes cost
what they do on textures of 64 by 64, within what two scenes of one
boot differ by. A pane of 16 by 16 costs about a quarter of a
millisecond: five passes, of almost no pixels.

## How near the Gaussian

`tests.scenebackdrop` draws an edge under glass, white beside black,
and compares each pixel with the integral of the Gaussian asked for.
The worst pixel, in hundred-thousandths of white, the same on Metal
and in the browser tab (headless Chromium 149):

| Blur | 2 pixels | 8 | 20 | 64 | 4 units at two pixels a unit |
|---|---:|---:|---:|---:|---:|
| The worst pixel is off by | 47 | 442 | 401 | 195 | 442 |

The test's bound is 1,000. A pane of blur 8 over a pane of blur 8 is
within 1,500 of one blur of their root sum of squares, and one pane of
8 is 7,000 from it. A white corner under a pane of blur 8 that begins
at pixel 58, 11, away from the target's corner and from the picture's
texels, is within 624 of the product of the two integrals at every
pixel of the pane. With the picture drawn a texel lower the corner is
15,197 off, and with it a texel to the right an edge is 19,733 off.

By hand, with no test kept: a picture that would take the painter's
textures past their limit is made at fewer texels, which no frame of
the test reaches on its target of 128 by 64. With the limit lowered to
8,192 texels the pane blurred by 2 pixels was made at 2 pixels a
texel, and its worst pixel was 1,091 off where it is 47 at a texel a
pixel. The other figures were as above.

## Memory

While glass shows the compositor holds the ground, 8 bytes a pixel of
its target: 7.8 MiB at 1,280 by 800, 112.5 MiB at 5,120 by 2,880. The
painter's two textures grow to the widest picture made and the
tallest, 32 MiB each at most, and a picture that would have them be
more is made coarser. The first frame with no glass gives all three
back, which the test reads from the store. No figure here is of the
GPU's own memory.

## The C

Bytes of C, then of the binary.

| Program | C before | C after | Binary before | After |
|---|---:|---:|---:|---:|
| Home | 12,676,313 | 12,773,011 | 1,551,620 | 1,563,340 |
| The compositor | 9,571,674 | 9,657,958 | 810,332 | 818,108 |
| The gallery | 2,957,793 | 3,039,349 | 539,652 | 558,580 |

Home's C is 858,477 bytes under what the compiler ends a program at
(`EMIT_CODE_MAX`, 13,631,488). Home draws no glass: the 96,698 bytes
are the store's and the painter's, which it has for its own display.
With `std.paint.backdrop` drawing its passes itself, a call that can
suspend, Home's C was 380 KB more: the function was compiled into
every place the frame's draw is. As a function that only stages, which
the draw's loop calls once a turn, it is what the table has.

## `tests/hello`

Three boots of this head's build, the one-minute load 13 after an hour
at 16 to 118: 1,202, 1,264 and 1,278 ns a round trip, 6 ns a batched
op. Of the change before its review, on this `main`: 1,202, 1,205 and
1,239 ns with the load at 8, and 1,413 to 1,481 with it at 49. The
change before `main` moved, three boots with the load at 13: 1,137,
1,151 and 1,153 ns, 5 ns. [The README's row](README.md) is 1,115 to
1,202 ns and 5 to 6 ns. The change touches nothing that `sv`, the cell
runtime or `tests/hello` is built from: what this head has of them is
`main`'s.

## Not measured

- A display. Every figure is of the memory Display, whose read back
  waits for the GPU. With a window's surface the ground's draw onto the
  target is one more pass onto the drawable, and nothing waits. At two
  pixels a unit a pane has four times the pixels. Nobody has looked at
  glass on a display or on the Pi.
- The GPU's own time and memory. The read back's wait stands for the
  first, and nothing here is of the second.
- A series by blur and by size: the trial above is one boot a figure.
- The series on `main` as it is now.
- The tab's own times. The step's test passes there with the Mac's
  figures and the gallery's page draws; no series ran in it.
- Glass that fades or that something scrolls under, by the tick: each
  frame pays what one composite does above, and no figure is of a run
  of them.
- Home with glass: Home has none.
- What the passes cost in power.
