# 2026-12-13, GHASH, protected packets and stream echo

M13 and Machines steps 2–3. Same [M5 Max setup and workloads](quic-upload.md).
Three alternating boots per build and workload on a shared host, control
`6248900d` first. Medians (ranges). No incomplete transfers or budget change.

| Workload | Scalar | Arm PMULL |
|---|---:|---:|
| GHASH, 4,000 B, µs | 30.12 (28.96–34.63) | 2.30 (2.27–2.75) |
| AP seal and open, 4,000 B, µs | 73.92 (62.39–76.19) | 10.75 (9.70–10.80) |
| QUIC seal and open, 1,200 B, µs | 22.06 (21.64–23.52) | 3.65 (3.63–3.71) |
| Both endpoints, batch 1, MiB/s | 18.42 (17.60–19.05) | 70.05 (67.71–70.76) |
| Both endpoints, batch 8, MiB/s | 18.65 (18.56–19.11) | 75.28 (74.26–80.10) |
| Native peer, 4 MiB echo, MiB/s | 7.51 (7.41–7.60) | 7.59 (7.55–7.60) |

After `gmake`, run `./run.sh incognito=1 _build/tests/network_bench.g.bin`,
`gmake quic-bench` and `gmake quic-echo QUIC_CASE=stream`. Divide the
microsecond totals by 128, 64 and 256 respectively. These loops reuse
expanded keys. The memory device runs the full packet opener including
all four possible authenticated header lengths on one thread. Time per
MiB in that two-endpoint loop fell from 53.6 to 13.3 ms at batch eight.
This is elapsed execution time. The echo ranges overlap with the original
fixed pacer still in place.

The provider binary grew from 302,996 to 303,012 bytes. No additional
queue, key schedule or persistent field. Both target ISA masks already
require PMULL. The compiled multiplier uses three carryless products,
fixed shifts and XORs, bit reversals and a fixed-address output store.
The new code runs in the calling cell.
