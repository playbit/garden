# 1,000 rectangles, 1280 × 800

At 2560 × 1600 pixels and 120 Hz on the M5 Max, the smooth shader took 0.326
ms for the compositor turn and 0.739 ms from tick to present for square boxes,
medians of 12 runs. In an earlier run without a window the draw took 0.52 ms
on a quiet Mac (0.24–0.55, eight boots) and 0.35 ms beside four busy loops
(0.32–0.37, six). Idle time between frames affects the next draw, so compare
timings under load within the same sitting. A frame with the memory Display's
read back is 3.6 ms on the quiet Mac. A frame is 128,640 bytes of the GPU ring
and a rect's put 208 of the scene ring. In a browser tab, 3.0 ms from tick to
present. 100 shadows, boxes seen through a blur, cost the compositor what 100
rects do (234 and 288 µs in one sitting), and the GPU about a millisecond more
for round corners over a display's worth of pixels (5.0 ms with the read back
where the rects take 4.0 and square shadows 3.2). A group at an opacity over
draws that overlap is one picture, which costs the compositor a pass, 0.14 to
0.19 ms of its draw, and a group's rounded clip nothing that shows (the least
composite of a boot, under another's load). The turn budget is 4 ms.

The [scene connection control](../scene-compatibility.md#cost-of-admission)
measured 4.748 → 4.447 ms for the original and collection hosts on
the M5 Max. Under concurrent builds both medians exceeded 4 ms and
the ranges overlap.

The isolated ink experiment measured 2.253 → 2.179 ms including readback
on a 1280 × 800 memory display. The ranges overlap.

On the M5 Max memory Display, seven of nine boot means missed 4 ms
under heavy load. The repeat medians for implicit zero, direct and
dense were 1.844, 1.950 and 2.127 ms. The ranking reversed.

In the scene and kit startup comparison the mean composite was
1.938 → 2.119 ms over 20 frames each on the memory Display.

- [Dec 19, scene and kit initialization](../scene-startup.md#capacity-and-frame-cost)
- [Dec 19, retained payloads by live count](../scene-dense.md)
- [Dec 18, retained payloads and both frames](../scene-payload.md)
- [Dec 18, state record control](../scene-ink.md#submission-and-frames)
- [Dec 17, smooth corners on Mac](../mac-smooth-corners.md)
- [Dec 17, direct P3](../mac-direct-p3.md)
- [Dec 11, device pixels on the M1](../ui-text-pixels.md)
- [Dec 10, a quiet Mac and a window](../ui-baseline-quiet.md)
- [Dec 8, scopes](../ui-scopes.md)
- [Dec 7, menus](../ui-menus.md)
- [Dec 7, states](../ui-states.md)
- [Dec 6, motion](../ui-motion.md)
- [Dec 6, the split](../ui-split.md)
- [Dec 6, float records](../ui-floats.md)
- [Dec 6, baselines](../ui-baseline.md)
