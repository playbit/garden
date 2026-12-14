# 2026-12-13, QUIC pacing and where the time goes

M13 and Machines steps 2–3. [GHASH](quic-ghash.md) in both builds.
M5 Max on macOS 27.2, 16 KiB host pages, VZ NAT, four vCPUs, 2 GiB,
Garden Linux 7.3.3 with 4 KiB pages, EL0 without nesting. Shared machine.
No change to a budget, grant, ABI, peer, stream buffer or congestion limit.

## Change one clock

Repeat the [upload, mixed and stream cases](quic-upload.md) in that order,
fixed then adaptive, three pairs. Medians (range), 18 successful boots,
no timeouts. Count each byte once. The 32 MiB uploads exclude handshake
and checked warmup and include the Go receiver's final receipt and EOF.
The 4 MiB echo waits for the bytes themselves.

| Case | 100 µs per packet | Window per smoothed RTT |
|---|---:|---:|
| Upload MiB/s | 9.69 (9.69–9.76) | 24.21 (23.86–36.19) |
| Last write through drain, µs | 1,007 (930–1,064) | 302 (150–315) |
| Extra write attempts | 28,628 (28,514–51,358) | 0 (0–0) |
| Mixed MiB/s | 9.62 (9.62–9.62) | 20.28 (18.88–32.83) |
| Echo MiB/s | 7.53 (7.53–7.57) | 11.62 (10.54–16.63) |
| Idle probe p50/p95/p99, µs | 239/336/395 | 225/318/374 |
| Loaded probe p50/p95/p99, µs | 295/439/513 | 251/339/405 |
| Loaded p99 range, µs | 345–589 | 231–503 |

Each percentile is the median of three per-boot percentiles of 512 probes.
A second stream echoes one byte after each 64 KiB of writes. Production
pauses for the probe. Both variants ran faster in the last pair of probe
tests. The loaded tails overlap. The clear result is the removal of the
9.766 MiB/s ceiling at 1,024 stream bytes every 100 µs. After the first
sample a window of 20 datagrams and a 1 ms RTT now give a 50 µs interval.
A late wake still earns at most ten packets. The byte window can stop
the burst sooner.

## One instrumented upload per variant

An experimental image read Linux wait4 usage at exit and counted socket
calls, drain turns and timers in Bedrock. Charge whole process user plus
system time, including warmup and setup, to 32 useful MiB. This excludes
Bedrock's own thread, VZ, the host peer and work charged elsewhere.

| Counter | Scalar, fixed | PMULL, fixed | PMULL, adaptive |
|---|---:|---:|---:|
| Provider ms/MiB | 27.62 | 22.14 | 8.42 |
| Caller ms/MiB | 6.59 | 6.69 | 1.57 |
| Provider exits | 575,472 | 571,947 | 191,118 |
| sendto calls | 33,824 | 33,809 | 34,227 |
| Receive turns | 16,750 | 16,832 | 15,795 |
| Received packets | 17,058 | 17,028 | 17,010 |
| recvfrom calls | 33,808 | 33,860 | 32,805 |
| Timer expirations | 32,371 | 28,728 | 15 |
| Sum of late time, ms | 499.85 | 429.36 | 0.36 |

Fixed to adaptive with PMULL, caller exits fell from 302,657 to 49,457.
Send calls under the lock took 113.57 and 98.41 ms total, receive drains
15.04 and 15.51 ms. Worst timer lateness was 123 and 53 µs. These times
overlap other work. An exit, an epoll turn and a physical CPU wake are
different events. Provider peak RSS was 12,980 KiB on adaptive upload
and small-window bulk, 13,144 KiB with four connections. The instrumented
uploads with PMULL ran at 9.77 and 34.24 MiB/s. The latter sits near the
high end of the uninstrumented range. Do not extrapolate one CPU sample.

Adding transport counters gave 30.67 MiB/s. Across the connection there
were 34,276 send attempts in 18,728 productive flushes (1.83 per flush),
988 ACK-only, 267 local drops and 260 packets declared lost. The latter
two counts need not identify the same packets. Of 17,931 write attempts
1,419 were refused. In 37,433 turns the application had no queued work
28,011 times, congestion limited 5,372 and pacing 4,045, using ordered
stop conditions on stream zero. Neither stream nor connection credit nor recovery storage
blocked upload. Peak normal slot use was 32 of 96. Of 31,973 timer arms
1,408 were already due. Echo hit stream credit 2,127 times. This is a
different run with different drop and retry behaviour.

