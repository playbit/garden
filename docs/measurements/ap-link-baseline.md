# 2026-12-12, AP Channel, Thunderbolt and native baselines

Two M4 Pro Mac minis (Mac16,11) ran macOS 27.0.1 and 27.2 respectively.
Ping and the Go AP fixture (garden-ap `5ece083`) ran on the first,
Pong on the second. Both used the [usual Garden VM](README.md#the-usual-machine)
with EL0 cells and 16 KiB Mac pages. Both Ethernet ports were inactive.
The hosts used Thunderbolt Bridge, verified by socket addresses, routes
and bridge counters. SSH carried setup and console output. The relay
ran locally and no data traversed the internet.

The VMs used VZ NAT. Pong could not enroll directly at the other
host's link-local address. A temporary UDP forwarder on Pong's Mac
accepted guest traffic at a host address and sent it over the bridge.
The native AP control includes runs with and without this hop.

## Reference programs

Useful MiB/s, median and range of three runs. The loopback column
uses the usual M5 Max, with both native processes on that Mac.

| Workload | Thunderbolt | Loopback |
|---|---:|---:|
| iperf3 TCP, 128 KiB writes | 7,772 (7,746–7,788) | 2,629 (2,480–2,765) |
| iperf3 TCP, 4,000-byte writes | 1,410 (1,401–1,415) | 613 (547–912) |
| quic-go stream, one final reply | 85.7 (84.8–86.1) | 60.6 (58.0–62.7) |
| quic-go stream, reply per record | 8.86 (7.43–10.14) | 38.8 (28.7–40.9) |
| Native AP, two parts, one record at a time | 2.09 (2.08–2.36) | 7.60 (5.69–8.39) |
| Native AP, two parts, four at a time | 4.86 (4.79–4.90) | 12.1 (8.8–14.3) |
| Native AP plus forwarder, one at a time | 1.60 (1.54–1.86) | — |
| Native AP plus forwarder, four at a time | 4.23 (3.50–4.30) | — |

iperf3 3.22.1 used one stream, receiver rate, `-O 1 -t 4 -J` and
`-l 131072` or `-l 4000`. A temporary Go driver used one bidirectional
quic-go v0.65.0 stream, 4,000-byte writes and full reads with byte
checks. The streaming case sent 16,384 records (62.5 MiB) before one
40-byte reply. The other cases timed 64 records, each acknowledged.
Admission and warmup were outside the timers.

The AP cases used two native garden-ap clients with directed sealed
messages sized like the link's Prefix and Tail (104 and 3,984 bytes)
and a 40-byte reply per record. Ping sent one or four complete records
before collecting the replies. This models frame sizes and waiting,
omitting the link cells, leases and replay protocol. For 100 sequential
eight-byte requests with 40-byte replies, the median mean round trip
was 0.404 ms (0.249–0.506) over direct QUIC and 1.154 ms (1.121–1.366)
through the AP and forwarder.

## Garden

The [Ping workload](ap-link.md) checks 100 sequential eight-byte
round trips and 64 records of 4,000 bytes. Three fresh boot pairs
per row. The mini runs stopped after ordered progress beyond the
timers. The [separate acceptance runs](ap-link.md#two-macs-over-wi-fi)
also exercise interruptions.

| Build | Mean round trip, median (range) | Useful MiB/s, median (range) |
|---|---:|---:|
| `f5915f41` | 14.120 ms (13.724–14.263) | 0.112 (0.112–0.117) |
| Same, temporary 1 ms polling cap | 12.878 ms (12.726–13.224) | 0.193 (0.189–0.199) |
| With queue and restart fixes, original 32 ms cap | 14.024 ms (13.683–14.471) | 0.121 (0.111–0.122) |

The polling cap experiment changes how often an idle membership checks
for network input. A zero wait failed before timing, with the lease
expiring. Neither experiment shipped. The two unmodified polling
series overlap and were run in separate batches.

Inside each mini's VM, a temporary G test sent 4,096 messages of 4,000
bytes over one depth-four local Channel between two cells. The receiver
checked length and sequence and returned one final count. Across three
boots each, this gave 597 MiB/s (593–598) and 553 MiB/s (552–554).

The same test timed the guest ciphers with expanded keys and distinct
sequence numbers. Times in ms per operation, medians and ranges of
three boot means. Seal plus open runs both operations in one cell.

| Operation | Mini 1 | Mini 2 |
|---|---:|---:|
| AP AES-256-GCM, 64 seal/open pairs × 4,000 bytes | 5.26 (5.26–5.27) | 5.87 (5.84–5.90) |
| QUIC AES-128-GCM, 256 pairs × 1,200 bytes | 1.16 (1.15–1.19) | 1.29 (1.28–1.29) |
| AP counter-mode encryption, 128 × 4,000 bytes | 2.59 (2.59–2.61) | 2.90 (2.88–2.91) |
| GHASH alone, 128 × 4,000 bytes | 0.020 (0.020–0.023) | 0.022 (0.022–0.023) |

As a separate check, `gmake quic-echo QUIC_CASE=bulk` on the M5 Max
echoed 256 KiB between a guest and a native peer at 256,680 and
360,352 bytes/s. The first two boots failed at CONNECT with Lost.
This exercises guest QUIC without AP framing.

## Where the time goes

At 100 MiB/s a new 4,000-byte record must arrive every 38 µs.
At `f5915f41` one record took 34 ms on average in the median run.
Each direction has [one credit](../concurrency.md#across-two-instances).
The sender waits for remote delivery and Taken. The AP loop can also
wait for a relay receipt between parts and backs off when idle.
The native results show how strongly the rate depends on how many
records can be in flight.

Both encryption layers call the same [software AES](../../src/std/quic/crypto.g).
It computes each substitution with field arithmetic. The guest spends
milliseconds on the AP cipher alone, before packet protection, I/O and
queuing. These isolated timings identify costs, but cannot be added to
reconstruct a round trip because the two hosts can overlap work.
