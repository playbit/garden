# 2026-12-14, streaming replacements into the path writer

Compared with `b3c476c4` ([shared block staging](block-staging.md)).
Step 7b removes two arrays and spends reservations as each node is
encoded. The [publication lock](../persistent-memory.md#streaming-one-atomic-commit)
and 1,024-block limit remain.

## Scratch

In the two linked Bedrock binaries, `llvm-nm -S --radix=d` gave these
static symbol sizes in bytes.

| Symbol | 7a | 7b |
|---|---:|---:|
| Bedrock's `commit_blocks` | 24,576 | removed |
| Store instance `st` | 3,074,048 | 2,942,976 |

Together they save **152 KiB** of static space. The store drops 8,192
16-byte ranges and several counters. One pair of active ranges occupies
32 bytes. The current object's path pointer and remaining count borrow
the Space's existing reservations. The decoded path, per-block scratch,
pending bitmap and edits remain. Boot and RAM snapshots also use edits
and may require more arena backing. A snapshot can use up to 512
edits (100 KiB before page rounding). The static saving alone cannot
predict resident memory.

## Method

M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages. Garden Linux 7.3.3 with
4 KiB pages, four vCPUs, EL0 without nesting. Headless Virtualization
framework boots with fresh incognito stores and the same runner, kernel
and cell binaries. Timed pairs alternated which build ran first. The
Mac was shared with other builds. The table entries are medians and
ranges across boots. Temporary counters ran in separate images.

Repeated the [600-block experiment](block-staging.md#method). Write
one byte (sparse) or all 2 MiB (dense) in each of blocks 1–600, commit,
invert the first byte of each block and commit again, both without
SYNC. Close, reopen and check each first byte and the final byte of
every page. At 2 GiB, 88 edits spilled per sweep and no shadows
survived. At 8 GiB all 600 frames and shadows stayed resident. Both
builds backed 120 KiB of edits (peak 601). The pool reported 1,024
and 2,400 MiB respectively. Guest size changes other resources too.

## Reads and verification

One extra pair per case counted 4 KiB pages requested through
`dev_read` from startup through reopen, including metadata and prefetch.
These are logical requests. Reads can hit a cache. The hash columns
count 4 KiB source pages hashed and data pages verified on read.
Those counts matched in both builds.

| Workload | Requested 7a | Requested 7b | Source hashes | Verified |
|---|---:|---:|---:|---:|
| Sparse, 2 GiB | 22,035 | 23,440 | 1,200 | 1,640 |
| Sparse, 8 GiB | 8,643 | 9,134 | 1,200 | 600 |
| Dense, 2 GiB | 856,810 | 856,805 | 614,400 | 839,680 |
| Dense, 8 GiB | 316,195 | 316,175 | 307,800 | 307,200 |

The sparse increase did not repeat. Two more pairs counted how many
pages beyond the first node copy were read into its eight-page window
and how many supplied data to that same read. At 2 GiB the totals
were 23,367 and 23,302 on 7a, 23,364 and 22,976 on 7b. At 8 GiB they
were 9,387 and 9,579 on 7a, 9,134 and 9,133 on 7b. Subtracting unused
prefetch leaves exactly 15,183 and 6,015 at the two sizes in both
pairs on both builds. Placement affects where prefetch stops.
The first pair lacked those counters.

There were 176 spills in each pressure boot. Each private leaf passed
through two checks. Dense preflight verified **90,112** data pages
and adoption verified **90,112** again on each build. Including
metadata and prefetch, each pass requested 91,428 pages on 7a and
91,432 on 7b in the first pair. Sparse verification counts
were 176 per pass. Neither resident workload used these checks.
Preflight must finish across every Space while failure can still
return `SYS_E_IO` with all edits intact. Adoption needs the places
for promotion and retirement and checks the bytes again. Changing
a data page after preflight in the model made that second read fail.
Skipping it would accept damage that stops Bedrock today. Retaining
only locations would miss the same damage. Streaming the writes
alone does not move the point at which a failure becomes fatal.

## Commit latency

Four pairs per case. Cell counter times in milliseconds include
scheduling and any waits. The write interval includes first access,
eviction and staging outside COMMIT.

| Sweep | Write 7a | Write 7b | Commit 7a | Commit 7b |
|---|---:|---:|---:|---:|
| Sparse, 2 GiB, first | 329.9 (289.9–338.7) | 324.2 (290.7–350.2) | 75.7 (69.4–79.9) | 74.7 (71.6–80.5) |
| Sparse, 2 GiB, rewrite | 103.5 (91.7–117.6) | 88.6 (83.0–113.5) | 81.9 (74.0–95.6) | 83.0 (76.6–125.1) |
| Sparse, 8 GiB, first | 753.7 (610.4–1,155.4) | 694.9 (537.7–1,037.0) | 256.2 (77.1–557.4) | 239.5 (60.3–446.1) |
| Sparse, 8 GiB, rewrite | 55.4 (41.9–121.1) | 59.6 (40.3–83.2) | 90.4 (76.2–117.7) | 76.9 (63.3–88.1) |
| Dense, 2 GiB, first | 901.5 (668.4–1,057.2) | 657.2 (625.0–938.7) | 2,175.3 (1,784.0–2,476.8) | 1,702.9 (1,497.9–2,294.2) |
| Dense, 2 GiB, rewrite | 1,711.1 (1,192.4–1,816.9) | 1,570.8 (1,170.4–1,991.3) | 1,916.0 (1,256.8–2,047.1) | 1,260.7 (1,151.7–1,978.8) |
| Dense, 8 GiB, first | 1,080.5 (949.0–1,411.0) | 933.7 (923.0–1,105.0) | 2,369.2 (1,298.7–2,884.2) | 1,626.0 (1,138.7–2,130.9) |
| Dense, 8 GiB, rewrite | 81.9 (62.4–138.5) | 70.5 (48.6–86.8) | 137.9 (100.5–339.0) | 129.2 (99.9–313.0) |

In six 2 GiB pairs [pages](../../tests/pages.c) timed 1,000 one-page
commits in 147.6 ms (126.8–214.3) on 7a and 154.3 ms (113.7–260.9)
on 7b. Median paired change +14.9 ms, range −73.8 to +131.6 ms.
Across the whole counter boot each build hashed 1,044 source pages,
verified 101 data pages and made no working-leaf checks.

Four 2 GiB [Hello](../../tests/hello.c) pairs gave 1,979 ns
(1,578–2,201) and 1,922.5 ns (1,460–2,181) per synchronous NOP.
Batched medians were 7.5 ns (7–8) and 8.5 ns (7–33). Host CPU idle
sampled every two seconds had a median of 0% during both dense series,
pages and Hello, 4–5% during sparse writes and 0–10% during the
independent writer runs.

## Independent writer

Ran two copies of [spacedirt](../../tests/spacedirt.c) with a temporary
change. The observer created a separate one-block Space, then incremented
a word and committed it without SYNC in place of each NOP. It measured
each iteration while the main writer filled the second half of its
1,024-block set. It then watched block zero of the main Space through a
snapshot and resumed its own commits from signaling readiness until
consuming REVISION. The main writer used SYNC. Its notification can
precede durability.

Four pairs per guest size. Times are milliseconds. Each gap includes
scheduling, the write fault, the small commit and event handling.
The final column is Bedrock's longest measured publication under the
lock across the boot.

| Guest, build | Commits during fill | Longest fill iteration | Commits until REVISION | Longest gap | Publication |
|---|---:|---:|---:|---:|---:|
| 2 GiB, 7a | 682.0 (584.0–835.0) | 18.8 (3.3–83.9) | 10.5 (7.0–34.0) | 179.8 (78.0–275.0) | 178.7 (77.1–274.7) |
| 2 GiB, 7b | 655.5 (275.0–1,250.0) | 60.4 (10.1–126.6) | 11.0 (6.0–57.0) | 106.8 (88.0–291.2) | 105.6 (87.7–280.7) |
| 8 GiB, 7a | 406.5 (160.0–839.0) | 105.1 (31.3–203.4) | 16.0 (12.0–18.0) | 213.9 (125.2–315.2) | 213.5 (124.8–314.9) |
| 8 GiB, 7b | 411.5 (252.0–515.0) | 58.8 (23.9–112.7) | 18.0 (17.0–18.0) | 154.9 (123.1–246.6) | 154.5 (122.8–245.6) |

The small writer made progress during fill. The counts until REVISION
can include work before acquisition and after release of the lock.
They do not show progress inside publication. The gap still tracks the
longest publication. The ranges overlap and the Mac was often saturated.
These timings establish the scale of stalls on this host and give no
reliable speedup or upper bound. Bounding the lock hold remains in 7c.
