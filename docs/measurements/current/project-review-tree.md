# Reviewing Garden's own tree in Home, M5 Max, EL0

3,783 files with 35.5 MB. **Keep Result** or **Finish Review** takes 0.3–0.4 s.
Source checks all of the tree's G, and on a Mac with a load of 83 to 174 the
questions are there 33–40 s after **Review...**, and taking a side of a file
takes 46–62 s. That is 12–15 s and 19–28 s more than when it stopped at the first
missing name.
[2027-01-01, checking all of the tree](../project-review-whole-check.md)

Before that change, under a load of 15 to 60, the same took 10–18 s and 17–26 s.
Home and its cells peak at 290 MiB, and Source with its review at most at
846 MiB of their 956. A small project's review takes 0.26 s.
[2026-12-31, reviewing Garden's own tree](../project-review-tree.md) ·
[2027-01-01, the source limits doubled](../source-limits-doubled.md#a-review-of-gardens-own-tree), 710 → 834 MiB
