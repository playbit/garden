# 2026-12-29, Pi 5 installation grants, boot reads and launch latency

M14 Linux compiler service retirement. Raspberry Pi 5, 8 GiB, Active
Cooler, microSD and Touch Display 2 at 1280 × 720. Garden Linux
`7.3.10-garden-pi5-shared`, 4 KiB pages, native EL0 without nesting.
Dawn GLES on V3D. MacBook Pro M5 Max, macOS 27.2, 16 KiB host pages.

## Three paired rounds on ae23c3ed5 and 8d9f9a8c2

Removing the Linux compiler service reduced median microSD reads by
0.41 MiB on a fresh store and 0.59 MiB with a saved run. The direct
grant read less in all six pairs. We found no consistent change in
time to Home. With the direct grant, the median first KMS flip came
15 ms later on a fresh store and 25 ms later with a saved run. Both
medians fell within the control ranges.

Each entry gives the median (minimum–maximum). Home, reads and memory
use three boots per row. Source uses the two boots per row with cell
log timestamps. Times are in ms on the Pi's Linux clocks.

| Store and image | Source | Home flip | SD reads, MiB | AnonPages, MiB |
| --- | ---: | ---: | ---: | ---: |
| Fresh, service | 1182 (1171–1192) | 2304 (2274–2378) | 41.68 (41.38–41.88) | 41.7 (41.0–42.0) |
| Fresh, direct | 1216 (1203–1230) | 2319 (2308–2340) | 41.27 (41.27–41.27) | 41.0 (40.9–42.0) |
| Saved run, service | 1513 (1445–1582) | 2616 (2590–2719) | 41.93 (41.48–41.96) | 42.0 (41.9–42.6) |
| Saved run, direct | 1535 (1520–1550) | 2641 (2586–2674) | 41.34 (41.34–41.38) | 42.0 (40.9–42.6) |

Saving a run added 312 ms to the median first flip with the service
and 322 ms with the direct grant. The delay was already apparent at
Source. All twelve boots reached Home without a compiler job. Home
and Skyview captures matched pixel for pixel across the twelve boots.

### Edited Tide Clock

Each launch interval bounds when the edited caption and Sample tides
appeared in the window tree after tapping Run Snapshot. The table
gives the median of the three lower bounds and the median of the
three upper bounds. Each first launch used one job. Every relaunch
after reboot used zero.

| Launch | Service, ms | Direct grant, ms |
| --- | ---: | ---: |
| First after edit | 1014–1081 | 1028–1076 |
| After clean restart | 194–237 | 202–254 |

The observed editable initramfs shrank from 11,382,043 to 11,350,465
bytes. Dropping the native compiler as well brought it to 10,666,902
bytes. The last variant keeps the compiler digest and clears the manifest
flag for its presence.

## Workload and clocks

Compare ae23c3ed5 (Linux service present) with 8d9f9a8c2 (direct grant).
The proposed control ca835beca changes only tests and documentation
from ae23c3ed5. With the same generated program list, the two control
trees produced identical commands for
`gmake -n -o _build/programs.mk pi5-kms PI5_STORE=installed PI5_DEBUG=1`.
Only ae23c3ed5 ran as the physical control.

Between the measured builds the only change under `src/` is a linker
comment. Both use the same display service observer and paired debug helper.
Build with `gmake pi5-kms PI5_STORE=installed PI5_DEBUG=1`
and redirect the test store paths to private disposable directories.

In each round we booted both images from their own initial seeds,
edited and committed the Tide Clock caption from `UTC` to `UTC5` in
Home, selected Show Latest and ran the snapshot. We then rebooted
each image with its own store and key and ran the same revision.
Rounds one and three ran service, direct, service, direct. Round two
ran direct, service, direct, service. All twelve warm restarts used
the same installed B kernel through one-shot boots with camera
discovery off. These figures exclude the selector, the single-kernel
experiment and the change to Source's validation of saved runs.

The display service recorded the first flip on Linux's monotonic clock.
The Mac could not reopen the Debug Probe after the first round. In
rounds two and three we read the timestamp of Source's graph
announcement from the cell log over Ethernet. The Pi's wall clock
started at zero without host time correction. We counted native jobs
on UART in round one and in the retained cell logs thereafter.

We sampled Linux memory totals and microSD sector counts every 20 ms
for 144 samples from inspector startup. Reads cover the first sample
through the first sample at or after the first flip. They exclude
firmware and initramfs reads. AnonPages is system-wide.

## First round only, including firmware and keyboard timing

A single Debug Probe reader timed UART messages. The first four
columns start at the Pi OS restart message. The last two start at the
Linux banner. All times are in ms. Serial buffering and different
time origins preclude pooling these with the on-device readings above.

We sent Alt-Space over USB after frame two and verified Skyview after
frame three. The Skyview interval includes USB input and Mac scheduling.
In the repeats we checked the shortcut later, outside the timed interval.

| Store and image | Linux | Source | Home | Skyview | Linux to Source | Linux to Home |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Fresh, service | 7114 | 8694 | 9821 | 10154 | 1579 | 2706 |
| Fresh, direct | 7120 | 8646 | 9754 | 9954 | 1525 | 2634 |
| Saved run, service | 7113 | 8917 | 10056 | 10269 | 1805 | 2943 |
| Saved run, direct | 7041 | 8802 | 9955 | 10154 | 1761 | 2913 |

Reads and memory in MiB. The first three columns end at the first
Home frame. Peak AnonPages covers all 144 boot samples.

