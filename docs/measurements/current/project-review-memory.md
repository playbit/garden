# Memory and time of a review's cell, Source on M5 Max, 2,048 MiB

With `src/` imported, Source holds 410 MiB before a review of a project and
after it. It was 266 MiB before the source limits doubled and `src/` grew, and
826 MiB after a review that ran in Source's own cell. A small project's review takes 14.0 ms at the median against
0.73 ms, and one of 1,600 definitions 260 ms against 245 ms.

[2026-12-26, a review in a cell of its own](../project-review-memory.md) ·
[2027-01-01, the source limits doubled](../source-limits-doubled.md#a-review-of-gardens-own-tree)
