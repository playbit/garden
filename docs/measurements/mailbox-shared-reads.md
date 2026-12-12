# 2026-12-11, shared Mailbox reads and gateway throughput

On the [M5 Max Mac](README.md#november-2026-mac-setups) running macOS
27.2 with 16 KiB pages, each incognito VM ran Garden’s Linux 7.3.3 with
4 KiB pages, 2,048 MiB of RAM, four vCPUs and EL0 cells. Nesting was off.

## Hello

The paired run compared the supervisor at `d5224b5b` with `9a21c19a`,
where a counted import identifies the receiver and leaving the table
retires that handle’s unused credit. Each boot ran one million synchronous
NOPs and one million batched NOPs, 1,000 per doorbell. Boot order was
before, after, after, before, before, after.

| Image | Synchronous ns/op | Batched ns/op |
|---|---:|---:|
| Before | 1126, 1140, 1120 | 6, 5, 5 |
| After | 1109, 1131, 1115 | 6, 5, 5 |

## Agent port

The [bulk workload](gateway-g-port.md#matched-boots) sent 64 one-MiB
records per inbound pass or received 64 PIXELS records of 1,044,480
payload bytes per outbound pass. Both gateways ran with the updated
supervisor and init. Each cell gives median decimal MB/s and range over
six passes, three per boot. Inbound order was C, G, G, C. Outbound
reversed that order.

| Gateway | Inbound MB/s | Outbound MB/s |
|---|---:|---:|
| Archived C | 1,476.75 (1,398.3–1,515.9) | 1,012.00 (687.8–1,224.2) |
| G at `9a21c19a` | 1,448.60 (1,419.4–1,465.8) | 2,664.95 (2,561.1–2,694.9) |

Outbound varied across boots, particularly on C. The earlier
[12-pass comparison](gateway-exclusive-prefetch.md) includes both
G receive modes and a wider range of outbound results.
