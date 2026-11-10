# 2026-11-07, M4 step 3, the clients' Channels and the scene ring

`compositor=0` now also makes a Channel between the compositor and every
other cell, with a `CLIENT` message per cell and `GONE` at its exit;
`cell/scene.c` is the client library over cell/scene.h, and
`lib/sha256.c` is the hash on both sides (docs/m4.md 3, 8 step 3). The
Memory pool and the window region grew from 64 to 512 MiB, which is 256
window tables in every cell's BSS instead of 32. Same machine and image
as step 2.

| Run | Result |
|---|---|
| `apps/compositor` with `apps/rects`, `compositor=0` | five records printed on the present, `rects: shown in frame 1`; the client 18 exits and 7 ms, the compositor 127 exits and 8 ms, exit 0 |
| `apps/framebuffer`, the memory display, 300 frames | 16,666 µs for every interval; paints 511 to 2,970 µs, mean 1,473; presents 36 to 282 µs, mean 95 |
| `apps/hello`, two runs | 31,401 and 31,133 ns per sync round trip, 34 and 33 ns per batched op (step 2: 30,109 and 34) |
| `apps/memory`, `apps/ping` with `apps/pong`, `apps/space`, `apps/readonly`, `apps/channel` with `apps/wait`, `apps/stack`, `apps/board` | unchanged |

`sv` is 68,776 bytes.
