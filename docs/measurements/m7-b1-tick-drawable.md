# 2026-11-11, M7 B1, a tick says whether its drawable is there and the surface's size is in the screen's pixels: the gradient before and after, at four times the pixels, and the frames Dawn refused

docs/m7.md 6, "A tick says whether its drawable is there" and "The
surface is the window's size, in the screen's pixels". Measured for the
change that makes the ring's version 7 (cell/gpu.h): `struct gpu_vsync`
has `GPU_VSYNC_DRAWABLE`, `struct gpu_surface` has its size in the
screen's pixels and the screen's scale, `apps/gpugradient` draws only at
a tick that says a drawable and configures the surface at the size it is
told, and `vzrun` sets its layer's `contentsScale`.

[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), Metal, Dawn
chromium/7895 with `deps/dawn/metal-display-link.patch`, cloned store per boot.
Nothing in `sv` changed and nothing here is on the
cell-to-`sv` path. The ring's own round trip was not measured: nothing
it passes changed, the new look is made when a tick is told.

Every run is `apps/gpugradient` beside `apps/gpu`, 1,200 frames, in a
window of 1280 by 800 points behind the application in front
(`background=1`), since the Mac was a person's that day. Three builds,
booted turn and turn about:

- **before**: main at f3915bf, `vzrun` and the images. The surface is
  1280 by 800, the window's size in points, on 2560 by 1600 of the
  glass.
- **after**: this change. The surface is 2560 by 1600, a pixel of the
  cell's on a pixel of the glass.
- **after, in points**: this change's `vzrun` and `apps/gpu`, and a
  `gpugradient` that configures the surface at the size it is told
  divided by the scale, 1280 by 800, which is not in the tree: what a
  client does that wants a quarter of the pixels, and what separates
  the tick's change from the pixels'.

The sitting began on a Studio Display XDR, 5120 by 2880 at two pixels a
point and 120 Hz, the only display online, and went on on the MacBook's
own display, 3024 by 1964 at 120 Hz, the only one online, when the
person at the Mac disconnected the other in the middle of a round. The
Mac's load average was 1.9 to 5.8, other sessions' work. The time since
its keyboard or trackpad was last touched was read after every run, and
the runs it was touched in are named and not in the tables.

## The MacBook's display

Five rounds, the Mac untouched from twenty seconds before the first
through the last.

| | before | after | after, in points |
|---|---|---|---|
| frames a second | 120 / 119 / 120 / 120 / 119 | 119 / 119 / 120 / 120 / 120 | 119 / 120 / 120 / 120 / 120 |
| ticks without a frame, of 1,200 to 1,202 | 0 / 2 / 0 / 0 / 0 | 1 / 2 / 0 / 0 / 0 | 2 / 0 / 0 / 0 / 0 |
| frames Dawn refused, of 1,200 | 0 / 1 / 0 / 0 / 0 | 0 in each | 0 in each |
| ticks that said no drawable | not said | 0 in each | 0 in each |
| Dawn's present to the glass, the mean | 23.3 / 23.4 / 23.4 / 23.6 / 23.4 ms | 23.4 / 23.4 / 23.3 / 23.5 / 23.5 ms | 23.4 ms in each |
| the least and the most | 15.9 to 18.9 and 23.9 to 40.3 ms | 15.7 to 15.9 and 24.0 to 32.3 ms | 15.7 to 15.8 and 24.0 to 32.3 ms |

Nothing moved: the screen's rate, 0 to 2 ticks in 1,200 without a
frame, three refreshes to the glass, with the tick's flag and at four
times the pixels. One run of the five before the change drew a frame
that Dawn refused, with nothing done to the window.

## A window resized and minimized

The same three, four rounds each of two scripts that drive the window
through System Events, the Mac untouched but for the last run: a drag of
120 sizes without a pause, four sizes 0.7 s apart and a second drag; and
a size, the window minimized for two seconds and restored, and a size.

| | before | after |
|---|---|---|
| resized: frames Dawn refused | 0 / 0 / 1 / 0 | 0 / 0 / 0 / 0 |
| resized: ticks without a frame | 14 / 15 / 12 / 11 | 13 / 13 / 23 / 12 |
| resized: present to the glass, the mean | 23.5 / 23.7 / 24.0 / 24.1 ms | 23.5 / 24.1 / 24.0 / 24.0 ms |
| minimized: frames Dawn refused | 0 / 0 / 1 / 1 | 0 / 0 / 0 / 0 |
| minimized: ticks without a frame | 334 / 332 / 337 / 330 | 336 / 336 / 341 / 330 |
| minimized: present to the glass, the mean | 23.6 / 23.9 / 23.5 / 24.1 ms | 23.5 / 23.6 / 24.0 / 23.8 ms |

Of the ticks without a frame in a minimized run, 240 are the two
seconds. After the change no tick said "no drawable" in these eight
runs; in two earlier ones on the Studio display, with a size, a
minimize and a restore each, one and two did, and no frame was
refused, where the run before the change beside them had two refused.

## Drawables held back

To have ticks without a drawable at will, the thread that asks the
layer was made to sleep 40 ms before every fiftieth ask, in `vzrun`
before the change and after it, by a line that is not in the tree. The
tick is then said without one, at the second refresh after.

