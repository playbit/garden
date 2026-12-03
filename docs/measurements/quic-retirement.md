# 2026-12-03, M13 guest QUIC retirement, verified echo and peak RSS

Garden `d13b7e5313d177cb924748f7321269ef9174cfe0` includes the account
vault from main at `8e7e98d`. The development build and bundled release SDK
produced the same 239,620-byte `quicprovider.g.bin`, SHA-256
`db8374e94404704549975d923590033f0f75753dfda37f3a214aac326679caa6`.
The packaged starter root was
`adde652fb3c05cddf039312af0bc357f375cf0e86eb3b3a18f35a8bb7f5e30ae`.

The shared M5 Max (Mac17,7) ran macOS 27.2 (26B123) with 16 KiB host
pages. Garden Linux 7.3.3 ran with 4 KiB guest pages, four VZ vCPUs,
2 GiB of RAM, EL0 cells and no nesting. The independent peer was
quic-go v0.65.0 over VZ NAT. Each row is one boot. Throughput counts
verified echo bytes once, from the first WRITE through the peer's FIN.

| Workload | Verified bytes | Elapsed (ns) | KiB/s | Provider VmHWM (KiB) | wait4 peak (KiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| 256 KiB echo, stock supervisor | 262,144 | 481,928,750 | 531.2 | — | — |
| 256 KiB echo, measurement supervisor | 262,144 | 524,009,958 | 488.5 | 1,844 | 17,156 |
| Four concurrent connections, measurement supervisor | 4 | — | — | 3,292 | 17,156 |

Both memory runs used the shipping provider and a measurement supervisor
that read cell 0's Linux high-water mark before termination, then collected
lifetime peak RSS at reap. The cutover floors and ceilings are 128 KiB/s
for bulk echo and 65,536 KiB peak RSS per provider on both workloads.
[Budgets and prior measurements](quic-native.md) · [Candidate acceptance and remaining qualification](https://github.com/playbit/garden/pull/40)
