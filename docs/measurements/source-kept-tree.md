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

## Not measured

The browser tab of the issue. No build of the web host's kernel and
emulator was at hand (docs/web.md, "Building and running"). The issue's
0.28 ms is the selection and formatting of the namespace alone. A list
from a kept tree also opens the store's two readers and resolves its
where to a commit and its root, which the issue's profile counted with
loading the tree, so the browser's time for such a list is open until
it is measured.
