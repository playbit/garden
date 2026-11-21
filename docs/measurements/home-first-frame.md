# 2026-11-21, Garden Home, Mac launch to the first frame

On this Mac a repeat launch of `./run.sh` took **331 ms** to the first
compositor frame. The kernel logged `Run /init` 301 ms after launch.
Its own boot clock read 22 ms. Home submitted its scene at 326 ms. A separate set of probes
identified Home in frame one and timed its actual present on the Mac.
Starting the VM on a separate queue while AppKit initialized recovered
49 ms in a controlled experiment.

## Stock measurements

Garden `7b503c46`, Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB
Mac pages. Virtualization.framework, four vCPUs, 2 GiB, Linux 7.3.3 with
4 KiB pages, EL0 process cells, nesting disabled. Foreground 1280 × 800
point window, 2560 × 1600 surface, 120 Hz. These boots exercise Home H8,
the Home that the desktop and the shipped root start.

Times start immediately before spawning the command. Each boot ended
with a halt before the next. The checkout used its own initially empty
store. The standalone app built by `host/macos/package.sh` used a fresh
`GARDEN_PROFILE` and the bundled disk with the source graph. Repeat boots
in each series reopened that same store. Values are milliseconds, with
the median and full range for repeats.

| Stock boot | Home submitted | Compositor finished drawing frame one |
|---|---:|---:|
| Checkout, `./run.sh`, first | 676 | 678 |
| Checkout, next 7 | 326 (282–339) | 331 (286–346) |
| Packaged app, its `garden boot`, first | 477 | 723 |
| Packaged app, next 5 | 302 (282–308) | 312 (289–316) |

An observer followed the console with a 0.8 ms polling sleep on the Mac's
monotonic clock. These endpoints are arrival of the `home: on screen`
and `frame 1 composited` lines. Home prints its line after sending
`MsgPresent`. The compositor queues commands for Dawn. The gateway
answers pings independently of both. The [earlier windowed boot
measurement](m7-b4-deletion.md) ended at that pong and its desktop had
no Home.

## Where a repeat boot goes

Temporary probes in the same checkout timed each stage. The compositor
marked the first surface frame drawn after it accepted Home's first
present and drained its scene records. On the host, the probe numbered
drawables when Dawn returned from `surfacePresent` with a drawable in hand.
Home was in drawable one throughout these runs. The table gives median
intervals from nine repeat checkout boots and seven repeat packaged
boots. The medians of intervals can differ from the median of the total.

| Elapsed time, ms | Checkout | Packaged app |
|---|---:|---:|
| Command launch to first timed instruction in GardenVM | 72.6 | 82.3 |
| GardenVM entry to AppKit initialization, including profile checks | 1.4 | 7.5 |
| First call to `Application.shared` | 65.3 | 70.4 |
| AppKit ready to `vm.start`, including disk attachment, ports and Metal layer setup | 17.5 | 17.3 |
| `vm.start` to its completion callback | 84.4 | 76.1 |
| Completion callback to Linux's `Run /init` console line | 31.2 | 21.1 |
| `Run /init` to Home's submit line | 25.7 | 29.0 |
| Home's submit line to Dawn presenting its drawable | 7.2 | 3.9 |
| **Command launch to Dawn present** | **305 (273–340)** | **305 (303–314)** |

The first interval includes the command, LaunchServices' `open` and
process startup. Starting the packaged GardenVM executable directly
reached the same first probe in 18–20 ms across four repeat boots.
The stock runner started AppKit before it started the VM. It created and
ordered the window while that asynchronous VM start was underway. Window creation
took 24–25 ms at the median and is already inside the VM interval. From
ordering the window to the Home drawable was **116 ms** in the checkout
and **99 ms** in the packaged app.

The Mac probes used `DispatchTime.uptimeNanoseconds` at the calls in
`host/macos/main.swift` and matched them to the observer's
`time.monotonic_ns()`. A separate boot attached to the Mac's stack
sampler failed at GPU-ring mapping. The timing series above all ran
without the sampler and reached a Home drawable.

Linux's own clock put its boot to `/init` at 22.3 ms for the stock
checkout and 11.7 ms for the stock package. The checkout mounts virtio-fs
and boots the full initramfs. The package boots the smaller loader and
reads its root from disk. On stock checkout repeats, `/init` to init's
announcement that it had wired Home took 18.5 ms. This includes opening
the store (3.6 ms) and starting the compositor, source, gateway and GPU
cells. Home submitted 5.9 ms after that announcement. In the instrumented
checkout, opening Home's channels and UI window, including the font and
icons, took 3.5 ms. Building, laying out and reconciling its first
78 records took **0.10 ms** (0.09–0.21). The stock compositor's drawing
interval was **1.54 ms** (1.25–1.78).

The compositor's printed “after the cell's start” time still assumes the
old per-vCPU counter. It converts the absolute `ticks()` reading at the
end of the draw. EL0 cells read the guest's `CNTVCT_EL0` directly.
On a repeat checkout boot the line reported 58.8 ms at the median,
while only 16.3 ms elapsed between init announcing the compositor and
frame one. An elapsed time for the cell needs a reading at each end.

