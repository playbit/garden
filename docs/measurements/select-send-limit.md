# 2026-12-12, select at the pending limit, NOPs and Channel round trips

The [M5 Max Garden VM](README.md#november-2026-mac-setups) with EL0 cells,
no nesting. Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages,
Garden Linux 7.3.3 with 4 KiB pages, four vCPUs, 2,048 MiB.

Five alternating pairs on the same Mac. Each pass booted each workload
on `b9613608` and then on that revision with the shared ROOM retry,
before merging A4. All boots completed. Medians and full ranges in ns.
The ranges overlap.

| Workload | Before | After |
|---|---:|---:|
| Hello, synchronous NOP | 1,128 (1,116–1,141) | 1,130 (1,127–1,133) |
| Hello, batched NOP | 5 (5–5) | 5 (5–6) |
| G ping, round trip | 2,792 (2,639–2,892) | 2,783 (2,708–2,911) |
| C ping, standing round trip | 19,794 (19,200–22,833) | 19,374 (18,641–20,311) |
| C ping, batched round trip | 2,481 (2,415–2,573) | 2,431 (2,391–2,462) |
| C ping, counted round trip | 20,151 (19,718–21,445) | 19,251 (18,963–20,818) |

Hello runs one million NOPs per mode and each ping runs 1,000 round trips
per mode. These measure the common paths. The [original comparison](select-send.md)
also measures the AP sender waiting for room.

```sh
./run.sh _build/tests/hello.bin
./run.sh _build/tests/ping.g.bin
./run.sh _build/tests/ping.bin _build/tests/pong.bin
```
