# 2026-12-08, text fields in the kit: what a key costs

Step 5 of [the UI system](../ui_plan.md): a field is the program's
text, edited by the kit ([the plan](../ui_plan.md), 3.10). Before is
Garden `287a27f2`, [scopes](ui-scopes.md), for the times, and
`47d593bf` for the sizes, which differs from it in the compositor's
store, in the painter's shader being a file, and in no line of the
kit. After is this change. The same compiler built both. The change is in the kit and in the programs that use it:
the compositor, the scene's protocol and the painter are as they were,
so there is no series of `tests/scenebench` and no series in the
browser tab.

## The machine

[The baselines'](ui-baseline.md#the-machines) Mac: the M5 Max, no
window. **It was not quiet.** Other sessions built and measured on it
through the sitting, the one-minute load between 10 and 35 at a boot's
start. The figures below are the least of eight keys in a boot, or the
least of six boots, and tell one order of magnitude from another. They
do not tell a few percent.

## A key in the engine

`tests.uiedit` times a typed letter in `std.ui.edit` alone: the bytes
moved, the selection, the undo step and the rows laid out. No
description is in it. The least of eight letters, each taken out again;
three boots.

| Field | A letter |
|---|---:|
| A line of 40 bytes | 83 ns in each boot |
| Many lines, 65,520 bytes as 819 paragraphs of 80: in the last paragraph | 23 to 24 µs |
| The same, in the middle paragraph | 37 to 40 µs |
| The same bytes as one paragraph, in its middle | 18 to 19 ms |
| All 819 paragraphs laid out anew, once | 19 to 20 ms |

A line has no rows: its letter is the bytes and the undo step, and its
shaping is the description's (below). In a field of many lines an edit
shapes and wraps the paragraph it is in and no other, so a letter in a
paragraph of 80 bytes is the same 23 µs wherever the paragraph is, and
the 15 µs more in the middle are the 32 KiB of bytes after it, which
move up by one, and the 800 rows after it, whose places do. The test
holds that with a ratio: either letter takes less than an eighth of
what laying out all the paragraphs does.

**The limits, which the plan had as a guess.** A field holds 64 KiB
and 4,096 rows. At that size text in paragraphs costs a key tens of
microseconds. One paragraph of 64 KiB costs a key 18 ms, more than a
frame at 60 Hz, on this Mac. And every paragraph is laid out anew when
the program sets the text or the field's width changes, 19 ms for
64 KiB: a window that is resized with such a field in it pays that at
each width. The rows were not what bound: these texts are 1,638 and
about 1,150 rows. So the numbers hold for prose and a field is no
place for one long line; where a field ends is
[the plan's](../ui_plan.md) open question 1, and laying a large field
out in slices is among what it leaves out by name.

## A key in the kit

`tests.uifields` times a letter with the descriptions it asks for
(`std.ui.describe`, the layout, the comparison with what was sent) in
a window of a button and four fields, a compositor's store taking the
records. The least of eight; three boots.

| | Microseconds |
|---|---:|
| A letter into a line of 40 bytes, and the window described | 75 to 82 |
| A letter into a field of many lines that holds 1,000 bytes, and the window described | 56 to 63 |
| The window described when nothing changed | 40 to 43 |

A description shapes what each field shows, at every description: the
kit keeps a field's rows and not its glyphs. That is most of the 40 µs
for this window, at about 0.2 µs a byte shaped (`tests.text`: 64 KiB
in 12 ms). It was not taken apart further. A line in a block the
program keeps (`std.ui.memo`) is not described while its version
stands and it has no keys; a field of many lines is described at
every description, its room being known only after one.

## A description with no field in it

`tests.uidemo`, 2,000 elements, beside the standalone compositor: six
boots of each build, turn and turn about. The least of the six, in
microseconds, the three parts added (build, layout, reconcile).

| | Before | After |
|---|---:|---:|
| Nothing changed | 767 | 755 |
| One element changed | 776 | 779 |
| All new | 4,664 | 4,917 |

Not told apart at this load: the six of one build spread from 767 to
1,598 and of the other from 755 to 1,519. [The README's row](README.md)
keeps its figures.

## Sizes

| | Before | After |
|---|---:|---:|
| Home's binary, bytes | 1,454,476 | 1,513,372 |
| Its C, whole, where its functions may be 13,631,488 (lang/emit.h) | 11,983,881 | 12,319,122 |
| The gallery's binary, bytes | 369,556 | 433,372 |

Before is the branch's base, main's shaders as files among them, which
took the shaders' text out of each binary. Each binary is the one
`_build/app-backend` makes of the program's C, as `tools/build-app.sh`
does. The image's Home is the Makefile's build of the same C and is
smaller, 1,009,100 bytes after.

## Not measured

A key from the keyboard to the display, in a window. The browser tab.
A quiet Mac. Home's composer with a long thread above it, where a key
is a description of the thread's rows in view as well.
