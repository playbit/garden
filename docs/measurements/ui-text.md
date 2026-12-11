# 2026-12-10, shaping and wrapping UI text on a quiet M1 Max

Garden `2f391cba`, the T1 baseline. The two costs considered for T4 both
show up. A line that moves to another row key can be shaped again, and
a paragraph whose bytes and width stay the same still pays for two wrap
walks on every description.

Apple M1 Max (MacBookPro18,4, 10 CPUs, 32 GiB), on AC, macOS 27.0
(26A428), 16 KiB host pages. Garden Linux 7.3.3, 4 KiB pages, four
vCPUs, 2 GiB, EL0 cells, no nesting. The image was built on the M5 Max.
Each guest ran alone with `incognito=1` and the memory display. Each of
three rounds ran the probes in order, then HarfBuzz on the same host.
Before each boot and host series, two seconds at 85% idle or more and
no compiler, build, VM or headless Chrome. Load below is the one-minute
average and last input is the host's HID idle time.

## The shaper by stage

Microseconds per 600-byte string, median (range) across three rounds.
The prose repeats “The garden path turns at the gate and runs between
two rows of trees. ”, including the final space. The brackets repeat
`([{}])`. Both are cut at 600 ASCII bytes. Each row disables just the
named OpenType feature unless labelled otherwise.

| Feature disabled | Garden prose | Garden brackets | HarfBuzz prose | HarfBuzz brackets |
|---|---:|---:|---:|---:|
| All enabled | 260.7 (260.2–261.2) | 773.9 (773.9–774.7) | 71.9 (71.4–72.9) | 447.9 (447.4–448.7) |
| ccmp | 221.1 (220.8–221.5) | 753.9 (751.9–762.2) | 71.4 (71.3–71.6) | 448.2 (447.9–448.2) |
| locl | 256.6 (256.6–256.9) | 773.0 (772.4–773.3) | 71.6 (71.3–71.8) | 448.9 (447.6–450.8) |
| calt | 218.3 (218.2–218.6) | 204.2 (203.9–204.3) | 31.3 (31.0–31.3) | 38.2 (38.1–38.2) |
| liga | 256.6 (256.5–256.7) | 773.6 (772.7–773.9) | 72.1 (72.1–72.4) | 448.7 (448.0–453.5) |
| kern | 144.6 (144.5–144.7) | 656.3 (655.9–658.8) | 47.6 (47.5–47.7) | 419.7 (417.6–419.8) |
| mark | 244.6 (244.2–244.9) | 761.9 (760.7–762.7) | 71.8 (71.3–71.8) | 447.9 (447.8–449.4) |
| mkmk | 223.3 (223.3–234.8) | 741.8 (741.6–744.0) | 71.5 (70.9–72.5) | 448.7 (447.5–449.9) |
| All disabled | 25.4 (25.3–25.8) | 26.1 (26.1–26.4) | 7.4 (7.2–7.6) | 8.1 (8.0–8.1) |

Garden used the image's Inter, default weight, and rebuilt its Latin
English GSUB and GPOS plans outside the timer with the chosen feature
list. After one warm shape it timed 128 calls to `std.text.shape` with
the architectural counter and checked the sum of the advances. Gate
for Garden: 95.62–96.18% idle, load 1.25–1.36, last input 696365–696417 s earlier.

HarfBuzz 15.2.0 used the same `src/std/text/inter.ttf` with the
`hb-shape` arguments of `tests/text_shape.py` (OpenType, Latin,
English, LTR, 2,048 units, weight 400), setting the seven features
explicitly. For each case, elapsed time at 2,049 iterations less
elapsed time at one, divided by 2,048, with JSON output to
`/dev/null`. Gate for HarfBuzz: 95.53–97.39% idle, load 1.12–1.43, last input 696381–696432 s earlier.

Disabling contextual alternates saves about 570 µs on Garden's brackets.
Disabling kerning saves about 116 µs on its prose. Each difference is
against the full shaper and includes the effect on later lookups.

## Lines shaped again

Change in `std.ui.latin.shapes` across each action, including every
description pass. All three boots gave these counts. Home ran its
sample data, offline, through `sys.home.screen` at 1280 × 800 with its
usual initial source, data and machine rows expanded. The four-field
window and key path were `tests.uifields` at 400 × 300. Each description
was reconciled. The test checked the field bytes after the edits.

| Action in order | Home | Action in order | Field window |
|---|---:|---|---:|
| First description | 91 | Set five rows, focus the field at byte zero | 5 |
| Describe again | 0 | Describe again | 0 |
| Collapse sidebar | 56 | Type a | 1 |
| Expand sidebar | 91 | Home | 0 |
| Open thread menu | 5 | Enter at start of first row | 6 |
| Close thread menu | 0 | Backspace to join | 5 |
| Describe again | 0 | Describe again | 0 |

The field started with “First row” through “Fifth row” on separate
lines. Enter and Backspace moved unchanged text under other keys.
**Build T4's content lookup** and run this sequence against it.
Gate for Home: 96.13–96.65% idle, load 1.23–1.33, last input 696369–696420 s earlier. Gate for the field: 95.26–96.17% idle, load 1.23–1.33, last input 696372–696423 s earlier.

T2's first-layout comparison is `tests.uiedit.costs` on this machine.
Laying out all 819 paragraphs of the 65,520-byte field took 32 ms in
each boot, at the test's whole-millisecond resolution. A letter in its
last paragraph took 39 µs and in its middle paragraph 65 µs each time.
Gate for that test: 88.18–95.52% idle, load 1.13–1.29, last input 696377–696428 s earlier.

## Wrap walks on unchanged shown text

The same prose in a single `std.ui.para`, in a 320-unit-wide window.
After one warm frame, 128 descriptions and reconciliations with the
same text and width. A temporary probe bracketed each call to
`std.ui.latin.wrap` in `height` and `emit` with counter reads.
Figures include the two reads per row and exclude packet emission.

| Call site | Row breaks per description | µs per description, median (range) |
|---|---:|---:|
| Height | 14 | 13.7 (13.7–13.8) |
| Emit | 14 | 14.0 (13.8–14.1) |

**Build T4's cached row breaks.** Even with the shaped run already
available, the 28 calls took about 28 µs per unchanged description.
Gate for the wrap probe: 96.13–96.28% idle, load 1.13–1.29, last input 696375–696426 s earlier.
