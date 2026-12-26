# 2026-12-25, a virtual clock behind `sim=`, one NOP on the ordinary path

[Deterministic simulation](../sim.md) puts a test of one flag on Bedrock's
clock, its sleeps and wakes and a cell's return from a call. This is
`tests/hello` on a boot without the word, before and after.

[The usual machine](README.md#november-2026-mac-setups), Garden VM, EL0 cells,
no nesting: Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB Mac pages, Linux 7.3.3
with 4 KiB pages, four vCPUs and 2,048 MiB. Load average 2.1. Before is
`3ef36c13c`, after is `5a93ea3dd`. Both ran the same `hello.bin`, a million
operations each way, with a disposable store. Eight pairs in one sitting, the
order turned each time, none left out.

| ns per operation | Before, median (range) | After, median (range) |
|---|---:|---:|
| Synchronous | 1,045 (1,025 to 1,084) | 1,032 (1,023 to 1,048) |
| Batched, 1,000 a doorbell | 5 (5 to 5) | 5 (5 to 5) |

The ranges overlap. The flag shows no cost here. [On a Pi 5](sim-clock-pi5.md) a
synchronous call is 2 % slower.
