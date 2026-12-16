# 2026-12-15, three experiments on streaming commits

These are separate local prototypes for [project §6, item 10](../project.md#6-milestones-after-m0).
Each tested one part of the [editor save](../persistent-memory.md#streaming-one-atomic-commit).
None combined the ownership, scheduling and capacity changes or tested
power cuts through their combined operation. Use [7c.1](leaf-installation.md)
as the baseline for integrating them.

## Space ownership

The prototype on `c024e19e` used a 32-bit word in existing Space object
padding. It froze the whole set, staged private leaves with rewrite
capacity and still verified at adoption. A host ring test paused one
commit after its first edit. A disjoint commit could finish or cancel.
An overlapping request waited without claiming a subset.

With one frame of each kind, the test forced eviction on both sides of
the cursor, reloaded a block read-only and added a holder of a Space
being retired. Bedrock returned BUSY. Rollback read no device pages.
Available capacity was unchanged and both rewrites recovered
their exact reserved ranges. The test also exercised deferred grants,
last close, stop and slot reuse. The publisher stayed at 664 bytes
and its plan at 5,152. The AArch64 frame of `space_commit_decide` grew
from 272 to 1,520 bytes. Peak stack across callees remains to be measured.

## Voluntary handoff

The handoff and ownership guests ran on a shared M5 Max, macOS 27.2,
16 KiB host pages, four vCPUs and 2 GiB RAM, Garden Linux 7.3.3,
4 KiB pages, EL0 without nesting. The handoff study used the earlier
[preparation experiment](commit-preparation.md) with disjoint writers.
One saved 513 spills and 511 resident blocks, breaking every four edits.
The other repeatedly saved one word. A prior grow supplied flush work.

Medians over four boots per policy, with alternating order. Count peer
publications before the large publication. Gaps include both margins.
The last column includes the large writer's own durability wait.

| At a batch boundary | Peer publications (range) | Longest gap | Flush finished before publication | Large SYNC |
|---|---:|---:|---:|---:|
| Unlock and relock | 0 (0–1) | 867.19 ms | 0/4 | 918.26 ms |
| Yield on contention | 0 (0–0) | 864.10 ms | 0/4 | 887.45 ms |
| Wait for a contended acquisition | 359.5 (229–547) | 15.37 ms | 4/4 | 920.12 ms |

With voluntary handoff the earlier flush began at 27.29 ms and finished
at 45.77 ms, both medians. All 6,316 contested breaks across the main
and follow-up trials saw another slow acquisition. Which thread wins
and how long it waits remain open. Four continuous writers delivered
15.98 commits/s with bare reacquisition and 15.80 with handoff.
Single-cell synchronous Hello medians were 1,105 ns in both builds.
With two simultaneous Hello cells the median paired synchronous cost
rose 5% over eight pairs, even though neither cell volunteered.

## Volume growth and the editor

A separate overlay on `c024e19e` kept the lock through publication.
On Apple silicon, macOS 27.2, four vCPUs and 2 GiB guest RAM, it
accepted 1,025 checked writes, 1,025 backed discards and mixed changes
across Spaces. A separate 4,100-write sparse save across four Spaces
grew the volume from 8 to 16 GiB with promises outstanding.

One SYNC covered 1,536 dense image blocks, the project and a new
thumbnail, plus retirement of the old thumbnail. The fixture saw 11,262
evictions. It checked both ends of every 4 KiB page in the live and
pinned images. Closing the reader after SYNC returned exactly 786,432
pages. Offline verification agreed with the final free count. The
longest publication held the lock for **1,542,901 µs**.

A synthetic volume with 56,153 of 65,536 pages free could not place
two seven-page runs in distinct extents. Doubling allowed the retry.
At maximum volume size a failed path reservation preserved the earlier
placements and promises. The prototype could still grow when a flush
alone would suffice. Test that case separately from fragmentation.
