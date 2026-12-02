# 2026-11-15, M7, acceptance 7 in a fullscreen window: the start left out, the Mac's pointer hidden at the take, no menu bar

docs/m7.md 8, acceptance 7, as it reads since this change: a frame at
every tick but one in 300 once the first half second has gone by.
docs/measurements/m7-fullscreen-chrome.md found that a run's first eight
frames lose 2 to 5 ticks while the window server brings the layer to the
glass, that lone frames were composited when the Mac's pointer showed
over the view, and that the menu bar coming down over the window costs
tens of ticks. This entry measures a build with the three answers to
those findings: `tests.gpugradient` drawing 60 frames, half a second at
120 Hz, before the 1,200 it counts, the Mac's pointer hidden when a
stream takes the surface ([PR 201](https://playbit.garden/historical/pr201.md) at 6ef2180), and no menu bar
or Dock over a fullscreen window ([PR 204](https://playbit.garden/historical/pr204.md)).

[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), main at b84ad30
with all three changes. Only the built-in 120 Hz display was connected.
Every run is `./run.sh incognito=1 display=1 fullscreen=1 gpu=0
_build/apps/gpu.bin _build/tests/gpugradient.g.bin`, the surface 3024
by 1898 pixels. The Mac's load average was 3.4 to 3.8 from other
sessions. Nothing in `sv` changed and nothing here is on the
cell-to-`sv` path.

## Nobody at the Mac

Eight runs back to back. Rasmus had put the pointer in the middle of
the screen and touched nothing. No run had a report of the pointer,
the keyboard and trackpad's idle time grew through each, and each hid
the Mac's pointer once, at the take.

| Run | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 |
|---|---|---|---|---|---|---|---|---|
| Ticks without a frame, of 1,200 counted | 0 | 0 | 0 | 1 | 6 | 6 | 0 | 3 |
| Frames a second | 120 | 120 | 120 | 119 | 119 | 119 | 120 | 119 |
| Dawn's present to the glass, the mean | 6.8 ms | 6.8 | 6.7 | 6.7 | 6.6 | 6.6 | 6.7 | 6.7 |

Acceptance 7, at most 4, is met in 6 of the 8. No frame of any run was
composited. The slowest frame to the glass took 14.5 to 15.7 ms, two
refreshes, where a composited one takes 23. Every gap is of one tick:
each lost tick is a frame that reached the glass a refresh late. The
two runs that missed lost 6 each, spread through the run.

## A hand at the Mac

Each run had Rasmus doing one thing with the pointer. H4 and H5 were
of the same build with the trace of
docs/measurements/m7-fullscreen-chrome.md, and H5 with a spike that
kept the Mac's pointer hidden in the strip beside the camera as well.

| Run | What the hand did | Ticks without a frame |
|---|---|---|
| H1 | took the pointer to the top edge, crossing the window's top edge about five times on the way by its hides, then held it there | 82 |
| H2 | moved the pointer left and right inside the strip beside the camera | 4 |
| H3 | crossed slowly between the gradient and the strip, four or five times by its hides | 6 |
| H4 | crossed between them about every 0.6 s, 11 times into the strip and 10 back | 267 |
| H5 | the same with the Mac's pointer kept hidden in the strip, 25 times each way | 490 |

Nothing showed over the gradient in H1: neither the menu bar nor the
window's title bar. What costs ticks with the menu bar gone is the
pointer crossing between the view and the strip. In H4, 259 of the 267
came within 300 ms after a crossing: 62 in the first 100 ms, 119 in
the next and 78 in the third, about 13 a crossing. Between crossings,
inside the view or in the strip, a run lost hardly any. The Mac's
pointer shows in the strip and hides in the view, but that is not the
cause. H5 kept it hidden throughout and lost about 10 a crossing, 467
of the 490 within 200 ms after one. Rasmus saw the gradient slow at
each crossing in both. `vzrun` does nothing at a crossing in H5. What
the window server does there is not known.

H1 and H3 had no trace, so their crossings are counted from the Mac's
pointer's hides, 3 in each: the take and two returns into the view. So
the pointer came back twice and left the view twice, or three times in
H1, which ended at the top edge. H1's 82 are then about 16 a crossing,
and H3's 6, slow crossings, 1.2 to 1.5 each. So a
crossing costs 1 to 16 ticks, and 10 to 13 when the pointer crosses
every 0.6 s.

## What to take from it

A fullscreen window meets acceptance 7 in 6 runs of 8 with nobody at
the Mac. Its misses are frames a refresh late, 1 to 6 of 1,200, of
which the run cannot know the cause. With a hand, the one cost left is
the pointer crossing at the top, between the window and the strip
beside the camera, which only a window that also covers the strip
would avoid.

Not measured: whether the frames a refresh late come from the load of
other sessions on the Mac, the external display, and what the window
server does when the pointer crosses into the strip.
