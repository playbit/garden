# 2026-12-31, reviewing Garden's own tree in Home, time and memory

**A branch of Garden's tree is reviewed and finished in Home.** The questions
are there 10–18 s after **Review...**. **Keep Result** and **Finish Review**
take under half a second each, and taking a side of a file 17–26 s. Before, the
review stopped at 1,085 files.
A small project's review takes 0.26 s, where it took 0.36 s.

## Garden's tree

3,783 files with 35.5 MB, of which Source reads the G under `src`, 8 MB. The
first branch changes a source, an asset and a document. The second changes the
same source and document, and so has one conflict. Four runs, each with a new
disk:

| | Each run | |
| --- | --- | --- |
| **Review...** to the questions, first branch | 17.6, 10.5, 13.8, 13.5 s | |
| The same, second branch | 18.3, 11.1, 12.9, 16.6 s | |
| **Use Night**, which plans and compares again | 23.5, 17.1, 17.4, 25.8 s | |
| **Keep Result** | 0.3–0.4 s | 12.6 s when every step read all four revisions again |
| **Finish Review** | 0.3–0.4 s | |

One first review, step by step, on a busier Mac where it took 23.5 s:

| | |
| --- | --- |
| Read the base, the target and the source | 3.4, 2.6 and 3.1 s |
| Source plans | 4.5 s |
| Write the result | 3.0 s |
| Read the result | 3.2 s |
| Source compares and checks | 3.7 s |

Reading a revision asks the project's filesystem for each of its files in
turn, also when the texts are already held. Source checks the whole of the
tree's G each time.

## Memory

The most that each program held, from `garden cells` about seven times a
second.

| | Idle, tree imported | Import | Review |
| --- | --- | --- | --- |
| Home with the project's and the review's cells | 224 MiB | 240 MiB | 270 MiB, and 290 MiB after an answer |
| Source, without its review's cell | 290 MiB | 290 MiB | 298 MiB |

Home's share is 956 MiB. The gateway answers no `garden cells` while Source
compares, so the review's cell is not in the table. A temporary build of it
looked for the largest Memory object that it could still create before it
answered: 246 MiB for Garden's tree and 642 MiB for the small project. So
Source and that cell take at most 710 MiB of their 956 MiB with Garden's tree.

## A small project

One `app.g`, 12 more G files of 20 functions and 10 notes, with `bindings`
at the top. One string changes. From the press until the page shows the
result:

| n = 16 each | Before, min / median / max | After, min / median / max |
| --- | --: | --: |
| **Review...** | 0.33 / 0.36 / 0.44 s | 0.23 / 0.26 / 0.29 s |
| **Finish Review** | 0.03 / 0.05 / 0.08 s | 0.04 / 0.05 / 0.07 s |
| Home with its cells, the most | 221 MiB | 224 MiB |

Before is main at `effcea876`. Each of four pairs booted both builds at the
same time, with four reviews each.

## Setup

[M5 Max host](README.md#november-2026-mac-setups) and Garden VM with EL0
cells, 2,048 MiB and Home's default window size, offscreen. Other sessions were
at work, with a one-minute load of 15 to 60 on 18 cores, so a quiet Mac is
faster. `tests/home-tree.py` repeats the reviews and prints their times.
