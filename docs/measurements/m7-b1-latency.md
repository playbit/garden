# 2026-11-10, M7 B1, the surface's latency: from Dawn's present to the glass, by where the drawables come from

docs/m7.md 6: how long a frame drawn on the window's WebGPU surface takes
to reach the screen, and what that depends on. Measured for the change
that takes the layer's `CAMetalDisplayLink` out again and has a thread of
`vzrun`'s ask the layer for its drawables, with two drawables in place of
three. docs/measurements/m7-b1-drawables.md is the display link's frame
rate, and has the cell.

The usual machine, macOS 27.2, and the MacBook's built-in display at
120 Hz, the only display online and checked so before each sitting
(`system_profiler SPDisplaysDataType`); Dawn at chromium/7895 with
deps/dawn/metal-display-link.patch, on Metal; the surface 1280x800; every
boot on a clone of the store; the Mac's load average 2 to 4. Nothing in
`sv` changed and nothing here is on the cell-to-`sv` path.

`./run.sh incognito=1 display=1 background=1 gpu=0 _build/apps/gpu.bin
_build/apps/gpugradient.bin`: 1,200 frames, one after each tick the cell
asks for. "The glass" is a drawable's `presentedTime`, read in a
presented handler, and the time counted is from Dawn's present of the
drawable on the ring's thread, which `vzrun` now prints at a surface
stream's end. A client's own part, from the hand-over of the drawable,
which is its tick, to Dawn's present, was 0.6 to 0.8 ms wherever it was
looked at.

## The two ways, in a window, turn and turn about

Five rounds of the two builds booted in turn; the latency of main's
build, which does not time itself, from three rounds more with the same
code and the timing added.

| Build | Frames a second | Ticks without a frame, of about 1,200 | Frames drawn of 1,200 | Dawn's present to the glass |
|---|---|---|---|---|
| main: the layer's `CAMetalDisplayLink` | 119 | 0 / 0 / 0 / 1 / 1 | 1,200 | 40.6 / 40.6 / 40.7 ms |
| a thread asks the layer, two drawables | 119 to 120 | 0 / 0 / 1 / 2 / 2 | 1,200 | 23.3 to 23.4 ms, eight runs |

Frame by frame both are steady: five refreshes for nearly every frame
on the link's way, three on the thread's. Eight runs more of what is
built, after the review's changes below: 119 to 120 a second, 0 to 2
ticks without a frame, 23.4 ms; in one of the eight, one frame of the
1,200 was asked for with no drawable there, and 1,199 were drawn.

## What the display link does

The link names a time for each drawable it hands over, its
`targetPresentationTimestamp`, and on this display that time was five
refreshes after the hand-over and the frame was on the glass then, not
sooner, though Dawn had presented it within a millisecond. One run each
of:

| The link's setting | Named, and on the glass |
|---|---|
| as built | 41.6 ms |
| `preferredFrameLatency` 1, set before the link is scheduled or after | 41.6 ms |
| no `preferredFrameRateRange` | 41.6 ms |
| two drawables, set on the layer before its link exists | 41.6 ms |

A layer that has a display link throws when it is asked for its next
drawable and when its drawable count is set. In a program of sixty
lines with one window, one layer and the link, a clear and a present in
each call, `preferredFrameLatency` 1 and 2 read alike as well: the
presentation named 24.6 ms after the call and the frame on the glass
after 32. Apple's page for the property says the final latency "may be
bigger if the system needs more time, such as for windowed modes on
macOS".

## What the thread's way depends on

Each a run or two, with switches that are not in the tree, on the
change's code or on a prototype of it:

