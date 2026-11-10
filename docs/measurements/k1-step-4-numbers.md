# 2026-11-08, K1 step 4, the key-value store's numbers

`apps/kvbench` (docs/kv.md 8, acceptance 5), each number as the cell sees
it with `CNTVCT_EL0`, the blocks from `sv`'s commit lines. Nested
virtualization under Virtualization.framework, a 4 KiB host page, four
CPUs, the store on a sparse image on APFS with full synchronization, the
kernel with `thp_anon=2M:always`. One run, in a store of its own, 10,000
entries of a 16-byte key and a 32-byte value, then 100 MiB of 4,080-byte
values, one run page each.

| Measurement | Result |
|---|---|
| 10,000 small entries put and `kv_commit`, one transaction | 1,806 µs: 180 ns per put |
| its `cell_commit` with `SYNC` | 11 ms, 1 block: the whole store fits block 0 |
| one small put and `kv_commit`, a transaction of its own | 389 µs: the first store to block 0 after a `cell_commit` reopens its window, 190 to 320 µs (m2-step-9-write-protection.md); the tree work is the 180 ns |
| `cell_commit` after that one transaction, without `SYNC` | 1,616 µs, 1 block |
| `cell_commit` after one such transaction, with `SYNC` | 14 ms, 1 block |
| 1,000 small transactions, each one put and `kv_commit` | 12,508 µs: 12.5 µs each, the path of three pages copied every time, since each transaction starts a new in-place bound; the frontier moved 3,029 pages |
| `cell_commit` after the 1,000, with `SYNC` | 21 ms, 7 blocks: six of the frontier's and block 0 |
| bytes written per logical byte, the 1,000 | 7 × 2 MiB for 48,000 bytes: 306 to 1. 256 of it is the three 4 KiB pages a transaction copies; the blocks add the rest. One transaction of 1,000 puts is one block |
| `kv_get` of a present key, over 100,000 | 166 ns |
| a scan of 11,002 entries | 487 µs: 44 ns per entry |
| `kv_fork` | 434 µs and 0 pages: the time is block 0's window reopening after the `cell_commit` before it |
| 100 MiB of 4,080-byte values put and `kv_commit` | 100 ms: 3.9 µs per put, the 4 KiB copied into a fresh page; the store 58 blocks after |
| its `cell_commit` with `SYNC` | 111 ms, 53 blocks: 106 MiB hashed and written, about 1 GB/s |
| half of them deleted and `kv_commit` | 15 ms; its `cell_commit` 2 blocks, the leaves copied once each and block 0 |
| `kv_compact` with 50 MiB live | 67 ms: 58 blocks before, 84 after, 57 of them free; the 26 blocks written are the live runs, leaves and branches |
| the compaction's `cell_commit` with `SYNC` | 72 ms, 28 blocks |
| `cell_kv_close`, then `cell_space_open` and `cell_kv_open` of the 84-block store | 135 ms: the eager map of every block, 1.6 ms a block (m2-step-7-numbers.md: 1 ms a block when the pool still has the pages) |
| `kv_verify` of it | 17 ms |
| the run | 636 ms wall, 443 exits |

What to take from it: the tree is cheap and the block is the unit that
costs. A put is 180 ns in a transaction and a get 166 ns; a transaction
of its own copies its path, 12 µs and three pages, and the first store
to a block after a `cell_commit` is a 300 µs exit, so small transactions
want batching behind one `cell_commit`, which is what decision 5 of
docs/kv.md is for. A `cell_commit` is 11 ms of `fsync` plus 2 ms a block,
and a compaction copies every live page past the frontier at about
750 MB/s and then commits them all.
