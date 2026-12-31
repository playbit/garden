# 2026-12-31, clean pool frames given back for the store's own records

The baseline is Garden `33e69e8e0`. The second build lets a snapshot pin,
an edit's record and a record table step [reclaim from the block
pool](../m6.md#5-cells-at-run-time), as a table step already could.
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

## A full pool in one cell

`tests/poolroom` in a 2 GiB guest promises the rest of its share to
Memory it never touches, reads 500 blocks, then pins three committed
revisions of all of them and writes 200 blocks between pins.

| | Baseline | With reclamation |
|---|---:|---:|
| Boots that finished | 0 of 8 | 8 of 8 |
| Refused store records a boot | 1 | 0 |
| Refused pool units a boot | 34–736 | 3,572–3,630 |

The baseline boots end at their first refusal, so their unit counts cover
less work.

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

## Doorbell control

Six alternating pairs of `./run.sh incognito=1 _build/tests/hello.bin`,
one million NOPs a mode a boot, 1,000 a batched doorbell. Median and
range in nanoseconds per operation.

| Mode | Baseline | With reclamation |
|---|---:|---:|
| Synchronous | 1,258 (1,212–1,273) | 1,240 (1,213–1,264) |
| Batched | 7 (6–7) | 6 (6–6) |

Hello reaches none of the changed code. The time a reclamation takes
under the lock was not measured here. It is the same bounded pass as in
[the earlier entry](reclaim-batches.md), at most 32 units.
