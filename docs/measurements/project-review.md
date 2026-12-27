# 2026-12-26, comparing two project revisions, time to an answer

**A small project answers in under a millisecond.** The first review also
makes room for three readings, so it took about 17 ms. A project of 1,600
definitions took 187 ms, of which its whole-program check is a part.

| Request | n | Min | Median | Max |
|---|--:|--:|--:|--:|
| First in the Source cell, 7 items | 5 | 14.9 ms | 17.1 ms | 18.8 ms |
| Later, 7 items | 30 | 0.49 ms | 0.61 ms | 0.90 ms |
| Every kind of item, 15 items | 5 | 0.94 ms | 0.97 ms | 1.27 ms |
| 40 files, 1,600 definitions, 1.38 MB in two pieces | 15 | 176 ms | 187 ms | 204 ms |

The clock starts before the request is sent and stops when Source has
answered every piece. It leaves out reading the revisions from the file
system and `sys.review`'s own work on the answer.

## What ran

Five runs of [`tests/source-review.py`](../running.md) on the
[M5 Max](README.md#november-2026-mac-setups), macOS 27.2, EL0 cells in a
Garden VM with four vCPUs and 4,096 MiB. The Mac was shared, with a load
average of 10.5. Read these as what a person would wait for, not as a
floor.

A separate host run on 4,000 and 16,000 definitions put the comparison at
40 to 50 ms and the check of the candidate at 0.46 s and about 5 s. The
check is the one `lang check` makes and took the same time there.
