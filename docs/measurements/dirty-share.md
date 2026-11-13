# 2026-11-13, a slot's share of the block pool's dirty units: tests/hello, the commit rows of tests/kvbench and tests/pages, and a first store to a block never written, before and after

`sv` counts the units of its block pool that hold writes not yet
committed against the slot of the cell whose store found them clean,
up to `SYS_DIRTY_SHARE` of each kind, and discards a space's dirt with
its last capability (docs/m6.md decision 5). On the cell-to-`sv` path
that is: a store that leaves the cell at a window, closed or without a
unit, compares its slot's count with the share before anything else;
the store that makes a block dirty adds one to it; a commit takes one
off for each block it writes. The ring and the doorbell are as they
were.

The usual machine (docs/measurements/README.md): Mac17,7, Apple M5 Max,
macOS 27.2; the Garden image, Linux 7.3.3, 4 KiB host pages, 4 CPUs and
2,048 MiB, nested under Virtualization.framework. Before: `main` at
f6911ef. After: this change on it. The two booted turn and turn about,
in two sittings: the first three boots a side of `tests/hello` (with
`incognito=1`), `tests/kvbench` and `tests/pages`, the second five a
side of `tests/kvbench`, `tests/pages` and `tests/evict` (with
`incognito=1`); `tests/kvbench` and `tests/pages` each on a store image
of its own, fresh, every boot. The load average was 2.8 to 3.8. A range
is over the boots.

| Measure | Before | After |
|---|---|---|
| `tests/hello`, sync, ns per round trip | 30,789 / 30,916 / 29,780 | 31,785 / 29,753 / 29,742 |
| `tests/hello`, batched, ns per op | 33 / 33 / 32 | 34 / 33 / 31 |
| `tests/kvbench`: `cell_commit` after one small transaction, without `SYNC` | 320 to 425 µs | 318 to 393 µs |
| the same, with `SYNC` | 8 to 10 ms | 8 to 10 ms; 19 in boot 1 |
| the small load's `cell_commit` with `SYNC` | 12 to 13 ms | 10 to 15 ms; 24 in boot 1 |
| `cell_commit` after the 1,000 small transactions, with `SYNC` | 19 to 24 ms | 21 to 23 ms; 28 in boot 1, 60 in one other |
| the big load's `cell_commit` with `SYNC` | 96 to 112 ms | 97 to 103 ms; 118 in boot 1 |
| the compaction's `cell_commit` with `SYNC` | 53 to 61 ms | 51 to 57 ms; 65 in boot 1 |
| `tests/pages`: a commit of one page of block 0, the mean of 1,000 | 343 to 399 µs | 349 to 390 µs; 459 in boot 1 |
| `tests/evict`: a block never written, its first access a store: the store | 181 to 188 µs | 182 to 191 µs |
| the same, a load | 145 to 154 µs | 147 to 158 µs |

The `tests/kvbench` and `tests/pages` ranges are over eight boots a
side, `tests/evict`'s over five. The after column's first boot of the
first sitting had every row of `tests/kvbench` and `tests/pages`
higher than any other boot of either build, by a fifth to twice, the
host's load at that moment; its `tests/hello` was 31.8 µs. Its rows are
given apart, as is one row of one other boot. Without them the two
columns are the same spread.

What to take from it: nothing moved. The round trip is untouched by
construction: no op of the ring looks at the share. A first store to a
block compares one count with the share and walks the pool's units only
when the share is full; the store that makes a block dirty adds one to a
count, and the commit takes it off again, a few loads and stores beside
a store's 180 µs exit and a commit's hundreds of microseconds. Not
measured: a store refused at the share, which ends its cell; a space's
discard at its last capability, a walk of the pool's 1,024 units and a
release of each dirty one, which `tests/hoard` does for 256 at a cell's
end; a Raspberry Pi 5.
