# 2026-11-10, M7 B1, the surface's size follows the window: what a resize costs a client, and the ring's round trip with one more flag

docs/m7.md 6, "The surface is the window's size". Measured for the
change that adds `GPU_SURFACE` to the ring (cell/gpu.h, version 5): when
the window's size changes, `vzrun` tells the stream that has the surface,
and the client configures the surface anew. The ring's thread looks at
one more flag each time it finds its queue empty, which every round trip
of docs/measurements/gpu-ring-end.md passes.

The usual machine, macOS 27.2, the MacBook's built-in display at 120 Hz,
the only display online; Dawn at chromium/7895 with
deps/dawn/metal-display-link.patch, on Metal; every boot on a clone of
the store; the Mac's load average 1.5 to 2.9. Nothing in `sv` changed
and nothing here is on the cell-to-`sv` path.

## The ring's round trip

`./run.sh incognito=1 gpu=0 _build/apps/gpuring.bin`, with the `vzrun`
and the cell's image of the commit before the change and of the change,
booted turn and turn about, five rounds; 20,000 round trips with both
sides awake, 500 with a side asleep.

| | before | with `GPU_SURFACE` |
|---|---|---|
| both sides awake | 276 / 277 / 275 / 273 / 274 ns | 273 / 276 / 278 / 275 / 273 ns |
| back to back, spinning before a sleep | 313 / 309 / 307 / 307 / 316 ns | 309 / 315 / 285 / 309 / 316 ns |
| `vzrun` asleep, the cell spinning | 36.8 / 36.7 / 37.3 / 37.4 / 37.0 µs | 36.6 / 36.5 / 72.6 / 37.7 / 71.9 µs |
| both sides asleep, a knock each way | 36.7 / 36.8 / 67.6 / 63.7 / 37.4 µs | 70.9 / 47.1 / 71.1 / 37.3 / 71.6 µs |

The flag costs nothing that shows with both sides awake. The rows with
a side asleep are of two kinds from boot to boot, about 37 and about
70 µs, as they were in docs/measurements/gpu-ring-end.md with neither
flag; five boots do not say whether the slower kind is more frequent
with the change.

## A resize, as the client meets it

`./run.sh incognito=1 display=1 background=1 gpu=0 _build/apps/gpu.bin
_build/apps/gpugradient.bin`: 1,200 frames, one after each tick, the
window behind another application's. The window's size was changed from
inside `vzrun`, by timers and from the display link's tick, and the
drawables that reached their presented handlers were counted by their
size and by whether they were shown; none of that is in the tree. A drag
is three seconds of sizes, the window narrower and then wider again by 3
points a tick, that ends at 1100x700.

| What was done to the window | Sizes said to the cell | Frames drawn of 1,200 | Ticks without a frame | Presented and not shown | Drawables shown, by size |
|---|---|---|---|---|---|
| nothing | 0 | 1,200 | 0 | 3 | 1280x800 1,196 |
| set to 1000x600, 1400x900, 640x400 and 1280x800, two seconds apart | 4 | 1,200 | 4 | 10 | 1280x800 455, 1000x600 253, 1400x900 244, 640x400 237 |
| set to 1000x600 as the stream takes the surface | 1 | 1,200 | 1 | 5 | 1280x800 8, 1000x600 1,185 |
| a drag, a size at every tick | 1 | 1,200 | 1 | 4 | 1280x800 729, 1100x700 465 |
| a drag, a size at every second tick | 1 | 1,200 | 3 | 4 | 1280x800 728, 1100x700 467 |
| a drag, a size at every fourth tick | 1 | 1,200 | 1 | 4 | 1280x800 728, 1100x700 466 |

A size said costs the client one tick, the one it waits after its
configure, and two frames or so that Dawn had presented and that are not
shown: 10 not shown across four sizes against 3 with none. So the size
is said once it has stayed for a tenth of a second
(`SurfaceView.settle`), and a window that is dragged without a pause
of that length is told its last size once: while it moves, the client
goes on drawing at the size it has, every frame is shown, scaled to the
window by the layer, and the drag costs what one size does. From Dawn's
present to the glass was 23.0 to 23.2 ms in these runs, as in a window
that is not resized.

A size that changes more slowly than that is said each time. The
independent review ran this form with a size at every thirteenth tick,
108 ms apart, for three seconds: 26 sizes said, 26 ticks without a
frame, 55 frames presented and not shown.

The change's first form said each size as it came, and these are the
review's runs of it, in its own sittings, with drags as in the table:
with a size at every tick the cell drew no frame for the three seconds,
since it waited a tick after each configure and each tick brought a
size; at every second tick, 181 ticks without a frame and 184 frames
presented and not shown, about as many as were drawn in the drag; at
every fourth, 90 and 183, about two of every three drawn in the drag.

## Fullscreen, the surface at the screen's size

The next day, macOS 27.2 still, the built-in display the only one
online, the Mac's load average 3.0 to 3.5, its keyboard and trackpad
idle through the sitting, read after every run. `./run.sh incognito=1
display=1 gpu=0 _build/apps/gpu.bin _build/apps/gpugradient.bin` in a
window and with `fullscreen=1`, turn and turn about, six rounds, the
window in front in both. Fullscreen the cell is answered a surface of
1512x949 when it opens its stream, the window being fullscreen before
the VM starts, and is told no size after.

| | The surface | Frames a second | Ticks without a frame, of 1,200 to 1,223 | Frames drawn of 1,200 | Dawn's present to the glass, the mean | The least and the most |
|---|---|---|---|---|---|---|
| in a window | 1280x800 | 119 to 120 | 2 / 1 / 1 / 0 / 0 / 1 | 1,200 | 23.3 / 20.6 / 23.2 / 23.4 / 22.3 / 22.6 ms | 9.8 to 17.7 and 23.8 to 30.9 ms |
| fullscreen | 1512x949 | 117 to 119 | 6 / 2 / 2 / 18 / 8 / 23 | 1,200 | 6.9 / 7.0 / 6.9 / 7.1 / 7.1 / 7.1 ms | 4.5 to 6.2 and 17.2 to 30.3 ms |

One refresh to the glass, as with the surface of 1280 by 800 scaled to
the screen, which docs/measurements/m7-b1-fullscreen.md measured at 7.0
to 7.2 ms with 4 to 29 ticks without a frame in twelve runs. The ticks
without a frame are 2 to 23 here, 4 or fewer in two runs of six: six
runs do not say whether the surface's size moved them.

What is on the glass was looked at in captures of `vzrun`'s window
alone. Fullscreen the window is 3024 by 1898 pixels and the gradient
fills it, its bands 640 points apart across and 400 down, which is the
shader's own pitch in the surface's pixels: a surface of 1512 by 949
and not one of 1280 by 800 scaled, whose bands would be 756 apart. In a
window set to 1000x600 by a timer, captured a fifth of a second and four
seconds after, the same pitch.

## Not measured

- A window dragged by hand, in front: how often a hand's drag pauses
  for a tenth of a second, and so how many sizes it is told.
- The change to fullscreen while a stream draws, which now also tells
  the stream a size.
- How long the window shows frames of the old size, scaled, after a
  resize: a tenth of a second and the client's tick, by the code.
