# 2026-12-12, filesystem peer in G, two-way sync

The G pair took 253 ms at the median, about 3% longer than C. The
difference changed sign across trials. The clearest cost was CPU time
in the two transport tasks, up 0.66 ms per sync.

## Workload

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages. Two Garden VMs
under Virtualization.framework, each with four vCPUs, 2 GiB RAM, Linux
7.3.3, 4 KiB pages and EL0 cells without nesting. Other builds and VMs
shared the Mac.

Compare the image at `d2c7bcfd3a` with the G transport in this change.
Use each image's own init for its private boot message. The filesystem
owner binary was identical. The C and G transport binary SHA-256 prefixes
were `53773460c3f5` and `6bb88eabf357`.

Use [fs-peer.py](../../tests/fs-peer.py) to partition a 256 MiB disk
once. For each run take fresh APFS clones of those two branches, send
the left grant first and reverse for the right grant. Each disk ends
with 27 groups. In the host relay, hold each 33-byte RESTART until both
arrive. Start the timer when releasing them and stop when the relay reads
the final acknowledgement. Both versions insert the first inventory's
keys before timing starts. C commits that tree before RESTART. G commits
it in `kvts.begin` after the handshake, inside the timed interval. Both
include owner publication and the second inventory and exclude VM startup
and the later inspection boots. The relay carried 7,327 bytes left to right and
5,636 in return, including controls. The rates below count bytes in both
directions over this interval. This small, acknowledgement-heavy workload
does not measure bulk streaming capacity.

## Ten alternating pairs

Reverse the C/C and G/G order after each pair. Medians with ranges follow.

| Quantity | C/C | G/G |
|---|---:|---:|
| Elapsed, ms | 245.7 (197.0–291.9) | 253.0 (206.2–280.4) |
| Wire rate, KiB/s | 51.5 (43.4–64.3) | 50.1 (45.1–61.4) |
| Transport exits, both cells | 328 (326–329) | 351.5 (351–353) |
| Transport binary, bytes | 57,888 | 123,012 |

G was slower in six of ten pairs. The median paired difference was
+7.3 ms, ranging from −75.7 to +57.7 ms.

## Task accounting

In five additional alternating pairs a temporary Bedrock build collected
Linux `wait4` resource usage when it reaped cell 1. For each run sum user
and system CPU time across both transport tasks over their entire lives.
This excludes the owners, Bedrock threads and Mac relay. Peak RSS is per
task, including shared pages, over ten tasks per implementation.

| Quantity | C/C | G/G |
|---|---:|---:|
| Transport CPU, ms | 2.262 (2.261–2.549) | 2.923 (2.731–3.449) |
| Peak RSS per transport, KiB | 14,084 (13,860–14,084) | 14,050 (14,008–14,136) |

All timed runs completed. Two earlier recovery suite runs stopped before
an inspection VM reached Bedrock. Both matched the [Mac console startup
failure](../vzrun.md#8-the-time-port) in the host log. A full rerun passed.
