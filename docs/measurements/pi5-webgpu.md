# 2026-12-22, Pi 5 Dawn backends, time to visible Home

Physical Raspberry Pi 5 Model B Rev 1.0, 8 GB, Active Cooler, Pi OS
6.18.39+rpt-rpi-2712, 16 KiB pages, no nesting. Mesa
26.2.0-1~bpo13+0~rpt3 on V3D 7.1.7.0. Garden's ARM64 Node 22.22.0 and
webgpu 0.6.2 opened renderD128 on both paths. Dawn identified the hardware
adapter and loaded Mesa Gallium for GLES or Broadcom's Vulkan ICD for V3DV.

## Workload

Capture the compute and triangle commands from tests.wgpu_test and three
1280 × 720 frames from Home with the local gateway and a seeded store.
Replay the same wire commands through host/web/wire.js on the Pi. Use
surfaceless OpenGL ES compatibility or Vulkan core. Set
`V3D_WEBGPU_OVERRIDE=1` only for the Vulkan process. Disable the Mesa
shader cache and start a fresh process for each test. Run three compact
pairs in GLES/Vulkan, Vulkan/GLES, GLES/Vulkan order, forcing
COMPACT_COVERAGE in all four affected modules. Then replay the original
full shaders once on each backend.

Times in ms, median (min–max). The first display readback is a black
clear, also black in the Mac reference. The second shows Home. Cumulative
times start at wire replay and include adapter and device setup. Other
times start at device readiness or the preceding mapped result. All
include readback. The following frame reuses pipelines and includes the
wire service and picture copies. These samples exclude app execution,
boot and DSI presentation.

| Result | GLES compact | Vulkan compact | Vulkan full |
|---|---:|---:|---:|
| Compute | 27.97 (27.49–52.57) | 22.49 (22.38–23.57) | independent of coverage |
| Triangle | 13.43 (12.81–22.86) | 12.44 (12.36–12.49) | independent of coverage |
| Clear, cumulative | 1,802 (1,786–1,822) | 1,955 (1,948–1,966) | 65,232 |
| Visible Home, cumulative | 3,447 (3,421–3,450) | 3,568 (3,559–3,584) | 102,365 |
| Following frame | 199.76 (199.65–201.74) | 202.72 (202.60–203.04) | 621.17 |

Synchronous API time through visible Home, also in ms. GLES defers much
of its work until submission. Pipeline creation alone does not isolate
shader compilation. No GPU timestamps were taken.

| Calls | GLES compact | Vulkan compact | Vulkan full |
|---|---:|---:|---:|
| Shader module | 33.62 (33.61–33.76) | 33.21 (33.14–33.60) | 35.98 |
| Render pipeline | 313 (309–332) | 3,271 (3,266–3,288) | 101,664 |
| Queue submit | 2,811 (2,809–2,846) | 5.13 (5.10–5.26) | 5.41 |

## Correctness and limits

Both paths returned all 1,048,576 squares modulo 2³² and the expected
64 × 64 triangle hash with 512 orange and 3,584 black pixels. All three
compact BGRA frames matched byte for byte across the six runs. Against
the Mac reference, visible Home's mean absolute RGB error was 0.086
levels out of 255 for compact and 0.015 for full Vulkan. Full Vulkan
differed by at most one level per channel.

Full GLES timed out at 120 s with no display readback. The first draw
submission was still in Gallium, using about one core. Full Vulkan
spent 35.06 s creating its first pipeline in the Broadcom driver.
Brief debugger stack samples interrupted both full runs. A separate
render-node control overlapped part of the GLES timeout. Neither compact
timing series includes these controls.

Khronos validation 1.4.309 was enabled for separate Vulkan runs of both
tests and both Home variants. No validation errors or device losses.
Full Home reproduced all three hashes and took 102.15 s to visible
content. GLES reported Dawn's dynamic buffer count clamps to 16. Both
backends passed compute and triangle again after the full runs. No GPU
hang or kernel reset was observed. The Pi reported throttled=0x0.

Vulkan 1.3.354 alone was insufficient. Without the override Dawn rejected
both core and compatibility for missing array dynamic indexing.
[Mesa's override](https://chromium.googlesource.com/external/gitlab.freedesktop.org/mesa/mesa/+/519f631e6b95450af0a69ee78b4243f50019708d)
advertises four unavailable dynamic indexing features, 72 components
instead of 64, and 8192 instead of 7680 for 2D image and framebuffer
dimensions. That triggers full coverage in src/std/outline/gpu.g.
Keep compact GLES as the default. A controlled Vulkan trial needs an
explicit compact selection and workloads within real limits.

With access restricted to renderD128 the Vulkan replay matched all
compact hashes. Mesa logged denied primary card opens and a primary node
initialization warning. No additional device access was needed on Pi OS.

## Separate native boot check

The one-shot 7.3.10-garden-pi5 image used compact GLES on the same board,
4 KiB pages, no nesting. Home ran with a local gateway and seeded source
graph. The compositor reported 2,147, 1,764 and 193 ms for frames one
through three. The first write to fb0 was at kernel uptime 38.825 s.
The operator confirmed visible Home and working touch. One boot, no
Vulkan override. This check includes the Garden compositor and display
path, unlike the Pi OS replay.

The operator estimated roughly one frame per second in use. The boot
trace logs only three compositor frames, so it cannot establish the
interaction rate or tap latency. The third timing ends before panel
rotation and fb0 output. Capturing that frame for the gateway then took
another 52.45 ms. At this size the display and inspector readbacks
transfer 3,686,400 and 7,372,800 bytes respectively.

The debug boot also incurred a deliberate 30 s wait for Ethernet
netconsole in linux/build.sh. Link came up at 4.621 s and netconsole
started at 36.296 s. The UART-only configuration omits the wait.
