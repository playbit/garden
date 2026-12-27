# 2026-12-26, Pi 5 input discovery and time to first flip

M7 acceptance 10, compositor startup, and M5 input delivery. The
[KeyMod experiment](pi5-keymod-startup.md) implicated four USB HID
interface opens in a stall after GPU configuration. Keep the same
hardware and default Linux USB polling policy throughout this run.

## Procedure

8 GiB Pi 5, Active Cooler, Touch Display 2 at 1280 × 720, SD,
Linux 7.3.10-garden-pi5, 4 KiB pages, EL0 on hardware without
nesting. Native Dawn GLES, Mesa 26.2.8, V3D 7.1.7.0. Leave the
Openterface KVM connected. A single 115200 baud Debug Probe reader
on a MacBook Pro M5 Max records UART arrival times.

Build `pi5-kms PI5_STORE=installed PI5_DEBUG=1` at 937c37053
and again with each Bedrock change. Use the same kernel bytes,
command line and normal GPU service. Give each version its own
temporary store seeded with the same desktop source. The generated
platform IDs and installed root hashes differ. Boot once through
`tryboot` from Raspberry Pi OS per sample. After the paired link
comes up, collect GPU stats before requesting any screenshots.
Capture Home, send Alt-Space through the KVM, capture Skyview,
send Escape and capture Home again. Reboot to Pi OS between runs.

- **Before** runs each delayed scan on the main thread with the lock.
- **Unlock** is a diagnostic build. It drops the lock during device
  discovery but still occupies the main thread that delivers GPU
  wakeups. Its first composition followed the final KeyMod node.
- **Worker** keeps the first scan at startup and runs the bounded
  follow-up scans on a separate thread. Device opens and capability
  queries run outside the lock. The thread takes the lock to publish
  an initialized device and add it to epoll.

## Pi results

Rows in boot order, in ms. The Debug Probe timestamps the Linux
banner and first flip from the Pi OS restart message. Four columns
start at the banner itself. The last two use the service's own
`CLOCK_MONOTONIC` readings when the panel acknowledges each flip.
Compare intervals within one clock.

| Scan | Restart → Linux | Linux → composed | Linux → last KeyMod | Linux → flip 1 | Linux → flip 2 | Restart → flip 1 | Service 1 | Service 2 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Before | 7131 | 2163 | 2074 | 2812 | 2932 | 9943 | 2474 | 2591 |
| Unlock | 7112 | 2125 | 2105 | 2745 | 2844 | 9856 | 2411 | 2511 |
| Worker | 7132 | 1866 | 2059 | 2482 | 2600 | 9614 | 2149 | 2266 |
| Worker | 7201 | 1929 | 2090 | 2564 | 2681 | 9764 | 2232 | 2348 |
| Before | 7112 | 2104 | 2056 | 2736 | 2852 | 9848 | 2404 | 2520 |
| Before | 7214 | 2144 | 2078 | 2773 | 2890 | 9987 | 2440 | 2556 |
| Worker | 7113 | 1912 | 2080 | 2553 | 2669 | 9666 | 2220 | 2336 |

Three boots per version, excluding the diagnostic build. Median
Linux to first composition fell from 2,144 to 1,912 ms. On every
worker boot it finished before the last KeyMod node, reversing
the order on all three baseline boots. The median Home log to
first flip interval fell from 1,154 to 952 ms.

Linux to first flip fell from 2,773 to 2,553 ms at the median,
a 220 ms reduction. The second flip moved from 2,890 to 2,669 ms.
The service clock independently showed a 220 ms reduction in median
first flip time. Restart to first flip fell from 9,943 to 9,666 ms.
The median restart to Linux interval was 7,131 vs 7,132 ms. The
median of total times can differ from the sum of stage medians.

On all seven boots the first Goodix probe failed and the retry
registered multitouch. The board power button and all five KeyMod
nodes registered. All three PNGs matched their counterparts byte
for byte. The service reported two flips and zero readbacks before
the first capture. The first flip can be a clear. These are reboot
measurements with no optical timing, cold power-on or finger test.

## Host control

MacBook Pro M5 Max, macOS 27.2, 16 KiB host pages. Garden VM,
Linux 7.3.3, 4 KiB pages, EL0 cells, no nested VM.
Run `background=1 ./run.sh incognito=1 _build/tests/hello.bin`
with one million NOPs each way. Synchronous and batched ns/op
were 1,810 and 9 before, 1,652 and 10 with the change. Repeating
the latter after a comment edit with an identical Bedrock binary
gave 1,616 and 8. This headless control runs without discovery.
These samples give no estimate of a change in ring performance.
