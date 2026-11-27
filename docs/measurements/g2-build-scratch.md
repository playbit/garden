# 2026-11-27, G2 explicit builds with per-request memory

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), Darwin 27.2.0, 16 KiB
host pages. Garden Linux 7.3.3 used 4 KiB guest pages, four vCPUs and
2,048 MiB under Virtualization.framework, with EL0 cells and nesting
disabled. The packaged SDK used LLVM 23.1.6.

## Elapsed time and transfer size

The source cell used one 16 MiB Memory object per build and read elapsed
time through the ring. Each row uses one warm-up pair and five measured
pairs, timing each command from launch to exit on the Mac. Parentheses
give the range around the median. All twenty pairs compared equal over
the full binary. The VM was already running with its graph imported.
Another test VM exercised a compiler timeout on the same Mac.
[Commands and previous run](g2-explicit-build.md#repeat)

| SDK | Program | C bytes | Flat bytes | Source build (ms) | Direct build (ms) |
|---|---|---:|---:|---:|---:|
| Development | Hello | 104,404 | 46,740 | 420.5 (414.2–430.4) | 313.8 (309.2–334.0) |
| Development | Clicker | 221,397 | 75,748 | 566.0 (539.7–575.9) | 465.0 (441.3–492.0) |
| Packaged | Hello | 104,404 | 46,740 | 398.9 (392.0–403.8) | 269.5 (257.3–284.0) |
| Packaged | Clicker | 221,397 | 75,748 | 705.8 (682.5–729.1) | 567.8 (544.7–578.2) |

## Guest hello and startup memory

One incognito boot of `./run.sh incognito=1 _build/tests/hello.bin` at
`7188098e` and one with the revised source and supervisor. Over one
million synchronous round trips the means were 24,172 ns before and
27,498 ns after. Over one million batched operations they were
29 ns and 31 ns. Both bare guests exited zero.

The source binary now declares 84 startup blocks, down from 92 at
`7188098e`. On a 1,696 MiB VM with a 176 MiB slot share, the portless
source cell served `src sessions`. On a trusted boot of the same size,
an explicit build reported insufficient scratch memory and the next
graph request succeeded.
