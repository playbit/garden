# 2026-11-29, B1 store writer check, hello and starts through init

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB Mac pages. Garden's
Linux 7.3.3 host uses 4 KiB pages. Virtualization.framework ran four
CPUs and 2,048 MiB with nesting disabled. The Mac was shared.

Each row gives three boots of main at `c5786796` and three with the
writer check by object. The images alternated before, after for each
pair, with a fresh 256 MiB disk for each boot. Hello used the bare line.
For starts, a private build of init timed its ordinary `cell_start`
with the cell counter. Init started the C counter twice under one path
in consecutive, previously unused slots. The first start created both
spaces. The second found them already present in the same instance.
Timing ended on return to init, before printing or wiring the child.

| Measurement | Before (three boots in order) | After (three boots in order) |
|---|---|---|
| Hello synchronous, µs per round trip | 75.57, 46.83, 35.40 | 71.55, 38.70, 42.77 |
| Hello batched, ns per op | 77, 47, 41 | 49, 39, 58 |
| Init start, first use, ms | 0.750, 7.166, 1.445 | 1.675, 4.166, 0.887 |
| Init start, warm, ms | 0.802, 4.410, 1.212 | 1.461, 1.029, 1.342 |

The counter is unflagged. These successful starts each still take one
start op. The table walk that names a writer runs only on refusal.
The paired changes vary in sign for all four measurements.
