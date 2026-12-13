# 2026-12-12, Arm AES, QUIC and AP Channels

Compare merged main `45b9f3cd` with the same checkout using Arm AES for
block encryption. Both builds expand keys in G and use the same G GHASH.
The [usual M5 Max VM](README.md#the-usual-machine) and both M4 Pro minis
used Linux 7.3.3, 4 KiB guest and 16 KiB host pages, EL0, four vCPUs,
2 GiB and no nesting. The minis ran macOS 27.0.1 and 27.2. The machines
were shared. Medians with ranges across three boots or boot pairs per
build. The initial batches below ran separately. Timers exclude admission.

## Alternating builds

To check for drift, repeat each comparison in the order main, Arm AES,
three times. Swap the compiled guests (including the provider) on the
same VM image. Time one boot per cipher trial, one pair per link trial,
and one fresh connection per echo. Prefer this comparison for attribution.

| Workload | Before | Arm AES |
|---|---:|---:|
| Mini 1 AP pair, µs | 5,258 (5,257–5,290) | 46.5 (45.6–50.8) |
| Mini 1 QUIC pair, µs | 1,152 (1,151–1,168) | 13.8 (13.8–14.4) |
| Mini 1 counter mode, µs | 2,590 (2,590–2,605) | 2.05 (2.01–2.11) |
| Mini 1 GHASH, µs | 20.2 (20.0–20.5) | 20.4 (20.2–21.7) |
| Mini 1 local Channel, MiB/s | 596 (595–598) | 590 (585–601) |
| Mini 2 AP pair, µs | 6,380 (6,188–6,616) | 51.5 (50.9–51.6) |
| Mini 2 QUIC pair, µs | 1,381 (1,356–1,499) | 15.5 (15.5–16.5) |
| Two minis, mean RTT, ms | 14.173 (14.150–14.987) | 8.043 (8.042–8.461) |
| Two minis, MiB/s | 0.114 (0.102–0.121) | 0.388 (0.380–0.405) |
| M5 Max, mean RTT, ms | 6.901 (6.639–8.227) | 6.072 (4.446–6.808) |
| M5 Max, MiB/s | 0.171 (0.163–0.172) | 0.614 (0.506–0.633) |
| M5 Max, QUIC echo, MiB/s | 0.148 (0.088–0.349) | 1.682 (0.831–4.748) |

The third unaccelerated echo completed at 92,590 bytes/s, failing the
128 KiB/s budget. It is included. The M5 Max echo varied substantially
between sessions. Each accelerated echo beat the adjacent baseline.

## Initial cipher costs

After `gmake`, run `./run.sh incognito=1 _build/tests/network_bench.g.bin`.
The [fixture](../../tests/fixtures/ap-store/network_bench.g) prints total
microseconds. Divide by the printed count. Each pair seals and opens
with the same expanded key, varying the packet number between pairs.
The counter and hash rows time one operation. These are wall times in
one cell. The control sends 4,096 checked 4,000-byte messages between
two cells with a depth-four buffer and a final reply.

| Mini 1 | Before | Arm AES |
|---|---:|---:|
| AP seal + open, 4,000 bytes, µs | 5,257 (5,255–5,273) | 45.9 (45.8–46.1) |
| QUIC seal + open, 1,200 bytes, µs | 1,153 (1,152–1,179) | 13.8 (13.7–13.9) |
| AP counter mode, 4,000 bytes, µs | 2,586 (2,585–2,593) | 1.97 (1.91–1.97) |
| GHASH, 4,000 bytes, µs | 20.6 (20.1–20.8) | 20.5 (20.4–20.5) |
| Local Channel, MiB/s | 593 (593–594) | 592 (591–593) |

On mini 2 the AP pair went from 5,977 (5,881–6,018) to 49.0 (48.7–49.5)
µs, and the QUIC pair from 1,295 (1,287–1,308) to 14.5 (14.5–14.8) µs.
Two GHASH passes now account for nearly the entire AP pair. Actual AP
messages also pay for derivation and key expansion.

## Initial end to end

The [link workload](ap-link.md) uses 100 sequential eight-byte round trips
and 64 × 4,000 useful bytes through the receiver's final confirmation.
Use the [link fixture](../../ap/guest.md#channels-between-instances).
The two-mini run used the [same topology and tools](ap-link-baseline.md),
Go AP `5ece083` on mini 1, both Ethernet ports down, `route -n get`
reporting bridge0 both ways and bridge counters advancing. A fresh attempt
at direct access from mini 2's VZ NAT to mini 1's link-local address
failed enrollment. The measured path used the UDP forwarder on mini 2.
The M5 Max ran both VMs with the fixture's forwarding socket on Ping.
Only the timed portion and subsequent progress were required for this
comparison. One M5 baseline pair finished timing but could not boot the
third guest during a runner rebuild.

| Workload | Before | Arm AES |
|---|---:|---:|
| Two minis, mean RTT, ms | 15.067 (11.717–15.164) | 8.541 (8.480–8.937) |
| Two minis, MiB/s | 0.123 (0.120–0.124) | 0.354 (0.329–0.380) |
| M5 Max, mean RTT, ms | 6.708 (6.484–6.989) | 4.604 (4.170–4.865) |
| M5 Max, MiB/s | 0.140 (0.136–0.146) | 0.851 (0.719–0.852) |
| M5 Max, QUIC echo, MiB/s | 0.656 (0.629–0.679) | 5.414 (5.315–5.548) |

`gmake quic-echo QUIC_CASE=bulk` times 256 KiB from first write to
echoed FIN. Read the caller's line in the reported guest console.
CONNECT alone took 146–345 ms before and 123–274 ms after. The native
peer caps its stream receive window at 4 KiB.

## Controls

The [native controls](ap-link-baseline.md#reference-programs) on the
same bridge gave 7,809 (7,808–7,813) MiB/s TCP with 128 KiB writes,
1,489 (1,482–1,496) with 4,000-byte writes, and 84.3 (84.0–86.3)
for continuous quic-go v0.65.0. With iperf3 `-u -b 800M -l 1200 -O 1 -t 4`
all three runs delivered 95.37 MiB/s with zero reported loss. This is
the offered load. A temporary G cell with the provider's UDP grant
sent 20 warmup echoes to a Python socket on the M5 host. Then 200
sequential 1,200-byte echoes averaged 158 (77–163) µs. Checking each
byte and sequence of 1,024 groups of eight gave 30.9 (27.5–31.2) MiB/s.

Native split messages through the logging fixture reached 2.78
(2.74–2.81) MiB/s at depth one and 6.96 (4.60–7.55) at four. With
the extra hop those figures were 1.91 (1.89–2.19) and 4.73 (4.51–7.46).
The fixture normally reads each complete frame and writes its hex to
disk. In a temporary build passing no input observer to the same Go
server, two native clients sent 2,048 checked records after 128 warmup
records, collecting one reply per record after each group. Without
the forwarder, depth one gave 7.99 (6.45–9.08) MiB/s and four gave
19.97 (19.59–20.45). At four the sender used 513–520 ms CPU in the
transfer. The relay harness's children used 1.30–1.31 CPU seconds
including setup and warmup, with peak RSS 24–25 MiB. The preceding
200 small requests had median p50/p95/p99 of 950/1,151/1,334 µs.

At depth eight two of three runs completed at 23.83 and 25.82 MiB/s.
The other and all three at 16 encountered Unavailable or a stream reset.
An exploratory depth 32 also failed. The [eight-frame queue](../../ap/protocol.md#messages-and-streaming-fan-out)
limits bursts of two frames per record. These runs establish neither
a lossless rate at eight nor a hard upper bound for QUIC.

With Arm AES in both guests, a temporary caller drove the confirmed
membership directly over the forwarded bridge. After eight warmup
messages it sent 128 verified 4,000-byte envelopes with a 40-byte reply
per group. One at a time gave 0.400 (0.369–0.413) MiB/s, four at a
time 1.28 (1.23–1.41). This excludes the link workers, record split,
lease and replay. A single outstanding record still costs a round trip.
