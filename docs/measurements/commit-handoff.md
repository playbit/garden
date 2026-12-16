# 2026-12-16, independent progress during Space preparation

[7c.3](../persistent-memory.md#let-another-writer-finish) on top of
[frozen verification](frozen-verification.md), `128e3380`. Shared Apple
M5 Max, macOS 27.2, 16 KiB host pages, Garden Linux 7.3.3, 4 KiB guest
pages, four vCPUs, EL0 without nesting. Fresh incognito boots in
alternating order. Other builds and guests ran during parts of the
series. Wall clocks include descheduling. These observations on
specific workloads give no latency bound.

## Give a contender a turn

Use the [two-cell workload](commit-preparation.md) on the real COMMIT
path. One cell saves 1,024 blocks with SYNC. The peer holds a snapshot,
increments a word in its own Space and commits without SYNC until it
sees REVISION. Check the old snapshot, tags, the refusal of block 1,025
and the successful publication. Use one word per block for sparse,
one per 4 KiB page for dense, except for block zero used for coordination.

* Mixed uses 2 GiB with 513 spills and 511 resident encodes.
* Resident uses 8 GiB with no spills.
* Spilled uses 2 GiB. A temporary hook evicts the remaining frames
  before timing, just before a grow of a different Space. Confirm all
  1,024 edits were spills. This is forced pressure, separate from the
  natural mixed case.

Count completed peer publications from admission through the end of
preparation. Measure the greatest interval between them with both margins
included. Extend the last interval through the large publication for the
second gap column. Request a flush for the older grow at entry and time
the first nonempty flush start and completion relative to the request.
Early means both happened before preparation ended.

Both images include the same counters and break after the first edit
and every four thereafter. Bare releases and immediately competes again.
Offer waits for a slow winner when contended. Medians across boots in
ms except counts. Parentheses give the range of peer publications.

| Save | Policy | Peer publications | Preparation gap | Gap through publication | Flush start | Flush end | Early |
|---|---|---:|---:|---:|---:|---:|---:|
| Mixed dense | Bare | 0 | 824.68 | 826.63 | 821.14 | 846.53 | 0/4 |
| Mixed dense | Offer | 242.5 (180–278) | 24.55 | 24.55 | 11.64 | 25.18 | 4/4 |
| Mixed sparse | Bare | 0 | 55.83 | 60.98 | 61.11 | 99.02 | 0/4 |
| Mixed sparse | Offer | 309 (295–343) | 2.28 | 5.72 | 3.28 | 18.72 | 4/4 |
| Resident dense | Bare | 0 | 1,095.98 | 1,098.49 | 1,098.82 | 1,165.75 | 0/2 |
| Resident dense | Offer | 549 (495–603) | 17.11 | 17.11 | 22.27 | 39.85 | 2/2 |
| Resident sparse | Bare | 1.5 (1–2) | 91.83 | 91.83 | 97.12 | 158.08 | 0/2 |
| Resident sparse | Offer | 229 (201–257) | 3.37 | 3.37 | 3.92 | 14.02 | 2/2 |
| Spilled dense | Bare | 0 | 929.16 | 931.07 | 931.4 | 946.63 | 0/2 |
| Spilled dense | Offer | 320.5 (157–484) | 34.15 | 34.15 | 1.38 | 33.88 | 2/2 |
| Spilled sparse | Bare | 0 | 12.24 | 20.82 | 20.97 | 59.68 | 0/2 |
| Spilled sparse | Offer | 299 (261–337) | 1.96 | 8.73 | 0.22 | 51.17 | 1/2 |

Every one of the 4,096 contested offers in those 16 saves saw the turn
advance. A volunteer can lose more turns than it gives. In particular,
through SYNC the fully spilled dense save took 38% longer. The mixed
dense median rose 6.5% while its worst observed acquisition fell from
828 to 17 ms.

In the one late spilled sparse run the flush started at 0.22 ms,
preparation ended at 47.28 ms and the flush ended at 56.01 ms, just
after publication. The peer published 261 times. In six additional
boots time the return of the off-lock write too. The flush started at
0.23–10.11 ms, the write returned at 39.90–58.24 ms and reacquiring
and completing took another 0.14–0.57 ms. All six flushes finished
during preparation with 245–439 peer publications. Device work can
consume most of this short window. The first series cannot separate
the cause of that one late finish.

## Where the time went

The first three columns of times are medians. The last three are maxima
over all boots in the row. Preparation includes revocation. Publisher
time runs from plan entry through cleanup and notification. Through SYNC
includes the large save's durability wait. Hold is the longest lock
hold of the saving thread through publication, including the hold that
entered the operation. Wait covers mutex acquisitions overlapping the
attempt through publication, clipped at entry and measured until acquired.
Pause includes the volunteer's wait before competing and reacquisition.
Times in ms, rounded to 0.01.

| Save | Policy | Prepare | Publisher | Through SYNC | Max hold | Max wait | Max pause |
|---|---|---:|---:|---:|---:|---:|---:|
| Mixed dense | Bare | 824.68 | 1.93 | 847.4 | 11.71 | 828.17 | 0.23 |
| Mixed dense | Offer | 890.32 | 1.89 | 902.77 | 13.81 | 17.07 | 4.55 |
| Mixed sparse | Bare | 55.83 | 5.07 | 99.05 | 5.72 | 63 | 0.03 |
| Mixed sparse | Offer | 96.12 | 5.42 | 112.21 | 6.07 | 6.11 | 2.94 |
| Resident dense | Bare | 1,095.98 | 2.51 | 1,165.79 | 10.22 | 1,130.8 | 0.05 |
| Resident dense | Offer | 1,149.97 | 2.37 | 1,165.32 | 11.07 | 29.37 | 11.25 |
| Resident sparse | Bare | 117.59 | 1.93 | 161.8 | 3.7 | 104.79 | 0.24 |
| Resident sparse | Offer | 144.8 | 1.51 | 160.1 | 3.33 | 4.09 | 1.54 |
| Spilled dense | Bare | 929.16 | 1.91 | 946.65 | 9 | 934.18 | 0.01 |
| Spilled dense | Offer | 1,295.5 | 1.83 | 1,307.17 | 28.22 | 34.16 | 20.01 |
| Spilled sparse | Bare | 12.24 | 8.58 | 59.7 | 8.66 | 21.18 | 0 |
| Spilled sparse | Offer | 51.68 | 8.64 | 71.72 | 8.7 | 8.72 | 0.79 |

With 1,023 discards over previously committed sparse data and one
coordination edit, preparation took about 0.05 ms. There was no batch
break and no peer publication inside the save. Publisher time was
8.33–9.25 ms bare and 8.74–9.02 ms with the change, two boots each.
All 1,024 leaf node checks were in the publisher. Keep counting
discard positions separately from data work before lifting the ceiling.

## Why four edits?

In an earlier comparison the same voluntary policy offered after
every edit or after the first and then every four. Two boots per
interval per mixed workload, alternating order, shared host under
load. The prototype used a separate request flag and generation.
For dense saves, through SYNC took 1,568–2,124 ms at one and
1,082–1,614 ms at four. The worst peer gap was 30.0 and 30.3 ms.
For sparse saves it took 491–496 and 220–471 ms respectively. Worst
gap rose from 18.0 to 28.2 ms. All eight earlier flushes finished
during preparation. Four limits each subsequent batch to 2,048
source or spill pages plus any base refresh after rollback. The
first turn already carries the cost of revoking grants.

## Idle peers, concurrent volunteers and Display

A peer that published once then waited for REVISION left only five
and seven contested breaks in two mixed dense boots. Both saves
finished, with the earlier flush complete by 31 ms. A separate probe
forced the mutex into its last slow winner's state (2, no contenders)
for 1,000 breaks at startup. Four continuous writers then crossed
the turn counter wrap from the last even value. All finished.

Each continuous writer changes one word in every page of 64 blocks
in its own Space and checks increasing generations and block tags.
Two writers publish 16 times each, four publish eight times each.
The last commit of each uses SYNC. Measure 32 commits from first
admission through last return. Overlap counts commits in which a peer
published during preparation. Rates are medians and ranges over three
boots per policy, two with Display. Durations are maxima in ms.
Four volunteers overlapped. The mutex waits fell, while the longest
admitted commit grew because the writers shared time inside each save.

| Writers | Policy | Commits/s | Range | Overlap | Max wait | Max pause | Longest commit |
|---|---|---:|---:|---:|---:|---:|---:|
| 2 | Bare | 15.9 | 15.78–15.92 | 0/96 | 117.42 | 0.58 | 113.38 |
| 2 | Offer | 15.3 | 14.75–15.45 | 48/96 | 8.1 | 5.29 | 140.46 |
| 4 | Bare | 15.88 | 15.81–15.96 | 1/96 | 208.74 | 55.78 | 175.05 |
| 4 | Offer | 15.62 | 15.5–15.64 | 72/96 | 23.48 | 19.92 | 266.5 |
| 2 + Display | Bare | 14.83 | 13.71–15.95 | 0/64 | 137.75 | 0.06 | 145.61 |
| 2 + Display | Offer | 14.23 | 13.77–14.68 | 6/64 | 69.54 | 35.67 | 156.27 |

[Framebuffer](../../tests/framebuffer.c) showed 300 frames on the
1280 × 800 memory Display at 60 Hz. Between the first and last
measured commit starts, Bedrock delivered 31–37 frame events bare
and 125–134 with offers. Over the full run the worst lateness reading
a vblank event fell from 71.28–76.31 ms to 4.69–5.11 ms. This
measures event service, excluding physical presentation.

## Ordinary lock cost

Use uninstrumented production images immediately before and after
handoff. Run one or two simultaneous Hello cells, one million synchronous
NOPs and one million batched NOPs per cell. Take the cell mean per boot
and alternate boot order across pairs. Times are medians and ranges
in ns. Paired changes are medians of the per-pair ratios.

| Cells | Pairs | Operation | Before | After | Paired change |
|---|---:|---|---:|---:|---:|
| 1 | 8 | Sync | 1,112.5 (1,107–1,121) | 1,103 (1,094–1,125) | −0.98% |
| 1 | 8 | Batch | 5 (5–5) | 5 (5–5) | 0% |
| 2 | 12 | Sync | 1,268 (1,255–1,373) | 1,271.5 (1,261.5–1,345.5) | +0.54% |
| 2 | 12 | Batch | 9.75 (6.5–13.5) | 8 (6.5–12.5) | −10.37% |

The [earlier study](atomic-commit-studies.md) saw a 5% cost with two
cells. The prototype could set up a stack frame on first-try success.
Keeping the slow path out of line lets Clang tail-call it on a miss.
In both production objects `llvm-objdump` shows 12 instructions through
return on first-try success, with no stack frame. Ordinary release is
unchanged. Registration still costs two atomic updates per slow
acquisition. Neither Hello cell volunteers.

The local follow-up at `1184e816` also compared registration on and
off within the same executable. Under load the six paired changes
ranged from −11.75% to +20.70%. That control could not attribute the
regression to registration. Here two-cell synchronous time rose in
seven of twelve pairs, with paired changes from −4.86% to +1.59%.
The earlier 5% did not recur in this series. The two-cell batch
measurement varied widely, from −44% to +77% paired.
