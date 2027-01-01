# 2027-01-01, Pi 5, start the display while Linux discovers the SD card

G4 recovery and M7 acceptance 10. On the [compressed loader's cold
boot](pi5-firmware-payload.md), 1.150 s passed between the Linux version
line and Bedrock opening the shared desktop. The raw probe capture put
Bedrock's first message 915 ms into that interval. The framebuffer
message came 229 ms later, then the shared desktop message after 6 ms.

Use the same physical Pi 5, 8 GiB, 4 KiB pages, microSD, Active Cooler,
7-inch Touch Display 2, paired Ethernet, Debug Probe and Openterface.
Native EL0, no nesting. The M5 Max Mac has 16 KiB pages. Linux 7.3.10,
Garden 988d8558e with the same experimental V3D worker and disposable
paths as the loader trial. The independent loader now uses plan version
2. The original cold run used a different desktop. Do not combine
warm and cold observations.

## Where Linux spends the time

In one separate diagnostic boot of the control kernel, enable
`initcall_debug=1` with the usual quiet serial log level. Record monotonic
time in the temporary witness before and after waiting for partition 2
and before and after mounting ext4. Snapshot the kernel log before
starting Bedrock. Print the timings after confirming B, off the
presentation path. These figures use Linux time, which begins counting
about 300 ms after the version line in the probe capture. The two
clocks differ by a few milliseconds around device discovery.

| Event | Linux time (ms) |
|---|---:|
| Unpacking started | 26 |
| Initial ramdisk freed | 151 |
| SD host registered | 222 |
| DSI framebuffer registered | 308 |
| Witness entered | 372 |
| SD partition available | 523 |
| Witness finished mounting ext4 | 630 |
| Witness ready for handoff | 632 |

Linux registered the framebuffer about 215 ms before the SD partition
appeared. With no framebuffer console the first modeset waited for
Bedrock's pan ioctl, after the witness had finished with ext4.
The ILI9881C driver sleeps
for 5, 5, 20, 20 and 120 ms during panel preparation.

## Experiment

Queue a non-forced DRM client restore once RP1 DSI registers its fbdev
client. This starts the panel while the SD request is in progress.
Keep the controller delays, the existing logo write, mode checks,
pan ioctl and touch recovery code. Drain the work before unbind,
suspend or shutdown. Nothing in the work item confirms a bank.

```mermaid
flowchart LR
  D[DSI framebuffer registered] --> P[Start panel]
  S[SD discovery] --> W[Witness mounts ext4]
  W --> B[Bedrock opens fb0]
  P --> L[Logo and pan]
  B --> L
  L --> O[Open shared desktop]
```

Use a disposable installation with a fresh store. Both banks run root
`31ce6b9bfe11`, manifest `36ced165ed50`. Keep A `94f04154791c` unchanged.
Give each B kernel its own prepared copy with both desktop selections
confirmed. Keep the B command, initramfs and normal witness fixed.
Test by Pi OS tryboot. Align host UART arrivals and the KVM write with
the firmware's Starting OS message. As before, timer zero may lag
electrical power application. Send Alt-Space after frame two and check
Skyview and Home separately over Ethernet.

## Warm results

Times in milliseconds. The first four columns after the kernel name
are elapsed from the Linux version line. The last three use firmware
timer zero. The diagnostic boot above is excluded.

| B kernel | Bedrock | fb0 | Shared desktop | First frame | Home | Host key | Visible response |
|---|---:|---:|---:|---:|---:|---:|---:|
| Control 4e5f79ba45c4 | 931 | 1159 | 1165 | 2492 | 9426 | 9611 | 9642 |
| Prototype 8a2a7460ed13 | 935 | 943 | 957 | 2287 | 9206 | 9384 | 9405 |
| Prototype 8a2a7460ed13 | 934 | 944 | 949 | 2304 | 9202 | 9379 | 9402 |
| Control 4e5f79ba45c4 | 965 | 1181 | 1187 | 2597 | 9534 | 9710 | 9733 |
| Final 4593deb8b02b | 956 | 964 | 969 | 2357 | 9284 | 9465 | 9501 |
| Final 4593deb8b02b | 937 | 945 | 950 | 2359 | 9257 | 9416 | 9446 |

The display interval fell from 216–228 ms to 8 ms on both final boots.
Linux to the shared desktop averaged 1,176 ms for the controls and
959.5 ms for the final patch. Only two observations each. After the
shared desktop line, another 1,388–1,409 ms passed before the final
kernel's first presentation, including 907–945 ms after init started
the G root. The remaining variation includes touch discovery and work
after the desktop opened. The fastest final warm response was 1.446 s
over the 8 s target. No new power-on measurement.

The prototype used `system_unbound_wq`, which Linux 7.3.10 marks
deprecated. The [patch](../../host/pi5/loader/early-panel.patch) uses
`system_dfl_wq`. The warning for `rp1dsi_enable_fb` disappeared. A later
workqueue warning also seen on the controls maps to the Ethernet
driver's `macb_tx_lpi_work_fn` in the corresponding System.map.

Measure the display interval from the first Bedrock message to the
framebuffer message. This includes the logo, mounts and setup around
the pan. The shared desktop line reports the verified bank header.
The store's own opening diagnostic follows it. For serial lines
interrupted by Goodix messages, use the first byte of the split line.
The Goodix driver can still fail its first probe. Bedrock retried
and reported multitouch on every measured boot.

On all six measured warm boots, the watchdog was active, the logo
check passed and the witness rearmed B after frame two. Home and
Skyview each matched their control screenshots byte for byte.
After testing, we verified the original store and installation key in
place, restored `config.txt` and `tryboot.txt`, verified the Raspberry
Pi OS recovery copy and removed the disposable profiles. The original
selector confirmed B `d5c007bf9ef8` and Home showed My Garden again.

The independent loader and the early display patch remain experiments.
The kernel can light the panel before Bedrock writes the logo. The
automated checks cannot tell whether a user sees a brief blank panel
or a partial logo. Check the display and the physical two-corner
gesture from cold before considering default use. These runs do not
exercise suspend or device removal.
