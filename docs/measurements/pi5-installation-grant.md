# 2026-12-29, Pi 5 installation grants, boot reads and launch latency

M14 Linux compiler service retirement. Raspberry Pi 5, 8 GiB, Active
Cooler, microSD and Touch Display 2 at 1280 × 720. Garden Linux
`7.3.10-garden-pi5-shared`, 4 KiB pages, native EL0 without nesting.
Dawn GLES on V3D. MacBook Pro M5 Max, macOS 27.2, 16 KiB host pages.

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

Alternate the builds. Seed each with a fresh editable desktop, then reuse
its own key and store on restart. Use the same installed B kernel through
one-shot boots with camera discovery off. These warm timings omit the
selector. Neither the single-kernel experiment nor the change to Source's
validation of saved runs is included.

In the first round time UART lines with a single Debug Probe reader.
Start when Raspberry Pi OS reports a restart. Record the Linux banner,
Source announcing its graph,
the first Home KMS frame and the first response to Alt-Space. Send that
shortcut over USB after frame two and verify Skyview after frame three.
Use paired Ethernet to capture the screen outside the timed interval.

Sample Linux memory totals and microSD sector counts every 20 ms for
144 samples from inspector startup. Report reads since the first sample.
These exclude firmware and initramfs reads. Use the first sample at or
after the first frame. These memory figures are system-wide. Sampled peaks
can miss short allocations.

In Home edit only the caption of Tide Clock, appending `5` to `UTC`.
Commit and select Show Latest before Run Snapshot. Repeat from Sources
after reboot. Bound the time from sending the tap to the appearance of
both the updated caption and Sample tides by the last negative and first
positive window tree queries. Inspect the screenshots separately. Count
native jobs on UART in round one and in the retained cell logs thereafter.

## First round with firmware and keyboard timing

All times in ms. The first four timing columns start at the Pi OS
restart message. The last two start at the Linux banner.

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

The direct image read about 0.6 MiB less in both pairs. Linux to Home
was 72 and 30 ms shorter. The saved-run restart also spent 72 ms less
before Linux. USB input and Mac scheduling affect the Skyview interval.
This small sample does not establish a repeatable speed or memory win.
On both builds the saved run added over 200 ms from Linux to Source.

| Edited Tide Clock | Service | Direct grant | Native jobs in each |
| --- | ---: | ---: | ---: |
| First launch | 1011–1081 ms | 1015–1074 ms | 1 |
| After restart | 209–260 ms | 202–254 ms | 0 |

All four boots reached the third frame without a native compiler job
or a compiler cell start. Home and Skyview matched pixel for pixel. The
only pixel differences after running the clock were in the browser's
short revision ID. Both builds produced a 382,836-byte program. Neither
advanced the SD read counter between the launch samples at the endpoints.

The observed editable initramfs shrank from 11,382,043 to 11,350,465
bytes. Dropping the native compiler as well brought it to 10,666,902
bytes. The last variant keeps the compiler digest and clears the manifest
flag for its presence.

## Repeats on the same images

Three rounds, six boots per image. Each round restored each image's
own initial seed, then rebooted its edited store. The first and
third rounds ran service, direct, service, direct. The second ran
direct, service, direct, service. All twelve boots used the same
one-shot path. Neither the protected installation nor the recovery
trials enter these figures.

The Mac could not reopen the probe. In the last two rounds read the
timestamp of Source's graph announcement over Ethernet. The Pi's wall
clock started at zero and had no host time correction. Use the display
service's monotonic first flip time in all three rounds. Check Skyview
with a later USB shortcut in the repeats. Only round one measured
the response from the firmware restart.

Medians with minima and maxima. Source uses two samples per row.
All other columns use three. Both times are in ms on Linux's clocks.
UART receipt times above include serial buffering and use other origins.

| Store and image | Source | Home flip | SD reads, MiB | AnonPages, MiB |
| --- | ---: | ---: | ---: | ---: |
| Fresh, service | 1182 (1171–1192) | 2304 (2274–2378) | 41.68 (41.38–41.88) | 41.7 (41.0–42.0) |
| Fresh, direct | 1216 (1203–1230) | 2319 (2308–2340) | 41.27 (41.27–41.27) | 41.0 (40.9–42.0) |
| Saved run, service | 1513 (1445–1582) | 2616 (2590–2719) | 41.93 (41.48–41.96) | 42.0 (41.9–42.6) |
| Saved run, direct | 1535 (1520–1550) | 2641 (2586–2674) | 41.34 (41.34–41.38) | 42.0 (40.9–42.6) |

The direct image read less in all six pairs. Its median first flip
came 15 ms later on a fresh store and 25 ms later on a saved store,
inside the spread of the control in both cases. Neither image ran
a compiler job during boot. Each edit took one job and every relaunch
after reboot took zero. All Home and Skyview captures matched.
For both images the saved desktop added about 0.32 s to the median
first flip. The difference was already apparent at Source.

## Resident memory at idle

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

## Prepared selection and replacement compiler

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
its new digest in the manifest. The first miss was expected. **Reuse
across restart failed** despite the same program and toolchain identities.
After the final gateway reboot, an on-board search in this disposable
store found the literal 65-byte compiled key for the original toolchain
but no match for the replacement. This checks for bytes only. It cannot
establish which rows were live or explain the miss. There was no
replacement run on the service control, so the role of service removal
is unknown.

A test on the Mac later the same day gave a likely cause. A desktop whose
gateway init does not recognise, as after a compiler change, halted
without committing the binary cache. `tests/kept-build.py` rebuilds after
a halt on 8d9f9a8c2 and on 46b4f4423, which still had the Linux service,
and does not with 8e64e5118.

## Replacement compiler after the halt fix

Repeat on the Pi at 00aa31d8a, after `tests/kept-build.py` passed on
the Mac. Use one fresh test store. Edit the clock once with the original
compiler. Change only the compiler and its approved digest for the
next two boots, then restore both. Between boots, ask Garden to halt
through the paired gateway, return to Pi OS and check the installation
key in place. No collection was requested.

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

## Automatic fallback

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
