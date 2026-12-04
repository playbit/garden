# 2026-12-04, the kept source tree, list time and Home's click to visible rows

`show`, `find` and `list` keep the tree they read, resolved, in the
source cell's work memory, and the next of them takes it when its where
names the same root (playbit/garden#1, docs/source.md 4). The baseline
is main at `5fa855a8`. The change is that commit with this one, and
only `apps/source.bin` differs between the two runs.

The [M5 Max Garden VM](README.md#november-2026-mac-setups) with EL0
cells, offscreen, `incognito=1`. The Mac was shared and heavily loaded
during the session: the one-minute load was 33 to 184 during these runs,
and above 600 a few minutes before them. The boots alternated main and
the change. `src/` was Garden's own at `5fa855a8`, 405 files, 4,333
definitions in 307 namespaces, imported into `main` from a copy.

## The source cell

Each request is a `garden src` command on the Mac, timed around the
process: the CLI, the agent port, the gateway and the source cell. Three
boots of each build, alternating, and three rounds of the sequence in
each boot. A round starts with `sessions`, which drops a kept tree.

| Request, median (range) of nine | main | change |
|---|---:|---:|
| `sessions`, a request that reads no tree | 5.4 ms (4.7–6.5) | 5.7 ms (4.9–7.0) |
| `list main`, the first read of the root | 119.8 ms (115.7–125.4) | 118.3 ms (114.6–119.8) |
| `list main std`, the same root | 119.4 ms (115.4–121.0) | 5.7 ms (4.7–9.5) |
| `list main sys`, the same root | 119.5 ms (117.1–124.5) | 5.2 ms (4.8–6.9) |
| `list main std` again | 118.2 ms (116.7–133.0) | 5.4 ms (4.7–6.5) |
| `list main std.ui`, the same root | 120.5 ms (115.8–124.6) | 5.6 ms (5.2–6.6) |
| `list main tests`, the same root | 118.9 ms (115.5–122.7) | 5.4 ms (4.7–6.0) |
| `list main sys` after `sessions` | 120.0 ms (117.8–131.9) | 119.2 ms (114.2–126.9) |

The source cell's own time for a list is the list less the request
that reads no tree: about 114 ms for every list on main, and within the
noise of the floor for a list of a kept root. Listing all 307 namespaces
one after another took 37.7 s on main and 2.8 s with the change, and
gave the same bytes, status lines included.

## Home: click to visible rows

Home, the gateway, the source cell and the gpu cell, offscreen, on a
clone of a store that holds the imported graph, so that Home's own
requests are the only ones. The time runs from the `garden input` of a
click to the first `garden tree` that shows a row of the next column.
One `garden tree` takes about 10 ms, which is the resolution. Four
boots of each build, alternating.

| Click, median (range) of four | main | change |
|---|---:|---:|
| `main` in the first column: the root's rows, which Home has | 22 ms (19–32) | 22 ms (17–29) |
| `std`, a first visit | 183 ms (168–199) | 62 ms (59–74) |
| `sys`, a first visit | 175 ms (161–212) | 74 ms (68–78) |
| `std` again, a row Home has | 47 ms (43–50) | 50 ms (41–61) |
| `tests`, a first visit after the function `digit` was selected | 191 ms (171–207) | 78 ms (74–86) |

A temporary build of the source cell that logged each request showed
Home's order. At its start Home asks `list` of the root, `diff` of
`main` and `stable`, which reads both trees and drops the kept one, and
`find main`, which reads `main` again and keeps it. Every namespace then
comes from the kept tree. A function's selection asks `find`, `hash`,
which drops it, and `show`, which reads and keeps it again, so the next
namespace comes from the kept tree too. A first visit still takes 12 to
28 ms more than a row Home has. The source cell answers a kept list at
the floor of the table above, so that time is outside it: Home taking the
answer and laying out the column.

## Browser tab

The issue's own setting: Garden in a Chrome tab on unkernel
(docs/web.md). The [M5 Max host](README.md#november-2026-mac-setups),
Chrome 158.0.8127.108 in its new headless mode, a new browser and
profile for every trial. The display was 1280×800 at a device scale of
2, a surface of 2560×1600 as on a Retina screen, with frames at the
screen's 60 Hz. The kernel and SDK were unkernel df6d726's as
`host/web/build.sh` makes them, with one CPU and 2,048 MiB. The line was
docs/web.md's: Home, the gateway, the source cell, the gpu cell, the
clipboard and fs. Main is `5fa855a8` and the change is `2b263efd`, each
built with `gmake TARGET=web`. Their images differ in `apps/source.bin`
alone. The change's later commits count tree reads for the model test
and merge main.

The page's store is an empty 1 GiB disk in memory. A copy of the page
filled it before the boot from an image made on the Mac. A vzrun boot of
main with the gateway and the source cell formatted a 1 GiB image, and
`garden src import` put a copy of `src/` at `5fa855a8`, 308 files, into
`main`. Every trial booted on those bytes. How the issue's disk was
seeded is not on record here.

The page's copy also recorded each present of Home's surface, with its
time and a hash of one rectangle read back from the GPU: the column a
click fills, or for `digit` the page under the browser. A click's time
runs from the canvas's `pointerdown` to the first present whose
rectangle is what it shows at the end of the click's wait. It leaves out
the wait for the screen's refresh, up to 16.7 ms. Every click changed
its rectangle, except `main`, which should not, and no present came in
the last 0.8 s of any click's wait.

A trial is one page load. It waits 14 s after Home is on screen, past
Home's own start requests, then makes the clicks of the table above in
order. Sixteen trials, eight of each build, in the order main, change,
change, main, repeated. The Mac's one-minute load was 6 to 37.

| Click, median (range) of eight | main | change |
|---|---:|---:|
| `main` in the first column: the root's rows, which Home has | 10 ms (9–12) | 11 ms (9–13) |
| `std`, a first visit | 2,104 ms (1,890–2,781) | 41 ms (33–58) |
| `sys`, a first visit | 2,093 ms (1,897–2,864) | 42 ms (33–48) |
| `std` again, a row Home has | 25 ms (23–33) | 28 ms (25–35) |
| `digit`, a function, until its page is whole | 8,467 ms (8,091–12,136) | 4,626 ms (4,519–6,682) |
| `tests`, a first visit after `digit` | 1,966 ms (1,905–2,725) | 79 ms (68–110) |
| The root's rows, from the page's start | 2,571 ms (2,429–3,658) | 2,560 ms (2,463–3,719) |

Every click but `main` showed its row selected in a present 18 to 46 ms
after the press, in both builds. On main the next column then stayed
empty for about two seconds.

The source cell's own time came from a temporary build of each that
printed a line as the cell began and ended a request. The page stamps a
line on its arrival with the whole milliseconds since the page began.
Eight more trials, four of each build, alternating, gave clicks within
the ranges above.

| Request, median (range) of four | main | change |
|---|---:|---:|
| At the start, `list` of the root | 2,120 ms (2,055–2,394) | 2,176 ms (2,107–2,277) |
| At the start, `diff` of `main` and `stable` | 1 ms (0–1) | 0 ms (0–1) |
| At the start, `find main` | 6,874 ms (6,703–7,805) | 5,229 ms (4,804–5,402) |
| `list std` | 2,068 ms (1,842–2,599) | 1.5 ms (0–3) |
| `list sys` | 1,971 ms (1,876–3,178) | 1 ms (1–1) |
| `digit`: `list`, `find`, `hash`, `show`, medians | 2,146, 2,360, 2,609, 2,172 ms | 0, 116, 2,487, 2,150 ms |
| `list tests` after `digit` | 2,023 ms (1,913–2,390) | 5.5 ms (1–12) |

`stable` was never promoted on this disk, as Home said, and the `diff`
ended at once.

In the tab the change takes a first visit from about 2.1 s to about
40 ms. A first visit took 13 to 51 ms more than a row Home has, of
which the source cell's list was 1 to 12 ms, and the rest is Home's.
The issue read 1.6 s and 1.4 s for the first two clicks at `14243e5b`,
and 1.39 s and 1.40 s for their lists. A function's selection still
reads the whole tree twice, in `hash` and again in `show`: 4.6 s of the
tab's time with the change.
