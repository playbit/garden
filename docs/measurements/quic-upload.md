# 2026-12-13, QUIC upload and protected packet throughput

M13 and Machines steps 2–3. Garden `a26f0266` with the new tests only.
Shared M5 Max, macOS 27.2, 16 KiB host pages, VZ NAT, Garden Linux
7.3.3, 4 KiB pages, four vCPUs, 2 GiB, EL0 without nesting. Three
boots per case, median (min–max), all completed. No budget change.

| [Workload](../quic.md) | Useful MiB/s |
|---|---:|
| One-way upload, 32 MiB | 9.76 (9.21–9.76) |
| Upload with 512 interleaved probes | 9.48 (9.01–9.62) |
| Echo, 4 MiB counted once | 7.25 (7.21–7.60) |
| Two protected endpoints in one cell, batch 1 | 16.77 (16.38–24.01) |
| Same, batch 8 | 18.22 (17.56–25.65) |

Run `gmake quic-echo QUIC_CASE=upload`, then `mixed` and `stream`.
The independent Go peer checks through FIN. The upload clock starts after
a checked warmup and ends at the receipt and EOF. Final drain took
0.99 (0.95–2.73) ms. The 16,384 accepted writes took another 22,841
(19,723–22,957) refused attempts. At 1,024 bytes per data packet the
100 µs replenishment interval permits 9.766 MiB/s after the initial burst.
Even eliminating all message and device costs leaves that bound.

In `mixed` the caller alternated a 64 KiB burst and a synchronous echo.
The median of the three per-boot p50/p95/p99 triplets was 260/345/423 µs
idle and 363/560/693 µs during transfer. Loaded p99 ranged from 620 to
1,495 µs. This measures a probe behind queued writes. The producer waits
during the probe.

`gmake quic-bench` runs both ends on the same thread with established
keys. In every run batching reduced turns from 8,192 to 1,024 and reverse
packets from 8,704 to 1,536 for 8,192 forward packets. The protocol clock
is synthetic. The reported time includes both endpoints, verification and
feedback, without socket calls, dispatch, physical wakes or waiting for
the network. Batch 1 ran first each time. The ranges overlap.

## Bridge controls

Two M4 Pro minis, macOS 27.0.1 and 27.2, 16 KiB host pages. Both routes
and byte counter deltas confirmed Thunderbolt Bridge at MTU 1,500.
The local benchmark kit used Garden AP `5ece083` on the first mini.
Three trials each. Rates count data once. These differ in traffic,
encryption and reply pattern and cannot be subtracted as layer costs.

| Control | MiB/s, median (range) |
|---|---:|
| iperf3 TCP 128 KiB | 7,808 (7,803–7,813) |
| TCP 4,000 B | 1,477 (1,476–1,484) |
| UDP 1,200 and 1,400 B, 800 Mbit/s offered | 95.37 at either size, no reported loss |
| Native QUIC 16,384 × 4,000 B, final receipt | 85.53 (85.19–86.44) |
| Encrypted split Send, capture on, 64 grouped by four | 3.20 (2.92–3.98) |
| Same with the additional UDP forwarder | 3.72 (3.23–3.82) |
| Capture off, 2,048 grouped by four | 14.90 (14.37–15.65) |
| Capture off, 8,192 rolling four | 26.12 (26.06–26.19) |
| Garden Channel, forwarded, 512 | 5.25 (3.84–5.25) |
| Garden Channel, two VMs on M5 Max, 512 | 4.16 (4.15–4.27) |

Use the kit's one-stream iperf3 runs with one second omitted and four
measured, adding `-u -b 800M` for UDP. For rolling, omit the fixture input
observer, warm up with 128 split records, run the grouped case, then
refill one slot per checked 40-byte reply through the last reply.
Sender CPU was 1.685–1.697 s per 31.25 MiB (54 ms/MiB), peak RSS
21–22 MiB. The relay harness includes setup and both preceding groups.
The native harness models framing and acknowledgements without link
replay or leases. The additional hop had no resolved cost in the short
logged comparison.

One direct link-local attempt from the second VM failed enrollment.
Use the kit's UDP forwarder on mini 2 and send profile roles
`[255, role, 1]` for the longer transfer. Locally run
`tools/sharing/test-ap-link.py --benchmark` with the fixture and host
as in [guest acceptance](../../ap/guest.md). Four occupied credits at
4.16 MiB/s imply 3.67 ms per credit cycle. At 100 MiB/s the same four
allow 153 µs. This is a throughput calculation, not a measured RTT.

## Moving the caller

An experimental G cell took the provider's boot grant, called
`transport.start` with the same fresh test root and peer, then filled
up to four writes and drove up to ten packets per turn. It owned the
clock, UDP and packet keys. With no send progress it slept on the
device with the transport deadline armed. The Go upload oracle and
warmup were unchanged. Three transfer times were 3.276760, 3.277595
and 3.276982 seconds. Two bring-up runs failed before transfer, first
when the dummy client exited before DHCP and then on a checked test
pattern conversion. The successful prototype held the client through
route setup and masked the low byte explicitly.

Counters through setup and drain showed 33,457–33,680 send attempts,
45,727–49,916 device receives including timers, zero local refusals,
zero observations at 96 outstanding packets and 2–5 turns without room
for 1,200 congestion bytes. A pacing deadline was pending at the end of
77,607–83,303 turns, including turns with progress. These counts overlap.
They count loop decisions, not physical context switches. Co-location
alone leaves the rate limit intact and gives a producer access to keys
and the UDP socket. Ordinary callers must retain only stream capabilities.
