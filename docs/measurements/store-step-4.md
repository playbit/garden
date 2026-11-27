# 2026-11-26, store step 4, eager-zeroing experiment

These runs compare the original bitmap-only compactor with the eager-zeroing
prototype. The implementation uses transactional range discard. Its timings
and quota results are in [the range-discard measurements](store-range-discard.md).

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages. Garden ran on Linux
7.3.3 with 4 KiB pages under Virtualization.framework, four vCPUs, 2,048
MiB, nesting disabled. The baseline used `ed39fb48`.

`tests/kvreclaim.c` wrote a different nonzero byte for each of 48 values,
64 pages per overflow run. It committed the fill, then deleted all but keys
0, 16 and 32 and committed again. Each boot checked the length and every
byte of each expected value and the absence of every deleted key. The table
occupied seven logical blocks throughout the following measurements.

| Stopped after | KV free blocks (2 MiB), both builds | Baseline device free pages (4 KiB) | Eager-zeroing device free pages (4 KiB) |
|---|---:|---:|---:|
| Fill | 0 | 521,065 | 521,065 |
| Delete 45 keys | 0 | 521,116 | 521,116 |
| Compact in RAM, commit only the heap, exit | 0 on reopen | 521,116 | 521,116 |
| Compact again and commit the table with SYNC | 6 | 520,915 | 523,932 |
| Reopen and put back 22 deleted keys | 3 | 520,660 | 522,452 |
| Reopen and read back | 3 | 520,660 | 522,452 |

The counts come from `kv_stat` in the cell and `_build/storeverify` on
the stopped 2 GiB disk. The verifier counts all allocations, including
the object store's nodes. Durable compaction used 201 more device pages
on the baseline and returned 2,816 pages (11 MiB) with eager zeroing. The refill
used 1,480 of the available pages with eager zeroing.

Five alternating pairs of boots started from filesystem clones of the
same stopped disk after the interrupted compaction. The guest counter
timed `kv_compact` and `cell_commit` with `SYS_COMMIT_SYNC` separately.
The latter included the table and the heap's phase counter.

| Operation | Baseline median (min–max), ms | Eager-zeroing median (min–max), ms |
|---|---:|---:|
| Compact | 0.910 (0.790–1.163) | 9.456 (8.780–9.634) |
| Durable commit | 11.436 (10.507–13.423) | 11.544 (11.392–12.141) |

On a disk already compacted and committed by the baseline, eager zeroing raised
the free-page count from 520,915 to 523,739 while the KV free-block count
stayed at six.

In three alternating pairs of `tests/kvbench` boots with a 100 MiB load,
the compacted table occupied 84 blocks, 57 free. Compaction took a median
of 9 ms (9–10) on the baseline and 44 ms (44–45) with eager zeroing. Durable
commit took 39 ms (39–40) and 51 ms (49–51), respectively. The host
verifier counted 481,166 free pages on the baseline and 510,369 with eager zeroing.

On the intermediate build `4b45ff61`, with 3,014 physical pages free on
a 256 MiB disk, the supervisor refused
a seven-block commit. Restoring the source table and committing a small
edit on the same mapping reserved two blocks, wrote two data pages, and
left 3,013 pages free. Reserving all seven blocks again had refused the
same edit before the retry change.

On the same machine on November 27, the 48-key workload on a 256 MiB
disk left 3,506 physical pages free after filling 115 blocks of another
object and exercising its rollback. At `4b45ff61` the compacted KV
table could not commit. With the first zero-block reservation (`6245c4dc`),
durable compaction raised the count to 6,322 (2,816 pages returned).
Refill and reopen verified with 4,842 physical pages free and three of
the table's seven blocks free.

With 3,526 pages free on matching copies, a table-only compaction commit
and a one-byte edit on the same mapping both returned `SYS_E_FULL` at
`4b45ff61`. Build `6245c4dc` committed both and reopened with 6,341
pages free. On a copy filled further to 2,302 free pages, the source owner
restored a refused compaction, committed a small edit and left 2,301 free.

With 2,397 free pages, charging each clear separately at `6245c4dc`
still refused the table-only compaction and a subsequent one-byte edit.
Counting the common parent once committed both and reopened with 5,212
free pages. In the permanent test, 2,377 pages free rose to 5,193
at compaction and settled at 3,713 after refill and reopen. The test
commits the heap phase counter separately from the compacted table.

On the 256 MiB init cache fixture with 2,852 free pages, 48 cached
binaries and three pins, `garden collect` deleted 45 binaries in 22.2 ms.
A subsequent pin survived halt and reboot. The stopped disk verified
with 5,825 pages free.
