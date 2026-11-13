# 2026-11-13, a whole revision of a small unit writes the pages it lacks from zeros: apps/kvbench, apps/kvtbench, apps/pages and apps/revision before and after

A whole revision of block 0 read all 2 MiB of the small unit to write
it, the pages the host had none for among them (sv/store.c,
`tx_write_whole`). That read maps the host's zero page there. A cell's
next store to such a page then has the host copy it, an invalidation
that every VM of `sv`'s hears, and KVM, whose fault saw the invalidation
go by, faults the page a second time (arch/arm64/kvm/mmu.c,
`kvm_s2_fault_map`, `mmu_invalidate_retry`). Now a whole revision writes
those pages from a buffer of zeros and reads only the pages `held` has a
bit for. A block without `held`, a huge unit or a snapshot of a cell's
RAM, is one write as before. The bytes on the drive are the same.

The usual machine, 4 KiB host pages, nested; the Mac shared with other
sessions, the load average 6 to 9. Before is main at db7a50c, after is
this change; the two builds were booted turn and turn about in one
sitting, each boot on a fresh store image of its own. A range is over
the boots.

## apps/kvbench

Six boots a side. The 10,000 small entries' `cell_commit` makes a whole
revision of block 0, about 290 pages held, and the 1,000 transactions
after it fill the rest of the block.

| what | before | after |
|---|---|---|
| 1,000 small transactions, a put and `kv_commit` each, no `cell_commit` between | 23.9 to 24.8 ms | 19.0 to 20.3 ms |
| 10,000 small entries put and `kv_commit` | 9.2 to 9.7 ms | 9.3 to 9.6 ms |
| one small put and `kv_commit`, after a `cell_commit` | 0.68 to 1.02 ms | 0.60 to 0.95 ms |
| `cell_commit` after it, without `SYNC` | 383 to 435 µs | 365 to 437 µs |
| `kv_get` of a present key | 208 to 250 ns | 208 to 250 ns |

One after-boot was slow in every row and is left out of the ranges: the
1,000 in 22.5 ms, the 10,000 in 11.3 ms, the one put in 1.15 ms and its
commit in 813 µs.

The 1,000 transactions are 4.5 ms faster, about 4.5 µs a transaction.
The counts are from the investigation that found the cause, a debug
kernel with counters added to KVM, not in the tree: of the 1,000's 446
stage-2 faults, 216 were the second fault of a page the commit's read had
given the zero page, with 216 invalidations that hit a memslot and
removed nothing; reading only the pages held left 230 faults and no such
invalidation. The 230 left are the first touches of the block's fresh
pages, about 23 µs each nested. The other rows make no whole revision
before the pages they touch, and are unmoved.

## apps/kvtbench, apps/pages, apps/revision with apps/revreader

Three boots a side. `kvtbench` makes 15 whole revisions; its rows are
unmoved, the 1,000 transactions of one put into the map 17.3 to 17.9 ms
before and 17.6 to 18.4 after, since its map's block 0 has no whole
revision before them. `pages` and `revision` make none (`sv`'s store
line at the end: 0 revisions whole), so this change does not run in
them: `pages`' commit of one page was 369 to 373 µs before and 374 to
378 after.

## A fragmented block 0

A whole revision is now a write per run of pages held or not, where it
was one write; a revision of more than 256 changed pages has at most 511
runs. An app made for the measurement and not kept came near that:
block 0 with two pages of every three written, 342 pages, so that each
of its 20 commits is a whole revision of 341 runs, then a store to each
of the 170 pages between, which the commit's read had put on the zero
page before. Three boots a side, 20 commits a boot.

| what | before | after |
|---|---|---|
| `sv`'s commit line, a whole revision of 341 runs: median, range | 1.27 ms, 1.20 to 1.62 | 1.37 ms, 1.25 to 1.68 |
| `cell_commit` of it, the mean of a boot's 20 | 3.42 to 3.52 ms | 3.68 to 3.91 ms |
| a store to a page between, after the commit, the mean of a boot's 170 | 54 to 55 µs | 30 to 33 µs |

The 340 writes more cost about 0.1 ms in `sv`, 0.3 µs each, and up to
0.4 ms in the cell's commit. They are repaid within the cell's first 5
to 18 stores to pages between: each such store is a single fault now,
about 23 µs less.
