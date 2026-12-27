# 2026-12-26, a review in a cell of its own, memory held and time to an answer

**Source holds 266 MiB after a review where it held 826 MiB, so a 2,048 MiB
Garden can compile again.** Each review now pays for a cell and its first
touches: about 13 ms more for a small project.

Before is main at `704969027`. It kept one Memory object of 588,275,712
bytes after the first review. After forks a cell for each review.

| Source's memory, MiB of its 892–894 MiB share | Before | After |
|---|--:|--:|
| Ready, no review | 192 | 194 |
| Ready, after 25 reviews | 756 | 196 |
| `src/` imported, no review | 264 | 266 |
| `src/` imported, after 25 reviews | 826 | 266 |
| Then `garden src build tests.hello.main` | compiler refused | built |

These are one boot each, read with `garden cells`.

At the end of a review its cell could still create one Memory object of
610–668 MiB for a small project, 622 MiB for 1.38 MB of source and 450 MiB
for 10.3 MB (160 files, 12,000 definitions).
What Source and the review held together was at most the rest of the
share, 442 MiB for the largest.

| Request | n each | Before, min / median / max | After, min / median / max |
|---|--:|--:|--:|
| First in the Source cell | 6 | 9.9 / 12.2 / 14.0 ms | 22.3 / 24.2 / 30.4 ms |
| Later, 7 items | 42 | 0.60 / 0.73 / 1.19 ms | 12.2 / 14.0 / 24.1 ms |
| 40 files, 1,600 definitions, 1.38 MB | 18 | 223 / 245 / 254 ms | 242 / 260 / 279 ms |

## What ran

Six boots of each Source binary, turn and turn about, with the reviews of
`tests/source-review.py`: 25 a boot. The clock is the test program's, from
before the request is sent until Source has answered every piece. The
machine is the [M5 Max](README.md#november-2026-mac-setups), macOS 27.2,
EL0 cells in a Garden VM with four vCPUs and 2,048 MiB. The Mac was shared,
with a load average of 56 to 69 over the last minute, so read the
difference and not the floor.

The room left came from a temporary build whose review cell searched for
the largest object it could create before it answered. The 10.3 MB project
came from a temporary copy of the test program.
