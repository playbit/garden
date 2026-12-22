# 2026-12-22, boot and interactive GLES on the Pi 5

Raspberry Pi 5 Model B Rev 1.0 with 8 GB, Active Cooler, Touch Display 2
at 1280 × 720 landscape and KVM attached. Native Garden Linux
7.3.10-garden-pi5, 4 KiB pages, no nesting. V3D, Dawn OpenGL ES, compact
coverage and direct KMS throughout. The baseline includes the local KMS
and paired inspection work on 3b41ea41a described in the
[earlier measurements](pi5-kms.md#paired-ethernet-control).

## Input over paired Ethernet

Start with Home on Source, the Home label at (621, 48). Move to its
title at (630, 56), press the left button, wait 400 ms and read
`stats`. For five seconds send one absolute pointer move per request
from the Mac, aiming for 8 ms between starts. For sample i starting at
zero, let d = 40 − abs(40 − (i mod 80)). Move to (630 + d, 56 + floor(d / 3)).
Measure elapsed time on the Mac and read `stats` again. Return to the
starting point, wait 200 ms and release. Check the title position and
repeat without pressing. No screenshots or tree requests during motion.

Divide the change in completed KMS presentations by elapsed seconds.
These are whole-interval averages. They include stalls and input
coalescing. A presentation during a drag may update the cursor alone.
The test does not measure physical touch latency or count unique window
positions. The baseline and first two changes were tested once each.

| Cumulative change | Drag FPS | Pointer FPS |
| --- | ---: | ---: |
| Paired baseline | 14.0 | 14.2 |
| Solid interiors | 14.6 | 18.0 |
| Cull covered blends and reuse the scene for cursor movement | 18.4 | 55.9 |
| Split image and outline shaders, cull covered blend copies | 18.4 | 57.8 |
| Same final renderer, gzip control | 18.4 | 53.2 |
| Zstandard repeat | 18.8 | 56.1 |

The first run of the final renderer presented 92 frames during the drag
and 289 during pointer motion. Its last 256 pointer intervals had a
median of 16.66 ms and a 90th percentile of 16.67 ms. The copy counter
stayed constant throughout both gestures. The initial Home screenshot
and Instances after a drag from (630, 56) to (658, 70) matched the
earlier paired PNGs byte for byte. Captures read the scene before
rotation and SDR conversion. Moving the pointer from (600, 300) to both
corners of the diagonal and back reproduced the same PNG at (600, 300).
The second pass through (0, 0) also reproduced the first corner image.

## Startup

Use the paired inspector's Linux uptime samples, in seconds below.
Linux reports centiseconds. The first presentation can be a clear.
Neither presentation establishes when Home accepts input. Firmware,
including the initial read of the boot files, precedes this clock.

| Trial | Inspector starts | First KMS frame | Second KMS frame |
| --- | ---: | ---: | ---: |
| Solid interiors | 2.53 | 5.12 | 5.19 |
| Cursor cache and blend culling | 2.51 | 5.09 | 5.14 |
| Split shaders, Zstandard | 2.53 | 4.36 | 4.41 |
| Split shaders, gzip | 2.95 | 4.78 | 4.83 |
| Zstandard repeat | 2.53 | 4.36 | 4.41 |

Recompress the final Zstandard image with gzip and verify identical
decompressed SHA-256 and identical kernel and boot text. The two
archives were 129,532,957 and 154,756,805 bytes respectively. In this
pair Zstandard saved 420 ms before inspector startup. Both took 1.83 s
from inspector startup through the first completed frame. The prior
build took 2.58 s over that interval, which includes shader compilation
and rendering. No isolated shader compiler timer was used.

The Mac received the first paired ping 41 s after requesting a Pi OS
reboot with Zstandard and 43 s with gzip. This includes Pi OS shutdown,
firmware, Ethernet renegotiation and address setup. The earlier
[7.93 s kernel timestamp](pi5-kms.md#physical-panel) was from another
configuration without the paired helper or logo.
