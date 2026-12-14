# 2026-12-14, G byte transfers, assembly time and protected QUIC throughput

Apple M5 Max, macOS 27.2, 16 KiB host pages. Garden Linux 7.3.3, 4 KiB
pages, four vCPUs, 2 GiB RAM, EL0 cells without nesting. Compared
`016e0c53` (including #267) with this change on the same image. Each
binary ran in a fresh `./run.sh incognito=1` boot. Six pairs per workload,
alternating which build ran first. All transfers completed.

Medians across boots, with the range in parentheses. The first three
rows measure elapsed time for 64 MiB each. The last two include both
endpoints in one cell and count useful payload once.

| Workload | Before | With checked copies |
|---|---:|---:|
| Replicator input, ms | 24.77 (22.55–37.80) | 2.06 (1.91–2.51) |
| File staging, ms | 16.83 (16.36–22.89) | 1.15 (0.92–1.56) |
| QUIC stream write, emit and ACK, ms | 98.85 (90.93–159.59) | 26.69 (25.70–30.91) |
| Protected QUIC, batch 1, MiB/s | 64.50 (57.57–70.76) | 76.73 (62.24–80.85) |
| Protected QUIC, batch 8, MiB/s | 72.44 (63.23–79.02) | 84.28 (57.05–89.42) |

A temporary G cell timed the first three loops with `cpuTicks`. Each boot
used the median of five trials after one warm-up. The source was a 1 MiB
array of byte values cycling modulo 251, with its first four bytes set to
the little-endian frame length 1,048,584.

- Reset `sys.replicator.have` and pass the array to `feed` in 4,000-byte
  pieces and a short tail, 64 times. Stopping eight bytes short isolates
  assembly from frame dispatch. Check the count each time and compare the
  final buffer with the source.
- Call `sys.fs.writeat` 128 times on the same inline stage at offset zero,
  512 KiB per call. Check each count and compare the final bytes. This
  excludes storage and publication.
- Open stream zero with 100,000,000 bytes of credit. Write 2 KiB 32,768
  times, calling `std.quic.streams.next` and `acknowledge` twice per write.
  Check the final acknowledged offset.

The [protected packet benchmark](../../tests/quic/vectors/quic_bench.g)
(`gmake quic-bench`) checks every byte of 8 MiB at each batch depth.
Batch eight improved in five of six pairs. Host load varied enough that
the throughput ranges overlap.

An earlier five pairs under heavy host load also completed. The three
64 MiB medians fell from 160.95 to 2.67, 117.70 to 1.26 and 673.90 to
159.03 ms respectively. Protected throughput was sensitive to that load.
Batch one went from 12.80 (11.00–15.22) to 16.24 (9.85–17.57) MiB/s
and batch eight from 15.99 (10.23–23.96) to 13.59 (9.65–18.69) MiB/s.
The table reports the separate repeat after load fell.