| Arrangement | Dawn's present to the glass | Frames a second, and what else |
|---|---|---|
| three drawables | about 32 ms, four refreshes | 120 |
| two drawables | 23.3 ms, three refreshes | 120 |
| two, the window in front in place of behind | 23.3 ms | 120 |
| two, the window's two other views hidden | 23.3 ms | 120 |
| two, the next drawable handed over only when the frame before is on the glass | 24.6 ms | 40: one frame in three refreshes |
| two, presents that do not wait for the screen (`PresentMode::Immediate`), five rounds | 8.1 to 8.2 ms | 119 to 121; 4 to 11 ticks in 1,200 without a frame; every frame drawn |
| two, the window fullscreen, four runs in which it was | one refresh for 849 to 1,092 of the frames, the rest from before the change to fullscreen; 6.0 to 6.6 ms the least | 116 to 117, with 22 to 37 ticks without a frame |
| two, the application in the games category with Game Mode asked for | 23.3 ms in a window; fullscreen as without | |

So in a window under macOS 27 a present that waits for the screen is on
the glass three refreshes later even when it is the only frame under
way, and one that does not wait, one refresh later; fullscreen, one
refresh later as well. The number of drawables adds a refresh for the
third. Where the tick is said matters to the rate and not to this: with
the window's link alone saying ticks, 69 to 86 frames of 1,200 were
asked for before their drawable had come.

## A drawable that is dropped, and a stream that keeps its drawables

The change's first form lost a drawable for good whenever Dawn released
one without a present, at a configure or a stream's end: the thread
that asks had no autorelease pool, its reference stayed, and the layer
had one drawable left of its two. Its tick also waited two refreshes
for a drawable at every tick while none came, and was one count for
every stream, where what is built keeps the count of the stream that
has the surface apart from the screen's. The independent review found
both with cells that are not in the tree, variants of
`apps/gpugradient` and one that has no surface and asks for 240 ticks;
the same cells on what is built, a run each:

| The cell | The first form | As built |
|---|---|---|
| a stream that configures and draws nothing, then a second stream that draws 1,200 frames | 41 a second, 85 and 86 drawn, the rest found no drawable, two runs | 120 a second, 1,200 drawn |
| the same configure a second time before frame 100 | 44 a second, 175 drawn | 119 a second, 1,200 drawn, 2 ticks without a frame |
| a second configure for presents that do not wait | 43 a second | 120 a second, 1,200 drawn, 9 ticks without a frame |
| 2,000 configures in a burst before frame 100 | 44 a second | 119 a second, 1,200 drawn, 3 ticks without a frame |
| a configure Dawn refuses, then 240 ticks asked for | a tick every third refresh, 5,998 ms | its own every third refresh, 5,999 ms; the other cell's beside it at every refresh, 2,000 ms |
| a frame's texture taken and never presented, then 240 ticks | 39 ticks three refreshes apart, then every one | its own the same; the other cell's at every refresh, 1,993 ms |
| a frame always in hand: at each tick the present of one frame and the texture of the next | not run | 60 a second, every second frame asked for with no drawable there; the other cell's ticks at every refresh, 1,998 ms |
| the plain `apps/gpugradient`, beside the cell that asks for ticks | not run | 119 a second, 1,200 drawn; the other cell's ticks at every refresh, 1,994 ms |

Every number of the sections above is of a stream that configures
once, which neither fault touched.

## A client that presents as fast as it can, beside another

The cell of docs/measurements/m7-b1-drawables.md's last section, not in
the tree: 600 frames sent as fast as it can and one tick asked for at
the end, beside `apps/gpuclient`, whose 200 requests one at a time are
the measure; in a window, three rounds turn and turn about.

| | `gpuclient`'s request and answer |
|---|---|
| alone | 143 / 111 / 109 µs |
| beside the cell that presents flat out | 113 / 108 / 111 µs |

The presenting cell had sent its 600 frames in 11 to 13 ms; one or two
were drawn and the rest found no drawable.

## Not measured

- The external display. The Mac's displays were changed during the
  day: on a Studio Display XDR at 120 Hz the link's way showed frames
  33 ms after their hand-over, the link naming three refreshes, and the
  thread's way gave 112 to 115 frames a second with 44 to 80 ticks
  without a frame in three runs and 120 with none in a fourth, 22.4 to
  23.2 ms to the glass. Not taken turn and turn about.
- Whether Game Mode was on in the runs that asked for it; a screen at
  60 Hz; macOS 26, on which engine's one frame of delay was seen; an
  idle Mac; the time from the glass's `presentedTime` to light.
