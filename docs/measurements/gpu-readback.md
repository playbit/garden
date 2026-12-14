# 2026-12-14, GPU readback, memory Display and window

[The glyph measurements](scene-outline-cost.md) found 6–7 ms in
`mapasync` after waiting for the GPU to copy one frame into a buffer.
The bytes still had to travel through the GPU cell to the compositor.

```mermaid
flowchart TD
    A["GPU scene"] -->|"window"| W["Present drawable"]
    A -->|"memory Display"| B["SDR pass and texture-to-buffer copy"]
    B -->|"map 4,096,000 bytes"| C["Dawn wire on the Mac"]
    C -->|"four reply frames"| D["Host ring"]
    D --> E["GPU cell's private frame"]
    E --> F["Client queue"]
    F -->|"contiguous"| G["Copy mapped range to Display"]
    F -->|"wrap"| H["Reassemble frame"]
    H --> G
```

The two 2 MiB queues each carry 8-byte frame headers and at most
1 MiB of payload per frame. The relay takes a private copy, then puts
each frame on the client's queue. The compositor also copies a frame
that straddles the queue end before unpacking it. At the median the
guest copied about 14 MB for a 4 MB frame, counting the two relay
copies, reassembly and the final copy. The host has its own copies.

The [earlier bulk loop](gpu-relay-blit.md) moved 32 bytes per iteration.
Since typed Memory (d2c7bcfd), indexed byte accesses through views and
slices preserve each scalar read and write. In the baseline GPU binary
`llvm-objdump` shows one `ldrb` and one `strb` per iteration of `f_blit`.
The new `std.blit` checks the lengths once and uses the runtime's
`memmove`. Scalar accesses, private snapshots, frame checks and queue
publication are unchanged.

## Method

