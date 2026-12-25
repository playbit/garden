# 2026-12-25, Pi 5 restart to an interactive Home

Raspberry Pi 5 Model B, 8 GiB, Active Cooler, 7-inch Touch Display 2,
SD, Linux 7.3.10-garden-pi5 with 4 KiB pages. Native EL0 cells,
no nesting. MacBook Pro M5 Max on macOS 27.2, 16 KiB pages, recording
UART at 115200 through the Debug Probe. The Openterface keyboard and
HDMI stayed connected. The desktop used the installed development
store, paired Ethernet and native Dawn on V3D GLES at 1280 × 720.

## Method

Start from Pi OS with the [one-shot development image](../pi5.md).
Keep the kernel, trial boot selection, persisted root, Dawn and
desktop fixed. Replace only the appended Zstandard stream of graphics
libraries in the trial archive. Compare the Pi OS Debian Mesa
26.2.0-1~bpo13+0~rpt3 package against the V3D-only build of Mesa
26.2.8. Then change just the kernel log level in the trial command line.
Verify checksums before replacing files. Leave the standalone copy
and Pi OS configuration unchanged.

Time the arrival of the restart message and the first KMS
acknowledgement with the same Mac monotonic clock. Send Alt-Space
through the KVM on that acknowledgement. Check Skyview in the scene
tree and the screenshot, dismiss with Escape and compare the Home
image. This tests whether a command sent at the first frame works.
It does not time when the panel emits light. The first frame can be
a clear. The first successful Ethernet ping comes much later as
the cable renegotiates. These are warm restarts, not cold power-ons.

## Results

Seconds from the Pi OS restart message. The first two columns after
the build are firmware and UART milestones. The last column uses
Linux uptime at the second KMS acknowledgement.

| Graphics and kernel log level | Start loading archive | Start OS | First KMS | Second KMS since Linux start |
|---|---:|---:|---:|---:|
| Pi OS, 7 | 5.59 | 9.72 | 14.54 | 4.07 |
| V3D, 7 | 5.66 | 7.16 | 11.88 | 3.99 |
| V3D, 4 | 5.65 | 7.15 | 11.31 | 3.92 |
| V3D, 5 | 5.65 | 7.15 | 11.34 | 3.94 |

One boot per row. Keep level 5 for KMS so kernel warnings remain visible.
At this setting Goodix appeared at 8.95 s. The third KMS
acknowledgement arrived at 11.51 s. The command sent on the first
one opened Skyview. These timings measure readiness for keyboard
input, not the latency of a finger on the glass.

UART transmission and buffering can shift the
observed times, especially when the kernel is verbose. The time
before the archive load alone exceeded five seconds in every run.
The main repeatable opportunity here is the SD transfer. The graphics
stream shrank from 60,421,323 to 5,125,599 bytes and the full trial
archive from 66,137,428 to 10,841,704 bytes.

Upstream 26.2.0 without the distribution patches reported successful
flips and a working input tree but yielded black Home screenshots.
The 26.2.8 release includes corrections for Broadcom half-float
operations and V3D uniform buffer sizes. The experiment did not
isolate which fix mattered. With 26.2.8 all 921,600 RGB pixels of
Home after Escape matched the original. No shader or frame cache was
added.
