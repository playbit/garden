# 2026-12-13, sustained Channels through the AP

M13 and Machines steps 2–3. Run [the two-Garden test](../../ap/guest.md#channels-between-instances)
with `--sustained`. Keep the 64-record acceptance and `--benchmark` for 512.
All rates count only the 4,000 bytes Pong checked per record. Ping's clock
excludes setup and warmup, then measures through the final reply. Each
p50/p95/p99 is the median of three nearest ranks over 100 sequential
small exchanges **before** bulk. Rates are medians (min–max) of three
fresh pairs. No budget or authority changes.

M5 Max, macOS 27.2, 16 KiB host pages. Each Garden ran Linux 7.3.3
with 4 KiB pages, four vCPUs, 2 GiB, EL0 without nesting and VZ NAT.
Real Go relay from Garden AP 5ece0831, disposable accounts, observer
and Python UDP forwarder on the near leg unless specified. The forwarder
lets the same test cut one or both directions. SSH carried no test traffic.

## Reproduce on main

With a36eef18 and just this measurement change, all nine pairs finished.
Run one mode at a time. The 64-record mode continues with the failure
tests after the timed section.

| Records | MiB/s | Mean RTT, µs | p50/p95/p99, µs |
|---|---:|---:|---:|
| 64 | 4.81 (4.81–5.30) | 1,195 | 1,102/1,536/1,804 |
| 512 | 3.69 (3.22–4.19) | 1,154 | 1,110/1,540/1,653 |
| 8,192 | 3.90 (3.61–4.04) | 1,066 | 1,040/1,304/1,479 |

The host was shared. The scalar control below ran faster in a separate
session. Use only comparisons within an alternating series.

## Separate the changes

Repeated the following three configurations in order, three times,
8,192 records per pair. All nine finished. The first used the
[upload control](quic-upload.md) at f03ac436, the second the
[GHASH patch](https://github.com/playbit/garden/pull/246) in the AP
client and provider, the third also the
[adaptive clock](https://github.com/playbit/garden/pull/248).
These are measurements of those branches. This benchmark changes
neither transport nor AP code.

| Configuration | MiB/s | Mean RTT, µs | p50/p95/p99, µs |
|---|---:|---:|---:|
| Scalar, fixed | 5.90 (5.28–5.94) | 1,568 | 1,523/1,862/1,932 |
| PMULL, fixed | 5.90 (5.75–5.94) | 1,508 | 1,470/1,777/1,946 |
| PMULL, adaptive | 6.19 (5.64–6.32) | 1,454 | 1,441/1,625/1,715 |

These ranges overlap. The large improvement in one-way QUIC upload
does not carry through to this closed loop.

### Check the other direction below the AP

A separate quic-go control reversed the 32 MiB upload. The guest checked
a 256 KiB warmup, signaled start and verified the offset pattern through
EOF, then sent a receipt outside the interval. The peer kept writing
while a second stream echoed one byte every 64 KiB. The guest paused
bulk reads during probes, so the peer could exhaust the 8 KiB receive
window. Three alternating pairs, all successful. A separate AP cut test
was in its lease-expiry phase. Compare only within this series.

| Provider | Download MiB/s | With probes MiB/s | Idle p50/p95/p99, µs | Loaded p50/p95/p99, µs |
|---|---:|---:|---:|---:|
| Scalar, fixed | 18.02 (17.62–18.02) | 17.42 (17.20–17.57) | 120/148/167 | 368/429/479 |
| PMULL, adaptive | 28.68 (28.33–28.85) | 27.28 (25.43–27.59) | 120/150/158 | 173/241/272 |

Each latency column uses 512 probes per boot. The loaded p99 ranges
were 450–496 and 264–278 µs. This comparison includes both changes.

## Follow one record

```mermaid
sequenceDiagram
    participant P as Ping
    participant L as Near link
    participant A as Near AP
    participant Q as QUIC provider
    participant R as Go relay
    participant F as Far provider and AP
    participant D as Far link
    participant B as Pong
    P->>L: 4000 bytes on the attached Channel
    L->>A: Prefix 104 and Tail 3984, one sequence
    A->>Q: Two sealed Sends in five writes
    Q->>R: Protected UDP packets
    R-->>Q: QUIC ACKs
    R-->>A: Two Accepted receipts via QUIC
    R->>F: Two Messages on the other connection
    F->>D: Verified parts with the same sequence
    D->>B: One ordered local send
    B-->>D: Local send completed
    D-->>L: Cumulative Taken over the reverse path
    L-->>P: Space for the next value
```

* **Channel.** Ping offers a request reader and a reply writer. They
  occupy two of eight attached lanes. Bulk travels on the request lane.
  A local send can finish in the source queue. The link cell retains
  one opening and up to four records per attached lane.
  Encoding adds eight bytes. Split 4,008 into 64 and 3,944 and add 40
  to each. The retained pair survives redial. Local link and AP cells
  exchange copied frames on depth-four Channels. Ready output can
  interrupt the AP's outstanding stream read.
* **AP.** The vault derives a room secret for the enrolled account.
  The sole other matching member and the two pinned nonces select the
  conversation. Sealing makes 181 and 4,061 wire bytes, five synchronous
  writes of 181, 61, 2,048, 1,936 and 16. Four Sends may await receipts.
  The relay reserves a target queue slot (eight queued plus active),
  streams a body with one buffered chunk and a writer, then releases
  the body. Accepted reports routing. It cannot return a Channel credit.
  The two forwarded Messages total 4,274 bytes.
* **Provider, both legs.** A stream capability admits a write. The
  caller copies up to 2,048 bytes plus an eight-byte header into a
  request. The provider reader copies to a local event, the dispatcher
  admits to 8 KiB of unsent data or returns AGAIN and wakes the caller.
  Four connections share twelve issued streams. Packetization frees
  unsent space and copies up to 1,024 bytes into recovery work, bounded
  by 128 slots with 96 for normal traffic. NewReno and the packet
  clock limit sends. Only the provider needs packet keys and UDP.
* **Device.** The provider copies a protected packet behind an eight-byte
  datagram header. Bedrock checks the grant, address range and message,
  then calls sendto under the lock. Linux owns the socket buffer through
  virtio-net and VZ NAT. On input, epoll drives recvfrom with MSG_TRUNC,
  up to the 16-event mailbox bound. A full mailbox pauses socket and
  timer watches until space returns. The same queue wakes the provider
  for an absolute deadline. Releasing the receive grant closes both.
* **Return.** Authenticate before admitting stream bytes. An 8 KiB ring
  holds reordered input per stream. Reads return credit at 4 KiB per
  stream and 16 KiB across the connection, sooner when only 8 KiB
  remain. The AP stages each plaintext privately until its final tag
  verifies. The far link pairs the parts and allows only the oldest
  local send to proceed.

Lose a QUIC ACK and a later range can still cover the packet. Loss
recovery can send the same stream offsets under a fresh packet number.
The receiver suppresses duplicates. Neither action returns delivery
credit. Lose Taken and a later cumulative Taken can cover the gap.
Otherwise both parts become eligible for retry 500 ms after the
complete attempt. The live link checks elapsed time on every event
and wakes after 100 ms when idle. The seeded test counts five ticks.
The receiver acknowledges an already delivered sequence without
sending it locally again. Lose Prefix and Tail alone cannot advance
the sequence. If the destination stays blocked, there is no Taken.
A depth-16 source accepts exactly 20, the reverse direction and renewal
can still progress, and the final send precedes close. See
[the seeded link cases](../../src/tests/link.g).

## What costs a round trip

With PMULL and adaptive pacing, alternating a direct guest membership
control with full Channels gave **7.71 (7.66–8.09)** versus **6.18
(6.18–6.22) MiB/s**. Both used two guests and the same relay. The
control used vault derivation, distinct authenticated peers, a warmup
of 128 records, 104 and 3,984 byte plaintexts and a checked 40-byte
reply per record. It compared both decrypted pieces before replying.
Four rolling records could use up to eight Sends. It omitted the link
cells, offer, pinned Hello exchange, lease and replay machinery above
the AP envelope. The difference includes more than
the cost of a cell switch.

Another trial packed the large Send into 2,045 and 2,016 byte writes,
retaining alignment and the original wire image. Five synchronous
writes became three. Alternating three 8,192-record pairs per variant
gave 4.75 (4.74–5.23) versus 4.75 (4.25–6.56) MiB/s. Machine load
varied across series. No local win justified changing the
shared streaming encoder or when a failed write can interrupt a fill.

On the two [Thunderbolt minis](quic-upload.md#bridge-controls), with
the real relay on mini 1 and the link-local forwarder on mini 2, three
cycles of 512 records gave the following. A separate direct LAN trial
on en1 gave 0.36 MiB/s and a 16.4 ms mean round trip. That changes the
route as well as the extra hop.

| Configuration | MiB/s | p50/p95/p99, µs |
|---|---:|---:|
| Scalar, fixed | 5.18 (4.48–5.33) | 4,846/5,738/6,477 |
| PMULL, adaptive | 5.64 (5.45–5.66) | 4,808/5,846/6,070 |
| Same with packed writes | 6.33 (6.25–6.36) | 5,152/6,306/7,015 |

One 512-record local trial delayed packets on the near leg in both
directions by at least 0.5 ms. Every 89th got 3 ms instead, allowing
reordering, and every 997th was lost. All records arrived after
8 drops and 93 extra delays among 8,328 packets, at 2.82 MiB/s and
2,853/3,324/5,497 µs. In another pair, stream zero held control and
three borrowers held the other slots. After 500 ms both guests
released the slots. A competitor and the real link both acquired
streams and all 512 records arrived.

## What the host adds

Sample the Mac process CPU clocks and resident sets just after warmup,
after three quiet seconds and at the receiver confirmation. The clock
resolution was 10 ms, log polling every 30 ms. The figures include
boundary error. Three pairs with the stock relay and forwarder reached
6.08 (5.75–6.10) MiB/s. Median relay and Python costs were 189 and
82 ms/MiB. In the quiet interval they used 50 and 40 ms of CPU,
including harness polling and the edge of resumed traffic. The largest
sampled resident sets were 27,552 and 26,848 KiB. The VM launcher PIDs
showed no measurable CPU delta. This excludes work attributed to the
virtualization service. It cannot establish total host or guest CPU.

In three alternating pairs with frame hex logging disabled but the
input wrapper still present, the forwarder gave 5.84 (5.71–6.26)
MiB/s and 1,459/1,721/1,919 µs. Directly addressing the same local relay
gave 6.72 (6.60–6.80) MiB/s and 1,281/1,542/1,588 µs. Median relay CPU
was 187 and 184 ms/MiB respectively. Python fell from 86 to below
1 ms/MiB. Direct traffic removes a material test cost.

Removing the input wrapper entirely in a separate Go fixture build
gave 6.11 (5.88–6.52) MiB/s direct, 1,364/1,570/1,631 µs, and
219 ms/MiB median relay CPU. In a fourth, profiled pair, Go pprof
sampled 5.83 s over 9.54 s including startup and idle. UDP sendmsg
and recvmsg accounted for 34.65% and 11.66% cumulatively. The relay
write loop accounted for 0.69% including its body writer. Runtime
event and thread waits were prominent. These samples cannot price
every reservation, fan-out or receipt separately. There is little
here to justify replacing the relay or changing what Accepted means.

## Time one sequence within each instance

A diagnostic scalar build took a monotonic timestamp at every 256th
sequence. Across three 8,192-record pairs it printed all eight sets
of 32 samples. Exclude the last sample where printing began. The three
transfers took 18.12, 12.99 and 7.37 s. The first two were unusually
slow. These are medians of the 31 retained observations per pair in
µs, in run order. They explain those runs only.

| Clock and boundaries | First | Second | Third |
|---|---:|---:|---:|
| Near, application send call | 1,641 | 889 | 631 |
| Near, send return to link retention | 9,122 | 6,294 | 3,004 |
| Near, retention to Tail handed to AP | 33 | 35 | 24 |
| Near, handoff to last Tail write return | 1,047 | 935 | 730 |
| Near, last write return to Taken | 7,081 | 5,551 | 2,193 |
| Near, send return through Taken | 17,590 | 14,097 | 5,898 |
| Far, verified Tail at link through local send completion | 61 | 56 | 40 |

The fixture has four source queue slots ahead of four link slots.
A successful send can still spend a full credit cycle waiting for the
link. The last write only reports stream admission. The remaining
round trip includes transport work, the relay, far verification and
the return path. Medians need not add. No timestamp on one machine
was subtracted from a timestamp on the other.

## The remaining bound

At 100 MiB/s one 4,000-byte record has 38.15 µs. All four credits
cover 153 µs. At 6.19 MiB/s a continuously full four-record window
would turn in 2.47 ms. Holding that feedback time fixed would need
65 credits to reach 100 MiB/s. A depth-16 source could then accept 81
ahead of a blocked reader instead of 20. It would need at least 244,000
more retained payload bytes per full lane. This estimate assumes a
full window. It does not measure network RTT.

Keep the shared provider. Test one immutable submission of the two
sealed Sends with one completion for local admission. The provider
would retain bounded immutable bytes for retransmission and release
them on ACK or teardown. Keep the four-credit check at the link.
Measure the last-write-to-Taken interval too. Even eliminating all
the link work in the membership control left a large gap.
