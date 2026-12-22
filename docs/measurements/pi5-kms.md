# 2026-12-22, Pi 5 GLES, time between Home frames

Raspberry Pi 5 Model B Rev 1.0, 8 GB, Active Cooler, no nesting. Compare
the desktop at 3b41ea41a with the local KMS and paint changes. Both use
hardware OpenGL ES on V3D with compact coverage. No Vulkan override.

## Physical panel

Garden Linux 7.3.10-garden-pi5, 4 KiB pages. Boot with tryboot, a
seeded RAM store, the Touch Display 2 and the KVM attached. The GPU
service counts completed modesets and page flips, and every buffer map
returned through the wire. Read the counters via Ethernet netconsole.
The panel displays 1280 × 720 rotated into a 720 × 1280 scanout buffer.
One 8-bit RGBA frame would be 3,686,400 bytes.

Before culling, the first modeset finished 2,585 ms after service
startup, about 7.93 s after kernel start (firmware excluded). There
were 58 subsequent acknowledged page flips and no maps. The 57
intervals under 500 ms averaged 128 ms. This includes the transition
from the first frame to Home. It excludes the pause before touching
the screen. These are hand-driven samples, not input latency or a
controlled comparison with the framebuffer trial.

On the optimized trial the first modeset was at about 7.87 s of
kernel uptime. The next frame followed 66 ms later. No buffer maps
were returned. The GT911 remained unbound at 135 s despite the
driver's 25 ID read attempts. Only the KVM input devices registered.
There was no drag sample on that boot.

The next image checked for an unbound GT911 after panel activation
and requested one more probe if needed. Linux registered both Goodix
and the KVM, and touch worked. The early messages precede Ethernet
link recovery, so this run cannot tell whether the retry was needed.
The first modeset finished at about 7.93 s of kernel uptime. The
second frame followed 66 ms later. There were 212 presentations
including the modeset, 211 flips and zero maps. Of the 211 intervals,
186 were under 500 ms. The median was 50 ms, the mean 91 ms and the
90th percentile 183 ms for those 186 intervals. They include pauses
between hand movements. A 60 Hz display has 16.7 ms per refresh.
These timings precede the addition of the framebuffer boot logo.

## Paired Ethernet control

Same board and kernel, with the boot mark and debug helper. On the
first trial, enabling the ordinary agent inspector caused the compositor
to draw and read back a second picture at rest. It logged 140,447 µs
for frame 4 and 132,522 µs for frame 20, even without a screenshot
request at the time of capture.

On the second trial the host supplied captures. The helper matched
all 160 rows of the boot mark in fbdev. The compositor logged a counter
value of 5,819,176 µs on first submission. Use the later
[Linux uptime samples](pi5-gles-interaction.md#startup) to time completed
KMS presentations. The Mac got a paired ping 43 s after issuing the
Pi OS reboot, including Ethernet renegotiation and address assignment.

Tap Instances at (120, 163), drag the title from (630, 56) to (658, 70)
in 16 steps with a 60 ms pause before each, and ask for a screenshot.
After 22 presentations the surface copy count went from zero to one.
Reverse the drag, tap Source at (120, 115), move to (600, 300) and
request a second screenshot. At 40 presentations the count went from
one to two. Both PNGs matched the corresponding first-trial PNGs byte
for byte. The 37 intervals below 500 ms had a median of 66.62 ms and a
90th percentile of 99.93 ms. These include the script's pauses, TLS
connection times and waits for input, so they do not measure peak FPS.

## Offscreen replay

On Pi OS 6.18.39+rpt-rpi-2712 with 16 KiB pages, replay the
[Home gesture](pi5-gles-home.md) with the private Dawn 7895 module
and the same Mesa, Node, EGL and cache settings as that run. Each
replay uses a fresh process. It includes the final map for comparison
and excludes application execution and panel presentation. Compare
the SHA-256 of every 1280 × 720 frame. Check the separate DRM path
with four alternating quadrant frames read back by the test only.
All 921,600 pixels per frame matched after rotation.

In a diagnostic run, wait for the GPU after each group of commands.
For one window frame the wallpaper and shadow took 46.6 ms, the
window edge blend 6.6 ms and the window and contents 45.7 ms. With
only the shortcut for fully covered pixels in rounded clips, the
same groups took 42.5, 5.1 and 39.4 ms. All 14 frames matched.
Skipping hidden portions of earlier boxes alone took 77.4 ms median
after the first frame in one replay. Adding the clip shortcut to
that stream took 69.9 ms. All 15 frames matched between these two runs.

In the final comparison both captures have 14 frames. Alternate
before/after, after/before, before/after. Each cell shows the median
of three runs with the run range in parentheses. The first result is
a clear. Visible Home is timed from replay start to the second result.
The interval is the median of the 13 completions after the first.

| GLES replay | Visible Home (ms) | Interval (ms) |
| --- | ---: | ---: |
| Before | 2162 (2145–2163) | 121.41 (121.35–121.56) |
| Skip covered areas and fast-path clip interiors | 2090 (2090–2092) | 69.79 (69.40–70.07) |

All 14 hashes matched in order across the two captures in all three
pairs. No validation errors or hangs occurred in these six replays.
This measures a 42.5% reduction in interval for this gesture. It
does not predict frame rate with an unobscured wallpaper or a backdrop
blur, where the renderer cannot skip the same pixels.
