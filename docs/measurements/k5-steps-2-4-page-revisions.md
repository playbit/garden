# 2026-11-09, K5 steps 2 to 4, page revisions before and after

docs/revisions.md 7, acceptance 3. Apple M5 Max, macOS 27.2, the Garden
image nested under Virtualization.framework, a 4 KiB host page, four
CPUs, the store a fresh sparse image on APFS. "Before" is the merge base
`7dfa4db` (K5 step 1: version 2 with whole revisions hashed by the page,
which cost what M2's did, the table of k5-step-1-format-2.md), built in
a worktree of its own and run the same day, with K2's and K4's numbers
where the base has none; "after" is the head of step 3 with its review's
fixes, `1391ab2`. Each cell's number is as the cell sees it with
`CNTVCT_EL0`; the commit line's and the `REVISION`'s are the host's
clock. One run before, one or two after.

| Measurement | Before | After |
|---|---|---|
| a commit of one page in a block, bytes written | 2,097,152: the whole revision | 24,576: the page, the head and the four slots of hashes, in one write |
| the same in time: `apps/bench`'s `COMMIT` of 1 block without `SYNC` | 1,615 µs (1,490 to 1,880 over K5 step 1's runs; 1,164 at step 2's head) | 388 to 422 µs, two runs; the store's own part about 200 µs by the commit line |
| `apps/pages`'s thousand one-page commits, the flushes among them | no such app at the base: a whole revision a commit | 1,541 to 1,603 µs each |
| `apps/kvtbench`: 1,000 transactions of one put into the tree | 113 µs each (K2 step 4 had 62) | 95 µs each: in the cell's memory, which K5 does not touch |
| the tree store's `cell_commit` with `SYNC`, 2 blocks | 13 ms (K2: 16) | 12 ms: 546 pages in 1,663 µs by the line, the rest the flush |
| `REVISION` after a commit, `apps/revision` with `apps/revreader`, over nine | 4,536 and 5,459 µs (K4 step 5) | 818 µs |
| a commit on one Garden to the program's notice on the other, linked, `apps/kvrbench` loaded into each while linked | 29,004 µs (K4 step 5) | 30,035 µs for a commit on the leader's side; 53,430 µs on the follower's, whose hint waits for the leader's round; the pulls through the runtime 39,533 and 45,906 µs from OPEN to the last ACK (K4: 33,419 and 40,924) |
| `apps/bench`: `COMMIT` of 32 blocks without `SYNC` | 49,038 µs | 50,356 and 51,177 µs |
| `COMMIT` of 32 blocks with `SYNC` | 68,056 µs | 69,060 and 73,601 µs |
| fill 64 MiB, a space: 32 first stores, each with the shadow's copy | 27,085 µs | 43,849 to 68,336 µs: the copies onto units the host faults in |
| first store to each of 32 blocks after a commit | 8,974 µs | 10,479 to 11,234 µs: the shadow's copy about 60 µs a block |
| `COMMIT` of 256 blocks with `SYNC`, every page changed | 405,442 µs | 443,038 to 513,586 µs: 222 shadows copied and compared before the hashing such blocks need, 34 blocks hashed without one, the pool being 512 units |
| `SPACE_MAP` of 32 blocks, read and hashed | 73,564 µs | 41,105 to 50,760 µs |
| `SPACE_MAP` of 256 blocks, read and hashed | 448,561 µs | 410,729 to 560,193 µs |
| a block read back after 1,000 one-page commits: `apps/pages`'s snapshot of block 0 | 1,033 µs for a whole revision, one read of 2 MiB and its hash (K4 step 5, a snapshot of 1 block) | 739 µs: the head, the hashes and six runs of pages, eight reads of 72 KiB for the 13 pages the block holds, and the 512 hashes of the verify |
| the shadow's cost per dirty block | | about 60 µs on a pool unit used before; several hundred µs on one the host has not faulted in yet, which is the host's page faults, not the copy |

What to take from it: a commit of one page writes a page and a manifest
where it wrote 2 MiB, in a quarter of the time, and a `REVISION` reaches
a reader in under a millisecond where it took four; a block changed
everywhere costs what it did plus the shadow's copy and compare, about
100 µs; a block read back from a revision spread over six extents costs
its verify, the 512 hashes, not its eight reads. The shadow's copy on a
unit the host has not touched is the host's faulting, which a warm pool
does not pay; the pool holds as many mappings as it did, since a mapping
takes a shadow's unit when it must. Across two Gardens the path is the
round trips, and the number is K4's.
