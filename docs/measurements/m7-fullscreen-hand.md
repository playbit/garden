# 2026-11-14, M7, fullscreen at the screen's pixels: ticks without a frame, with nobody at the Mac and with a hand at it

docs/m7.md 6 and 9 (B1's open items): acceptance 7, a frame at every
tick but one in 300, for a fullscreen window whose surface is the
screen's size in pixels, which a client is told since the surface
follows the window and which docs/measurements/m7-b1-surface-size.md
did not measure (it measured fullscreen with the surface at the
screen's size in points); and what a hand at the Mac does to such a
run. Measured on main at ec5ffdb, after B4 (rsms/garden#190) and the
restart of a run that made the GPU ring (rsms/garden#195). This entry
changes nothing.

The usual machine, macOS 27.2, and the MacBook's built-in display,
3024x1964 at 120 Hz, the only display online (`system_profiler
SPDisplaysDataType` before the sitting); Dawn at chromium/7895, package
3 (`deps/dawn/package`), on Metal; every boot on a clone of the store;
the Mac's load average 1.6 to 3.0 at the sitting's end. Nothing in `sv`
changed and nothing here is on the cell-to-`sv` path.

`./run.sh incognito=1 display=1 gpu=0 _build/apps/gpu.bin
_build/tests/gpugradient.g.bin`, and the same with `fullscreen=1`: 1,200
frames, one at each tick that says a drawable, the window in front.
Fullscreen the surface is 3024 by 1898 pixels, in a window 2560 by 1600.
"Ticks without a frame" is the cell's count; "the glass" is `vzrun`'s
line, a drawable's `presentedTime` from Dawn's present
(docs/measurements/m7-glass-count.md). The keyboard and trackpad's idle
time (`HIDIdleTime`) was read before and after every run.

## Nobody at the Mac

Seven rounds of a run in a window and then one fullscreen, turn and
turn about:

| | Frames a second | Ticks without a frame, of 1,200 to 1,210 | Dawn's present to the glass, the mean | The least and the most |
|---|---|---|---|---|
| in a window | 119 to 120 | 0 / 2 / 2 / 8 / 0 / 0 / 0 | 23.5 to 23.9 ms | 15.2 to 21.9 and 24.0 to 39.0 ms |
| fullscreen | 118 to 119 | 3 / 8 / 10 / left out / 7 / 3 / 4 | 7.0 to 7.7 ms | 3.4 to 6.9 and 15.7 to 24.1 ms |

The fourth round's fullscreen run is left out: 21 s into it another
program on the Mac took the front, covering the window, which slept and
woke as it should, with 2,544 ticks without a frame. The power log has
that input as an event a process posted (`nxevent`), not as the
keyboard or the trackpad. Four more fullscreen runs, back to back in
another sitting a quarter of an hour later: 5 / 3 / 8 / 1 ticks without
a frame, 6.9 to 7.0 ms to the glass.

So fullscreen, with the surface at the screen's pixels, 1 to 10 ticks
of 1,200 have no frame over ten runs, and acceptance 7, at most 4, is
met in five of them. In a window 0 to 8, met in six runs of seven. That
is no worse than fullscreen at the screen's size in points was (2 to 23
in six runs, docs/measurements/m7-b1-surface-size.md); fewer, but that
entry is of days ago and not turn and turn about with this one, so it
does not say that the pixels are better. A frame fullscreen is on the
glass one refresh after Dawn's present, as it was.

## A hand at the Mac

Four fullscreen runs back to back with Rasmus at the Mac, asked to do
one thing a run: move the pointer about, hold it at the top edge, type,
and swipe to another Space and back. What reached the guest mixed them:
pointer moves in all four, scrolls in runs 1, 2 and 4, keys in runs 3
and 4, a button held in runs 2 and 4. So these runs say what a hand
does, and not which of these things does it.

| Run | Frames a second | Ticks without a frame | The longest gap, in ticks | The window covered | `vzrun`'s pointer reports | Dawn's present to the glass, the mean (the least and the most) |
|---|---|---|---|---|---|---|
| 1 | 110 | 98 of 1,298 | 29 | once | 400 | 12.6 ms (5.7 to 32.6) |
| 2 | 112 | 84 of 1,284 | 34 | once | 374 | 11.4 ms (3.6 to 32.5) |
| 3 | 113 | 74 of 1,274 | 5 | once | 285 | 11.6 ms (4.8 to 56.4) |
| 4 | 111 | 88 of 1,288 | 26 | once | 239 | 10.3 ms (5.5 to 32.4) |

With a hand at the Mac one tick in 13 to 17 has no frame, against at
most one in 120 with nobody there, and a frame reaches the glass 10 to
13 ms after Dawn's present on average, against 7: many frames take two
refreshes where they took one. Each run had its window covered once,
briefly (the cell said that the display slept and that it woke), but
the ticks are not lost there alone: run 3's longest gap is 5 ticks, and
its 74 are spread over 45 gaps. A guess, not shown: while the pointer
moves or the menu bar is over it, the window server composites the
fullscreen window where it otherwise hands its drawable to the display
as it is. B1's three runs of 2026-11-10 with a hand at the Mac, 121 to
768 ticks without a frame, were of a surface at the screen's size in
points (docs/measurements/m7-b1-fullscreen.md).

Not measured: which of the hand's actions costs the frames. Posting
each action from a shell while nobody was at the Mac was tried and gave
nothing: the screen was locked by then, and a locked screen gives a
window neither fullscreen nor a drawable (`vzrun: fullscreen=1: the
window could not be made fullscreen, asked five times`). Nor the
external display, a window moved between screens of two scales, or a
resize dragged by hand.
