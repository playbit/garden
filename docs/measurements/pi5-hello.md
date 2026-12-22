# 2026-12-21, native Raspberry Pi 5 boot, NOP latency

One measured boot on a Raspberry Pi 5 Model B Rev 1.0 with 8 GiB RAM,
four cores online, Linux 7.3.10-garden-pi5 and 4 KiB pages. Bedrock ran
as PID 1 and the cell ran at EL0 on hardware, with no VM or nesting.
The image used Garden at `9afda81a9` with the
[`pi5-hello` build](../running.md#raspberry-pi-5), a 256 MiB RAM store
and Ethernet console. The wait for the receiving Mac preceded the test.

| C hello workload | Elapsed | Mean |
|---|---:|---:|
| 1,000,000 synchronous NOPs | 2,979 ms | 2,979 ns per round trip |
| 1,000,000 batched NOPs, 1,000 per doorbell | 21 ms | 21 ns per operation |

The 54 MHz counter and Bedrock's CLOCK agreed to the printed millisecond
for both workloads. The cell exited 0 after 3,002 ms. An earlier attempt
produced no console data. With one complete sample there is no estimate of
run-to-run variation.
