# Pi 5 Dawn replay, time to visible Home at 1280 × 720

With the early panel and a smaller WGSL module for vertex stages
and simple transfers, one physical cold boot showed Home at 8.906 s
and responded to Alt-Space at 9.119 s. From the G supervisor to
first flip the warm median fell from 923 to 785 ms, three runs each.
[Jan 1, first paint](../pi5-first-paint.md)

On two warm boots the experimental early panel kernel showed Home
at 9.257–9.284 s and the shortcut response at 9.446–9.501 s. The
control responses took 9.642–9.733 s on the same firmware clock.
[Jan 1, early panel](../pi5-early-panel.md)

The independent loader with kernel compression presented Home at
9.320 s and the first shortcut response at 9.537 s on one cold boot.
Home and Skyview pixels matched the uncompressed controls.
[Jan 1, firmware payload](../pi5-firmware-payload.md)

With the same experimental V3D driver and a single Linux start,
one cold boot presented Home at 9.813 s and the shortcut response
at 10.030 s. The matched warm comparison was 10.581 s with the
Linux selector and 9.794 s with the independent loader.
[Jan 1, independent loader](../pi5-loader.md)

With the worker acquire fence, one physical cold start took 1,236 ms
from GPU service readiness to first flip. Home appeared at 10.275 s
on the firmware clock. Home and Skyview matched the stock pixels.
[Jan 1, cold start](../pi5-cold-shader.md)

V3D shader compilation accounted for 98% of the 273–283 ms draw
submission on two warm controls. Preparing fragment variants on two
workers reduced the submission to 20.3–20.4 ms. The experimental
driver is separate from the stock image.
[Dec 31, shader preparation](../pi5-shader-overlap.md)

On four protected warm boots, eight pipeline creations took 460–477 ms
and four submissions took 398–406 ms before the first flip. The second
submission alone took 270–277 ms. Requesting the performance governor
gave no clear first-frame improvement.
[Dec 31, first frame on GLES](../pi5-first-frame-budget.md)

Two protected warm restarts with the recovery gesture reached the first
frame in 10.564–10.631 s and responded to Alt-Space in 11.050–11.080 s.
Both rearmed B. [Dec 30, recovery during startup](../pi5-gesture.md)

