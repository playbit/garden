# 2026-11-27, G2 explicit builds in the graph workspace

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), Darwin 27.2.0, 16 KiB
host pages. Garden Linux 7.3.3 used 4 KiB guest pages, four vCPUs and
2,048 MiB under Virtualization.framework, with EL0 cells and nesting
disabled. The packaged SDK used LLVM 23.1.6.

## Elapsed time and transfer size

The source cell reused its graph model and object buffers after resolving
the tree. Each row uses one warm-up pair and five measured
pairs, timing each command from launch to exit on the Mac. Parentheses
give the range around the median. All twenty pairs compared equal over
the full binary. The VM was already running with its graph imported.
[Commands](g2-explicit-build.md#repeat) · [Previous run](g2-build-scratch.md)

| SDK | Program | C bytes | Flat bytes | Source build (ms) | Direct build (ms) |
|---|---|---:|---:|---:|---:|
| Development | Hello | 104,404 | 46,740 | 373.1 (372.5–380.4) | 273.1 (266.5–280.8) |
| Development | Clicker | 221,397 | 75,748 | 484.7 (478.1–485.9) | 373.5 (366.8–379.4) |
| Packaged | Hello | 104,404 | 46,740 | 336.1 (330.6–342.2) | 208.0 (202.7–210.4) |
| Packaged | Clicker | 221,397 | 75,748 | 569.0 (566.7–579.1) | 435.7 (427.7–465.7) |

## Guest hello and startup memory

One incognito boot of `./run.sh incognito=1 _build/tests/hello.bin` at
`7721ee18` and one with the revised source and Mac runner. Over one
million synchronous round trips the means were 27,498 ns before and
25,282 ns after. Over one million batched operations they were
31 ns and 30 ns. Both bare guests exited zero.

The source binary declares 84 startup blocks. On a 1,696 MiB VM with
a 176 MiB slot share, a portless cell served `src sessions` and reported
the compiler unavailable. On a trusted boot of the same size, the cell
completed 16,400 build requests for an absent ref in 4.4 seconds. On
that same boot it imported the graph and built Hello, Clicker and Home
(984,372 flat bytes), each identical to a direct build.
