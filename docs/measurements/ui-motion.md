# 2026-12-06, motion on the display's tick: what a tick of motion costs, and a frame at rest, before and after

Step 3 of [the UI system](../ui_plan.md): a put's curve moves a node's
position, size, scroll, radii and colours by a cubic curve or a spring,
in closed form at the display's tick; a frame of motion alone tells no
client. Before is Garden `fe10c0dc`, [the split](ui-split.md) with its
review's fixes. After is this change. The same compiler built both.

## The machines

As [the baselines'](ui-baseline.md#the-machines): the M5 Max without a
window, the memory Display at 1280 × 800; and the web host in headless
Chromium 149 at two pixels to a CSS pixel. The Mac's one-minute load was
2.1 to 2.4 through the `scenebench` series and 2.2 to 6.4 through
Home's. The screen was locked, so no window drew.

## A tick of motion

`tests.scenemotion` puts 1,000 boxes of one scene to a new place by one
spring and advances the scene a tick at a time, with no host and no GPU:
**23 to 25 µs a tick** on the Mac over four runs, and 643 thousand
instructions in the tab. The nodes of a list move by one curve from one
tick, so the curve's four numbers are worked out once a tick and each
node takes two multiplications a number. That is the cheapest a tick
of 1,000 moving nodes is. A reviewer's 4,096 nodes with four tracks
each, every one by a spring of its own and put anew at every tick, took
21 ms a tick, each track working out its own numbers; the same present's
4,096 puts took 76 ms, so a client's cost to the compositor is still its
records'.

Through the compositor, `tests/scene-motion.py`: a spring of half a
second and a bounce of 0.3 across 1,080 units drew 81 to 83 frames over
three runs and none in the second after, and its client heard of one,
the answer to its present. In the tab the same spring was 181 presents
in 1.50 s, at 120 ticks a second.

## `tests/scenebench` on the Mac

Four compositors booted turn and turn about beside `tests/scenebench`,
eight rounds: before and after, each as it is and with the clock read
before the memory Display's read back (the baselines' "draw alone"
probe). Nothing in `scenebench` moves. Microseconds: the median of the
eight boots' mean composite times, then the least and the most.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 18 (17–19) | 10 (8–11) | 2,650 (2,534–2,788) | 2,682 (2,528–2,727) |
| 100 rects | 97 (93–125) | 92 (87–117) | 1,722 (1,693–1,733) | 1,714 (1,696–1,729) |
| **1,000 rects** | **206 (197–210)** | **208 (198–212)** | 2,039 (2,028–2,260) | 2,046 (2,032–2,050) |
| A full-tile image | 109 (106–112) | 104 (98–111) | 1,876 (1,860–1,888) | 1,870 (1,822–2,011) |
| 50 lines of 48 glyphs | 203 (200–209) | 196 (194–203) | 1,980 (1,972–1,985) | 1,970 (1,959–2,045) |

A frame at rest is a little cheaper than before. Each frame used to look
at every node of every scene for one that moved. A scene now says
whether any of its nodes moves or is to go, and one that says no is not
looked through.

Two earlier forms of this change cost more, and are why that is so:

- The tick of the Display a frame is shown at was first worked out from
  a reading of the clock, `monotime ()`, at every frame. That is a call
  to `sv`: an empty frame's draw was 45 µs (44–46) against 18, and every
  scene's 25 to 31 µs more, a whole `tests/hello` round trip. The time
  since the Display last showed a frame is counted with the cell's
  counter, a register, from one clock reading the frame event's handler
  already made.
- With that gone the draw was 20 µs (19–24) for an empty frame and 214
  (201–221) for 1,000 rects against 18 and 200: the look through the
  nodes, which are 880 bytes each where they were 520, and in the tab 40
  thousand instructions a composite more.

## `tests/scenebench` in the tab

Four loads of the page after, against the split's four. A frame's bytes
on the GPU ring are the same for every scene.

| Scene | Tick to present, before | After | Instructions, thousands, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 0.8 ms | 0.7 | 180 (173–191) | 136 (130–141) |
| 100 rects | 1.3 | 1.2 | 434 (416–442) | 386 (382–398) |
| **1,000 rects** | 2.98 (2.9–3.05) | 2.9 (2.8–3.05) | 2,108 (2,088–2,138) | 2,084 (2,054–2,111) |
| A full-tile image | 0.83 | 0.8 | 429 (411–438) | 384 (358–407) |
| 50 lines of 48 glyphs | 3.55 (3.4–3.6) | 3.38 (3.3–3.5) | 2,655 (2,627–2,665) | 2,618 (2,606–2,646) |

## Home's first frame

**Mac**, the baselines' probe in both builds, eight boots each, turn
about.

| | Before | After |
|---|---:|---:|
| Elements, puts | 111, 81 | 111, 81 |
| Launch to `home: on screen` | 703 ms (697–710) | 707 (696–738) |
| Describing the window | 641 µs (624–928) | 630 (594–681) |
| Laying it out | 6 µs | 6 |
| Reconciling | 40 µs (37–42) | 42 (40–47) |
| Compositing that frame, with the read back | 4.56 ms (4.48–5.07) | 4.64 (4.20–5.18) |

A put now compares the record's 18 numbers with the node's: 2 µs over
Home's 81.

**Tab**, four loads after: the first present, which holds Home, 414 ms
after navigation start (413 to 418), its frame 2,741,992 bytes of the
GPU ring and the second 68,096, as before; compositing the first 6.5
million instructions (6.4 to 6.6), where it was 6.8.

## The screen's period in the tab

[The baselines](ui-baseline.md#not-measured) saw the page measure the
screen's period as 23.5 to 25.5 ms with Home on its line, where it is
8.3: the page takes it from its first frames, which are late while its
thread starts the machine. A compositor counts a motion's time in
periods, so every motion in Home would have run three times too fast.
The page measures the period again when a program takes the surface, and
from the gaps between ticks while frames flow, and tells the surface's
stream one that was off by a fifth. Four loads with Home: 25.3, 25.0,
16.7 and 25.0 ms said at the start, and 8.30, 8.30, 8.32 and 8.31 ms
said about 100 ms later. A load of the compositor alone, whose first
measurement was right at 8.33 ms, was told nothing more.

## The size of the programs

A retained node is 880 bytes where it was 520: 18 numbers as the last
frame showed them, where they began and how fast they went, and five
tracks. A scene of 4,096 is 3.6 MiB where it was 2.1. The C that the
compiler writes for Home is 14,121,088 bytes after, of the 16,777,216 a
program may be, where it was 14,009,779, and the compositor's
11,838,944, where it was 11,750,814.

## Not measured

A window on the Mac, as in the baselines: the screen was locked. So the
tick a window gives, `g.lasttick.count`, was run only in the tab. Glass
time, input latency, the Raspberry Pi. `tests/hello` ran once after as a
check that the build boots, 23.057 µs and 28 ns: this change touches no
ring of `sv`'s, doorbell, scheduling, fault or mapping.