| | before | after |
|---|---|---|
| on the MacBook's display, the Mac in use: frames drawn of 1,200 asked for | 1,176, and 24 that Dawn refused | 1,200, and none refused |
| ticks that said no drawable, nothing drawn at them | not said | 24 |
| on the Studio display, a run each earlier in the sitting: frames drawn | 1,177, and 23 refused | 1,200, and none refused |
| ticks that said no drawable | not said | 24 |

When the display was disconnected, a run of each build was under way or
about to be: before the change 11 frames were refused in it, and after
it 18 ticks said no drawable and none was refused.

A client that draws only at a tick that says a drawable no longer has
the layer asked by a frame that finds none. So a tick told with none
asks (tools/vzrun/dawn.cc, `garden_gpu_drawable_ready`), and that was
tried with the layer made to answer two asks in a row with none, at
every fiftieth, by another such line, on the MacBook's display: 25
ticks said no drawable, each at the cost of three ticks without a
frame, and the 1,200 frames were drawn. The same
without the ask at such a tick: the cell configured the surface, drew
until the first pair of asks was answered with none, and waited for
good; `vzrun`'s clock ended the run at 120 s.

## The Studio display, and the layer's contents scale

On that display a frame is on the glass two refreshes after Dawn's
present, 15.6 ms, where the MacBook's takes three, and in a background
window every build loses ticks in stretches of a sitting, and none in
others: the builds are compared within a round. The first three
sittings had the layer's `contentsScale` at 1, where AppKit leaves it
for a layer a view makes itself; the Mac untouched in all the runs
here.

| Ticks without a frame, of 1,200 | before | after | after, in points |
|---|---|---|---|
| five and six rounds, load 3.6 to 4.7 | 5 / 22 / 3 / 3 / 5 | 46 / 1 / 43 / 54 / 13 / 2 | 0 / 1 / 6 / 4 / 6 / 12 |
| ten rounds, load 2.0 to 3.8 | | 13 / 0 / 94 / 97 / 92 / 89 / 80 / 74 / 104 / 88 | 41 / 40 / 28 / 36 / 34 / 38 / 52 / 29 / 0 / 33 |

At four times the pixels a run lost two to three times the ticks of one
in points beside it: in eight of the ten rounds, 110 to 113 frames a
second against 115 to 117, and 18.2 to 19.3 ms to the glass against
16.1 to 17.1. A drawable of 2560 by 1600 in a layer of 1280 by 800 points whose
contents scale is 1 is, to Core Animation, a picture of twice the
layer's size, scaled to half and drawn at two pixels a point: the same
pixels on the glass, by another way. With the contents scale set to the
window's, six rounds of three, the Mac untouched, load 1.9 to 4.1:

| Ticks without a frame, of 1,200 | after, contents scale 1 | after, contents scale 2 | after, in points, contents scale 2 |
|---|---|---|---|
| six rounds | 3 / 4 / 11 / 10 / 34 / 66 | 0 / 0 / 1 / 8 / 81 / 0 | 7 / 0 / 0 / 0 / 29 / 0 |
| present to the glass, the mean | 15.8 / 15.8 / 15.8 / 15.8 / 16.8 / 18.2 ms | 15.7 / 15.7 / 15.9 / 19.1 / 18.1 / 15.7 ms | 15.9 / 15.7 / 15.7 / 15.7 / 16.6 / 15.7 ms |

At scale 1 no run of the six was without a lost tick; at the window's
scale three lost none and one lost one, as in points. The fifth round
was a stretch in which all three lost ticks. Six rounds on a display
that has such stretches say no more than that, and `vzrun` sets the
scale because it is what the layer's contents are. Two more rounds with
it set, before the display was disconnected: 11 and 42 ticks lost
before the change, 48 and 104 after it, 43 and 44 in points. So on this
display four times the pixels still cost ticks in a bad stretch, and
what such a stretch is was not found.

## What is on the glass

Captures of `vzrun`'s window alone, on the Studio display, the contents
scale still 1, the PNG's bytes read as they are. The gradient's red
turns every 320 pixels of the surface across and its green every 200
down. In a window of 1280 by 800 points the capture is 2560 pixels
across: before the change the red turns every 618 to 662 of them and
the green every 400, a surface of 1280 by 800 on twice its pixels; after
it every 311 to 329 and every 200, a pixel of the surface on a pixel of
the capture; and after it in points as before it. In a window resized
to 1000 by 596 points, the same of the first two. With the contents
scale set, on the MacBook's display: every 312 to 328 and every 200,
and in the window resized every 320 and every 199 to 201.

## Not measured

- Whether every pixel of a capture is the surface's own: a gradient
  that changes by less than a level a pixel says the pitch and no
  more.
- The window in front, and fullscreen, where the surface is now 3024 by
  1898 and was 1512 by 949 when
  docs/measurements/m7-b1-surface-size.md measured one refresh to the
  glass: both take the keyboard from the person at the Mac.
- A drag by hand, which is what first showed the refused frames.
- A screen of one pixel a point, and a window moved between screens of
  two scales: the code says the size and the scale again, and no such
  screen was online.
- The tables' "after" was built before the ask at a tick told with
  none was added. It runs only at such a tick; the held-back run on the
  MacBook's display had it, and a run of the build as it is, at a load
  of 5.4: 119 frames a second, 9 ticks without a frame, 23.8 ms to the
  glass.
