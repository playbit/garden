# 2026-12-12, Channels through the AP, round trip and useful throughput

Two Garden instances on one Apple M5 Max (Mac17,7) running macOS 27.2
with 16 KiB pages. Each ran Garden Linux 7.3.3 with 4 KiB pages,
four vCPUs and 2,048 MiB under Virtualization.framework. EL0 cells,
nesting disabled. The Go AP fixture (garden-ap `5ece083`) ran on the
same Mac. Both guests used VZ NAT. Ping's UDP path also traversed the
harness's local forwarding socket. These figures include that hop.
A two-physical-Mac measurement remains open.

[Run the acceptance](../../ap/guest.md#channels-between-instances).
Each row is a fresh pair of boots, measured before interrupting the link.
Ping times 100 sequential eight-byte requests, each answered with the
next integer. It then times 64 messages of 4,000 bytes until Pong
has checked every byte and returned the count. The rate counts only
the 256,000 useful bytes. Each message uses two sealed frames and one
link credit. Admission and opening the Channels are outside both timers.

| Boot pair | Mean round trip | Time for 256,000 bytes | Useful KiB/s |
|---|---:|---:|---:|
| 1 | 5.574 ms | 1.219809 s | 205.0 |
| 2 | 5.602 ms | 1.256333 s | 199.0 |
| 3 | 5.616 ms | 1.198568 s | 208.6 |

Median of the three means was 5.602 ms and median throughput was
205.0 KiB/s. This series used the ordered confirmation handshake
before rotating retry priority among contending lanes. The measurement
has a single request lane. All three pairs completed. An earlier
development run reached both timers but failed the subsequent close
check and is outside this series.
