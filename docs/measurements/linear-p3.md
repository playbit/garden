# 2026-11-25, M7 Stage B, linear Display P3 scene records and presentation

Apple M5 Max (Mac17,7), macOS 27.2, Studio Display XDR at 120 Hz.
The Mac page size was 16 KiB. The Garden image ran Linux 7.3.3 with
4 KiB pages, four vCPUs, 2,048 MiB and nesting disabled. The baseline
was 7ae03e65. Both builds used the pinned Dawn and disposable stores.

`scenebench` ran in a foreground 1280 × 800 point window, with a
2560 × 1600 pixel surface. Each of three rounds ran the original build
then the linear P3 build, with 20 frames of 1,000 rects per boot.
The Mac was shared. The last two rounds started after the build and
capture work finished.

| Quantity | Original | Linear P3 |
|---|---:|---:|
| Compositor turn for 1,000 rects, mean µs per boot | 303, 394, 233 | 1,134, 204, 292 |
| Slowest of those 20 turns, µs per boot | 383, 1,153, 303 | 10,237, 298, 431 |
| Warm scene ring put including construction, ns per node | 24, 36, 38 | 29, 37, 37 |
| Warm scene ring delete, ns per node | 16, 15, 15 | 12, 13, 14 |

The scene put includes generating the benchmark's opaque colors, now
packed as binary16. A rect record occupies 144 bytes including alignment,
up from 128. The quad sent to the GPU still takes 64 bytes. All three
mean compositor turns were below 4 ms. The slowest turn in the first
linear P3 run exceeded that budget.

The runner reports tick-to-present and ring traffic over the whole
101-frame benchmark, including the image upload. The three linear P3
runs averaged 922, 751 and 897 µs among frames presented within a
refresh, with 13, 0 and 1 later frames. Mean bytes per frame were
86,087, 86,174 and 86,087. These aggregates include all five scenes.

`gpugradient` drew 60 warm-up frames followed by 1,200 counted frames.
The table gives screen ticks without a frame in each paired run.

| Surface | Original | Linear P3 |
|---|---:|---:|
| Window, 2560 × 1600, first round | 98 | 236 |
| Window, 2560 × 1600, repeat | 34 | 18 |
| Fullscreen, 5120 × 2880 | 1,507 | 20 |

The linear P3 repeat and fullscreen runs both reached 118 frames/s.
Every run exceeded the M7 cadence allowance of four missed ticks per
1,200 frames. The budget stays at one per 300.

One `tests/hello` boot per build measured the underlying syscall ring.
The synchronous round trip took 67,090 ns before and 42,224 ns after.
Batched NOPs took 53 ns before and 130 ns after. Other work was active
during these boots.

### PR verification on the shared Mac

The rebased build ran in the same 1280 × 800 point window on the
Studio Display XDR. A measurement build of the runner printed its
existing tick-to-present time and GPU ring byte count at each present,
so the 1,000-rect scene could be measured separately.

| 1,000 rects | Mean | Range |
|---|---:|---:|
| Compositor turn, all 20 frames | 948 µs | 221–4,530 µs |
| Tick to present, all 20 frames | 3,760 µs | 1,168–26,318 µs |
| Tick to present, frames 2–20 | 2,573 µs | 1,168–9,532 µs |

Each of the 20 frames used 64,640 bytes on the GPU ring.
The client's present to the frame message averaged 9.769 ms
(6.860–25.974 ms). On inputbench's 12-rect scene the client read
61 input messages a mean of 418 µs after the input record.
The first present came 529 ms after the compositor started. In a
separate stock `tests/inputbench` boot the first present came at 181 ms.
Across 122 input records, input to its frame's present averaged 1.60 ms
(0.33–14.24 ms). Dawn's present to the glass averaged 14.8 ms for the
142 timed frames. Together the means give about 16.4 ms, compared with
47–50 ms for the [historical software run](m7-b3-numbers.md#testsinputbench-input)
on a different display. The client's click-to-frame message averaged
6.35 ms over 12 rects and 6.66 ms over 1,000.

A stock `gpugradient` boot after the 1,000-rect run missed 164 ticks
in 1,200 measured frames, with no reconfiguration or display sleep.
The cadence limit and the 4 ms worst-frame limit remain unmet on this
shared host.

The review change named the reserved final word of the scene node.
The record remains 120 bytes, and its rect put remains 144 bytes.
In one `tests/hello` boot before and one after on the same shared Mac,
the synchronous syscall round trip took 25,579 and 23,358 ns. A batched
NOP took 28 and 27 ns respectively, over one million operations each.

The drawable handoff now checks which configuration requested it. In the
same window, the run before this change missed 194 ticks in 1,200 frames.
Two runs with the check missed 227 and 254 ticks (100 and 99 frames/s).
None reported a reconfiguration or display sleep during the measured frames.
For 1,000 rects, the compositor turn averaged 332 µs before (557 µs
maximum), then 384 and 343 µs (593 and 526 µs maximum).
