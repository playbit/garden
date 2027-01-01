# 2027-01-01, Pi 5, from the shared desktop to the first Home frame

M7 acceptance 10 and G4 standalone recovery. Physical Pi 5, 8 GiB,
4 KiB pages, Linux 7.3.10, native EL0, no nesting. Touch Display 2
at 1280 × 720, microSD and Active Cooler. M5 Max host, 16 KiB pages.

## Setup

Garden 196e2fc01 with the [early panel kernel][panel],
compressed independent loader and experimental Mesa 26.2.8 V3D
workers on native Dawn GLES. Keep the same private test banks A
`c4999d120bb9` and B `288d1ac19439`, manifest `36ced165ed50`, kernel,
command line, archive, key and recovery checks. Use separately
prepared editable stores with the same test installation key. Verify
both selections in each store on the Mac before starting B on the
Pi. The control root starts with `eaa1d0757b38`. The split shader
root starts with `e1e8fcbbab17`. For the final warm and cold boots,
consolidate the three identical copy pipeline setup sites in one function. This
changes the root to `e1123337dc4b` and keeps both shaders identical.

[panel]: https://github.com/playbit/garden/blob/e7c2ae6181f7d5aa6895303a7da60e21b9d7ff2d/docs/measurements/pi5-early-panel.md

Use the Debug Probe and the firmware clock as in the early panel
measurement. For a line split by Linux output use the arrival of its
first bytes. Send Alt-Space with the Openterface after the second
frame. Use the next flip as the response bound. Check Skyview over
paired Ethernet and Home after Escape.

## Where the time goes

All times are milliseconds on warm restarts. Zero is Bedrock's
shared desktop message after checking the bank header. Init is
Bedrock's announcement of init's grants. Root is init's report
that it started the G supervisor. Home is the application's
announcement. Composited is the compositor's first report after
encoding the frame. Its GPU work can still be in flight. Flip is
the first KMS presentation.

| Boot | Init | Root | Source | GLES | Home | Composited | Flip |
|---|---:|---:|---:|---:|---:|---:|---:|
| Control, sampled | 225 | 475 | 511 | 606 | 629 | 1054 | 1377 |
| Control | 225 | 511 | 545 | 642 | 665 | 1124 | 1459 |
| Control | 151 | 406 | 439 | 536 | 559 | 1005 | 1329 |
| Split | 169 | 424 | 457 | 555 | 578 | 992 | 1209 |
| Split | 170 | 427 | 460 | 557 | 580 | 1000 | 1227 |
| Control | 150 | 381 | 415 | 513 | 535 | 975 | 1292 |
| Split, final | 223 | 417 | 452 | 548 | 571 | 970 | 1194 |

Source announces its graph and the GPU cell reports the adapter at
GLES. The table below uses firmware timer zero for Linux, desktop
header, first flip, host key write and visible response. The last
column is a duration from the service's monotonic GPU counters.
The sampled control is excluded from comparisons.

| Boot | Linux | Header | Flip | Key | Response | GPU service to flip |
|---|---:|---:|---:|---:|---:|---:|
| Control, sampled | 6893 | 7853 | 9230 | 9417 | 9447 | 1231 |
| Control | 6915 | 7906 | 9365 | 9545 | 9565 | 1306 |
| Control | 6911 | 7842 | 9171 | 9352 | 9369 | 1249 |
| Split | 6995 | 7925 | 9134 | 9304 | 9334 | 1113 |
| Split | 6906 | 7835 | 9062 | 9226 | 9244 | 1130 |
| Control | 6916 | 7850 | 9142 | 9352 | 9393 | 1217 |
| Split, final | 6975 | 7935 | 9129 | 9297 | 9328 | 1046 |

Across three uninstrumented warm boots per side, including the final
cleanup, the median from the header to first flip fell from 1,329
to 1,209 ms. The ranges were 1,292–1,459 and 1,194–1,227 ms.
The improvement was concentrated after Home announced itself.

| Interval in ms | Control median (range) | Split median (range) |
|---|---:|---:|
| Header to G supervisor | 406 (381–511) | 424 (417–427) |
| G supervisor to first flip | 923 (911–948) | 785 (777–800) |
| Home announcement to first flip | 770 (757–794) | 631 (623–647) |
| Composited to first flip | 324 (317–335) | 224 (217–227) |
| First flip to visible response | 200 (198–251) | 199 (182–200) |

