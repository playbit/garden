# 2026-12-22, moving Home on the Pi 5 rail

Raspberry Pi 5 Model B Rev 1.0, 8 GB, Active Cooler, Garden Linux
7.3.10-garden-pi5, 4 KiB pages, no nesting. Touch Display 2 in landscape
at 1280 × 720 with the KVM attached. Native one-shot boots, RAM store,
paired Ethernet input, Dawn compact GLES on V3D and direct KMS. The
baseline includes the new Home rail from #733 and the Pi work in #750.

At fresh Home, move to (628, 16), press the left button, drag right
24 px and back, still pressed. After 500 ms at rest, read the debug
stats and send absolute pointer moves for five seconds, one every
8 ms. At move i from zero, add min(i % 80, 80 − i % 80) pixels to
the starting x. Read stats again before moving back to the 24 px
offset, returning to the origin and releasing. Capture pixels outside
the timed interval.

| Build | Seconds | Completed flips | Flips/s | First Home, kernel uptime |
|---|---:|---:|---:|---:|
| Baseline | 5.000 | 68 | 13.6 | 4.23 s |
| Window interior | 5.000 | 89 | 17.8 | 4.29 s |
| Single tile with frame and shadows, fully visible | 5.001 | 249 | 49.8 | 4.22 s |
| Wider image and clip groups before intersection | 5.001 | 232 | 46.4 | 4.28 s |

For a longer drag replace 80 by 400 above. The caption moves 200 px
to the right, taking part of the window off screen. With the first
single-tile implementation that invalidated the cache. The longer
drag took 115 flips in 5.001 s, or 23.0/s. Retaining 256 px of
horizontal margin per side and comparing the original clip groups
let the same image survive these moves.

| Range | Flips in three five-second runs | Mean flips/s |
|---|---:|---:|
| 0–40 px | 232, 229, 240 | 46.7 |
| 0–200 px | 244, 259, 251 | 50.3 |

These numbers count completed modesets and KMS flips over wall time,
including stalls and any cursor-only updates. They do not count
distinct window positions. The copy counter stayed flat during each
timed interval. Captures at x offsets 80, 91, 160 and 200 compared
with full repaint at the same positions differed in 2, 2, 4 and 6
of 921,600 pixels, respectively. Peak error was one 8-bit level.

## Keeping the group at zero offset

The tile's translation group used to disappear at zero offset and
return on the next move. The scene went from 214 to 213 rows and back.
Keeping the group during the drag keeps the same parent for the caption
and window across the origin.

| Range | Completed flips | Total seconds | Mean flips/s |
|---|---:|---:|---:|
| 0–40 px | 263, 235, 250 | 15.017 | 49.8 |
| 0–200 px | 250, 253, 273 | 15.021 | 51.7 |

Alternate short and long runs on the same boot. The first Home
presentation completed at 4.23 s of kernel uptime. The best run
reached 54.5 flips/s. The rolling 256-interval median at the end of
the first run was 16.66 ms, but stalls kept the sustained rate below
60. The counter recorded zero additional copies in all six runs.

All 18 captures at the 24 px offset before and after the timed
movement and at rest after release matched the baseline exactly.
The four separate edge captures had the same small differences
reported above. The test starts with one Home browser. It does not
predict the rate for multiple windows, changing contents or a drag
that starts with the window partially hidden.

## Input and hello control

On the physical Pi, send phased wheel records from paired Ethernet at
(637, 231). Ten vertical changes of −12 px including the begin scroll
the Source list. Ten horizontal desktop pan changes of −12 px starting
over that list move the caption from x = 609 to 489. Reversing the
direction returns it to 609. End each sequence with zero delta.
This exercises routing from Input through Home. The type B decoder was
checked separately with synthetic Goodix reports on the Mac under ASan
and UBSan. These checks do not measure finger-to-display latency.

Apple M5 Max, macOS 27.2, 16 KiB host pages, Garden Linux 7.3.3,
4 KiB guest pages, EL0 cells, no nesting. One headless boot of
`./run.sh _build/tests/hello.bin` before and after, one million
operations per test. The synchronous round trip measured 1,098 and
1,019 ns. Batches measured 5 ns per operation both times. Both cells
exited zero. These are controls for the Input change.
