# GPU client, 16 MiB write / mapped readback

Bulk copies through G moved 2,984 / 1,572 MiB/s on Metal, up from 620 / 526
with scalar copies. Medians of nine transfers each with wide ranges.

- [Dec 14, GPU readback](../gpu-readback.md#standalone-transfers)
- [Dec 11, G and C relays](../gpu-relay-wakeup.md#gpu-transfers)
