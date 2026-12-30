# 2026-12-29, Raspberry Pi 5, Source startup after Run Snapshot

M7 item 10 and G4 recovery. Raspberry Pi 5 with 8 GiB, Active Cooler,
microSD, Touch Display 2 at 1280 × 720 and Dawn GLES on V3D. Garden Linux
`7.3.10-garden-pi5-shared`, 4 KiB pages, native EL0 without nesting.
MacBook Pro M5 Max, macOS 27.2, 16 KiB host pages.

The [installation grant comparison](https://github.com/playbit/garden/pull/989) found a
322 ms first-frame penalty after running an edited Tide Clock. Both
images here use the direct grant from that branch. The measurements
precede integration with main. The control is 00aa31d8a. The second
image, 92dd26196, adds [run checks](../store.md) to that code.

## Saved startup

The median Source announcement moved forward 380 ms and the first
displayed Home frame moved forward 354 ms. In the optimized series all
three saved runs reached Home within the time of the one fresh run.
One fresh sample per image is too few to resolve a smaller residual cost.

Times are milliseconds from Linux startup. Each saved row reports
the median and range of three restarts. Reads are MiB.

| Image and store | Source ready | First GPU request | First flip | Reads before request | Reads by flip |
|---|---:|---:|---:|---:|---:|
| Control, fresh | 1276 | 1306 | 2444 | 12.23 | 42.63 |
| Control, saved | 1553 (1438–1581) | 1586 (1475–1643) | 2678 (2570–2724) | 43.03 (42.97–43.04) | 43.03 (42.97–43.04) |
| Run checks, fresh | 1261 | 1290 | 2403 | 12.71 | 42.71 |
| Run checks, saved | 1173 (1096–1183) | 1203 (1127–1213) | 2324 (2237–2349) | 12.32 (12.30–12.75) | 42.32 (42.30–42.75) |

Source used to open the saved program's dependencies to reconcile
its run pin. Renewing filesystem holds also needed the graph to find
the program's blobs. Recording the verified blob IDs with the pin
lets both operations skip that walk on an unchanged store. About
30.7 MiB moved out of the interval before the first GPU request.
By the flip the difference was only 0.7 MiB. From the first observer
sample to the first request, the saved median fell from 690 to 300 ms.

The optimization applies to run-only pins with a matching record.
An older store without one, a change to either graph root or a damaged
record requires the full walk. Opening a store never adds a record.
Launch and collection still check the program independently.

## Reopening the edit

No boot compiled a program. Each initial launch compiled once and
each relaunch used zero jobs. Home captures matched byte for byte.
After launch only the revision label in Sources differed between images.

The first launches took 1004–1083 ms and 1009–1057 ms respectively.
After restart the median launch bounds were 175–223 ms on the control
and 202–252 ms with run checks. The bounds overlap. The roughly 30 ms
shift could reflect work deferred to first use or sampling variation.

## Procedure

Build with `gmake pi5-kms PI5_STORE=installed PI5_DEBUG=1`. Use the same
display observer and debug helper on both images. Redirect the store to a
private test directory. Boot the B kernel directly with camera discovery
off via one-shot trials from Pi OS. Keep the selector, both installed
foundations, their shared profile and the Pi OS recovery files in place.
The timings exclude firmware and the selector.

Run the control series first. For each image, start with a fresh editable
installation. After Home appears, use Sources to change the Tide Clock
caption from `UTC` to `UTC5`, commit, select Show Latest and run the snapshot.
Restart cleanly three times with that profile. Each time, open the same
revision and run it. Bound the launch by the last poll before and the first
poll with the new caption and Sample tides in the window tree.

Read Source's graph announcement from the retained cell log. The Pi's
wall clock starts at zero without host correction. Time the first GPU
request and the first Home KMS flip on Linux's monotonic clock. Sample
whole-device sector counts every 20 ms from display observer startup.
Count reads through the last sample before the first request and through
the first sample at or after the flip.

Bedrock, boot arguments, graphics stack and debug helpers matched. The
shared KV change also rebuilt init and the packaged compiler. Each image
used its matching grants and seed. In the imported trees, only generated
binary references, the Source identity and revision metadata differed.
This compares the two complete builds.

## One late connection

On the third saved trial with run checks, the Mac timed out after
122 seconds waiting for Ethernet. Once connected, it found the expected
test revision. The Pi's monotonic clock placed the start of that Linux
session about 99 seconds after the restart request, compared with about
9 seconds on the other trials. The retained log showed Source at
1176 ms and Home at 2312 ms, with 12.34 MiB read before the first GPU
request and 42.34 MiB by the flip. The edit reopened without compiling.
We recorded that trial separately and repeated it.

### Dec 30 follow-up on Pi OS shutdown

The extra 90 seconds were in the outgoing Raspberry Pi OS session.
Its system journal was volatile, but the ext4 journal on the Pi OS
partition still held [commit timestamps](https://docs.kernel.org/filesystems/ext4/journal.html).
The logout record was at 17:31:45 PST. During the gap the system clock
file changed at 17:32:33 and NetworkManager updated its state at 17:33:16.
The final filesystem commit in that sequence was at 17:33:17.183.

Estimate Linux start from the Mac time of the Run Snapshot tap minus the
Pi uptime sampled just before that launch. Align this with the Mac
timestamp taken just before the restart request. These are approximate
cross-machine intervals. The same calculation on the other four trials
agreed with the Ethernet clock estimates within 2 ms.

| Restart into the run-check image | Request to Linux, s | Last Pi OS commit to Linux, s |
|---|---:|---:|
| Fresh | 9.21 | 7.26 |
| Saved 1 | 9.20 | 7.50 |
| Saved 2 | 9.29 | 7.78 |
| Delayed | 99.14 | 7.50 |
| Repeat | 9.29 | 7.37 |

Pi OS (`6.18.39+rpt-rpi-2712`) had a 90 s default service stop timeout.
That matches the excess, but the timestamps cannot identify a unit or
prove a timeout. NetworkManager can be waiting for other units to stop.

Eight Pi OS recovery restarts on Dec 30 did not reproduce the stall. A
temporary observer sampled active stop jobs without changing shutdown
ordering or timeouts. In five Ethernet trials the link went down after
2.23–2.92 s. In three more trials with the Debug Probe connected, a
marker written to UART immediately before reboot preceded the kernel
restart message by 3.35, 1.90 and 1.87 s. In the final return to protected
Garden B, the same interval took 2.66 s. The selector and Garden Linux
banners appeared 9.70 and 10.94 s after that marker. This return used the
installed two-kernel path. Keep the outgoing OS shutdown interval separate
from firmware time and cold power-on measurements.
