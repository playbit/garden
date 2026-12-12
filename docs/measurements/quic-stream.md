# 2026-12-12, QUIC STREAM frames and receive credit

Use the [Arm AES build](network-aes.md) at `ae50f44e` as the control.
Same shared M5 Max, Linux 7.3.3, 4 KiB guest and 16 KiB host pages,
EL0, four vCPUs, 2 GiB, no nesting. The Go peer ran on the Mac via
VZ NAT. For each variant save the provider after `gmake`, then run
`gmake quic-echo QUIC_CASE=stream QUIC_PROVIDER=path/to/provider.bin`
with the new test harness. Read CONNECT and echoed bytes/s in the
reported guest log. A warmup boot exercised the new case before timing
fresh connections. Each value below is the median and range of three
boots, cycling through the rows in order.

The caller checks all 4 MiB, counting each byte once from first write
through echoed FIN. The Go peer allows 256 KiB per stream and 512 KiB
per connection. The 256 KiB bulk case retains its small windows and
128 KiB/s budget.

| Provider | CONNECT, ms | Useful MiB/s |
|---|---:|---:|
| Arm AES | 5.526 (5.055–203.949) | 5.446 (1.853–5.505) |
| STREAM payload 924 → 1,024 only | 5.054 (4.746–5.883) | 5.255 (5.217–5.280) |
| Batch credit only | 4.932 (4.852–4.965) | 7.017 (5.437–7.037) |
| Both | 5.036 (4.892–61.389) | 7.564 (5.681–7.569) |

Most of the gain comes from sending fewer MAX_DATA and MAX_STREAM_DATA
packets. The frame size alone gave no consistent gain. With batching,
two frames can carry a full write. In an earlier three-way run under
heavier load the respective medians for control, size alone and both
were 3.342, 2.973 and 5.126 MiB/s. That combined provider also recognized
an unused read interrupt. CONNECT ranged from 1.58 to 4.28 seconds.

A separate diagnostic image collected user plus system CPU and lifetime
peak RSS with wait4 [as in the cutover](quic-native.md#peak-resident-memory).
One stream run each gave 507 vs 398 ms summed across the guest tasks
including setup, excluding Bedrock and the host. Provider exits fell
from 73,467 to 54,307. Across bulk, stream and four concurrent connections
the largest task peak was 12,936 vs 12,940 KiB, below the 65,536 KiB
budget. The recovery array adds 88 bytes per aligned slot, 128 slots
on each of four connections, or 44 KiB total.

At one paced packet per 100 µs after the initial burst, 1,024 payload
bytes per packet would allow 9.77 MiB/s before control traffic and
retransmission. An exploratory RTT-based pacing interval gave 5.93
MiB/s vs 6.13 with fixed pacing in a separate three-boot cycle. Keep
the existing pacer and congestion controller.

The [same short link test and route](network-aes.md#initial-end-to-end)
gave 0.376 (0.361–0.471) vs 0.412 (0.395–0.424) MiB/s between minis.
On the shared M5 Max it gave 0.448 (0.278–0.740) vs 0.222
(0.216–0.706). Median mean RTT between minis changed from 8.211
(6.311–8.460) to 7.499 (7.146–8.190) ms. Locally it changed from
7.747 (4.654–9.265) to 17.099 (4.651–18.733) ms.
Three alternating pairs each, with a third event-driven
variant in each cycle. The old membership loop still polls. The local
link regression warrants a separate comparison with polling removed.
