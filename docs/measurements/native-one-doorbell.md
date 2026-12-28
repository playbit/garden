# 2026-12-27, a native send shares the doorbell of the receive after it, round trip between two cells

Mac mini with an Apple M4 Pro, 14 logical CPUs, macOS 27.0.1 and 16 KiB
Mac pages. Otherwise the [usual Garden VM](README.md#november-2026-mac-setups),
EL0 without nesting, `incognito=1`, one VM at a time. Other work kept the
Mac at a load of 8 to 17.

A cell built by the native compiler rang three doorbells for each round
trip of `tests.ping`: the send, the pull of the reply and the `WAIT`. Now
all three share one, as they do in a cell built through C
([a G send that rides with its recv's WAIT](g-send-then-recv.md)). Bedrock
can hand the CPU to the peer only behind a doorbell that ends in a `WAIT`.

Before is main at cf17a47b5. Before and after differ in the native compiler
and its runtime. The C build is main's and the change leaves it alone. The three
took turns on one image in 12 rounds, and the order changed each round. Each
figure is a median with its range. No samples were discarded.

| | C | Native before | Native after |
|---|---:|---:|---:|
| `tests.ping`, two cells, a round trip | 3.03 µs (2.95 to 3.26) | 16.43 µs (12.21 to 22.53) | 3.10 µs (3.01 to 3.48) |
| the same, exits of `main` in all | 1,022 | 3,041 (3,027 to 3,053) | 1,023 (1,023 to 1,024) |
| the same, exits of `pong` in all | 1,014 | 3,034 (3,021 to 3,049) | 1,015 |
| `tests.ping_pong`, one cell, a round trip | 23.8 ns (22.0 to 25.2) | 52.5 ns (51.4 to 53.3) | 53.5 ns (52.0 to 57.6) |
| `tests.link_bench`, send and receive of 240 links, one cell | 630 ns (623 to 828) | 5,862 ns (5,700 to 6,269) | 5,944 ns (5,602 to 6,259) |
| `tests.link_bench`, send and receive of 240 numbers, one cell | 189 ns (185 to 198) | 202 ns (197 to 214) | 202 ns (194 to 214) |

A native round trip is 1,000 exits in each cell, down from 3,000. The time
falls by 81% and is within 0.1 µs of the C build. `tests.ping_pong` and
`tests.link_bench` send within one cell, where no doorbell is rung. Their
ranges overlap.

`python3 -B tests/fs-wait.py --measure` ran with the file service and the
client both of the build in question, so each column has its own image. A
close is the mean of the medians of the program's seven blocks.

| `tests.fs_wait_bench` | C | Native before | Native after |
|---|---:|---:|---:|
| Close with no waiter | 1,885 µs (1,837 to 2,097) | 2,001 µs (1,948 to 2,085) | 2,036 µs (1,899 to 2,128) |
| Close beside the other sessions asleep | 1,972 µs (1,906 to 2,152) | 2,099 µs (2,026 to 2,184) | 2,159 µs (2,059 to 2,239) |
| The writer's reply to a woken reader | 39 µs (32 to 68) | 58 µs (46 to 72) | 53 µs (44 to 64) |

These show no difference between the native builds. Within a round a close
with no waiter took 28 µs more in the median, from 111 µs less to 95 µs more. A close is
mostly its write to the disk.

`tests/hello` is C and links none of this. Its binary is the same bytes in
both trees. Six alternating pairs took 1,173 ns (1,169 to 1,195) before and
1,180 ns (1,171 to 1,197) after, and 6 ns batched in all.

What stays apart: a message that carries capabilities, a send with other
work between it and the receive, and a cell with another coroutine ready
to run.
