# 2026-12-16, conditional receives, Hello and ping-pong

[M5 Max Garden VM](README.md#november-2026-mac-setups), macOS 27.2,
16 KiB host pages, Linux 7.3.3 with 4 KiB pages, four vCPUs, 2 GiB,
EL0 processes without nesting. Fresh VMs with disposable stores. A is
the reviewed explicit-demand tree (e71497f5, identical to 92533812).
B issues conditional receives only on immediate send success. Both
use the same paired Channel objects and G runtime sources.

Each pair ran serially, alternating order. Hello times one million
synchronous NOPs and one million batched NOPs, 1,000 per doorbell.
C and G time 1,000 cross-cell round trips. The C batched phase requests
ten replies at a time and combines send with WAIT. The one-credit phase
uses separate doorbells. Medians with full ranges, all boots included.

## Eight pairs after rebuilding

| Quantity | A | B |
| --- | ---: | ---: |
| Hello sync ns | 1,206.5 (1,134–1,332) | 1,194.5 (1,093–1,376) |
| Hello batch ns | 6.0 (5–8) | 5.5 (5–7) |
| C batched ns | 2,507.5 (2,380–2,960) | 2,602.0 (2,382–3,284) |
| C one credit ns | 22,298.5 (21,039–30,989) | 22,005.5 (19,167–29,661) |
| C ping exits | 5,039.0 (5,038–5,040) | 5,039.0 (5,039–5,040) |
| C pong exits | 5,012.0 (5,009–5,012) | 5,011.5 (5,011–5,012) |
| G round trip ns | 2,897.0 (2,643–3,882) | 2,766.5 (2,647–3,196) |
| G ping exits | 1,022.0 (1,022–1,022) | 1,022.0 (1,022–1,022) |
| G pong exits | 1,014.0 (1,014–1,014) | 1,014.0 (1,014–1,014) |

## First four pairs on a busy host

The wider spread on the separate-doorbell C phase prompted the repeat
above. The initial runs overlapped other builds on the Mac. No samples
were discarded.

| Quantity | A | B |
| --- | ---: | ---: |
| Hello sync ns | 1,417.5 (1,363–1,584) | 1,440.5 (1,348–1,531) |
| Hello batch ns | 7.0 (7–8) | 7.5 (7–10) |
| C batched ns | 3,127.5 (2,953–3,309) | 2,979.5 (2,900–3,889) |
| C one credit ns | 22,365.0 (20,226–33,122) | 37,682.0 (21,813–70,389) |
| C ping exits | 5,039.5 (5,038–5,040) | 5,037.5 (5,031–5,040) |
| C pong exits | 5,011.0 (5,011–5,012) | 5,010.5 (5,008–5,011) |
| G round trip ns | 3,492.0 (3,152–4,395) | 3,839.5 (3,459–4,087) |
| G ping exits | 1,022.0 (1,022–1,022) | 1,022.0 (1,022–1,022) |
| G pong exits | 1,014.0 (1,014–1,014) | 1,014.0 (1,014–1,014) |

## Work and storage

Every G run recorded 1,000 hand-offs and 1,022 ping exits.
G still combines an immediate send, conditional pull and WAIT. A pending
G offer already requested no reply until its sender reached the receive.
C ping passes no conditional reply handle. The timings include host
scheduling and cannot isolate a few instructions in the ring.

A pooled message uses 328 bytes instead of 336. A receiver uses 40 bytes
instead of 48. Slots remain 64 bytes. A 128-slot step with its records
costs 13 KiB instead of 14 KiB. A full table spans 6.5 MiB. The maximum
address reservation falls by 64 GiB across all 131,072 cell indices.
