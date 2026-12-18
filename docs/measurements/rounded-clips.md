# 2026-12-17, rounded clips, draw and compositor time

[Garden VM on the M5 Max](README.md#november-2026-mac-setups),
macOS 27.2, 16 KiB host pages, Linux 7.3.3, 4 KiB guest pages, EL0
without nesting. The machine was shared.

## Is the clip doing work?

[scenebench](../../tests/scenebench.c) puts 100 square boxes of
40 × 40 under a 1280 × 800 clip of radius 16. Only the first box,
at (0, 0), touches a corner. Previously all 100 carried the clip
into the fragment stage. This excluded them from the plain fill
shortcut. Even a pixel far from a corner had to look up the clip
and establish that it was fully covered.

The vertex stage now checks the whole raster quad against each clip.
It leaves a pixel of clearance for partial coverage and rounding.
For this layout that drops the clip from 97 boxes. Two more boxes
come within a pixel of a straight edge and keep the clip, as does
the box in the corner. The fragment calculation for those three
stays the same.

## Same instances, alternating pipelines

A temporary Garden test used the [draw timing procedure](corner-cost.md)
with an unclipped control in the same rotation. It submitted 128 copies
of the 100-box scene or 16 copies of the 1,000-box scenes per pass.
All instances were uploaded before timing. The control drew the same
boxes with no clip using the new pipeline. Each row gives median
microseconds per copy from submission through completion with the
middle 50% in parentheses, 72 samples over three boots. No display
readback. The first two columns are the [first smooth shader](smooth-corners.md)
and the [subsequent fill and shadow optimization](corner-cost.md).

| Boxes | First smooth | Before | After | No clip |
|---|---:|---:|---:|---:|
| 100, radius 16 clip | 27.7 (23.0–34.4) | 26.7 (22.1–30.9) | 16.8 (14.1–24.9) | 15.1 (12.4–22.2) |
| 1,000, radius 16 clip | 284.8 (241.6–338.5) | 271.4 (231.2–315.1) | 164.2 (135.6–205.7) | 169.4 (129.6–205.7) |
| 1,000, clips of radii 16 and 96 | 275.5 (235.6–341.7) | 253.8 (216.5–309.3) | 151.6 (136.4–203.3) | 115.7 (103.7–155.2) |
| 1,000, all at the four corners | 789.2 (772.5–857.0) | 722.6 (701.8–808.1) | 717.6 (699.1–770.8) | 281.3 (263.4–334.5) |

The earlier 4.8% increase in the full composite did not reproduce
in the isolated draw. The new shader took less time in 63 of 72
rounds against the preceding shader for 100 clipped boxes. The
within-round median saving was 8.0 µs. When every box touched a
corner there was little change. Those boxes still need the clip.

## Full composite

Twelve alternating pairs of [scenebench](corner-cost.md#full-composite)
boots on the 1280 × 800, 60 Hz memory Display, each build with its
own shader catalog and compositor. Medians and ranges of the twelve
20-frame means in microseconds, including readback.

| Scene | Composite before | Composite after | Present to shown before | Present to shown after |
|---|---:|---:|---:|---:|
| 100 square boxes | 2397 (1652–18833) | 1936.5 (1620–20677) | 16148 (15862–29789) | 16186.5 (16082–31350) |
| 1,000 square boxes | 2642 (2085–20354) | 2236.5 (1919–20777) | 16243 (16056–29607) | 16163 (16050–31285) |
| 1,000 rounded boxes | 3379.5 (2434–26070) | 2736 (2453–19833) | 16195 (16102–36173) | 16125 (15877–31049) |
| 100 shadows | 2094 (1606–20237) | 2128.5 (1898–14518) | 16223 (16100–29569) | 16121 (15126–24601) |
| 100 boxes under a rounded clip | 1931.5 (1660–14563) | 2221 (1745–21008) | 16153.5 (16085–23184) | 16151 (15496–31651) |

All 24 boots completed. After six pairs we ran six more because of
large swings even in the empty and unclipped scenes. The table keeps
both sets. The clipped median increased by 289.5 µs. Four of twelve
pairs were faster, with changes ranging from a saving of 12,694 µs to
an increase of 11,007 µs. The worst clipped frame rose from 36,199 to
51,108 µs. Both builds missed the 4 ms budget on individual frames.
This run does not establish an end-to-end speedup.

## Alternating frames with readback

To reduce the time between comparisons, a second temporary Garden
test used the [in-program scene path](../../src/tests/scene_modes/in_program.g)
with a group clipped to radius 16. It used the same box positions and
alternating opacity as the draw test. Both pipelines rendered the same
scene in each round, reversing order every round. The timer ran from
scene placement through drawing, resolving to linear P3, SDR conversion
and reading the 1280 × 800 frame into the cell. There was no client
messaging or wait for a display tick.

Three boots, each with three warmup rounds followed by 120 timed
rounds per scene. Medians in microseconds with the middle 50% in
parentheses. The paired change is the median of the 360 differences
within rounds.

| Boxes | Before | After | Paired change | Faster rounds |
|---|---:|---:|---:|---:|
| 100 | 1433.2 (1212.5–1838.9) | 1426.5 (1242.8–1816.8) | −4.7 | 183/360 |
| 1,000 | 1931.0 (1676.4–2351.4) | 1796.6 (1543.3–2194.4) | −109.6 | 230/360 |

The 100-box difference was small relative to frame variation. The
1,000-box median saving was close to that of the isolated draw.