## Competing paths

* **Same socket, one message for up to three packets.** An experimental
  image used sendmmsg after verification and recvmmsg for up to eight
  packets. It reserved error slots before sending, retried an unsent
  suffix individually and checked source and truncation per packet.
  One packet took the old send path. No positive partial batch observed.
  Alternating three pairs with the same Bedrock counters, median upload
  send calls fell from 34,299 to 17,711 and receive calls from 31,406 to
  14,106. Time in send calls fell from 109 to 102 ms. Upload went from
  28.08 (22.09–32.75) to 23.46 (21.74–35.08) MiB/s, mixed 25.77 to
  27.57, echo 11.73 to 10.90, loaded p99 308 to 336 µs. All 18 completed.
  Extra packing, queue reservations and a new privileged parser bought
  no clear speedup. Neither experimental image ships. Image hello sync
  and batch were 1,072/5 ns for counters and 1,108/5 ns for batching.
* **Move the producer into the provider.** With the adaptive clock and
  scalar GHASH the [in-cell experiment](quic-upload.md) reached 26.40
  MiB/s against 30.25 for the shared provider. With PMULL and a ready
  input check between productive bursts, three checked uploads reached
  63.19 (61.20–64.13) MiB/s with 265–318 blocking receives and 170–181
  local refusals per 33,510–33,544 sends. The loop and crypto changed
  together. The result is an opportunity estimate. A general caller here
  would share packet keys, UDP authority, failure domain and clock with
  the transport. It could stall other connections. Keep the provider.
* **Remove QUIC.** The guest device sent sequences to a Python socket on
  the host. After 20 warmup echoes, 200 sequential 1,200-byte echoes
  averaged 101 µs (median of three means). Eight at once reached 72.40
  (72.36–73.40) MiB/s. With one checked eight-byte reply for a whole
  group, 1,024 groups of eight reached 50 and 117 MiB/s at 512 and
  1,200 bytes. Groups of 32 reached 112, 274 and 329 MiB/s at 512, 1,200
  and 1,452 bytes. Two of three initial 15 s runs during compilation
  timed out. All three quiet 40 s runs finished. This is short, grouped
  guest-to-host traffic. The receiver checked sequence and body. It
  establishes headroom on this path without a new kernel interface.

Linux INET and virtio-net through VZ NAT stay responsible for socket
ownership, checksums, routes, MTU, fragmentation and errors. The provider
keeps its existing resolver, route and absolute timer grants. No evidence
here establishes negotiated segmentation or a dedicated queue. A raw IP
path would need a privileged port and address arbiter, fairness, error
demultiplexing and teardown alongside DHCP. This change adds no kernel
code. Revisit offloads if a native guest socket control and matched Garden
traffic both stall at the same datagram rate.

## Next boundary to test

Keep the isolated provider shared across services. Move one bounded batch
of immutable **stream** data per producer notification. The dotted edge
below is a proposal. All other edges remain in the measured path.

```mermaid
flowchart LR
    C[Caller] -->|Write up to 2048 and wait for status| P[Provider]
    C -.->|Proposed sealed spans and one doorbell| P
    P -->|Copy unsent data| S[8 KiB stream ring]
    S -->|Up to 1024 bytes| W[Recovery work]
    W -->|Seal fresh packet number| D[UDP grant]
    D -->|One sendto| K[Linux and VZ NAT]
    K -->|Receive or timer event| P
    P -->|ACK retires work| W
```

A full 8 KiB write window takes four synchronous exchanges today. Aim for
one submission and one cumulative release when the producer needs space,
with one device notification per ready batch and no timer before the real
deadline. At 100 MiB/s those 8 KiB last 78 µs. Release unsent quota at
packetization as today, keep immutable recovery references until ACK or
teardown and bound the latter separately. Never let an app mutate a range
on retransmission, retain a revoked key or turn a local write into a wait
for a network ACK. Reject the design if sealing, cancellation, small
writes or contention cost more than the exchanges saved.
