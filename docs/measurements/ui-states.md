# 2026-12-07, states: what the pointer's coming and going costs a program, and what the looks cost the scene

The first part of step 5 of [the UI system](../ui_plan.md): a node's
looks while it is hovered and pressed are records of the scene
(`SCENE_RECORD_NODE_STATE`), which the compositor shows by the node's
own curve; a node that takes input may take it quietly
(`SCENE_NODE_QUIET`) and hear of the buttons only; and every press of
`std.ui` does, unless its box says `watch`. Before is Garden `c2264888`,
[the GPU queue's frame](wgpu-frames.md). After is this change, with
its review's fixes. The same compiler built both.

## The machines

As [the baselines'](ui-baseline.md#the-machines): the M5 Max without a
window, the memory Display at 1280 × 800; and the web host in headless
Chromium 149 at two pixels to a CSS pixel. The Mac's one-minute load
was 3.2 to 3.7 through the `scenebench` series and 2.5 to 3.6 through the
kit's and Home's. The screen was locked, so no window drew. Before and
after were booted turn and turn about.

## The pointer crossing a window

`sys.ui_gallery` beside the standalone compositor, the pointer moved
along its row of page names in 48 steps of ten units, three boots each.
`sv` counts how often a cell leaves for it, which a cell does at least
once a turn.

| | The gallery's cell left for `sv` | Frames drawn |
|---|---:|---:|
| Before | 96, 96, 96 | 47, 45, 45 |
| After | **0, 0, 0** | 48, 46, 46 |

Before, each move was a message to the gallery, which woke, read it
and did nothing with it: the kit used the pointer's coming and going
and never its moves. The frames are the cursor's, and the compositor
draws them either way.

`tests/ui-gallery.py` holds this at each run: with the pointer taken
onto a button that has a hover look, onto a row that has one, back,
and onto a page's name, which has none, the gallery's cell does not
once leave for `sv` and its count of descriptions stands, while the
scene's tree shows each hover colour. The press and the click after
move the same count.

## `tests/scenebench` on the Mac

Four compositors beside `tests/scenebench`, six rounds: before and
after, each as it is and with the clock read before the memory
Display's read back ([the baselines'](ui-baseline.md) "draw alone").
Nothing in `scenebench` has a state. Microseconds: the median of the six
boots' mean composite times, then the least and the most.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 10 (9–10) | 10 (9–11) | 2,700 (2,650–2,804) | 2,711 (2,680–2,798) |
| 100 rects | 94 (89–107) | 94 (90–122) | 1,720 (1,705–1,756) | 1,737 (1,719–1,804) |
| **1,000 rects** | **228 (226–251)** | **220 (209–228)** | 2,078 (2,027–2,106) | 2,075 (2,051–2,144) |
| A full-tile image | 106 (102–126) | 102 (98–108) | 1,875 (1,866–2,056) | 1,882 (1,880–2,060) |
| 50 lines of 48 glyphs | 213 (203–223) | 212 (196–251) | 1,980 (1,957–1,996) | 1,988 (1,961–2,027) |

The same within the boots' spread. A node with no look costs a frame
one test of a field. One with a look is asked, when it is drawn, which
states it is in: a walk up from it to the group whose states it shows,
and one up from each of the two nodes the pointer has.

## Many nodes with looks

A scene keeps no states on its nodes: each node with a look is asked
which states it is in when it is drawn, a walk up to the group whose
states it shows and one up from each of the pointer's two nodes.
`tests.scenestates` has the most that costs: 3,800 boxes with a hover
look, 31 groups deep under one group that says STATES. Four boots:

| µs | Least | Most |
|---|---:|---:|
| The pointer onto one of them, which turns all 3,800 | 696 | 857 |
| Then onto the next, which turns none | 0 | 0 |
| A frame's reading of their looks | 422 | 560 |

A scene nothing points at asks no node, and a node with no look is
never asked. `std.ui`'s nodes with looks are a press's own, a few
groups deep.

## A description of 2,000 elements

`tests.uidemo`, as in [the library's entry](ui-library.md): four boots
each beside the same compositor, medians, then the least and the most
of the whole.

| µs | Build | Layout | Reconcile | Whole |
|---|---:|---:|---:|---:|
| All new, before | 255 | 45 | 507 | 807 (773–829) |
| All new, after | 265 | 46 | 586 | 887 (880–900) |
| The same, mean of 10, before | 260 | 45 | 201 | 509 (488–522) |
| The same, mean of 10, after | 265 | 44 | 210 | 519 (514–525) |
| One changed, mean of 10, before | 258 | 42 | 186 | 485 (478–497) |
| One changed, mean of 10, after | 273 | 43 | 199 | 515 (507–519) |

A description that names no look costs **a fiftieth more when nothing
changed**, 10 µs over 2,000 elements, and 30 where one element
changed: a `Box` has two more colours and a flag, and a node's place
in the description (`Out`) the look it is to have. Nothing goes
through the elements for looks unless one names a look. The
description that is all new is a boot's first, and its 80 µs more are
mostly the first touch of those larger records' pages. An earlier form
of this change went through every element once more a description to
mark the presses that show states, and cost 42 µs where this costs
10.

## Home's first frame

Home booted as the display's owner, the time from the launch to
`home: on screen`, six boots each:

| ms | Median | Range |
|---|---:|---:|
| Before | 695 | 692–701 |
| After | 692 | 636–695 |

The same.

## Home's C

Home's program is 11,703,732 bytes of C where it was 11,411,362, and
its functions 10,833,830 of the 13,631,488 the compiler allows
(lang/emit.h) where they were 10,554,581. The kit's part of the states
is a function that fills a buffer of records, which the frame writes
after the nodes', and not code in `std.ui.changes`, which is compiled
into each program's own write.

## The tab

`tests.scenestates` and `tests.uilibrary` print the Mac's lines in
headless Chromium 149. The gallery's States page there shows its
button's hover look under the pointer and counts its click. The step
adds no command of the GPU.

## Not measured

- A window on the Mac: the screen was locked, as for the entries before
  this one.
- The time a state's change takes on screen. It is a put's motion, which
  [the motion entry](ui-motion.md) has.
- The pointer over Home. Home is its display's owner, so its cell wakes
  for every move to draw the cursor; what it no longer does is describe
  its window when the pointer comes onto a row and leaves it. No series
  was run of that.
