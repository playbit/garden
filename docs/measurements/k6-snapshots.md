# 2026-11-09, K6, snapshots in the pool and the root in the meta page

docs/snapshots.md 7, acceptance 4. Apple M5 Max, macOS 27.2, the Garden
image nested under Virtualization.framework, a 4 KiB host page, four
CPUs, fresh sparse store images on APFS. "Before" is K4 step 5's and
K5's rows (k4-step-5-numbers.md, k5-steps-2-4-page-revisions.md), where
the same measurement exists, else the base of K6 (`2f704d5`); "after" is
the head of K6, one or two runs. A snapshot's cost is as the cell sees
it with `CNTVCT_EL0`; the `REVISION`'s and the cross-Garden times are
the host's clock on the consoles.

| Measurement | Before | After |
|---|---|---|
| a snapshot mapping of 1 block, the writer holding the block (the copy) | 734 to 1,033 µs: a 2 MiB read and 512 hashes into a unit of its own | 110 to 133 µs: a memslot and a 2 MiB copy, which the first store would pay |
| the same, the writer's handle closed (shared) | the same | 71 to 84 µs: the memslot |
| the same, nothing mapping the block (from the drive) | the same | 767 to 1,127 µs: the read, once, into a unit that then serves live mappings |
| a snapshot mapping of 32 blocks, the three paths | 54,000 to 79,178 µs | 2,414 to 2,598 µs; 1,249 to 1,445 µs; 26,304 to 28,149 µs |
| `apps/pages`'s snapshot of block 0 after 1,000 one-page commits | 739 µs | 109 to 118 µs |
| `REVISION` after a commit, `apps/revision` with `apps/revreader`, over nine | 818 µs (K5) | 740 to 3,201 µs, the runs with two 10 ms outliers at the top |
| a direct pull, 1,000 entries apart | 36,452 and 32,234 µs (K4) | 45,109 and 43,581 µs from OPEN to the commit |
| a direct pull, 10 apart | 7,843 and 19,257 µs (K4) | 13,915 and 6,367 µs |
| a pull through the owner's runtime, 1,000 apart | 33,419 and 40,924 µs (K4) | 47,324 and 57,032 µs from OPEN to the last ACK |
| a pull through the owner's runtime, 10 apart | 19,418 µs (K4) | 25,523 and 23,990 µs |
| an idle pull through the owner's runtime (the roots equal) | about 13 ms (K4), four snapshot mappings of it | 11,348 to 15,297 µs: one frame of 88 bytes each way, and the snapshots about 0.2 ms of it |
| a commit on one Garden to the program's notice on the other, `apps/kvrbench` loaded while linked | 30,035 µs (leader's side) and 53,430 µs (follower's) (K5) | 11,820 and 33,955 µs |
| what the replicator opens at a `REVISION` | a snapshot of the whole store, a `kv_open` and the tree's meta entry | nothing: the root entry of the meta page its watch maps |
| the pool's units with the replicator watching every space, no owner running: 6 spaces (1 tree store), 26 spaces (10 of them tree stores) | by K4's rule a unit per watch beside the cells' own: 10 and 30 | 6 and 26 units hold blocks: one per watched space, the two system cells' own heaps and stores among them, shared with their watches; 2 shadows, the heaps' headers written at boot |
| the same, a tree store's owner running beside (`apps/journal` staying) | a unit more per block the owner maps | no unit more, two shadows more: the owner maps its store WRITE, so the watch maps a copy of block 0, retaken at every `REVISION` remap, and its heap's header write takes the other; once the owner exits, the copy takes over as the block's unit and the watch shares it |

What to take from it: a snapshot of a loaded block costs its memslot,
about 40 µs, and the copy of 2 MiB only when the owner is writing, where
it cost a read and 512 hashes per block whatever the owner did; the
reads are gone from the replicator's watches and `REVISION`s, so a
change reaches the other Garden's program in 12 to 34 ms where it took 30
to 53. The pulls themselves cost what they did, since their time is the
link's round trips through two console ports and the owner's ACKs, not
the snapshots: an idle pull's 12 ms is one frame each way, which K4
laid at the snapshots' door and K6 shows is the transport. Acceptance
1's millisecond for 32 quiet blocks is missed at 1.3 ms, 32 memslots,
and stands as missed.
