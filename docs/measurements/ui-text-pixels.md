# 2026-12-11, text and box edges on device pixels

The compositor rounds box edges after their parents move and uses the
first glyph of a row to snap the entire row. This compares T5 with its
T4 base (`90030f3d`) on the same M1 Max. The scene node stays 192 bytes.
To preserve shared edges and glyph positions after fractional scrolls,
each frame row holds its painter position in two binary64 words,
including a glyph packet's row shift. This is eight bytes more per
row than T4, 229,760 bytes at the 28,720-row bound. Canvas painters
keep one row's shift while walking its display list. The box shader
receives its original four device edges in the same 128-byte instance.
It evaluates pixel coverage from those edges. A frame holds 23 more
32-byte rounded clips for painting (736 bytes), alongside the
fractional clips for pointer hits.
[Display coordinates](../scene.md#32-one-draw-vocabulary-in-floats)

## Machine and series

MacBookPro18,4, Apple M1 Max, 10 cores, 32 GiB, on AC. macOS 27.0
(26A428), 16 KiB host pages. Garden ran in an Apple Virtualization
guest, four vCPUs and 2 GiB, Linux 7.3.3, 4 KiB pages, EL0 cells
without nesting. The memory Display was 1280 × 800 at 60 Hz.

Eight rounds interleaved the before and after compositors. Each round
ran stock and draw-only versions on both builds and a separate
three-packet text probe on both draw-only builds. The order rotated
each round and reversed on alternate rounds. Each boot used a fresh
`incognito=1` instance and its build's public shader catalog. Before each boot the host was at least 85%
idle for the two-second sample and had no compiler or VM running.
Observed CPU idle was 85.8–97.8%, one-minute load
1.46–3.17, and the time since keyboard or pointer
input 0.00–0.20 hours.

The [original baseline](ui-baseline.md) uses the same two clocks.
`tests/scenebench` presents each scene 20 times. The stock frame
includes the conversion and GPU readback to the memory Display. For
the draw-only variant the final `cpuTicks ()` in `sys.desktop.rungpu`
is read immediately before `std.paint.sdr.show`. Each cell below gives
the median of eight boot means in microseconds (least–greatest boot
mean), rounded to the nearest microsecond.

| Scene | Draw before | Draw after | Stock before | Stock after |
|---|---:|---:|---:|---:|
| An empty frame | 43 (37–59) | 46 (37–54) | 4,808 (4,675–4,994) | 4,672 (4,575–4,945) |
| 100 rects | 388 (323–478) | 406 (318–441) | 7,855 (7,682–8,280) | 8,076 (7,232–9,808) |
| 1,000 rects | 1,299 (1,138–1,420) | 1,396 (1,079–1,542) | 8,916 (8,426–9,554) | 9,039 (8,534–9,252) |
| A full-tile image | 224 (199–251) | 253 (197–325) | 7,711 (7,012–8,112) | 7,572 (7,356–8,043) |
| 50 lines of 48 glyphs | 1,124 (905–1,223) | 1,218 (866–1,336) | 8,899 (8,111–9,196) | 8,890 (8,405–9,700) |
| 100 shadows of blur 8, corners of 8 | 302 (281–325) | 294 (197–325) | 9,513 (9,377–9,807) | 9,432 (8,006–9,914) |
| 100 rects in a group at a half, one picture | 528 (455–577) | 494 (406–545) | 8,558 (8,036–9,140) | 8,830 (7,989–9,397) |
| 100 rects in a group with a rounded clip | 275 (218–343) | 286 (249–349) | 7,933 (7,671–8,503) | 7,866 (7,415–8,637) |
| 8 groups at a half of two rects that overlap, 8 pictures | 819 (746–965) | 762 (665–887) | 7,882 (6,725–8,582) | 8,348 (7,739–8,501) |
| 100 rects that shimmer | 295 (273–305) | 312 (269–354) | 8,386 (7,978–8,708) | 8,232 (7,748–8,552) |
| 100 rects under glass of 320 by 200, blur 8 | 542 (400–646) | 561 (535–751) | 9,791 (9,067–10,601) | 9,860 (9,370–10,157) |
| 100 rects under glass over the tile, blur 24 | 648 (560–713) | 626 (545–706) | 9,561 (9,119–10,098) | 9,354 (8,458–10,647) |
| 100 rects under 8 panes of glass of 120 by 200, blur 8 | 3,578 (2,287–4,504) | 3,355 (2,571–3,751) | 10,360 (9,459–10,724) | 10,302 (9,858–11,246) |

The 1,000-rectangle draw took 1.299 ms
before and 1.396 ms after, against the
4 ms turn budget. The stock frame on this M1 took
9.04 ms including readback. The
[previous quiet series](ui-baseline-quiet.md) measured 0.52 ms for
the draw alone and 3.56 ms with readback on the M5 Max. The two
machines have different GPU and idle-clock behavior.

## Inter rows in three packets

The stock text scene uses the fixed-cell font. A second client shaped
`abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUV` at the kit's
medium weight, then sent 50 rows of its 48 Inter glyphs. Each row had
three 16-glyph packets made with `std.ui.latin.bounded`. The first
row started at (5.5, 0.5) in scene units, with 16 units between rows.
The first id of each row was `1 + row * 3` and the two following ids
completed it. T5 set all three packets' `row_first` to that first id.
The client waited for the first frame to warm the outlines, presented
the same scene 20 times and read `scene.Frame.composite` each time.

| Scene | Draw before, µs | Draw after, µs |
|---|---:|---:|
| 50 Inter rows × 48 glyphs | 781 (709–882) | 830 (697–1,126) |

Each pair used `./run.sh incognito=1 compositor=0 gpu=2 COMPOSITOR
CLIENT _build/apps/gpu.bin`, with the C scene benchmark or the Inter
client as `CLIENT`. The kernel, runner and GPU cell stayed fixed
throughout the sitting.
