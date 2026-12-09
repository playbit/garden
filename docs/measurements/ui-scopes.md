# 2026-12-08, scopes: what a group's opacity and its rounded clip cost

Step 6 of [the UI system](../ui_plan.md): a group's opacity is over
what is in it as one picture, and a group that clips cuts at its round
corners ([the protocol](../m4.md), "Scopes"). Before is Garden
`406a49f1`, [menus and shadows](ui-menus.md). After is this change.
The same compiler built both.

## The machines

As [the baselines'](ui-baseline.md#the-machines): the M5 Max without a
window, the memory Display at 1280 × 800; and the web host in headless
Chromium 149 at two pixels to a CSS pixel.

**The Mac was not quiet.** The series ran in the morning beside other
sessions' builds and runs, the one-minute load between 4.6 and 54 at a
boot's start. A boot's mean composite time is the load's under that:
the same build's 1,000 rects read 306 µs in one boot and 3,403 in
another. So the tables below have **the least composite of a boot**,
which the load moves far less: the median of six boots' leasts, then
the least and the most of the six. They tell before from after, and
say what a frame costs when nothing else has the cores. They do not
compare with the means of the entries before this one, and
[the README's row](README.md) keeps its figures but for the groups'.

The series are of `3a8ce61f`.

## `tests/scenebench` on the Mac

Four compositors beside `tests/scenebench` as `406a49f1` had it, six
rounds, turn and turn about: before and after, each as it is and with
the clock read before the memory Display's read back
([the baselines'](ui-baseline.md) "draw alone"). No scene of these six
has a group with an opacity or a rounded clip. Microseconds.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 9 (8–11) | 10 (7–13) | 1,692 (1,430–2,134) | 1,692 (1,317–2,928) |
| 100 rects | 122 (102–192) | 112 (104–148) | 1,882 (1,337–2,955) | 1,856 (1,758–2,210) |
| 1,000 rects | 291 (279–394) | 280 (232–337) | 2,462 (1,880–3,083) | 2,180 (2,151–2,464) |
| A full-tile image | 78 (69–106) | 87 (76–118) | 2,094 (1,579–2,512) | 1,885 (1,592–2,541) |
| 50 lines of 48 glyphs | 238 (201–379) | 231 (202–560) | 2,234 (2,000–3,385) | 2,094 (1,896–4,516) |
| 100 shadows, corners of 8 | 105 (96–127) | 104 (93–159) | 2,852 (2,405–3,691) | 2,870 (2,451–3,588) |

Not told apart. The medians of the boots' means, for what they are
under that load: 18, 254, 540, 220, 476 and 243 µs drawn alone before
and 21, 222, 527, 212, 508 and 204 after.

What the change adds to a frame with no such group: a row of the frame
carries how much is taken from it and which rounded clips it is
inside, the draw sets the first and renames the second for each row,
and a box's instance carries both in words that were spare. An
instance is 128 bytes of the GPU ring as before, and a frame of 1,000
rects 128,640. In the tab, where a composite is counted in
instructions, the 1,000 rects take 2,247 thousand where they took
2,149 (below): 98 more a rect, 4.6%.

## Groups

`tests/scenebench` has three more scenes. Beside this change's
compositor, as it is and with the draw-alone probe, the same six
rounds:

| µs | Draw alone | With the read back |
|---|---:|---:|
| 100 rects | 106 (101–198) | 2,022 (1,859–2,084) |
| 100 rects in a group with a rounded clip | 96 (90–137) | 2,017 (1,795–2,725) |
| 100 rects in a group at a half: one picture | 295 (219–355) | 2,239 (1,984–3,194) |
| 8 groups at a half, two rects that overlap in each: 8 pictures | 1,162 (748–1,281) | 2,762 (2,534–3,422) |

**A rounded clip costs nothing that shows**: the corners are a test in
the fragment shader of each draw inside it, of a table the frame sends
once, and the hundred rects are the same hundred instances.

**A picture costs the compositor a pass**: 0.14 to 0.19 ms of its draw
on the M5 Max, where 900 rects more cost 0.17. A pass is the screen's
uniform written, the instances written, an encoder and a submit of its
own, and the frame's pass draws the picture as one image. The 100
rects lie apart from each other, and are more than the 64 draws the
compositor looks through for two that overlap, so they are one
picture, which covers nearly all of the display: about 8 MiB by the
store's count of eight bytes a pixel. With the read back, which waits
for the GPU, that frame is 0.2 ms more than the rects alone. The eight
pictures are 64 pixels square, and their frame is 1.0 ms more than an
empty one with the read back, where its draw alone is 1.15 ms more.
The pictures are kept from frame to frame while their sizes stay,
whose sides are rounded up to 64 pixels.

Each pass is a submit because the passes of a frame share one uniform
and one buffer of instances, written from its start. A frame's passes
in one encoder, each with its own place in both, was not tried.

The medians of the boots' means: 170, 144, 508 and 1,588 µs drawn
alone, and 2,888, 2,974, 3,568 and 4,036 with the read back.

## The tab

Headless Chromium 149, three runs a build. A composite's instructions
in thousands, the same in all three runs, and the bytes of the GPU
ring a frame is:

| Scene | Before | After | A frame's bytes |
|---|---:|---:|---:|
| An empty frame | 146 | 154 | 520 |
| 100 rects | 401 | 410 | 13,440 |
| 1,000 rects | 2,149 | 2,247 | 128,640 |
| A full-tile image | 366 | 403 | 768 |
| 50 lines of 48 glyphs | 2,642 | 2,698 | 307,840 |
| 100 shadows, corners of 8 | 386 | 392 | 13,440 |
| 100 rects in a group with a rounded clip | | 408 | 13,440 |
| 100 rects in a group at a half: one picture | | 519 | 14,064 |
| 8 groups at a half: 8 pictures | | 630 | 8,848 |

An empty frame is 8 thousand instructions more and the image's, which
is one instance, 37 thousand: neither is taken apart. The one picture
of 100 rects is 109 thousand instructions more than the 100, and the
eight pictures of two about 60 thousand each over an empty frame. The
difference would be the look through the group's first 64 draws for
two that overlap, 2,016 pairs when none does; it was not taken apart
either. The one picture is 624 bytes of the ring more than its 100
rects, and the eight are 8,848, which is 770 each more than a frame
of their 16 rects.

From tick to present the run medians were 0.9, 1.4, 3.1, 1.0, 3.75
and 1.2 ms before and 1.1, 1.75, 3.8, 1.2, 4.55 and 1.4 after, and
1.4, 1.8 and 3.2 ms for the three scenes of groups. The two builds'
runs were hours apart on a Mac whose load had changed, and the tab's
clock is the page's: the instructions are what tells them apart.

`tests.scenescopes`, `tests.canvas`, `tests.scenepick`,
`tests.scenestates`, `tests.scenesurface`, `tests.scenebars` and
`tests.uilibrary` print the Mac's lines in the tab, the gallery's
Scopes page shows there as it does on Metal, at rest and faded, and
Home its first view and its sign-in dialog. The change adds no command
of the GPU: a picture is a texture, a view, a bind group and a pass,
which the renderer made already for an image and for the frame.

## A description of 2,000 elements

`tests.uidemo`, as in [the library's entry](ui-library.md): six boots
each beside the same compositor, turn and turn about, medians, then
the least and the most of the whole.

| µs | Build | Layout | Reconcile | Whole |
|---|---:|---:|---:|---:|
| All new, before | 4,291 | 46 | 914 | 5,201 (4,609–6,853) |
| All new, after | 4,178 | 45 | 712 | 4,967 (4,309–5,958) |
| The same, mean of 10, before | 325 | 42 | 403 | 770 (721–1,961) |
| The same, mean of 10, after | 335 | 41 | 398 | 776 (736–823) |
| One changed, mean of 10, before | 346 | 40 | 404 | 796 (738–1,584) |
| One changed, mean of 10, after | 369 | 44 | 423 | 832 (813–907) |

Not told apart under that load. A `Box` has one more word, its fade.
A box that fades has a group of its own over it, and a box that clips
gives its corners to the group it had: a description that names
neither has the nodes it had.

## Home's first frame

Home booted as the display's owner, the time from the launch to
`home: on screen`, six boots each, turn and turn about:

| ms | Median | Range |
|---|---:|---:|
| Before | 791 | 752–848 |
| After | 784 | 737–895 |

The same. Home has four boxes that clip at round corners now: the
sign-in dialog's two entries (radius 2), the field of "Add by hash"
(3) and the card of a cell's page, which scrolls (6). Its first view,
both dialogs, opened and nothing typed, and a cell's page are the
pixels they were, with Home's binary under one name both times: its
own row in its list of cells says the name.

## `tests/hello`

Four boots of the suite, one each, at one-minute loads of 8, 31, 28
and 38: 23.5, 27.5, 44.3 and 40.2 µs a synchronous round trip and 27,
29, 33 and 42 ns a batched op, where [the README's rows](README.md)
have 22 to 25 µs and 26 to 29 ns. The first is the README's; the
others are the load's. The change does not touch `sv` or the cell
runtime.

## The C

| Bytes | Before | After |
|---|---:|---:|
| Home's types, declarations and functions in C | 11,674,104 | 12,046,047 |
| Its functions, of the 13,631,488 the compiler allows (lang/emit.h) | 10,809,128 | 11,163,369 |
| The gallery's types, declarations and functions in C | 1,745,115 | 1,835,563 |
| The gallery's binary | 347,916 | 369,436 |
| The compositor's types, declarations and functions in C | 8,936,186 | 9,311,775 |
| The compositor's binary | 773,916 | 800,052 |

Home's functions are 354,241 bytes more, with 2.47 million left of
what the compiler allows. Most of it is the store's walk and its draw,
which are compiled into each place that composites, and the kit's box,
which is compiled into each place that describes one. Home's binary is
998,572 bytes as make builds it; the build before was not made that
way again, and by the recipe that built both for the series it is
25,128 bytes more.

## After the first review

The review's first round changed what a frame short of room draws, and
with it three things a frame pays for: the painter's uniform is 768
bytes where it was 544, 23 rounded clips for 16, written in a pass
whose clips are not the pass before's; a group's own row names the
group's rounded clip; and the look for two draws that overlap under a
faded group ends at the first pair, and is skipped once the frame's
pictures are spent. Everything above is of `3a8ce61f`, before it.

Six rounds more, the compositor of the series above beside the round's
(`6540f16e`), each as it is and with the draw-alone probe, turn and
turn about, with the one-minute load between 3.8 and 4.3 and someone
at the keyboard. The least composite of a boot, drawn alone: the
median of six boots, then the least and the most. Microseconds.

| Scene | `3a8ce61f` | After the review |
|---|---:|---:|
| An empty frame | 6 (4–7) | 6 (5–6) |
| 100 rects | 129 (95–198) | 109 (87–128) |
| 1,000 rects | 230 (216–275) | 232 (200–352) |
| A full-tile image | 71 (67–77) | 74 (69–83) |
| 50 lines of 48 glyphs | 354 (188–415) | 235 (195–407) |
| 100 shadows, corners of 8 | 140 (90–164) | 129 (88–162) |
| 100 rects in a group with a rounded clip | 113 (102–213) | 136 (84–188) |
| 100 rects in a group at a half: one picture | 322 (231–370) | 344 (250–388) |
| 8 groups at a half: 8 pictures | 1,306 (1,181–1,465) | 1,372 (1,310–1,394) |

Not told apart, and neither are they with the read back: 1,597 and
1,639 µs for an empty frame, 2,153 and 2,290 for the 1,000 rects,
2,578 and 2,561 for the eight pictures.

In the tab, a composite's instructions in thousands, the median of
three runs' means, in two sittings of the round's build:

| Scene | `3a8ce61f` | After the review |
|---|---:|---:|
| An empty frame | 154 | 144, 149 |
| 100 rects | 410 | 422, 412 |
| 1,000 rects | 2,247 | 2,294, 2,279 |
| A full-tile image | 403 | 398, 386 |
| 50 lines of 48 glyphs | 2,698 | 2,703, 2,681 |
| 100 shadows, corners of 8 | 392 | 403, 415 |
| 100 rects in a group with a rounded clip | 408 | 416, 427 |
| 100 rects in a group at a half: one picture | 519 | 500, 500 |
| 8 groups at a half: 8 pictures | 630 | 635, 630 |

A frame's bytes of the GPU ring are what they were in every scene: the
uniform goes when it changes, which a scene at rest does not make it.
**The 1,000 rects are 32 to 47 thousand instructions more, 1.4 to
2.1%**, with the runs of a sitting within 22 thousand of each other
and the two builds' runs apart. The round added nothing that runs once
a row: the walk's branches for a group and for a CELL node grew, as
did the frame's record, and the walk is one function. The difference
was not taken apart. The one picture of 100 rects is 19 thousand
fewer, which the compares the round skips would be: the 36 draws past
the 64th, against 64 each.

Home's functions in C are 11,185,047 bytes, 21,678 more, the
compositor's binary 802,500, the gallery's 369,468 and Home's as make
builds it 999,988.

## After the second review

The second round's fixes are small in the store: a scope takes no
picture where the picture would be no pixel wide or high, or where its
opacity is 0, and a rail reads its group's radius as it is shown. In
the kit a box's own group, the one that moves, fades and shows states,
is no longer also its clip: the clip is a group under it. A
description that names no curve, fade or look has the nodes it had,
and `tests.uidemo` sends the 1,999 records it sent.

The first round had changed the kit, and the table of 2,000 elements
above is of `3a8ce61f`, before it. The second review read the all-new
reconcile higher at `dcd1616f` than at the base in six boots of six,
705 and 790 µs. So `tests.uidemo` again: the base (`406a49f1`), the
head that review read (`dcd1616f`) and this round's tree, each beside
this round's compositor, nine rounds, turn and turn about, with the
one-minute load between 2.6 and 4.6 and nobody at the keyboard.
Medians, then the least and the most. Microseconds.

| | Build | Layout | Reconcile | Whole |
|---|---:|---:|---:|---:|
| All new, base | 3,807 | 43 | 754 (698–844) | 4,626 (4,352–4,812) |
| All new, `dcd1616f` | 3,744 | 42 | 772 (695–949) | 4,578 (4,254–4,954) |
| All new, this round | 3,844 | 43 | 743 (671–785) | 4,662 (4,189–5,380) |
| The same, mean of 10, base | 311 | 40 | 369 (357–397) | 721 (701–770) |
| The same, mean of 10, `dcd1616f` | 314 | 41 | 378 (369–395) | 727 (719–764) |
| The same, mean of 10, this round | 307 | 40 | 375 (359–408) | 724 (689–786) |
| One changed, mean of 10, base | 421 | 56 | 551 (380–612) | 1,029 (760–1,165) |
| One changed, mean of 10, `dcd1616f` | 480 | 64 | 626 (413–692) | 1,170 (793–1,293) |
| One changed, mean of 10, this round | 440 | 59 | 582 (379–756) | 1,081 (749–1,397) |

Not told apart: nine rounds do not repeat the six. One changed spreads
over 230 to 380 µs in each build, more than its medians differ by, and
why a mean of ten descriptions spreads so was not looked into.

Home's functions in C are 11,181,385 bytes, 3,662 fewer than before
the round, the compositor's binary 802,532, the gallery's 369,388 and
Home's as make builds it 999,668.

`tests/scenebench` and the tab's instructions were not run again: the
round changes nothing a frame without a group pays, and of a frame
with one only whether an empty or an unseen picture is made.

## Not measured

- **A quiet Mac**, and the means that the entries before this one
  have: the load was other sessions' and did not end.
- A window on the Mac, as for the entries before this one.
- A slower GPU than the M5 Max's. A picture is blended once more than
  its draws, over its own pixels, and the bench's first is nearly the
  display's size.
- A group's opacity in motion. A frame of it is one of the frames
  above: the alpha is the group's own, and the decision between a
  picture and a fade a draw is taken anew each frame, over the first 64
  draws of the group.
- A frame at the limits, 16 rounded clips for groups and 8 pictures
  of 64 MiB together. `tests.scenescopes` holds what is drawn past
  them, and that each lack is said once.
