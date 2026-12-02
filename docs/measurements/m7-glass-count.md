# 2026-11-14, M7 B3, which frames Core Animation gives a time on the glass: none after a pause of 1.5 s or more, and one near the start of a run of frames after a pause of a third of a second

docs/m7.md 6, "How long to the glass". `vzrun` says at a surface
stream's end how many of its frames reached the glass and how long
after Dawn presented them, from each drawable's `presentedTime`, read in
its presented handler. In B2's window run that line counted 6 of the 13
frames of six clicks 0.7 s apart on the glass, where captures of the
screen showed every click, and docs/measurements/m7-b3-numbers.md,
under "What was not measured", reads the frames with no time as frames
missing from the glass. Measured to find out what a `presentedTime`
of 0 means, and whether frames that come one at a time are late. For
the change that makes the line say what it knows:
`vzrun: surface: N frames on the glass at a time, T ms after Dawn
presented them (...); M with no time`, where it said `M presented and
not shown`.

[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), built-in 120 Hz
display, two pixels per point. Verified it was the only display before each
sitting with `system_profiler SPDisplaysDataType`. Metal, Dawn chromium/7895
package 3, cloned store per boot.
Nobody at the Mac: the HID idle time grew across every run. Nothing in
`sv` changed and nothing here is on the cell-to-`sv` path. The builds
were [PR 179](https://playbit.garden/historical/pr179.md)'s head with two things that are not in the tree:

- **A line a drawable** from `vzrun`'s presented handler: when the
  drawable was handed over, when Dawn presented it, when the handler
  ran and its `presentedTime`, all on `CACurrentMediaTime`'s clock.
- **A cell**, a variant of `tests.gpugradient`, that fills the surface
  with one color a frame and draws in bursts: a frame at each of a
  burst's consecutive ticks that say a drawable, then a pause of a
  given number of ticks, after a first pause of two seconds.

And one tool, not in the tree, for the screen's own word: a
ScreenCaptureKit stream of the `vzrun` window alone at the screen's
rate, which writes a line for each captured picture whose pixel at a
given place changed, with the picture's `displayTime`, the same clock.
That time is when the window server composited the picture and not
when it was on the glass: for frames that have a `presentedTime` it is
3.6 to 12.1 ms ahead of it, 7.3 on average over 9. With the capture
running, Core Animation timed fewer frames, below; the times of the
tables are of runs without it unless they say so.

## What has a time

Four runs of 215 frames in one sitting, without the capture: the cell
draws 15 frames alone, 15 pairs and 10 runs of three frames a refresh
apart, each after a pause of 0.34 s; then 30 frames every third tick,
30 every fifth, 60 at consecutive ticks and 20 every ninth, 25, 42, 8.3
and 75 ms apart:

| A frame | Frames | With no time | Dawn's present to `presentedTime` |
|---|---|---|---|
| the first of the run, after the first pause of 2 s | 4 | 4 | |
| after a pause of 0.34 s, none a refresh after it: alone, or the first of a run every third or ninth tick | 64 | 0 | 23.9 to 24.1 ms |
| after a pause of 0.34 s, the next a refresh after it | 100 | 100 | |
| that next frame, the second of two or three | 100 | 1 | 15.2 to 24.0 ms, 15.7 or 15.8 for most |
| the third of three | 40 | 2 | 15.6 to 23.9 ms |
| the second of a run every third or ninth tick, 25 or 75 ms after a first that came after a pause of 0.34 s | 8 | 8 | |
| the rest of the runs every third, fifth and ninth tick | 304 | 0 | 15.7 to 32.3 ms |
| the 60 at consecutive ticks | 240 | 0 | 18.7 to 32.2 ms |

And three runs of 27 frames in two sittings, each frame after a
pause, two of them with the capture running, which changed nothing
here: every run had the same counts.

| A frame | Frames | With no time | Dawn's present to `presentedTime` |
|---|---|---|---|
| after a pause of 0.5 s | 9 | 0 | 15.4 to 23.9 ms |
| after a pause of 1.0 s | 9 | 0 | 23.1 to 24.0 ms |
| after a pause of 1.5 s | 9 | 9 | |
| after a pause of 2, 3, 4 or 6 s, alone | 33 | 33 | |
| after a pause of 2 or 6 s, the first of two a refresh apart | 9 | 9 | |
| the second of those two | 9 | 9 | |
| the first of the run, after 2 s | 3 | 3 | |

The presented handler of a frame with no time ran 0.7 to 25.5 ms after
Dawn's present in the runs without the capture, and 0.7 to 32.6 in
those with it; of one with a
time, 0.2 to 3.2 ms after the time, under 0.5 for most. The window's display link kept its period of 8.33 ms all
through.

So a `presentedTime` of 0 does not say that a frame was not shown, and
what the runs show of it is this:

- **After a pause of 1.5 s or more the first frame has no time**: 51
  of 51 after pauses of 1.5 to 6 s, and the 9 a refresh after the first
  of them, where 18 of 18 after pauses of 0.5 and 1.0 s had theirs; no
  pause between 1.0 and 1.5 s was tried. About 1.02 to 1.04 s after
  the stream's last present, with nothing presented, the window server
  composited the window by itself, which the capture saw as a picture
  one step of color off the one before: at 12 of the 17 pauses longer than
  that in each of the two runs with the capture, the other five with no
  change of color to see, and at none of the pauses of 1.0 s, whose
  next frame came before it, which puts the change a little over a
  second after the last frame; in the desktop's run it did so again
  about 3.2 s after the last frame. The first frame after such a pause has
  no time, and the next when it comes a refresh later; a frame 0.34 to
  0.7 s after that first had its time. The capture saw those first
  frames shown: each of the 11 it could tell apart
  by color, the first frame of each of the cell's phases that came
  alone after such a pause, whose green differs from the phase before,
  and the desktop's first click below. The cell's other frames differ
  from the one before by one step of red, which the capture's
  conversion of colors does not keep every time, and some of them have
  no line of the capture, which says nothing either way.
- **Near the start of a run of frames after a shorter pause, one frame
  has no time**: of two or three a refresh apart after a pause of
  0.34 s the first, 100 of 100, while the second is on the glass 15.7
  or 15.8 ms after its own present, the refresh the first would have
  had; and of frames 25 or 75 ms apart after such a pause the second,
  8 of 8, while the first has its time. A frame after 0.34 s with
  none a refresh after it has its time, 64 of 64, and of every other frame of those runs 3 of
  684 have none. Whether these frames are shown is not known. That a second
  frame takes the first's refresh suggests that the first was replaced
  before the glass, but with the capture running the capture saw a
  picture of each frame of two such pairs, 13.9 and 22.4 ms after the
  first's present in one, and the like for some of the runs of three,
  though a change of one step of color may be the capture's own; and
  it saw a picture of the second of the frames 75 ms
  apart, 11.5 and 13.2 ms after its present, in both runs with the
  capture.

B2's six clicks fit the second, though no pair after a pause of 0.7 s
was run: each click came 0.7 s after the one before as a frame of the
pointer's move and, a refresh later, a frame of the click; that is six
frames with no time and six with one, and the first frame of the
stream, after a pause, the thirteenth. In a run
of the GPU desktop by `garden boot` with `tests/inputbench` and six
clicks through the gateway, each a move and a click in one `garden
input` and so one frame, the stream's first frame and the first
click's, 4 s after it, had no time, and the five clicks 0.7 s apart
after it had theirs, 23.3 to 23.7 ms.

## How late a frame after a pause is

The capture's time of a picture, from Dawn's present of its frame, for
frames that came alone: two runs of the cell, the first frame of each
phase, and the desktop's clicks:

| A frame | Frames | Dawn's present to the capture | Mean |
|---|---|---|---|
| with a time: after a pause of 0.5, 0.7 or 1.0 s | 9 | 9.6 to 19.4 ms | 15.3 ms |
| with no time: after a pause of 1.5 to 4 s, two of them the runs' first frames | 11 | 8.1 to 25.0 ms | 17.3 ms |

The three after a pause of 4 s were the latest, 22.6 to 25.0 ms. The
capture is too coarse to time the glass: its own time is ahead of the
glass by 3.6 to 12.1 ms, and it samples at the screen's rate on a
phase of its own. So a frame after a pause is not late by much, about
2 ms on average by the capture's means, and whether it is later at
all, or later the longer the pause, is within a refresh it cannot
resolve. What would tell is a measure of the glass that rests neither
on Core Animation nor on the window server: a camera of a high frame
rate or a light sensor on the screen, timed against the frames'
presents.

## What the capture does

With the capture running, the first of two or three frames a refresh
apart after a pause of 0.34 s had no time 42 times in 50, and the second
23 times in 50, where it was 100 and 1 in 100 without it; the runs'
counts were 173 and 181 frames of 215 with a time, against 185 to 187
without. Watching the window changes how it is presented. After a
pause of 1.5 s or more no frame had a time with the capture or without
it.

## Not measured

- Why the pause, and what the window server does a second after the
  last frame. The display link never slowed, so it is not the link. The
  picture it composites by itself then is a step of color off, as a
  picture from another path through the window server would be: that
  it takes the window off a path that reports when a frame is on the
  glass, or lowers the refresh of the ProMotion panel, is a guess. A
  screen of a fixed rate would tell more, as would the Studio Display,
  which was not tried.
- Fullscreen, where a frame is on the glass one refresh after its
  present (docs/measurements/m7-b1-fullscreen.md), and an external
  display.
- How late a frame after a pause is on the glass, within a refresh
  (above).
- Pauses between 1.0 and 1.5 s; runs of frames after pauses other than
  0.34 s and 2 or 6 s; and the shortest pause after which a run's
  start loses a frame's time: it does after 0.34 s, and frames that
  keep coming 25 to 75 ms apart do not.
- Whether the frames with no time near a run's start are shown without
  the capture running.
