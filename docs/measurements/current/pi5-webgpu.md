# Pi 5 Dawn replay, time to visible Home at 1280 × 720

With Home and tide_clock open on the physical Pi 5, caching the
stationary scene and moving body separately and combining the edge
shadows brought sustained clock drags from 15.0–15.7 to 59.9–60.0
flips/s. Eight 12-second runs across both windows delivered 719 or
720 flips each. After a resize the first flip on a new drag still
took 51–61 ms to observe over Ethernet.

- [Dec 22, multi-window drags on native GLES](../pi5-multi-window.md)

With native Dawn on V3D GLES before this change, the first KMS flip took 3.845 s from
Linux startup. One cached Home window sustained 60 flips/s across
four five-second and two twelve-second drags. Moving the clock beside
Home reached 15.1–15.8 flips/s. Under synthetic CPU contention the
pinned pair reached 60 only when the workers stayed off its core.
Ordinary priority and round-robin both reached that rate there.

- [Dec 22, native Dawn, code generation and scheduler trials](../pi5-native-dawn.md)

On Pi OS, compact GLES took 3,447 ms and experimental compact Vulkan
3,568 ms, with identical pixels. The following frame took 200 and 203 ms
respectively. Full Vulkan took 102.4 s to visible Home. Full GLES timed
out at 120 s.

- [Dec 22, Pi 5 Dawn backends](../pi5-webgpu.md)

With the updated compact GLES painter and local Home gateway, a
17-frame Pi OS replay reached visible Home at 1,568 ms. The median
subsequent interval was 106.66 ms. On Garden the first display readback
arrived about 7.3 s after kernel start with the netconsole hold removed.

- [Dec 22, Home and window movement on GLES](../pi5-gles-home.md)

With the same 14 output images in three pairs of Pi OS GLES replays,
skipping hidden boxes and simplifying clip interiors reduced the median
frame interval from 121.41 to 69.79 ms. The separate direct KMS trial
on Garden completed 212 presentations with zero display maps on the
GPU wire. During touch interaction the 186 intervals shorter than
500 ms had a median of 50 ms and a mean of 91 ms.

- [Dec 22, direct presentation and paint cost](../pi5-kms.md)

With paired control, two at-rest inspector captures took 132–140 ms.
With host capture, 40 presentations and two screenshot requests made
exactly two copies. Both screenshots matched the previous PNGs.
[Paired Ethernet measurements](../pi5-kms.md#paired-ethernet-control)

On the physical panel, five-second title drags went from 14.0 to
18.4–18.8 completed presentations per second. Pointer motion over a
static scene went from 14.2 to 56.1–57.8 in the two Zstandard trials. The first
KMS presentation completed at 4.36 seconds of Linux uptime. Repacking
the identical image with gzip cost 420 ms in a paired comparison.
[Live GLES interaction and startup](../pi5-gles-interaction.md)

On the new Home rail the Pi 5 presented 13.6 frames/s while dragging
one window 40 px on GLES. With retained contents, frame and shadows,
three runs averaged 49.8 frames/s. Three longer drags crossing the
edge averaged 51.7. No display copies during the timed intervals.

- [Dec 22, Home rail drags on GLES](../pi5-rail.md)

On the same rail, local replay without Ethernet moves reached 55.1
and 53.7 presentations/s over two ten-second drags. In a repeat,
GPU service garbage collection overlapped 26 of 37 intervals over
25 ms. Neither V8 heap trial removed the long pauses.

- [Dec 22, cached drag intervals and GPU service collection](../pi5-pace.md)