| Store and image | SD reads | MemAvailable | AnonPages | Peak AnonPages |
| --- | ---: | ---: | ---: | ---: |
| Fresh, service | 41.88 | 7535.1 | 41.0 | 45.3 |
| Fresh, direct | 41.27 | 7534.8 | 41.0 | 42.3 |
| Saved run, service | 41.93 | 7524.5 | 41.9 | 42.6 |
| Saved run, direct | 41.34 | 7532.7 | 42.6 | 45.0 |

In this round the only pixel differences after running the clock
were in the browser's short revision ID. Both builds produced a
382,836-byte program. Neither advanced the SD read counter between
the launch samples at the endpoints.

## Resident memory at idle on ae23c3ed5 and 8d9f9a8c2

One extra boot per image, service first, using the third round's saved
stores. Only the paired debug helper changed. On a stats request it
summed `VmRSS` and `RssAnon` from the Linux processes' status files.
Leave Home idle, without the shortcut. Take the median of three
back-to-back reads at 32 seconds on the monotonic clock.

| Image | Processes with VmRSS | Sum of VmRSS, KiB | Sum of RssAnon, KiB | cc-service VmRSS, KiB |
| --- | ---: | ---: | ---: | ---: |
| Service | 14 | 301328 | 42004 | 80 |
| Direct grant | 13 | 301208 | 41960 | — |

The 120 KiB difference in summed RSS includes shared mappings counted
once per process. This single pair cannot establish a physical memory
saving of that size.

## Prepared selection and replacement compiler on 8d9f9a8c2

Use the direct image's edited store throughout. The service appeared on
the control's UART only. The direct archives omitted `/cc-service` and
`/dev/vport0p8`. Source, clipboard, gateway and GPU started on the
successful boots. The gateway served the tree and screenshots. This Pi
has no vault port, so the trials did not exercise vault unlock.

| Run Snapshot on the same edited clock | Visible in ms | Native jobs |
| --- | ---: | ---: |
| Prepared, compiler omitted | 206–260 | 0 |
| Changed compiler and matching grant | 1010–1071 | 1 |
| Restart with that compiler | 1021–1069 | 1 |
| Restore original compiler and grant | 198–249 | 0 |
| Return to changed compiler | 1017–1061 | 1 |
| Close and reopen in that session | 194–234 | 0 |

The prepared image reached Home at 9.886 s. An uncached Balloons
snapshot returned `INIT_E_COMPILER` (−36) without starting a cell. Home
misleadingly suggested checking the source. Restoring the original
compiler let the same Balloons program build and run.

The replacement used the MOVZ edit from `tests/compiler/seed.py` with
its new digest in the manifest. The initial miss was expected. The
first launch after reboot built again despite identical program and
toolchain identities. After shutdown an on-board search found the
original toolchain's 65-byte compiled key in the test store but no
match for the replacement. This check alone cannot establish which
rows were live.

## Clean restart after the halt fix on 00aa31d8a

On the physical Pi, the replacement compiler built the clock once
and the next boot reused it. Restoring the original compiler also
reused its build. When init could not verify the gateway under the
changed toolchain, the halt path had skipped committing the cache
row. The fix commits before halting. On the Mac, `tests/kept-build.py`
reproduced the miss with the service on 46b4f4423 and without it on
8d9f9a8c2. It passed on 00aa31d8a before the Pi retest.

We used one fresh test store and edited the clock once with the
original compiler. Only the compiler and its approved digest changed
for the next two boots. Between boots we halted Garden through the
paired gateway, returned to Pi OS and checked the installation key in
place. We requested no collection. These four boots are separate from
the twelve timing boots above.

| Run Snapshot in boot order | Visible in ms | Native jobs |
| --- | ---: | ---: |
| Original compiler, new edit | 1046–1088 | 1 |
| Replacement compiler | 1022–1080 | 1 |
| Same replacement after clean restart | 196–250 | 0 |
| Original compiler restored | 209–259 | 0 |

The retained Source logs showed the same program (`2485a28acf47`)
and toolchains (`5eef0c048dd3` and `fc1c244906e2`) as the earlier
trial. No compiler jobs appeared before Run Snapshot. The four clock
captures were byte-identical. Both compilers' builds survived a clean
halt. This test did not interrupt power.

## Automatic fallback on 8d9f9a8c2

Use two isolated banks with distinct desktop identities and identical
260-byte grants, a new shared header and a private test store. Start A
and draw two strokes in a new personal drawing. Close it. Arm B through
the selector with the edited compiler but the original digest. Verify
the mismatch in the archive before staging. Use a temporary firmware
case for reboot value 75 pointing back to test A. Keep the normal
selection and Pi OS recovery paths in place.

The selector consumed B's ticket. B opened its shared desktop and
restarted before Home. The UART also showed Goodix I/O errors and cut
off before a final diagnostic, so the exact reason for the restart
remains unconfirmed. Without host intervention A returned, reached Home
and responded to Alt-Space. Reopening the drawing took zero native jobs
and matched the original 512 × 512 canvas at every RGB pixel.

Pi OS booted again. The disposable keys matched in place, and the
original B ticket remained armed. No key was read back to the Mac.
After removing the test profiles and restoring the original firmware
files, the hashes of `config.txt`, `tryboot.txt` and `garden/pi-os.txt`
matched their preflight values. The normal selector confirmed the
original B installation. Its Home capture matched the pre-test PNG.
This separate protected restart reached Home in 11.816 s and Skyview
in 12.016 s. It used the original service and included the selector.
