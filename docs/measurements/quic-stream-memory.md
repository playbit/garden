# 2026-12-30, QUIC streams from shared pages, provider memory and throughput

M13, for the [service streams](../machines_plan.md#26-playbits-cloud) of M14.
Garden `fd9dc86d3` against the same commit with this change. Shared M5 Max,
macOS 27.2, 16 KiB host pages, VZ NAT, Garden Linux 7.3.3, 4 KiB pages, four
vCPUs, 2 GiB, EL0 without nesting. No budget change: the provider's peak
stays below 64 MiB.

## Memory

| Provider | Before | After |
|---|---:|---:|
| Zeroed data in the binary | 17,336,256 bytes | 10,538,688 bytes |
| Local streams a connection | 5 | 128 |
| Issued streams, all connections | 12 | 32 |

Peak resident KiB, two boots each, from `VmHWM` read by a temporary probe
in Bedrock as the cell ended:

| Case | Before | After |
|---|---:|---:|
| `bulk`, 256 KiB | 2,368 | 2,152, 2,148 |
| `stream`, 4 MiB | 2,368 | 2,168, 2,160 |
| `upload`, 32 MiB | 2,116 | 2,136 |
| `connections`, four at once | 3,588, 3,584 | 3,268, 3,264 |
| `capacity`, 32 streams, 31 unread | — | 4,776, 4,788 |

In `gmake quic-vectors`, 128 open streams on one connection reserve
2,904 KiB and hold 2,304 KiB with two pages written on each.

## Streams at once

`gmake quic-echo QUIC_CASE=capacity`, one boot at a load average of 130.
Each stream opens, echoes one full write of 2,048 bytes and closes.

| Streams | 1 | 5 | 12 | 32 | 32 again |
|---|---:|---:|---:|---:|---:|
| Together, ms | 1.9 | 8.2 | 17.7 | 23.6 | 42.6 |

The 33rd OPEN returned AGAIN and one release made room. With 956,416 bytes
sent back on 31 streams that nobody read, the slowest echo on the last one
took 115 ms. 229,376 unread bytes on 14 streams outlived their connection.
A build with the endpoint ceiling raised passed the case at 36, 40 and 44
streams with one connection.

## Throughput

The two builds alternated, and the order of a pair swapped each time. The
machine was in use by other sessions at a load average of 70 to 150, so
only the ratios within a pair mean much. Median (min–max), ms.

| Workload | Pairs | Before | After | Ratio in a pair |
|---|---:|---:|---:|---:|
| Two endpoints in one cell, 8 MiB, batch 1 | 8 | 150 (128–674) | 90 (72–461) | 0.60 (0.43–2.07) |
| Same, batch 8 | 8 | 230 (139–868) | 169 (65–491) | 0.55 (0.27–1.61) |
| Echo, 4 MiB | 16 | 653 (504–6,382) | 604 (450–4,697) | 0.90 (0.63–2.56) |
| Upload, 32 MiB | 8 | 2,987 (2,457–16,107) | 3,710 (2,226–17,782) | 0.98 (0.65–3.36) |

The protocol work of a packet costs less. The transfers to a peer are paced
and show no difference that this load would reveal. Three echoes before and
four after took more than 2.5 s. An earlier series of eight echo pairs had a
median ratio of 1.27 (0.85–4.62), which the longer one did not repeat. The
absolute figures do not replace those of a quiet machine.
