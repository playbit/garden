# 2026-12-22, Pi 5 frame intervals during cached Home drags

Raspberry Pi 5 Model B Rev 1.0, 8 GB, Active Cooler, Garden Linux
7.3.10-garden-pi5, 4 KiB pages on hardware, no nesting. Touch Display 2
at 1280 × 720 in landscape. RAM store, one Home browser, V3D with
Dawn compact GLES, paired debugging and direct KMS. Build a4ba280cc
with temporary phase timestamps in the GPU service. Each acknowledgment
counts one presentation, including any cursor-only frames.

## Ethernet input

Repeat the [rail test](pi5-rail.md) with 40 and 200 px excursions.
For each boot run short, wide, pointer alone, slower input, short,
wide. The table counts only the four title drags with 8 ms move spacing.
Read the completed flip count at both ends of each timed movement.

| Trial | Flips per drag | Total seconds | Flips/s |
|---|---|---:|---:|
| Default | 258, 263, 267, 263 | 20.0057 | 52.54 |
| Performance CPU governor | 267, 255, 269, 268 | 20.0168 | 52.91 |
| Let a recent completed flip satisfy a pending tick | 262, 262, 264, 265 | 20.0175 | 52.60 |

On the default boot, pointer alone reached 54.51/s. The slower drag
with moves every 14 ms reached 52.27/s. The small differences between
boots fall within the run-to-run spread. Neither trial change was kept.

## Local input

Use Bedrock's input script on a one-shot image. Move to (628, 16)
at 8 s, press at 8.25 s, move right by 24 px at 8.55 s, return at
8.8 s. Starting at 10 and 22 s send 1,250 moves 8 ms apart using
the same two triangles as the rail test. Return to the origin after
each burst. Release at 33 s. No Ethernet moves or screenshots during
the bursts. Measure from first to last flip acknowledgment in each
burst, excluding the first flip from the count of intervals.

| Excursion | Intervals | Seconds | Flips/s | Over 25 ms | Longest (ms) |
|---|---:|---:|---:|---:|---:|
| 40 px | 550 | 9.977 | 55.13 | 21 | 116.58 |
| 200 px | 533 | 9.927 | 53.69 | 24 | 133.27 |

For the worst interval in each burst, split elapsed time at texture
acquisition, entry to present, and the submitted-work callback.

| Excursion | Before texture | To present | To callback | To KMS acknowledgment |
|---|---:|---:|---:|---:|
| 40 px | 98.79 ms | 5.01 ms | 3.95 ms | 8.83 ms |
| 200 px | 41.74 ms | 3.61 ms | 71.65 ms | 16.27 ms |

These are wall times. The callback includes command submission and
host scheduling as well as GPU work. Even with local input the long
delays appear before the flip request. No frame copies were requested.

## Collection during local input

Repeat the local test with a Node performance observer in the GPU
service. Count a late interval once if any reported GC event starts
before its end and finishes after its start. Check separately for a
late interval immediately after each 30th presentation, when the
KMS helper prints a line to the console.

| Excursion | Intervals | Seconds | Over 25 ms | With GC | After log | Longest GC (ms) | Longest interval (ms) |
|---|---:|---:|---:|---:|---:|---:|---:|
| 40 px | 553 | 9.927 | 17 | 12 | 2 | 36.3 | 99.96 |
| 200 px | 552 | 9.927 | 20 | 14 | 0 | 37.4 | 99.96 |

The service reported 21 and 22 GC events respectively. The overlap
makes collection a candidate for some stalls. It doesn't explain
the entire delay or the other 11 late intervals.

Change one V8 option on the Pi 5 KMS GPU service at a time and
repeat with the observer. Each row combines the two bursts. The
GC count is the number of observer entries, including incremental
work. Each interval over 25 ms counts once in the late column.

| V8 semi-space setting | Intervals | Seconds | Flips/s | Late | GC entries | Longest GC (ms) | Longest interval (ms) |
|---|---:|---:|---:|---:|---:|---:|---:|
| Default | 1105 | 19.854 | 55.66 | 37 | 43 | 37.4 | 99.96 |
| `--min-semi-space-size=16` | 1095 | 19.988 | 54.78 | 45 | 56 | 38.8 | 116.61 |
| `--max-semi-space-size=1` | 1135 | 20.020 | 56.69 | 39 | 459 | 22.8 | 116.62 |

The 1 MiB cap shortened the longest observed collection, but both
trials had more late intervals and a longer worst interval than the
default on this run. Keep the default. A useful next trace would
separate time running the GPU service thread from time blocked or
waiting to run during those long intervals.

## Interactive image

Remove the scripted input, observer and phase timers. Leave the default
governor, tick and V8 settings. Add the 99th percentile and maximum to
the existing inspector. Home first presented at 4.27 s of kernel uptime.
Repeat the Ethernet test with 1,500 moves in each drag. Count all
completed flips over wall time. Sample intervals from the final 256
acknowledgments of each drag so the initial rest is outside the sample.

| Excursion | Flips | Seconds | Flips/s | Median (ms) | p90 (ms) | p99 (ms) | Max (ms) |
|---|---:|---:|---:|---:|---:|---:|---:|
| 40 px | 606 | 12.0013 | 50.49 | 16.66 | 16.67 | 66.64 | 149.91 |
| 200 px | 610 | 12.0005 | 50.83 | 16.66 | 16.68 | 116.60 | 183.21 |

No copies during either drag. The longest gaps between completed
move requests were 41.10 and 35.06 ms. In a separate five-second
rail test the snapshots at 24 px before and after motion and at
rest after release all matched the baseline pixel for pixel.
