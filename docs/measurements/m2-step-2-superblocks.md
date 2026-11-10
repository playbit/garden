# 2026-11-06, M2 step 2, the store's superblocks and table

`sv` formats an all-zero store image at the first boot and opens it at the
next: two superblock copies, a 528 KiB table slot, SHA-256 on the Arm
instructions (docs/store.md, docs/m2.md 8 step 2). Same machine and image
as step 1. Wall times are `vzrun` start to exit 0 for a boot with no cell
image, so they include the kernel's boot and the power-off.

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
