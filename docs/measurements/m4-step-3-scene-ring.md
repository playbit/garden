# 2026-11-07, M4 step 3, the clients' Channels and the scene ring

[M4 framebuffer setup](m4-step-2-framebuffer.md). With `compositor=0`, the
compositor received a Channel and `CLIENT` per cell, then `GONE` at exit. Both
sides used the scene protocol and shared SHA-256. Pool and window capacity grew
from 64 to 512 MiB, increasing the window tables in each cell's BSS from 32 to
256.

| Run | Result |
|---|---|
| `apps/compositor` with `apps/rects`, `compositor=0` | five records printed on the present, `rects: shown in frame 1`; the client 18 exits and 7 ms, the compositor 127 exits and 8 ms, exit 0 |
| `apps/framebuffer`, the memory display, 300 frames | 16,666 µs for every interval; paints 511 to 2,970 µs, mean 1,473; presents 36 to 282 µs, mean 95 |
| `apps/hello`, two runs | 31,401 and 31,133 ns per sync round trip, 34 and 33 ns per batched op (step 2: 30,109 and 34) |
| `apps/memory`, `apps/ping` with `apps/pong`, `apps/space`, `apps/readonly`, `apps/channel` with `apps/wait`, `apps/stack`, `apps/board` | unchanged |

`sv` is 68,776 bytes.
