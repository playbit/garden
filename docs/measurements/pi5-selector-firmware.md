# 2026-12-27, Pi 5 selector firmware, time to keyboard response

G4 foundation rollback and M7 acceptance 10. How much time can we
recover before the selector kernel starts, keeping Pi OS recovery?

Use the [selector setup and timing method](pi5-selector-startup.md)
on the same 8 GiB Pi 5, firmware 086b83e3, 4 KiB Linux 7.3.10 pages,
native EL0, no nesting, 16 KiB M5 Max host pages. Use the same A,
B, shared desktop, SD card and selector, with the KVM attached.
Keep the original EEPROM settings throughout. Run one restart per
row, in order. The one-shot runs use the ordinary B command, full
verification and ticket, and reset marker 73. On the second KMS
flip send Alt-Space over USB, then verify Skyview and Home after
Escape over Ethernet.

## Restart measurements

All times in ms. The first two columns are intervals. The last three
start at the Pi OS restart line on the probe. The third flip measures
a keyboard response. These are warm boots.

| Settings | Read settings to start of archive load | Archive loaded to kernel load | Firmware handoff | First flip | Third flip |
|---|---:|---:|---:|---:|---:|
| Skip camera discovery | 246 | 590 | 6390 | 11262 | 11479 |
| Original | 865 | 601 | 7062 | 11966 | 12198 |
| Skip camera discovery | 245 | 601 | 6460 | 11309 | 11525 |
| Also skip HAT and PoE probes | 247 | 591 | 6429 | 11268 | 11502 |
| Skip camera discovery and premerge V3D and DSI | 246 | 360 | 6214 | 11004 | 11236 |
| Ordinary protected boot, skip camera discovery only | 246 | 590 | 6447 | 11294 | 11527 |
| Ordinary protected boot, original restored | 863 | 587 | 7059 | 11949 | 12182 |

The stock Pi OS settings enable camera discovery. Adding
[`camera_auto_detect=0`](https://www.raspberrypi.com/documentation/computers/config_txt.html#camera_auto_detect)
to the active selector section recovered 617–620 ms before the archive
read. On the ordinary pair, the response came 655 ms sooner. The
deployed kernels have no camera support. The explicit DSI
overlay, Goodix discovery, Active Cooler parameter and watchdog remain.
Keep camera discovery unchanged on Pi OS and retained A.

Adding `force_eeprom_read=0` and `disable_poe_fan=1` did not improve
either interval. Leave those defaults alone. The
[premerged tree](pi5-firmware-startup.md#one-shot-firmware-trials)
saved another 230–241 ms. It depends on the installed Pi OS device
tree and overlays. Keep it out of the installation. The early firmware
fan sample was only 204 RPM on that run versus 5971–6306 on the
others. These are startup samples at different points in fan spin-up.

Two setup attempts are excluded. The qualification command expects
an empty ticket, so the selector declined the confirmed record. The
next boot cleared marker 74 in Pi OS. Neither presented Home.

After the ordinary camera trial, the recovery path booted Pi OS.
Restore and verify the original config.txt and tryboot.txt hashes,
the saved Pi OS configuration, both shared images and the B ticket.
The final restart selected B and confirmed the ticket. All seven
Skyview and Home captures matched the selector baseline byte for byte.

## The first five seconds

Anchor probe times to the firmware's own handoff time to remove the
host's restart offset. Across the seven runs, BOOTSYS appeared at
1044–1107 ms. The first SDRAM message arrived at 1214–1279 ms,
the two RP1 firmware load messages at 1903–1973 and 3048–3120 ms,
and BOOTLOADER at 4233–4305 ms. These are markers, not exclusive
timings for RAM or RP1. The firmware selected SD at 4410–4482 ms
and logged the SD host 531–534 ms later. The first slash-prefixed
config or tryboot read came at 5174–5245 ms.

The [prior EEPROM experiment](pi5-cold-boot.md#usb-keyboard-wait)
saved about 520 ms in that SD interval by disabling the
[network install keyboard wait](https://www.raspberrypi.com/documentation/computers/raspberry-pi.html#NET_INSTALL_KEYBOARD_WAIT).
No EEPROM writes in this series. Even subtracting 520 ms from the
fastest 6197 ms firmware handoff would leave 5677 ms before any
Linux kernel starts. That subtraction is an estimate. The last
[measured cold start](pi5-selector-startup.md#physical-cold-start)
with protection predates the camera change.
