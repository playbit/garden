# 2026-12-26, Pi 5 firmware handoff and first input response

M7 acceptance 10 and M5 input delivery. The [input discovery
trial](pi5-input-discovery.md) left 7.132 s between the Pi OS
restart message and the first Garden Linux banner. How much of that
time precedes the first Garden setting? How soon can Home act on a key?

## Setup and endpoints

8 GiB Raspberry Pi 5 with Active Cooler and Touch Display 2 on DSI1,
1280 × 720 landscape, microSD, Openterface KVM on HDMI and USB.
Firmware 086b83e3, SD first, UART enabled. Linux 7.3.10-garden-pi5,
4 KiB pages, EL0 on hardware, no nesting. Native Dawn GLES on V3D.
Build `pi5-kms PI5_STORE=installed PI5_DEBUG=1` with a private
installed store per software revision. The existing standalone slot
on this board had an older 86 MB archive. The trials used the new
10.86 MB archive.

A continuous Debug Probe reader on an M5 Max MacBook Pro, macOS
27.2, 16 KiB pages, timestamps received blocks at 115200 baud.
For reboot measurements start at the Pi OS restart message.
Observe the first two KMS flips. The first can be a clear. On the
early input trials send Alt-Space through the physical KVM on the
second flip and time the third. Later, over paired Ethernet, check
the Skyview tree and capture it, send Escape and verify Home.
UART buffering and scanout limit precision. The third flip is a
response marker, not a measurement of the first possible input or
light from the panel.

## One-shot firmware trials

One sample per row on 7b3bf1140. Times in ms. The first three
intervals use arrival times within the firmware log. Linux and both
flips are elapsed from the restart message.

| Trial | Config read → archive load | Archive read complete → kernel load | Kernel load → OS handoff | Linux | Flip 1 | Flip 2 |
|---|---:|---:|---:|---:|---:|---:|
| Stock | 461 | 630 | 408 | 7132 | 9709 | 9825 |
| Skip firmware framebuffer | 295 | 620 | 402 | 7005 | 9563 | 9679 |
| Also gzip kernel | 294 | 618 | 459 | 7068 | 9552 | 9669 |
| Raw kernel, skip framebuffer, merge overlays | 294 | 361 | 402 | 6762 | 9192 | 9309 |

The first run read both HDMI EDID blocks and chose 1080p.
`max_framebuffers=0` skipped that work. Keep this change in the
DSI KMS configuration. Gzip reduced 7,424,008 bytes to 3,260,228
but the kernel load through handoff interval grew by 57 ms compared
with the same settings and raw image.

For the merged tree, use Pi OS `dtmerge` on the installed Pi 5 B
device tree with cooling fan enabled, then the Pi 5 V3D and 7-inch
ILI9881 overlays with `invx` and `swapxy`. Select it for Garden only.
This saved 259 ms between the archive and kernel reads in the
matched pair. It also happened to avoid one Goodix retry. The tree
depends on the installed firmware files, so keep it experimental.

## Before Garden can select a setting

Repeat with 891a6cdad, the merged tree and an explicit cooling fan
parameter. One boot with the original EEPROM settings. The times
below are elapsed ms from Pi OS restart. The firmware reported
6,735 ms at handoff, within 8 ms of the host.

| UART marker | Elapsed | Since prior marker |
|---|---:|---:|
| BOOTSYS | 1116 | 1116 |
| Initialising SDRAM | 1288 | 172 |
| RP1 firmware load 0 | 1979 | 691 |
| RP1 firmware load 1 | 3113 | 1134 |
| BOOTLOADER | 4299 | 1186 |
| SD selected | 4475 | 176 |
| First SD host message | 5011 | 536 |
| Read tryboot.txt | 5184 | 173 |
| Load archive | 5478 | 294 |
| Archive read complete | 5959 | 481 |
| Load kernel | 6340 | 381 |
| Kernel read complete | 6669 | 329 |
| Starting OS | 6743 | 74 |
| Linux banner | 6782 | 39 |
| KMS 1 | 9345 | 2563 |
| KMS 2 | 9461 | 116 |
| KMS 3 after Alt-Space | 9494 | 33 |

The [firmware notes](https://github.com/raspberrypi/rpi-eeprom/blob/master/firmware-2712/release-notes.md)
describe overlapping RP1 and memory initialization. Gaps between
messages cannot assign time exclusively to either component.
SD was first in the boot order. The firmware enumerated the USB hub
and HID keyboard between SD selection and the first SD host log.
