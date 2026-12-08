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
more, each seen through a Gaussian of 8 units. A shadow is drawn as
far as three and a half of its blur's deviations past its box, so each
of these covers nearly six times the pixels its box did. Beside the
two after builds, the same six rounds:

| µs | Draw alone | With the read back |
|---|---:|---:|
| 100 rects | 257 (230–288) | 4,196 (3,247–4,261) |
| 100 shadows of blur 8 | 218 (189–263) | 4,243 (3,690–4,388) |

**A shadow costs the compositor what a box does**: one instance, no
texture and no pass of its own. What its pixels cost the GPU does not
show beside the read back here.

In the tab, three runs: a frame of the 100 shadows is 13,440 bytes of
the GPU ring, as the 100 rects' is, the compositor runs 392 thousand
instructions for it where the rects take 395, and from tick to present
the run medians are 1.0 to 1.1 ms where the rects' are 1.2 to 1.3. The
shadows are the last scene and the rects the second, so the tab's
figures say no more than that a frame of shadows is not slower.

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
| Home's types, declarations and functions in C | 11,690,139 | 11,914,561 |
| Its functions, of the 13,631,488 the compiler allows (lang/emit.h) | 10,824,436 | 11,041,415 |
| Home's binary | 971,660 | 980,476 |
| The gallery's types, declarations and functions in C | 1,639,458 | 1,756,630 |
| The gallery's binary | 322,452 | 347,468 |
| The compositor's types, declarations and functions in C | 8,942,042 | 9,080,512 |
| The compositor's binary | 757,708 | 778,916 |

Home is its display's owner, so the store, the host and the pointer's
handling are compiled into it with the kit: 216,979 bytes of
functions for surfaces, shadows and menus, with 2.6 million left.
The telling of ended surfaces sends, and what sends is compiled into
each place that calls it: an input record's handler tells once, after
the record, as it does of a scroll. Telling where the chain is ended,
at a press and at Escape, was 48,000 bytes more of Home.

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
- A shadow's pixels on the GPU: large blurs over large boxes, many to
  a frame, on a window's surface and on a slower GPU than the M5's.
- A pointer's move and a key while a chain shows. Each asks once
  whether the frame on screen has a surface, a comparison of two
  counts.
- A frame with a menu open. It is a tile's rows and a few more.
