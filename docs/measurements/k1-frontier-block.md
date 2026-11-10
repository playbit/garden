# 2026-11-10, K1, the frontier's block never marked free

docs/kv.md 4: `kv_compact` no longer marks the block the frontier is in
free (with every root empty it did, and the next pages went into a block
marked free); a put that could add a level past `KV_DEPTH_MAX` fails
first; `root_collapse` takes one step. The compaction gains one bit test,
a put at fewer than `KV_DEPTH_MAX` levels one comparison. Apple M5 Max,
macOS 27.2, the Garden image (Linux 7.3.3) nested under
Virtualization.framework, 4 KiB host pages, every boot on a clone of the
store (`incognito=1`). `apps/kvbench`, `main` at f5553e1 and this change
turn and turn about, three turns; no other `vzrun` or `gmake` ran, but the
load average was 7 to 10 from a stress test that had just ended.

| Measure | Before | After |
|---|---|---|
| 10,000 small entries put and `kv_commit`, µs | 2,019 / 2,063 / 2,051 | 2,060 / 2,009 / 2,037 |
| 1,000 small transactions, each one put and `kv_commit`, µs | 13,883 / 14,883 / 14,600 | 13,863 / 14,752 / 16,751 |
| 100 MiB of 4,080-byte values put and `kv_commit`, ms | 113 / 112 / 133 | 133 / 117 / 118 |
| half of them deleted and `kv_commit`, ms | 15 / 15 / 15 | 15 / 15 / 15 |
| `kv_compact`, ms | 47 / 47 / 44 | 56 / 48 / 48 |
| the compaction's `cell_commit` with `SYNC`, ms | 60 / 56 / 60 | 60 / 57 / 71 |

Each pair of turns overlaps but for one high number on either side, which
a bit test and a comparison do not make: the change costs nothing
measurable here.

After the review of this change (a put and a delete now walk to the leaf
before they ask the allocator for room, so that a refused one grows
nothing), `apps/kvbench` again, `main`'s library and this one turn and
turn about, three turns, the machine quiet: 10,000 small puts 2,206 /
2,092 / 2,017 µs against 2,286 / 2,194 / 2,100; 1,000 small transactions
15,135 / 14,453 / 28,583 µs against 15,548 / 31,401 / 15,227, one
outlier a side; the 100 MiB put 134 / 110 / 110 ms against 127 / 111 /
127; the deletes 15 / 15 / 14 ms against 14 / 14 / 14; `kv_compact` 47 /
47 / 47 ms against 47 / 47 / 43. The order of two calls costs nothing
that shows.
