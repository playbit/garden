# 2026-12-15, verifying and installing private leaves

Step 7c.1 keeps the [adoption check](../persistent-memory.md#prepare-each-space)
under the same lock, after moving to the block on the proposed path.
A spill supplies its decoded places directly to the same installation
step as a resident proposal. Nothing records verification across calls.

```mermaid
flowchart TD
  A["Resident block 17"] -->|Encode against cached node| B["Private leaf and new places"]
  C["Earlier spill 620"] -->|Check base and verify data| D["Private leaf and decoded places"]
  D -->|Identical to base| E["Keep position, no marks"]
  D -->|Changed, get base places| F["Mark private pages"]
  B -->|Changed, use cached base places| F
  F --> G["Check relatives and mark old places"]
  G -->|Failed read| H["Cancel plan and keep edits"]
  G -->|Success| I["Install on the current path"]
```

## Counts against main

Apple M5 Max, macOS 27.2, 16 KiB host pages. Host store model with
ASan and UBSan, no VM or nesting. One deterministic run on main
`c024e19e` and one with the change, using the same plan-based driver
on a 256 MiB device. These are operation counts, independent of timing.

Start with an empty one-block Space (seed 283). Set byte zero to 9,
repeat the same write, set byte 4,096 to 42, fill the block with 7,
clear it and repeat the clear. Flush after each commit. Count from
plan begin through publication and dropping the consumed edit. Exclude
the earlier spill or the resident frame load, admission and flush.

| Earlier spill | Data pages checked | Level-one node copies read | Device reads | 4 KiB pages requested |
|---|---:|---:|---:|---:|
| One sparse page over zero | 1 | 1 | 1 | 6 |
| Same sparse leaf | 1 | 2 → 1 | 2 → 1 | 5 → 4 |
| Add a page and borrow the first | 2 | 2 | 3 | 6 |
| Whole extent over two sparse pages | 512 | 1 | 2 | 513 |
| Zero over whole, then zero again, each | 0 | 0 | 0 | 0 |

Single values were identical on both builds. The unchanged leaf already
verified its only node. There are no retired pages to look up. A changed
sparse leaf over a sparse base needs both nodes. The whole replacement
reads the old sparse node to recover its places.

With resident proposals the same six writes made zero device reads and
hashed 1, 1, 2, 512, 0 and 0 source pages on each build with no diff
mask. The mixed [stream_relatives](../../lib/test/ostore_test.c) case
used the same prepared plan on both builds. It visited four positions
once each, including two discards, checked one data page, hashed one
source page and read four leaf and eight upper node copies. Its 12
device reads requested 13 pages on each build.

Temporary counters covered `dev_read` calls and pages including prefetch,
`copy_ok` attempts by level including the prefetched first copy, data
hashes in `pages_gather` and `block_whole`, source page hashes in
`src_hash` and positions in `tx_position`. No read counter was added to
the running system.

## Memory

Host sizes were unchanged. The store is 2,942,984 bytes including the
20,480-byte scratch block and 4,096 bytes of relative places. The plan
is 5,152 bytes. Each private leaf remains 168 bytes. The change adds
no allocation or list of places.

With the guest's AArch64 flags and Clang `-fstack-usage`, the frame for
`ostore_stage` stayed at 800 bytes and `tx_install` at 96. Adoption went
from 368 to 336 bytes. The old `check_leaf` used 48 bytes. The new shared
`tx_propose` uses 64 bytes while marking places, then releases its frame
before branching to `tx_install`. These are individual frames. The
measurements do not establish peak stack use or latency.
