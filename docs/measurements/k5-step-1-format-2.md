# 2026-11-09, K5 step 1, format version 2 with whole revisions

`apps/bench` (docs/m2.md 7) on the head of K5 step 1, where a whole
revision is hashed by the page, 512 hashes of 4 KiB, and its name is the
hash of those; on an Apple M5 Max, macOS 27.2, the Garden image nested
under Virtualization.framework, a 4 KiB host page, four CPUs, the store a
fresh sparse image on APFS. One run; the base's numbers beside it are the
review's, `apps/bench` on `86732e1` and on the head alternating on the
same machine, two and three runs.

| Measurement | K5 step 1, one run | the base, two runs | the head `a0e5245`, three runs |
|---|---|---|---|
| `COMMIT` of 32 blocks without `SYNC` | 51,985 µs | 46.8, 50.3 ms | 52.6, 49.5, 50.3 ms |
| `COMMIT` of 32 blocks with `SYNC` | 68,807 µs | 65.2, 69.7 ms | 69.8, 82.8, 67.6 ms |
| `COMMIT` of 1 block without `SYNC` | 1,654 µs | 1.70, 1.88 ms | 1.68, 1.50, 1.49 ms |
| its flush | 9,633 µs | | |
| `COMMIT` of 1 block with `SYNC` | 10,815 µs | | |
| `SPACE_MAP` of 32 blocks without revisions | 22,472 µs | | |
| fill 512 MiB, a space | 246,223 µs | | |
| a flush alone, the table changed | 12,285 µs | | |

What to take from it: hashing by the page costs nothing measurable over
hashing the block whole; the two columns of the review differ by less
than the runs of one column do. The revision's name changed, the work
did not. The gains of K5 come with the deltas of step 2 and the shadow
of step 3, measured there against these.
