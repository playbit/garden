# 2026-12-15, commit preparation and independent progress

Two experiments informed [step 7c](../persistent-memory.md#remaining-work-in-7c).
Both used temporary instrumented images on a shared M5 Max, macOS 27.2,
16 KiB host pages, Linux 7.3.3, 4 KiB guest pages, four vCPUs, EL0
without nesting. Fresh incognito boots, 2 GiB guest, alternating order.
These are observations on fixed workloads with disjoint writers.
The [current implementation](bedrock-publication.md) still holds the lock.

Two cells running a variant of [spacedirt](../../tests/spacedirt.c)
share a Space. One commits 1,024 blocks with SYNC. Block zero coordinates the cells.
The writer changes a word in every 4 KiB page of the other 1,023 blocks.
At commit, 513 blocks have spilled. A peer pins the old block zero and
repeatedly commits one word in its own Space without SYNC. Count successful
peer publications inside the large operation. Exclude setup and the final
durability wait. The cells check block tags, the old snapshot and REVISION.

## Who can use the publisher?

On Dec 14 at `8c75246a` the locked control spent 454.50 ms encoding
resident blocks and 449.21 ms adopting earlier spills, including path
work. Decision took 0.042 ms and applying marks and switching roots
took 0.018 ms. Releasing the mutex every 16 replacements and giving a
waiter a turn reduced the longest hold from 916.84 ms (872.03–961.65)
to 28.29 ms (28.03–28.56). Medians of two boots each. Both kept the
publisher occupied throughout. Neither let a peer commit finish.

On Dec 15 at `5e6d69e9` the experiment closed writable grants, then
encoded residents and verified spills before taking the publisher.
It released the mutex every four edits. With handoff it waited for
another acquisition when contended, with a 1 ms timeout. The timeout
was an experimental control. The store scratch still had one user at a time.

Medians across boots, times in ms, ranges in parentheses. Holds include
descheduling. The peer gap includes both margins from admission to
publication. An earlier grow supplied work for a flush requested at entry.
The last column includes the wait for the large commit's own durability.

| Variant | Boots | Longest hold | Peer publications | Longest peer gap | Older flush complete | Through SYNC |
|---|---:|---:|---:|---:|---:|---:|
| Locked | 4 | 896.59 (857.35–987.56) | 0 | 896.59 | 919.04 | 919.10 |
| Prepare first, bare unlock and relock | 2 | 15.52 (15.30–15.74) | 0 | 852.95 | 870.22 | 870.26 |
| Prepare first, handoff | 4 | 15.54 (15.28–15.65) | 289 (201–341) | 15.99 | 34.92 | 975.12 |

Only handoff let the older flush finish before publication here. With all
1,024 blocks forced out before timing, the median through SYNC rose from
1,053.70 to 1,408.91 ms over four pairs. An initial pilot retained a
clean frame and failed the eviction check. Only corrected runs count.

Two continuous writers each committed 64 dense blocks 16 times. In four
pairs the median combined time was 2,056.83 ms (2,017.75–2,083.97)
locked and 2,068.50 ms (2,053.79–2,187.64) with handoff. Both finished.
With handoff the writers alternated all 32 publications. This shows
interleaving. It establishes neither a latency bound nor higher throughput.

## Verification

The mixed run moved 262,656 spilled data page checks and 261,121 source
page hashes ahead of the publisher. Total work on those pages stayed
the same. In a separate sparse case with one word per block, forcing
all blocks out incurred 1,024 extra checked node reads to recover places
during installation. The median from plan entry through cleanup was
8.75 ms over two boots.

A smaller experiment inspected only existing spills before closing
grants. On the mixed workload the longest hold fell from 1,115.77 ms
(1,078.84–1,152.69) to 540.28 ms (535.66–544.89) in two separate
pairs. Resident encoding still occupied the publisher.

A rewrite of the same position invalidated an earlier inspection even
with the same committed root and pending count. A different test damaged
whole-extent data after verification. Installation succeeded. The test
cancelled before publication and the next inspection detected the damage.
Exclusive ownership alone cannot close that interval. The guest trials
also assumed stable frames and did not exercise arbitrary reclamation,
competing writes to the same Space or teardown between batches.