The last three intervals overlap other work. Do not add the savings.
The warm median to a visible response fell from 9.393 to 9.328 s.
Firmware and the earlier Linux phases also varied, so a 120 ms
improvement in the selected interval did not translate into 120 ms
off that median. These are whole boot and presentation timings.
They do not isolate Tint, Mesa, GPU execution or waiting for KMS.

## Smaller shader input

[Earlier traces](pi5-shader-overlap.md) found substantial CPU time
in pipeline creation even after V3D began preparing variants on two
workers. Dawn's GLES backend translates the selected vertex and
fragment entry points separately. The painter submitted the entire
module for each, including analytic outlines, blur and shape coverage
even for a straight copy.

Give the painter's vertex stages, interior fill, canvas pixel,
copy and presentation stages a 5,624-byte module in place of
29,734 bytes plus the compact-coverage declaration. The other fragments
still see the complete source and any effect. The 47 WGSL functions
and structs are individually byte-identical to the originals. The
same pipelines are requested at the same points and draw the same
batches. No persistent shader cache or new frame cache. This change
keeps one small shader module alive for the life of the renderer.

## Physical cold start

After a clean halt and USB-C power removal, the firmware reported
`power-on-reset 1`. One run of the final split shader desktop took
9.119 s to a visible response on the firmware clock. That clock can
start after electrical power is applied. The host sent Alt-Space
38 ms after the second frame report. This protocol includes the wait
for frame two and measures an upper bound on readiness.

| Milestone | Elapsed (ms) | Since previous (ms) |
|---|---:|---:|
| Firmware handoff | 6762 | 6762 |
| Linux version | 6866 | 104 |
| Shared desktop | 7816 | 950 |
| G supervisor | 8147 | 331 |
| Home announcement | 8305 | 158 |
| First KMS frame | 8906 | 601 |
| Second KMS frame | 9038 | 132 |
| Host key write | 9076 | 38 |
| Skyview frame | 9119 | 43 |

The shared desktop to first frame interval was 1,090 ms. The
GPU service reported 1,019 ms from readiness to the first flip on
Linux's clock. B was confirmed at 9.058 s. Across the warm and cold
boots the watchdog was active, the logo check passed and Home and
Skyview screenshots each matched their control byte for byte.
We did not test the two-corner recovery gesture or inspect the logo
in person during this run.

After the test, we checked the original store and installation key on
the board, restored `config.txt` and `tryboot.txt`, verified the Pi OS
recovery configuration and removed the disposable installation.
The original selector confirmed B `d5c007bf9ef8` and My Garden reopened.

The [earlier compressed kernel](pi5-firmware-payload.md) reached
the response at 9.537 s. The 418 ms difference includes the panel
experiment, changes on main and run variation. It is not a paired
estimate of the shader change. At this handoff time only 1,134 ms
remain after Linux starts for an 8 s response. The header alone
already takes 950 ms of that budget.

## Storage diagnostic

On a separate control boot, sample `/sys/block/mmcblk0/stat` from
the unprivileged test witness at about 5 ms intervals. Print the
buffered samples only after confirmation. From the first readable
sample at Linux time 648 ms through 2,200 ms, reads grew by 48.92 MiB.
The GPU service reported ready at 786 ms, first flip at 2,017 ms
and second flip at 2,167 ms.

| Linux monotonic time (ms) | Additional MiB read | Additional ms doing I/O |
|---:|---:|---:|
| 799 | 2.77 | 52 |
| 1,098 | 14.83 | 284 |
| 1,170 | 16.41 | 320 |
| 1,661 | 48.41 | 684 |
| 1,822 | 48.92 | 732 |
| 2,200 | 48.92 | 732 |

These counters cover the entire card, including kernel read-ahead.
The 32 MiB burst overlaps desktop startup. It would be wrong to
subtract the full device busy time from the boot budget. The next
useful measurement would separate time blocked on reads while
opening the selected binaries from later reads concurrent with
shader preparation.
