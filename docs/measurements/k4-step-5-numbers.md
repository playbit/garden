# 2026-11-09, K4 step 5, the replicator's numbers

docs/kvr.md 8, acceptance 6. Same machine and image as K1 step 4: nested
virtualization under Virtualization.framework, a 4 KiB host page, four
CPUs, each Garden's store on a sparse image on APFS. The snapshot and
`REVISION` numbers are `apps/revision` beside `apps/revreader` in one
Garden: the snapshot's as the reader's cell sees it with `CNTVCT_EL0`,
the `REVISION`'s by the host's clock, since the two cells' counters are
not one clock. The pulls are
two Gardens, each a `vzrun` with a gateway, `apps/replicator` and
`apps/kvrbench`, linked by `garden link`; the replicator times a pull
from its OPEN to the store's commit, or to the last ACK through the
owner's runtime, and the time from a commit to the other side's notice
is the host clock on both consoles. One run each.

| Measurement | Result |
|---|---|
| a snapshot mapping of 1 block | 1,033 µs: a 2 MiB read from the image into a pool unit of its own |
| a snapshot mapping of 32 blocks | 79,178 µs: 2.5 ms a block |
| `REVISION` after a commit of about 260 KiB | 4,536 and 5,459 µs on average over nine in two runs, by the host's clock, from the commit's call: the revision's blocks written, then the event; 3.3 ms with one dirty block, 12 ms with several. (The first figure here, 2,588 µs, was two cells' counters subtracted, which are not one clock; corrected 2026-11-09 under K5 step 1. The apps then summed nine delays and divided by ten, printing 4,082 and 4,913; rescaled 2026-11-09 under K5 step 2) |
| a direct pull, 1,000 entries apart, in a tree of 2,000 | 37 frames and 97,300 bytes to the puller, 36,452 µs from OPEN to the commit; the other way 47 frames, 96,815 bytes, 32,234 µs |
| a direct pull, 10 apart, in a tree of 2,010 | 6 frames and 16,079 bytes, 7,843 µs; the other way 4 frames, 9,688 bytes, 19,257 µs |
| a pull through the owner's runtime, 1,000 apart, in a tree of 4,020 | 43 frames and 113,227 bytes, 33,419 µs from OPEN to the last ACK; the other way 34 frames, 105,567 bytes, 40,924 µs |
| a pull through the owner's runtime, 10 apart | 5 frames and 7,177 bytes, 19,418 µs |
| a commit on one Garden to the program's notice on the other, linked | 29,004 µs: the REVISION, the hint, the round, the pull through the runtime, the owner's commit and its ACK |
| an idle pull in a round (the roots equal) | 1 frame and 88 bytes each way, about 13 ms from OPEN to the end, four snapshot mappings of it |
| the link's bytes, 1,000 apart | 97,884 one way and 98,639 the other over the round |

What to take from it: the owner path costs about what the direct path
costs, since the leaves travel once more, through the Memory object, and
the owner's merge transaction is the puller's writer moved to another
cell. A session's fixed cost is its snapshots, a millisecond per block on
each side, which is where an idle pull's 13 ms go and what a smaller
snapshot, of the meta page and the chunks that differ, would cut. Every
commit of a watched space costs the replicator a snapshot of the whole
store to read the root, 2 MiB a block, which a root hash in the meta
page would make free. A change crosses two Gardens and reaches a running
program in under 30 ms.
