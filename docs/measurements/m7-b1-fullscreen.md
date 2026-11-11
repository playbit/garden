# 2026-11-10, M7 B1, the window fullscreen: from Dawn's present to the glass, in a window and fullscreen

docs/m7.md 6 and docs/vzrun.md 3: what making `vzrun`'s window
fullscreen does to the time a frame drawn on the window's WebGPU surface
takes to reach the screen, and to the rate. Measured for the change that
lets the window be made fullscreen and adds `fullscreen=1`.
docs/measurements/m7-b1-latency.md is the same time in a window, by
where the drawables come from.

The usual machine, macOS 27.2, and the MacBook's built-in display,
3024x1964 at 120 Hz, the only display online and checked so before the
sitting (`system_profiler SPDisplaysDataType`); Dawn at chromium/7895
with deps/dawn/metal-display-link.patch, on Metal; the surface 1280x800,
the layer's two drawables; every boot on a clone of the store; the Mac's
load average 2.6 to 4.3. Nothing in `sv` changed and nothing here is on
the cell-to-`sv` path.

`./run.sh incognito=1 display=1 gpu=0 _build/apps/gpu.bin
_build/apps/gpugradient.bin`, and the same with `fullscreen=1`: 1,200
frames, one after each tick the cell asks for. The window is in front in
both. With `fullscreen=1` the VM starts when the window is fullscreen,
so every frame of such a run is drawn fullscreen. The fullscreen window
is 1512 by 949 points and the picture in it 1512 by 945, with 2 points
of the window's black above and below. "The glass" is a drawable's
`presentedTime`, and the time counted is from Dawn's present of the
drawable, as `vzrun` prints it at a surface stream's end: the mean, and
the least and the most.

## In a window and fullscreen, turn and turn about

Six rounds of what is built, a run in a window and then one fullscreen,
with nobody at the Mac: its keyboard and trackpad idle through the
sitting, read after every run (`HIDIdleTime`).

| | Frames a second | Ticks without a frame, of 1,200 to 1,230 | Frames drawn of 1,200 | Dawn's present to the glass, the mean | The least and the most |
|---|---|---|---|---|---|
| in a window | 119 to 120 | 0 / 2 / 0 / 1 / 0 / 0 | 1,200 | 23.5 / 15.2 / 23.6 / 23.5 / 23.6 / 23.6 ms | 7.5 to 21.7 and 23.5 to 24.2 ms |
| fullscreen | 117 to 118 | 19 / 29 / 13 / 23 / 20 / 23 | 1,200 | 7.2 / 7.2 / 7.1 / 7.2 / 7.1 / 7.1 ms | 4.1 to 6.2 and 15.9 to 29.4 ms |

Six runs more of the fullscreen one in another sitting, three of them
each started the moment the one before had ended: 117 to 119 frames a
second, 7.0 to 7.2 ms, 4 to 23 ticks without a frame.

So fullscreen a frame is on the glass one refresh after Dawn presented
it, where a window takes three, or two in one run of the six. Fullscreen
4 to 29 ticks of about 1,220 have no frame over the twelve runs, 13 or
more in eleven of them, about one tick in 60, where a window loses one
in 600 or none. docs/m7.md's acceptance 7 asks for one in 300, which one
fullscreen run of the twelve met.

## The ticks without a frame are the steady state

With `fullscreen=1` no frame is drawn during the change to fullscreen,
so these ticks are not the change's. Two runs with the frames counted
by the half second of their present, a switch that is not in the tree:
every whole half second had 57 to 60 frames at 7 to 8 ms, from the
first to the last. In the same two runs 19 and 15 frames took more than
12 ms to the glass, and 22 and 17 ticks had no frame.

That is what two drawables at one refresh cost. The drawable a frame
replaces on the glass comes free at that refresh and no sooner, so the
next frame's drawable, and the tick `vzrun` says with it (docs/m7.md 6),
come a moment after each refresh. A frame that is on the glass a refresh
late leaves that refresh with no drawable to hand over, and its tick
goes by. In a window the frames wait three refreshes and a late one is
not noticed. Why a frame presented 7 ms before a refresh misses it was
not found.

