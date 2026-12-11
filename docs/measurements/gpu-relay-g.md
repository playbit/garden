# 2026-12-11, the GPU relay in G

An Apple M5 Max (Mac17,7) ran macOS 27.2 with 16 KiB pages. Garden ran Linux
7.3.3 with 4 KiB pages, four vCPUs, 2 GiB and EL0 cells without nesting.
The headless tests used an incognito disk and Dawn chromium/7895 on Metal.

## GPU transfers

Three pairs of boots ran the same `tests.wgpubench` binary, init, image and
host runner. Only the executable selected by `gpu=0` changed. The C relay
was built from `5f01ff07`. The order was C/G, G/C, C/G. A separate windowed
VM was idle waiting for its screen during this series.

| Measurement | C relay, median (range) | G relay, median (range) |
|---|---:|---:|
| Empty submit to work done, back to back, µs | 32.7 (32.0–33.8) | 35.9 (34.5–36.1) |
| Same round trip, with 200 µs between submits, µs | 60.9 (59.8–61.1) | 63.1 (61.6–65.8) |
| From a client frame entering the host ring to the next reply for that stream, µs | 41.4 (40.6–41.7) | 44.1 (43.3–44.8) |
| 16 MiB write, MiB/s | 4,784 (1,907–4,971) | 3,676 (1,676–3,772) |
| 16 MiB mapped readback, MiB/s | 6,228 (3,148–6,333) | 4,120 (2,556–4,229) |

The first two rows summarize three boot means of 1,000 round trips each.
The relay reports one mean per boot across the whole workload. Transfer
rows include all three passes in each boot, including first use. Every
readback matched the bytes written. Both relays spin up to 50 µs before
sleeping on an idle ring. No budget changed.

## tests/hello

One boot before the port and one after each timed one million synchronous
NOPs and one million batched NOPs. The synchronous round trip was 1,194 ns
before and 1,208 ns after. A batched NOP took 6 ns in both. Hello runs
alone, so this check measures the supervisor doorbell independently of GPU
traffic.
