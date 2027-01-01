# 2027-01-01, checking all of Garden's own tree in a review, time

**A review of Garden's own tree takes 12–15 s longer on a busy Mac, and
names every error.** Before, Source stopped at the two names that only a build
makes, so it checked nothing else of this tree. Now it checks all 15,430
definitions and 386 programs.

Three pairs of runs of `tests/home-tree.py`. Each pair ran both builds at the same
time, each on a new disk.

| | Before | After |
| --- | --: | --: |
| **Review...** to the questions, first branch | 22.0, 22.0, 24.8 s | 34.9, 35.2, 39.1 s |
| The same, second branch | 21.1, 20.5, 25.1 s | 33.4, 33.1, 40.2 s |
| **Use Night**, which plans and compares again | 26.7, 27.1, 34.1 s | 45.6, 47.6, 61.8 s |

**Keep Result** and **Finish Review** still take 0.3–0.4 s.

A tree without errors costs what it did. `lang check src` took 7.2–7.4 s of CPU
before and after, two runs each. The same tree without `sys.platform` took
7.2–7.5 s. An error that more definitions reach holds back more programs, and
what only those reached is then checked from fewer, smaller roots. With one in
`std.ui.box`, which most of Home reaches, it took 7.9 s, and with one in the
prelude's `printflush` 11.8 s, one run each.

Memory was measured on main at `82adc8abd`, which has the
[source limits doubled](source-limits-doubled.md), with this change. When it
answers, the review's cell can still create a Memory object of 110 MiB, in both
reviews. Without this change it was 122–124 MiB, on another Mac. The table of
what refers to what came later. It takes about 1.5 MB more with this tree.

## Setup

Before is main at `bdcf5c91d`, and at `2f19bb114` for the third pair, which
ran the change in its final form. The
[M5 Max host](README.md#november-2026-mac-setups) ran Garden VMs with EL0
cells, macOS 27.3.1, 2,048 MiB and Home's default window size, offscreen. Other
sessions were at work, with a one-minute load of 83 to 174 on 18 cores. The
[earlier runs](project-review-tree.md) were under a load of 15 to 60, where the
first review took 10–18 s before this change.
