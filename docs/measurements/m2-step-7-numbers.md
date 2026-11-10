# 2026-11-06, M2 step 7, apps/board and the M2 numbers

`apps/board` posts a message with a 64 MiB photo per boot and commits
both without `SYNC`; `apps/bench` measures docs/m2.md 7's list
(acceptance 9), each number as the cell sees it with `CNTVCT_EL0`. Same
machine and image as step 6: nested virtualization under
Virtualization.framework, a 4 KiB host page, the store on a sparse
image on APFS with full synchronization. One run of `apps/bench`.

| Measurement | Result |
|---|---|
| a flush alone, the table changed | 11.0 ms (10.5 to 12.3 across the runs of `apps/space` and `apps/bench`) |
| `COMMIT` of 1 block without `SYNC` | 1.5 ms at the doorbell; its event 9.1 ms later |
| `COMMIT` of 1 block with `SYNC` | 10.9 ms |
| `COMMIT` of 32 blocks without `SYNC` | 44.8 ms at the doorbell (64 MiB hashed and written); its event 15.7 ms later |
| `COMMIT` of 32 blocks with `SYNC` | 61.2 ms |
| `COMMIT` of 256 blocks with `SYNC` | 395 ms: 512 MiB hashed, written and on the drive |
| `SPACE_MAP` of 32 blocks without revisions | 42.3 ms: 32 memslots and 64 MiB zeroed in the pool |
| `SPACE_MAP` of 32 blocks with revisions, read and hashed | 32.9 ms, 2.0 GB/s |
| `SPACE_MAP` of 256 blocks with revisions, read and hashed | 423 ms, 1.3 GB/s |
| filling 64 MiB through a Memory object | 459 ms |
| filling 64 MiB through a space, the dirty log on | 438 ms: the log costs nothing visible |
| filling 512 MiB through a space | 3.63 s |
| the boot to `sv`'s first line, no cell, with the store | 0.193 to 0.195 s wall from `vzrun` start to power-off |
| the same without the store, `sv` refusing at the open | 0.164 to 0.171 s |
| `apps/board`, one boot | 660 to 700 ms wall: the photo filled, 33 blocks committed, the flush, every photo opened |
| `apps/hello` alone | 30,656 ns per sync round trip, 32 ns batched, 1,001,034 exits: unchanged |
| `apps/ping` with `apps/pong` | 120,670 ns per round trip |
| the rest | unchanged |

The fills are the number to understand: 64 MiB is 16,384 pages and each
first touch of a page is a stage-2 fault that the nested host resolves
in about 27 µs, so the fill is 440 ms whatever the log says, and 512
MiB is 3.6 s. Writing the same 64 MiB again, into pages already mapped,
is the memory speed. Two things would change it: a kernel with
transparent huge pages, so that a block is one stage-2 fault instead of
512 (the pool is 2 MiB aligned for that), and a host that is not nested.
The store's own path is as expected: SHA-256 at about 2 GB/s on the
instructions, the drive behind it, and 10 ms of `fsync` per flush. The
store costs the boot about 27 ms: the device's probe and the open.
`_build/store.img` is 956 MB on disk after this step's runs.
