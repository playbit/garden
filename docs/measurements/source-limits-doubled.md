# 2026-12-31, the source limits doubled, MiB and s

**Every Garden's source cell holds 122 MiB more, whatever the size of its
source.** It sets its fixed tables aside for the largest tree when it starts, and
only its tokens and syntax grow with the tree. Importing `src/` and staging the
desktop needs 240 MiB more, since the source cell gets half of the machine.

*Before* is `c9fd47161`, *after* that with a tree's tokens, text, namespaces
and import stream doubled. Both ran on an M4 Pro Mac mini with macOS
27.0.1 that others were using too, in Garden VMs with Linux 7.3.3 and
`linux/garden.config`, four vCPUs, 4 KiB Linux pages, 16 KiB Mac pages
and no nesting, 2,048 MiB unless the table says otherwise. One run of each.

| | Before | After |
|---|---:|---:|
| The source cell at its start, MiB of its share of 958 | 204 | 326 |
| After an import of `src/` and a build of hello, MiB | 290 | 410 |
| The same with `src/` twice, 1,663 files, MiB | refused | 500 |
| Import of `src/`, s | 3.5 | 3.0 |
| Import of `src/` twice, s | refused | 5.8 |
| Least `mem=` to import `src/` and stage `sys.garden.main`, steps of 16 MiB | 704 | 944 |

Below the least `mem=` the import is what fails, on both. The
[entry of Dec 27](home-check-by-name.md) had 1,184 for the same program. Why
it takes 704 here was not looked for.

## The largest project a review takes

Three revisions of a generated project with 24 functions in each file, 9.9 KB
a file. At 700 files one revision is 6.9 MB, a little less than `src/`. Each
side changes one function. A review that runs out of memory is refused, and the
source cell answers the next one.

| Files | Before | After |
|---:|---|---|
| 300 | 12.5 s | 13.3 s |
| 700 | 72 s | 72 s |
| 800 | 98 s | 99 s |
| 850 | not run | 116 s |
| 900 | 133 s | refused, memory |
| 950 | 148 s | not run |
| 1,000 | refused, tokens | refused, memory |

850 and 950 are the largest sizes that were tried and fit. The time was there
before. It grows with the square of the number of files.

## A review of Garden's own tree

It still fits in 2,048 MiB, with half of the room it had. The review's cell
had this much left when it had its answer:

| MiB of Source's share of 956 | Before | After |
|---|---:|---:|
| Source, `src/` imported, before and after the reviews | 290 | 410 |
| Left, Garden's tree, seven comparisons | 246 | 122–124 |
| Left, a project of a few small files | 640 | 518 |
| **Review...** to the questions, s | 12.6, 11.4 | 12.4, 11.2 |

**How much larger a tree can be** is an estimate. About 396 MiB of the cell
grows with the project: what it holds here less the same for the small
project. So a project with 30 % more G than today's tree fills what is left,
where before it took 60 % more. Source itself holds another 84 MiB for the
`src/` that the Garden was built from. When both grow, as Garden's do, a
quarter more fills it. At 277,000 bytes a day, 2.9 %, that is about nine days.
The old limit of tokens would have ended such reviews at about the same time.

In 2,048 MiB memory ends a review of projects like these two before the new
limits do, and with 122 MiB less for it, sooner than before. One with very
many small files reaches the limit of namespaces first. Builds and imports have
the room that the limits give.

These ran on 2027-01-01. *Before* is `92a3d4600` and *after* is `232001bca`. Both have
[reviews that read a shared file once](project-review-tree.md) and programs
by the native G compiler. Source and the review's cell are C. The tree is the
3,800 tracked files of each.

## Method

The cells' memory is from `garden cells` with only the gateway and Source
beside init. The least `mem=` starts each time from an empty disk with a fresh
profile, as in [installing a desktop](../running.md#use-an-installed-development-desktop)
with `network=0`. The reviews ran through a copy of `src/tests/source_review.g`
with its `large` case made from the generated project.
Garden's own tree went through `tests/home-tree.py`, both builds at the same
time on the same Mac mini. For what was left, a temporary build of the
review's cell looked for the largest Memory object, in steps of 1 MiB, that
it could create before it answered. The small project is the one of that test
with its G in `src/`, from one more run at `1ad104fd3` and `38c4d307a`.
