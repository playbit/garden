# 2026-12-31, clean pool frames given back for the store's own records

The baseline is Garden `33e69e8e0`. The second build, on `2f01b0c23`, lets
a snapshot pin, an edit's record, a record table step and the first block
of a Space [reclaim from the block pool](../m6.md#5-cells-at-run-time), as
a capability table step already could.
Apple M5 Max, macOS 27.2 with 16 KiB pages, Garden Linux 7.3.3 with
4 KiB pages, four vCPUs, EL0 cells without nesting. Every boot used an
incognito store. The Mac was shared and busy, with a load average of 60
to 120.

## What was refused

The pool keeps clean blocks until the machine has no room for one more
unit, then evicts one of its own for each new one. That leaves less than
2 MiB beside what is promised and the 32 MiB kept free. A pin takes 12 to
20 KiB of new pages and a page of edit records 4 KiB. Once those had used
the rest, the next was refused with hundreds of clean units resident.

Block 0 of a Space has units of its own kind, which ask for up to 2 MiB
and could evict only each other. With none of them to evict, a cell that
read block 0 was ended.

## A full pool in one cell

`tests/poolroom` in a 2 GiB guest promises the rest of its share to
Memory it never touches, reads blocks 1 to 499 of a Space and then block
0. It pins three committed revisions of all 500 and writes 200 blocks
between pins.

| | Baseline | With reclamation |
|---|---:|---:|
| Boots that finished | 0 of 6 | 16 of 16 |
| Refused store records a boot | 1 | 0 |
| Refused huge or small units before an eviction, a boot | 535–1,236 | 4,045–4,134 |

The baseline boots end at their first refused pin, so their unit counts
cover less work. With only the store's records reclaiming, block 0 ended
the cell in 5 of 12 boots of this program.

## The source service beside it

A scratch cell filled the pool in the same way in a 1,536 MiB guest with
the gateway and the source service, then took pins and edits until one
was refused or it had 1,530 pins and 300 edits. `garden src import` of a
one-line namespace followed. The source service ended with `cannot map
the committed source store` in 6 of 6 baseline boots, each with four
refused store records, and in 0 of 6 with reclamation. Three of the six
pairs also loaded `tests/hello` after the import. In three more pairs
the load came before it. Both then worked on both builds, since
the start itself reclaims.

These boots ran before block 0 could reclaim. The second build's image
did not match the app's manifest, so its boots reported that they were
not a verified installation, and the baseline's did not.

## Doorbell control

Six alternating pairs of `./run.sh incognito=1 _build/tests/hello.bin`,
one million NOPs a mode a boot, 1,000 a batched doorbell. Median and
range in nanoseconds per operation.

| Mode | Baseline | With reclamation |
|---|---:|---:|
| Synchronous | 1,221 (1,182–1,405) | 1,232.5 (1,185–1,363) |
| Batched | 6.5 (6–8) | 6.5 (6–8) |

Hello reaches none of the changed code. In 16 boots of an instrumented
build in which only the store's records reclaimed, `tests/poolroom`
reclaimed 17 to 62 times a boot. The longest pass under the lock took
1.05 ms. A pass returns [at most 32 units](reclaim-batches.md).
