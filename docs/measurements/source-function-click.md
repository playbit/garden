# 2026-12-04, a function's selection from the kept tree's model

Home's selection of a function asks the source cell `find`, `hash` and
`show` (`src/sys/home/data.g`, `wantnode`). `find` takes the tree the
listing kept ([the kept tree](source-kept-tree.md)). `hash` now opens its
readers as `show`, `find` and `list` do. When the operation before read
the same root, `hash` makes the unit and the checker again from the model
that read left, and the `show` after it does the same and resolves them
(docs/source.md 4, "A tree is read whole"). Neither loads the store's
objects or checks the stored tree again. The baseline is
playbit/garden#51's head, `331a0c21`. The change is this commit on it,
and only `apps/source.bin` differs between the two runs.

## Home: click to a whole page

The [M5 Max Garden VM](README.md#november-2026-mac-setups) with EL0
cells. Home, the gateway, the source cell and the gpu cell ran offscreen.
Each boot used `incognito=1` on a clone of a store into which a boot of
the gateway and the source cell had imported a copy of `src/` at
`331a0c21`, 318 files. Eight boots alternated the baseline and the
change: baseline, change, change, baseline, twice. The Mac's one-minute
load was 3.4 to 4.5.

Each boot waited for Home's rows of the root, then four seconds for
Home's own start requests. Then it made the clicks below, a second apart.
A click's time runs from the start of its `garden input` to the end of
the first `garden tree` that shows what it asked for:

- A namespace: rows in the column to its right that differ from the
  rows there before.
- `digit`, the prelude's function: the whole page, with its text from
  `show`, the Program row from `hash` and a referrer from `find`.

The polling interval is the resolution. A `garden tree` took 12 to 22 ms
during a namespace's click, and 36 to 89 ms during `digit`'s, while the
source cell worked.

| Click, median (range) of four | baseline | change |
|---|---:|---:|
| `std`, a first visit | 87 ms (74–93) | 89 ms (70–92) |
| `sys`, a first visit | 74 ms (71–85) | 69 ms (58–76) |
| `std` again, a row Home has | 55 ms (47–59) | 59 ms (49–73) |
| `digit`, a function, until its page is whole | 364 ms (335–374) | 204 ms (191–213) |
| `tests`, a first visit after `digit` | 75 ms (70–81) | 74 ms (66–79) |

The namespaces' clicks are the same within the spread. `tests` after
`digit` comes from the kept tree in both builds. The change takes 160 ms
off a function's selection, 44%.

A store seeded before main's `958f3000` cannot be used here: its prelude
lacks a builtin that the check now requires, so `hash` answers E032 and
the page never shows its Program row.

## The requests, on the Mac

`lang graph` ran on the Mac with a temporary operation, in one process,
on a store that held the same import. Each round began with `sessions`,
which drops the kept tree, and listed the root. It then timed a list of
the root and `find`, `hash` and `show` of `digit`, in Home's order. The
host's `_build/lang` flags were `-O1`, UBSan trapping. The table gives
the median of three runs of each build, alternating, each the mean of 20
rounds. Runs were within 6 ms of one another.

| Request | baseline | change |
|---|---:|---:|
| `list` of the kept root | 0.0 ms | 0.0 ms |
| `find digit` | 14 ms | 14 ms |
| `hash digit` | 167 ms | 27 ms |
| `show digit` after it | 140 ms | 98 ms |

The baseline's `hash` runs these steps. The times come from a temporary
build of the baseline's `lang` with clocks around the steps, as medians
of five, while the Mac's one-minute load was about 3:

| Step | ms |
|---|---:|
| Load the model from the store | 6 |
| Make the unit's text | 18 |
| Parse it | 9 |
| Match the unit to the model, begin the checker | 1 |
| Resolve every definition, recording its references | 69 |
| Sort the references | 17 |
| Hash every definition again | 20 |
| Compare the bindings with the namespaces | 0.4 |
| `hash` only: make the unit's text, parse and begin the checker again | 27 |
| `hash` only: check `digit`'s reach and hash it | 0.3 |

The baseline's `show` runs every step but the last two. The change's
`hash` runs only the last two, and its `show` makes the unit's text,
parses, begins the checker and resolves every definition, without
recording the references. Resolving every definition is now most of a
function's selection.

`sample` of 60 baseline hashes in one process put about a quarter of the
samples in `ns_child` (lang/tree.c), a linear search of the namespaces by
name, and a fifth in the lexer.

The browser tab of playbit/garden#1 was not measured.
