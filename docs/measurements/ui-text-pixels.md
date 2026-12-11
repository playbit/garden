# 2026-12-11, text and box edges on device pixels

The compositor rounds box edges after their parents move and uses the
first glyph of a row to snap the entire row. This compares T5 with its
T4 base (`9222dc77`) on the same M1 Max. The later T4 integration
at `5256ac51` left the compositor and painter source unchanged.
The scene node stays 192 bytes.
The frozen frame uses the two words that held a second copy of its
tree position to keep the row's shift. Canvas painters keep the shift
of one row while walking its display list.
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
Observed CPU idle was 94.0–97.4%, one-minute load
1.55–2.94, and the time since keyboard or pointer
input 209.44–209.53 hours.

The [original baseline](ui-baseline.md) uses the same two clocks.
`tests/scenebench` presents each scene 20 times. The stock frame
includes the conversion and GPU readback to the memory Display. For
the draw-only variant the final `cpuTicks ()` in `sys.desktop.rungpu`
is read immediately before `std.paint.sdr.show`. Each cell below gives
the median of eight boot means in microseconds (least–greatest boot
mean), rounded to the nearest microsecond.

| Scene | Draw before | Draw after | Stock before | Stock after |
|---|---:|---:|---:|---:|
| An empty frame | 45 (41–48) | 46 (40–49) | 4,814 (4,678–4,956) | 4,840 (4,700–5,062) |
| 100 rects | 425 (288–459) | 420 (338–474) | 7,801 (6,617–8,174) | 7,938 (7,459–8,272) |
| 1,000 rects | 1,255 (1,043–1,365) | 1,386 (1,344–1,456) | 8,900 (8,528–9,936) | 8,934 (8,387–9,513) |
| A full-tile image | 261 (232–301) | 248 (196–277) | 7,573 (7,331–7,808) | 7,657 (7,482–8,020) |
| 50 lines of 48 glyphs | 1,130 (967–1,202) | 1,084 (851–1,200) | 8,818 (7,318–9,109) | 9,139 (8,389–9,397) |
| 100 shadows of blur 8, corners of 8 | 278 (233–343) | 291 (254–320) | 9,569 (9,297–9,854) | 9,870 (8,660–10,260) |
| 100 rects in a group at a half, one picture | 494 (414–605) | 478 (440–571) | 8,750 (7,982–9,357) | 8,816 (8,213–9,112) |
| 100 rects in a group with a rounded clip | 277 (194–355) | 288 (236–361) | 7,824 (7,445–8,171) | 7,906 (7,522–8,201) |
| 8 groups at a half of two rects that overlap, 8 pictures | 802 (544–899) | 819 (675–965) | 7,992 (7,660–8,486) | 8,176 (7,905–8,622) |
| 100 rects that shimmer | 326 (281–408) | 297 (266–320) | 8,532 (8,059–9,053) | 8,450 (8,245–8,860) |
| 100 rects under glass of 320 by 200, blur 8 | 488 (316–592) | 520 (468–575) | 9,856 (9,452–10,255) | 9,856 (9,651–10,900) |
| 100 rects under glass over the tile, blur 24 | 630 (454–730) | 642 (527–677) | 9,798 (8,367–10,185) | 9,752 (9,275–10,073) |
| 100 rects under 8 panes of glass of 120 by 200, blur 8 | 3,302 (2,529–3,868) | 3,742 (2,108–4,233) | 10,412 (9,939–10,744) | 10,372 (10,039–11,107) |

The 1,000-rectangle draw took 1.255 ms before and 1.386 ms after, against the
4 ms turn budget. The stock frame on this M1 took
8.93 ms including readback. The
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
| 50 Inter rows × 48 glyphs | 778 (649–962) | 825 (701–999) |

Each pair used `./run.sh incognito=1 compositor=0 gpu=2 COMPOSITOR
CLIENT _build/apps/gpu.bin`, with the C scene benchmark or the Inter
client as `CLIENT`. The kernel, runner and GPU cell stayed fixed
throughout the sitting.
