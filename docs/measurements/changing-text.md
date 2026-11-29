# 2026-11-29, changing GUI text, indexed contextual substitutions

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages. Garden ran its
Linux 7.3.3 guest with 4 KiB pages, four vCPUs and 2048 MiB under
Virtualization.framework, nesting off. Dawn used Metal. The MacBook
display ran at 120 Hz. The 800 × 600 point window had a 1600 × 1200
pixel surface. The offscreen display was 1280 × 800 at 60 Hz.

## Changing GUI content

The [textfeed client](../running.md#frequently-changing-gui-text) writes 48
new rows on every frame. Each has a new timestamp, message and duration.
The two Inter weights are 400 and 650. Every 24 frames a different group
of rows gets the heavier weight and ink. The primary comparison held
size at 14 logical units. A separate scale replay switched the native
desktop from 1× to 1.5× and back, drawing the same outlines at 14 and 21
pixels. The compositor had room for both weights per glyph.

There were eight warmup frames and 72 measured frames per boot, with
3,456 newly shaped runs, 159,552 positioned glyphs including the static
headings, and 9,504 scene puts. The kit and compositor processed the
same messages in both builds. Each table cell below is the median of
five boot means in milliseconds. Both sides used the desktop compositor
from `4944e74f`. Before and after were booted in alternating order. Two
window pairs recorded an occluded window and were repeated in full.

| GUI workload | Build the kit description, including shaping | Total client frame through sending Present | Through the compositor’s acknowledgement |
| --- | ---: | ---: | ---: |
| Window, before | 6.85 | 6.97 | 16.67 |
| Window, after | 0.91 | 1.07 | 9.60 |
| Offscreen, before | 6.92 | 7.04 | 16.67 |
| Offscreen, after | 1.09 | 1.29 | 16.67 |

The client time includes entry formatting, ordinary Latin layout, scene
reconciliation and submission. Acknowledgement also waits for the
desktop. The 60 Hz offscreen display set the pace in both builds.
In a separate instrumented GUI boot, the old shaper spent 6.33 ms per
frame in GSUB. Indexing the first input coverage of each chained-context
subtable reduced that stage to 0.32 ms. Inter has 58 subtables in its
largest contextual lookup. The 852 lists and 814 candidate offsets use 13,336 bytes.
Every changed string still runs nominal
mapping, GSUB, variable advances and GPOS, including mark attachment.

A temporary host probe retained Core Animation’s nonzero drawable
`presentedTime` timestamps. Across three further window boots per
build, consecutive timestamps after discarding the first eight and
last sample gave 59.6–60.0 displayed frames/s before and 95.7–106.0
after. The revised runs still had 11, 17 and 9 gaps longer than 12.5 ms
among 69, 67 and 68 measured intervals. These display intervals measure
when pixels appeared. The client acknowledgement in the table comes
earlier.

## Continuous weight wave

The [original specimen](textwave.md) sweeps all 65 weights at multiple
angles and scales in a private atlas. The dense frame reshapes all 1,344
spans. The following medians are from the same five paired boots at
each load, in milliseconds, for the original 120 fixed phases at
1280 × 800. Each completed frame includes shaping and placement, upload,
draw, and a queue-completion round trip.

| Glyph quads per frame | Shape and place, before | Shape and place, after | Completed frame, before | Completed frame, after |
| ---: | ---: | ---: | ---: | ---: |
| 348 | 1.07 | 0.19 | 2.05 | 1.18 |
| 5,568 | 17.21 | 2.86 | 21.74 | 5.19 |

The same physical window as the GUI test showed 35.1–35.4 dense frames/s
before and 74.1–80.6 after, using the central four seconds of each of
two dense intervals. The small specimen showed 118.5 and 119.8 frames/s
in the intervening single-specimen interval. The window draws almost
twice as many pixels as the offscreen texture, and its display schedules
the frame opportunities.
