# 2026-11-10, K1, a page left empty by a delete goes from its parent

docs/kv.md 2: a delete that empties a page now takes it out of its
parent, up the path, and the root collapses until it is a leaf or has two
children. Before, a branch left with one child beside a neighbor too full
to take it stayed (as designed), and the leaf under it then stayed too
when its last entry went: an empty leaf in the tree, which the next
`kv_seek` failed on. Only a delete that empties a page runs new code; one
that does not runs what it ran, with its parent's header read before the
page's fill is looked at rather than after. Apple M5
Max, macOS 27.2, the Garden image (Linux 7.3.3) nested under
Virtualization.framework, 4 KiB host pages, every boot on a clone of the
store (`incognito=1`). `apps/kvbench`, seven boots of `main` at 9bf9e37
and seven of this change, four of each interleaved; each cell the low,
the median and the high.

| Measure | Before | After |
|---|---|---|
| 10,000 small entries put and `kv_commit`, µs | 2,005 / 2,133 / 2,386 | 2,029 / 2,112 / 2,238 |
| one small put and `kv_commit`, ns | 338,791 / 433,916 / 490,500 | 401,000 / 476,750 / 1,002,875 |
| 1,000 small transactions, each one put and `kv_commit`, µs | 13,958 / 14,815 / 15,841 | 13,990 / 14,321 / 15,076 |
| 100 MiB of 4,080-byte values put and `kv_commit`, ms | 111 / 120 / 162 | 136 / 167 / 178 |
| half of them deleted and `kv_commit`, ms | 15 / 15 / 20 | 16 / 21 / 23 |
| `kv_compact`, ms | 46 / 50 / 53 | 50 / 55 / 58 |
| the same 12,800 deletes of every other of 25,600 keys and the commit on the Mac, `-O2`, the best of seven, twice | 4.585 and 4.581 ms | 4.617 and 4.626 ms |

The first seven boots of each were taken while another build and its
runs loaded the machine, and showed the 100 MiB load, the deletes and the
compaction slower after by a tenth to a third, on paths this change does
not touch. Taken again with the machine quiet, four turns of `main`'s
library and this one turn and turn about:

| Measure | Before | After |
|---|---|---|
| 100 MiB of 4,080-byte values put and `kv_commit`, ms | 143 / 150 / 164 / 127 | 159 / 114 / 116 / 121 |
| half of them deleted and `kv_commit`, ms | 15 / 15 / 16 / 16 | 15 / 15 / 16 / 15 |
| `kv_compact`, ms | 48 / 48 / 46 / 62 | 48 / 63 / 49 / 49 |
| 10,000 small entries put and `kv_commit`, µs | 2,182 / 2,017 / 2,118 / 2,097 | 2,057 / 2,074 / 2,035 / 2,125 |

So the table above is the machine's state, not the change: the cell's
numbers are what they were, as the Mac's line says of the deletes.