## What one refresh depends on

Each with a switch that is not in the tree, fullscreen from the start of
the run unless it says otherwise. These, and the two runs of the section
before, are of an earlier form of the change: the window not resizable
and its delegate answering AppKit's question of the fullscreen size with
the size AppKit offers, which gives the same fullscreen window, 1512 by
949 points. That form does not give the window its size back when
fullscreen is left, which is why it is not what is built.

| Arrangement | Dawn's present to the glass | Ticks without a frame |
|---|---|---|
| fullscreen asked for when the application's run loop first turns, as what is built asks: six rounds turn and turn about, and six runs more | 7.0 to 7.7 ms, against 23.3 to 24.1 in a window | 10 to 20 |
| asked for when the application has finished launching, when it has become active, 0.2 s and 1 s after the run loop started, a run or two each | 7.0 to 7.1 ms | 16 to 24 |
| asked for before the application's run loop, nine runs | 23.0 to 24.1 ms in eight, 15.7 in one | 0 |
| the same, then fullscreen left and entered again two seconds into the stream | 23 ms before, 7 ms after | |
| the fullscreen window at its own size in the middle of the screen, which is what AppKit gives a window that cannot be resized and whose delegate does not answer, two runs | 23.3 and 15.4 ms | 0 |
| the picture stretched over the 2 points of black, two runs | 7.5 and 7.7 ms | 23 and 20 |
| three drawables, nine runs | 21.1 to 24.3 ms in six, 15.3 and 15.9 in two, 7.7 in one | 2 to 12 |
| three drawables in a window, three runs | 20.3, 23.8 and 24.1 ms | 0 to 1 |

A window made fullscreen before the application's run loop runs is
fullscreen, fills the screen, is key and on the active space, and stays
at a window's three refreshes for as long as it is fullscreen. Tried
there and without effect, a run each: the surface's view shown from the
start, the frame view hidden under it, the surface's view hidden and
shown again, the window's frame set anew, the application deactivated
and activated.

Three drawables do not hold one refresh: the frames wait behind one
another, two or three refreshes in eight runs of nine. In the ninth, at
7.7 ms, 3 ticks had no frame and no frame took more than 12 ms.

## The change to fullscreen while a stream draws

What is built, with a window made fullscreen by a timer or by a key
event made in `vzrun` and sent to the application, neither in the tree,
while `apps/gpugradient` draws; a run each.

| The change | Ticks without a frame in the run | Frames of 1,200 asked for with no drawable there |
|---|---|---|
| by the timer half a second in, two runs | 63 and 60 | 19 and 0 |
| by the timer three seconds in | 60 | 19 |
| by Control-Command-F, 1.5 s in | 86 | 19 |
| by Globe-F, 1.5 s in | 62 | 19 |

Less the steady state's 20 or so, the change costs 40 to 65 ticks, a
third to half of a second, and in four runs of five 19 frames that were
not drawn; the frames after it are at 7 to 8 ms.

## Not measured

- What a hand at the Mac does to a fullscreen run. A sitting was
  discarded for it: the MacBook's keyboard or trackpad was touched for
  half a minute (the power log's `UserIsActive`, and `HIDIdleTime`), and
  the three fullscreen runs from then had 768, 262 and 121 ticks without
  a frame, 17.4, 14.0 and 7.9 ms to the glass, while the runs in a
  window between them were as ever. What the hand did is not known.
- A screen of another shape, where the black is beside the picture and
  wider than 2 points; an external display; a screen at 60 Hz.
- The 2D display's frames, the frame view's, fullscreen.
- Presents that do not wait for the screen (`PresentMode::Immediate`)
  fullscreen.
- macOS 26; an idle Mac; the time from the glass's `presentedTime` to
  light.
- What is on the glass was not looked at: nobody was at the screen
  during the sitting.