One earlier protected cold start reached Home at 10.604 s and responded to
Alt-Space at 10.771 s on the firmware clock. Firmware handed off at
6.293 s and Garden Linux started at 7.611 s. The selector confirmed B.
[Dec 30, physical cold start](../pi5-protected-home.md#physical-cold-start)

Two protected warm restarts reached the first flip in 10.670–10.691 s
and responded to Alt-Space in 10.886–10.890 s from the Pi OS restart
line. Deferring kernel page initialization gave 10.836–10.954 s to
response. Both builds kept automatic rollback and the same Home binding.
[Dec 30, protected restarts](../pi5-protected-home.md#protected-restarts)

On a saved Tide Clock profile, checking the run transaction moved the
median first Home flip from 2.678 s to 2.324 s from Linux startup.
The Pi read 30.7 MiB less before the first GPU request and 0.7 MiB less
by the flip. Three direct warm restarts per image, selector bypassed.
[Dec 29, saved Source runs](../pi5-saved-source.md)

Over three rounds bypassing the selector, the median first KMS flip
on Linux's monotonic clock took 2.304 s with the service (ae23c3ed5)
and 2.319 s with the direct grant (8d9f9a8c2) on a fresh store. With a
saved run the medians were 2.616 s and 2.641 s. Both differences fell
within the control ranges. [Dec 29, paired warm restarts](../pi5-installation-grant.md)

Skipping camera discovery saved about 620 ms in firmware. A protected
restart reached the first KMS frame at 11.294 s and responded to
Alt-Space at 11.527 s. An experimental merged tree reached the
response at 11.236 s. [Dec 27, firmware probes](../pi5-selector-firmware.md)

With persistent rollback, larger SD reads and a memory limit on the
selector cut the interval between Linux banners from 4.163 to 1.239 s
on matched restarts. One physical cold start reached the first Home
frame at 11.677 s and responded to Alt-Space at 11.943 s on the
firmware clock. [Dec 27, selector startup](../pi5-selector-startup.md)

With the original selector, the first KMS frame arrived 17.524 s
after the first firmware log line on one cold fallback to A, including
a second firmware pass. One normal restart to B took 13.692 s from
the same log point. [Dec 27, cold rollback](../pi5-cold-rollback.md)

Two warm upgrade trials reached the first KMS frame 2.726 and 3.155 s
after the first Linux message. The first ran a fresh local frame build.
[Dec 27, second Pi foundation](../pi5-foundation-trial.md#trial)

With the original EEPROM settings, one cold start into a desktop
edited and compiled on the Pi reached the first flip at 10.040 s
and confirmed the selection at 10.078 s. A panic and a startup hang
each rolled back to a pixel-identical Home in separate trials.
[Dec 26, editable boot and recovery](../pi5-editable-boot.md)

One physical cold start with the experimental merged tree and firmware
keyboard wait disabled reached OS handoff at 6.137 s, the second flip
at 8.780 s and a keyboard response at 8.814 s. Restoring the original
EEPROM settings brought back the roughly 0.52 s USB wait.
[Dec 26, cold boot](../pi5-cold-boot.md)

Skipping the HDMI framebuffer with the KVM attached reduced the
interval from reading Garden’s configuration to loading its archive
from 461 to 295 ms in one pair. The firmware read the configuration
over five seconds into both reboots.
[Dec 26, firmware startup](../pi5-firmware-startup.md)

With default USB polling and KeyMod attached, moving delayed input
scans off the main loop reduced median Linux to first flip from
2.773 to 2.553 s. The second flip moved from 2.890 to 2.669 s.
Three boots per version. [Dec 26, input discovery](../pi5-input-discovery.md)

With the Openterface KeyMod connected, starting USB polling early
for that device alone reduced the traced wait after configuration
from 223 to 0.4 ms. Linux to first flip took 2.740 vs 2.490 s
on the normal pair. The setting was experimental.
[Dec 26, KeyMod discovery](../pi5-keymod-startup.md)

Separating box, image and outline shaders cut traced pipeline
creation from 584 to 479 ms. The service waited longer for the
next request. On two normal boots per version, Linux to first
flip took 2.735–2.781 s before and 2.744–2.785 s after.
[Dec 26, paint stages](../pi5-paint-stages.md)

Restoring two initial Goodix reads reduced a failed probe from
675 to 53 ms. Linux to display took 0.953 s vs 1.540 s in one
pair with the same traced image. Both registered touch after
display setup. [Dec 26, panel probe](../pi5-panel-probe.md)

Using a single texel load for aligned group pictures cut Home log
to first KMS from 1.461 to 1.072 s in one pair of uninstrumented
boots with the same touch probe retry. Restart to first KMS took
10.615 s with that retry and 10.017 s without it on the new path.
Firmware handed off after 7.06–7.16 s across the comparison.
[Dec 26, group blending and firmware](../pi5-blend-startup.md)

Waiting for a visible pointer before preparing its shadow reduced
Home log to first KMS from 1.73 to 1.54 s. Pi OS restart to that
flip took 11.23 s including 7.16 s before Linux. One uninstrumented
boot per version. Local desktop restart took 2.86 s median vs
3.08 s over three trials each. The first injected mouse move paid
about 0.22 s more. [Dec 25, firmware and first presentation](../pi5-first-frame.md)

Restarting the installed desktop without restarting Linux took 3.05 s
to the first KMS frame at the median of three trials, including one
newly compiled Home. [Dec 25, warm restart](../pi5-warm-restart.md)

The installed development image responded to Alt-Space sent at
the first KMS frame, 11.34 s after a Pi OS restart with V3D-only
Mesa and kernel warnings, compared with 14.54 s on the previous
image. One run per configuration. The Home images matched exactly.
[Dec 25, Pi 5 restarts](../pi5-v3d-boot.md)

With Balloons raised beside Home, drawing its live canvas over the
stationary rail delivered 60.00 flips/s, up from 19.97. The active
body is drawn every frame. A canvas behind the raised tile still
requires a full repaint.

- [Dec 22, windowed Balloons](../pi5-windowed-balloons.md)

Fullscreen Balloons with all 26 letters and the cursor hidden
completed 1,802 flips in 30.014 s without input or readbacks.

- [Dec 22, A–Z and touch input](../pi5-alphabet.md)

Fullscreen Balloons with depth-tested 3D meshes reached 60 flips/s
at 1280 × 720 on GLES. A run with 69 injected taps produced 1,828
flips and 1,828 shared picture updates in 30.448 s. Drawing the
native-size canvas interior separately brought the median scene
interval from 10.04 to 4.13 ms. Beside Home it still ran at 20 flips/s.

- [Dec 22, 3D letter balloons and the canvas interior](../pi5-letter-balloons.md)

In the original Balloons test beside Home, sampling a single aligned texel directly
brought KMS presentation from 15 to 20 flips/s. Fullscreen held at
30 flips/s with either shader. No readbacks during the timed runs.

- [Dec 22, Balloons and image filtering on native GLES](../pi5-balloons.md)

Source scrolling with Home alone reached about 30 flips/s. Outlines
accounted for about 16 ms of the 29 ms forced redraw. Three shader
trials matched the reference pixels but missed the next refresh.
Mean movement age at acknowledgment was 36–39 ms with injected input.

- [Dec 22, Source redraws and scroll latency](../pi5-scroll.md)

Keeping the raised tile ready at rest moved the title 24 px in one
flip on all 15 held-button trials. The median first acknowledgment
was 24.02 ms, with four inside 16.67 ms. A simultaneous press and
move took two flips and included a 119 ms stall. Sustained 12-second
runs delivered 719–720 flips. These tests use injected input.
On the glass, nine strokes averaged 14.69 ms between delivered
pointer moves. They exposed a device discovery bug that bypassed
the multitouch decoder. The raw scan rate remains unmeasured.

- [Dec 22, drag startup and input cadence](../pi5-touch.md)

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
