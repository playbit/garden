# 2026-12-25, Pi 5 firmware and time to first presentation

Reanalyse the UART captures from the [Mesa](pi5-v3d-boot.md),
[desktop restart](pi5-warm-restart.md), [compiler](pi5-register-allocation.md)
and touch editor trials. 8 GiB Pi 5, Touch Display 2, Active Cooler,
KVM on USB and HDMI, SD, Linux 7.3.10-garden-pi5, 4 KiB pages, no
nesting. MacBook Pro M5 Max, macOS 27.2, 16 KiB pages, one reader
on a Debug Probe at 115200 baud.

Timestamp each read with the Mac monotonic clock. Use the first byte
of each line and subtract the time of the Pi OS reboot message. The
bootloader also prints a board timer at OS handoff. Do not mix the
firmware's short decimal prefixes, Linux uptime and host timestamps.
Serial buffering limits precision. None of these is a power-on or
optical time.

## Firmware, last editor trial

| UART marker | Seconds from restart | Seconds since preceding row |
|---|---:|---:|
| Restarting system | 0 | 0 |
| BOOTSYS | 1.107 | 1.107 |
| Initialising SDRAM | 1.277 | 0.170 |
| RP1 FW load 0 | 1.976 | 0.699 |
| RP1 FW load 1 | 3.125 | 1.149 |
| BOOTLOADER | 4.311 | 1.186 |
| Boot mode SD | 4.487 | 0.176 |
| SD HOST | 5.019 | 0.532 |
| Read tryboot.txt | 5.196 | 0.177 |
| Loading garden.cpio | 5.654 | 0.458 |
| Read garden.cpio | 6.133 | 0.479 |
| Loading garden8.img | 6.762 | 0.629 |
| Read garden8.img | 7.092 | 0.330 |
| Starting OS | 7.170 | 0.078 |
| Booting Linux | 7.209 | 0.039 |
| Bedrock display | 8.745 | 1.536 |
| Home on screen | 9.646 | 0.901 |
| Compositor frame 1 composited | 10.472 | 0.826 |
| KMS frame 1 | 11.344 | 0.872 |
| KMS frame 2 | 11.460 | 0.116 |

The board reported 7161 ms at OS handoff. EEPROM 086b83e3 had
BOOT_UART=1 and BOOT_ORDER=0xf461. SD was selected first.
Across the ten earlier restarts BOOTLOADER arrived at 4.23–4.32 s and the
archive load began at 5.58–5.66 s. These trials include different
archives, log levels and desktops. Early intervals identify where
time passes. For example, the RP1 messages do not establish that
RP1 alone took the intervening time or that the second load was a
retry. The bootloader prints the messages before it reads tryboot.txt.
EEPROM, boot order and recovery configuration stayed unchanged.

The compositor reported 30 ms for its first frame. That measures
only the part enclosed by the compositor's clock samples. The
Home message precedes actual composition. Presentation on the wire
can return before the native service finishes the frame. The gap
from Home to the first flip spanned 1.70–1.81 s in the ten runs.
An Alt-Space sent at the first KMS message opened Skyview. The first
flip can itself be a clear.

The five-second target falls before the first read of the trial
configuration on this setup. The two file reads together account for
0.81 s. Even removing both reads entirely would leave 6.36 s before
Linux. That subtraction is a bound on savings from those reads alone.

## First presentation at 1280 × 720

Keep the same V3D-only Mesa 26.2.8, native Dawn GLES service, KMS
display and kernel. Use the private development profile procedure in
[desktop restart](pi5-warm-restart.md). Each profile has its own
matching Bedrock hash. The control uses 22010becd and the variants
use the recovery merge cb63d1f6f with only the compositor changed.
The keyboard review fixes came afterwards.

The control builds the pointer texture and blurs the shadow before
any frame, even when touch hides the pointer. Defer preparation to
the first snapshot with a visible pointer, before starting its paint
batch. In a separate trial also allow the compact rail path on frame
one. It still creates the general composite pipeline and additionally
creates shadowEdges. Keep only the pointer change.

Measure elapsed CLOCK_MONOTONIC time around the native Dawn calls in
a temporary service. Buffer records and print after the second flip.
Sum calls taking at least 100 microseconds through the first present,
excluding the enclosing wire handler. Values in milliseconds for one
Pi OS restart each. The rows are in trial order.

| Setup | Shader modules | Render pipelines | Queue submissions | Present | Home log to KMS 1 |
|---|---:|---:|---:|---:|---:|
| Control | 62 | 807 | 831 | 31 | 1722 |
| Deferred pointer and early rail | 49 | 766 | 730 | 43 | 1581 |
| Deferred pointer | 44 | 709 | 703 | 37 | 1538 |

These are host call durations. Queue submission includes work the
driver can defer to first use. It does not measure GPU execution in
isolation. In the control the blur pipeline alone cost 119 ms.
Two submissions in pointer preparation cost 180 and 90 ms, but the
first submission of the scene became more expensive when it took
over the first use of shared pipelines. Rotation submission and
completion took 2.2 and 1.6 ms inside the control present. Some
setup overlaps Home startup, so the columns do not sum to the gap.

Repeat without instrumentation, once each in reverse order, in
seconds from the Pi OS restart message.

| Setup | OS handoff | Home log | KMS 1 | KMS 2 | Home log to KMS 1 |
|---|---:|---:|---:|---:|---:|
| Deferred pointer | 7.155 | 9.685 | 11.226 | 11.359 | 1.542 |
| Control | 7.154 | 9.650 | 11.379 | 11.496 | 1.729 |

Immediately after each uninstrumented boot, repeat the
[local restart](pi5-warm-restart.md) three times. From the KVM
command to KMS 1 the times were 2.864, 2.857, 2.915 s with deferred
preparation and 3.083, 3.091, 3.054 s in the control. Alt-Space at
the first flip opened Skyview on all six restarts and all five Pi OS
trials. Home and Skyview screenshots taken afterwards matched across
the five boots. The Goodix driver logged an initial I²C failure
(−121) in all five. Bedrock found the multitouch device on retry
before Home in each case. Input here was KVM or paired Ethernet.

After the third local restart, send two paired Ethernet mouse moves,
then a tap. Measure from sending each event until the first increase
in the flip counter, polling with a 5 ms sleep. One sequence per boot,
including network round trips. The first mouse move took 238 ms with
deferred preparation versus 20 ms in the control. The second took
37 versus 20 ms. The tap took 57 versus 20 ms. This measures a
first-use cost including polling overhead. Physical input latency
remains unmeasured.
Screenshots after each action matched the control. Tapping hid the
pointer and restored the original pixels.
