# 2026-11-27, store step 4, transactional range discard

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB pages. Virtualization.framework
ran Linux 7.3.3 with 4 KiB pages, four vCPUs and nesting disabled. The KV
tests used disposable disks. The guest had 2 GiB of RAM for the 48-key
test and 4 GiB for the 100 MiB KV benchmarks.

Five pairs of boots compared eager zeroing at `61fac70a` with range
discard. Each boot began from a clone of the same stopped 2 GiB disk
with three live 256 KiB values out of 48. The cell timed compaction and
the table-only synchronous commit separately. The phase counter committed
after the timed interval.

| Operation | Eager zeroing, median (min–max), ms | Range discard, median (min–max), ms |
|---|---:|---:|
| KV compaction | 11.812 (11.498–13.436) | 1.922 (1.319–2.151) |
| Durable table commit | 15.278 (14.236–19.007) | 13.101 (11.844–13.575) |

Each disk started with 521,116 free device pages and verified after
commit with 523,932. The seven-block KV table had six free blocks.
On the 256 MiB disk the table-only commit took the free-page count
from 2,377 to 5,193. Refilling directly reopened with 3,713 free pages.
With a second compaction before refill, the verifier counted 5,000
pages after that commit and 3,467 after refill and reopen. Both refills
reused three KV blocks. On a disk already
compacted by a writer predating reclamation, the same six KV free
blocks yielded another 2,824 physical pages (520,915 to 523,739).

The 100 MiB KV benchmark dirtied 200 huge blocks in a sibling Space
before compaction. Eager zeroing reached the 256-huge-unit limit and
the cell ended during compaction. Range discard peaked at 227 huge and
two small dirty units. In the revised acceptance run KV compaction took 34 ms
and the synchronous table commit took 45 ms. The table had 84 blocks
and 57 were free. The sibling still held all 200 working writes until
last close. Reopening it found zeros in every one.

## Comparison with main

Three alternating pairs booted the PR base (`77c213e7`) and the revised
image on fresh 2 GiB disks. Both ran the base's 100 MiB `kvbench` workload
with their own KV library and 4 GiB of RAM. The sibling was absent in
both. Each table finished with 57 free blocks out of 84.

| Operation | Base, ms (three boots) | Range discard, ms (three boots) |
|---|---|---|
| KV compaction | 10, 11, 10 | 12, 11, 12 |
| Synchronous table commit | 40, 41, 41 | 42, 41, 44 |

Three alternating pairs with the same C hello binary and 2 GiB of RAM
measured 25.896, 25.529 and 24.114 µs per synchronous NOP on the base
and 24.727, 25.012 and 24.124 µs here. Batched NOPs took 31, 32 and
30 ns on the base and 29, 29 and 30 ns here. The measurements overlap.

## Discard admission at the transaction bound

Two alternating pairs used the same stopped 2 GiB disk with one backed
page in each of 2,048 blocks. The cell timed the syscall alone. On each
boot it requested all the blocks three times, then staged the first
1,024 and requested all the blocks three more times. Each 2,048-block
request returned `SYS_E_FULL` and left the staged set intact.

| Call | Previous admission (`4445b339`), ms | Early refusal, ms |
|---|---:|---:|
| Refuse 2,048 backed blocks, first call on each boot | 222.22–232.56 | 115.21–116.13 |
| Repeat that refusal | 55.12–57.24 | 27.55–28.83 |
| Stage the first 1,024 | 28.33–28.98 | 27.17–29.02 |
| Refuse 2,048 with the first 1,024 already staged | 27.36–28.24 | 0.057–0.078 |

Admission stops reading leaves as soon as backed discards alone exceed
1,024. Dirty blocks that a later range can remove count in the final
check after the scan.
