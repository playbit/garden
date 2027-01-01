# 2027-01-01, checking all of Garden's own tree in a review, time

**A review of Garden's own tree takes about 13 s longer on a busy Mac, and
names every error.** Before, Source stopped at the two names that only a build
makes, so it checked nothing else of this tree. Now it checks all 15,430
definitions and 386 programs.

Two pairs of runs of `tests/home-tree.py`. Each pair ran both builds at the same
time, each on a new disk.

| | Before | After |
| --- | --: | --: |
| **Review...** to the questions, first branch | 22.0, 22.0 s | 34.9, 35.2 s |
| The same, second branch | 21.1, 20.5 s | 33.4, 33.1 s |
| **Use Night**, which plans and compares again | 26.7, 27.1 s | 45.6, 47.6 s |

**Keep Result** and **Finish Review** still take 0.3–0.4 s.

A tree without errors costs what it did. `lang check src` took 7.2–7.4 s of CPU
before and after, two runs each. The same tree without `sys.platform` took
7.5 s. The most seen was 18.2 s, with an error in `std.ui.box`, which most of
Home reaches. All of those programs are then held back, and the definitions
that only they reached are checked one at a time.

Memory was measured on main at `82adc8abd`, which has the
[source limits doubled](source-limits-doubled.md), with this change. When it
answers, the review's cell can still create a Memory object of 110 MiB, in both
reviews. Without this change it was 122–124 MiB, on another Mac.

## Setup

Before is main at `bdcf5c91d`. The
[M5 Max host](README.md#november-2026-mac-setups) ran Garden VMs with EL0
cells, macOS 27.3.1, 2,048 MiB and Home's default window size, offscreen. Other sessions were
at work, with a one-minute load of 108 to 174 on 18 cores. The
[earlier runs](project-review-tree.md) were under a load of 15 to 60, where the
first review took 10–18 s before this change.