## First launches

Three identical copies of the instrumented package were opened through
`/usr/bin/open -n -a`, each at a new path with a new private profile.
Each was halted and opened twice more at the same path. Times are ms.

| Fresh copy | Launch to GardenVM entry | Unpack bundled disk | Dawn creating the render pipeline | Launch to first Home drawable | Next two launches to that drawable |
|---|---:|---:|---:|---:|---:|
| 1 | 270 | 128 | 207 | 820 | 266, 293 |
| 2 | 191 | 128 | 2.3 | 535 | 292, 271 |
| 3 | 192 | 128 | 2.5 | 551 | 298, 295 |

The first open took longer before GardenVM ran, and the app then unpacked
`disk.tar.xz` synchronously. Reopening the profile skipped the unpack.
On copy 1 Home had submitted at 611 ms, but Dawn's GPU-ring thread
spent 207 ms inside native `deviceCreateRenderPipeline` before it could
serve the frame. Warm pipeline creation took 1.7–1.9 ms. A new path
alone did not reliably reproduce the slow compile in this sitting.
The [earlier Metal profile](m7-cold-start.md) timed fragment-library
compilation inside that call at 199–211 ms on a controlled shader miss.
The 723 ms stock launch had a 245 ms submit-to-frame gap. The instrumented
run reproduces a gap of that size and identifies its cause for that run.

## Seeing Home in the window

Core Animation returned zero for drawable one's `presentedTime` throughout
the two ordinary probe series. In seven separate repeat checkout boots,
ScreenCaptureKit sampled Garden's own window at up to 120 Hz. In each it
saw the black window, then Home's white Source page. Across a grid of
414 interior samples in that page, the detector required more than 200
white samples. The first picture meeting that condition had a WindowServer
`displayTime` **11.0 ms** (6.5–12.1) after Dawn's first present and **347 ms**
(328–356) after launch. These runs include capture overhead. Physical
scanout time for the first frame remains unknown. [Capture and glass
clocks](m7-glass-count.md)

## Testing the startup order

Two temporary runner experiments booted the checkout in the same
foreground window with an initialized store. Each series used one
binary and one path. After warm-up, six boots per configuration were
interleaved, reversing the order of successive pairs. The GPU port
started once the surface was set up and the early VM start had completed.
Times are medians in ms.

| Experiment | GardenVM entry to `vm.start` | Entry to VM completion | Entry to first Home drawable | Command launch to drawable |
|---|---:|---:|---:|---:|
| Ordinary order, main-queue control | 98 | 178 | 245 | 324 |
| Request VM start before AppKit, same main queue | 18 | 176 | 238 | 318 |
| Ordinary order, separate-queue experiment's control | 95 | 178 | 240 | 324 |
| Request VM start before AppKit on a dedicated serial VM queue | 17 | 105 | 191 | 268 |

Moving the call forward by 80 ms on the main queue advanced its
completion by only 2 ms. With a separate serial queue, Virtualization.framework
could progress while AppKit prepared the window. GardenVM entry to
Home's drawable fell from **235–242 ms to 188–195 ms**, a **49 ms**
difference between medians. Window ordering to the same drawable fell
from 115 to 69 ms.

## The runner change

The shipping change uses the serial VM queue for start, pause, resume and
stop callbacks. The main thread prepares AppKit and the Metal surface
concurrently. A successful VM start lets the GPU port map or return a
ring. The ring waits for the configured backend before serving streams.

Eight warm pairs per launch path on the same Mac as above, against
`7b503c46`. The order reversed with each pair. Each build ran from its
own fixed path after a warm-up and was halted before the next launch.
Both runners had the same two timestamps, one at GardenVM entry and one
in Dawn's drawable-presented callback. The compositor identified the
frame containing Home's first accepted present. It was drawable one
in all 32 measured boots. Each pair used the same guest binaries and
started from equivalent private stores. The packaged runs used identical
bundled disks with the source graph. Values are milliseconds, median
(full range).

| Interval | Before | After |
|---|---:|---:|
| `./run.sh` to Home drawable | 307.6 (290.9–320.7) | 267.1 (252.3–275.7) |
| GardenVM entry to drawable, same checkout boots | 250.7 (231.2–267.5) | 209.7 (198.3–216.9) |
| Packaged `garden boot` to Home drawable | 286.9 (274.4–321.8) | 252.2 (241.8–259.8) |
| GardenVM entry to drawable, same packaged boots | 240.1 (225.9–274.8) | 202.0 (192.8–211.7) |

Launch-to-present medians fell by **40.5 ms** in the checkout and **34.7 ms**
in the package. Home presented sooner in all sixteen pairs. Both series
reused the shader cache and an initialized store.

Two headless `tests/hello` pairs exercised the cell ring separately.
Both builds ran from the same executable path and the order reversed
in the second pair. Before the change, synchronous round trips took
25.64 and 25.96 µs. Afterward they took 25.56 and 25.41 µs. Batched
ops took 31 ns in the first pair and 30 ns in the second on both runners.
