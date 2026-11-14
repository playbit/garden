# 2026-11-14, M7 B3, the compositor on the window's surface: a frame's turn, its tick to its present and its bytes on the ring, input to its frame's present and to the glass, and the first present

docs/m7.md 8, acceptance 10, and docs/m7.md 7, "With a window the
compositor draws on its surface". Measured for B3 (rsms/garden#188),
which has the compositor draw a frame as soon as its drawable is there,
where it drew only at a tick, and added the lines these numbers are
read from: `vzrun`'s at a surface stream's end, a tick to its frame's
present and a frame's bytes on the ring, and the compositor's `input to
its frame's present` and `frame 1 presented`.

The usual machine, macOS 27.2, and the MacBook's built-in display,
3024 by 1964 at 120 Hz, the only display online
(`system_profiler SPDisplaysDataType`, read at the sitting's start);
Dawn at the pin of deps/dawn/package, on Metal; every boot on a clone
of the store (`incognito=1`). A window of 1280 by 800 points in front,
its surface 2560 by 1600 pixels. The Mac was untouched from 45 seconds
before the first run through the last: the time since its keyboard or
trackpad was last touched was read after every run and was longer than
the sitting each time. Its load average was 2.6 to 3.2, other sessions'
work. Nothing in `sv` changed and nothing here is on the cell-to-`sv`
path.

Three compositors, booted turn and turn about, three rounds, each
beside `tests/scenebench` and then beside `tests/inputbench` with its
script (`input=tests/inputbench.input`), eighteen runs:

- **as built**: `apps.compositor` on the window's surface, as B3 has
  it. A frame is drawn as soon as there is one to draw and the last
  tick said a drawable.
- **at the tick**: the same, built from the commit before that change
  (a169337), which draws only at a tick. Not in the tree.
- **software**: the same image as the first on a line without a `gpu`
  cell, where it draws with the software renderer on the Display of
  `vzrun`'s display device, 1280 by 800 at 120 Hz: the path that B4
  deletes.

All from one kit, built at the branch's commit 6df9b75 and frozen
before the sitting: `vzrun`, the kernel, the initramfs and the images.
What merged as #188 differs from it in comments and in where two of
the compositor's numbers are printed, not in what is measured. The
kit's `vzrun` prints two things that are not in the tree: a line a
frame of the surface's stream, its time after its tick and its bytes,
which is how the numbers below are told apart by scene, and for the
display device its frames' time from the flush to the glass.

What each number is:

- **The compositor's turn** is `tests/scenebench`'s "composite": the
  time the compositor says a frame took it, in its frame message. On
  the GPU that is the walk of the tree and the frame's commands written
  to the queue; in software it is the walk and every pixel.
- **A tick to its frame's present** is `vzrun`'s, both ends on the
  host: from the tick that said the frame's drawable to Dawn's present
  of the frame. It holds the tick's way to the compositor, whatever the
  compositor waited for before it drew, the turn, the frame's way to
  `vzrun` and Dawn's work on it.
- **A frame's bytes** are what the surface's stream put on the GPU ring
  from one present to the next.
- **Present to shown** is `tests/scenebench`'s: from its present to the
  frame message that says the frame is shown, which on the surface is
  sent at the tick after the frame's present and in software at the
  display's vblank. Neither is the glass.
- **Input to its frame's present** is the compositor's: from an input
  record's time to where the frame that shows it left the cell.
- **The glass** is a drawable's `presentedTime`, counted by `vzrun` from
  Dawn's present on the surface, and by the kit's line from the flush
  on the display device.

## `tests/scenebench`: a frame, by scene

Twenty frames a scene. Each cell is the mean of round one, two and
three, then the least and the most of any frame in the three.

The compositor's turn, µs:

| | as built | at the tick | software |
|---|---|---|---|
| an empty frame | 89 / 82 / 79 (48 to 614) | 98 / 104 / 79 (44 to 596) | 300 / 307 / 308 (50 to 2,772) |
| 100 rects | 220 / 211 / 136 (131 to 256) | 293 / 270 / 145 (132 to 374) | 734 / 562 / 488 (467 to 1,044) |
| 1,000 rects | 296 / 283 / 175 (166 to 376) | 457 / 342 / 182 (175 to 725) | 4,317 / 3,739 / 3,458 (3,376 to 5,463) |
| a full-tile image | 256 / 254 / 217 (128 to 1,892) | 298 / 264 / 206 (120 to 1,926) | 2,482 / 2,458 / 2,223 (2,128 to 2,737) |
| 50 lines of 48 glyphs | 315 / 307 / 175 (161 to 628) | 363 / 388 / 187 (159 to 537) | 587 / 481 / 438 (417 to 701) |

A tick to its frame's present, µs, over a scene's second to twentieth
frame, and the bytes of each of those on the ring. A scene's first
frame is apart, below.

| | as built | at the tick | bytes |
|---|---|---|---|
| an empty frame | 659 / 640 / 557 (491 to 748) | 471 / 469 / 318 (268 to 760) | 520 |
| 100 rects | 868 / 801 / 527 (486 to 995) | 740 / 646 / 344 (286 to 1,087) | 5,440 |
| 1,000 rects | 1,011 / 963 / 596 (550 to 1,268) | 1,032 / 751 / 364 (329 to 1,491) | 48,640 |
| a full-tile image | 703 / 673 / 682 (491 to 1,546) | 596 / 458 / 290 (262 to 851) | 688 |
| 50 lines of 48 glyphs | 997 / 949 / 581 (532 to 1,237) | 854 / 886 / 360 (321 to 1,450) | 115,840 |

Present to shown, the mean of a scene's twenty, ms:

| | as built | at the tick | software |
|---|---|---|---|
| an empty frame | 9.1 / 8.6 / 8.4 | 17.0 / 16.5 / 16.4 | 7.5 / 7.8 / 7.8 |
| 100 rects | 8.1 / 8.1 / 8.2 | 16.4 / 16.4 / 16.5 | 7.6 / 7.6 / 7.7 |
| 1,000 rects | 8.3 / 8.3 / 8.5 | 16.9 / 16.7 / 16.4 | 7.9 / 7.9 / 8.0 |
| a full-tile image | 9.1 / 9.0 / 8.9 | 17.0 / 17.0 / 17.2 | 8.3 / 8.3 / 8.5 |
| 50 lines of 48 glyphs | 8.0 / 8.0 / 8.1 | 16.3 / 16.3 / 16.4 | 7.6 / 7.6 / 7.6 |

- **1,000 rects are within the 4 ms of docs/m4.md 7 on the surface, by
  either count.** The compositor's turn is 175 to 296 µs, 376 at most;
  from the tick to Dawn's present of the frame is 0.6 to 1.0 ms, 1.3 at
  most, with the client's own turn in it. The software renderer beside
  it in the same sitting took 3.5 to 4.3 ms for the turn alone, and
  5.5 ms in its worst frame.
- **A frame's bytes are its instances.** 48 bytes a rect or a glyph,
  and 640 for the rest of a frame that has any, 520 for one that has
  none: 1,000 rects are 48,640 bytes and 2,400 glyphs 115,840, of a
  queue of 2 MiB. An image costs its pixels once, in the frame that
  first shows it: 4,097,320 bytes for the tile of 4,000 KiB, 164,848
  for the first frame of text, which carries the font, and 688 bytes a
  frame after.
- **A client that presents when it hears of its frame is shown a
  refresh after its present, where it was two.** 8.0 to 9.1 ms as
  built, 16.3 to 17.2 drawn only at a tick, 7.5 to 8.5 in software:
  the change gives such a client every refresh, as the software path
  did.
- **As built, the tick to the present holds the client.** The tick, the
  frame message to the client, its present and then the frame: about
  0.2 ms more than a frame drawn at its tick, a round's mean beside the
  same round's. Read as a frame's own cost, the column to take is "at
  the tick".
- **A scene's first frame**, as built, comes whenever the client has
  built the scene, so its drawable waited: 7.9 to 12.9 ms after its
  tick for 1,000 rects, 53 to 70 ms for the image, whose 4,000 KiB the
  client sends in 19 to 24 ms first. `vzrun`'s line counts a frame that
  comes more than a refresh after its tick apart ("later") and does not
  time it. Drawn at the tick, the frame with the 4,097,320 bytes was
  presented 2.3 to 2.9 ms after its tick, the slowest frame of those
  runs.
- Round three was the fastest in every column, the software one too:
  the Mac, not a build.

`vzrun`'s line as the tree prints it, of a stream's whole life, the
101 frames of a run:

| | as built | at the tick |
|---|---|---|
| min, mean, max, µs | 591, 911, 4,747 / 554, 860, 4,516 / 486, 700, 7,883 | 333, 765, 2,760 / 369, 674, 2,905 / 262, 368, 2,260 |
| frames within a refresh of their tick, and later | 98 and 3 / 98 and 3 / 99 and 2 | 101 and 0 in each |
| of those, under 1, 2, 4 ms and from 4 | 77, 19, 1, 1 / 83, 14, 0, 1 / 94, 3, 1, 1 | 83, 17, 1, 0 / 92, 8, 1, 0 / 99, 1, 1, 0 |
| a frame's bytes: min, mean, max | 520, 74,976, 4,097,320 in each | the same |
| frames drawn, each on a drawable; asked for with none there | 101 and 0 in each | 101 and 0 in each |
| Dawn's present to the glass, ms: mean (least to most) | 23.0 (15.4 to 23.7) / 23.1 (15.3 to 23.7) / 23.4 (15.4 to 24.7) | 23.7 (21.7 to 24.1) / 23.8 (21.5 to 24.1) / 24.1 (22.2 to 24.2) |

The software path's frames reached the glass 45.6, 46.9 and 47.3 ms
after their flush (40.6 to 49.8), by the kit's line.

## `tests/inputbench`: input

The 122 records of the script that led to a frame, over 12 rects and
then 1,000. Each cell is round one, two and three.

| | as built | at the tick | software |
|---|---|---|---|
| input to its frame's present, mean, µs | 1,064 / 868 / 876 | 6,260 / 6,216 / 4,611 | 4,253 / 2,320 / 2,212 |
| the least and the most | 295 to 2,895 | 1,197 to 11,280 | 1,112 to 10,642 |
| the frame's present to the glass, mean, ms | 21.3 / 20.9 / 21.3 | 23.5 / 23.9 / 24.1 | 45.7 / 46.0 / 45.1 |
| the least and the most | 16.7 to 25.5 | 15.6 to 32.3 | 41.6 to 49.8 |
| the two together, about | 22 ms | 28 to 30 ms | 47 to 50 ms |
| a click to the frame message that shows it, 12 rects, mean, ms | 7.8 / 7.7 / 7.4 | 14.6 / 14.4 / 12.8 | 7.0 / 5.5 / 5.3 |
| the same over 1,000 rects | 7.8 / 6.9 / 7.4 | 16.1 / 14.1 / 12.8 | 9.4 / 7.1 / 6.9 |
| a record to the cell's reading of its message, 12 rects, mean, µs | 652 / 622 / 744 | 914 / 948 / 454 | 848 / 623 / 513 |
| the compositor's turn over the run, mean, µs | 376 / 319 / 175 | 389 / 214 / 162 | 3,224 / 1,592 / 1,573 |

- **Input reaches the glass in about 22 ms, less than half the
  software path's 47 to 50.** The frame that shows a record leaves the
  compositor 0.9 to 1.1 ms after the record's time, where the software
  renderer took 2.2 to 4.3, and Metal has it on the glass 21 ms after
  Dawn's present, where the display device's view took 45 to 46 after
  the flush.
- **Drawn when it comes, input is a refresh sooner on the glass than
  drawn at the next tick.** At the tick the frame waits half a refresh
  on average, 4.6 to 6.3 ms to its present, and then three refreshes,
  24 ms. Drawn when input comes it is presented in the refresh the
  input came in and is on the glass 16.7 to 25.5 ms after, 21 on
  average: at the refresh a frame presented at that refresh's own tick
  would be.
- **What the client is told is as it was in software.** A click to the
  frame message that shows it: 7.4 to 7.8 ms as built, 5.3 to 9.4 in
  software, 12.8 to 16.1 at the tick. The message is sent at the tick
  after the present on the surface and at the vblank in software, both
  before the glass.
- For these frames `vzrun`'s tick to present says nothing, and says so:
  1 of a run's 147 frames was presented within a refresh of its tick
  and 146 later, 15.6 ms after it at the median, since a desktop at
  rest holds its drawable until input comes. Drawn at the tick, all
  147 were within a refresh: 0.37 to 0.95 ms on average, 1.6 at most.
  Their bytes were 688 to 48,736, 24,883 on average.

## The first present

`frame 1 presented <n> us after the cell's start`, in each of the
eighteen runs, ms:

| | beside `tests/scenebench` | beside `tests/inputbench` |
|---|---|---|
| as built | 45.3 / 37.5 / 35.8 | 35.8 / 34.5 / 35.8 |
| at the tick | 38.9 / 36.6 / 35.9 | 35.3 / 36.8 / 36.5 |
| software | 24.1 / 25.1 / 25.4 | 25.1 / 25.4 / 29.8 |

The compositor's first frame on the window's surface is presented 34
to 45 ms after `sv` made its cell: the image's start, the adapter and
the device, the pipeline made from its WGSL, the surface configured,
and the first tick that says a drawable. The software number is not
the same thing: that first frame waits for a client's first present
and for nothing of the compositor's. These are starts of a `vzrun`
binary that had run before, so Metal had the pipeline.

## What was not measured

- **A first start.** The first run of a newly built `vzrun` presented
  its first frame 264 and 268 ms after the cell's start, on two runs
  before the sitting with no window (the harness of docs/m7.md 9, B2),
  where the runs after had 37 to 52: Metal compiling the pipeline. It
  was not repeated in the sitting, and what makes a start a first one,
  a new binary, a restart of the Mac or an update, was not found out.
  Dawn's blob cache (docs/m7.md 7) is not built on two runs.
- **Two clients.** Two that each present when they hear of their frame
  are drawn every other refresh each (docs/m7.md 7, debt): 16.4 ms
  from present to shown on the harness, not measured in the window.
- **Busy cells beside the compositor**, which
  docs/measurements/m4-step-8-numbers.md has for the software one,
  fullscreen, and an external display.
- **`vzrun`'s count of frames on the glass** is low for frames that
  come one at a time (docs/m7.md 9, B2): 143 of `tests/inputbench`'s
  147 here, 98 or 99 of `tests/scenebench`'s 101. The times are of the
  frames it counted.
