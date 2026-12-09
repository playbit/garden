# 2026-12-06, the scene split in three: the compositor's draw and Home's first frame, before and after

Step 2 of [the UI system](../ui_plan.md): the painter, the scenes and
their host become `std.paint`, `std.scene.store` and `std.scene.host`,
with no change meant to what any of them does. Before is Garden
`65c4a17a`, [the float records](ui-floats.md) with their review's fixes.
After is this change. The same compiler built both.

## The machines

As [the baselines'](ui-baseline.md#the-machines): the M5 Max without a
window, the memory Display at 1280 × 800; and the web host in headless
Chromium 149 at two pixels to a CSS pixel. The Mac's one-minute load was
1.9 to 2.4 through the series. The screen was locked, so no window drew.

## `tests/scenebench` on the Mac

Four compositors booted turn and turn about beside `tests/scenebench`,
eight rounds: before and after, each as it is and with the clock read
before the memory Display's read back (the baselines' "draw alone"
probe). Microseconds: the median of the eight boots' mean composite
times, then the least and the most.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 19 (18–32) | 19 (17–26) | 2,709 (2,531–2,811) | 2,748 (2,567–2,840) |
| 100 rects | 98 (93–171) | 97 (95–110) | 1,722 (1,698–1,833) | 1,712 (1,699–1,822) |
| **1,000 rects** | **204 (192–220)** | **210 (193–224)** | 2,055 (1,995–2,193) | 2,046 (2,018–2,166) |
| A full-tile image | 112 (106–128) | 116 (108–160) | 1,886 (1,857–1,955) | 1,882 (1,863–1,994) |
| 50 lines of 48 glyphs | 208 (207–234) | 202 (201–223) | 1,986 (1,957–2,050) | 1,982 (1,965–2,356) |

The slowest single draw of 1,000 rects in the 160 frames was 409 µs
before and 394 µs after. The budget is a 4 ms turn.

## `tests/scenebench` in the tab

Four loads of the page after, against the float records' four. A frame's
bytes on the GPU ring are the same for every scene: 520, 13,440,
128,640, 768 and 307,840.

| Scene | Tick to present, before | After | Instructions, thousands, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 0.8 ms | 0.8 | 182 | 180 (173–191) |
| 100 rects | 1.2 | 1.3 | 432 | 434 (416–442) |
| **1,000 rects** | 3.0 | 2.98 (2.9–3.05) | 2,116 | 2,108 (2,088–2,138) |
| A full-tile image | 0.85 | 0.83 | 421 | 429 (411–438) |
| 50 lines of 48 glyphs | 3.4 | 3.55 (3.4–3.6) | 2,644 | 2,655 (2,627–2,665) |

## Home's first frame

**Mac**, the baselines' probe in both builds, eight boots each, turn
about.

| | Before | After |
|---|---:|---:|
| Elements, puts | 111, 81 | 111, 81 |
| Launch to `home: on screen` | 690 ms (681–702) | 691 (677–698) |
| Describing the window | 633 µs (591–1,280) | 650 (588–692) |
| Laying it out | 6 µs | 6 |
| Reconciling | 40 µs (37–46) | 40 (37–43) |
| Compositing that frame, with the read back | 4.76 ms (4.28–5.17) | 4.60 (4.30–4.90) |

**Tab**, four loads after: the first present, which holds Home, 416 ms
after navigation start (413 to 420), where the float records had 418.
Its frame is 2,741,992 bytes of the GPU ring where it was 2,741,176: the
painter makes a texture of one texel at its start, for a part whose
draws read none. The second frame is 68,096 bytes, as before, and
compositing the first 6.8 million instructions (6.5 to 7.0), as before.

## The size of the programs

The C that the compiler writes for Home is 14,017,034 bytes after, of
the 16,777,216 a program may be, where it was 14,093,332. The
compositor's is 11,758,502, where it was 11,841,416.

## Not measured

A window on the Mac, as in the baselines: the screen was locked. Glass
time, input latency, the Raspberry Pi. `tests/hello` ran once after as a
check that the build boots, 23.703 µs and 28 ns: this change touches no
ring of `sv`'s, doorbell, scheduling, fault or mapping.
