# 2026-12-17, smooth corners, compositor time

[Garden VM on the M5 Max](README.md#november-2026-mac-setups),
macOS 27.2, 16 KiB host pages, Linux 7.3.3, 4 KiB guest pages, EL0
without nesting. The memory Display was 1280 × 800 at 60 Hz. The
composite includes GPU readback. The Mac was shared.

Both builds ran the same [scenebench](../../tests/scenebench.c) client.
It presents the same thousand 40 × 40 boxes twice, first square and
then with a radius of 12, half of them translucent. Each scene runs
for 20 frames. The separate shadows have radius 8 and blur 8. The clip
has radius 16. The old compositor and its shader catalog came from
`cd806388`. The new one uses three quadratic Béziers per corner except
at the radius limit. Each boot used its matching image and compositor.

```sh
./run.sh incognito=1 compositor=0 gpu=2 _build/apps/compositor.g.bin \
  _build/tests/scenebench.bin _build/apps/gpu.g.bin
```

Six pairs of boots, reversing the order each pair. Each column gives
the median of the six boot means in microseconds, with their range
in parentheses. Present to shown includes the wait for a display tick.

| Scene | Composite before | Composite after | Present to shown before | Present to shown after |
|---|---:|---:|---:|---:|
| 1,000 square boxes | 2135 (2006–2279) | 2302.5 (2081–6029) | 16152 (16096–16181) | 16141.5 (15989–16812) |
| 1,000 rounded boxes | 2317 (2214–2421) | 2525 (2288–4453) | 16187.5 (16139–16228) | 16151.5 (15501–16219) |
| 100 shadows | 2443.5 (2272–2532) | 2922 (2728–3097) | 16225.5 (16158–16288) | 16170 (16046–16196) |
| 100 boxes under a rounded clip | 1587 (1454–1718) | 1704.5 (1578–2554) | 16160 (16079–16239) | 16134 (16095–16182) |

The rounded workload took longer in each pair. The median of the
within-pair differences was 184.5 µs. The difference of the two medians
was 208 µs (9%). For shadows the latter was 478.5 µs (20%). Present to
shown stayed near one tick. The square control moved too, so the full
difference cannot be attributed to the curve calculation alone.

All twelve boots finished. The worst individual rounded frame went from
6,205 to 7,965 µs. The square control went from 3,448 to 22,019 µs,
with the slowest frame in the same new boot as the slowest rounded
frame. Both new medians were below the 4 ms budget. Neither workload
met it on every frame.

An earlier six pairs, before skipping the straight interior and
restricting each half of the shadow integral to its diagonal height,
gave 2,346.5 to 2,634 µs for rounded boxes and 2,536 to 3,291.5 µs
for shadows. The two series ran at different times on a shared host.
The numbers above use only the final series. They exclude shader
startup. The first large-corner screenshot on the final shader took
372 ms to composite. In the subsequent timed boots the compositor
already had a chance to compile the shader before the rounded workload.
