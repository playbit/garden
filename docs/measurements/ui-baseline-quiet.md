# 2026-12-10, the UI system's baselines on a quiet Mac: the tree before it and the tree after, in one sitting

[The baselines](ui-baseline.md) of the UI system were taken on a shared
Mac under other sessions' load, with the screen locked. They owed a
quiet machine and a window. This is that sitting, with today's tree
beside the baselines': `tests/scenebench` without a window, in a window
and in a browser tab, and Home's first frame.

Nothing in this change is built into Garden. Two builds, each frozen as
a kit (runner, kernel, initramfs, binaries, store image) and booted turn
and turn about:

- **Before**: Garden `c9f17577`, the baselines' commit: the tree before
  the UI system. Its draw-alone compositor is the December 6 file byte
  for byte.
- **After**: Garden `43cdd8d1`, the head of
  [playbit/garden#145](https://github.com/playbit/garden/pull/145):
  `main` at `3bf74360` with the last of [the UI system's](../scene.md) parts
  merged into it. It is all of `main`, not the UI system alone: the
  [doorbell answered on the cell's CPU](sync-doorbell.md) is in it too.

## The machine

[EL0 on the M5 Max](README.md#november-2026-mac-setups), macOS 27.2
(26B123), each kit's kernel built from its tree's `linux/garden.config`,
`incognito=1`, the memory Display of 1280 × 800 at 60 Hz where there is
no window. On mains power. The built-in display was the
only one attached, awake and unlocked, and nobody was at the keyboard:
the last input was 3 to 47 minutes before each boot.

**What quiet was.** Each boot began once the Mac had been at least 85%
idle for two seconds with no compiler, `make`, VM or headless browser of
any session running. Other sessions built now and then, and the gate
waited for them. Two stray processes of other sessions each held a core
throughout, so the Mac was 85 to 87% idle at every gate and its
one-minute load read 3.1 to 6.4.

**A quiet Mac draws a frame more slowly than a busy one.** The same
binary that read 177 µs for the draw of 1,000 rects on December 6, with
other sessions compiling, read 492 µs here. A control with that one
binary shows it is the Mac's state: the before kit's draw-alone
compositor, four boots on the quiet Mac and four with four busy loops
beside the boot, turn and turn about.

| Scene, the draw alone | Quiet | Four busy loops beside it |
|---|---:|---:|
| An empty frame | 24–35 µs | 30–35 |
| 100 rects | 237–319 | 115–139 |
| **1,000 rects** | **369–483** | **222–242** |
| A full-tile image | 239–260 | 147–162 |
| 50 lines of 48 glyphs | 442–507 | 189–222 |
| A put of a rect | 35–114 ns | 29–36 |

A compositor that draws for a fraction of a millisecond 60 times a
second leaves its cores idle between frames, and a core that idles is
clocked down and woken. Work beside it keeps the cores up. Which of the
two it is was not separated. So a figure taken "under another's load",
as every step's entry of the plan was, is of warm cores, and compares
with others of its own sitting only. Both conditions are given below.

## `tests/scenebench` without a window

`run.sh incognito=1 compositor=0 gpu=2` with a kit's compositor,
`scenebench` and `gpu`. Each scene is presented 20 times. A figure is
the median of each boot's mean composite time, then the least and the
most. **Draw alone** is a compositor built with the clock read before
the frame is converted for the memory Display and read back, as in the
baselines. On today's tree that is:

```diff
+          let t1 = cpuTicks ()
           if !window then {
             if !std.paint.sdr.show g (if k == 0 then b0 else b1) then host.fail "the frame was not read back"
           }
-          let t1 = cpuTicks ()
```

Quiet: eight boots of each of the four compositors, the order moved on
by one each round, load 3.2 to 6.4. Busy: six boots of each draw-alone
compositor with four busy loops beside it, load 3.8 to 5.6.

| Scene, the draw alone, µs | Before, quiet | After, quiet | Before, busy | After, busy |
|---|---:|---:|---:|---:|
| An empty frame | 27 (19–29) | 12 (9–16) | 32 (30–38) | 22 (21–24) |
| 100 rects | 308 (289–329) | 150 (103–186) | 128 (124–138) | 124 (114–137) |
| **1,000 rects** | **492 (440–517)** | **524 (243–552)** | **225 (220–234)** | **351 (320–372)** |
| A full-tile image | 254 (242–266) | 78 (69–93) | 149 (141–159) | 67 (62–78) |
| 50 lines of 48 glyphs | 437 (342–474) | 456 (358–489) | 197 (195–213) | 312 (293–344) |

The slowest single draw of the 160 quiet frames of a scene was 161,
461, 693, 1,517 and 1,494 µs before, and 52, 291, 770, 896 and 837 µs
after.

With the Display's read back, the stock compositors on the quiet Mac:

| Scene, a stock frame without a window, µs | Before | After |
|---|---:|---:|
| An empty frame | 3,066 (3,004–3,204) | 2,786 (2,397–2,910) |
| 100 rects | 3,973 (2,228–4,113) | 3,428 (2,606–3,614) |
| 1,000 rects | 4,172 (2,321–4,353) | 3,560 (2,606–4,070) |
| A full-tile image | 3,892 (3,430–4,085) | 3,134 (2,800–3,295) |
| 50 lines of 48 glyphs | 4,388 (2,297–4,512) | 3,870 (2,989–4,093) |

December 6 read 1,870 µs at load 5 for the stock frame of 1,000 rects
before. The read back is slower on a quiet Mac too, and a window's
frame has none of it.

A put of a rect took 79 to 113 ns at the median of a series on the quiet
Mac (27 to 177 over the 32 boots) and a delete 31 to 42 ns (11 to 58).
Beside the busy loops a put took 45 ns before (27–67) and 52 ns after
(39–81), a delete 15 and 17 ns. A rect's put is 144 bytes of the scene
ring before and 208 after.

Today's `scenebench` has eight scenes the baselines' has not. The draw
alone, on today's tree:

| Scene, µs | Quiet | Busy |
|---|---:|---:|
| 100 shadows of blur 8, corners of 8 | 104 (64–111) | 82 (73–93) |
| 100 rects in a group at a half, one picture | 158 (132–178) | 120 (82–157) |
| 100 rects in a group with a rounded clip | 104 (82–116) | 88 (80–107) |
| 8 groups at a half of two rects that overlap, 8 pictures | 292 (227–299) | 203 (144–225) |
| 100 rects that shimmer | 115 (109–117) | 102 (96–117) |
| 100 rects under glass of 320 by 200, blur 8 | 210 (169–225) | 195 (187–203) |
| 100 rects under glass over the tile, blur 24 | 236 (166–259) | 197 (171–226) |
| 100 rects under 8 panes of glass of 120 by 200, blur 8 | 438 (254–450) | 330 (268–374) |

## `tests/scenebench` in a window

The same line with `display=1280x800`: a window of 1280 × 800 points on
the built-in display, a surface of 2560 × 1600 pixels, a tick every
8.33 ms. The window was in front and the display awake. Each kit's
runner was built with a line in `frame_presented` of
`host/macos/dawn.cc` that prints, for every frame of the stream that
has the surface, its bytes on the GPU ring and the time from the tick
that offered its drawable to its present:

```diff
+    fprintf(stderr, "vzrun: trace: frame %llu: %llu bytes, tick to present %llu us\n",
+            (unsigned long long)gFrameBytes.n + 1, (unsigned long long)gBytes, (unsigned long long)(traced / 1000));
     stat_add(&gFrameBytes, gBytes);
```

Six boots of each kit, turn and turn about, after one boot of each that
is not counted (Metal's shader cache is per executable path). Load 3.1
to 3.8.

The **turn** is the compositor's composite time on the surface, each
boot's mean. **Tick to present** is the runner's, each boot's median.

| Scene | Ring bytes a frame, before | After | The turn, µs, before | After | Tick to present, µs, before | After |
|---|---:|---:|---:|---:|---:|---:|
| An empty frame | 520 | 496 | 54 (50–63) | 16 (15–19) | 460 (440–556) | 168 (158–182) |
| 100 rects | 7,040 | 13,440 | 212 (168–226) | 86 (53–91) | 576 (510–732) | 283 (158–331) |
| **1,000 rects** | **64,640** | **128,640** | **404 (223–434)** | **334 (298–431)** | **1,068 (514–1,174)** | **668 (604–816)** |
| A full-tile image | 704 | 768 | 260 (239–267) | 76 (68–82) | 923 (650–1,016) | 464 (401–476) |
| 50 lines of 48 glyphs | 154,240 | 307,840 | 532 (272–569) | 498 (436–528) | 1,609 (685–1,687) | 1,014 (963–1,046) |

The budget is a 4 ms turn for 1,000 rects (docs/m4.md 7). The turn is
0.40 ms of it before and 0.33 ms after, and the frame is presented
1.07 and 0.67 ms after its tick. The slowest single turn of the 120
of 1,000 rects was 876 µs before and 1,438 µs after.

Every frame was drawn on a drawable. Before, 99 to 101 of a boot's 101
frames were presented within a refresh of their tick. After, 257 or 258
of 261. The compositor's turn began 38 to 52 µs after its tick before
(a boot's mean) and 3 µs after it today. A present was shown one
refresh after it was sent: a scene's median over its boots was 8.0 to
9.5 ms.

Today's other scenes in the window:

| Scene | Ring bytes a frame | The turn, µs | Tick to present, µs |
|---|---:|---:|---:|
| 100 shadows of blur 8, corners of 8 | 13,440 | 159 (152–165) | 702 (662–722) |
| 100 rects in a group at a half, one picture | 14,064 | 186 (177–192) | 726 (682–759) |
| 100 rects in a group with a rounded clip | 13,440 | 136 (113–143) | 602 (591–609) |
| 8 groups at a half of two rects that overlap, 8 pictures | 8,848 | 295 (236–392) | 1,126 (952–1,228) |
| 100 rects that shimmer | 13,440 | 124 (99–153) | 651 (510–699) |
| 100 rects under glass of 320 by 200, blur 8 | 17,184 | 197 (188–225) | 794 (746–966) |
| 100 rects under glass over the tile, blur 24 | 17,184 | 262 (219–289) | 1,108 (1,010–1,191) |
| 100 rects under 8 panes of glass of 120 by 200, blur 8 | 39,024 | 437 (367–449) | 967 (930–984) |

## `tests/scenebench` in the tab

[The baselines' page](ui-baseline.md#testsscenebench-in-the-tab) and
its traced `gpu.js`, for each tree: headless Chromium 149.0.7827.55,
unkernel a406e9d, two pixels to a CSS pixel, one CPU. Each kit has the
web kernel its tree's `linux/task-map.inc` asks for, built December 5
for the tree before and December 8 for today's. Six loads of each, turn
and turn about, load 3.8 to 4.6.

A cell's counter counts instructions in the tab, so a composite's
"time" is thousands of instructions.

| Scene | Ring bytes a frame, before | After | Tick to present, ms, before | After | Instructions a composite, thousands, before | After |
|---|---:|---:|---:|---:|---:|---:|
| An empty frame | 520 | 496 | 0.82 (0.80–0.90) | 0.70 (0.70–0.80) | 176 (168–182) | 141 (135–157) |
| 100 rects | 7,040 | 13,440 | 1.20 (1.10–1.30) | 1.30 (1.20–1.35) | 428 (421–449) | 430 (428–432) |
| **1,000 rects** | **64,640** | **128,640** | **2.50 (2.45–2.80)** | **3.02 (2.80–3.25)** | **1,814 (1,777–1,831)** | **2,532 (2,509–2,545)** |
| A full-tile image | 704 | 768 | 0.85 (0.80–0.90) | 0.82 (0.75–1.00) | 433 (426–457) | 387 (379–414) |
| 50 lines of 48 glyphs | 154,240 | 307,840 | 2.20 (2.10–2.25) | 3.25 (3.00–3.40) | 1,868 (1,856–1,886) | 2,728 (2,714–2,741) |

The first frame of a load carried 14,024 bytes before and 20,032 after.
A put was 286 instructions before and 292 after, a delete 188 in both.
The bytes before are December 6's, and the instruction counts are
within 5% of its, 10% for the image. Its ticks to present, taken at
load 5 to 7, were 0.05 to 0.3 ms longer.

An instance of a rect or a glyph is 128 bytes today where it was 64,
which is the frame's bytes doubled and 40 to 46% more instructions for
the two scenes that are all instances.

Today's other scenes: 13,440 bytes and 430 thousand instructions for
the 100 shadows (1.05 ms from tick to present), 14,064 and 532 for the
group at a half (1.40), 13,440 and 431 for the rounded clip (1.10),
8,848 and 636 for the eight groups (2.58), 13,440 and 530 for the
shimmer (1.30), 17,184 and 738 for glass of 320 by 200 (1.90), 17,184
and 646 for glass over the tile (1.93), 39,024 and 1,650 for the eight
panes (6.25).

## Home's first frame on the Mac

`garden boot offscreen=1 incognito=1 service=0 home=0 gateway=1
source=2 gpu=3 clipboard=4` and the five binaries, as
[the baselines'](ui-baseline.md#homes-first-frame) with the agent
service left out, eight boots of each tree, load 3.3 to 4.2. `garden
boot` runs the build in place, so the two series are 13 minutes apart
and not turn and turn about. The probe is the baselines', in
`sys.desktop.localcommand`; today's tree counts the bytes the same way
and hands the records to `scene.store`.

| | Before | After |
|---|---:|---:|
| Launch to `home: on screen` | 717 ms (694–860) | 508 ms (496–528) |
| Launch to the line of the frame that holds it | 746 ms (708–880) | 526 ms (518–546) |
| Elements, node puts | 117, 87 | 120, 87 |
| As records in a scene ring | 13,008 bytes | 22,272 |
| Describing the window | 0.90 ms (0.85–1.09) | 30 µs (29–34) |
| Laying it out | 8.5 µs (7–11) | 7 µs (7–8) |
| Reconciling, the 87 puts | 46 µs (44–69) | 187 µs (184–208) |
| Compositing that frame, with the Display's read back | 4.7 ms (4.1–5.4) | 5.8 ms (5.6–6.0) |

The kit's timer covers the last pass of a description, in both trees:
a first pass that asks for a second is not in it. The frame with Home
is the second of a boot in both.

## Not measured

- **Home's first frame in a tab.** Its line has a gateway on it, and
  no Home with a gateway was loaded in a tab in this sitting. Without
  one Home shows its sample data, 319 elements, which is another frame.
  [December 6's figures](ui-baseline.md#homes-first-frame) stand: its
  bytes and instruction counts do not move with load, and its two times
  (418 ms to the first present, 30 ms from the tick before it) were
  taken at load 5 to 7.
- Home's first frame in a window. The
  [foreground launch](home-first-frame.md) is the nearest entry.
- A Mac with nothing else on it: two processes held a core each.
- Glass time, input latency, the Raspberry Pi, a visible browser.
