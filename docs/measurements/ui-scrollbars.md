# 2026-12-07, scrollbars: what a scroll group's bars cost a scene that shows none, and a pointer's move while they show

The second part of step 5 of [the UI system](../ui_plan.md): the scene
draws a scroll group's bars itself, as rows of a frame that are no
client's nodes, and takes the pointer for them
([the protocol](../m5.md), "Scrollbars"). Before is Garden `af5e82de`,
[the states](ui-states.md). After is this change. The same compiler
built both.

## The machines

As [the baselines'](ui-baseline.md#the-machines): the M5 Max without a
window, the memory Display at 1280 × 800; and the web host in headless
Chromium 149 at two pixels to a CSS pixel.

**This sitting was not the entries' before it.** Those were taken with
the screen locked. This one was taken in the morning with the display
on, the Mac back on its charger after half an hour on its battery, and
nobody at it for the eight minutes the series took: each boot began
after a minute without input and none saw any. The one-minute load was
3.3 to 4.9. In that state a frame's times were about twice a locked
screen's for both builds, and boots of both fell now in one mode and
now in the other: of the six boots' mean draw of 1,000 rects, before
had 563 to 608 µs and after 268 to 617, where the states' sitting had
209 to 251. What runs without a pause (Home's first frame,
`tests/hello`) was as before. So `scenebench` below says only that the
two builds are not told apart, and [the README's row](README.md) keeps
the states' figures.

**The screen's lock is not what decides the mode.** The series was
taken again that evening with the screen locked (below) and its times
were the slower mode's again. What puts a sitting in one mode or the
other is not known.

## A pointer's move while bars show

While a group's bars show, each change of the pointer asks whether it
is still on the group: two picks through the frame's rows, one for
each axis, and from a group a pick finds that is not the bars' own a
walk up its parents, in a tree 32 deep at most, to see whether it is
inside (`sys.desktop.rebar`). `tests.scenebars` times the picks over 1,000
boxes that are all in the frame, the mean of 100:

| | A move |
|---|---:|
| The Mac, five boots | 0.9 to 1.0 µs |
| The tab, three runs | 18 to 21 µs |

No bar showing, a move asks nothing: the compositor keeps the one
group whose bars show and returns at once when there is none.

## `tests/scenebench` on the Mac

Four compositors beside `tests/scenebench`, six rounds, turn and turn
about: before and after, each as it is and with the clock read before
the memory Display's read back ([the baselines'](ui-baseline.md) "draw
alone"). Nothing in `scenebench` scrolls. Microseconds: the median of
the six boots' mean composite times, then the least and the most.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 12 (10–18) | 14 (13–21) | 3,105 (3,028–3,286) | 3,057 (2,763–3,183) |
| 100 rects | 290 (270–302) | 266 (222–306) | 4,060 (3,695–4,130) | 4,045 (3,855–4,136) |
| 1,000 rects | 587 (563–608) | 494 (268–617) | 3,954 (3,881–4,285) | 3,633 (3,384–4,221) |
| A full-tile image | 228 (193–257) | 216 (181–234) | 3,530 (3,252–3,695) | 3,650 (3,547–3,866) |
| 50 lines of 48 glyphs | 587 (491–614) | 542 (414–635) | 4,162 (2,290–4,468) | 4,329 (2,364–4,595) |

Not told apart, in a sitting that could not tell much apart (above).
What the change adds to a frame with no bar: an entry of the frame's
walk is two fields larger, a group that scrolls asks once a frame
whether it is among the eight bars that can show, and a client's scene
asks once a tick whether a bar of its is going. A put of a node, which
the change does not touch, read 106 and 108 ns before in the two
series and 99 and 124 after.

### Again, with the screen locked

The same four compositors and six rounds in the evening of the same
day, the screen locked, the Mac on its charger and nobody at it for
over an hour, the one-minute load 2.5 to 4.0:

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 12 (12–15) | 16 (12–17) | 3,181 (2,876–3,321) | 3,260 (2,795–3,366) |
| 100 rects | 254 (225–299) | 280 (197–297) | 3,856 (3,074–4,325) | 4,126 (2,495–4,352) |
| 1,000 rects | 552 (393–570) | 506 (471–538) | 4,235 (3,454–4,424) | 4,200 (2,693–4,380) |
| A full-tile image | 222 (120–264) | 206 (168–234) | 3,956 (3,183–4,029) | 3,876 (3,737–4,036) |
| 50 lines of 48 glyphs | 642 (418–666) | 573 (444–614) | 4,166 (3,559–4,666) | 4,686 (3,901–4,787) |

Not told apart again, and the slower mode again: the states' sitting
drew 1,000 rects in 209 to 251 µs. Home's first frame beside them was
696 ms (695–705) before and 701 (645–705) after, six boots each.

## Home's first frame

Home booted as the display's owner, the time from the launch to
`home: on screen`, six boots each, turn and turn about:

| ms | Median | Range |
|---|---:|---:|
| Before | 703 | 695–722 |
| After | 701 | 689–708 |

The same.

## The C

| Bytes | Before | After |
|---|---:|---:|
| Home's types, declarations and functions in C | 11,703,264 | 11,811,135 |
| Its functions, of the 13,631,488 the compiler allows (lang/emit.h) | 10,833,429 | 10,936,909 |
| Home's binary | 978,276 | 994,284 |
| The compositor's types, declarations and functions in C | 8,788,765 | 8,897,971 |
| The compositor's binary | 753,012 | 768,676 |

Home is its display's owner, so the store and the pointer's handling
are compiled into it too: 103,000 bytes of functions for the bars, with
2.7 million left.

## The tab

`tests.scenebars` prints the Mac's six lines in headless Chromium 149.
The gallery's List page there, after a wheel over its list, shows the
thumb at the list's right edge. The step adds no command of the GPU.

## Not measured

- **A sitting in the faster mode**, which is what the entries before
  this one are (above), and what decides the mode.
- A window on the Mac, as for the entries before this one.
- A wheel's frames over a list with its bar. The bar is up to three
  rows more of a frame, each a box.
- A drag of the thumb as a series. Each move of it is a scroll, as a
  wheel's step is.
