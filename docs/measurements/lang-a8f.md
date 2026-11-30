# 2026-11-26, A8f, guest hello with owned object fields

[EL0 on the M5 Max](README.md#november-2026-mac-setups).
Each row set used one boot of store step 3c followed by one boot of A8f,
with one million operations per mode. The synchronous loop rings once per operation. The batched
loop rings once per thousand operations.

| Build pair | Mode | Store step 3c (ns) | A8f (ns) |
|---|---|---:|---:|
| Initial implementation | Synchronous | 24,264 | 23,797 |
| Initial implementation | Batched | 27 | 28 |
| Final mapping limits | Synchronous | 27,485 | 31,495 |
| Final mapping limits | Batched | 44 | 29 |
| Reviewed store prerequisite | Synchronous | 23,789 | 24,564 |
| Reviewed store prerequisite | Batched | 27 | 30 |

Hello exercises the ring on both images. The document restart acceptance
exercises opening and closing a growing child's mapping.
