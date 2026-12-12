# 2026-12-11, blocking select sends, exits and round trips

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages. Garden Linux
7.3.3 with 4 KiB pages, Virtualization.framework, four vCPUs, 2,048 MiB,
EL0 cells, no nesting. The Mac was shared with other builds.

Five passes, booting the workloads below on `b759f212` and then on the
same base with this change each pass, before integrating the gateway's
one-shot receive poll. Each workload had a fresh boot. All runs finished.
Medians with the full range in parentheses.

| Workload | Before | After |
|---|---:|---:|
| Hello, synchronous NOP, ns | 1,476 (1,446–2,015) | 1,502 (1,448–2,222) |
| Hello, batched NOP, ns | 8 (7–8) | 8 (7–56) |
| G ping, ns per round trip | 3,404 (3,326–3,613) | 3,326 (3,250–4,371) |
| C ping, standing, ns per round trip | 31,184 (14,889–31,796) | 23,778 (14,911–26,075) |
| C ping, batched, ns per round trip | 3,101 (3,030–3,960) | 3,059 (3,005–3,294) |
| C ping, counted, ns per round trip | 30,014 (15,185–131,930) | 25,346 (15,260–48,258) |
| AP sender, exits per run | 17,770 (11,826–21,256) | 63 (63–63) |
| AP fragment 17, µs | 30,387 (30,263–32,020) | 30,729 (30,308–31,079) |

Hello runs one million NOPs each way. Ping runs 1,000 round trips
per mode. The timings overlap. The clear difference is how often the
sender enters the supervisor while it waits for the receiver.

```sh
./run.sh _build/tests/hello.bin
./run.sh _build/tests/ping.g.bin
./run.sh _build/tests/ping.bin _build/tests/pong.bin
```

For the AP measurement a temporary driver called each version of
`sys.ap.sendpart`, both compiled with the changed compiler. As in
[`tests.select_send`](../../src/tests/select_send.g), a parent filled
a 16-slot Channel with 16 copies of `"first"` after spawning the child.
It read the clock, sent a start signal on a separate depth-one Channel
and timed the return from sending `"last"`. All fragments shared one
two-second deadline. The child slept 30 ms after the signal, checked
each fragment and answered 17. Exits are the supervisor's count for
the parent over its whole run, including startup and the answer.
