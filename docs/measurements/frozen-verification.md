# 2026-12-16, verifying spills before publication

[7c.3](../persistent-memory.md#prepare-each-space), against `92533812`.
Shared M5 Max, macOS 27.2, 16 KiB host pages. Host models with ASan
and UBSan. Garden Linux 7.3.3, EL0 without nesting, 4 KiB guest pages,
four vCPUs, 2 GiB, fresh incognito stores. Other builds ran throughout.
Host load averages exceeded 200. Use the counts to compare work.
These times include descheduling.

## Which copy survives eviction?

In the [ring model](../../bedrock/test/ring_test.c) give the writer
one frame of each kind, change page one while borrowing page zero,
then force eviction with another Space. Count device calls and 4 KiB
pages requested during pressure, including prefetch. Repeat after
staging the first edit under the freeze. Finally damage only the two
new node copies in the read buffers.

| Frame | Main | Always check committed base | Check the copy needed |
|---|---|---|---|
| Unstaged | 2 reads, 9 pages | 2 reads, 9 pages | 2 reads, 9 pages |
| Staged | No reads | 2 reads, 9 pages | 2 reads, 3 pages |
| Staged, bad private copies | Dropped | Dropped | Refused, bytes retained |

Main checked the old base while staging. That read disappears when
using the cached node. On an unstaged eviction the existing refresh
path still checks the base before spending credits, including after
rollback. A staged eviction reads the working leaf with second-copy
fallback. The three pages here are specific to this layout. A whole
replacement can cost one 512-page read at eviction. A frame that stays
resident needs neither read. Losing a clean, reloadable frame needs
no new check. Every actual reload still verifies. A failed check of
working data during a freeze also refuses that save, even when a
subsequent read succeeds.

Each resident node gains 24 bytes for its two places and check, 24 KiB
over the minimum pool of 1,024 frames. The allocation and room check
use the size of the node. The pending edit and on-disk v7 pointer are
unchanged.

## Work in a 1,024-block save

Run two copies of [spacedirt](../../tests/spacedirt.c) with the
[independent writer](commit-preparation.md) and an older grow to flush.
The peer pins the previous revision and repeatedly commits a word
in its own Space. Use one word per block or one per 4 KiB page of
blocks 1 through 1,023. Block zero coordinates the cells. Both cases
had 513 earlier spills and 511 resident encodes.

Count only the large writer inside its attempt. Count nonzero source
page hashes, payload page checks and level-one node copy checks
including prefetch. Two boots per case and build, reversing order.
Both builds release and immediately reacquire between edits. The
instrumented images predate the unchanged-leaf shortcut and the
propagation of failed working reads to final admission. All leaves
changed and all reads succeeded in these runs.

| Work | Main dense | Prepared dense | Main sparse | Prepared sparse |
|---|---:|---:|---:|---:|
| Source hashes | 261,121 | 261,121 | 511 | 511 |
| Payload checks | 523,777 | 262,656 | 1,024 | 513 |
| Of those, inside publisher | 523,777 | 0 | 1,024 | 0 |
| Leaf node copies checked | 1 | 0 | 1,024 | 1,025 |
| Of those, inside publisher | 1 | 0 | 1,024 | 512 |
| Publisher through cleanup, ms | 5,319–6,298 | 2.57–15.55 | 21.28–71.17 | 6.40–27.39 |
| Largest observed lock hold of writer, ms | 6,299 | 233 | 71 | 100 |

One verified sparse spill still had a cached frame. The other 512
needed a second node check to recover places. Whole extents supply
places by arithmetic. Preparation checks even an unchanged spill on
each attempt. Adoption still checks its exact base and position, then
skips both place inventories. The one-block store model checks zero
adoption reads in that case.

## Family work against 7c.1

Run [stream_relatives](../../lib/test/ostore_test.c) at `fd185c15`
and here. Count from changing resident block 17 through consuming the
published edits. Include the check of spill 620 and the discard of
block 1,400 in both relatives. Exclude loading the original frame and
making the earlier spill. The test holds the old revision through a
flush and checks ownership against recovery.

| Count | [7c.1](leaf-installation.md) | Frozen preparation |
|---|---:|---:|
| Nonzero source hashes | 1 | 1 |
| Payload page checks | 1 | 1 |
| Leaf node copies checked | 4 | 6 |
| Upper node copies checked | 8 | 8 |
| Device reads | 12 | 14 |
| Pages requested | 13 | 15 |

Encoding refills the frame's node before publication. Recovering the
old sparse places for 17 costs one read. The cold spill needs its new
sparse places again after verification, costing the other. Neither
requires a per-edit array of 512 places.

## Hello

Six alternating pairs of uninstrumented images with one Hello cell,
one million synchronous and one million batched NOPs each. Median
and range in ns. Main took 1,146.5 (1,122–1,202) synchronous and
5 (5–5) batched. Frozen verification took 1,150 (1,124–1,191) and
5 (5–6). These runs include the final refusal check. Another
incognito guest ran commit workloads concurrently.
