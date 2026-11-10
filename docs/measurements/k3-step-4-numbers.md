# 2026-11-08, K3 step 4, the sync's numbers

`apps/kvsyncbench` (docs/kvts.md 7, acceptance 4), each number as the
puller's cell sees it with `CNTVCT_EL0`, from its first frame out to the
last one in and the pull's commit. Same machine and image as K1 step 4:
nested virtualization under Virtualization.framework, a 4 KiB host page,
four CPUs, the store on a sparse image on APFS. A tree at branch factor
32 of entries with a 6-byte key and a 32-byte value: 10,000 written and
pulled as a snapshot by an empty peer, then 10 more and a pull, then
1,000 more and a pull. Two cells in one Garden over the boot Channel
(`./run.sh fork=1 _build/apps/kvsyncbench.bin _build/apps/kvsyncbench.bin`),
then two Gardens on the Mac through `garden link`, each a `vzrun` with a
gateway and the bench, the bytes crossing two console ports, two Unix
sockets and `garden`'s copy loop. One run each.

| Pull | Over the boot Channel | Through `garden link` |
|---|---|---|
| the snapshot of 10,000 entries | 2 frames and 850,100 bytes in, 2 frames and 68 bytes out, 2 round trips, 153,805 µs | the same frames and bytes, 163,443 µs |
| 10 entries apart | 6 frames and 9,357 bytes in, 7 frames and 132 bytes out, 7 round trips, 1,041 µs | 5 frames and 6,340 bytes in, 6 and 124 out, 6 round trips, 1,524 µs |
| 1,000 entries apart | 45 frames and 96,345 bytes in, 46 frames and 824 bytes out, 46 round trips, 25,216 µs | 42 frames and 93,224 bytes in, 43 and 780 out, 43 round trips, 28,638 µs |
| the link's own count | | 949,720 bytes one way, 1,028 the other, 198 ms from the connection to both cells' exits |
| the instances | one boot, two cells | each `garden boot` up in about 230 ms; the bench cells 447 and 211 ms wall |

The two columns differ in frames because the two runs are two trees:
the chunk boundaries follow the hash key, which is the store's, so the
same entries chunk differently in `_build/store.img` and in `a`'s store,
and the frames follow the chunks that differ.

What to take from it: a pull's work is the difference. Ten entries in
10,000 cost 6 frames and 9 KB, a thousand 45 frames and 96 KB, each
frame a round trip since one request is outstanding at a time
(docs/kvts.md decision 8). The snapshot's 154 ms are mostly the puller's
10,000 tree puts (K2 step 4: 8 µs each) and the 210 messages of
`SYS_MSG_MAX` that carry 850 KB; the link adds about 10 ms to it and
about 80 µs to each round trip of the small pulls. A port, a socket and a
copy loop between two Gardens cost the sync a tenth; the engine is the
same code on both sides of the link as beside itself.
