# 2026-11-10, M7 B1, the display link's drawables: frames a second on the surface, and what a presenting client costs another

docs/m7.md 6: the surface's layer has a `CAMetalDisplayLink` that hands
`vzrun` a drawable at every refresh, and Dawn, patched
(deps/dawn/metal-display-link.patch), makes the surface's texture from
the drawable it is given where it asked the layer for the next one and
waited. docs/measurements/m7-b1-surface.md is the same cell on Dawn's
own way, and has the method.

[Nested KVM on the M5 Max](README.md#november-2026-mac-setups). The screen was
an external one, a Studio Display
XDR at 120 Hz, the Mac's main and only display online when that was
looked at, at the end of the sitting: not the MacBook's built-in panel,
on which nothing here was run. Dawn at chromium/7895 with
the patch, on Metal; the surface 1280x800, `PresentMode::Fifo`; every
boot on a clone of the store, the window behind (`background=1`); the
Mac's load average 3 to 4, shared with other sessions. Nothing in `sv`
changed and nothing here is on the cell-to-`sv` path.

## Frames a second

`./run.sh incognito=1 display=1 background=1 gpu=0 _build/apps/gpu.bin
_build/apps/gpugradient.bin`: 1,200 frames, one after each tick the
cell asks for. A tick without a frame is a refresh of the screen the
cell was told of two or more after the one before. "Drawn" is `vzrun`'s
count of frames whose texture was made of a drawable: a frame asked for
with none there is refused by Dawn and reaches no screen, which the
cell's count of ticks does not see.

The two builds were booted turn and turn about in one sitting, the
display link's first, then Dawn's own way three times, then the display
link's again; the last three runs of the second row were an hour later,
on main as of the L1 merge, at a load average of 4.

| Build | Frames a second | Ticks without a frame, of about 1,200 | Frames drawn of 1,200 |
|---|---|---|---|
| Dawn's own way | 102 / 103 / 117 | 187 / 199 / 22 | every one, when its turn came |
| the display link's drawables, with engine's patch whole, seven runs | 119 to 120 | 0 / 1 / 2 / 3 / 3 / 5 / 6 | 1,200 in six, 1,199 in one |
| the same without the patch's hold on submits, as built, nine runs later | 119 | 0 / 0 / 1 / 1 / 1 / 1 / 1 / 2 / 2 | 1,200 in each |

Acceptance 7 of docs/m7.md asks for one tick in 300, four in 1,200: met
in every run of what is built, and in five of seven with engine's patch
whole, one in 200 in the worst of those. What is left is
the path from a tick to the client and back, four wake-ups through the
VM, which docs/measurements/m7-b1-surface.md found to be a third of the
misses on Dawn's own way.

## Two arrangements of the two display links that were not kept

Both hand drawables over as above and differ in which link says a tick.

| Arrangement | What it gave |
|---|---|
| each link says a tick when the other has not called since its own last call | 121 to 137 "frames a second" by the cell's clock and up to 469 ticks counted too many in 1,200 frames: the two call in either order within a refresh, and both said the same one |
| the window's link alone says ticks | 0 to 2 ticks without a frame by the cell's count, and 2, 15 and 138 frames of 1,200 asked for before their refresh's drawable had come, refused |

What is built says a refresh's tick from the layer's link's call, after
the drawable is there.

## A client that presents, beside another

A throwaway cell, not in the tree, sends 600 frames as fast as it can
and asks for one tick at the end, beside `apps/gpuclient`, whose 200
requests one at a time are the measure.

| | `gpuclient`'s request and answer |
|---|---|
| alone, in a window, with engine's patch whole | 113 µs |
| beside the cell that presents flat out, the same build | 109 µs |
| alone, as built, two runs at a load average of 10 | 175 / 188 µs |
| beside the cell that presents flat out, as built, the same sitting | 154 / 224 µs |
| beside it on Dawn's own way (docs/measurements/m7-b1-surface.md, the review's run) | 28.5 ms |

The presenting cell had sent its 600 frames in 10 to 17 ms; one was
drawn and 599 found no drawable. Beside it and alone read alike in each
sitting, and the two sittings differ by the Mac's load, which was not
looked at in the first.

## Not measured

The time from a tick to the frame on the glass, which the link's
latency of two frames sets; the MacBook's built-in display; a screen at
60 Hz; an idle Mac. The runs of docs/measurements/m7-b1-surface.md were
earlier the same day on the same Mac, and which display they were on
was not looked at then.
