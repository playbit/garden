# 2026-12-17, smoothing capsule joins and reducing fill and shadow cost

[Garden VM on the M5 Max](README.md#november-2026-mac-setups),
macOS 27.2, 16 KiB host pages, Linux 7.3.3, 4 KiB guest pages, EL0
without nesting. Shared machine. The first [smooth corners](smooth-corners.md)
build kept the entire end of a capsule circular. The revised shader
keeps a circular arc between the diagonals and eases into each long
edge. All three shaders draw the same square boxes.

## Drawing the same instances

A temporary Garden test compiled the original circular shader
(`cd806388`), the first smooth shader and the revised shader into
separate pipelines in one cell. It uploaded each scene once. Each
measurement drew that scene 16 times into one 1280 × 800 RGBA16Float
render pass, then divided the elapsed time from queue submission to
completion by 16. This includes submission and synchronization. It
excludes pipeline compilation, scene traversal and display readback.
These are elapsed times, not GPU timestamps.

The pipeline order rotated each round. Three boots, three warmup rounds
and 24 timed rounds per boot. The table gives the median of 72 samples
per shader in microseconds, with the middle 50% in parentheses. All
boxes are 40 × 40 with the placement and alternating opacity of
[scenebench](../../tests/scenebench.c). Both shadow rows use radius 8.

| Draw | Circular | First smooth | Revised |
|---|---:|---:|---:|
| 1,000 square boxes | 85.6 (80.6–95.0) | 97.5 (89.0–108.3) | 60.1 (54.8–64.5) |
| 1,000 boxes with radius 12 | 119.9 (115.8–128.5) | 154.1 (147.6–175.7) | 145.0 (140.2–156.2) |
| 100 shadows with blur 8 | 210.8 (204.0–220.6) | 295.8 (284.7–362.2) | 76.0 (73.8–79.9) |
| 100 shadows with blur 2 | 61.3 (58.5–65.2) | 79.0 (75.5–83.5) | 71.4 (67.7–75.9) |

A zero radius already bypassed the curve calculation in `cover`. It
still went through the shared fragment shader including border color
conversion. Plain fills now return after pixel intersection, fill and
opacity. Other draws unpack the border only when it has width. The
isolated test shows a cost to the shared path. It cannot tell us how
much of the earlier 8% composite difference came from shader code
generation or from variation between boots.

## Broad shadows

When the effective Gaussian deviation covers the radius and the turn
has its full reach on both axes, three weighted samples replace the
two half integrals per corner. The other cases retain the five-point
rule. Both paths skip corners outside the integration bounds.

To reproduce the weights, use unit radius and coordinates x and y
measured inward from the edges. Integrate over the region cut away
by the three quadratics. Its area is 0.225870834. For u = (x + y)/2,
the means of u, u² and u³ are 0.234425953, 0.064350694 and 0.019753795.
The two-point Gaussian rule matching those moments places weight
0.428439706 at u = 0.346379644 and the rest at u = 0.150505836.
Split the former equally at (x − y)/2 = ±0.288621711 to match the
mean square 0.035690095 on that axis. Multiply all weights by area/π.

An independent check integrated 512 midpoint slices per quadratic in
binary64. At radii of ¼, ½, ¾ and 1 effective deviation, sampling
each axis from −4 to 5 deviations in steps of 1/32, the largest
absolute difference per corner was 0.000031 in coverage. This checks
the approximation alone, before pixel filtering and rounding.

## Full composite

The first smooth build and the revision each ran the same 14 scenes
of [scenebench](../../tests/scenebench.c) on the 1280 × 800, 60 Hz
memory Display. The composite includes readback. Each boot used its
own image and compositor. Six pairs reversed order each time. The
table reports medians and ranges of the six 20-frame boot means in
microseconds. Present to shown includes waiting for the display tick.

```sh
./run.sh incognito=1 compositor=0 gpu=2 _build/apps/compositor.g.bin \
  _build/tests/scenebench.bin _build/apps/gpu.g.bin
```

| Scene | Composite before | Composite after | Present to shown before | Present to shown after |
|---|---:|---:|---:|---:|
| 1,000 square boxes | 2328 (1824–3023) | 1976.5 (1797–2712) | 16164.5 (15878–16184) | 16163.5 (16107–16201) |
| 1,000 rounded boxes | 2541 (2144–3442) | 2401.5 (2211–3233) | 16162 (16125–16266) | 16202 (16141–16224) |
| 100 shadows | 2959 (2824–3478) | 1945.5 (1775–2573) | 16156.5 (16002–16171) | 16163 (16132–16228) |
| 100 boxes under a rounded clip | 1531 (1436–2311) | 1605 (1423–2158) | 16171 (16088–16208) | 16158 (16125–16217) |

All twelve boots finished. Square boxes took less time in five pairs
and shadows in all six. Their medians fell by 15.1% and 34.3%.
Rounded boxes were faster in three pairs, with a 5.5% lower median.
The rounded clip was slower in four pairs, with a 4.8% higher median.
The ranges overlap. Present to shown stayed near one tick.

The slowest individual square frame went from 3,657 to 3,855 µs, the
slowest rounded frame from 4,214 to 4,764 µs and the slowest shadow
frame from 4,567 to 3,068 µs. Only rounded boxes exceeded the 4 ms
budget among these four revised scenes. The timed scenes exclude
shader startup. The first screenshot on the revised shader took
387 ms to composite.
