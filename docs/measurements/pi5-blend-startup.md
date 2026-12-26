# 2026-12-26, Pi 5 group blending at startup

M7 acceptance 10. Preserve the compositor's output on a 1280 × 720 display while
reducing the time to first presentation. Compare c319901d4 with the
same painter using a single texel load for an aligned group picture
on compact adapters. Both paths use the same blend equations. The
new path omits the image filter, rounded coverage and the quad's
antialiasing margin. A first attempt kept the margin and changed
434 pixels at y = 31 on Home. Exclude that version from comparisons.

Use the [first presentation procedure](pi5-first-frame.md) on the
8 GiB Pi 5 with Active Cooler, Touch Display 2, SD, Linux
7.3.10-garden-pi5, 4 KiB pages, native EL0, no nesting. Native Dawn
GLES on V3D 7.1.7.0 with Mesa 26.2.8. MacBook Pro M5 Max, macOS
27.2, 16 KiB pages. Keep one Debug Probe reader open at 115200 baud.
Use paired Ethernet for input, screenshots and reboot. Each build
uses its own installed development store. Keep Pi OS as recovery.

## What the GPU service spent time on

For one boot each, time native calls through the first present and
print the buffered trace after the second flip. Milliseconds, rounded.
The blend column is included in pipelines. The next submission is
included in submissions. Submission time can include deferred driver
work and waiting for the GPU.

| Picture shader | Modules | Pipelines | Blend pipeline | Submissions | Next submission after blend creation | Present |
|---|---:|---:|---:|---:|---:|---:|
| composite | 46 | 708 | 158.4 | 704 | 297 | 41 |
| compositePixel | 43 | 589 | 47.5 | 412 | 20 | 29 |

The remaining large pipeline costs on this run were outlineInk
(132 ms), solidBox (128 ms) and imageBox (115 ms). A scaled or
rounded group can still require the general pipeline later.

## From reboot to first KMS

Subtract the host timestamp of the Pi OS restart message from the
first byte of each UART marker. A flip can be a clear. After paired
control returned, compare Home, send Alt-Space, compare Skyview,
send Escape and compare Home again. The captures test the settled
images. The timings measure neither power-on nor touch response.

Trial order, in seconds. Retry means the kernel could not read the
Goodix ID in 25 attempts. Bedrock probed again after the display
came up. The input log identified the touchscreen on every boot.

| Service | Shader | Retry | Linux | Display | Home log | KMS 1 | KMS 2 | Home log to KMS 1 |
|---|---|---|---:|---:|---:|---:|---:|---:|
| Timed | General | No | 7.171 | 8.108 | 8.706 | 10.309 | 10.480 | 1.603 |
| Timed | Aligned | Yes | 7.183 | 8.732 | 9.684 | 10.749 | 10.869 | 1.065 |
| Normal | Aligned | No | 7.185 | 8.117 | 8.807 | 10.017 | 10.133 | 1.210 |
| Normal | General | Yes | 7.199 | 8.752 | 9.748 | 11.202 | 11.351 | 1.454 |
| Normal | General | Yes | 7.198 | 8.734 | 9.656 | 11.117 | 11.267 | 1.461 |
| Normal | Aligned | Yes | 7.096 | 8.616 | 9.543 | 10.615 | 10.733 | 1.072 |

Compare the final two boots, both with a retry and no service
instrumentation. From Home's log to the flip the saving was 389 ms
(27%). Linux to first flip fell from 3.919 to 3.519 s. Another
102 ms of the reboot difference preceded Linux. The compositor's
own first present message came at 2.903 and 2.918 s on its cell
clock respectively, before the KMS acknowledgement. The saving
shows up downstream of the compositor. One pair cannot establish
the distribution.

On the two normal aligned boots the
interval from Linux to Bedrock display was 0.932 s without a retry
and 1.520 s with one. The driver spent 628 ms between its first
failed ID read and giving up on the last boot.

The three captures on each boot matched the corresponding control
PNG byte for byte. In a separate Garden VM on the Mac, force both
paths on the same group with fractional opacity over transparent
and translucent pixels. All 17 non-normal modes matched in every
binary16 channel. The scene scopes test passed with and without
the compact blend path forced.

## Before Linux

On the first normal aligned boot the firmware reported 7139 ms at
handoff. The host saw 7.147 s. Board firmware 086b83e3 (May 26,
2026) had BOOT_UART=1 and BOOT_ORDER=0xf461. SD was first and
succeeded. Compare the next reboot from Garden into Pi OS.

| UART marker | Pi OS to Garden, s | Garden to Pi OS, s |
|---|---:|---:|
| BOOTSYS | 1.122 | 1.018 |
| Initialising SDRAM | 1.292 | 1.188 |
| RP1 FW load 0 | 1.984 | 1.887 |
| RP1 FW load 1 | 3.120 | 3.035 |
| BOOTLOADER | 4.305 | 4.219 |
| Boot mode SD | 4.482 | 4.396 |
| USB HID registered | 4.864 | 4.778 |
| First SD HOST | 5.015 | 4.928 |
| Read tryboot.txt or config.txt | 5.191 | 5.106 |
| Starting OS | 7.147 | 9.177 |

The 3.18 s from BOOTSYS to BOOTLOADER appears on both paths.
The [Pi 5 firmware release notes](https://github.com/raspberrypi/rpi-eeprom/blob/master/firmware-2712/release-notes.md)
describe RP1 firmware loading during DDR initialization. The serial
markers cannot attribute the whole interval to either device.

USB enumeration overlaps the 0.533 s between SD selection and the
first SD host message. The [network install keyboard wait](https://www.raspberrypi.com/documentation/computers/raspberry-pi.html#NET_INSTALL_KEYBOARD_WAIT)
can be disabled at the cost of the Shift shortcut. The nominal
900 ms is no prediction of savings here. No EEPROM settings changed.

On this same Garden boot HDMI0 selection through HDMI1 selection
took 139 ms with a sink on HDMI0. Reading the 10.86 MB initramfs
took 479 ms, then 610 ms passed before the 7.42 MB kernel read
took 329 ms. That intervening time includes device tree overlays
and a fan speed report. These are elapsed intervals on UART and
can include logging. The bootloader first read the trial configuration
after five seconds, before Garden code could run.