[Usual M5 Max Garden VM](README.md#the-usual-machine), EL0 without
nesting, macOS 27.2, Dawn chromium/7895 on Metal, incognito. Compare
dc6ef519 with the bulk-copy change. Three rounds of paired boots,
reversing order in round two. Same `tests/scenebench` client. The
memory Display is 1280 × 800 pixels at 60 Hz. The background window
is 1280 × 800 points, 2560 × 1600 pixels at 120 Hz. Compare each
mode with itself. The scene is the same size in units. The window
renders four times as many pixels.

## The 50 rows of 48 glyphs

In separate profiling builds, use the [two extra queue waits](scene-outline-cost.md#separating-the-waits)
on even frames. Time each successful relay read and put of at least
64 KiB, each wrapped frame copy in `std.wgpu.took` and the final copy
in `std.wgpu.chunk` with `cpuTicks`. Buffer the first 400 large replies
and 100 frame timings and print at shutdown. Skip each scene's first
pair, then take the median of nine even frames per boot over three boots.
Sum the four pieces per frame before taking the median.

| Memory Display, µs | Before | Bulk |
|---|---:|---:|
| Record scene | 353 | 261 |
| Wait for scene | 4,955 | 4,647 |
| SDR pass, copy to buffer and wait | 899 | 1,051 |
| Map through unmap, GPU work already drained | 6,775 | 690 |
| Whole turn with waits | 12,886 | 6,562 |

| Inside that map, µs | Before | Bulk |
|---|---:|---:|
| GPU cell reads the four replies | 1,639 | 86 |
| GPU cell puts them on the client's queue | 1,638 | 86 |
| Client reassembles wrapped frames | 956 | 44 |
| Client copies mapped bytes to the Display | 1,876 | 86 |
| Elapsed to start of first destination copy | 1,793 | 334 |

These are elapsed times. Relay and client can overlap, and time to
first copy includes work in both. Do not add the rows. The map interval
also includes the host, waking and scheduling. Its per-boot medians
were 6.67–6.80 ms before and 0.58–0.87 ms after. Even the empty scene
took 7.09 ms to map before and 0.70 ms after.

Count all compositor WebGPU buffer maps, including warm-up. Each of
six memory Display boots mapped 281 times for 281 frames, 1,150,976,000
bytes. Each of six window boots mapped **zero** times for 261 frames.
The window presents its drawable directly. The one-time mapping of
Display memory is separate from a GPU readback. With an inspector
attached, the compositor also takes a half-float picture when the scene
settles and serves crops from it. This separate capture reads 8,192,000
bytes at 1280 × 800. Explicit app readbacks also use the reply path.

In the window the probe waited only after the scene. That wait went
from 4.05 to 5.83 ms (boot medians 3.40–5.74 and 5.35–6.13 ms).
The whole turn **with** this extra synchronization took 4.73 and
6.53 ms. These waits include host and queue delays. They are not GPU
timestamps. The Mac was busy throughout, with one-minute load averages
of 86–125 across the 36 boots.

## Without probes or extra waits

Median of three boot means, 20 presents per scene, including the first.
Run with `./run.sh incognito=1 compositor=0 gpu=2 _build/apps/compositor.g.bin
_build/tests/scenebench.bin _build/apps/gpu.g.bin`, adding
`display=1280x800 background=1` for the window.

| Composite, µs | Memory before | Memory bulk | Window before | Window bulk |
|---|---:|---:|---:|---:|
| Empty | 9,564 | 3,626 | 30 | 35 |
| 1,000 rectangles | 8,293 | 2,861 | 560 | 391 |
| Full-tile image | 8,273 | 2,475 | 326 | 120 |
| 50 rows of 48 glyphs | 12,389 | 5,441 | 736 | 345 |

For glyphs the boot means span 12.18–12.40 and 4.99–5.88 ms in memory,
still over the 4 ms turn budget. In the window the CPU submits work
asynchronously. Commands and uploads use the same bulk copy in the
opposite direction. Its turn took 715–1,062 and 301–391 µs. Time from
present to shown stayed close to a refresh in both modes, 16.00 to
16.03 ms in memory and 9.34 to 9.12 ms in the window (8.73–9.52 and
8.68–9.13 ms). These runs establish less CPU work in submission and
a shorter memory Display turn. They do not establish faster window
presentation.

## Standalone transfers

Use `gpu=0` with the GPU cell first. In `tests.wgpu_bench`, median of
nine 16 MiB transfers per direction over three boots, every byte checked
on readback. For `tests.readback`, median of three boot minima of five
texture copies through a mapped buffer.

| Transfer | Before (range) | Bulk (range) |
|---|---:|---:|
| Write, MiB/s | 620 (237–653) | 2,984 (448–3,366) |
| Mapped read, MiB/s | 526 (309–573) | 1,572 (711–3,870) |
| 512 × 512 × 4, µs | 2,269 (2,181–2,286) | 835 (468–915) |
| 2560 × 1600 × 4, µs | 27,309 (25,291–27,663) | 3,099 (2,324–3,101) |

`tests/hello` measured 1,408 and 1,400 ns per sync round trip, 8 ns
per batched operation in both.

The client timed 1,000 empty submits to work done per boot. Median
boot means were 113 and 113 µs back to back, 286 and 211 µs when
spaced by 200 µs. The relay's average interval from forwarding a client
frame to the next host reply over the whole stream was 164 and 120 µs
(median of three means).

## Checks at a lower load

In six additional memory Display boots, alternate changing only the
relay or only the compositor. With the new relay and old compositor
the stock glyph turn took 6.91 ms (6.73–7.03). With the old relay
and new compositor it took 7.72 ms (7.47–18.66). Both ends matter.

The load average had fallen to 10–13. At the start of a further
paired run, two one-second samples showed 66% and 69% CPU idle.
Using the same binaries and one boot each, the stock glyph turn
took 9.51 ms before and 6.30 ms after in memory, 1.12 and 0.45 ms
in the window. With both waits in memory, the median map interval
was 5.69 and 0.57 ms. Load affects the absolute cost, but the same
order of improvement in readback held in this sample. Load climbed
again during the window probes. Keep these checks separate from
the three-round series.

Two extra attempts with the instrumented bulk window stopped making
progress between the eight-group and shimmer reports. The cause is
unresolved. A repeat with both stock and both instrumented windows
completed, again with zero maps in both probes. All stock runs finished.
