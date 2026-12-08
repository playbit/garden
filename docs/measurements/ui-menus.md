# 2026-12-07, menus: what surfaces cost a frame that shows none, and what a shadow costs

The third part of step 5 of [the UI system](../ui_plan.md): the scene
has surfaces, drawn after every tile and ended by the compositor, and a
box may carry a blur, its shadow
([the protocol](../m4.md), "Surfaces"). Before is Garden `a738c2fb`,
[the kit's text in Inter](ui-inter.md). After is this change. The same
compiler built both.

## The machines

As [the baselines'](ui-baseline.md#the-machines): the M5 Max without a
window, the memory Display at 1280 × 800; and the web host in headless
Chromium 149 at two pixels to a CSS pixel.

The Mac's series were taken in the evening with the screen locked, the
Mac on its charger and nobody at it for over an hour, each boot begun
while the one-minute load was under 5. Other sessions held it between
2.5 and 4.0. A frame's times were in the slower of the two modes
[the scrollbars' entry](ui-scrollbars.md) met, about twice the
[states'](ui-states.md) sitting, for both builds. So the figures below
tell before from after and do not compare with that entry's, and
[the README's row](README.md) keeps its figures.

The series are of `88f26953`. The review's fixes after it give the
compositor one comparison more a turn, for the ends it has to tell,
and are in the round shadows' series alone, but for two that came
after it and run at a press and at a full list of ends.

## `tests/scenebench` on the Mac

Four compositors beside `tests/scenebench`, six rounds, turn and turn
about: before and after, each as it is and with the clock read before
the memory Display's read back ([the baselines'](ui-baseline.md) "draw
alone"). No scene of these five has a surface or a blur.
Microseconds: the median of the six boots' mean composite times, then
the least and the most.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 13 (11–16) | 14 (12–17) | 2,961 (2,719–3,338) | 3,081 (2,586–3,287) |
| 100 rects | 248 (225–262) | 256 (252–279) | 3,848 (3,389–4,345) | 3,926 (2,734–4,343) |
| 1,000 rects | 507 (430–554) | 542 (367–564) | 3,796 (3,432–4,195) | 3,575 (3,127–4,350) |
| A full-tile image | 185 (180–232) | 210 (181–213) | 3,244 (2,881–3,920) | 3,914 (3,329–4,133) |
| 50 lines of 48 glyphs | 570 (472–626) | 616 (448–629) | 3,910 (3,561–4,684) | 4,010 (3,406–4,740) |

Not told apart. The image's 3,244 before is the low one of its kind:
the same after build's other six boots (below) read 3,680
(3,349–4,009) and 193 (165–233) drawn alone, and the scrollbars' two
builds, taken again in the same evening, 3,956 and 3,876. What the
change adds to a frame with no surface: the walk asks of each node
whether it is a surface, and after the tiles a count of the surfaces
it met is zero. A box's instance is as large as it was, 128 bytes of
the GPU ring: the blur took a word that was spare. A put of a node
read 146 and 121 ns before in the two series and 137 and 124 after.

## A shadow

`tests/scenebench` has a sixth scene: its 100 boxes of 40 × 40 once
more, each seen through a Gaussian of 8 units, its corners round by 8,
as a menu casts one. A shadow is drawn as far as three and a half of
its blur's deviations past its box, so each of these covers nearly six
times the pixels its box did, and the hundred about as many as the
display has. A pixel of one is in reach of 1.7 corners on average and
of all four in a tenth of them, and a corner in reach is two integrals
of up to fifteen points. The same scene with square corners, which
take no integral, is the bench as `88f26953` had it. Both beside this
change's compositor, as it is and with the draw-alone probe, six
rounds, turn and turn about, the one-minute load between 2.8 and 3.2:

| µs | Draw alone | With the read back |
|---|---:|---:|
| 100 rects, the twelve boots of each | 288 (225–309) | 4,042 (3,176–4,300) |
| 100 shadows, square corners | 250 (179–265) | 3,240 (2,502–4,064) |
| 100 shadows, corners of 8 | 234 (117–260) | 5,025 (3,611–5,197) |

**A shadow costs the compositor what a box does**: one instance, no
texture and no pass of its own. **Its round corners cost the GPU.**
The read back waits for the frame, and there a frame of the round
shadows took 0.9 ms more than the rects of its own boot (the median of
six differences, 0.06 to 1.2), where the square ones took 0.7 ms less
than theirs (five of six less). A boot's least composite was 1.7 to
1.8 ms for the square shadows in five boots of six, and 2.5 to 4.2 for
the round ones. So about a millisecond of the M5 Max's GPU for a
display's worth of round shadow. The gallery's menu, 200 wide with a
blur of 10, casts a twentieth of that.

In the tab, three runs of the round shadows: a frame of the 100 is
13,440 bytes of the GPU ring, as the 100 rects' is, the compositor
runs 386 thousand instructions for it where the rects take 401, and
from tick to present the run medians are 1.1 to 1.2 ms where the
rects' are 1.4 to 1.5. Neither figure waits for the GPU to finish the
frame, and the shadows are the last scene and the rects the second, so
the tab says what the Mac's draw alone says, that the compositor's
work is a box's, and nothing of what the corners cost a GPU.

`tests.canvas` holds twelve shadows to the Gaussian's integral summed
numerically, on Metal and in Chromium alike: within 0.00054 of full
coverage for a blur of a pixel or more, 0.00215 for half a pixel and
0.01381 for a quarter.

## A description of 2,000 elements

`tests.uidemo`, as in [the library's entry](ui-library.md): six boots
each beside the same compositor, turn and turn about, medians, then
the least and the most of the whole.

| µs | Build | Layout | Reconcile | Whole |
|---|---:|---:|---:|---:|
| All new, before | 3,587 | 40 | 719 | 4,359 (4,280–4,514) |
| All new, after | 3,571 | 42 | 680 | 4,306 (4,249–4,507) |
| The same, mean of 10, before | 299 | 37 | 350 | 689 (680–695) |
| The same, mean of 10, after | 294 | 40 | 350 | 681 (678–695) |
| One changed, mean of 10, before | 389 | 51 | 485 | 925 (784–1,014) |
| One changed, mean of 10, after | 368 | 49 | 458 | 875 (695–992) |

The same. A `Box` has four more words (a shadow's blur, its drop and
its colour, and the corners that stay square), and a description that
names none of them pays nothing that shows.

## Home's first frame

Home booted as the display's owner, the time from the launch to
`home: on screen`, six boots each, turn and turn about:

| ms | Median | Range |
|---|---:|---:|
| Before | 694 | 692–732 |
| After | 698 | 635–722 |

The same.

## `tests/hello`

24.1 µs a synchronous round trip and 27 ns a batched op, one boot
under the evening's load, where [the README's rows](README.md) have 22
to 25 µs and 26 to 29 ns. The change does not touch `sv` or the cell
runtime.

## The C

| Bytes | Before | After |
|---|---:|---:|
| Home's types, declarations and functions in C | 11,690,139 | 11,915,167 |
| Its functions, of the 13,631,488 the compiler allows (lang/emit.h) | 10,824,436 | 11,042,044 |
| Home's binary | 971,660 | 986,164 |
| The gallery's types, declarations and functions in C | 1,639,458 | 1,767,572 |
| The gallery's binary | 322,452 | 349,244 |
| The compositor's types, declarations and functions in C | 8,942,042 | 9,065,543 |
| The compositor's binary | 757,708 | 770,396 |

Home is its display's owner, so the store, the host and the pointer's
handling are compiled into it with the kit: 217,608 bytes of
functions for surfaces, shadows and menus, with 2.6 million left.
The telling of ended surfaces sends, and what sends is compiled into
each place that calls it: the display's owner tells once, after each
turn of its loop. Telling where the chain is ended, at a press and at
Escape, was 48,000 bytes more of Home, and telling after a present
and after an input record, as `88f26953` did, 8,848 bytes more of the
compositor's binary.

## The tab

`tests.scenesurface`, `tests.uilibrary` and `tests.canvas` print the
Mac's lines in headless Chromium 149, and `tests/rects` its surfaces'
and its blur's. The gallery's Menus page there shows its shadows, a
menu and the menu of its last row, and Home its thread menu. The
change adds no command of the GPU: a shadow is the box's pipeline with
one more branch of its fragment shader.

## Not measured

- **A quiet Mac in the faster mode** (above), and what puts a sitting
  in one mode or the other: not the screen's lock, which both of this
  evening's series had.
- A window on the Mac, as for the entries before this one.
- A round shadow's pixels on a slower GPU than the M5 Max's, on a
  window's surface, and at large blurs over large boxes. Its corners
  are the cost (above), and fewer points for a blur that is large
  beside its radius were not tried.
- A pointer's move and a key while a chain shows. Each asks once
  whether the frame on screen has a surface, a comparison of two
  counts.
- A frame with a menu open. It is a tile's rows and a few more.
