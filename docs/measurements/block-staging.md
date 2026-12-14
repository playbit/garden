# 2026-12-14, shared block staging, verification and publication

Compared with `d5eafde4` (after [commit diagnostics](commit-diagnostics.md)).
The [shared encoder](../persistent-memory.md#one-allocator-two-lifetimes)
takes the same page mask for a resident write or spill. A resident write
still consumes the result immediately on the transaction path.

## Method

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages, Garden Linux 7.3.3
with 4 KiB pages, four vCPUs, EL0 without nesting. Headless VZ boots with
fresh incognito stores, identical kernel, runner and cell binaries.
The first build alternated between pairs. Separate boots measured
counts and elapsed times. The timing series uses the final frame cleanup
order and excludes exploratory runs during development.

A temporary cell created a Space with 601 blocks, mapped blocks 1–600,
then wrote byte value `1 + i % 251` at zero-based index i, either once
at the start of each block or throughout the 2 MiB. It committed the
Space, XORed the first byte of every block with 255 and committed again,
both times without SYNC. After closing and reopening, it checked the
first byte of every block and last byte of every page. The store wrote
1,200 data pages in the sparse case and 307,800 in the dense case,
including 600 whole extents. Neither case folded any runs.

The 2 GiB guest had 512 huge frames. Each sweep spilled 88 writes.
Pressure reclaimed every shadow before commit. The 8 GiB guest kept
all frames and diffed every write against a shadow. Guest size changes
other resources too. Compare builds at the same size.

## Work counts

One additional pair per case counted calls inside the store, including
reopening. The temporary counters were absent from the timed builds.
“Candidates” counts source pages examined for zeros after applying the
mask. “Page hashes” counts 4 KiB source pages actually hashed.
“Verified” counts data pages hashed on reads, including whole extents.
“Base hashes” counts explicit hashes of the decoded 16 KiB array of
page hashes in the encoder, separate from verification on read.
Single values agreed on both builds. Arrows give before and after.

| Workload | Candidates | Page hashes | Verified | Base hashes |
|---|---:|---:|---:|---:|
| Sparse, resident | 1,200 | 1,200 | 600 | 1,200 |
| Sparse, pressure | 614,400 | 1,200 | 1,640 | 1,200 → 1,024 |
| Dense, resident | 307,800 | 307,800 | 307,200 | 1,200 |
| Dense, pressure | 614,400 | 614,400 | 839,680 | 1,200 → 1,024 |
| Sparse block zero, pressure | 132,096 → 769 | 769 | 1,280 | 769 → 512 |

The last case wrote one byte in page `i % 512` of block zero in each of
768 one-block Spaces on 2 GiB, committed groups of 64 and checked the
byte and a neighboring zero on reopen. The pool also spilled one
startup edit, abandoned at last close. The 257 spills avoid clearing a
2 MiB staging buffer each and examining its 511 zero pages. Each still
hashes one nonzero page. This removes scans and copies, with no reduction
in source page hashes. The shared 2 MiB read buffer still exists.

Every spill verifies the base before spending the reservation. This
already checks its hash, so the encoder skips one extra array hash.
A resident write still checks its cached node against the old pointer.
The inner loop on dense rewrites without shadows still hashes all 512
pages even though just one changed.

The 176 dense spills caused 352 working-leaf checks. In both builds,
preflight verified 90,112 data pages and adoption verified the same
number again. Those passes requested 91,428 pages apiece before and
91,430 after, counting metadata and prefetch in `dev_read`. This is
logical I/O. Cache hits can satisfy these requests. Preflight can
still refuse the entire set without changing any reservation. Adoption
needs the page places again for promotion and retirement, and a new
read failure there remains fatal. Removing one pass safely would
require addressing that failure boundary and the lifetime of verified
places across the transaction. No array of decoded leaves was added.

On the resident dense run, both builds requested 316,199 pages in all
and neither called the working-leaf check. The one-word
[pages](../../tests/pages.c) run also made no such call. Both versions
hashed 1,044 source pages and verified 101 data pages across that boot.
Metadata read totals can vary with placement, prefetch and flush timing.

## Elapsed time

The cell timed each write sweep and each COMMIT separately with the
counter. Times include faults, contention and scheduling. Four pairs per
row, median (range) in ms. The Mac was shared. Median CPU idle sampled
with `top` every two seconds was 13–14% during the sparse runs and
72–79% during the dense runs. The first dense pressure pair spanned
the drop in load. All timed pairs completed.

| 600 blocks | Write before | Write after | Commit before | Commit after |
|---|---:|---:|---:|---:|
| Sparse resident first | 667.4 (631.9–720.7) | 652.2 (639.8–655.1) | 94.1 (76.9–117.4) | 97.0 (78.0–113.7) |
| Sparse resident rewrite | 51.3 (46.5–53.9) | 47.1 (45.6–54.0) | 82.5 (78.3–85.0) | 82.6 (77.7–87.7) |
| Sparse pressure first | 301.9 (298.9–313.9) | 297.5 (289.0–299.3) | 73.5 (71.3–74.2) | 72.9 (70.7–73.8) |
| Sparse pressure rewrite | 99.9 (99.5–108.9) | 110.9 (103.3–111.7) | 81.4 (80.5–84.8) | 79.7 (78.6–86.3) |
| Dense resident first | 611.3 (605.5–625.5) | 608.4 (602.5–623.6) | 661.1 (617.2–734.3) | 675.1 (626.7–779.8) |
| Dense resident rewrite | 40.9 (31.0–53.9) | 54.2 (30.7–61.4) | 105.6 (65.6–122.8) | 112.6 (75.8–114.9) |
| Dense pressure first | 414.5 (405.9–547.8) | 425.8 (401.6–518.4) | 596.7 (582.6–713.6) | 605.4 (586.5–709.5) |
| Dense pressure rewrite | 672.3 (665.3–788.5) | 678.3 (664.0–792.9) | 520.0 (516.1–586.8) | 523.2 (512.0–577.7) |

The dense rewrite illustrates the cost of losing the shadow. Under
pressure the second COMMIT took 523 ms with the shared encoder and
the preceding write sweep took 678 ms. With all blocks and shadows
resident those medians were 113 and 54 ms. This comparison includes
the cost of reloading and verifying evicted blocks as well as hashing.
The small paired samples and overlapping ranges give little evidence
of a general change in commit latency.

The sparse pressure rewrite sweep was slower in all four initial
pairs. Repeating with 79% median host idle gave a smaller median
paired difference of +3.7 ms (−19.1 to +38.1). The repeat used six
pressure pairs and four resident pairs (75% idle). The repeat does
not establish a consistent slowdown or rule out a small cost.

| 600 blocks, repeat | Write before | Write after | Commit before | Commit after |
|---|---:|---:|---:|---:|
| Sparse resident first | 519.5 (508.4–528.1) | 521.0 (513.8–527.9) | 175.0 (132.7–213.1) | 177.6 (138.2–208.9) |
| Sparse resident rewrite | 44.8 (40.2–53.1) | 43.0 (40.6–43.1) | 58.4 (57.0–59.4) | 58.3 (56.8–74.7) |
| Sparse pressure first | 257.6 (239.3–291.2) | 254.5 (244.7–346.4) | 68.8 (61.8–95.5) | 66.9 (61.8–95.8) |
| Sparse pressure rewrite | 82.0 (71.3–108.2) | 85.7 (69.8–109.6) | 62.4 (57.3–81.5) | 66.5 (57.5–83.7) |

The 768-Space block-zero workload finished sooner in all eight pairs.
Cell wall time fell from 236.5 ms (224–253) to 206.5 ms (199–211) in
four pairs at 12% idle, and from 190.5 ms (180–202) to 158.5 ms
(156–188) in four more at 70% idle. This includes creation, spilling,
12 commits and reopening. The longest locked publication in the quieter
series was 3.8 ms (3.5–5.6) before and 4.2 ms (3.1–5.7) after.
The removed work occurs at spill time.

On both builds the 600-block runs backed 120 KiB for 601 edits.
The pool reported 1,024 MiB backed at shutdown on 2 GiB and 2,400 MiB
on 8 GiB. These counts do not measure peak process RSS.
A spill now refills the frame's 20 KiB node even if the caller releases
the frame immediately. No new per-frame or per-edit storage is needed.

## Common resident write and sibling progress

[pages](../../tests/pages.c) timed 1,000 one-word updates including
write faults and COMMIT. The median per iteration across six pairs
was 95.0 µs (93.1–102.0) before and 94.5 µs (92.4–100.4) after.
Four [Hello](../../tests/hello.c) pairs gave 1,069.5 ns (1,038–1,102)
and 1,073 ns (1,056–1,105) per synchronous NOP. Batched NOPs took
5 ns throughout. Both used 2 GiB guests.

Two copies of [spacedirt](../../tests/spacedirt.c) ran in each of four
pairs per size. One wrote 1,024 blocks and the other held a snapshot
through publication. The peer timed NOPs during the latter part of the
write sweep and again from releasing the writer until seeing REVISION.
Median (range), times in ms. Median host idle across the one-word,
Hello and sibling series was 74–78% per series.

| Guest and interval | Before | After |
|---|---:|---:|
| 2 GiB, peer calls during writes | 91.5 (44–140) | 62 (41–115) |
| 2 GiB, longest such call | 12.5 (7.3–16.6) | 9.1 (6.2–29.4) |
| 2 GiB, longest publication under lock | 68.4 (61.8–74.3) | 67.1 (60.6–81.4) |
| 2 GiB, longest peer gap until REVISION | 68.4 (61.9–74.4) | 67.2 (60.6–81.4) |
| 8 GiB, peer calls during writes | 207.5 (148–422) | 199 (179–354) |
| 8 GiB, longest such call | 21.5 (18.4–24.2) | 25.1 (22.6–28.3) |
| 8 GiB, longest publication under lock | 198.4 (188.0–207.6) | 204.5 (186.1–264.7) |
| 8 GiB, longest peer gap until REVISION | 198.5 (188.1–207.7) | 204.5 (186.1–264.8) |

The peer completed two calls in the second interval in every boot.
Its longest gap closely tracked the locked publication. Counts in the
first interval depend on how long the writer took. They show progress
during writes but cannot establish a throughput change or a bound on
stalls. Publishing the whole set still holds the lock.
