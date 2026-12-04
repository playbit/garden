# 2026-12-04, the run queue in a worker struct, tests/hello and pingpong

The generated coroutine runtime (lang/crt.c) moved its run queue and the
running coroutine from globals into `struct g_worker`, reached through a
constant pointer to the one worker. The frames stay the cell's. Base is
`5fa855a`; after is that commit with the change.

[EL0 on the M5 Max](README.md#november-2026-mac-setups), Garden VM
defaults, each boot `./run.sh incognito=1 _build/tests/<bin>` offscreen.
Three pairs per program, the order flipped on alternate pairs, one VM at
a time. Other builds ran on the Mac throughout, with a one-minute load
of 7 to 205, so the spread below is mostly the host's: the byte-identical
C hello moved by up to 14 µs between boots.

| Run | Base | After |
|---|---|---|
| `tests/pingpong.g`, ns per in-cell round trip (1M) | 25.51 / 20.77 / 20.27 | 23.83 / 18.72 / 19.33 |
| `tests/hello.g`, synchronous NOP, ns | 28,497 / 31,099 / 23,868 | 47,035 / 26,903 / 24,080 |
| `tests/hello.g`, batched NOP, ns | 30 / 39 / 29 | 28 / 35 / 28 |
| `tests/hello` (C), synchronous NOP, ns | 29,741 / 23,362 / 25,097 | 24,713 / 24,856 / 26,971 |
| `tests/hello` (C), batched NOP, ns | 28 / 28 / 29 | 29 / 27 / 39 |

Every boot printed its greeting and timings and exited 0. The 47,035 ns
boot started at a load of 205. Pingpong was faster after in each of the
three back-to-back pairs, too few to claim a speedup. Exits were equal
on both sides: 7 for pingpong, 1,001,013 for hello.g, 1,001,037 for C
hello.

`.text` of the C hello is byte-identical, hello.g 52,512 on both sides,
pingpong.g 58,792 before and 58,780 after; the 178 G binaries together
grew 3,380 bytes (+0.008%).
