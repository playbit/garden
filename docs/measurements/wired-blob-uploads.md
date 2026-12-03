# 2026-12-03, wired Garden blob upload throughput

On mbm1, a 32 MiB upload through the Oregon AP took 8.41 s in Garden and
1.10 s in the native reference client (medians, three fresh uploads each).
The AP's per-MiB timestamps locate the difference in payload delivery.
A quic-go control inside the same Linux VM configuration also ran quickly.
[Subsequent implementation and virtual-network controls](blob-upload-provider.md)
[Previous Ethernet comparison](public-blob-reads.md#small-upload-through-the-live-aws-writer)

## Smallest useful transfer

**5 MiB** was the smallest whole-MiB blob tested whose final 2 MiB gave a
rate within 10% of the sustained 8–16 MiB interval for both clients. The AP
recorded elapsed time and actual bytes consumed at each MiB crossing. Rates
below use differences of those counters. Each cell gives the median and
range in decimal Mbit/s.

| AP measurement interval | Garden | Native macOS quic-go |
|---|---:|---:|
| 2–4 MiB of a 4 MiB blob, one sampled run | 34.6 | 460 |
| 3–5 MiB of a 5 MiB blob, three runs | 34.7 (34.7–35.6) | 548 (545–593) |
| 4–6 MiB of a 6 MiB blob, four runs | 34.8 (34.6–35.2) | 591 (578–606) |
| 4–8 MiB of an 8 MiB blob, four runs | 34.9 (34.4–35.2) | 590 (552–597) |
| 8–16 MiB of a 16 MiB blob, two sampled runs | 35.1 (34.4–35.7) | 580 (574–585) |

The reference connection was still accelerating between 2 and 4 MiB.
The 6 MiB blob gives a closer estimate of sustained throughput. We used
8 MiB for the diagnostic builds and for the Linux control to compare two
successive 2 MiB intervals after warm-up.

## What the publisher waits for

| Complete upload, through verified receipt | Garden | Native macOS quic-go | Linux VM quic-go |
|---|---:|---:|---:|
| 5 MiB, Mbit/s | 22.8 (22.7–23.2) | 56.6 (56.1–58.0) | — |
| 8 MiB, Mbit/s | 26.1 (26.0–27.0) | 85.5 (68.9–87.3) | 84.1 (78.9–89.6) |
| 32 MiB, Mbit/s | 31.9 (31.6–32.1) | 244 (170–247) | — |

The 8 MiB row includes five runs of each macOS-hosted publisher and four
of the Linux control. In the Linux VM, the AP received MiB 4–8 at a
median 795 Mbit/s (589–810). The virtual NIC and host network can deliver
well above Garden's 35 Mbit/s.

After the final payload read in the 8 MiB runs, the AP took a median
283 ms for Garden and 315 ms for the native client to finish storage and
issue the receipt. At 32 MiB, the slowest native trial took 610 ms in that
step. Setup, congestion-window growth and that fixed publication cost
make the end-to-end ratio depend on blob size.

## Where Garden spends the time

In the baseline build the G publisher read a sealed record in 16 KiB chunks.
For each chunk it issued eight 2 KiB writes, waited for a reply to each,
and checked for an AP error. The C provider obtained the time from the
supervisor, constructed QUIC packets, submitted UDP datagrams and updated
its next timer deadline.
[Publisher](../../src/sys/fs/transfer.g) · [Local QUIC calls](../../src/std/quic.g) · [C provider](../../apps/quic.c)

An instrumented 8 MiB run spent 0.7% of the publisher's feed time reading the
record. Between 1 and 8 MiB the provider spent 29% of elapsed time reading
the supervisor clock, 22% rearming the timer, 25% submitting UDP datagrams,
12% replying to the caller, and 9.5% constructing QUIC packets. The timing
includes scheduling and synchronous waits. It recorded about 1,560 clock
calls and 1,150 timer arms per MiB. All 226 rejected writes encountered
the local unsent queue limit. The retained unacknowledged-byte ring caused
zero rejections in that run.

Each diagnostic changed one behavior or combined previously measured
changes. The AP measured the same 4–8 MiB interval for every build.

| Garden diagnostic | Trials | Median Mbit/s (range) |
|---|---:|---:|
| Instrumentation only | 5 | 34.6 (34.1–35.3) |
| Read the architectural counter after one clock calibration | 3 | 40.8 (40.7–41.7) |
| Keep an earlier pending timer and recheck expiry on wake | 3 | 39.6 (36.0–40.5) |
| Apply both clock and timer changes | 6 | 46.7 (46.3–47.2) |
| Pipeline eight separate 2 KiB requests and collect their replies | 3 | 36.3 (35.6–37.3) |
| Apply all three changes | 3 | 47.8 (47.5–48.2) |

Clock and timer changes raised median payload throughput by 35%. Pipelining
alone raised it by 5% and preserved the number of IPC messages on successful
writes. An initial pipeline could accept a later piece after rejecting an
earlier piece under backpressure. That transfer remained pending and is
excluded. The measured pipeline rejected the remainder of such a batch and
retried the suffix in order. All reported throughputs cover verified receipts.

These temporary controls establish the cost of two supervisor calls in the
provider loop. They leave a substantial gap to native quic-go. With the clock and
timer changes applied, the provider spent about 41% of its elapsed time
submitting individual datagrams and 19% replying to local clients. This
investigation did not isolate how much faster batching datagrams would be.
The counter experiment covered short, continuously running VMs. Suspend,
clock drift, and long-running timer behavior were outside the test.

## Reproduction conditions

- mbm1 was an M1 Max MacBookPro18,4 running macOS 27.0 (26A428), with 16 KiB
  host pages. The route to the AP used en7 at 1000baseT full duplex. Wi-Fi
  was inactive.
- The Garden image matched the tree merged in PR 30 (`e2b1bb70`). Both VM
  clients used Virtualization.framework, four vCPUs, 2 GiB of RAM, Garden
  Linux 7.3.3, 4 KiB Linux pages and the same NAT network configuration.
  Garden ran EL0 cells with nesting disabled. The Linux control ran the
  same Go reference directly as a guest process.
- One t4g.small AP in us-west-2 ran garden-ap `96b95ed8` with timing probes.
  All clients used the same UDP endpoint, TLS name, identity and
  `garden-blob/2` protocol. The AP streamed to its Oregon S3 bucket and
  verified publication through CloudFront before acknowledging. The AP
  recorded zero UDP receive errors across 760,673 datagrams.
- Each trial ran alone, with Garden and native clients alternating order.
  Each started a fresh connection, uploaded a distinct deterministic payload
  from offset zero, and checked the receipt against the expected descriptor
  and payload hash. Timers excluded VM boot and fixture generation. Garden's
  complete-upload timer began at the publish request for the sealed model,
  including pin verification. The reference timer began at dial with the
  precomputed payload already in memory. Both used 2 KiB application
  writes. All 73 timed runs had distinct verified receipts. The disposable
  writer and its test objects were removed after the measurements.
  [Blob transfer fixture](../../tests/blob-transfer.py)
