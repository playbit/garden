# 2026-12-08, text fields: what a typed character costs, and what fields cost a frame that shows none

The last part of step 5 of [the UI system](../ui_plan.md): a text field
is a node the compositor holds, draws and edits
([the protocol](../m4.md), "Fields"). Before is Garden `406a49f1`,
[the menus](ui-menus.md). After is `2fde36d5`. The same compiler built
both.

## The machines

As [the baselines'](ui-baseline.md#the-machines): the M5 Max without a
window, the memory Display at 1280 × 800; and the web host in headless
Chromium 149 at two pixels to a CSS pixel.

The Mac's series were taken at night, each boot begun while the
one-minute load was under 6. Other sessions held it between 2.3 and
3.9. A frame's times were in the slower of the two modes
[the scrollbars' entry](ui-scrollbars.md) met, as
[the menus'](ui-menus.md) were. So the figures below tell before from
after and do not compare with entries taken in the faster one.

## A typed character, and a draw

`./run.sh incognito=1 _build/tests/fieldbench.g.bin`: the scene's
engine (`std.scene.field`) with no display, a field of many rows 224
units wide in Inter at 13.75 units. Its text is put in whole, then a
character is typed at its end and in its middle, and a draw's rows are
asked for: the eight that show, shaped. Microseconds, the median of
six boots, then the least and the most.

| The text | Rows | Put in whole | Typed at the end | Typed in the middle | A draw's 8 rows, 245 glyphs |
|---|---:|---:|---:|---:|---:|
| 4 KiB, paragraphs of 600 bytes | 131 | 1,797 (1,770–1,929) | 161 (157–165) | 193 (188–207) | 79 (74–81) |
| 16 KiB, paragraphs of 600 bytes | 526 | 5,375 (5,073–5,534) | 51 (48–52) | 203 (196–207) | 76 (75–80) |
| 64 KiB, paragraphs of 600 bytes | 2,099 | 21,515 (21,173–22,101) | 9 (9–9) | 213 (200–216) | 77 (72–78) |
| 4 KiB, one paragraph | 130 | 1,512 (1,364–1,728) | 1,316 (1,274–1,341) | 1,316 (1,282–1,342) | 75 (72–78) |
| 16 KiB, one paragraph | 517 | 6,049 (5,524–6,411) | 5,223 (5,123–5,280) | 5,209 (5,129–5,353) | 75 (72–78) |
| 64 KiB, one paragraph | 2,067 | 24,041 (22,963–24,768) | 20,836 (20,449–21,017) | 20,974 (20,666–21,170) | 78 (73–80) |

A typed character lays out its paragraph again and no other, so its
cost is the paragraph's length and not the text's: 0.2 ms in a
paragraph of 600 bytes whatever is around it, and 0.32 µs a byte of
the paragraph, 21 ms in one of 64 KiB, which is more than a frame.
The end of a text in short paragraphs is a short last paragraph: 9 µs
where it holds a few bytes. A draw shapes the rows that show and
nothing else, 75 to 80 µs for eight rows whatever the text's size;
nothing of a row is kept from one draw to the next. Putting a text in
whole is 0.33 to 0.44 µs a byte.

This is the number for where a field ends and a canvas begins
([the plan's](../ui_plan.md) open question 1). A composer, a note and
a page of prose are paragraphs of hundreds of bytes, where 64 KiB
costs a keystroke what 600 bytes do. A minified file or a log pasted
as one line of tens of kilobytes is past a frame a key. What would
move that: laying out from the row the edit is in and stopping where
the rows come out as they were, which makes a keystroke the cost of a
row or two.

## What a program is told

`tests.fieldclient`, a client beside the compositor under scripted
keys: 20 characters typed into two fields were 6 messages to the
program, each where a field's text began or its rows grew.
`tests/ui-gallery.py` reads the gallery's cell's exits from `sv`
around two typed characters: none. Before, each key was a message, a
description of the window and a frame's records.

## `tests/scenebench` on the Mac

Four compositors beside `tests/scenebench`'s five scenes, six rounds,
turn and turn about: before and after, each as it is and with the
clock read before the memory Display's read back
([the baselines'](ui-baseline.md) "draw alone"). No scene of these has
a field. Microseconds: the median of the six boots' mean composite
times, then the least and the most.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 14 (12–16) | 16 (14–18) | 3,320 (2,841–3,413) | 3,296 (3,142–3,421) |
| 100 rects | 292 (266–317) | 286 (242–309) | 3,976 (3,414–4,439) | 4,320 (3,716–4,396) |
| 1,000 rects | 597 (492–626) | 560 (502–614) | 4,345 (4,110–4,469) | 4,277 (3,959–4,404) |
| A full-tile image | 226 (182–237) | 228 (217–240) | 4,007 (3,437–4,191) | 3,825 (3,245–4,140) |
| 50 lines of 48 glyphs | 579 (521–661) | 614 (574–640) | 4,662 (4,190–4,800) | 4,660 (4,314–4,827) |

Not told apart: each pair's ranges overlap. What the change adds to a
frame with no field: the walk asks of each node whether it is a field,
a turn of the compositor asks whether a field owes its program a
message and whether the keys' field changed, and a node with a look
is asked for three states where it was asked for two. A put of a node
read 116 and 139 ns before in the two series and 103 and 90 after.

## A description of 2,000 elements

`tests.uidemo`, as in [the library's entry](ui-library.md): six boots
each beside the same compositor, turn and turn about, medians, then
the least and the most of the whole.

| µs | Build | Layout | Reconcile | Whole |
|---|---:|---:|---:|---:|
| All new, before | 3,575 | 42 | 725 | 4,318 (4,229–4,569) |
| All new, after | 3,522 | 47 | 760 | 4,326 (4,290–4,379) |
| The same, mean of 10, before | 301 | 39 | 359 | 700 (693–710) |
| The same, mean of 10, after | 303 | 39 | 379 | 720 (703–741) |
| One changed, mean of 10, before | 409 | 55 | 526 | 989 (869–1,042) |
| One changed, mean of 10, after | 393 | 52 | 507 | 955 (816–1,039) |

A description that changes nothing is 20 µs more, 3%, all of it in
the reconcile. A `Box` and a description's node each have one more
word, the fill a field's box has while its field has the keys;
whether that is all of the 20 µs was not taken apart. The other two
are not told apart.

## Home's first frame

Home booted as the display's owner, the time from the launch to
`home: on screen`, six boots each, turn and turn about:

| ms | Median | Range |
|---|---:|---:|
| Before | 697 | 648–742 |
| After | 699 | 687–724 |

The same.

## `tests/hello`

22.5 µs a synchronous round trip and 26 ns a batched op, one boot
under the night's load, and 23.3 µs and 29 ns in another, where
[the README's rows](README.md) have 22 to 25 µs and 26 to 29 ns. The
change does not touch `sv` or the cell runtime.

## The C, and the memory

| Bytes | Before | After |
|---|---:|---:|
| Home's types, declarations and functions in C | 11,674,104 | 12,139,511 |
| Its functions, of the 13,631,488 the compiler allows (lang/emit.h) | 10,809,128 | 11,243,428 |
| Home's binary | 975,348 | 1,015,588 |
| The gallery's types, declarations and functions in C | 1,745,115 | 1,857,044 |
| The gallery's binary | 347,916 | 373,380 |
| The compositor's types, declarations and functions in C | 8,936,186 | 9,444,640 |
| The compositor's binary | 773,916 | 877,756 |
| The compositor's zeroed data | 75,850,000 | 84,711,232 |
| Home's zeroed data | 84,074,352 | 92,343,424 |

Home's functions are 434,300 bytes more, with 2.39 million left. The
engine, its drawing and its telling are new in the display's owner,
and the kit's own editing, which they replace, was smaller: it edited
one line. A function that is given a block or that sends is compiled
into each place that calls it, so the store's draw calls the colour
glyphs' painter in one place and the glyph runs' in one: a second
call of the first was 1.3 MB of Home's functions and of the second
0.4 MB.

The zeroed data is 8.9 MB more in each, memory a cell has when it
touches it: 3.67 MB the texts of seven clients' eight fields at
65,536 bytes, 1.84 MB their rows, 1.05 MB the placements of the
paragraph being laid out, 0.92 MB a third look for each of the
scenes' nodes, 0.46 MB a text being told to each client, and the
rest the undo steps, the kit's records for a field and a text read.
A scene with no field touches none of the first three.

## The tab

`tests.scenefield`, `tests.uifields`, `tests.scenestates`,
`tests.uilibrary` and `tests.latinline` print the Mac's lines in
headless Chromium 149, and `tests/rects` its refusals. The gallery's
Fields page there takes typed characters into its line and shows the
box's fill for the keys, and Home its composer's. The change adds no
command of the GPU: a field's glyphs, its caret and its selection are
the glyph runs' and the boxes' pipelines.

## Not measured

- **A keystroke end to end on the Mac**, from the input record to the
  frame on glass: the engine's part is above, and the frame's is a
  draw of the scene.
- **A quiet Mac in the faster mode** (above), and a window on the
  Mac, as for the entries before this one.
- A field's draw with colour glyphs in its rows, and a field wider
  than 224 units: rows of more glyphs shape longer.
- The tab's times: the checks there say that it works.
