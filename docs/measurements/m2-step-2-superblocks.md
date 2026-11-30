# 2026-11-06, M2 step 2, the store's superblocks and table

[M2 step 1 setup](m2-step-1-store-device.md). First boot formatted a zero
store, second boot opened it. Two superblocks, a 528 KiB table slot and Arm
SHA-256 instructions. Wall time ran from `vzrun` launch to exit 0 with no cell
image, including kernel boot and power-off.

| Run | Result |
|---|---|
| boot, no disk attached (`sv` refuses the missing store) | 0.15 s wall |
| boot that opens the store: two superblocks, 528 KiB table, two hashes | 0.17 s wall |
| boot that formats it: 528 KiB table, three `fsync`s with full synchronization | 0.19 s wall |
| `_build/store.img` after a format | 784 KiB on disk |
| `apps/hello` alone, store open | 30,140 ns per sync round trip, 33 ns batched, 1,001,033 exits: unchanged |
| superblock A corrupted by hand | reported, B used, generation 1 |
| both corrupted | refused, not formatted |
| table slot 0 corrupted | both superblocks' tables fail, refused |

Opening costs about 10 ms beyond the disk's probe and formatting about 20
ms more, with `fsync` through to the drive. Nothing on the ring path
changed.
