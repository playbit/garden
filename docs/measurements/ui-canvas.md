# 2026-12-08, a canvas with a display list: what a chart costs

Step 7 of [the UI system](../ui_plan.md): a canvas is one node that
keeps a display list, draws in order, which the compositor paints in
the node's box ([the plan](../ui_plan.md), 3.6). Before is Garden
`f44a3a27`, [the kit's fields](ui-fields.md). After is this change.
The same compiler built both.

## The machine

[The baselines'](ui-baseline.md#the-machines) Mac: the M5 Max, no
window, the memory Display at 1280 × 800. It was shared: the one-minute
load was between 3.0 and 5.0 at a boot's start. A program's own figures
below are the least of three boots, each boot's the least of eight.
They were taken again at the head the review's fixes left, at a load of
7.3 to 7.4. The kit checks each draw's numbers now: a canvas all new
was 107 µs and is 109, with new data 105 and 106. The series is of the
first head, whose loop over a frame's rows this head has. It has the
least composite of a boot, as
[the scopes' entry](ui-scopes.md#the-machines) has it and for its
reason.

## A chart of 1,000 marks, in its program

`tests.uicanvas` describes a chart of 1,000 bars twice: as one canvas
whose block draws a box a bar (`std.ui.draw.box`), and as 1,000
elements, a `rect` a bar. It times a description with the compositor's
store taking its records, which is the program's side and the taking,
with no frame drawn. Three boots; microseconds, and bytes of the
scene's ring.

| | One canvas | 1,000 elements |
|---|---:|---:|
| Nodes in the scene | 1 | 1,000 |
| All new | 109 µs, 192,240 bytes | 1,856 µs, 208,000 bytes |
| New data | 106 µs, 192,032 bytes | 3,025 µs, 208,000 bytes |
| Nothing changed | 1 µs, none | 293 µs, none |

The canvas's block is run when its version changes and at no other
description, so a description that changes nothing costs a canvas the
one comparison, and the elements a description and a comparison of
each. With new data the canvas is its block and one copy of the list,
28 times less than the elements.

**The bytes are no fewer**, and that is the debt the plan names: a draw
is a node's record, 192 bytes, of which a box uses a third. A list of
1,000 boxes is 192,000 bytes in one record of 32 more, where 1,000 puts
are 208 each. A list is at most 256 KiB, 1,365 boxes, a quarter of the
ring.

## The same marks in the compositor

`tests.scenelist` gives the store 1,000 boxes as a canvas's list and as
1,000 nodes, and places and draws a frame of each: the instances
written and the pass sent, not the GPU's own time. The least of eight
in a boot, three boots; microseconds.

| | As a list | As nodes |
|---|---:|---:|
| Checked and kept, or put | 65 | 1,490 |
| A frame placed and drawn | 103 | 100 |

The store takes a list in one pass over its bytes: each draw is checked
as a put of that node is, and none is given a place in the tree, a
row or a name. A frame costs the same either way, since a canvas's
draws are drawn by the lines a node is drawn by (below, "The C"): what
a list saves a frame is its 1,000 rows' placing, and that is within
the spread here.

## Frames with no canvas

Four compositors beside `tests/scenebench`, 15 rounds, turn and
turn about: before and after, each as it is and with the clock read
before the memory Display's read back
([the baselines'](ui-baseline.md) "draw alone"). No scene of these has
a canvas. The median of the boots' least composites, then the least and
the most; microseconds.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 4 (4 to 5) | 5 (4 to 8) | 1,359 (1,039 to 1,421) | 1,352 (1,011 to 1,421) |
| 100 rects | 82 (29 to 124) | 88 (26 to 119) | 2,314 (1,482 to 3,475) | 2,742 (1,415 to 3,424) |
| 1,000 rects | 154 (125 to 294) | 164 (131 to 333) | 2,138 (1,804 to 2,548) | 1,913 (1,810 to 2,609) |
| A full-tile image | 12 (11 to 18) | 14 (12 to 23) | 1,645 (1,550 to 1,738) | 1,605 (1,364 to 1,717) |
| 50 lines of 48 glyphs | 278 (122 to 429) | 254 (123 to 378) | 3,064 (1,841 to 3,398) | 2,797 (1,683 to 3,317) |
| 100 shadows of blur 8, corners of 8 | 72 (24 to 88) | 70 (23 to 87) | 3,327 (2,238 to 4,163) | 3,461 (2,304 to 4,154) |
| 100 rects in a group at a half, one picture | 110 (52 to 132) | 106 (45 to 156) | 2,785 (1,543 to 3,368) | 2,002 (1,619 to 3,124) |
| 100 rects in a group with a rounded clip | 70 (25 to 92) | 67 (24 to 93) | 2,015 (1,301 to 3,344) | 1,968 (1,428 to 3,290) |
| 8 groups at a half of two rects that overlap, 8 pictures | 93 (82 to 172) | 95 (84 to 167) | 1,886 (1,689 to 2,202) | 1,794 (1,661 to 2,709) |

No scene is told apart: each pair's medians are within the other's
least and most. A boot's least composite with the read back moves by a
millisecond from boot to boot on this Mac, as in
[the scopes' entry](ui-scopes.md).

## The C

What draws a frame is compiled into every program that draws one, so a
second place that draws boxes and runs is a second copy of the
painter's code. The first draft had one, a painter for lists beside the
store's loop over a frame's rows, and Home's C grew by 800,866 bytes.
The compiler ends a program whose functions are more than 13,631,488
bytes of C (`EMIT_CODE_MAX`). As it is, the store's loop
draws a canvas's draws by the lines it draws a node by. Bytes of C,
then of the binary:

| Program | C before | C after | Binary before | After |
|---|---:|---:|---:|---:|
| Home | 12,319,122 | 12,466,598 | 1,513,372 | 1,527,884 |
| The compositor | 9,255,955 | 9,365,280 | 781,332 | 789,388 |
| The gallery | 2,242,691 | 2,323,981 | 433,372 | 448,876 |

A program's static data grows by what it keeps of lists. A program of
the kit has 1,183,360 bytes more, the 1 MiB a description's canvases
are drawn into, a version for each element and each node sent, and
what it knows of each canvas: 14,654,768 to 15,838,128 for the
gallery. A program that holds the scene's store, Home or the
compositor, has that and about 10.6 MiB more: 8.75 MiB the seven
scenes' lists at 1.25 MiB each, 1 MiB the room a scene's lists are
packed in when one no longer fits after the last, 256 KiB a list's
copy while it is checked, and three numbers a node, 688,128 bytes. In
all 12,290,704 bytes for the compositor, 76,110,688 to 88,401,392:
some 66 KiB less than those parts, since its own description keeps
no block and goes to its store by no ring, so it has no version for
a kept element and no record numbers of lists.

A cell's static data is charged to its slot's share of RAM from its
start. `tests.uilibrary`, the kit and a scene's store in one cell with
64 data stacks, needs 204 MiB of a share that is 210 to 218 MiB in a
machine of 2 GiB, by what the machine holds when `sv` starts; it
needed 200 MiB before this step. With the scenes' lists at 2 MiB each
it needed more than 210 and ended in a data abort on the boots whose
share was 210, which is why the room is no more than 1.25 MiB.

## `tests/hello`

Three boots of the build at this head, at a load of 7.3 to 7.4: 1,102,
1,104 and 1,105 ns a round trip, 5 ns a batched op. In the whole suite:
1,136 ns and 5 ns. At the first head they were 1,132, 1,139 and 1,128
ns at a load of 3.0 to 3.3. [The README's row](README.md) is
1,115 to 1,202 ns and 5 to 6 ns. The change touches nothing that `sv`,
the cell runtime or `tests/hello` is built from.

## Not measured

- The tab's own times. The step's tests pass there (headless Chromium
  149: `scenelist`, `uicanvas` and `listrecord` exit 0), and its frames
  are the Mac's; no series ran in it.
- What of the static data is ever written. A scene that has no canvas
  writes none of its room.
- A list near its 256 KiB on a display, a window's surface, or the Pi.
- Text on a canvas beside text as nodes: the chart's five labels are
  shaped by the program at each drawing, and nothing here times that.
