# 2026-12-31, the source limits doubled, MiB and s

**Every Garden's source cell holds 122 MiB more, whatever the size of its
source.** It sets its fixed tables aside for the largest tree when it starts, and
only its tokens and syntax grow with the tree. Importing `src/` and staging the
desktop needs 240 MiB more, since the source cell gets half of the machine.

*Before* is `c9fd47161`, *after* that with a tree's tokens, text, namespaces
and import stream doubled. Both ran on an M4 Pro Mac mini that others were
using too, in Garden VMs with four vCPUs, 4 KiB Linux pages, 16 KiB Mac pages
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

## Method

The cells' memory is from `garden cells` with only the gateway and Source
beside init. The least `mem=` starts each time from an empty disk with a fresh
profile, as in [installing a desktop](../running.md#use-an-installed-development-desktop)
with `network=0`. The reviews ran through a copy of `src/tests/source_review.g`
with its `large` case made from the generated project.
