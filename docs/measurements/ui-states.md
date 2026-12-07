# 2026-12-07, states: what the pointer's coming and going costs a program, and what the looks cost the scene

The first part of step 5 of [the UI system](../ui_plan.md): a node's
looks while it is hovered and pressed are records of the scene
(`SCENE_RECORD_NODE_STATE`), which the compositor shows by the node's
own curve; a node that takes input may take it quietly
(`SCENE_NODE_QUIET`) and hear of the buttons only; and every press of
`std.ui` does, unless its box says `watch`. Before is Garden `7e85f2ed`,
[the client library](ui-library.md) with its review's fixes. After is
this change. The same compiler built both.

## The machines

As [the baselines'](ui-baseline.md#the-machines): the M5 Max without a
window, the memory Display at 1280 × 800; and the web host in headless
Chromium 149 at two pixels to a CSS pixel. The Mac's one-minute load
was 4.4 to 5.9 through the `scenebench` series, which ran beside this
entry's other boots, and 2.5 to 3.2 through the kit's and Home's. The
screen was locked, so no window drew. Before and after were booted
turn and turn about.

## The pointer crossing a window

`sys.ui_gallery` beside the standalone compositor, the pointer moved
along its row of page names in 48 steps of ten units, two boots each.
`sv` counts how often a cell leaves for it, which a cell does at least
once a turn.

| | The gallery's cell left for `sv` | Frames drawn |
|---|---:|---:|
| Before | 96, 96 | 46, 44 |
| After | **0, 0** | 47, 47 |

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
| An empty frame | 9 (9–18) | 11 (9–15) | 2,661 (2,540–2,747) | 2,639 (2,616–2,690) |
| 100 rects | 94 (90–99) | 94 (91–100) | 1,724 (1,711–1,832) | 1,726 (1,696–1,747) |
| **1,000 rects** | **216 (198–227)** | **221 (204–232)** | 2,062 (2,041–2,108) | 2,072 (2,043–2,306) |
| A full-tile image | 103 (101–108) | 109 (100–143) | 1,872 (1,855–2,130) | 1,866 (1,858–1,962) |
| 50 lines of 48 glyphs | 212 (204–222) | 204 (200–208) | 2,010 (1,960–2,145) | 1,967 (1,940–2,003) |

The same within the boots' spread. A node at rest in no state costs the
frame one test of two of its fields. A pointer that comes onto another
node costs a walk up from it and one through what shows its states.

## A description of 2,000 elements

`tests.uidemo`, as in [the library's entry](ui-library.md): four boots
each beside the same compositor, medians.

| µs | Build | Layout | Reconcile | Whole |
|---|---:|---:|---:|---:|
| All new, before | 257 | 46 | 514 | 817 |
| All new, after | 264 | 45 | 544 | 853 |
| The same, mean of 10, before | 258 | 43 | 198 | 499 |
| The same, mean of 10, after | 267 | 44 | 196 | 507 |
| One changed, mean of 10, before | 257 | 42 | 183 | 482 |
| One changed, mean of 10, after | 276 | 43 | 184 | 503 |

A `Box` has two more colours and an element three more fields: 4 ns an
element of the build. A node that is new clears the two looks the kit
remembers having sent for its id, 15 ns a node of a description that is
all new. A description that sends nothing compares as before.

## Home's first frame

Home booted as the display's owner, the time from the launch to
`home: on screen`, six boots each:

| ms | Median | Range |
|---|---:|---:|
| Before | 704 | 692–726 |
| After | 697 | 693–720 |

The same.

## Home's C

Home's program is 14,642,040 bytes of C where it was 14,479,630
(lang/emit.h's limits, as [the library's entry](ui-library.md#homes-c)
has them). The kit's part of the states is a function that fills a
buffer of records, which the frame writes after the nodes', and not
code in `std.ui.changes`, which is compiled into each program's own
write.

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
