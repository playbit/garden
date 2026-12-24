# 2026-12-22, dragging a window over other windows on the Pi 5

Raspberry Pi 5 Model B Rev 1.0, 8 GB, Active Cooler, Touch Display 2,
1280 × 720 landscape. Native arm64 Linux 7.3.10-garden-pi5, 4 KiB
pages, no nesting. RAM store, paired one-shot KMS image, V3D GLES,
compact coverage and native Dawn. Normal scheduler. The baseline
includes the Skyview changes on main and predates the event polling
review fixes in [#756](https://github.com/playbit/garden/pull/756).

Open Source → tide_clock → main and run it. Wait for the clock
beside Home. Grab its title at (968, 16) with paired Ethernet input.
Check +24, −124 (overlap) and +180 px (clipped), return to the
starting point and wait half a second. Measure 12 seconds of
one-pixel moves at 8 ms intervals, reversing at +40 and 0. Release,
grab again and repeat to +200. Each interval has 1,500 requests.
Read the difference in completed KMS flips divided by elapsed host
time. The interval percentiles cover the last 256 flips, so for a
run shorter than that they also include earlier activity. Keep
screenshots and tree queries outside the timed runs.

| Moving tide_clock | 40 px flips | Flips/s | 200 px flips | Flips/s |
|---|---:|---:|---:|---:|
| Before | 180 | 15.00 | 188 | 15.66 |
| Retain stationary scene and moving body | 360 | 29.99 | 357 | 29.75 |
| Draw shadow boxes directly in the blend passes | 658 | 54.82 | 702 | 58.49 |
| Skip empty pass and covered pixels, retain partly visible bodies | 706 | 58.82 | 714 | 59.49 |
| Combine the two narrow shadows over the retained scene | 719 | 59.91 | 720 | 59.99 |

For the reverse test, scroll 323 px toward the start of the rail.
Grab Home at (382, 16) with its left edge beyond the viewport.
Use −40 px and return. Releasing brings Home fully into view.
Grab it at (628, 16) for the −200 px run. The second window is
still open but moves beyond the right edge as Home recentres.

| Moving Home | 40 px flips | Flips/s | 200 px flips | Flips/s |
|---|---:|---:|---:|---:|
| Direct shadow boxes, fully visible seeds only | 147 | 12.25 | 361 | 30.08 |
| Skip empty pass and covered pixels, retain partly visible bodies | 511 | 42.58 | 361 | 30.08 |
| Combine the two narrow shadows over the retained scene | 720 | 59.99 | 719 | 59.91 |

## Steady motion and changing pixels

The paired build first presented 3.964 s into Linux uptime. On
the last build, also hold the clock over Home for four 12-second
drags toward the left. Keep the button down between runs. The
intervals below come from the end of each timed segment.

| Window and movement | Flips | Median ms | p99 ms | Max ms |
|---|---:|---:|---:|---:|
| Clock +40 | 719 | 16.656 | 16.667 | 16.692 |
| Clock +200 | 720 | 16.656 | 16.666 | 16.667 |
| Clock −200 | 720 | 16.656 | 16.666 | 16.667 |
| Clock −40 | 720 | 16.656 | 16.674 | 16.679 |
| Clock −200 | 719 | 16.657 | 16.668 | 16.673 |
| Clock −40 | 720 | 16.656 | 16.670 | 16.690 |
| Home −40 | 720 | 16.656 | 16.675 | 16.676 |
| Home −200 | 719 | 16.656 | 16.666 | 16.689 |

All eight segments recorded zero readbacks. The clock advanced
from 00:01 to 00:02 at the same −124 px displacement between
screenshots bracketing the four leftward runs. Compare the other
captures at matching clock values against the original renderer.
At +24, −124 and +180 px, 585, 495 and 428 of 921,600 pixels
differed respectively, each by at most one 8-bit channel step.
The released image matched exactly. Home at +24, +124 and −180 px
also stayed within one step of its uncached, partly clipped control.
The compositor and GPU logs showed no device or validation error.

This measures KMS delivery with a warm cache. The rolling window
cannot exclude a missed refresh earlier in a run. These trials use
paired pointer input, two windows and a quiet system. A canvas,
effect, backdrop, selection or unsupported composition can still
take the full drawing path.

## Starting a drag

Resize Home from the right edge at x = 1240 to x = 396. After
the pointer has settled, hold the clock title at (692, 16) for
450 ms, read the flip count, move 24 px and poll until the count
advances. The title's x changed from 660 to 684 each time. Three
trials took 51.0, 61.3 and 54.8 ms to observe that first flip.
These include Ethernet and polling overhead. They exclude the first
use of the shader. After a half-second pause each six-second 40 px
drag completed 360 flips with p99 below 16.67 ms.

Close the clock tile, restore Home to its previous width and repeat
with the single Home title at (628, 16). The 40 and 200 px runs
completed 721 and 720 flips in 12.002 seconds each. Both had zero
readbacks and p99 below 16.68 ms over their final 256 intervals.
