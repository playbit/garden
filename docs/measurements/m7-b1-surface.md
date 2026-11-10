# 2026-11-10, M7 B1: the surface

docs/m7.md 6: with a window and `gpu=1`, a stream of the GPU ring is
given the window's WebGPU surface, a `CAMetalLayer` that Dawn owns, and
is told the screen's ticks when it asks. `apps/gpugradient` is a client
of the `gpu` cell that draws a frame at every tick, 1,200 of them, from
bytes recorded from Dawn's own wire client: 616 bytes a frame in one
`GPU_WIRE`, then a `GPU_VSYNC`, then the wait for the tick's answer.
Nothing in `sv` changed and nothing here is on the cell-to-`sv` path.
Apple M5 Max (Mac17,7), macOS 27.2, a screen at 120 Hz, the Garden
image (Linux 7.3.3) under Virtualization.framework, 4 KiB host pages, 4
CPUs, 2048 MiB, Dawn at chromium/7895 on Metal, the surface 1280x800,
`PresentMode::Fifo`, every boot on a clone of the store. A missed tick
is a tick the client was told of two or more after the one before. In
the first two sets a tick was a call of the display link, which skips
some; since the third it is a refresh of the screen by the link's own
times. Two runs with each count, one after the other, read the same
(183 and 196 against 192 and 209), so the sets compare.

`./run.sh incognito=1 display=1 gpu=0 _build/apps/gpu.bin
_build/apps/gpugradient.bin`, the window in front or behind
(`background=1`), which made no difference that the runs show:

| Runs | Frames a second | Ticks without a frame, of about 1,250 |
|---|---|---|
| five, early in the afternoon | 115 to 118 | 11 / 14 / 27 / 27 / 43 |
| seven, later, the Mac's load average 6 to 7 | 106 to 112 | 84 / 92 / 95 / 101 / 124 / 144 / 148 |
| twelve, later still, the load average 4 to 5, of about 1,400 | 97 to 106 | 159 to 284 |
| the independent review's, between the second and third sets | 119 | 5 of 1,205 |

No gap was longer than one tick in any run but one, which had one of
two. The Mac was shared with other sessions through all of it, so the
sets differ by what else ran and by nothing in the code: the bytes
drawn were the same, and in the third set the first commit's `vzrun`
and the last's, run in turn, read alike (159 and 184 against 191 and
284). The load average does not order the sets; what does was not
found.

What the time goes to, from two runs of the first set with `vzrun`
timing itself (the timing is not in the tree):

| | |
|---|---|
| a tick to the `GPU_VSYNC` put on the ring for it | 12 to 13 µs |
| a tick to the client's next `GPU_VSYNC` request, the frame's commands before it | 0.93 to 0.99 ms, the mean |
| frames whose commands took `vzrun` over 3 ms | 54 and 84 of 1,200, the longest 8.6 and 8.9 ms |
| the longest time between two ticks delivered to `vzrun` | 13 and 21 ms |

So a frame normally leaves 7 ms of its 8.3 to spare, and what misses a
tick is a frame whose commands take most of a period in Dawn, after
which the request for the next tick, queued behind them, is a tick
late. The timing was of a whole `GPU_WIRE` frame, so where in it Dawn
waits, taking the layer's drawable or presenting it, is not told apart. Two variations, two runs each, in the first set's conditions:

| Variation | Ticks without a frame |
|---|---|
| the tick asked for before the frame's commands | 22 / 36 |
| `PresentMode::Immediate`, which does not wait for the screen | 8 / 10 |

Asking first does not help: `vzrun` is still inside the commands when
the tick comes. Without the wait for the screen about a third of the
misses remain, which are the path from a tick to the client and back:
`vzrun`, the `gpu` cell and the client each sleep and are woken, four
wake-ups through the VM. The display link also skips: 13 and 21 ms
between two ticks is a tick or two not delivered, which the count does
not see.

Acceptance 7 of docs/m7.md asks for one tick in 300. This is one in 240
in the best run and one in 5 in the worst.

The wait is on the one thread that serves every stream. The review
measured what that costs another client, with a throwaway cell that
presents 600 frames as fast as it can beside `apps/gpuclient`: its
frames took 9.6 ms each, and `gpuclient`'s request and answer 28.5 ms
where they take 0.14 ms alone and 0.28 beside the gradient that waits
for ticks.

The self-test's job, `dawntest=surface`, without a VM: shader, render
pipeline and the configured surface in 3 ms with the system's shader
cache warm and 57 ms the first time; four frames drawn and presented in
26 to 27 ms; a row of a fifth read back, every pixel within 2 of 255 of
the shader's arithmetic, and a wrong expectation put in its place
failed the test.

The picture in the window was seen by a person, once: the gradient,
moving. No capture was taken, which the session that built it could
not do, and the self-test's readback is of a layer in no window.

Not measured: the time from a tick to the frame on the glass; a screen
at 60 Hz; an idle Mac.
