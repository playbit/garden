# 2026-12-11, text and box edges on device pixels

The compositor rounds box edges after their parents move and uses the
first glyph of a row to snap the entire row. This compares T5 with its
T4 base (`90030f3d`) on the same M1 Max. The scene node stays 192 bytes.
To preserve shared edges and glyph positions after fractional scrolls,
each frame row holds its painter position in two binary64 words,
including a glyph packet's row shift. This is eight bytes more per
row than T4, 229,760 bytes at the 28,720-row bound. Canvas painters
keep one row's shift while walking its display list.
[Display coordinates](../scene.md#32-one-draw-vocabulary-in-floats)

## Machine and series

MacBookPro18,4, Apple M1 Max, 10 cores, 32 GiB, on AC. macOS 27.0
(26A428), 16 KiB host pages. Garden ran in an Apple Virtualization
guest, four vCPUs and 2 GiB, Linux 7.3.3, 4 KiB pages, EL0 cells
without nesting. The memory Display was 1280 × 800 at 60 Hz.

Eight rounds interleaved the before and after compositors. Each round
ran stock and draw-only versions on both builds and a separate
three-packet text probe on both draw-only builds. The order rotated
each round and reversed on alternate rounds. Each boot was a new
`incognito=1` instance. Before each boot the host was at least 85%
idle for the two-second sample and had no compiler or VM running.
Observed CPU idle was 93.2–97.6%, one-minute load
1.63–2.74, and the time since keyboard or pointer
input 209.94–210.02 hours.

The [original baseline](ui-baseline.md) uses the same two clocks.
`tests/scenebench` presents each scene 20 times. The stock frame
includes the conversion and GPU readback to the memory Display. For
the draw-only variant the final `cpuTicks ()` in `sys.desktop.rungpu`
is read immediately before `std.paint.sdr.show`. Each cell below gives
the median of eight boot means in microseconds (least–greatest boot
mean), rounded to the nearest microsecond.

| Scene | Draw before | Draw after | Stock before | Stock after |
|---|---:|---:|---:|---:|
| An empty frame | 46 (35–49) | 47 (45–59) | 4,734 (4,702–5,050) | 4,808 (4,487–4,887) |
| 100 rects | 424 (315–463) | 446 (372–482) | 7,682 (7,246–8,347) | 7,739 (7,565–8,117) |
| 1,000 rects | 1,300 (1,170–1,468) | 1,441 (1,202–1,610) | 9,122 (8,637–9,525) | 9,131 (8,741–9,748) |
| A full-tile image | 242 (228–281) | 230 (178–248) | 7,474 (7,019–8,252) | 7,663 (7,326–7,859) |
| 50 lines of 48 glyphs | 1,148 (996–1,237) | 1,054 (724–1,357) | 8,706 (8,554–9,391) | 8,812 (8,121–9,302) |
| 100 shadows of blur 8, corners of 8 | 269 (242–386) | 294 (261–338) | 9,664 (9,419–9,912) | 9,652 (8,323–10,216) |
| 100 rects in a group at a half, one picture | 506 (294–602) | 508 (321–568) | 8,812 (8,603–9,466) | 8,700 (7,878–9,388) |
| 100 rects in a group with a rounded clip | 266 (224–310) | 281 (253–310) | 7,880 (7,535–8,228) | 8,050 (7,667–8,761) |
| 8 groups at a half of two rects that overlap, 8 pictures | 814 (616–977) | 882 (820–1,139) | 8,318 (8,031–9,227) | 7,976 (7,357–8,469) |
| 100 rects that shimmer | 304 (289–348) | 313 (256–359) | 8,374 (7,642–9,131) | 8,550 (8,139–8,813) |
| 100 rects under glass of 320 by 200, blur 8 | 526 (448–590) | 569 (468–646) | 9,895 (9,515–10,581) | 9,600 (9,262–10,424) |
| 100 rects under glass over the tile, blur 24 | 612 (554–914) | 678 (614–799) | 9,650 (9,062–9,803) | 9,592 (8,559–10,382) |
| 100 rects under 8 panes of glass of 120 by 200, blur 8 | 3,688 (2,829–4,007) | 3,236 (2,865–4,262) | 10,258 (9,599–11,326) | 10,546 (9,822–11,198) |

The 1,000-rectangle draw took 1.300 ms
before and 1.441 ms after, against the
4 ms turn budget. The stock frame on this M1 took
9.13 ms including readback. The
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
| 50 Inter rows × 48 glyphs | 772 (751–865) | 704 (642–785) |

Each pair used `./run.sh incognito=1 compositor=0 gpu=2 COMPOSITOR
CLIENT _build/apps/gpu.bin`, with the C scene benchmark or the Inter
client as `CLIENT`. The kernel, runner and GPU cell stayed fixed
throughout the sitting.
