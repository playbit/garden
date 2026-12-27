# 2026-12-26, booting and recovering the editable Pi desktop

M2 persistence, G4 source activation and M7 startup. Can the Pi get back
to a working Home on its own when the selected source build never shows
a frame? Can a person still prepare another revision after recovery?

## Hardware and failures

8 GiB Pi 5, Active Cooler, microSD, Touch Display 2 on DSI1 at 1280 × 720,
Openterface keyboard and Debug Probe at 115200 baud. Boot the paired
`pi5-kms PI5_STORE=installed PI5_DEBUG=1` build on 2498fd91e with this
change. Linux 7.3.10-garden-pi5, 4 KiB pages, native EL0 without nesting,
GLES via Dawn and V3D. Keep the original EEPROM settings and Pi OS
as the default through both failure tests.

Seed and confirm `sys.garden.main`. Make two disposable copies of the
private profile. In each copy edit the root before its first service
request, then commit, stage and choose the new build without running it.
One calls `panic`, the other sleeps for 90 seconds. Boot each profile
once with the same image through tryboot. Time UART block arrivals on
the Mac from the Garden Linux banner, in seconds.

| Root | First restart | Second restart | Boot good | Restore current | Second KMS flip |
|---|---:|---:|---:|---:|---:|
| Panic | 1.522 | 2.082 | 2.327 | 4.007 | 4.108 |
| Sleep | 21.155 | 41.829 | 42.283 | 43.911 | 44.012 |

Both runs stayed in Linux. Init restored current after the first KMS
flip. Both recovered Home screenshots matched the untouched profile
byte for byte. Both reported two flips and zero copies before capture.
After the timeout case, request local review of the failed source
from Home, then use F12 and F11 on the KVM. The Pi reached the
prepared build review.
Close without choosing it. Both paired reboots returned to Pi OS.

## Select from the Pi

Start again from the untouched profile. Stage the same image for the
standalone recovery test. In Home, use Sources, the namespace editor
and its on-screen keys to change `sys.home.frame.BAR` from 24 to 32.
Save and commit on the Pi. Request local review from This instance.
The paired client sent the touches. The KVM provided F12, F11 and
F10 for physical review, preparation and selection.

The native G compiler reported 1.864 s for the root and 2.782 s for
Home. The two UART review messages around preparation were 8.116 s
apart. The Mac supplied neither the edited source tree nor its binary.
Return to Pi OS, boot the staged configuration again, verify the Pi OS
kernel with argument 71 and tryboot 1, enable and shut down.

## Cold start and recovery

Disconnect USB-C power for ten seconds and reconnect once. UART showed
`power-on-reset 1` and the standalone `garden/garden8.img`. These
are estimates from UART block arrivals relative to the firmware's
`Starting OS` timestamp on one boot. They do not measure panel light
or input latency.

| Milestone | Seconds from firmware startup |
|---|---:|
| OS handoff | 7.513 |
| Linux banner | 7.552 |
| Edited current, attempt 1 | 8.612 |
| Goodix multitouch | 8.655 |
| Home on screen message | 9.053 |
| First KMS flip | 10.040 |
| Current copied to good | 10.078 |
| Second KMS flip | 10.174 |

Before screenshot capture, the panel reported two flips and zero
copies. At x = 150 the title bar separator moved from row 31 to 39.
The top of the My Garden label moved from y = 8 to 12.

Reboot from Garden into Raspberry Pi OS. Verify kernel
`6.18.39+rpt-rpi-2712`, argument 71, tryboot 0, both image checksum
lists and the byte-identical saved Pi OS configuration. An ordinary
reboot selected the same edited current, already confirmed. The first
and second flips arrived 2.464 and 2.580 s after the Linux banner.
Leave the paired client disconnected. The watchdog helper confirmed
the display on its own after three minutes. Only then connect and
capture Home. The PNG matched the edited cold boot byte for byte.

## Host control

M5 Max MacBook Pro, macOS 27.2, 16 KiB pages, Garden VM with Linux
7.3.3, 4 KiB pages and EL0 cells without nesting. One run of
`background=1 ./run.sh incognito=1 _build/tests/hello.bin` per build.
One million NOPs per mode measured 1,432 ns synchronous and 7 ns
batched before, 1,577 ns and 10 ns after. Both exited zero. These
single runs under variable host load cannot establish a speed change.
