# 2026-11-08, K2 step 4, the tree's numbers

`apps/kvtbench` (docs/kvt.md 7, acceptance 4), each number as the cell
sees it with `CNTVCT_EL0`. Same machine and image as K1 step 4: nested
virtualization under Virtualization.framework, a 4 KiB host page, four
CPUs, the store on a sparse image on APFS. One run; a plain store and a
tree at branch factor 32, 10,000 entries of a 16-byte key and a 32-byte
value each, then 1,000 more as transactions of their own.

| Measurement | Result |
|---|---|
| 10,000 entries into the map, one transaction | 1,939 µs: 194 ns a put |
| 10,000 entries into the tree, one transaction | 81,629 µs: 8.1 µs a put, 42 times the map's. The leaf's hash, its `kv_put2`, and per level two or three chunk hashes of about 1 KiB with their reads and writes |
| the tree store's `cell_commit` with `SYNC` | 16 ms, 2 blocks |
| 1,000 transactions of one put into the map | 10,099 µs: 10 µs each |
| 1,000 transactions of one put into the tree | 62,041 µs: 62 µs each, the re-chunk's map writes each copying a path in a transaction of their own |
| `kv_get` of a present key, over 100,000 | 125 ns |
| `kvt_get` of a present key, over 100,000 | 166 ns: the prefix and the header |
| `kvt_root_hash` | 1 µs: a seek and a step |
| the tree of 11,000 entries | 3 levels |
| `kvt_verify` of it | 1 ms: every leaf rehashed, every chunk recomputed |
| a diff of two forks 10 entries apart | 20 µs, 246 nodes visited of about 11,400: the ten chunks that differ and the levels above them |
| the merge of the 10 | 950 µs: 95 µs an entry, a put with its re-chunk in a transaction that also reads the clocks |
| a diff of two forks 1,000 entries apart | 52 µs, 1,278 nodes visited |
| the merge of the 1,000 | 11,731 µs: 11.7 µs an entry |
| the run | 292 ms wall, 1,211 exits |

`apps/kvt`: 1,000 entries in two orders under one clock give one root
hash; after edits on both sides the diff lists four differences visiting
270 nodes of two trees of 1,001 entries; merged both ways the roots have
one hash again, which the next boot finds, and the host's time it prints
is the Mac's to the second.

What to take from it: the tree costs the map about 8 µs a put in a
batch, almost all of it the chunk hashes, and gives a diff whose work is
the difference, 246 nodes for 10 entries in 11,000. A merge is a put per
winning entry. The map's own numbers are K1 step 4's.
