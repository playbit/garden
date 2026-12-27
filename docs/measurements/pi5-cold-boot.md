# 2026-12-26, Pi 5 cold start to a keyboard response

M7 acceptance 10 and M5 input delivery. Home responded to Alt-Space
about 8.81 s into one physical cold start. Firmware alone took 6.14 s,
already 1.14 s over the five-second goal.

## Setup

Use the [firmware startup](pi5-firmware-startup.md) setup. The 8 GiB
Pi 5 had an Active Cooler, microSD, Touch Display 2 on DSI1 at
1280 × 720 and Openterface on HDMI and USB. Garden ran native EL0
without nesting on Linux 7.3.10-garden-pi5 with 4 KiB pages and Dawn
GLES on V3D. The M5 Max MacBook Pro ran macOS 27.2 with 16 KiB pages.

Use the final one-shot payload from that experiment with a private
installed store, a 7,424,008-byte raw kernel, a 10,861,313-byte archive,
`max_framebuffers=0` and the experimental merged device tree with
cooling enabled. For the cold start select it from `config.txt` with
the Pi OS recovery marker. Temporarily add `NET_INSTALL_KEYBOARD_WAIT=0`
to EEPROM release 086b83e3. Keep SD first and UART enabled.

## Cold start

Halt the board, disconnect USB-C power for ten seconds and reconnect.
The firmware reported `power-on-reset 1`. Anchor the timeline to the
firmware's `Starting OS 6137 ms` and add signed differences between
Debug Probe receive timestamps on the Mac at 115200 baud. Times are
estimates from the board timer. Cable insertion and panel light output
were outside the measurement. UART buffering limits precision.

| Event | Elapsed ms |
|---|---:|
| BOOTSYS | 1,013 |
| BOOTLOADER | 4,181 |
| SD selected | 4,352 |
| First SD host message | 4,367 |
| Read config.txt | 4,558 |
| Start loading archive | 4,840 |
| Start loading kernel | 5,729 |
| Firmware handoff | 6,137 |
| Linux banner | 6,176 |
| Goodix multitouch discovered | 7,251 |
| Home logs on screen | 7,694 |
| First KMS flip, possibly a clear | 8,664 |
| Second KMS flip | 8,780 |
| Send Alt-Space via USB KVM | 8,789 |
| Third KMS flip | 8,814 |

The third flip followed the key by about 25 ms. Later, over paired
Ethernet, verify the Skyview tree and screenshot, send Escape and
verify Home. Both screenshots matched the one-shot reference byte
for byte. This tests an early keyboard response. The earliest usable
touch time remains unmeasured.

The preceding power cycle retained only Garden's Linux monotonic
timestamps. The first two flips occurred at 2,149 and 2,266 ms on
that clock, versus 2,158 and 2,274 ms on the traced boot. Both
reported zero framebuffer copies. These readings have a different
origin from the firmware timer. Only one cold boot has a full trace.

## USB keyboard wait

Measure the same two UART messages before any Garden configuration
is read. Count only boots with both markers and an OS handoff.

| EEPROM setting | Boots | SD selected to first SD host message |
|---|---:|---:|
| Original | 10 warm | 531–536 ms |
| Wait disabled | 3 warm, 1 cold | 13–15 ms |
| Original restored | 1 warm | 533 ms |

USB hub and HID enumeration disappeared from this interval during the
trial and returned after restoration. The gap shrank by about 0.52 s.
The earlier one-shot restart took 9.49 s to the response. The reset
type and boot selection differed, so the full difference cannot be
attributed to the EEPROM setting.

Return to Pi OS through Garden recovery. After writing the original
settings, boot Pi OS and compare EEPROM readback with the saved bytes.
Verify the original standalone and one-shot files against their
checksums. The trial setting and merged tree are absent from both.
