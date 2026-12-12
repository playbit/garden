# 2026-12-12, Channels through the AP, round trip and useful throughput

Ping and the Go AP fixture (garden-ap `5ece083`) ran on an Apple
M5 Max (Mac17,7) running macOS 27.2. Both hosts used 16 KiB pages.
Each Garden ran Linux 7.3.3 with 4 KiB pages, four vCPUs and 2,048 MiB
under Virtualization.framework. EL0 cells, nesting disabled.
Both guests used VZ NAT. Ping's UDP path also traversed the harness's
local forwarding socket. These figures include that hop.

[Run the acceptance](../../ap/guest.md#channels-between-instances).
Each row is a fresh pair of boots, measured before interrupting the link.
Ping times 100 sequential eight-byte requests, each answered with the
next integer. It then times 64 messages of 4,000 bytes until Pong
has checked every byte and returned the count. The rate counts only
the 256,000 useful bytes. Each message uses two sealed frames and one
link credit. Admission and opening the Channels are outside both timers.

## Two Macs over Wi-Fi

Pong ran on a Mac mini with an Apple M4 Pro (Mac16,11) running macOS
27.0.1. Both Macs used Wi-Fi on the same LAN. The AP relayed the
traffic between the two guests. Ping measured both intervals on its
own monotonic clock.

The [fixture](../../tools/sharing/test-ap-link.py) normally boots all
guests on one Mac. For this run at `d51b5312`, a temporary driver ran
only Pong's `garden boot` and `garden halt` on the mini. It used SSH
for those commands, the two local setup sockets and the console.
Pong connected directly to the fixture's UDP port on Ping's Mac.
The initramfs and `ap_link.g.bin` hashes matched on both hosts.

| Boot pair | Mean round trip | Time for 256,000 bytes | Useful KiB/s |
|---|---:|---:|---:|
| 1 | 32.865 ms | 3.468394 s | 72.1 |
| 2 | 34.101 ms | 3.128665 s | 79.9 |
| 3 | 33.200 ms | 2.840520 s | 88.0 |

Median of the three means was 33.200 ms and median throughput was
79.9 KiB/s.

## One Mac

Pong ran on the same M5 Max as Ping at `d51b5312`.

| Boot pair | Mean round trip | Time for 256,000 bytes | Useful KiB/s |
|---|---:|---:|---:|
| 1 | 6.442 ms | 1.702528 s | 146.8 |
| 2 | 6.343 ms | 1.714234 s | 145.8 |
| 3 | 6.367 ms | 1.833222 s | 136.4 |

Median of the three means was 6.367 ms and median throughput was
145.8 KiB/s.

### Earlier runs on one Mac

The same test at `9d5298d5` gave these results.

| Boot pair | Mean round trip | Time for 256,000 bytes | Useful KiB/s |
|---|---:|---:|---:|
| 1 | 8.024 ms | 1.627204 s | 153.6 |
| 2 | 6.530 ms | 1.530437 s | 163.4 |
| 3 | 5.699 ms | 1.161493 s | 215.2 |

Median of the three means was 6.530 ms and median throughput was
163.4 KiB/s. The host was shared. The variation between boots limits
what can be inferred about performance changes.

Two earlier development series of three pairs measured 5.602 ms and
205.0 KiB/s before rotating retry priority among contending lanes,
and 5.363 ms and 218.4 KiB/s at `4f66f75c`, before bounding the initial
confirmation wait. The measurement has a single request lane. One
earlier run reached both timers but failed the subsequent close check
and is outside these series.
