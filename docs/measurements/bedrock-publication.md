# 2026-12-14, Bedrock publication, lock holds and flush delay

Compared the direct writer at `8a053ffb` with [prepared publication](../persistent-memory.md#bedrock-publication-and-cell-completion).
[Usual Mac and Garden VM](README.md#the-usual-machine), M5 Max, macOS
27.2, 16 KiB host pages, Garden Linux 7.3.3, 4 KiB pages, four vCPUs,
EL0 without nesting. Headless, fresh incognito stores. Alternated
which build ran first. Values are medians (minimum–maximum) across
boots. Times in the tables are milliseconds.

## Independent writer

Repeated the [7b experiment](streamed-replacements.md#independent-writer)
with six pairs per guest size. Two copies of a temporary variant of
[spacedirt](../../tests/spacedirt.c) share the main Space. One publishes
1,024 pending blocks with SYNC. Its peer increments and commits a word
in a separate Space without SYNC, first during the second half of the
fill, then from signaling readiness through observing REVISION. It
holds a snapshot of the main Space. The gap includes the write fault,
commit, event handling and scheduling. Temporary counters timed the
Bedrock mutex from acquisition to just before release, including
descheduling. No per-commit printing.

| Guest and writer | Peer commits during fill | Peer commits until REVISION | Longest gap until REVISION | Longest lock hold |
|---|---:|---:|---:|---:|
| 2 GiB direct | 476 (353–831) | 9 (6–11) | 61.18 (59.97–75.73) | 61.02 (59.83–75.49) |
| 2 GiB prepared | 469 (369–753) | 8 (6–9) | 55.88 (53.84–66.82) | 55.73 (53.70–66.62) |
| 8 GiB direct | 575 (359–927) | 17.5 (13–18) | 135.44 (125.47–249.12) | 135.21 (125.24–248.62) |
| 8 GiB prepared | 629.5 (460–2,190) | 18 (18–18) | 146.24 (103.77–399.15) | 145.77 (103.60–398.74) |

The hold containing the 1,024-block commit was the longest in all 24
boots. The peer made progress on either side. No competing commit can
finish inside that hold. The 2 GiB runs evicted 2,049 units and checked
513 spilled leaves once each instead of twice. At 8 GiB there were no
evictions or spilled-leaf checks. CPU idle sampled every two seconds
had medians of 60% and 8% respectively. The spread at 8 GiB precludes
a reliable estimate of the resident cost or a bound on stalls.

## Flush delay

The worker can only start a flush after acquiring the lock. Timed the
first worker call to `store_flush_begin` after the large commit from
the release of its lock. Also measured each boot's largest delay from
the first outstanding request and largest lateness against an armed
10 ms asynchronous deadline. These include worker scheduling and
earlier flushes. A tick can itself wait for the lock before issuing a
request. All intervals end before the device syncs.

| Guest and writer | Release to next start | Maximum request to start | Maximum deadline overrun |
|---|---:|---:|---:|
| 2 GiB direct | 0.01 (0.01–0.15) | 35.01 (23.14–85.66) | 37.21 (23.92–86.15) |
| 2 GiB prepared | 0.01 (0.01–0.02) | 42.84 (27.88–75.56) | 43.18 (29.25–77.91) |
| 8 GiB direct | 0.02 (0.01–2.16) | 62.57 (43.56–196.65) | 90.82 (44.00–211.36) |
| 8 GiB prepared | 0.02 (0.005–1.28) | 71.18 (46.38–177.84) | 99.51 (46.98–390.23) |

In six of the 24 boots the flush just after publication had an
overdue timer. In the longest case a 398.74 ms hold pushed that start
390.23 ms past the deadline. It started 1.28 ms after release. The
maximum delay elsewhere in a boot need not come from publication.

An earlier four-pair series with fewer timing counters on a quieter
host (88–89% median idle) gave median maximum holds of 58.13 and
52.52 ms at 2 GiB, 95.37 and 96.43 ms at 8 GiB, direct then prepared.
The subsequent build bounds the step loop explicitly and skips
clearing an already clear window flag.

## Work and memory

One pair at 2 GiB repeated the [600 dense blocks](streamed-replacements.md#scratch)
with a first write and a rewrite. Of 600 edits, 88 spilled each time.
Across the boot, checks of private leaves fell from 352 to 176. Data
pages verified fell from 839,680 to 749,568, a difference of exactly
176 × 512. Both hashed 614,400 source pages. Residents used the cached
base. There was no separate preflight.

`llvm-nm -S --radix=d` on Bedrock gave 5,152 bytes for the store plan
and 664 for the publisher, including both bounded handle lists as
Space and object indices. A refusal can mark the cached node stale in
existing edit padding. Edits remain 200 bytes. No additional device
bitmap or list per transaction block.

Four uninstrumented 2 GiB [Hello](../../tests/hello.c) pairs measured
1,338 ns (1,276–1,725) per synchronous NOP before and 1,370.5 ns
(1,292–1,470) after. Batched medians were 7 ns (7–8) and 7 ns (7–7).
Median host CPU idle was 8%.
