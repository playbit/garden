# 2026-11-14, M7, what a fullscreen window's lost ticks are: macOS drawing over it, the run's first frames and a lone late frame

docs/m7.md 6 and 9 (B1's open items): which of a hand's actions costs
a fullscreen window its ticks, and whether the ticks lost with nobody
at the Mac can be had back. docs/measurements/m7-fullscreen-hand.md
measured how many were lost, and not why. This entry changes nothing.

The usual machine, macOS 27.2, the MacBook's built-in display at
120 Hz the only one, on main at ec5ffdb with a trace in `vzrun` that
is not committed. The trace has a time for each refresh the window's
display link counts, each drawable asked of the layer and each handed
over, each tick asked for and told on the GPU ring, each present, each
frame's time on the glass (`presentedTime`), each pointer, scroll and
key event and each hide of the Mac's pointer. Each run is
`./run.sh incognito=1 display=1 fullscreen=1 gpu=0 _build/apps/gpu.bin
_build/tests/gpugradient.g.bin`, 1,200 frames, the surface 3024 by
1898 pixels, with Rasmus at the Mac doing one thing a run or nothing.
A lost tick is one the cell's count skips. Counted from the glass, the
refreshes whose picture was not new agree with it to within 3 a run.

## Two paths to the glass

Fullscreen, the window server gives the drawable to the display as it
is: a frame is on the glass one refresh after Dawn's present, 7 ms.
While macOS draws anything over the window, it composites the window
as it does any other: 23 to 24 ms, nearly three refreshes. On either
path a run that stays there loses no tick. Run B was on the composited
path for its last 6 s and lost none in them.

Ticks are lost when the path changes. On the first frames of the
composited path the window server holds each drawable until its frame
is on the glass, three refreshes. The layer has two drawables, so a
frame goes to the glass only every third refresh, and two ticks of
three are lost. Run B changed path at 3.7 s and again at 4.3 s and
lost 28 ticks to the two changes. After the first, frames went every
third refresh for 150 ms and then every refresh at the same 23 ms. In
run F1 frames went every third refresh for 2 s, and 161 ticks were
lost.

## By what the hand did

| Run | What the hand did | Lost in the first 0.5 s | Lost after it | Frames three refreshes to the glass | To the glass, mean after 0.5 s |
|---|---|---|---|---|---|
| A | moved the pointer about the middle the whole run, 1,234 reports | 2 | 0 | 0 | 6.9 ms |
| E | typed and scrolled the whole run, 87 keys and 1,114 scrolls | 3 | 2 | 0 | 6.9 ms |
| B | took the pointer to the top edge at 3.7 s, the menu bar came down, held it there | 4 | 29 | 757 | 17.6 ms |
| D | the same with the menu bar hidden, by a build that asks for `hideMenuBar` in fullscreen | 5 | 0 | 0 | 6.9 ms |
| G2 | took the pointer to the top edge to show the menu | 2 | 37 | 84 | 8.0 ms |
| 1 to 3 | moved the pointer anywhere, the top edge too | 2 to 4 | 100 to 187 | 277 to 630 | 12.1 to 16.2 ms |

Moving the pointer, typing and scrolling cost no ticks. The pointer at
the top edge costs them because the menu bar comes down over the
window, and with the menu bar hidden the pointer at the edge costs
none. In run B the menu bar showed only in part, a fault of macOS's,
until Rasmus moved the pointer away from the edge and back. In run F1
nobody touched the Mac and Rasmus saw something come over the
gradient. By Rasmus's account any of macOS's own chrome
does the same: a HUD, the application switcher, a notification.

## With nobody at the Mac

| Run | The Mac's pointer | Lost in the first 0.5 s | Lost after it | Frames three refreshes to the glass |
|---|---|---|---|---|
| C | showing over the view | 3 | 9 | 4 |
| F2 | showing over the view | 2 | 8 | 3 |
| F4 | showing over the view | 2 | 0 | 0 |
| F6 | showing over the view | 3 | 0 | 0 |
| G6 | showing over the view | 3 | 0 | 0 |
| D | in the strip beside the camera, outside the view | 5 | 0 | 0 |
| F3 | hidden | 2 | 0 | 0 |
| F5 | hidden | 3 | 0 | 0 |
| G7 | hidden | 2 | 0 | 0 |
| F1 | hidden, something over the window from 0.5 to 2.5 s | 2 | 161 | 79 |

`vzrun` hides the Mac's pointer over the view once a pointer event
comes from inside it. A stream that takes the surface while the pointer
stands over the view leaves it showing until it moves (EventView's
`pointerHidden`). Run E's pointer showed too. The runs marked hidden
were of a build that hides it when the surface is taken.

Every run lost 2 to 5 ticks in its first 0.5 s, its first eight
frames. The first three have no time on the glass, as the first frames
after a pause have none (docs/measurements/m7-glass-count.md), and the
fourth takes two refreshes. That is the window server bringing the
layer to the glass. Acceptance 7 allows 4 in 1,200, so the start takes
half of that or more. Run D lost 5 there and none after.

After the first 0.5 s, a tick lost with nobody at the Mac is one frame
that the window server composited. In run C frame 270 was on the glass
7.2 ms after its present, frame 271 23.8 ms and frame 272 7.0 ms. Frame
271 was told and presented on time, 0.6 ms after its tick, and the
frame before it stayed on the glass two refreshes more, so two ticks
were lost. That came in 3 of 6 runs with the pointer showing over the
view, 8 or 9 ticks in two of them, and in none of 4 with it hidden or
outside the view. That is too few runs to say that the pointer does
it.

So acceptance 7 is met fullscreen while nothing is drawn over the
window, but for the start. Over all 1,200 frames it was met in 6 of
these 9 untouched runs without F1. After the first 0.5 s, 7 of the 9
lost none.

Not measured: whether three drawables shorten a change of path. They
did not keep the fast path's one refresh in a steady run
(docs/measurements/m7-b1-fullscreen.md). Also not measured: runs
enough to tell the pointer showing from the pointer hidden, and how
many ticks a HUD or the application switcher costs.
