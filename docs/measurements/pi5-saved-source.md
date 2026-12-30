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
9 seconds on the other trials. Without a firmware trace we cannot tell
what happened in that interval. The retained log showed Source at
1176 ms and Home at 2312 ms, with 12.34 MiB read before the first GPU
request and 42.34 MiB by the flip. The edit reopened without compiling.
We recorded that trial separately and repeated it.
