# 2026-11-10, vzrun's end of a run: the GPU ring's round trip with the end's flag looked at, and how long after a stream's end the guest's stop comes

docs/vzrun.md 8, "The run's end". Measured for the change that has
`vzrun`'s main thread wait for the ring's thread before it exits
(`gpuring_finish`). The ring's thread now looks at one more flag,
`ending`, each time it finds its queue empty, which is on the way of
every round trip of docs/measurements/m7-a1-gpu-ring.md.

[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), Dawn
chromium/7895, cloned store per boot. Mac load average 3.3–3.9. Nothing in `sv`
or in a cell changed, and nothing here is on the cell-to-`sv` path.

## The ring's round trip

`./run.sh incognito=1 gpu=0 _build/apps/gpuring.bin`, with the `vzrun`
of main and the change's booted turn and turn about, five rounds. A
round trip is a frame for a stream that is not open and `vzrun`'s answer
that it is not; 20,000 with both sides awake, 500 with a side asleep.

| | main | with the flag |
|---|---|---|
| both sides awake | 285 / 285 / 289 / 289 / 286 ns | 288 / 293 / 289 / 296 / 287 ns |
| back to back, spinning before a sleep | 305 / 327 / 326 / 305 / 314 ns | 317 / 310 / 324 / 328 / 303 ns |
| `vzrun` asleep, the cell spinning | 37.1 / 63.6 / 67.3 / 36.8 / 36.2 µs | 35.8 / 36.5 / 64.1 / 37.4 / 37.4 µs |
| both sides asleep, a knock each way | 62.8 / 63.3 / 66.4 / 87.1 / 72.2 µs | 35.9 / 77.2 / 63.5 / 67.7 / 73.2 µs |

The flag costs nothing that these runs show: the two columns overlap in
every row. The rows with a side asleep are of two kinds from boot to
boot, about 36 and about 65 µs, in both columns.

## From a stream's end to the guest's stop

`./run.sh incognito=1 display=1 gpu=0 _build/apps/gpu.bin
_build/apps/gpugradient.bin`, with times printed where the ring's thread
ends the stream that has the surface and where the guest's stop reaches
the main thread, prints that are not in the tree: 118, 121, 126 and
163 ms in four runs. That is the time the ring's thread had, before the
change, to say its last lines.

With the stream's close held back on the ring's thread, by a switch that
is not in the tree, a run each:

| The close held back by | Before the change | With it |
|---|---|---|
| 110 ms | both lines printed, the stop 8 ms after the stream's end | not run |
| 300 ms | neither line | both lines |
| 700 ms | not run | both lines |
| 1.5 s | not run | the surface's line, and `vzrun`'s that the ring's thread did not end in a second |

## Not measured

- How often the lines were lost before the change with nothing held
  back: one loss was seen in about sixty runs, and whether it was this
  or the line's other gap, a stream none of whose frames was shown, is
  not known.
- The wait itself in a run that ends as usual. The streams' closes
  have been served by then, and the ring's thread sleeps on its pipes:
  the main thread wakes it with a byte and waits until it has ended its
  serving.
