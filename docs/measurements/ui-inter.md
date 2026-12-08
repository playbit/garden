# 2026-12-07, the kit's text in Inter: what shaping costs a program, and what glyph runs cost the compositor

`std.ui`'s text is Inter Variable, shaped in the program and sent as
glyph runs ([the UI system](../ui_plan.md), section 6), where it was a
bitmap face the scene drew from TEXT nodes, a cell a character. Before
is Garden `97a7c244`, [scrollbars](ui-scrollbars.md). After is this
change as it was first reviewed, `29616e20`: what the review changed
after it, a check or two at each description and less than a kilobyte
of Home's binary and of the gallery's, was not measured again. The
same compiler built both.

**The owner's turn is the same, and the frame's other side is not.**
The display's owner takes as long to draw a frame of Home in Inter as
in the bitmap face, 0.44 ms. Where it also waits for the frame, which
it does without a window, the frame is back about 1 ms later. A glyph
run is drawn a glyph at a time, each from a texture of its own, so the
host replays a bind group and a draw for each inked glyph and the GPU
covers an outline where it read a texel. That path is
[the text work's](gui-color-text.md), and this change puts every label
on it. What it is of a window's frame is not measured here.

## The machines

As [the baselines'](ui-baseline.md#the-machines): the M5 Max without a
window, the memory Display at 1280 × 800; and the web host in headless
Chromium 149. **The Mac was not quiet.** Other sessions' builds held
its one-minute load between 6 and 240 all sitting, so no figure here
compares with another entry's. Before and after were booted turn and
turn about, and each figure is the least of its boots, which a load
adds to and takes nothing from, with the median after it. A series on
a quiet Mac is owed.

## A description of 2,000 elements

`tests.uidemo` beside the standalone compositor, eight boots each.
Microseconds for the description, its layout and the comparison with
what was sent: the least total, then the median total.

| | Before | After |
|---|---:|---:|
| All new | 895 (971) | **4,529 (4,938)** |
| Nothing changed, mean of 10 | 551 (582) | **733 (750)** |
| One changed, mean of 10 | 547 (576) | 730 (740) |

The medians of the three parts:

| | Build, before | After | Layout, before | After | Reconcile, before | After |
|---|---:|---:|---:|---:|---:|---:|
| All new | 280 | 4,089 | 52 | 44 | 652 | 767 |
| Nothing changed | 279 | 331 | 47 | 41 | 256 | 380 |

- **All new** is the shaping: every label of the description shaped
  once, 3.8 ms for this one's. A line is shaped again only when what
  it says or its weight changes.
- **Nothing changed** costs a third more. The build finds each line's
  shape by its element's key. The comparison reads a glyph run's
  payload, twelve bytes a glyph and the text it says, where it read
  the text's bytes: `std.ui.sametext`, a byte at a time. A shape the
  kit kept is the payload it sent, so the comparison could be of a
  number. Not done here.

A list still describes the rows in view: 27 of 10,000 in 10 µs
(`tests.uilibrary`).

## Home's first frame

Home booted as the display's owner on an empty store, eight boots
each.

| | Before | After |
|---|---:|---:|
| From the launch to `home: on screen`, ms: median (range) | 748 (688–810) | 765 (680–980) |
| The first present: elements | 114 | 116 |
| Its puts | 81 | 86 |
| Their bytes in a scene ring | 17,632 | 22,064 |
| Its build, µs: least (median) | 622 (704) | 964 (1,135) |
| Its comparison, µs | 47 (53) | 127 (134) |

The time to the screen is the same within its spread, which is the
load's. The first description shapes its lines, a third of a
millisecond, and its records are a quarter more bytes.

## The owner's frames

What the display's owner took over a frame, in microseconds, the least
and then the median. **The draw alone** is its own work: the frame's
rows into instances and commands, sent. It is a build with the clock
read before the memory Display's read back
([the baselines'](ui-baseline.md)), and is what a window's frame costs
the owner. **With the read back** the owner has also waited for the
host to replay the commands, the GPU to draw them and the pixels to
come back, which it does only without a window.

| Frame | Draw alone, before | After | With the read back, before | After |
|---|---:|---:|---:|---:|
| **Home at rest, a frame for each of 30 moves of the pointer**: 35 texts of 450 characters before, 45 glyph runs of 470 glyphs after. Three boots each | 237 (438) | **151 (447)** | 2,937 (3,421) | **3,966 (4,450)** |
| Home, the first frame with its text: three boots each for the draw alone, 13 with the read back | 1,315 (1,602) | 4,170 (4,638) | 4,791 (5,179) | 8,128 (9,063) |
| Home's code page while the wheel scrolls it, 25 frames of one boot: 155 texts before, 197 glyph runs after | 147 (283) | 128 (306) | 3,165 (4,312) | 3,920 (6,288) |
| `tests.uidemo`, 2,000 elements, its third frame, five boots | | | 2,138 (2,474) | 3,917 (4,167) |

- **The owner's draw of a frame at rest is the same**: 438 µs and
  447 µs by the medians of three boots each. A glyph is an instance
  and its texture's name, as a bitmap cell was an instance.
- **The first frame with a glyph on it prepares the glyph**: its
  outline into bands and a texture, at its first use at a weight
  (`std.paint.glyphs.prepare`). Home's first frame with text takes the
  owner 3 ms longer, once. A frame that scrolls new letters into view
  pays for those: seven of the code page's 25 frames took the owner
  0.7 to 2.1 ms, where none before took half a millisecond.
- **The frame is back about a millisecond later**, 1.03 ms by the
  least and by the median for Home at rest, more for a page of code.
  `std.paint.part` sets a bind group and draws once for each run of
  instances that share a texture. A box has none and joins any run. A
  glyph's outline is a texture of its own, so two letters side by
  side are two draws, and the GPU covers each from its outline's
  bands where it read a bitmap's texel. A space has no outline and
  costs nothing. Whether the millisecond is the host's replay of some
  450 draws or the GPU's coverage was not told apart, and a window's
  owner does not wait for either: there it is `vzrun`'s time and the
  GPU's, in a frame's time from tick to present.

The turn's budget is 4 ms ([README](README.md)), and the owner's turn
for a frame of text is what it was.

## Home's scenes

Home on the store the tours use, the nodes of its scene:

| Screen | Before | After |
|---|---:|---:|
| Start | 168, 64 of them text | 174, 71 of them glyph runs |
| A code page | 354, 155 text | 395, 197 glyph runs |
| A new thread | 172 | 178 |
| Home's own cell | 184 | 186 |

A run holds 21 glyphs at most, so a longer row is two runs or more:
7 of the start's and 43 of the code page's are a row's later runs.

## The C

| Bytes | Before | After |
|---|---:|---:|
| Home's types, declarations and functions in C | 11,811,135 | 11,685,858 |
| Its functions, of the 13,631,488 the compiler allows (lang/emit.h) | 10,936,909 | 10,820,445 |
| Home's binary | 994,284 | 971,068 |
| The gallery's types, declarations and functions in C | 1,486,089 | 1,636,003 |
| The gallery's binary | 282,732 | 321,732 |
| The compositor's types, declarations and functions in C | 8,897,971 | 8,942,039 |
| The compositor's binary | 768,676 | 757,708 |

Home loses the bitmap face's layout and the face itself, and had the
shaper already, for its thread panel. A program that had no shaped
text gains the shaper: 39,000 bytes of the gallery's binary. The
compositor is `sys.desktop`, which holds Home's own display too, so
the kit is compiled into it though the standalone compositor never
calls it: its C has the shaper now and its binary is without the
bitmap face.

## The tab

`tests.latinfield` prints the Mac's three lines in headless Chromium
149, and the gallery and Home come on screen there in Inter. The
change adds no command of the GPU.

## Not measured

- **A quiet Mac** (above). The figures here are each the least of a
  few boots under another's load.
- **A window on the Mac**: what a draw for each glyph costs `vzrun`,
  which replays it, and what it does to a frame's time from tick to
  present. The read back's millisecond says it is worth a look, and
  outlines drawn from one texture, a run a draw or less, is what
  would take the draws away.
- `tests/scenebench`: nothing of the scene's own drawing changed, and
  its 50 lines of 48 glyphs are glyph runs before and after.
- The web host's frames. A frame there carries the same commands.
